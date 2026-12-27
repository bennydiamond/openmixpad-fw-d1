#!/bin/sh
# /oem/proc_limits.sh - Central Process Resource Limiter & Priority Supervisor
#
# Enforces:
# 1. CPU Quotas: Mounts cpu cgroup controller and throttles userland apps to <=50% core
# 2. Scheduling Preemption: SSH (nice -15) > Buttons (-10) > WiFi (-5) > Apps (+10)
# 3. OOM Protection: SSH (-1000 immune) > Buttons (-800) > WiFi (-500) > Apps (+300)
# 1. CPU Quotas: Mounts cpu cgroup controller and throttles userland UI to <=50% core
# 2. Scheduling Preemption:
#    Tier 0: SSH (nice -15) - Immune
#    Tier 1: Hardware Buttons (nice -10) - Failsafe
#    Tier 2: Wi-Fi Supervisor (nice -5) - Privileged
#    Tier 3: Recovery Daemons (Portal & BLE Improv) (nice 0, unthrottled)
#    Tier 4: Userland UI / Graphics (nice 0, OOM +200, no CPU quota); background helpers via `run` (<=50% CPU cgroup)
# 3. OOM Protection: SSH (-1000) > Buttons (-800) > WiFi (-500) > Recovery (0) > UI (+400)
# 4. Memory Capping: ulimit -v address space caps to abort memory leaks before system lockup
# 5. Flash I/O Protection: ulimit -c 0 to prevent flash wear from core dumps

CGROUP_CPU_DIR="/dev/cgroup/cpu"
USERLAND_CGROUP="$CGROUP_CPU_DIR/userland"

init_resource_limits() {
    # 1. Mount CPU cgroup controller
    if [ ! -d "$CGROUP_CPU_DIR" ]; then
        mkdir -p "$CGROUP_CPU_DIR"
    fi
    if ! mountpoint -q "$CGROUP_CPU_DIR" 2>/dev/null; then
        mount -t cgroup -o cpu,cpuacct cgroup "$CGROUP_CPU_DIR" 2>/dev/null
    fi

    # 2. Configure 50% CPU hard quota for userland group
    # 2. Configure 50% CPU hard quota for Tier 4 userland UI group
    if [ -d "$CGROUP_CPU_DIR" ]; then
        mkdir -p "$USERLAND_CGROUP"
        # 100ms period (100000us), 50ms quota (50000us) -> max 50% of 1 CPU core
        echo 100000 > "$USERLAND_CGROUP/cpu.cfs_period_us" 2>/dev/null
        echo 50000 > "$USERLAND_CGROUP/cpu.cfs_quota_us" 2>/dev/null
    fi
}

set_proc_priority() {
    pid="$1"
    nice_val="$2"
    oom_adj="$3"
    [ -z "$pid" ] && return 1

    # The 19th field of /proc/PID/stat is the nice value: renice only when it differs, since `protect` runs every minute.
    cur_nice=""
    read -r _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ cur_nice _ < "/proc/$pid/stat" 2>/dev/null
    if [ "$cur_nice" != "$nice_val" ]; then
        # BusyBox renice: with -n the value is ADDED to the current nice (so every run lowered it again, down to -20); without it, it is set.
        renice "$nice_val" -p "$pid" >/dev/null 2>&1
    fi
    if [ -f "/proc/$pid/oom_score_adj" ]; then
        echo "$oom_adj" > "/proc/$pid/oom_score_adj" 2>/dev/null
    fi
}

# script_pids NAME.sh...: the PIDs of running shell scripts. pidof cannot do it: BusyBox pidof matches the program (sh),
# never the script, so `pidof wifi_failover.sh` is always empty. This looks for "/NAME.sh" as the script argument in the
# command line. pgrep scans /proc in one process; the loop below, which starts one `tr` per process, is kept for a system
# without it.
script_pids() {
    if command -v pgrep >/dev/null 2>&1; then
        for name in "$@"; do
            pgrep -f "^(/bin/)?sh /.*/${name%.sh}\\.sh( |\$)"
        done
        return 0
    fi
    for proc in /proc/[0-9]*; do
        cmd=$({ tr '\0' ' ' < "$proc/cmdline"; } 2>/dev/null)
        for name in "$@"; do
            case "$cmd" in
                "/bin/sh /"*"/$name "*|"sh /"*"/$name "*) echo "${proc#/proc/}"; break ;;
            esac
        done
    done
}

# Apply high priority and OOM immunity to critical infrastructure
# Apply high priority and OOM hierarchy to services
protect_critical_services() {
    # Tier 0: Remote Access (SSH & USB ADB) - NEVER kill, highest priority
    for p in $(pidof dropbear adbd); do
        set_proc_priority "$p" -15 -1000
    done

    # Tier 1: Hardware Button Listener, Dimmer MCU & Thermal Watchdog - Failsafes must never stall
    # (mixpad_btn_daemon and btn_listener.sh are not here on purpose: they set their own OOM score, -1000.)
    for p in $(pidof mixpad_dimmerd evtest mixpad_thermald) $(script_pids thermal_supervisor.sh); do
        set_proc_priority "$p" -10 -800
    done

    # Tier 2: Central Config Daemon & Wi-Fi Failover Supervisor - Privileged management
    for p in $(pidof mixpad_configd) $(script_pids wifi_failover.sh); do
        set_proc_priority "$p" -5 -500
    done

    # Tier 3: Userland Button Daemon, Dimmer Coordinator, Energy Daemon, Web Daemon & Recovery Daemons (Captive Portal & BLE Improv)
    for p in $(pidof mixpad_buttond mixpad_dimmer_coordinator mixpad_energyd mixpad_webd mixpad_portal mixpad_ble_improv hostapd dnsmasq); do
        set_proc_priority "$p" 0 0
    done

    # Tier 4: Userland UI & Graphics - Responsive touch priority, sacrificial under severe memory pressure.
    # The touch UI is deliberately NOT placed in the 50% userland CPU cgroup: a 60 fps
    # slider drag needs ~45-70% of one core across its UI, raster and Mali threads, and
    # under the quota it was throttled in more than half of all 100 ms periods (29 fps,
    # stalls up to 50 ms). The quota stays for background helpers started via `run`.
    for p in $(pidof mixpad_gui); do
        set_proc_priority "$p" 0 200
        if [ -f "$CGROUP_CPU_DIR/cgroup.procs" ] && grep -qx "$p" "$USERLAND_CGROUP/cgroup.procs" 2>/dev/null; then
            echo "$p" > "$CGROUP_CPU_DIR/cgroup.procs" 2>/dev/null
        fi
    done
}

# Launch an untrusted / background userland program inside resource bounds
# Usage: run_userland_limited <vmem_kb> <nice_val> <oom_adj> <command...>
run_userland_limited() {
    max_vmem_kb="$1"; shift
    nice_val="$1"; shift
    oom_adj="$1"; shift

    (
        # Flash I/O protection: disable core dump generation
        ulimit -c 0 2>/dev/null
        # Limit open file descriptors to prevent descriptor exhaustion
        ulimit -n 256 2>/dev/null
        # Enforce virtual memory ceiling if specified
        if [ "$max_vmem_kb" -gt 0 ] 2>/dev/null; then
            ulimit -v "$max_vmem_kb" 2>/dev/null
        fi

        exec nice -n "$nice_val" "$@"
    ) &
    child_pid=$!

    # Place child into throttled CPU cgroup
    if [ -f "$USERLAND_CGROUP/cgroup.procs" ]; then
        echo "$child_pid" > "$USERLAND_CGROUP/cgroup.procs" 2>/dev/null
    fi

    # Set sacrificial OOM score so OOM killer reaps this process first
    if [ -f "/proc/$child_pid/oom_score_adj" ]; then
        echo "$oom_adj" > "/proc/$child_pid/oom_score_adj" 2>/dev/null
    fi
}

# ------------------------------------------------------------------------------
# Bounded Supervisor Helper
# ------------------------------------------------------------------------------
# Supervises a daemon process with automatic restart, rapid-crash throttling,
# and clean signal termination.
#
# Behaviors:
# 1. Automatic Respawn: Restarts failed process with configurable backoff (default 2s).
# 2. Rapid-Crash Throttling: If the process crashes repeatedly without reaching
#    stable window (default 60s uptime), enters an extended cooldown (default 60s)
#    to prevent CPU thrashing and syslog flooding.
# 3. Clean Shutdown: Traps SIGTERM/SIGINT, terminates child process with grace period,
#    and cleans up supervisor state without triggering a respawn.
#
# Usage:
#   proc_limits.sh supervise <service_name> <command...>
# Environment overrides:
#   MAX_RESTARTS (default 5), STABLE_WINDOW (default 60s),
#   BACKOFF_SEC (default 2s), COOLDOWN_SEC (default 60s)
get_pid_dir() {
    for d in /run /var/run /tmp; do
        if [ -d "$d" ] && [ -w "$d" ]; then
            echo "$d"
            return 0
        fi
    done
    echo "/tmp"
}

supervise_service() {
    svc_name="$1"
    shift
    if [ -z "$svc_name" ] || [ $# -lt 1 ]; then
        echo "Usage: proc_limits.sh supervise <service_name> <command...>" >&2
        return 1
    fi

    max_restarts="${MAX_RESTARTS:-5}"
    stable_window="${STABLE_WINDOW:-60}"
    backoff_sec="${BACKOFF_SEC:-2}"
    cooldown_sec="${COOLDOWN_SEC:-60}"

    pid_dir=$(get_pid_dir)
    sup_pid_file="$pid_dir/sup_${svc_name}.pid"
    echo "$$" > "$sup_pid_file"

    log_sup() {
        prio="$1"; shift
        msg="[supervisor:$svc_name] $*"
        logger -t "mixpad_supervisor" -p "daemon.$prio" "$msg" 2>/dev/null || echo "$msg" > /dev/kmsg 2>/dev/null
    }

    running=1
    child_pid=""

    cleanup() {
        running=0
        log_sup "notice" "Received stop signal, shutting down $svc_name (child pid: $child_pid)..."
        if [ -n "$child_pid" ] && kill -0 "$child_pid" 2>/dev/null; then
            kill -TERM "$child_pid" 2>/dev/null
            sleep 1
            if kill -0 "$child_pid" 2>/dev/null; then
                kill -9 "$child_pid" 2>/dev/null
            fi
        fi
        forget_supervisor
        exit 0
    }

    # The file may already name the supervisor that replaces this one.
    forget_supervisor() {
        [ "$(cat "$sup_pid_file" 2>/dev/null)" = "$$" ] && rm -f "$sup_pid_file"
    }

    trap cleanup TERM INT HUP

    consecutive_crashes=0
    log_sup "info" "Supervising service '$svc_name' (backoff=${backoff_sec}s, max_rapid=${max_restarts}/${stable_window}s): $*"

    while [ "$running" -eq 1 ]; do
        start_time=$(date +%s 2>/dev/null || echo 0)

        # Launch child in background to allow signal interruption
        "$@" &
        child_pid=$!

        # Wait for child to exit
        wait "$child_pid"
        exit_code=$?

        # Exit cleanly if supervisor was signaled to stop
        [ "$running" -eq 0 ] && break

        end_time=$(date +%s 2>/dev/null || echo 0)
        uptime=$((end_time - start_time))

        if [ "$uptime" -ge "$stable_window" ]; then
            consecutive_crashes=0
        else
            consecutive_crashes=$((consecutive_crashes + 1))
        fi

        log_sup "warning" "Process $svc_name (pid $child_pid) exited with code $exit_code after ${uptime}s (rapid crash: $consecutive_crashes/$max_restarts)"

        if [ "$consecutive_crashes" -ge "$max_restarts" ]; then
            log_sup "err" "Service $svc_name crashed $max_restarts times rapidly (<${stable_window}s uptime). Entering ${cooldown_sec}s cooldown to prevent CPU/syslog thrashing..."
            c=0
            while [ "$c" -lt "$cooldown_sec" ] && [ "$running" -eq 1 ]; do
                sleep 2
                c=$((c + 2))
            done
            consecutive_crashes=0
            log_sup "info" "Cooldown finished for $svc_name. Resuming supervisor attempts."
        else
            sleep "$backoff_sec"
        fi
    done

    forget_supervisor
}

# supervisor_pids NAME: every supervisor of the service. The pattern starts at the shell, so that a shell which only has
# these words in a script given with -c (a deployment) does not match.
supervisor_pids() {
    pgrep -f "^(/bin/)?sh [^ ]*proc_limits\.sh supervise $1( |\$)" 2>/dev/null || cat "$(get_pid_dir)/sup_$1.pid" 2>/dev/null
}

# Stops the service and every supervisor of it, and returns once they are gone: a caller starts a new one at once.
stop_supervised_service() {
    svc_name="$1"
    # shellcheck disable=SC2046 # one word per pid
    kill -TERM $(supervisor_pids "$svc_name") 2>/dev/null
    killall "$svc_name" 2>/dev/null

    # A supervisor in a sleep answers after at most 2 s, and gives its service 1 s.
    n=0
    while [ -n "$(supervisor_pids "$svc_name")$(pidof "$svc_name")" ] && [ "$n" -lt 40 ]; do
        sleep 0.1
        n=$((n + 1))
    done
    if [ "$n" -ge 40 ]; then
        # shellcheck disable=SC2046
        kill -9 $(supervisor_pids "$svc_name") 2>/dev/null
        killall -9 "$svc_name" 2>/dev/null
    fi
    rm -f "$(get_pid_dir)/sup_${svc_name}.pid"
}

stop_all_supervised() {
    pid_dir=$(get_pid_dir)
    for f in "$pid_dir"/sup_*.pid; do
        [ -f "$f" ] || continue
        sup_pid=$(cat "$f" 2>/dev/null)
        if [ -n "$sup_pid" ] && kill -0 "$sup_pid" 2>/dev/null; then
            kill -TERM "$sup_pid" 2>/dev/null
        fi
        rm -f "$f"
    done
}

case "$1" in
    init)
        init_resource_limits
        protect_critical_services
        ;;
    protect)
        protect_critical_services
        ;;
    run)
        shift
        run_userland_limited "$@"
        ;;
    supervise)
        shift
        supervise_service "$@"
        ;;
    stop)
        shift
        stop_supervised_service "$@"
        ;;
    stop_all)
        stop_all_supervised
        ;;
    *)
        echo "Usage: $0 {init|protect|run|supervise|stop|stop_all}" >&2
        exit 1
        ;;
esac

