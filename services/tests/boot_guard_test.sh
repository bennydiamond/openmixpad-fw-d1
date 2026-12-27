#!/bin/sh
# Tests of the boot guard's hooks in system_init.sh and user_services.sh, and of the SSH access in S50dropbear, with stub
# binaries.
# The scripts are sourced with MIXPAD_SOURCE_ONLY=1, which defines their functions and starts nothing.
# Run by `scripts/test.sh shell`.
# The variables set here are read by the sourced scripts' functions.
# shellcheck disable=SC2034
set -u

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fails=0
checks=0

check() {
    checks=$((checks + 1))
    if ! eval "$2"; then
        fails=$((fails + 1))
        echo "FAIL: $1 ($2)"
    fi
}

# A stub mixpad_updater: records its arguments, answers `boot begin` with an exit code, a reason and what is
# pending, `factory-reset --run` with run_rc and `restore --run` with restore_rc (each with an error line
# when it fails). Both --run commands first wait, up to 5 s, for the screen shown meanwhile to have started, as it has
# on the device long before the work ends: a stub that ended at once would race the background screen.
stub_guard() {
    dir=$1 rc=$2 reason=$3 run_rc=${4:-0} pending=${5:-} restore_rc=${6:-0}
    mkdir -p "$dir"
    cat > "$dir/mixpad_updater" <<EOF
#!/bin/sh
echo "\$*" >> "$tmp/calls"
if [ "\$1 \$2" = "boot begin" ]; then
    echo "mode=whatever"
    echo "reason=$reason"
    echo "pending=$pending"
    exit $rc
fi
wait_screen() {
    [ -x "$dir/mixpad_recovery_lcd" ] || return 0
    tries=0
    while ! grep -q "^lcd .*--state \$1\$" "$tmp/calls" && [ \$tries -lt 100 ]; do
        tries=\$((tries + 1))
        sleep 0.05
    done
}
if [ "\$1 \$2" = "factory-reset --run" ]; then
    wait_screen ERASING
    [ "$run_rc" -eq 0 ] || echo "error=cannot erase /userdata/cfg/ui.json: I/O error"
    exit $run_rc
fi
if [ "\$1 \$2" = "restore --run" ]; then
    wait_screen RESTORING
    [ "$restore_rc" -eq 0 ] || echo "error=the archive is damaged"
    exit $restore_rc
fi
exit 0
EOF
    chmod +x "$dir/mixpad_updater"
}

reset() {
    rm -rf "$tmp/recovery" "$tmp/recovery.prev" "$tmp/calls" "$tmp/us_calls"
    : > "$tmp/calls"
    : > "$tmp/us_calls"
}

calls() { cat "$tmp/calls"; }

# A stub user_services.sh that records how system_init.sh called it.
cat > "$tmp/user_services.sh" <<EOF
#!/bin/sh
echo "\$*" >> "$tmp/us_calls"
EOF
chmod +x "$tmp/user_services.sh"

# ---- system_init.sh ----
(
    set +u
    checks=0 fails=0
    logger() { :; }
    BOOT_GUARD_DIRS="$tmp/recovery $tmp/recovery.prev"
    USER_SERVICES="$tmp/user_services.sh"
    MIXPAD_SOURCE_ONLY=1
    # shellcheck source=../system_init.sh
    . "$here/../system_init.sh"

    reset
    boot_guard_begin
    check "no guard installed: normal boot" '[ "$boot_mode" = normal ]'

    reset
    stub_guard "$tmp/recovery" 0 ""
    boot_guard_begin
    check "guard says normal" '[ "$boot_mode" = normal ] && [ "$(calls)" = "boot begin" ]'

    reset
    stub_guard "$tmp/recovery" 3 "the last 5 starts did not reach a healthy state (last: kernel panic in ffmpeg)"
    boot_guard_begin
    check "exit 3: recovery" '[ "$boot_mode" = recovery ]'
    check "reason read from the guard" '[ "$boot_reason" = "the last 5 starts did not reach a healthy state (last: kernel panic in ffmpeg)" ]'
    start_priority_3
    check "recovery starts Recovery Mode with the reason" \
        'grep -q "^recovery Boot loop: the last 5 starts did not reach a healthy state (last: kernel panic in ffmpeg).$" "$tmp/us_calls"'

    reset
    stub_guard "$tmp/recovery" 4 "the last 8 starts did not reach a healthy state (last: kernel panic)"
    boot_guard_begin
    check "exit 4: safe" '[ "$boot_mode" = safe ]'
    start_priority_3
    check "safe mode starts Recovery Mode" 'grep -q "^recovery Safe Mode, boot loop: the last 8 starts" "$tmp/us_calls"'

    reset
    stub_guard "$tmp/recovery" 2 ""
    boot_guard_begin
    check "an old suite without boot (usage, exit 2): normal" '[ "$boot_mode" = normal ] && [ -z "$boot_reason" ]'
    start_priority_3
    check "normal starts the user services" '[ "$(cat "$tmp/us_calls")" = start ]'

    reset
    stub_guard "$tmp/recovery.prev" 3 "x"
    boot_guard_begin
    check "the previous slot is used when the current one is missing" '[ "$boot_mode" = recovery ]'

    reset
    stub_guard "$tmp/recovery" 5 "factory reset requested (web)"
    REBOOT_CMD="touch $tmp/rebooted"
    boot_guard_begin
    check "exit 5: reset" '[ "$boot_mode" = reset ]'
    run_pending_and_reboot
    check "the reset runs, then the device restarts" \
        'grep -q "^factory-reset --run$" "$tmp/calls" && [ -f "$tmp/rebooted" ] && [ "$boot_mode" = rebooting ]'

    reset
    rm -f "$tmp/rebooted"
    stub_guard "$tmp/recovery" 5 "factory reset requested (web)" 1
    boot_guard_begin
    run_pending_and_reboot
    check "a failed reset does not restart" '[ ! -f "$tmp/rebooted" ] && [ "$boot_mode" = recovery ]'
    start_priority_3
    check "a failed reset starts Recovery Mode with the error" \
        'grep -q "^recovery Factory reset failed: cannot erase /userdata/cfg/ui.json: I/O error. Try again from this page.$" "$tmp/us_calls"'

    # The button gate: a stub mixpad_recovery_lcd that answers --boot-gate with an exit code.
    stub_lcd() {
        cat > "$tmp/recovery/mixpad_recovery_lcd" <<EOF
#!/bin/sh
echo "lcd \$*" >> "$tmp/calls"
[ "\$1" = "--boot-gate" ] && exit $1
exit 0
EOF
        chmod +x "$tmp/recovery/mixpad_recovery_lcd"
    }

    reset
    stub_guard "$tmp/recovery" 0 ""
    stub_lcd 0
    boot_gate
    check "button up: normal" '[ "$gate_result" = normal ]'
    boot_guard_begin
    check "button up: plain begin" 'grep -q "^boot begin$" "$tmp/calls"'

    reset
    stub_guard "$tmp/recovery" 0 ""
    stub_lcd 12
    boot_gate
    check "held, then cancelled: normal" '[ "$gate_result" = normal ]'
    boot_guard_begin
    check "cancelled: a plain begin, no reset requested" \
        'grep -q "^boot begin$" "$tmp/calls" && ! grep -q "factory-reset" "$tmp/calls"'

    reset
    stub_guard "$tmp/recovery" 3 "Recovery Mode was requested with the button"
    stub_lcd 10
    boot_gate
    boot_guard_begin
    check "released within 5 s: begin asks for Recovery Mode" 'grep -q "^boot begin --recovery-requested$" "$tmp/calls"'
    check "the screen says it was requested" '[ "$recovery_msg" = "Recovery Mode was requested with the button." ]'

    reset
    stub_guard "$tmp/recovery" 5 "factory reset requested (button)"
    stub_lcd 11
    boot_gate
    check "released after the countdown: a reset is requested" \
        'grep -q "^factory-reset --request --source button$" "$tmp/calls"'
    rm -f "$tmp/rebooted"
    boot_guard_begin
    run_pending_and_reboot
    check "the ERASING screen is shown during the reset" 'grep -q "^lcd --no-stdin --sock  --state ERASING$" "$tmp/calls"'
    check "then the device restarts" '[ -f "$tmp/rebooted" ]'

    # Settings restore (docs/architecture/settings_backup_and_restore.md).
    reset
    rm -f "$tmp/rebooted"
    stub_guard "$tmp/recovery" 5 "settings restore requested (web)" 0 restore
    stub_lcd 0
    boot_guard_begin
    check "a pending restore" '[ "$boot_mode" = reset ] && [ "$boot_pending" = restore ]'
    run_pending_and_reboot
    check "the restore runs alone, under the RESTORING screen" \
        'grep -q "^restore --run$" "$tmp/calls" && ! grep -q "^factory-reset --run$" "$tmp/calls" &&
         grep -q "^lcd --no-stdin --sock  --state RESTORING$" "$tmp/calls"'
    check "then the device restarts" '[ -f "$tmp/rebooted" ] && [ "$boot_mode" = rebooting ]'

    reset
    rm -f "$tmp/rebooted"
    stub_guard "$tmp/recovery" 5 "factory reset and settings restore requested (web)" 0 reset,restore
    stub_lcd 0
    boot_guard_begin
    run_pending_and_reboot
    check "reset first, then restore, one restart" \
        '[ "$(grep -E "^(factory-reset|restore) --run$" "$tmp/calls" | tr "\n" ";")" = "factory-reset --run;restore --run;" ] &&
         [ -f "$tmp/rebooted" ]'
    check "ERASING, then RESTORING" \
        '[ "$(grep "^lcd --no-stdin" "$tmp/calls" | sed "s/.*--state //" | tr "\n" ";")" = "ERASING;RESTORING;" ]'

    reset
    rm -f "$tmp/rebooted"
    stub_guard "$tmp/recovery" 5 "settings restore requested (web)" 0 restore 1
    boot_guard_begin
    run_pending_and_reboot
    check "a failed restore does not restart" '[ ! -f "$tmp/rebooted" ] && [ "$boot_mode" = recovery ]'
    check "it starts Recovery Mode with the error" \
        '[ "$recovery_msg" = "Settings restore failed: the archive is damaged. Try again from this page." ]'

    reset
    rm -f "$tmp/rebooted"
    stub_guard "$tmp/recovery" 5 "factory reset requested (web)" 0
    boot_guard_begin
    check "a guard without the pending line: a factory reset" '[ "$boot_pending" = reset ]'

    # The RTC in UTC: hwclock -w -u, and the stock time script masked for the shutdown, once.
    mkdir -p "$tmp/etc"
    printf '#!/bin/sh\nhwclock -w\n' > "$tmp/etc/S100time_syn.sh"
    : > "$tmp/mounts"
    HWCLOCK="$tmp/hwclock" STOCK_TIME_SCRIPT="$tmp/etc/S100time_syn.sh" PROC_MOUNTS="$tmp/mounts" TMPDIR="$tmp"
    printf '#!/bin/sh\necho "hwclock $*" >> "%s"\n' "$tmp/calls" > "$tmp/hwclock"
    chmod +x "$tmp/hwclock"
    mount() { echo "mount $*" >> "$tmp/calls"; echo "x $3 none bind 0 0" >> "$tmp/mounts"; }
    reset
    keep_rtc_in_utc
    check "the RTC written in UTC" 'grep -q "^hwclock -w -u$" "$tmp/calls"'
    check "the stock script masked" 'grep -q "^mount --bind $tmp/S100time_syn.sh $tmp/etc/S100time_syn.sh$" "$tmp/calls"'
    check "by a script that does nothing" '! grep -q "^hwclock" "$tmp/S100time_syn.sh"'
    reset
    keep_rtc_in_utc
    check "masked only once" '! grep -q "^mount" "$tmp/calls"'
    unset -f mount

    reset
    stub_guard "$tmp/recovery" 0 ""
    BOOT_GUARD_BACKSTOP_SECONDS=0
    boot_guard_backstop
    n=0
    while [ "$n" -lt 50 ] && ! grep -q "boot healthy" "$tmp/calls"; do
        sleep 0.1
        n=$((n + 1))
    done
    check "the backstop reports a healthy boot" 'grep -q "^boot healthy$" "$tmp/calls"'

    # The D-Bus policy shipped in /oem reaches /etc/dbus-1/system.d, and the bus reloads it, only when it changed.
    mount() { echo "mount $*" >> "$tmp/calls"; }
    mkdir -p "$tmp/bin"
    printf '#!/bin/sh\necho "dbus-send $*" >> "%s/calls"\n' "$tmp" > "$tmp/bin/dbus-send"
    chmod +x "$tmp/bin/dbus-send"
    saved_path=$PATH
    PATH="$tmp/bin:$PATH"
    DBUS_POLICY_SRC="$tmp/oem/dbus/org.mixpad.conf"
    DBUS_POLICY_DST="$tmp/etc/dbus-1/system.d/org.mixpad.conf"
    PROC_MOUNTS="$tmp/mounts"
    mkdir -p "$tmp/oem/dbus"
    echo '<busconfig>new</busconfig>' > "$DBUS_POLICY_SRC"
    echo '/dev/block/by-name/rootfs_data /overlay ext2 ro,relatime 0 0' > "$PROC_MOUNTS"

    reset
    sync_dbus_policy
    check "a new policy is installed" 'cmp -s "$DBUS_POLICY_SRC" "$DBUS_POLICY_DST" && [ ! -e "$DBUS_POLICY_DST.tmp" ]'
    check "readable by the bus" '[ "$(stat -c %a "$DBUS_POLICY_DST")" = 644 ]'
    check "the bus reloads it" 'grep -q "ReloadConfig" "$tmp/calls"'
    check "/overlay writable for the copy, then read-only again" \
        '[ "$(grep "^mount" "$tmp/calls" | tr "\n" "|")" = "mount -o remount,rw /overlay|mount -o remount,ro /overlay|" ]'

    reset
    sync_dbus_policy
    check "the same policy: nothing written, no reload, no remount" '[ ! -s "$tmp/calls" ]'

    reset
    echo '/dev/block/by-name/rootfs_data /overlay ext2 rw,relatime 0 0' > "$PROC_MOUNTS"
    echo '<busconfig>newer</busconfig>' > "$DBUS_POLICY_SRC"
    sync_dbus_policy
    check "a writable /overlay is left as it is" '! grep -q "^mount" "$tmp/calls" && cmp -s "$DBUS_POLICY_SRC" "$DBUS_POLICY_DST"'

    reset
    rm -f "$DBUS_POLICY_SRC"
    sync_dbus_policy
    check "no policy in /oem (an older package): nothing done" '[ ! -s "$tmp/calls" ] && grep -q newer "$DBUS_POLICY_DST"'

    reset
    echo '<busconfig>newest</busconfig>' > "$DBUS_POLICY_SRC"
    chmod 555 "$tmp/etc/dbus-1/system.d"
    sync_dbus_policy 2>/dev/null
    chmod 755 "$tmp/etc/dbus-1/system.d"
    if [ "$(id -u)" != 0 ]; then
        check "a failed copy: the old policy stays, no reload" \
            'grep -q newer "$DBUS_POLICY_DST" && ! grep -q ReloadConfig "$tmp/calls" && [ ! -e "$DBUS_POLICY_DST.tmp" ]'
    fi

    # S50dropbear shipped in /oem reaches /etc/init.d, and is restarted, only when it changed and parses.
    REMOTE_ACCESS_SRC="$tmp/oem/init.d/S50dropbear"
    REMOTE_ACCESS_DST="$tmp/etc/init.d/S50dropbear"
    mkdir -p "$tmp/oem/init.d" "$tmp/etc/init.d"
    printf '#!/bin/sh\necho "old $1" >> "%s/calls"\n' "$tmp" > "$REMOTE_ACCESS_DST"
    chmod 755 "$REMOTE_ACCESS_DST"
    cp "$REMOTE_ACCESS_DST" "$tmp/S50.old"
    printf '#!/bin/sh\necho "new $1" >> "%s/calls"\n' "$tmp" > "$tmp/S50.new"
    echo '/dev/block/by-name/rootfs_data /overlay ext2 ro,relatime 0 0' > "$PROC_MOUNTS"

    reset
    sync_remote_access
    check "no S50dropbear in /oem (an older package): nothing done" \
        '[ ! -s "$tmp/calls" ] && cmp -s "$tmp/S50.old" "$REMOTE_ACCESS_DST"'

    printf '#!/bin/sh\nif true; then\n' > "$REMOTE_ACCESS_SRC"
    sync_remote_access
    check "a script that does not parse is refused: the old one stays, not restarted" \
        '[ ! -s "$tmp/calls" ] && cmp -s "$tmp/S50.old" "$REMOTE_ACCESS_DST"'

    cp "$tmp/S50.new" "$REMOTE_ACCESS_SRC"
    if [ "$(id -u)" != 0 ]; then
        chmod 555 "$tmp/etc/init.d"
        sync_remote_access 2>/dev/null
        chmod 755 "$tmp/etc/init.d"
        check "a failed copy: the old one stays, not restarted, /overlay read-only again" \
            'cmp -s "$tmp/S50.old" "$REMOTE_ACCESS_DST" && [ ! -e "$REMOTE_ACCESS_DST.tmp" ] &&
             ! grep -qE "^(old|new) " "$tmp/calls" && [ "$(tail -n 1 "$tmp/calls")" = "mount -o remount,ro /overlay" ]'
    fi

    reset
    sync_remote_access
    check "a new version is installed, executable" \
        'cmp -s "$REMOTE_ACCESS_SRC" "$REMOTE_ACCESS_DST" && [ "$(stat -c %a "$REMOTE_ACCESS_DST")" = 755 ]'
    check "then restarted, with /overlay read-only again" \
        '[ "$(tr "\n" "|" < "$tmp/calls")" = "mount -o remount,rw /overlay|mount -o remount,ro /overlay|new restart|" ]'

    reset
    sync_remote_access
    check "the same version: nothing written, not restarted" '[ ! -s "$tmp/calls" ]'
    unset -f mount
    PATH=$saved_path

    # No telnet: S50dropbear starts no inetd, and the boot does not wait for one.
    check "nothing starts inetd or expects it" \
        '! grep -nE "sbin/inetd|telnetd|pidof [^)]*inetd" "$here/../S50dropbear" "$here/../system_init.sh"'

    SSH_ACCESS="$tmp/ssh_access"
    rm -f "$SSH_ACCESS"
    check "no SSH setting: not turned off" '! ssh_turned_off'
    echo keys > "$SSH_ACCESS"
    check "keys only: not turned off" '! ssh_turned_off'
    echo off > "$SSH_ACCESS"
    check "SSH turned off" ssh_turned_off

    echo "$checks $fails" > "$tmp/result_system_init"
)
read -r c f < "$tmp/result_system_init" || { c=0; f=1; }
checks=$((checks + c))
fails=$((fails + f))

# ---- S50dropbear: the SSH settings of the web console ----
(
    checks=0 fails=0
    MIXPAD_SOURCE_ONLY=1
    ssh_mode=""
    SSH_ACCESS="$tmp/ssh_access" SHADOW_CUSTOM="$tmp/shadow.custom" SSH_KEYS="$tmp/authorized_keys" SHADOW="$tmp/shadow"
    SSH_DAMAGED="$tmp/ssh_damaged" SHADOW_DEFAULT="$tmp/shadow.default"
    DROPBEAR="$tmp/dropbear" DROPBEAR_PID_FILE="$tmp/dropbear.pid" PROC_NET="$tmp/net"
    # shellcheck source=../S50dropbear
    . "$here/../S50dropbear"
    killall() { echo "killall $*" >> "$tmp/calls"; }
    logger() { :; }
    umount() { :; }
    mount() { cp "$2" "$3"; } # mount --bind FILE OVER
    printf '#!/bin/sh\necho "dropbear $*" >> "%s/calls"\n' "$tmp" > "$DROPBEAR"
    chmod +x "$DROPBEAR"
    mkdir -p "$PROC_NET"
    # tick: one tick of the loop; its calls on one line in $calls.
    tick() {
        : > "$tmp/calls"
        respawned=0
        ssh_tick
        calls=$(tr '\n' '|' < "$tmp/calls")
    }
    listening() { echo "  0: 00000000:0016 00000000:0000 0A 0" > "$PROC_NET/tcp"; }
    dead() { : > "$PROC_NET/tcp"; }
    # good: settings without damage, with a password that is not the default one.
    good_line='root:$1$ab$aaaaaaaaaaaaaaaaaaaaaa:10933:0:99999:7:::'
    good() {
        rm -f "$SSH_ACCESS"
        printf '%s\ndaemon:*:10933:0:99999:7:::\ndbus:*:::::::\n' "$good_line" > "$SHADOW_CUSTOM"
        echo "ecdsa-sha2-nistp256 AAAA$(printf '%0100d' 0) someone" > "$SSH_KEYS"
    }
    # defaults REASON: everything is back to the defaults, and the reason is given.
    defaults() {
        [ "$ssh_mode" = on ] && [ "$(cat "$SHADOW")" = "$DEFAULT_ROOT_LINE" ] && [ "$(cat "$SSH_DAMAGED")" = "$1" ]
    }

    good
    load_ssh_settings
    check "no file: SSH is on, with the owner's password" \
        '[ "$ssh_mode" = on ] && cmp -s "$SHADOW" "$SHADOW_CUSTOM" && [ ! -e "$SSH_DAMAGED" ]'
    listening
    tick
    check "on and listening: nothing done" '[ -z "$calls" ] && [ "$respawned" = 0 ]'
    dead
    tick
    check "on and dead: respawned" '[ "$calls" = "dropbear -R -B -p 22|" ] && [ "$respawned" = 1 ]'

    listening
    echo keys > "$SSH_ACCESS"
    tick
    check "keys only: restarted without passwords" '[ "$calls" = "killall -9 dropbear|dropbear -R -B -s -p 22|" ]'
    tick
    check "keys only: once" '[ -z "$calls" ]'
    dead
    tick
    check "keys only and dead: respawned without passwords" '[ "$calls" = "dropbear -R -B -s -p 22|" ]'

    listening
    echo off > "$SSH_ACCESS"
    tick
    check "off: stopped, sessions too" '[ "$calls" = "killall -9 dropbear|" ] && [ "$respawned" = 0 ]'
    dead
    tick
    check "off: not respawned" '[ -z "$calls" ] && [ "$respawned" = 0 ]'
    start_dropbear nice
    check "off: not started at boot" '[ ! -s "$tmp/calls" ]'

    printf 'of\000\n' > "$SSH_ACCESS"
    tick
    check "damaged while off: SSH is back, with the defaults" \
        '[ "$calls" = "killall -9 dropbear|dropbear -R -B -p 22|" ] && defaults access'
    listening
    tick
    check "still damaged: the sessions are left alone" '[ -z "$calls" ] && defaults access'
    echo keys > "$SSH_ACCESS"
    tick
    check "repaired: applied, with the owner's password" \
        '[ "$ssh_mode" = keys ] && cmp -s "$SHADOW" "$SHADOW_CUSTOM" && [ ! -e "$SSH_DAMAGED" ]'

    for content in "" "on" "OFF\n" " off\n" "off\n\n" "off\noff\n" "offf\n" "keys on\n" "\377\001\n" "-s\n"; do
        good
        # shellcheck disable=SC2059
        printf "$content" > "$SSH_ACCESS"
        load_ssh_settings
        check "access file '$content': the defaults" 'defaults access'
    done
    good
    rm -f "$SSH_ACCESS" && mkdir "$SSH_ACCESS"
    load_ssh_settings
    check "access file that cannot be read: the defaults" 'defaults access'
    rmdir "$SSH_ACCESS"

    for line in "" "root" "root::10933:0:99999:7:::" "root:mixpad:10933:0:99999:7:::" 'root:$1$ab$short:10933:0:99999:7:::' \
        'root:$6$ab$aaaaaaaaaaaaaaaaaaaaaa:10933:0:99999:7:::' 'root:$1$ab$aaaaaaaaaaaaaaaaaaaaaa:10933:0' \
        'root:$1$ab$aaaaaaaaaa?aaaaaaaaaaa:10933:0:99999:7:::' "$good_line
$good_line" "$good_line
# sha256 0000"; do
        good
        echo off > "$SSH_ACCESS"
        printf '%s\n' "$line" > "$SHADOW_CUSTOM"
        load_ssh_settings
        check "password file '$line': the defaults" 'defaults password'
    done
    rm -f "$SHADOW_CUSTOM"
    load_ssh_settings
    check "no password file: the defaults" 'defaults password'
    for line in "$DEFAULT_ROOT_LINE" 'root:*:10933:0:99999:7:::' 'root:!:10933:0:99999:7:::'; do
        printf '%s\n' "$line" > "$SHADOW_CUSTOM"
        check "password file '$line': accepted" 'shadow_ok "$SHADOW_CUSTOM"'
    done

    for line in "" "ssh-ed25519 AAAA$(printf '%0100d' 0)" "ssh-rsa AAAA00" "# ssh-rsa AAAA$(printf '%0100d' 0)"; do
        good
        echo keys > "$SSH_ACCESS"
        echo "$line" > "$SSH_KEYS"
        load_ssh_settings
        check "keys only with the key '$line': the defaults" 'defaults keys'
    done

    echo "$checks $fails" > "$tmp/result_s50"
)
read -r c f < "$tmp/result_s50" || { c=0; f=1; }
checks=$((checks + c))
fails=$((fails + f))

# ---- user_services.sh ----
(
    set +u
    checks=0 fails=0
    logger() { :; }
    running="mixpad_configd mixpad_dimmerd"
    pidof() {
        case " $running " in *" $1 "*) return 0 ;; esac
        return 1
    }
    BOOT_GUARD_DIRS="$tmp/recovery $tmp/recovery.prev"
    MIXPAD_SOURCE_ONLY=1
    # shellcheck source=../user_services.sh
    . "$here/../user_services.sh"

    healthy_calls() { grep -c "^boot healthy$" "$tmp/calls"; }

    reset
    stub_guard "$tmp/recovery" 0 ""
    healthy_reported='' gui_needed=1 webd_needed=1 gui_ok_streak=55 webd_ok_streak=60
    report_healthy_once
    check "UI well for 55 s: not yet" '[ "$(healthy_calls)" = 0 ]'
    gui_ok_streak=60
    report_healthy_once
    check "UI and webd well for 60 s: healthy" '[ "$(healthy_calls)" = 1 ]'
    report_healthy_once
    check "reported once per boot" '[ "$(healthy_calls)" = 1 ]'

    reset
    stub_guard "$tmp/recovery" 0 ""
    healthy_reported='' gui_needed=1 webd_needed=1 gui_ok_streak=60 webd_ok_streak=40
    report_healthy_once
    check "webd not well long enough: not yet" '[ "$(healthy_calls)" = 0 ]'

    reset
    stub_guard "$tmp/recovery" 0 ""
    running="mixpad_configd"
    healthy_reported='' gui_needed=1 webd_needed=1 gui_ok_streak=60 webd_ok_streak=60
    report_healthy_once
    check "mixpad_dimmerd not running: not healthy" '[ "$(healthy_calls)" = 0 ] && [ -z "$healthy_reported" ]'
    running="mixpad_configd mixpad_dimmerd"

    reset
    stub_guard "$tmp/recovery" 0 ""
    healthy_reported='' gui_needed=0 webd_needed=1 gui_ok_streak=0 webd_ok_streak=60
    report_healthy_once
    check "no UI installed: webd alone decides" '[ "$(healthy_calls)" = 1 ]'

    reset
    healthy_reported='' gui_needed=1 webd_needed=1 gui_ok_streak=60 webd_ok_streak=60
    report_healthy_once
    check "no guard installed: nothing fails" '[ "$healthy_reported" = 1 ]'

    echo "$checks $fails" > "$tmp/result_user_services"
)
read -r c f < "$tmp/result_user_services" || { c=0; f=1; }
checks=$((checks + c))
fails=$((fails + f))

echo "boot guard hooks: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
