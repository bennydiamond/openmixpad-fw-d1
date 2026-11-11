#!/bin/sh
# /oem/user_services.sh - User-Facing Services Launcher (Main UI, Display, App Daemons)
# Invoked at the end of /oem/system_init.sh after all Tier 0-2 failsafes are active.
# All userland UI processes run inside Tier 4 cgroup bounds (<=50% CPU, memory-capped, OOM +400).

if [ "$1" = "--version" ]; then
    exec /oem/mixpad_update version --component user_services
fi

start_user_services() {
    # 1. Native Flutter Touch UI (Direct DRM/GBM Mali EGL on /dev/dri/card0)
    if [ -x /userdata/flutter_gui/mixpad_gui ]; then
        killall -9 mixpad_gui 2>/dev/null
        fuser -k -9 /dev/dri/card0 /dev/fb0 2>/dev/null
        (
            cd /userdata/flutter_gui
            export LD_LIBRARY_PATH=/userdata/flutter_gui/bundle/lib:/rom/usr/share/libflutter:$LD_LIBRARY_PATH
            exec nice -n 0 /userdata/flutter_gui/mixpad_gui -c /data/orvibo-gui -r 0 -b bundle
        ) >/tmp/mixpad_gui.log 2>&1 &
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
    killall mixpad_gui mixpad_uid mixpad_webd mixpad_energyd mixpad_dimmer_coordinator mixpad_buttond 2>/dev/null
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
