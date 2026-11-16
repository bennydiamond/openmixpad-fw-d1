#!/bin/sh
# /oem/system_init.sh - Core System Hardening, Resource Limits & Failsafe Orchestrator
# Invoked by /etc/init.d/S98_lunch_init; delegates user-facing services to /oem/user_services.sh.

run_system_init() {
    # ==========================================================================
    # PRIORITY 0: VERIFY S50 REMOTE ACCESS (FALLBACK IF S50 OVERLAY WAS MISSING)
    # ==========================================================================
    if ! pidof dropbear > /dev/null || ! pidof inetd > /dev/null || [ ! -s /root/.ssh/authorized_keys ]; then
        logger -t mixpad_system_init -p daemon.warning "Fallback Remote Access init triggered in system_init.sh" 2>/dev/null
        if [ -x /etc/init.d/S50dropbear ]; then
            /etc/init.d/S50dropbear start
        fi
    fi

    # ==========================================================================
    # PRIORITY 1: RESOURCE LIMITING, CGROUPS & THERMAL/GPIO HARDENING
    # ==========================================================================
    # 1. Initialize CPU cgroups and apply Tier 0-4 OOM/nice hierarchy
    if [ -x /oem/proc_limits.sh ]; then
        /oem/proc_limits.sh init
    fi

    # 2. CPU governor. All four cores stay online: with only two, the touch UI's
    #    UI/raster/Mali threads queue behind the daemons and Wi-Fi threads (40 fps
    #    vs 54 fps during a slider drag). Thermal protection is left to the kernel's
    #    power_allocator zone (passive trips at 70 C / 85 C); the SoC measured 52 C
    #    after a sustained 4-core drag test.
    if [ -f /sys/devices/system/cpu/cpufreq/policy0/scaling_available_governors ]; then
        if grep -qw 'interactive' /sys/devices/system/cpu/cpufreq/policy0/scaling_available_governors; then
            echo interactive > /sys/devices/system/cpu/cpufreq/policy0/scaling_governor 2>/dev/null
        fi
    fi

    # 3. Hardware GPIO Export for PL7211 Dimmer MCU Reset (GPIO 104)
    if [ ! -d /sys/class/gpio/gpio104 ]; then
        echo 104 > /sys/class/gpio/export 2>/dev/null
        # Use "high" so sysfs sets output=1 atomically without pulsing reset LOW.
        echo high > /sys/class/gpio/gpio104/direction 2>/dev/null
    fi

    # 4. Central Configuration Daemon (org.mixpad.Config - launched before hardware/user daemons)
    if [ -x /oem/mixpad_configd ]; then
        killall mixpad_configd 2>/dev/null
        (
            ulimit -c 0
            export GOMEMLIMIT=16MiB GOGC=50
            exec nice -n -5 /oem/mixpad_configd
        ) >/dev/null 2>&1 &

        retries=0
        while [ "$retries" -lt 10 ]; do
            if gdbus call --system --dest org.mixpad.Config \
                --object-path /org/mixpad/Config \
                --method org.freedesktop.DBus.Properties.GetAll \
                org.mixpad.Config >/dev/null 2>&1; then
                break
            fi
            sleep 0.2
            retries=$((retries + 1))
        done
    fi

    # 5. PL7211 Hardware Dimmer Daemon (Tier 1: nice -10, OOM -800, stateless on disk)
    if [ -x /oem/mixpad_dimmerd ]; then
        killall mixpad_dimmerd 2>/dev/null
        (
            ulimit -c 0
            # Go reserves large virtual ranges: cap the heap with GOMEMLIMIT, not ulimit -v
            export GOMEMLIMIT=24MiB GOGC=50
            exec nice -n -10 /oem/mixpad_dimmerd
        ) >/dev/null 2>&1 &
    fi

    # ==========================================================================
    # PRIORITY 2: HARDWARE BUTTON FAILSAFE & WI-FI FAILOVER SUPERVISOR
    # ==========================================================================
    # 5. Hardware Button Event Listener (Tier 1: nice -10, OOM -800)
    if [ -x /oem/btn_listener.sh ]; then
        killall -9 btn_listener.sh evtest 2>/dev/null
        nice -n -10 /oem/btn_listener.sh &
    fi
    # The 30-second hold has its own program, independent of the shell path above (real-time priority, locked memory,
    # OOM score -1000, reboot(2) itself). It sets all that on itself, so proc_limits.sh leaves it alone.
    if [ -x /oem/mixpad_btn_daemon ]; then
        killall -9 mixpad_btn_daemon 2>/dev/null
        /oem/mixpad_btn_daemon -d
    fi

    # 6. Wi-Fi Failover Supervisor (Tier 2: nice -5, OOM -500)
    if [ -x /oem/wifi_failover.sh ]; then
        killall wifi_failover.sh 2>/dev/null
        nice -n -5 /oem/wifi_failover.sh >/dev/null 2>&1 &
    fi

    # 7. Thermal Watchdog & Supervisor (Tier 1: nice -10, OOM -800)
    if [ -x /oem/thermal_supervisor.sh ]; then
        killall thermal_supervisor.sh mixpad_thermald 2>/dev/null
        nice -n -10 /oem/thermal_supervisor.sh &
    fi

    if [ -x /oem/proc_limits.sh ]; then
        /oem/proc_limits.sh protect
    fi

    # ==========================================================================
    # PRIORITY 3: USER-FACING SERVICES (OR COLD-BOOT RECOVERY CHECK)
    # ==========================================================================
    if [ -f /orb_data/.update_in_progress ] && ! pidof mixpad_updater >/dev/null 2>&1; then
        logger -t mixpad_system_init -p daemon.err "Interrupted update marker /orb_data/.update_in_progress present; starting Recovery Mode" 2>/dev/null
        if [ -x /oem/user_services.sh ]; then
            /oem/user_services.sh recovery "Interrupted update detected on boot (/orb_data/.update_in_progress)."
        fi
    elif [ -x /oem/user_services.sh ]; then
        /oem/user_services.sh start
    fi
}

case "$1" in
    start)
        run_system_init &
        ;;
    stop)
        if [ -x /oem/user_services.sh ]; then
            /oem/user_services.sh stop
        fi
        killall mixpad_dimmerd mixpad_configd 2>/dev/null
        wait_loops=0
        while [ "$wait_loops" -lt 10 ] && { pidof mixpad_configd >/dev/null 2>&1 || pidof mixpad_energyd >/dev/null 2>&1; }; do
            sleep 0.1
            wait_loops=$((wait_loops + 1))
        done
        killall wifi_failover.sh btn_listener.sh evtest mixpad_btn_daemon thermal_supervisor.sh mixpad_thermald 2>/dev/null
        sync
        ;;
    restart|reload)
        "$0" stop
        sleep 1
        "$0" start
        ;;
    *)
        echo "Usage: $0 {start|stop|restart}"
        exit 1
        ;;
esac

exit 0

