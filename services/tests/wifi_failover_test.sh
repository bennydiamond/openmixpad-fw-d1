#!/bin/sh
# Tests of the Wi-Fi supervisor's modes (wifi_failover.sh, docs/architecture/wifi_recovery_and_provisioning.md
# section 6). The script is sourced with MIXPAD_SOURCE_ONLY=1, everything that touches the radio, the screen or
# the clock is replaced by a stub, and supervise_once is driven one pass at a time.
# Run by `scripts/test.sh shell`.
# The variables set here are read by the sourced script's functions.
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

FORCE_AP=$tmp/force_ap FORCE_STA=$tmp/force_sta STATE_FILE=$tmp/state WPA_CONF=$tmp/wpa.conf BLE_ACTIVE=$tmp/ble
PORTAL_CHIME_FLAG=$tmp/portal_chime HOTSPOT_MARKER=$tmp/hotspot.pid CONSOLE_HOTSPOT_FLAG=$tmp/webd_hotspot BT_OWNER_FILE=$tmp/bt_owner RECOVERY_SSID_FILE=$tmp/recovery_ssid IMPROV_NAME_FILE=$tmp/improv_name
# A stand-in for the web console that records how it was started.
WEBD_BIN=$tmp/mixpad_webd
printf '#!/bin/sh\necho "webd $*" >> "%s"\nsleep 60\n' "$tmp/calls" > "$WEBD_BIN"
chmod +x "$WEBD_BIN"
IMPROV_BIN=$tmp/mixpad_ble_improv
printf '#!/bin/sh\necho "improv" >> "%s"\n' "$tmp/calls" > "$IMPROV_BIN"
chmod +x "$IMPROV_BIN"
MIXPAD_SOURCE_ONLY=1
# shellcheck source=../wifi_failover.sh
. "$here/../wifi_failover.sh"

# The world, as the stubs see it.
HEALTHY=1 CLIENT=0 GUI=1 RECOVERY=0 UPTIME=100
log_msg() { :; }
is_station_healthy() { [ "$HEALTHY" = 1 ]; }
has_active_ap_client() { [ "$CLIENT" = 1 ]; }
gui_running() { [ "$GUI" = 1 ]; }
update_recovery_active() { [ "$RECOVERY" = 1 ]; }
uptime_s() { echo "$UPTIME"; }
refresh_scan_cache() { :; }
ensure_ap_services_healthy() { :; }
play_provisioning_chime() { echo chime >> "$tmp/calls"; }
wpa_cli() { echo "wpa_cli $*" >> "$tmp/calls"; }
start_station_mode() { echo station >> "$tmp/calls"; [ "${KEEP_DISPLAY:-0}" = 1 ] && echo keep_display >> "$tmp/calls"; true; echo "$(state mode)" > "$tmp/mode_at_station"; }
start_silent_ap() { echo silent_ap >> "$tmp/calls"; echo "$(state mode)" > "$tmp/mode_at_hotspot"; }
start_full_ap() { echo full_ap >> "$tmp/calls"; echo "$(state mode) ${1:-}" > "$tmp/mode_at_hotspot"; }
release_display() { echo release_display >> "$tmp/calls"; }
show_connected_screen() { echo connected_screen >> "$tmp/calls"; }
show_connecting_screen() { echo connecting_screen >> "$tmp/calls"; }
restore_touch_ui() { echo restore_touch_ui >> "$tmp/calls"; }
WEBD_UP=0
IMPROV_UP=0
pidof() {
    case "$1" in
        mixpad_webd) [ "$WEBD_UP" = 1 ] ;;
        mixpad_ble_improv) [ "$IMPROV_UP" = 1 ] ;;
        *) return 1 ;;
    esac
}
killall() { [ "$1" = mixpad_webd ] && { echo "killall webd" >> "$tmp/calls"; WEBD_UP=0; }; return 0; }
sleep() { :; }

configured() { printf 'ctrl_interface=/var/run/wpa_supplicant\nnetwork={\n\tssid="my-wifi-iot"\n\tpsk="x"\n}\n' > "$WPA_CONF"; }
unconfigured() { printf 'ctrl_interface=/var/run/wpa_supplicant\nupdate_config=1\n' > "$WPA_CONF"; }
fresh() {
    : > "$tmp/calls"
    rm -f "$FORCE_AP" "$FORCE_STA" "$BLE_ACTIVE" "$PORTAL_CHIME_FLAG" "$HOTSPOT_MARKER" "$CONSOLE_HOTSPOT_FLAG"
    HEALTHY=1 CLIENT=0 GUI=1 RECOVERY=0
    configured
    enter_mode "$1"
}
# Runs n passes (PROBE_INTERVAL seconds each).
passes() { n=0; while [ "$n" -lt "$1" ]; do supervise_once; n=$((n + 1)); done; }
state() { sed -n "s/^$1=//p" "$STATE_FILE"; }
called() { grep -qx "$1" "$tmp/calls"; }
# The console starts in the background: wait (at most 5 s) until it has recorded its start, so that a slow start never
# writes into the next test's calls.
console_started() {
    n=0
    until grep -q "^webd" "$tmp/calls"; do
        n=$((n + 1))
        [ "$n" -le 100 ] || return 1
        command sleep 0.05
    done
}
count() { grep -cx "$1" "$tmp/calls"; }

# Connected: nothing happens.
fresh STA
passes 3
check "connected: stays in station" '[ "$CURRENT_MODE" = STA ] && [ "$(state mode)" = sta ] && [ "$(state page)" = 0 ]'
check "connected: no hotspot" '! called silent_ap && ! called full_ap'

# Configured, the router gone: the page at 30 s, the silent hotspot at 180 s.
fresh STA
HEALTHY=0
passes 5
check "25 s: lost, no page yet" '[ "$(state mode)" = lost ] && [ "$(state page)" = 0 ] && [ "$(state hotspot_in)" = 155 ]'
passes 1
check "30 s: the Wi-Fi page" '[ "$(state page)" = 1 ]'
check "reconnect asked every 30 s" '[ "$(count "wpa_cli -i wlan0 reconnect")" = 1 ]'
check "the network named" '[ "$(state network)" = my-wifi-iot ] && [ "$(state configured)" = 1 ]'
passes 29
check "175 s: still no hotspot" '! called silent_ap'
passes 1
check "180 s: the silent hotspot" 'called silent_ap && [ "$CURRENT_MODE" = SILENT_AP ] && [ "$(state mode)" = silent_ap ]'
check "the touch UI is never killed for it" '! called full_ap && ! called release_display'
check "the next try in 180 s" '[ "$(state next_probe)" = 180 ]'

# The router back within the grace period.
fresh STA
HEALTHY=0
passes 10
HEALTHY=1
passes 1
check "recovered: back to sta, no page" '[ "$(state mode)" = sta ] && [ "$(state page)" = 0 ] && ! called silent_ap'

# The silent hotspot tries the network every 180 s, for 30 s.
fresh SILENT_AP
HEALTHY=0
passes 35
check "175 s on the hotspot: no try yet" '! called station && [ "$(state next_probe)" = 5 ]'
passes 1
check "180 s: a try of the network" 'called station && [ "$CURRENT_MODE" = PROBE ] && [ "$(state mode)" = probe ]'
passes 5
check "25 s of try: still trying" '[ "$CURRENT_MODE" = PROBE ] && ! called silent_ap'
passes 1
check "30 s without: back to the silent hotspot" 'called silent_ap && [ "$CURRENT_MODE" = SILENT_AP ]'

fresh SILENT_AP
passes 36
HEALTHY=1
passes 1
check "the network answers: station" '[ "$CURRENT_MODE" = STA ] && [ "$(state mode)" = sta ]'

# Someone on the hotspot: no try while they are connected.
fresh SILENT_AP
HEALTHY=0 CLIENT=1
passes 60
check "a client keeps the hotspot up" '! called station && [ "$CURRENT_MODE" = SILENT_AP ]'

check "a client: no countdown, the state says so" '[ "$(state client)" = 1 ] && [ -z "$(state next_probe)" ]'
CLIENT=0
passes 1
check "the client leaves: the countdown is back, from the start" '[ "$(state client)" = 0 ] && [ "$(state next_probe)" = 175 ]'

# BLE Improv testing credentials: the hotspot is left alone.
fresh SILENT_AP
HEALTHY=0
touch "$BLE_ACTIVE"
passes 60
check "BLE Improv provisioning: no try" '! called station'

# "Try my Wi-Fi now", or a setup just made through the portal or BLE Improv.
fresh SILENT_AP
touch "$FORCE_STA"
passes 1
check "try now: the network at once" 'called station && [ "$CURRENT_MODE" = PROBE ] && [ ! -e "$FORCE_STA" ]'
check "the screen is told before the blocking start" '[ "$(cat "$tmp/mode_at_station")" = probe ]'

# A new or reset device: the silent hotspot at once, and never a try.
fresh STA
unconfigured
HEALTHY=0
passes 1
check "no Wi-Fi configured: the silent hotspot at once" 'called silent_ap && [ "$CURRENT_MODE" = SILENT_AP ]'
check "no page countdown" '[ "$(state configured)" = 0 ] && [ -z "$(state next_probe)" ]'
: > "$tmp/calls"
passes 100
check "nothing to try" '! called station'

# The full mode: 7 presses or the LCD's button, from every mode, first.
for m in STA SILENT_AP PROBE; do
    fresh "$m"
    touch "$FORCE_AP" "$FORCE_STA"
    passes 1
    check "the full mode wins from $m" 'called full_ap && [ "$CURRENT_MODE" = FULL_AP ] && ! called station'
    check "both triggers consumed ($m)" '[ ! -e "$FORCE_AP" ] && [ ! -e "$FORCE_STA" ]'
    check "the state says full_ap ($m)" '[ "$(state mode)" = full_ap ]'
done

# The full mode returns as today: a try of the network after 180 s without a client.
fresh FULL_AP
HEALTHY=0
passes 36
check "full mode, 180 s idle: a try" 'called station && [ "$CURRENT_MODE" = PROBE ]'
fresh FULL_AP
unconfigured
passes 36
check "full mode with no Wi-Fi: the touch UI back, the hotspot kept" \
    'called release_display && ! called station && [ "$CURRENT_MODE" = SILENT_AP ]'

# No touch UI during the silent hotspot: the full mode's screen, so that someone always sees what to do.
fresh SILENT_AP
GUI=0
passes 3
check "15 s without the UI: not yet" '! called full_ap'
passes 1
check "20 s without the UI: the recovery screen" 'called full_ap && [ "$CURRENT_MODE" = FULL_AP ]'
fresh SILENT_AP
GUI=0 RECOVERY=1
passes 10
check "Recovery Mode or an update owns the screen: left alone" '! called full_ap'

# The state is written atomically, with every field.
fresh SILENT_AP
UPTIME=4242
enter_mode SILENT_AP
passes 1
check "state fields" '[ "$(state since)" = 4242 ] && [ "$(state ap_ssid)" = MixPad-D1-Recovery ] && [ "$(state ap_ip)" = 10.201.126.1 ]'
check "no temporary file left" '[ ! -e "$STATE_FILE.tmp" ]'

# The hotspot's name comes from mixpad_configd.
echo "My \$HOME hotspot" > "$RECOVERY_SSID_FILE"
set_setup_names
check "SSID: taken as it is" '[ "$RECOVERY_SSID" = "My \$HOME hotspot" ]'
: > "$RECOVERY_SSID_FILE"
set_setup_names
check "SSID: no name from mixpad_configd" '[ "$RECOVERY_SSID" = MixPad-D1-Recovery ]'
check "SSID: the wait at boot gives up after 10 s" '[ "$(sleep() { printf x; }; wait_setup_names)" = xxxxxxxxxx ]'
echo Kitchen > "$RECOVERY_SSID_FILE"
echo "My \$HOME improv" > "$IMPROV_NAME_FILE"
check "SSID: no wait once it is written" '[ -z "$(sleep() { printf x; }; wait_setup_names)" ]'
fresh STA
echo Kitchen-Recovery > "$RECOVERY_SSID_FILE"
enter_hotspot SILENT_AP
check "SSID: published when the hotspot opens" '[ "$(state ap_ssid)" = Kitchen-Recovery ]'
check "Improv name: published, and given to the daemons" '[ "$(state improv_name)" = "My \$HOME improv" ] && [ "$(sh -c "echo \"\$IMPROV_NAME\"")" = "My \$HOME improv" ]'
echo Bedroom-Recovery > "$RECOVERY_SSID_FILE"
passes 1
check "SSID: unchanged while the hotspot is up" '[ "$(state ap_ssid)" = Kitchen-Recovery ]'
enter_hotspot FULL_AP
check "SSID: the new name at the next opening" '[ "$(state ap_ssid)" = Bedroom-Recovery ]'
rm -f "$RECOVERY_SSID_FILE" "$IMPROV_NAME_FILE"
set_setup_names
check "Improv name: no name from mixpad_configd" '[ "$IMPROV_NAME" = MixPad-D1-Improv ]'

# The web console on the hotspot: HTTPS only (the portal holds port 80), and it stays reachable.
fresh SILENT_AP
WEBD_UP=1
keep_console_for_hotspot
console_started
check "the console is restarted on the hotspot" 'called "killall webd"'
check "without its port-80 redirect" 'grep -qx "webd -port80=false" "$tmp/calls"'
check "and remembered as such" '[ -f "$CONSOLE_HOTSPOT_FLAG" ]'

# Recovery Mode runs its own pages: the console stays off.
fresh SILENT_AP
RECOVERY=1
keep_console_for_hotspot
command sleep 0.2
check "Recovery Mode: the console is not started" '! grep -q "^webd" "$tmp/calls" && [ ! -f "$CONSOLE_HOTSPOT_FLAG" ]'
fresh SILENT_AP
RECOVERY=1 WEBD_UP=0
ensure_console_in_hotspot
command sleep 0.2
check "Recovery Mode: nor restarted" '! grep -q "^webd" "$tmp/calls"'

# A console that died on the hotspot is started again, one that runs is left alone.
fresh SILENT_AP
WEBD_UP=0
ensure_console_in_hotspot
console_started
check "a dead console is restarted on the hotspot" 'grep -qx "webd -port80=false" "$tmp/calls"'
fresh SILENT_AP
WEBD_UP=1
ensure_console_in_hotspot
check "a running console is left alone" '! called "killall webd" && ! grep -q "^webd" "$tmp/calls"'

# Leaving the hotspot: the marker goes, and a console without its redirect is restarted as normal.
fresh SILENT_AP
echo $$ > "$HOTSPOT_MARKER"
: > "$CONSOLE_HOTSPOT_FLAG"
WEBD_UP=1
restore_console_for_station
check "the hotspot marker is removed" '[ ! -e "$HOTSPOT_MARKER" ]'
check "the console is stopped, to start again with its redirect" 'called "killall webd" && [ ! -f "$CONSOLE_HOTSPOT_FLAG" ]'
fresh SILENT_AP
WEBD_UP=1
restore_console_for_station
check "a console that never ran for the hotspot is left alone" '! called "killall webd"'

# Entering a hotspot: the state file says so before the slow start, so that mixpad_btd frees the Bluetooth radio.
fresh STA
HEALTHY=0
passes 36
check "the hotspot mode is published before the hotspot starts" '[ "$(cat "$tmp/mode_at_hotspot")" = silent_ap ]'
fresh STA
touch "$FORCE_AP"
passes 1
check "7 presses in station: full_ap published first, the hotspot brought up" '[ "$(cat "$tmp/mode_at_hotspot")" = "full_ap STA" ] && [ "$CURRENT_MODE" = FULL_AP ]'
fresh SILENT_AP
touch "$FORCE_AP"
passes 1
check "7 presses on the silent hotspot: it is already up" '[ "$(cat "$tmp/mode_at_hotspot")" = "full_ap SILENT_AP" ]'

# The wait for the Bluetooth proxy before Improv: at most 3 s, and only for an owner that is alive.
SLEPT=0
sleep() { SLEPT=$((SLEPT + 1)); }
rm -f "$BT_OWNER_FILE"
wait_bluetooth_released
check "no owner file: no wait" '[ "$SLEPT" = 0 ]'
: > "$BT_OWNER_FILE"
wait_bluetooth_released
check "an empty owner: no wait" '[ "$SLEPT" = 0 ]'
echo "btproxy 999999999" > "$BT_OWNER_FILE"
wait_bluetooth_released
check "an owner that is gone: no wait" '[ "$SLEPT" = 0 ]'
echo "btproxy $$" > "$BT_OWNER_FILE"
wait_bluetooth_released
check "a live owner: 3 s, then Improv anyway" '[ "$SLEPT" = 3 ]'
sleep() { :; }

# BLE Improv on the hotspot: a dead daemon is restarted unless it is actively testing credentials.
fresh SILENT_AP
IMPROV_UP=0
ensure_improv_in_hotspot
wait 2>/dev/null || true
check "a dead BLE Improv is restarted on the hotspot" 'grep -qx "improv" "$tmp/calls"'
fresh SILENT_AP
IMPROV_UP=1
ensure_improv_in_hotspot
wait 2>/dev/null || true
check "a running BLE Improv is left alone" '! grep -qx "improv" "$tmp/calls"'
fresh SILENT_AP
IMPROV_UP=0
touch "$BLE_ACTIVE"
ensure_improv_in_hotspot
wait 2>/dev/null || true
check "BLE Improv testing credentials: not restarted" '! grep -qx "improv" "$tmp/calls"'

# Portal chime: survives FORCE_STA -> start_station_mode, plays when PROBE gets an IP, and is cleared if PROBE fails.
fresh SILENT_AP
HEALTHY=1
touch "$FORCE_STA" "$PORTAL_CHIME_FLAG"
passes 1
check "portal chime flag survives FORCE_STA into PROBE" '[ "$CURRENT_MODE" = PROBE ] && [ -e "$PORTAL_CHIME_FLAG" ] && ! called chime'
passes 1
check "portal chime plays when PROBE gets an IP" 'called chime && [ ! -e "$PORTAL_CHIME_FLAG" ]'

# The chime does not wait for the next 5 s pass: the main loop's 1 s check plays it as soon as the IP is there.
fresh PROBE
touch "$PORTAL_CHIME_FLAG"
HEALTHY=0
portal_chime_check
check "no IP yet: the 1 s check keeps the flag, no chime" '! called chime && [ -e "$PORTAL_CHIME_FLAG" ]'
HEALTHY=1
portal_chime_check
check "IP arrives: the 1 s check plays the chime once" 'called chime && [ ! -e "$PORTAL_CHIME_FLAG" ]'
: > "$tmp/calls"
portal_chime_check
check "the chime does not repeat" '! called chime'
fresh STA
touch "$PORTAL_CHIME_FLAG"
portal_chime_check
check "outside PROBE the 1 s check does nothing" '! called chime && [ -e "$PORTAL_CHIME_FLAG" ]'
fresh PROBE
HEALTHY=0
touch "$PORTAL_CHIME_FLAG"
passes 6
check "portal chime does not play when PROBE times out" '! called chime && [ ! -e "$PORTAL_CHIME_FLAG" ]'
fresh PROBE
HEALTHY=1
passes 1
check "normal PROBE without portal flag does not chime" '! called chime'

# From the full recovery mode, the still image stays and the touch UI is not restarted until the network is confirmed;
# a failed try goes back to the full mode.
fresh FULL_AP
touch "$FORCE_STA" "$PORTAL_CHIME_FLAG"
passes 1
check "full mode try shows the connecting screen" 'called connecting_screen'
check "full mode try: PROBE, display kept, UI not restored" '[ "$CURRENT_MODE" = PROBE ] && called station && called keep_display && ! called restore_touch_ui && ! called release_display'
HEALTHY=0
passes 5
check "full mode try: still no UI while connecting" '[ "$CURRENT_MODE" = PROBE ] && ! called restore_touch_ui'
passes 1
check "full mode try fails: back to the full mode, not the touch UI" '[ "$CURRENT_MODE" = FULL_AP ] && called full_ap && ! called silent_ap && ! called restore_touch_ui && ! called chime'
fresh FULL_AP
touch "$FORCE_STA"
passes 1
HEALTHY=1
passes 1
check "full mode try succeeds: the touch UI comes back only now" 'called restore_touch_ui && [ "$CURRENT_MODE" = STA ]'
fresh FULL_AP
HEALTHY=0
CLIENT=0
passes 36
check "idle full mode probes with the display kept" 'called keep_display && ! called restore_touch_ui'
fresh SILENT_AP
touch "$FORCE_STA"
passes 1
check "a try from the touch-UI hotspot does not keep the display" 'called station && ! called keep_display && ! called connecting_screen'
HEALTHY=0
passes 6
check "a failed try from the touch-UI hotspot returns to it" '[ "$CURRENT_MODE" = SILENT_AP ] && ! called full_ap'

# The "connected" image comes the second the network is confirmed, not at the next pass, and the pass then hands the screen back.
fresh FULL_AP
touch "$FORCE_STA"
passes 1
HEALTHY=0
connected_screen_check; r=$?
check "connected check: nothing while the network is not there" '[ "$r" != 0 ] && ! called connected_screen'
HEALTHY=1
connected_screen_check; r=$?
check "connected check: the image at once" '[ "$r" = 0 ] && called connected_screen && ! called restore_touch_ui'
: > "$tmp/calls"
connected_screen_check; r=$?
check "connected check: only once" '[ "$r" != 0 ] && ! called connected_screen'
passes 1
check "the next pass shows it and gives the screen back" 'called connected_screen && called restore_touch_ui && [ "$CURRENT_MODE" = STA ]'
fresh SILENT_AP
touch "$FORCE_STA"
passes 1
connected_screen_check; r=$?
check "connected check: not for a try that kept the touch UI" '[ "$r" != 0 ] && ! called connected_screen'

echo "wifi supervisor: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
