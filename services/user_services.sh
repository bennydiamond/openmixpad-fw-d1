#!/bin/sh
# /oem/user_services.sh - User-Facing Services Launcher (Main UI, Display, App Daemons)
# Invoked at the end of /oem/system_init.sh after all Tier 0-2 failsafes are active.
# All userland UI processes run inside Tier 4 cgroup bounds (<=50% CPU, memory-capped, OOM +400).

start_user_services() {
    # 1. Screen Orchestrator Daemon (shows Home Assistant standby screen by default)
    # Tier 4 Userland UI: nice +10, oom +400, 50% CPU limit (vmem unconstrained for HW video decoding)
    if [ -x /userdata/mixpad_drm_view ]; then
        killall -9 mixpad_drm_view 2>/dev/null
        fuser -k -9 /dev/dri/card0 /dev/fb0 2>/dev/null
        if [ -x /oem/proc_limits.sh ]; then
            /oem/proc_limits.sh run 0 10 400 /userdata/mixpad_drm_view daemon >/dev/null 2>&1 &
        else
            nice -n 10 /userdata/mixpad_drm_view daemon >/dev/null 2>&1 &
        fi
    fi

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

    # 5. Web Control & Configuration Daemon (HTTP/SSE on :80 and :8080, Tier 3: nice 0, OOM 0)
    if [ -x /oem/mixpad_webd ]; then
        killall mixpad_webd 2>/dev/null
        (
            ulimit -c 0
            export GOMEMLIMIT=16MiB GOGC=50
            exec nice -n 0 /oem/mixpad_webd
        ) >/dev/null 2>&1 &
    fi
}

stop_user_services() {
    killall mixpad_webd mixpad_energyd mixpad_dimmer_coordinator mixpad_buttond mixpad_drm_view 2>/dev/null
}

case "$1" in
    start)
        start_user_services
        ;;
    stop)
        stop_user_services
        ;;
    restart|reload)
        stop_user_services
        sleep 1
        start_user_services
        ;;
    *)
        echo "Usage: $0 {start|stop|restart}"
        exit 1
        ;;
esac

exit 0
