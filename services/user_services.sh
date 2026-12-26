#!/bin/sh
# /oem/user_services.sh - User-Facing Services Launcher (Main UI, Display, App Daemons)
# Invoked at the end of /oem/system_init.sh after all Tier 0-2 failsafes are active.
# All userland UI processes run inside Tier 4 cgroup bounds (<=50% CPU, memory-capped, OOM +400).

if [ "$1" = "--version" ]; then
    exec /orb_data/recovery/mixpad_updater version --component user_services
fi

WATCHDOG_PID_FILE="/tmp/mixpad_ui_watchdog.pid"

# The watchdog checks for mixpad_recovery_web itself, just before, and stops for good when it runs.
is_update_or_recovery_active() {
    if pidof mixpad_updater >/dev/null 2>&1; then
        return 0
    fi
    # wifi_failover.sh writes its pid here while it runs the recovery hotspot: it owns the display and
    # port 80 then, and the watchdog must not start the UI or webd over them.
    if [ -f /tmp/wifi_recovery_ap.pid ]; then
        rpid=$(cat /tmp/wifi_recovery_ap.pid 2>/dev/null)
        case "$rpid" in
            ''|*[!0-9]*) ;;
            *)
                if kill -0 "$rpid" 2>/dev/null; then
                    return 0
                fi
                ;;
        esac
    fi
    if [ -f /tmp/pw_recovery.pid ]; then
        ppid=$(cat /tmp/pw_recovery.pid 2>/dev/null)
        case "$ppid" in
            ''|*[!0-9]*) ;;
            *)
                if kill -0 "$ppid" 2>/dev/null; then
                    return 0
                fi
                ;;
        esac
    fi
    if [ -f /tmp/update_active.pid ]; then
        upid=$(cat /tmp/update_active.pid 2>/dev/null)
        case "$upid" in
            ''|*[!0-9]*) ;;
            *)
                if kill -0 "$upid" 2>/dev/null; then
                    return 0
                fi
                ;;
        esac
    fi
    return 1
}

resolve_recovery_dir() {
    for d in /orb_data/recovery /orb_data/recovery.prev; do
        if [ -x "$d/mixpad_recovery_lcd" ] && [ -x "$d/mixpad_recovery_web" ]; then
            printf '%s\n' "$d"
            return 0
        fi
    done
    return 1
}

# The boot guard (`mixpad_updater boot`, see docs/architecture/boot_loop_recovery_and_factory_reset.md).
# Tests set BOOT_GUARD_DIRS.
boot_guard_bin() {
    for d in ${BOOT_GUARD_DIRS:-/orb_data/recovery /orb_data/recovery.prev}; do
        if [ -x "$d/mixpad_updater" ]; then
            printf '%s\n' "$d/mixpad_updater"
            return 0
        fi
    done
    return 1
}

# The fast path of the healthy check (the 5-minute backstop is in system_init.sh): once per boot, when
# the UI and mixpad_webd have both been well for 60 s and mixpad_configd and mixpad_dimmerd are running,
# the boot guard ends a streak of failed boots. Without a streak it writes nothing.
report_healthy_once() {
    [ -z "${healthy_reported:-}" ] || return 0
    if [ "${gui_needed:-0}" = 1 ] && [ "${gui_ok_streak:-0}" -lt 60 ]; then
        return 0
    fi
    if [ "${webd_needed:-0}" = 1 ] && [ "${webd_ok_streak:-0}" -lt 60 ]; then
        return 0
    fi
    for d in mixpad_configd mixpad_dimmerd; do
        pidof "$d" >/dev/null 2>&1 || return 0
    done
    healthy_reported=1
    guard=$(boot_guard_bin) || return 0
    if ! "$guard" boot healthy >/dev/null 2>&1; then
        logger -t mixpad_user_services -p daemon.warning "Boot guard could not record the healthy boot" 2>/dev/null
    fi
}

find_curl_bin() {
    if [ -x /rom/usr/bin/curl ]; then
        printf '%s\n' /rom/usr/bin/curl
        return 0
    fi
    if [ -x /usr/bin/curl ]; then
        printf '%s\n' /usr/bin/curl
        return 0
    fi
    return 1
}

# The UI's standard error goes to syslog (RAM, rotated; see S01logging), tagged mixpad_gui: scripts/logs.sh gui.
launch_gui() {
    if [ -x /userdata/flutter_gui/mixpad_gui ]; then
        killall -9 mixpad_gui 2>/dev/null
        fuser -k -9 /dev/dri/card0 /dev/fb0 2>/dev/null
        (
            cd /userdata/flutter_gui
            export LD_LIBRARY_PATH=/userdata/flutter_gui/bundle/lib:$LD_LIBRARY_PATH
            export FLUTTER_DRM_DEVICE=/dev/dri/card0
            # Killable first by the OOM killer whatever started us: a UI launched from an SSH session would inherit -1000.
            echo 200 > /proc/self/oom_score_adj 2>/dev/null
            exec nice -n 0 /userdata/flutter_gui/mixpad_gui -r 0 -b bundle
        ) 2>&1 | logger -t mixpad_gui -p daemon.warning &
    fi
}

launch_webd() {
    if [ -x /oem/mixpad_webd ]; then
        killall mixpad_webd 2>/dev/null
        (
            ulimit -c 0
            export GOMEMLIMIT=16MiB GOGC=50
            exec nice -n 0 /oem/mixpad_webd
        ) >/dev/null 2>&1 &
    fi
}

stop_watchdog() {
    # The watchdog itself calls this through enter_recovery_mode and must not kill itself half-way.
    [ -z "$IN_WATCHDOG" ] || return 0
    if [ -f "$WATCHDOG_PID_FILE" ]; then
        wpid=$(cat "$WATCHDOG_PID_FILE" 2>/dev/null)
        case "$wpid" in
            ''|*[!0-9]*) ;;
            *)
                kill "$wpid" 2>/dev/null
                ;;
        esac
        rm -f "$WATCHDOG_PID_FILE"
    fi
}

enter_recovery_mode() {
    reason=$1
    logger -t mixpad_user_services -p daemon.err "Entering Recovery Mode: ${reason:-health check failure}" 2>/dev/null
    if [ -n "$reason" ] && [ -d /orb_data ]; then
        printf '%s\n' "$reason" > /orb_data/last_update_error.log 2>/dev/null
    fi

    stop_watchdog
    killall mixpad_gui mixpad_uid mixpad_webd mixpad_recovery_lcd mixpad_recovery_web 2>/dev/null
    sleep 1
    fuser -k -9 /dev/dri/card0 /dev/fb0 2>/dev/null

    echo 0 > /sys/class/graphics/fb0/blank 2>/dev/null
    for b in /sys/class/backlight/*; do
        [ -d "$b" ] && echo 220 > "$b/brightness" 2>/dev/null
    done

    rec_dir=$(resolve_recovery_dir) || {
        logger -t mixpad_user_services -p daemon.emerg "No valid recovery binaries found in /orb_data/recovery" 2>/dev/null
        return 1
    }
    rec_ip=$(ip -4 addr show wlan0 2>/dev/null | sed -n 's/.*inet \([0-9.]*\).*/\1/p' | head -n 1)
    if [ -n "$rec_ip" ]; then
        "$rec_dir/mixpad_recovery_lcd" --no-stdin --state RECOVERY --msg "${reason:-Recovery mode active}" --ip "$rec_ip" >/tmp/mixpad_recovery_lcd.log 2>&1 &
    else
        "$rec_dir/mixpad_recovery_lcd" --no-stdin --state RECOVERY --msg "${reason:-Recovery mode active}" >/tmp/mixpad_recovery_lcd.log 2>&1 &
    fi
    "$rec_dir/mixpad_recovery_web" --recovery >/tmp/mixpad_recovery_web.log 2>&1 &
    return 0
}

run_watchdog() {
    IN_WATCHDOG=1
    curl_bin=$(find_curl_bin 2>/dev/null || true)
    gui_fails=0
    webd_fails=0
    gui_ok_streak=0
    webd_ok_streak=0
    gui_needed=0
    webd_needed=0
    healthy_reported=
    warmup_left=10

    sleep 5
    while true; do
        if pidof mixpad_recovery_web >/dev/null 2>&1; then
            exit 0
        fi
        if is_update_or_recovery_active; then
            sleep 5
            continue
        fi

        gui_needed=0
        if [ -x /userdata/flutter_gui/mixpad_gui ]; then
            gui_needed=1
            if ! pidof mixpad_gui >/dev/null 2>&1; then
                gui_fails=$((gui_fails + 1))
                gui_ok_streak=0
                logger -t mixpad_user_services -p daemon.warning "mixpad_gui missing ($gui_fails/3)" 2>/dev/null
                if [ "$gui_fails" -ge 3 ]; then
                    enter_recovery_mode "mixpad_gui failed to stay active (3 rapid failures)"
                    exit 1
                fi
                launch_gui
            else
                gui_ok_streak=$((gui_ok_streak + 5))
                if [ "$gui_ok_streak" -ge 60 ]; then
                    gui_fails=0
                fi
            fi
        fi

        webd_needed=0
        [ -x /oem/mixpad_webd ] && webd_needed=1
        if [ -x /oem/mixpad_webd ] && ! pidof mixpad_portal >/dev/null 2>&1; then
            webd_ok=1
            if ! pidof mixpad_webd >/dev/null 2>&1; then
                webd_ok=0
            elif [ "$warmup_left" -le 0 ] && [ -n "$curl_bin" ]; then
                if ! "$curl_bin" -sf --max-time 2 http://127.0.0.1:8080/api/health >/dev/null 2>&1; then
                    webd_ok=0
                fi
            fi
            if [ "$webd_ok" -eq 0 ]; then
                webd_fails=$((webd_fails + 1))
                webd_ok_streak=0
                logger -t mixpad_user_services -p daemon.warning "mixpad_webd unhealthy or missing ($webd_fails/3)" 2>/dev/null
                if [ "$webd_fails" -ge 3 ]; then
                    enter_recovery_mode "mixpad_webd failed health check (3 attempts)"
                    exit 1
                fi
                launch_webd
            else
                webd_ok_streak=$((webd_ok_streak + 5))
                if [ "$webd_ok_streak" -ge 60 ]; then
                    webd_fails=0
                fi
            fi
        fi

        report_healthy_once

        if [ "$warmup_left" -gt 0 ]; then
            warmup_left=$((warmup_left - 5))
        fi
        sleep 5
    done
}

start_user_services() {
    if [ -f /orb_data/.update_in_progress ] && ! pidof mixpad_updater >/dev/null 2>&1; then
        enter_recovery_mode "Interrupted update detected (/orb_data/.update_in_progress present)"
        return
    fi

    stop_watchdog

    # 1. Native Flutter Touch UI (Direct DRM/GBM Mali EGL on /dev/dri/card0)
    launch_gui

    # 2. Start the coordinator before the button publisher so its Action
    #    subscription is active before the first normal user interaction.
    if [ -x /oem/mixpad_dimmer_coordinator ]; then
        killall mixpad_dimmer_coordinator 2>/dev/null
        (
            ulimit -c 0
            export GOMEMLIMIT=16MiB GOGC=50
            exec nice -n 0 /oem/mixpad_dimmer_coordinator
        ) >/dev/null 2>&1 &

        retries=0
        while [ "$retries" -lt 5 ]; do
            if gdbus call --system --dest org.mixpad.DimmerCoordinator \
                --object-path /org/mixpad/DimmerCoordinator \
                --method org.freedesktop.DBus.Properties.GetAll \
                org.mixpad.DimmerCoordinator >/dev/null 2>&1; then
                break
            fi
            sleep 1
            retries=$((retries + 1))
        done
        if [ "$retries" -ge 5 ]; then
            logger -t mixpad_user_services -p daemon.warning "mixpad_dimmer_coordinator did not become ready; button actions may not be routed" 2>/dev/null
        fi
    fi

    # 3. Userland Button Daemon (Tier 3: nice 0, OOM 0)
    if [ -x /oem/mixpad_buttond ]; then
        killall mixpad_buttond 2>/dev/null
        (
            ulimit -c 0
            export GOMEMLIMIT=16MiB GOGC=50
            exec nice -n 0 /oem/mixpad_buttond
        ) >/dev/null 2>&1 &
    fi

    # 4. Energy Monitoring Daemon (Tier 3: nice 0, OOM 0)
    # Integrates real-time power (W -> Wh/kWh) independently of webd or UI restarts.
    if [ -x /oem/mixpad_energyd ]; then
        killall mixpad_energyd 2>/dev/null
        (
            ulimit -c 0
            export GOMEMLIMIT=16MiB GOGC=50
            exec nice -n 0 /oem/mixpad_energyd
        ) >/dev/null 2>&1 &
    fi

    # 5. UI Coordinator & Remote Control Daemon (Tier 3: nice 0, D-Bus org.mixpad.UI & :9090)
    if [ -x /oem/mixpad_uid ]; then
        killall mixpad_uid 2>/dev/null
        (
            ulimit -c 0
            export GOMEMLIMIT=16MiB GOGC=50
            exec nice -n 0 /oem/mixpad_uid
        ) >/dev/null 2>&1 &
    fi

    # 6. Web Control & Configuration Daemon (HTTP/SSE on :80 and :8080, Tier 3: nice 0, OOM 0)
    launch_webd

    # 7. Home Assistant Bluetooth proxy (Tier 4: nice +10, OOM +400, userland CPU cgroup), under the bounded
    # supervisor. mixpad_btd runs btproxy, as its child with the same limits, only while the proxy is on and Wi-Fi
    # is in station mode (docs/architecture/ha_bluetooth_proxy_design.md §6). The limits are set from inside the
    # shell that becomes the supervisor, before it starts anything, so that every child inherits them. The nice value
    # is set, not added (renice without -n): a start from an SSH session (nice -15) still ends at +10.
    if [ -x /oem/mixpad_btd ]; then
        /oem/proc_limits.sh stop mixpad_btd
        (
            ulimit -c 0
            export GOMEMLIMIT=12MiB GOGC=50
            # shellcheck disable=SC2016 # $$ is the inner shell's, which exec keeps
            exec sh -c '[ -f /dev/cgroup/cpu/userland/cgroup.procs ] && echo $$ > /dev/cgroup/cpu/userland/cgroup.procs
                echo 400 > /proc/$$/oom_score_adj
                renice 10 -p $$ >/dev/null
                exec /oem/proc_limits.sh supervise mixpad_btd /oem/mixpad_btd'
        ) >/dev/null 2>&1 &
    fi

    if [ -x /oem/mixpad_voiced ]; then
        /oem/proc_limits.sh stop mixpad_voiced
        (
            ulimit -c 0
            export GOMEMLIMIT=12MiB GOGC=50
            # shellcheck disable=SC2016 # $$ is the inner shell's, which exec keeps
            exec sh -c '[ -f /dev/cgroup/cpu/userland/cgroup.procs ] && echo $$ > /dev/cgroup/cpu/userland/cgroup.procs
                echo 400 > /proc/$$/oom_score_adj
                renice 10 -p $$ >/dev/null
                exec /oem/proc_limits.sh supervise mixpad_voiced /oem/mixpad_voiced'
        ) >/dev/null 2>&1 &
    fi

    # 8. Launch bounded crash-loop supervisor (yields automatically during active updates)
    # The pid file is written from here: inside the background subshell `$$` is still this script's pid,
    # which exits at once, so a pid file written by run_watchdog never named the watchdog and `stop`
    # left old watchdogs running (each of them respawning the UI).
    run_watchdog >/dev/null 2>&1 &
    echo "$!" > "$WATCHDOG_PID_FILE"
}

stop_user_services() {
    stop_watchdog
    [ -x /oem/proc_limits.sh ] && /oem/proc_limits.sh stop mixpad_btd
    [ -x /oem/proc_limits.sh ] && /oem/proc_limits.sh stop mixpad_voiced
    killall mixpad_gui mixpad_uid mixpad_webd mixpad_energyd mixpad_dimmer_coordinator mixpad_buttond 2>/dev/null
}

show_reboot_screen() {
    [ -x /oem/mixpad_drm_view ] || return 0
    n=0
    while pidof mixpad_gui >/dev/null 2>&1 && [ "$n" -lt 20 ]; do
        sleep 0.1
        n=$((n + 1))
    done
    killall -9 mixpad_gui 2>/dev/null
    /oem/mixpad_drm_view show builtin:reboot >/dev/null 2>&1 &
    sleep 0.3
}

# Tests source this file for its functions only.
if [ -n "${MIXPAD_SOURCE_ONLY:-}" ]; then
    return 0
fi

case "$1" in
    start)
        start_user_services
        ;;
    stop)
        stop_user_services
        show_reboot_screen
        ;;
    recovery)
        enter_recovery_mode "${2:-}"
        ;;
    restart|reload)
        stop_user_services
        sleep 1
        start_user_services
        ;;
    *)
        echo "Usage: $0 {start|stop|restart|recovery [reason]}"
        exit 1
        ;;
esac

exit 0
