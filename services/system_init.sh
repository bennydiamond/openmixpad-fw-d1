#!/bin/sh
# /oem/system_init.sh - Core System Hardening, Resource Limits & Failsafe Orchestrator
# Invoked by /etc/init.d/S98_lunch_init; delegates user-facing services to /oem/user_services.sh.

# Tests set USER_SERVICES, HWCLOCK, STOCK_TIME_SCRIPT, PROC_MOUNTS, and the DBUS_POLICY_* and
# REMOTE_ACCESS_* paths.
USER_SERVICES=${USER_SERVICES:-/oem/user_services.sh}
HWCLOCK=${HWCLOCK:-/sbin/hwclock}
STOCK_TIME_SCRIPT=${STOCK_TIME_SCRIPT:-/etc/init.d/S100time_syn.sh}
PROC_MOUNTS=${PROC_MOUNTS:-/proc/mounts}
SSH_ACCESS=${SSH_ACCESS:-/userdata/cfg/ssh_access}
DBUS_POLICY_SRC=${DBUS_POLICY_SRC:-/oem/dbus/org.mixpad.conf}
DBUS_POLICY_DST=${DBUS_POLICY_DST:-/etc/dbus-1/system.d/org.mixpad.conf}
REMOTE_ACCESS_SRC=${REMOTE_ACCESS_SRC:-/oem/init.d/S50dropbear}
REMOTE_ACCESS_DST=${REMOTE_ACCESS_DST:-/etc/init.d/S50dropbear}

# The RTC holds UTC, as the kernel reads it at boot. The stock S100time_syn.sh writes it in local time
# (BusyBox `hwclock -w`, no /etc/adjtime), early in the boot and again at shutdown, where rcK runs it after
# our own stop: left so, every boot started hours off until NTP, and Recovery Mode (no NTP) all along.
# /etc is read-only on a provisioned device, so the script stays (lean_system_and_boot.md, 1.4): at boot
# the RTC is written back in UTC from the clock the kernel set, and a harmless script is bind-mounted over
# the stock one, so that rcK runs that one at shutdown. Nothing on the flash changes.
keep_rtc_in_utc() {
    "$HWCLOCK" -w -u 2>/dev/null
    [ -f "$STOCK_TIME_SCRIPT" ] || return 0
    grep -q " $STOCK_TIME_SCRIPT " "$PROC_MOUNTS" 2>/dev/null && return 0
    stub=${TMPDIR:-/tmp}/S100time_syn.sh
    printf '#!/bin/sh\n# Replaced for this boot by /oem/system_init.sh: it wrote the RTC in local time.\n' > "$stub"
    chmod 755 "$stub"
    mount --bind "$stub" "$STOCK_TIME_SCRIPT" 2>/dev/null ||
        log_init warning "Could not mask $STOCK_TIME_SCRIPT: the RTC goes back to local time at shutdown"
}

# install_to_etc SRC DST MODE: update packages can write only /oem and /userdata, so a file that belongs in /etc
# ships under /oem and is copied from there, through the merged /etc path, with /overlay writable for the moment.
# On a failure the file already in place stays.
install_to_etc() {
    overlay_was_ro=0
    grep -q ' /overlay [^ ]* ro[, ]' "$PROC_MOUNTS" 2>/dev/null && overlay_was_ro=1
    [ "$overlay_was_ro" = 1 ] && mount -o remount,rw /overlay 2>/dev/null
    installed=1
    # On the flash before the rename: a power cut leaves the old file or the new one, not an empty one.
    if mkdir -p "$(dirname "$2")" && cp "$1" "$2.tmp" && chmod "$3" "$2.tmp" && sync && mv -f "$2.tmp" "$2"; then
        installed=0
    else
        rm -f "$2.tmp"
    fi
    sync
    [ "$overlay_was_ro" = 1 ] && mount -o remount,ro /overlay 2>/dev/null
    return "$installed"
}

# The D-Bus policy of our bus names (who may own and call org.mixpad.*). When the one in /oem differs from the one the
# bus reads (a package brought a new policy, or a device provisioned before a bus name existed) it is installed, and
# the running bus reloads its policy. Nothing is written when they match, which is every boot but the first after such
# a change.
sync_dbus_policy() {
    [ -f "$DBUS_POLICY_SRC" ] || return 0
    cmp -s "$DBUS_POLICY_SRC" "$DBUS_POLICY_DST" && return 0
    if install_to_etc "$DBUS_POLICY_SRC" "$DBUS_POLICY_DST" 644; then
        dbus-send --system --type=method_call --dest=org.freedesktop.DBus / org.freedesktop.DBus.ReloadConfig \
            >/dev/null 2>&1
        log_init notice "installed the D-Bus policy from $DBUS_POLICY_SRC"
    else
        log_init warning "could not install the D-Bus policy in $DBUS_POLICY_DST"
    fi
    return 0
}

# S50dropbear (SSH, the keepalive loop and the hardware watchdog), delivered like the D-Bus policy. The version of
# this boot has already run at S50, so a new one is restarted, which ends open SSH sessions. A script that is empty or
# does not parse is refused: it would leave the next boots without SSH.
sync_remote_access() {
    [ -s "$REMOTE_ACCESS_SRC" ] || return 0
    cmp -s "$REMOTE_ACCESS_SRC" "$REMOTE_ACCESS_DST" && return 0
    if sh -n "$REMOTE_ACCESS_SRC" 2>/dev/null &&
        install_to_etc "$REMOTE_ACCESS_SRC" "$REMOTE_ACCESS_DST" 755; then
        log_init notice "installed $REMOTE_ACCESS_DST from $REMOTE_ACCESS_SRC"
        "$REMOTE_ACCESS_DST" restart
    else
        log_init warning "could not install $REMOTE_ACCESS_DST"
    fi
    return 0
}

# The owner turned SSH off in the web console (S50dropbear, SSH_ACCESS): no dropbear is then not a failure.
ssh_turned_off() {
    [ "$(cat "$SSH_ACCESS" 2>/dev/null)" = off ]
}

log_init() {
    logger -t mixpad_system_init -p "daemon.$1" "$2" 2>/dev/null
}

# The boot guard is `mixpad_updater boot` of the permanent recovery suite (see
# docs/architecture/boot_loop_recovery_and_factory_reset.md). Tests set BOOT_GUARD_DIRS.
boot_guard_bin() {
    for d in ${BOOT_GUARD_DIRS:-/orb_data/recovery /orb_data/recovery.prev}; do
        if [ -x "$d/mixpad_updater" ]; then
            printf '%s\n' "$d/mixpad_updater"
            return 0
        fi
    done
    return 1
}

# The button held during boot (mixpad_recovery_lcd --boot-gate): returns at once when it is up. Sets
# gate_result: normal, recovery (released within 5 s) or reset (released after the 15-second countdown).
# Before any program that reads the button starts, so the gate has it alone.
boot_gate() {
    gate_result=normal
    boot_guard=$(boot_guard_bin) || return 0
    lcd="${boot_guard%/*}/mixpad_recovery_lcd"
    [ -x "$lcd" ] || return 0
    "$lcd" --boot-gate >/dev/null 2>&1
    case $? in
        10)
            gate_result=recovery
            log_init warning "Recovery Mode requested with the button"
            ;;
        12) log_init info "Button held during boot: factory reset cancelled, normal start" ;;
        11)
            gate_result=reset
            log_init warning "Factory reset requested with the button"
            "$boot_guard" factory-reset --request --source button >/dev/null 2>&1 ||
                log_init err "Could not record the factory reset requested with the button"
            ;;
    esac
}

# Asks the boot guard how this boot starts. Sets boot_mode (normal, recovery, safe or reset), boot_reason,
# boot_pending (with reset: the maintenance to run, "reset", "restore" or "reset,restore"), and recovery_msg
# (what the recovery screen says).
# Anything wrong with the guard itself (missing, an old suite without `boot`, a crash) gives a normal
# boot: a fault in the guard must never stop every boot.
boot_guard_begin() {
    boot_mode=normal
    boot_reason=
    boot_pending=
    recovery_msg=
    boot_guard=$(boot_guard_bin) || {
        log_init warning "Boot guard not installed (no mixpad_updater in /orb_data/recovery): normal boot"
        return 0
    }
    if [ "${gate_result:-normal}" = recovery ]; then
        out=$("$boot_guard" boot begin --recovery-requested 2>/dev/null)
    else
        out=$("$boot_guard" boot begin 2>/dev/null)
    fi
    rc=$?
    boot_reason=$(printf '%s\n' "$out" | sed -n 's/^reason=//p')
    boot_pending=$(printf '%s\n' "$out" | sed -n 's/^pending=//p')
    case "$rc" in
        0) ;;
        3)
            boot_mode=recovery
            if [ "${gate_result:-normal}" = recovery ] && [ "$boot_reason" = "Recovery Mode was requested with the button" ]; then
                recovery_msg="$boot_reason."
            else
                recovery_msg="Boot loop: $boot_reason."
            fi
            ;;
        4)
            boot_mode=safe
            recovery_msg="Safe Mode, boot loop: $boot_reason. Only the 30-second hold and recovery run."
            ;;
        5)
            boot_mode=reset
            # A guard from before settings restores only knew the factory reset.
            [ -n "$boot_pending" ] || boot_pending=reset
            ;;
        *)
            log_init warning "Boot guard failed (exit $rc): normal boot"
            boot_reason=
            ;;
    esac
    if [ "$boot_mode" = recovery ] || [ "$boot_mode" = safe ]; then
        log_init err "$recovery_msg Starting in $boot_mode mode"
    fi
}

# Maintenance requested from the web console, the recovery page or the button: a factory reset, a settings
# restore (docs/architecture/settings_backup_and_restore.md), or both, the reset first. Both run before any
# daemon opens its settings, then the device restarts, so that wpa_supplicant and BlueZ, which started
# before the guard, read the new files. If either fails, the device starts in Recovery Mode with the error
# instead of restarting (the guard has already dropped the failed request, so it never cycles). Tests set
# REBOOT_CMD.
maintenance_screen() {
    [ -n "${maintenance_lcd_pid:-}" ] && kill "$maintenance_lcd_pid" 2>/dev/null
    maintenance_lcd_pid=
    lcd="${boot_guard%/*}/mixpad_recovery_lcd"
    if [ -x "$lcd" ]; then
        "$lcd" --no-stdin --sock "" --state "$1" >/dev/null 2>&1 &
        maintenance_lcd_pid=$!
    fi
}

run_pending_and_reboot() {
    failed=
    case ",$boot_pending," in
        *,reset,*)
            log_init warning "Factory reset requested: erasing the settings"
            maintenance_screen ERASING
            if ! out=$("$boot_guard" factory-reset --run 2>/dev/null); then
                err=$(printf '%s\n' "$out" | sed -n 's/^error=//p')
                log_init err "Factory reset failed: ${err:-unknown error}"
                failed="Factory reset failed: ${err:-unknown error}."
            fi
            ;;
    esac
    case ",$boot_pending," in
        *,restore,*)
            log_init warning "Settings restore requested: restoring the settings"
            maintenance_screen RESTORING
            if ! out=$("$boot_guard" restore --run 2>/dev/null); then
                err=$(printf '%s\n' "$out" | sed -n 's/^error=//p')
                log_init err "Settings restore failed: ${err:-unknown error}"
                failed="${failed:+$failed }Settings restore failed: ${err:-unknown error}."
            fi
            ;;
    esac
    if [ -z "$failed" ]; then
        log_init warning "Maintenance done ($boot_pending): restarting"
        sync
        ${REBOOT_CMD:-reboot}
        boot_mode=rebooting
        return 0
    fi
    boot_mode=recovery
    recovery_msg="$failed Try again from this page."
}

# The backstop of the healthy check: a boot that stays up 5 minutes is not a boot loop, even if the
# watchdog of user_services.sh never saw 60 s of full health (the hotspot or the password recovery can
# pause it). In Recovery and Safe Mode the guard sets the count back to 5 instead of ending the streak.
boot_guard_backstop() {
    boot_guard=$(boot_guard_bin) || return 0
    (
        sleep "${BOOT_GUARD_BACKSTOP_SECONDS:-300}"
        exec "$boot_guard" boot healthy
    ) >/dev/null 2>&1 &
}

# Where user-facing services start: the interrupted-update marker first, then the boot guard's decision.
start_priority_3() {
    if [ -f /orb_data/.update_in_progress ] && ! pidof mixpad_updater >/dev/null 2>&1; then
        log_init err "Interrupted update marker /orb_data/.update_in_progress present; starting Recovery Mode"
        if [ -x "$USER_SERVICES" ]; then
            "$USER_SERVICES" recovery "Interrupted update detected on boot (/orb_data/.update_in_progress)."
        fi
    elif [ ! -x "$USER_SERVICES" ]; then
        log_init err "$USER_SERVICES missing: no user services and no Recovery Mode"
    elif [ "$boot_mode" = recovery ] || [ "$boot_mode" = safe ]; then
        "$USER_SERVICES" recovery "$recovery_msg"
    else
        "$USER_SERVICES" start
    fi
}

run_system_init() {
    # ==========================================================================
    # PRIORITY 0: THE CLOCK, AND S50 REMOTE ACCESS (FALLBACK IF S50 OVERLAY WAS MISSING)
    # ==========================================================================
    # The RTC back in UTC before anything reads the time (the boot guard dates its crash reports).
    keep_rtc_in_utc

    # Before the boot guard, so that a new version is also installed on a boot that ends in Recovery or Safe Mode.
    sync_remote_access
    if { ! pidof dropbear > /dev/null && ! ssh_turned_off; } || [ ! -s /root/.ssh/authorized_keys ]; then
        logger -t mixpad_system_init -p daemon.warning "Fallback Remote Access init triggered in system_init.sh" 2>/dev/null
        if [ -x "$REMOTE_ACCESS_DST" ]; then
            "$REMOTE_ACCESS_DST" start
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

    # 3a. The stock S80dnsmasq starts a DNS server as root on every interface, which nothing uses. The setup hotspot
    #    runs its own (wifi_failover.sh, started further down).
    killall dnsmasq 2>/dev/null

    # 4. Boot guard: the button held during boot, then how the previous boot ended and how many failed
    #    in a row. Before mixpad_configd, because a factory reset erases its files and Safe Mode starts
    #    none of the daemons below. It reads RAM and the RTC, and writes the flash only after a failed
    #    boot or a reset.
    boot_gate
    boot_guard_begin
    if [ "$boot_mode" = reset ]; then
        run_pending_and_reboot
        [ "$boot_mode" = rebooting ] && return 0
    fi
    boot_guard_backstop
    if [ "$boot_mode" = safe ]; then
        if [ -x /oem/mixpad_btn_daemon ]; then
            killall -9 mixpad_btn_daemon 2>/dev/null
            /oem/mixpad_btn_daemon -d
        fi
        start_priority_3
        return 0
    fi

    # 4a. The D-Bus policy, before the daemons that own or call our bus names start.
    sync_dbus_policy

    # 4b. Central Configuration Daemon (org.mixpad.Config - launched before hardware/user daemons)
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
    # PRIORITY 3: USER-FACING SERVICES (OR RECOVERY MODE)
    # ==========================================================================
    start_priority_3
}

# Tests source this file for its functions only.
if [ -n "${MIXPAD_SOURCE_ONLY:-}" ]; then
    return 0
fi

case "$1" in
    start)
        run_system_init &
        ;;
    stop)
        # The clock NTP has corrected by now, in UTC; the stock script after us is masked (keep_rtc_in_utc).
        "$HWCLOCK" -w -u 2>/dev/null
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

