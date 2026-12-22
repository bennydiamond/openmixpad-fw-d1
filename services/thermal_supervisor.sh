#!/bin/sh
# /oem/thermal_supervisor.sh - Thermal Watchdog Health Monitor & Failsafe Supervisor
#
# Capabilities:
# 1. 1-Second Heartbeat Polling:
#    Monitors /var/run/thermal_watchdog.alive, a tick counter mixpad_thermald updates every tick.
# 2. Stalled / Crash Detection:
#    If the counter does not change for about 4 s (the loop stalled) or the daemon crashes, terminates any zombie process
#    and respawns mixpad_thermald.
# 3. Emergency Failsafe Fallback:
#    If mixpad_thermald fails to recover after 3 consecutive attempts, forces the system
#    into hardware failsafe mode (2 CPU cores, 816MHz max freq, conservative governor,
#    200MHz GPU, clamped display backlight) to prevent thermal runaway in the in-wall box.
# 4. Syslog Reporting:
#    Logs all health checks, recovery attempts, and emergency failsafe engagements.

PID_DIR="/var/run"
[ -w "$PID_DIR" ] || PID_DIR="/run"
[ -w "$PID_DIR" ] || PID_DIR="/tmp"

ALIVE_FILE="$PID_DIR/thermal_watchdog.alive"
STATUS_FILE="$PID_DIR/thermal_watchdog.status"
PID_FILE="$PID_DIR/thermal_supervisor.pid"

echo "$$" > "$PID_FILE"

log_msg() {
    prio="$1"; shift
    logger -t "mixpad_thermal_supervisor" -p "daemon.$prio" "$*" 2>/dev/null || echo "mixpad_thermal_supervisor: $*" > /dev/kmsg 2>/dev/null
}

apply_emergency_failsafe() {
    log_msg "err" "CRITICAL: Engaging Hardware Thermal Failsafe! Forcing 2 cores, 816MHz, conservative governor, 200MHz GPU."
    
    # 1. Disable Cores 2 and 3 (Keep only cpu0 & cpu1)
    echo 0 > /sys/devices/system/cpu/cpu3/online 2>/dev/null
    echo 0 > /sys/devices/system/cpu/cpu2/online 2>/dev/null

    # 2. Throttle CPU Max Frequency to 816 MHz
    echo 816000 > /sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq 2>/dev/null

    # 3. Force conservative / powersave governor
    echo conservative > /sys/devices/system/cpu/cpufreq/policy0/scaling_governor 2>/dev/null

    # 4. Throttle GPU devfreq to 200 MHz
    echo 200000000 > /sys/class/devfreq/ff400000.gpu/max_freq 2>/dev/null

    # 5. Clamp LCD backlight to 120
    for b in /sys/class/backlight/*; do
        [ -d "$b" ] && echo 120 > "$b/brightness" 2>/dev/null
    done

    # 6. Update JSON status file so Web UI immediately shows Failsafe state
    cat << EOF > "$STATUS_FILE"
{
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)",
  "uptime_seconds": 0,
  "soc_temperature": 0.0,
  "gpu_temperature": 0.0,
  "max_temperature": 0.0,
  "target_temperature": 65.0,
  "throttle_level": 3,
  "throttle_tier_name": "Tier 3 (Emergency Failsafe)",
  "manual_override": -1,
  "active_cores": 2,
  "cpu_max_freq_khz": 816000,
  "cpu_cur_freq_khz": 816000,
  "cpu_governor": "conservative",
  "gpu_max_freq_hz": 200000000,
  "gpu_cur_freq_hz": 200000000,
  "backlight_clamped": true,
  "last_action": "EMERGENCY FAILSAFE: Thermal watchdog stalled/crashed. Forced 2 cores, 816MHz, conservative governor.",
  "watchdog_alive": false,
  "supervisor_alive": true,
  "failsafe_active": true
}
EOF
}

cleanup() {
    log_msg "notice" "Thermal supervisor shutting down. Stopping mixpad_thermald..."
    killall mixpad_thermald 2>/dev/null
    rm -f "$PID_FILE"
    exit 0
}

trap cleanup TERM INT HUP

log_msg "notice" "Thermal watchdog supervisor active (monitoring mixpad_thermald at 1s resolution)."

# Ensure initial launch of mixpad_thermald
if ! pidof mixpad_thermald >/dev/null 2>&1; then
    log_msg "info" "Starting initial mixpad_thermald instance..."
    if [ -x /oem/mixpad_thermald ]; then
        nice -n -10 /oem/mixpad_thermald &
    fi
fi

fail_count=0
failsafe_engaged=0

# Progress, not age. mixpad_thermald writes "COUNTER UNIXTIME" to $ALIVE_FILE after every control-loop tick (about once a
# second). Each second the supervisor asks only: is COUNTER different from last time (not greater: a wrap would not matter,
# and the wall clock, which time sync can step, is not used)? A different pid starts the count again. A loop that has not
# ticked for STALL_CHECKS checks in a row (about 4 s) is stalled; two checks can fall inside one tick period, so one or two
# unchanged checks are normal.
STALL_CHECKS=4
last_pid=""
last_cnt=""
same=0

# thermald_alive PID: PID is a mixpad_thermald that is not a zombie. Read with the shell's own `read`, so the check every
# second starts no process; pidof (a scan of every process) runs only when the known pid fails it.
thermald_alive() {
    [ -r "/proc/$1/stat" ] || return 1
    read -r _ comm state _ < "/proc/$1/stat" 2>/dev/null || return 1
    [ "$comm" = "(mixpad_thermald)" ] && [ "$state" != Z ]
}

while true; do
    sleep 1
    is_healthy=0

    pid=""
    if [ -n "$last_pid" ] && thermald_alive "$last_pid"; then
        pid="$last_pid"
    else
        for p in $(pidof mixpad_thermald 2>/dev/null); do
            if thermald_alive "$p"; then pid="$p"; break; fi
        done
    fi
    if [ -n "$pid" ]; then
        cnt=""
        [ -f "$ALIVE_FILE" ] && read -r cnt _ < "$ALIVE_FILE" 2>/dev/null
        # An empty or non-numeric read is a read that missed, not a verdict: read again once.
        case "$cnt" in ''|*[!0-9]*) sleep 0.1; cnt=""; [ -f "$ALIVE_FILE" ] && read -r cnt _ < "$ALIVE_FILE" 2>/dev/null ;; esac
        case "$cnt" in ''|*[!0-9]*) cnt="" ;; esac

        if [ "$pid" != "$last_pid" ]; then
            last_pid="$pid"; last_cnt="$cnt"; same=0   # a new instance: count from here
            is_healthy=1
        elif [ -n "$cnt" ] && [ "$cnt" != "$last_cnt" ]; then
            last_cnt="$cnt"; same=0
            is_healthy=1
        else
            same=$((same + 1))
            [ "$same" -lt "$STALL_CHECKS" ] && is_healthy=1
        fi
    else
        last_pid=""; last_cnt=""; same=0
    fi

    if [ "$is_healthy" -eq 1 ]; then
        fail_count=0
        if [ "$failsafe_engaged" -eq 1 ]; then
            log_msg "notice" "Thermal watchdog recovered to healthy operational state. Disengaging failsafe flag."
            failsafe_engaged=0
        fi
    else
        fail_count=$((fail_count + 1))
        log_msg "warning" "mixpad_thermald is stalled or not running (failure $fail_count/3; no tick for $same checks, counter ${cnt:-unreadable}, load $(cut -d' ' -f1-3 /proc/loadavg))..."

        # Terminate any hung/stalled instance
        killall -9 mixpad_thermald 2>/dev/null
        rm -f "$ALIVE_FILE"
        last_pid=""; last_cnt=""; same=0
        sleep 1

        # Attempt respawn
        if [ -x /oem/mixpad_thermald ]; then
            nice -n -10 /oem/mixpad_thermald &
        fi

        # If consecutive failures reach threshold, engage emergency hardware failsafe
        if [ "$fail_count" -ge 3 ]; then
            if [ "$failsafe_engaged" -eq 0 ]; then
                apply_emergency_failsafe
                failsafe_engaged=1
            fi
        fi
    fi
done

