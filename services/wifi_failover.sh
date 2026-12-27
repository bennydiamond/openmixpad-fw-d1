#!/bin/sh
# /oem/wifi_failover.sh - Wi-Fi supervisor: station, setup hotspot, and the full recovery hotspot
#
# The modes (docs/architecture/wifi_recovery_and_provisioning.md, section 6):
#   STA        connected, or reconnecting ("lost") after an outage. From 30 s of outage the LCD shows a
#              Wi-Fi page; after 180 s the setup hotspot opens silently.
#   SILENT_AP  the setup hotspot (SSID <hostname>-Recovery or the user's, captive portal, BLE Improv) with the touch UI
#              kept. Entered at once when no Wi-Fi is configured (a new or reset device). With a network
#              configured and nobody on the hotspot, it tries the network every 180 s (PROBE).
#   PROBE      the configured network tried for 30 s; back to SILENT_AP if it does not connect.
#   FULL_AP    today's recovery: the same hotspot, the touch UI killed and a still image shown. The last
#              resort, entered only by 7 button presses or the setup button of the LCD (/tmp/wifi_force_ap),
#              checked every second and winning over every other mode.
# A client connected to the hotspot keeps it up. /tmp/wifi_force_sta (the portal or BLE Improv after a setup,
# or "Try my Wi-Fi now") tries the network at once. /tmp/wifi_setup_state tells mixpad_uid the mode.

FAIL_TIMEOUT=180      # outage before the setup hotspot opens (silently)
LOST_PAGE_AFTER=30    # outage before the LCD shows the Wi-Fi page
AP_IDLE_TIMEOUT=180   # with nobody on the hotspot, how often the configured network is tried
PROBE_TIMEOUT=30      # how long one try of the configured network lasts
GUI_MISSING_TIMEOUT=20 # in SILENT_AP, the touch UI gone this long: the full mode's screen instead
PROBE_INTERVAL=5      # Health check every 5 seconds
RECOVERY_IP="10.201.126.1"
DHCP_START="10.201.126.50"
DHCP_END="10.201.126.150"
PID_FILE="/var/run/wifi_failover.pid"
# Tests set these.
WEBD_BIN=${WEBD_BIN:-/oem/mixpad_webd}
IMPROV_BIN=${IMPROV_BIN:-/oem/mixpad_ble_improv}
PORTAL_BIN=${PORTAL_BIN:-/oem/mixpad_portal}
HOTSPOT_MARKER=${HOTSPOT_MARKER:-/tmp/wifi_setup_ap.pid}      # the setup hotspot is up (any mode): the console's "AP mode"
CONSOLE_HOTSPOT_FLAG=${CONSOLE_HOTSPOT_FLAG:-/tmp/wifi_webd_hotspot} # the console runs without its port-80 redirect
FORCE_AP=${FORCE_AP:-/tmp/wifi_force_ap}
FORCE_STA=${FORCE_STA:-/tmp/wifi_force_sta}
STATE_FILE=${STATE_FILE:-/tmp/wifi_setup_state}
WPA_CONF=${WPA_CONF:-/userdata/cfg/wpa_supplicant.conf}
BLE_ACTIVE=${BLE_ACTIVE:-/tmp/ble_provisioning_active}
PORTAL_CHIME_FLAG=${PORTAL_CHIME_FLAG:-/tmp/wifi_portal_chime}
VIEWER_MULTI=${VIEWER_MULTI:-/tmp/wifi_viewer_multi}  # present while mixpad_drm_view shows the recovery, connecting and connected images
RECOVERY_SSID_FILE=${RECOVERY_SSID_FILE:-/tmp/recovery_ssid}  # the hotspot's name, written by mixpad_configd
IMPROV_NAME_FILE=${IMPROV_NAME_FILE:-/tmp/improv_name}        # the name of BLE Improv, likewise
BT_OWNER_FILE=${BT_OWNER_FILE:-/tmp/bt_owner}  # who else holds the Bluetooth radio: "btproxy <pid>" (mixpad_btd), or empty

# The hotspot must open even when mixpad_configd never ran: it then has fixed names.
# IMPROV_NAME is exported for mixpad_ble_improv and mixpad_portal.
set_setup_names() {
    RECOVERY_SSID=$(head -n 1 "$RECOVERY_SSID_FILE" 2>/dev/null)
    [ -n "$RECOVERY_SSID" ] || RECOVERY_SSID="MixPad-D1-Recovery"
    IMPROV_NAME=$(head -n 1 "$IMPROV_NAME_FILE" 2>/dev/null)
    [ -n "$IMPROV_NAME" ] || IMPROV_NAME="MixPad-D1-Improv"
    export IMPROV_NAME
}
set_setup_names

# At boot mixpad_configd may still be starting: gives it up to 10 s to write the names.
wait_setup_names() {
    tries=0
    while { [ ! -s "$RECOVERY_SSID_FILE" ] || [ ! -s "$IMPROV_NAME_FILE" ]; } && [ "$tries" -lt 10 ]; do
        sleep 1
        tries=$((tries + 1))
    done
}

# Locate binaries across standard and ROM paths
find_bin() {
    for p in "/rom/usr/sbin/$1" "/usr/sbin/$1" "/usr/bin/$1" "/rom/usr/bin/$1" "/sbin/$1" "/bin/$1"; do
        if [ -x "$p" ]; then
            echo "$p"
            return 0
        fi
    done
    which "$1" 2>/dev/null || echo "$1"
}

HOSTAPD_BIN=$(find_bin hostapd)
HOSTAPD_CLI_BIN=$(find_bin hostapd_cli)
DNSMASQ_BIN=$(find_bin dnsmasq)

log_msg() {
    prio="info"
    case "$1" in
        *ERROR*|*error*|*failed*|*Failed*) prio="err" ;;
        *WARN*|*warn*|*Failsafe*|*fallback*|*unreachable*) prio="warning" ;;
    esac
    logger -t "mixpad_wifi_failover" -p "daemon.$prio" "$1" 2>/dev/null || echo "mixpad_wifi_failover: $1" > /dev/kmsg 2>/dev/null
}

is_station_healthy() {
    # 1. Check wpa_supplicant state
    wpa_state=$(wpa_cli -i wlan0 status 2>/dev/null | grep '^wpa_state=' | cut -d= -f2)
    [ "$wpa_state" != "COMPLETED" ] && return 1

    # 2. Check IPv4 address assigned to wlan0
    ip_addr=$(ifconfig wlan0 2>/dev/null | grep 'inet addr:' | awk '{print $2}' | cut -d: -f2)
    [ -z "$ip_addr" ] || [ "$ip_addr" = "$RECOVERY_IP" ] && return 1

    # 3. Check gateway ping (if route exists)
    gw=$(route -n 2>/dev/null | awk '$1=="0.0.0.0" {print $2}')
    if [ -n "$gw" ] && [ "$gw" != "0.0.0.0" ]; then
        ping -c 1 -W 2 "$gw" >/dev/null 2>&1
        return $?
    fi

    return 0
}

update_recovery_active() {
    if pidof mixpad_recovery_web >/dev/null 2>&1; then
        return 0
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
        rm -f /tmp/update_active.pid
    fi
    return 1
}

# Gives the screen back after the full mode's still image. Only then is /dev/dri/card0 freed: the rest of
# the time the touch UI holds it, and freeing it would kill the UI. Removing the marker lets the UI watchdog
# of user_services.sh start the UI again (it keeps mixpad_webd off while the portal holds port 80).
release_display() {
    rm -f /tmp/wifi_recovery_ap.pid "$VIEWER_MULTI"
    if pidof mixpad_drm_view >/dev/null 2>&1; then
        killall -9 mixpad_drm_view 2>/dev/null
        if ! pidof mixpad_gui >/dev/null 2>&1; then
            fuser -k -9 /dev/dri/card0 /dev/fb0 2>/dev/null
        fi
        rm -f /tmp/mixpad_screen.sock
        sleep 1
    fi
}

# Stops the web console and waits until it has let go of its ports: a new one started too soon cannot bind 443.
stop_console() {
    killall mixpad_webd 2>/dev/null
    n=0
    while pidof mixpad_webd >/dev/null 2>&1 && [ "$n" -lt 30 ]; do
        sleep 0.1
        n=$((n + 1))
    done
    if pidof mixpad_webd >/dev/null 2>&1; then
        killall -9 mixpad_webd 2>/dev/null
        sleep 0.3
    fi
}

# The web console on the hotspot (owner's decision, 2026-11-30: no password there). It serves HTTPS on 443; its :80
# redirect is off, because the captive portal holds port 80. Recovery Mode runs its own pages: the console stays off.
keep_console_for_hotspot() {
    [ -x "$WEBD_BIN" ] || return 0
    update_recovery_active && return 0
    stop_console
    : > "$CONSOLE_HOTSPOT_FLAG"
    (
        ulimit -c 0
        export GOMEMLIMIT=16MiB GOGC=50
        exec nice -n 0 "$WEBD_BIN" -port80=false
    ) >/dev/null 2>&1 &
}

# On the hotspot, a console that died is started again (the UI watchdog leaves it alone while the portal runs).
ensure_console_in_hotspot() {
    [ -x "$WEBD_BIN" ] || return 0
    update_recovery_active && return 0
    if ! pidof mixpad_webd >/dev/null 2>&1; then
        log_msg "Restarting the web console on the hotspot..."
        keep_console_for_hotspot
    fi
}

# Leaving the hotspot: a console that ran without its :80 redirect is restarted as normal.
restore_console_for_station() {
    rm -f "$HOTSPOT_MARKER"
    [ -f "$CONSOLE_HOTSPOT_FLAG" ] || return 0
    rm -f "$CONSOLE_HOTSPOT_FLAG"
    stop_console
}

# Gives the screen back to the touch UI: starts the UI while mixpad_drm_view holds the CRTC active
# (master dropped), waits briefly for the first page flip, then frees the old viewer.
restore_touch_ui() {
    rm -f /tmp/wifi_recovery_ap.pid "$VIEWER_MULTI"
    if ! update_recovery_active && ! pidof mixpad_gui >/dev/null 2>&1; then
        if [ -x /oem/user_services.sh ]; then
            /oem/user_services.sh start &
        elif [ -x /userdata/flutter_gui/mixpad_gui ]; then
            (
                cd /userdata/flutter_gui
                export LD_LIBRARY_PATH=/userdata/flutter_gui/bundle/lib:$LD_LIBRARY_PATH
                export FLUTTER_DRM_DEVICE=/dev/dri/card0
                echo 200 > /proc/self/oom_score_adj 2>/dev/null
                exec nice -n 0 /userdata/flutter_gui/mixpad_gui -r 0 -b bundle
            ) 2>&1 | logger -t mixpad_gui -p daemon.warning &
        fi
        if pidof mixpad_drm_view >/dev/null 2>&1; then
            sleep 2
        fi
    fi
    release_display
}

start_station_mode() {
    log_msg "Switching to Station Mode (connecting to configured AP)..."
    rm -f "$BLE_ACTIVE"
    killall mixpad_ble_improv 2>/dev/null
    killall -9 hostapd dnsmasq mixpad_ble_improv mixpad_portal 2>/dev/null
    # Bluetooth tools can hang when bluetoothd is busy: never let one block the supervisor.
    timeout 3 /usr/bin/hcitool -i hci0 cmd 0x08 0x000a 00 >/dev/null 2>&1
    timeout 3 bluetoothctl discoverable off >/dev/null 2>&1
    timeout 3 hciconfig hci0 noscan 2>/dev/null
    # Bring hci0 down and stop bluetoothd in Station mode so Bluetooth is completely off
    timeout 3 hciconfig hci0 down 2>/dev/null
    killall bluetoothd 2>/dev/null
    sleep 1

    # KEEP_DISPLAY=1: a try of the network from the full recovery mode. The still image stays and the touch UI is not
    # restarted until the network is confirmed (restore_touch_ui); a failed try goes back to the full mode.
    if [ "${KEEP_DISPLAY:-0}" != 1 ]; then
        restore_touch_ui
    fi

    ifconfig p2p0 down 2>/dev/null
    ifconfig wlan0 down 2>/dev/null
    sleep 1
    ifconfig wlan0 0.0.0.0 up 2>/dev/null
    sleep 1

    killall -9 wpa_supplicant dhcpcd 2>/dev/null
    /usr/sbin/wpa_supplicant -u -B -i wlan0 -c "$WPA_CONF" 2>/dev/null
    sleep 2
    if [ -x /oem/apply_network.sh ]; then
        /oem/apply_network.sh
    else
        /sbin/dhcpcd wlan0 -AL -t 30 2>/dev/null &
    fi

    # Ensure mixpad_webd is running on :80/:443 in Station mode (unless updating or in Recovery Mode)
    restore_console_for_station
    if ! update_recovery_active && [ -x "$WEBD_BIN" ] && ! pidof mixpad_webd >/dev/null 2>&1; then
        (
            ulimit -c 0
            export GOMEMLIMIT=16MiB GOGC=50
            exec nice -n 0 "$WEBD_BIN"
        ) >/dev/null 2>&1 &
    fi
}

takeover_display_recovery() {
    log_msg "Engaging Screen Orchestrator Recovery Mode..."

    # 1. Ensure display backlight is on and unblanked
    echo 0 > /sys/class/graphics/fb0/blank 2>/dev/null
    for b in /sys/class/backlight/*; do
        [ -d "$b" ] && echo 220 > "$b/brightness" 2>/dev/null
    done

    # 2. Kill Flutter GUI and any previous viewers to free /dev/dri/card0
    killall -9 mixpad_gui 2>/dev/null
    # A viewer of both still images (see show_connecting_screen) is kept: swapping its image does not flicker.
    if [ -f "$VIEWER_MULTI" ] && pidof mixpad_drm_view >/dev/null 2>&1; then
        killall -USR2 mixpad_drm_view 2>/dev/null
        log_msg "Recovery screen displayed (swapped back in the running viewer)."
        return 0
    fi
    rm -f "$VIEWER_MULTI"
    killall -9 mixpad_drm_view 2>/dev/null
    fuser -k -9 /dev/dri/card0 /dev/fb0 2>/dev/null
    sleep 1

    # 3. Launch mixpad_drm_view in show mode with its three built-in images: a try of the network swaps them with SIGUSR2
    # (recovery), SIGUSR1 (connecting) and SIGHUP (connected), and no flicker.
    if [ -x /oem/mixpad_drm_view ]; then
        /oem/mixpad_drm_view show builtin:recovery builtin:connecting builtin:connected >/dev/null 2>&1 &
        : > "$VIEWER_MULTI"
        log_msg "Recovery screen displayed via /oem/mixpad_drm_view."
    else
        log_msg "ERROR: /oem/mixpad_drm_view not found!"
    fi
}

# The full recovery mode: the still image first, so that someone at the device sees it at once, then the
# hotspot (already up when coming from SILENT_AP). Unchanged in substance, and still the last resort.
# start_full_ap [PREVIOUS_MODE]: the hotspot is already up when coming from SILENT_AP.
start_full_ap() {
    log_msg "Launching Emergency Recovery Hotspot ($RECOVERY_SSID), full screen..."
    # Tells the UI watchdog in user_services.sh to leave the display and port 80 alone (see
    # is_update_or_recovery_active). Removed again by release_display.
    echo "$$" > /tmp/wifi_recovery_ap.pid
    rm -f "$BLE_ACTIVE"
    takeover_display_recovery
    if [ "${1:-}" != SILENT_AP ]; then
        bring_up_hotspot
    fi
}

# The setup hotspot with the touch UI kept.
start_silent_ap() {
    log_msg "Opening the setup hotspot ($RECOVERY_SSID) with the touch UI kept..."
    rm -f "$BLE_ACTIVE"
    bring_up_hotspot
}

# enter_hotspot SILENT_AP|FULL_AP: the state file says so first, so that the screen knows and mixpad_btd stops the
# Bluetooth proxy while the hotspot comes up, which takes several seconds.
enter_hotspot() {
    prev=${CURRENT_MODE:-}
    enter_mode "$1"
    set_setup_names # only here: the names stay the ones on the air if the device is renamed meanwhile
    publish_state
    if [ "$1" = FULL_AP ]; then
        start_full_ap "$prev"
    else
        start_silent_ap
    fi
}

# Waits up to 3 s for the Bluetooth proxy to give the radio back (mixpad_btd empties $BT_OWNER_FILE once btproxy
# has stopped and hci0 is down; docs/architecture/ha_bluetooth_proxy_design.md section 6.2). The hotspot has
# priority: after 3 s Improv starts anyway, and its own eviction of Bluetooth socket holders is the backstop. An
# owner whose process is gone does not count.
wait_bluetooth_released() {
    tries=0
    while [ "$tries" -lt 3 ]; do
        owner=$(cat "$BT_OWNER_FILE" 2>/dev/null)
        opid=${owner##* }
        case "$opid" in
            ''|*[!0-9]*) return 0 ;;
        esac
        kill -0 "$opid" 2>/dev/null || return 0
        sleep 1
        tries=$((tries + 1))
    done
    log_msg "Bluetooth still held by $owner after 3 s: starting BLE Improv anyway"
}

# The hotspot, its DHCP and DNS, the captive portal and BLE Improv (BLE Improv runs whenever the hotspot
# is up, and only then). The screen is the caller's business.
bring_up_hotspot() {
    # Pre-cache visible 2.4GHz networks BEFORE bringing wlan0 down
    # (ifconfig wlan0 down flushes the kernel cfg80211 BSS scan cache;
    #  use 'scan trigger' + 'scan dump' so iw never blocks on netlink multicast)
    /usr/sbin/iw dev wlan0 scan trigger 2>/dev/null
    sleep 2
    /usr/sbin/iw dev wlan0 scan dump 2>/dev/null | grep -E 'SSID:|signal:' > /tmp/wifi_scan_cache.new 2>/dev/null
    if [ -s /tmp/wifi_scan_cache.new ]; then
        mv -f /tmp/wifi_scan_cache.new /tmp/wifi_scan_cache.txt
    else
        rm -f /tmp/wifi_scan_cache.new
    fi

    # Tear down station daemons with SIGKILL so dhcpcd cannot wipe AP IP, and tell mixpad_recovery_web to yield :80
    # (keeping :8080 active). The web console restarts without its :80 redirect, so the portal holds port 80 and the
    # console stays reachable on https://$RECOVERY_IP. The marker makes it treat the hotspot as AP mode.
    echo "$$" > "$HOTSPOT_MARKER"
    keep_console_for_hotspot
    killall -USR1 mixpad_recovery_web 2>/dev/null
    killall -9 wpa_supplicant dhcpcd hostapd dnsmasq 2>/dev/null
    sleep 1

    ifconfig p2p0 down 2>/dev/null
    ifconfig wlan0 down 2>/dev/null
    sleep 1

    mkdir -p /tmp/wifi_ap /var/run/hostapd
    cat << EOF > /tmp/wifi_ap/hostapd.conf
interface=wlan0
ctrl_interface=/var/run/hostapd
ctrl_interface_group=0
ssid=$RECOVERY_SSID
hw_mode=g
channel=6
auth_algs=1
ignore_broadcast_ssid=0
wmm_enabled=0
EOF

    # 1. Start hostapd with /dev/urandom to avoid low-entropy hangs
    $HOSTAPD_BIN -B -e /dev/urandom /tmp/wifi_ap/hostapd.conf
    sleep 2

    # 2. Configure IP on wlan0 AFTER hostapd has initialized AP mode
    # (nl80211 driver flushes IP addresses when switching to AP mode)
    ifconfig wlan0 "$RECOVERY_IP" netmask 255.255.255.0 up 2>/dev/null
    sleep 1
    if ! ifconfig wlan0 2>/dev/null | grep -q "inet addr:$RECOVERY_IP"; then
        ifconfig wlan0 "$RECOVERY_IP" netmask 255.255.255.0 up 2>/dev/null
    fi

    # 3. Start dnsmasq DHCP & Captive Portal DNS server
    rm -f /tmp/dnsmasq.leases
    cat << EOF > /tmp/dnsmasq.conf
user=root
interface=wlan0
dhcp-authoritative
listen-address=$RECOVERY_IP
dhcp-range=$DHCP_START,$DHCP_END,255.255.255.0,12h
dhcp-leasefile=/tmp/dnsmasq.leases
dhcp-option=3,$RECOVERY_IP
dhcp-option=6,$RECOVERY_IP
dhcp-option=114,http://$RECOVERY_IP/
address=/#/$RECOVERY_IP
no-resolv
log-dhcp
EOF
    $DNSMASQ_BIN -C /tmp/dnsmasq.conf

    # 4. Ensure rtk_hciattach & bluetoothd (-C -n -E for BlueZ GATT Manager) are running for BLE Improv, once the
    # Bluetooth proxy has let go of the radio
    wait_bluetooth_released
    if ! pidof rtk_hciattach >/dev/null 2>&1; then
        echo 0 > /sys/class/rfkill/rfkill0/state 2>/dev/null
        sleep 1
        echo 1 > /sys/class/rfkill/rfkill0/state 2>/dev/null
        insmod /usr/lib/modules/hci_uart.ko 2>/dev/null
        /usr/bin/rtk_hciattach -n -s 115200 /dev/ttyS1 rtk_h5 >/dev/null 2>&1 &
        sleep 2
    fi
    if ! pidof bluetoothd >/dev/null 2>&1; then
        /usr/libexec/bluetooth/bluetoothd -C -n -E >/dev/null 2>&1 &
        sleep 1
    fi
    hciconfig hci0 down 2>/dev/null
    sleep 1

    # 5. Launch BLE Improv Provisioning Daemon (Tier 3: 48MB cap, nice 0, oom 0 - prioritized over UI)
    killall -9 mixpad_ble_improv 2>/dev/null
    start_improv

    # 6. Launch HTTP Captive Portal Daemon (Tier 3: 32MB cap, nice 0, oom 0 - prioritized over UI)
    killall -9 mixpad_portal 2>/dev/null
    start_portal

    log_msg "Emergency Open AP '$RECOVERY_SSID', Captive Portal, and BLE Improv active."
}

start_improv() {
    [ -x "$IMPROV_BIN" ] || return 0
    (
        ulimit -c 0 2>/dev/null
        ulimit -n 256 2>/dev/null
        ulimit -v 49152 2>/dev/null
        exec nice -n 0 "$IMPROV_BIN"
    ) &
    ble_pid=$!
    echo 0 > "/proc/$ble_pid/oom_score_adj" 2>/dev/null
}

start_portal() {
    [ -x "$PORTAL_BIN" ] || return 0
    (
        ulimit -c 0 2>/dev/null
        ulimit -n 256 2>/dev/null
        ulimit -v 32768 2>/dev/null
        exec nice -n 0 "$PORTAL_BIN"
    ) &
    portal_pid=$!
    echo 0 > "/proc/$portal_pid/oom_score_adj" 2>/dev/null
}

play_provisioning_chime() {
    for wav in /userdata/audio/provisioning_success.wav /oem/config/tts/volume_control_sound.wav /userdata/audio/chime_up.wav; do
        if [ -r "$wav" ]; then
            log_msg "Playing provisioning chime ($wav)..."
            /usr/bin/aplay -D default "$wav" >/dev/null 2>&1 &
            return 0
        fi
    done
    log_msg "No provisioning chime audio file found"
}

# After a setup through the portal, play the chime the second the station has its IP, instead of at the next 5 s
# supervisor pass. Called every second by the main loop; does nothing unless a portal setup is being tried.
portal_chime_check() {
    [ "$CURRENT_MODE" = PROBE ] && [ -f "$PORTAL_CHIME_FLAG" ] || return 0
    is_station_healthy || return 0
    rm -f "$PORTAL_CHIME_FLAG"
    play_provisioning_chime
}

ensure_improv_in_hotspot() {
    [ -f "$BLE_ACTIVE" ] && return 0
    if [ -x "$IMPROV_BIN" ] && ! pidof mixpad_ble_improv >/dev/null 2>&1; then
        log_msg "Respawning mixpad_ble_improv..."
        start_improv
    fi
}

ensure_ap_services_healthy() {
    # Ensure wlan0 keeps its recovery IP
    if ! ifconfig wlan0 2>/dev/null | grep -q "inet addr:$RECOVERY_IP"; then
        log_msg "Restoring $RECOVERY_IP on wlan0..."
        ifconfig wlan0 "$RECOVERY_IP" netmask 255.255.255.0 up 2>/dev/null
    fi
    # Ensure dnsmasq is alive
    if ! pidof dnsmasq >/dev/null 2>&1; then
        log_msg "Respawning dnsmasq..."
        $DNSMASQ_BIN -C /tmp/dnsmasq.conf
    fi
    ensure_console_in_hotspot
    ensure_improv_in_hotspot
    # Ensure captive portal is alive
    if [ -x "$PORTAL_BIN" ] && ! pidof mixpad_portal >/dev/null 2>&1; then
        log_msg "Respawning mixpad_portal..."
        start_portal
    fi
}

has_active_ap_client() {
    have_tool=0
    # 1. Associated stations via iw (cfg80211 kernel station list)
    if command -v iw >/dev/null 2>&1; then
        have_tool=1
        if iw dev wlan0 station dump 2>/dev/null | grep -q '^Station'; then
            return 0
        fi
    fi

    # 2. Associated stations via hostapd_cli
    if [ -x "$HOSTAPD_CLI_BIN" ]; then
        have_tool=1
        sta_cnt=$($HOSTAPD_CLI_BIN -i wlan0 all_sta 2>/dev/null | grep -E '^[0-9a-f]{2}:[0-9a-f]{2}:' | wc -l)
        [ "$sta_cnt" -gt 0 ] && return 0
    fi

    # 3. The ARP cache, only when neither tool exists: its entries outlive the client for minutes, and a device that had
    # left kept the hotspot "busy" forever (no retry of the configured Wi-Fi).
    if [ "$have_tool" = 0 ]; then
        arp_cnt=$(arp -an 2>/dev/null | grep -v '<incomplete>' | grep 'wlan0' | wc -l)
        [ "$arp_cnt" -gt 0 ] && return 0
    fi

    return 1
}

wifi_configured() {
    grep -q '^[[:space:]]*network={' "$WPA_CONF" 2>/dev/null
}

configured_ssid() {
    sed -n 's/^[[:space:]]*ssid="\(.*\)"[[:space:]]*$/\1/p' "$WPA_CONF" 2>/dev/null | head -n 1
}

gui_running() {
    pidof mixpad_gui >/dev/null 2>&1
}

uptime_s() {
    cut -d. -f1 /proc/uptime 2>/dev/null
}

# Keep a warm multi-SSID scan cache in RAM while in Station mode (the captive portal lists it).
refresh_scan_cache() {
    if [ ! -s /tmp/wifi_scan_cache.txt ] || [ "$(wc -l < /tmp/wifi_scan_cache.txt 2>/dev/null || echo 0)" -lt 4 ]; then
        /usr/sbin/iw dev wlan0 scan trigger 2>/dev/null
        sleep 2
        /usr/sbin/iw dev wlan0 scan dump 2>/dev/null | grep -E 'SSID:|signal:' > /tmp/wifi_scan_cache.new 2>/dev/null
        if [ -s /tmp/wifi_scan_cache.new ]; then
            mv -f /tmp/wifi_scan_cache.new /tmp/wifi_scan_cache.txt
        fi
    fi
}

enter_mode() {
    CURRENT_MODE=$1
    MODE_SINCE=$(uptime_s)
    FAIL_TIMER=0
    AP_IDLE_TIMER=0
    PROBE_TIMER=0
    GUI_MISSING=0
    AP_CLIENT=0
    PROBE_RETURN=
    CONNECTED_SHOWN=0
}

# The still image of a try of the network, in place of the recovery screen: the running viewer swaps its image (SIGUSR1).
show_connecting_screen() {
    [ -f "$VIEWER_MULTI" ] && pidof mixpad_drm_view >/dev/null 2>&1 || return 0
    killall -USR1 mixpad_drm_view 2>/dev/null
}

# The network is confirmed while the touch UI is still to load, which takes a few seconds: say so on the still image.
show_connected_screen() {
    [ -f "$VIEWER_MULTI" ] && pidof mixpad_drm_view >/dev/null 2>&1 || return 0
    killall -HUP mixpad_drm_view 2>/dev/null
}

# Called every second by the main loop. Returns 0 (and shows the "connected" image) the moment a try from the full mode
# has its network, so that the loop does not wait for its next 5 s pass to hand the screen back.
connected_screen_check() {
    [ "$CURRENT_MODE" = PROBE ] && [ "$PROBE_RETURN" = FULL_AP ] && [ "$CONNECTED_SHOWN" != 1 ] || return 1
    is_station_healthy || return 1
    CONNECTED_SHOWN=1
    show_connected_screen
    return 0
}

# Tries the configured network. From the full recovery mode the still image stays up and the touch UI is not restarted
# until the network is confirmed: a failed try returns to the full mode (PROBE_RETURN), not to the touch UI.
try_station() {
    if [ "$1" = FULL_AP ]; then
        show_connecting_screen
        KEEP_DISPLAY=1 start_station_mode
    else
        start_station_mode
    fi
    enter_mode PROBE
    [ "$1" = FULL_AP ] && PROBE_RETURN=FULL_AP
    return 0
}

# What mixpad_uid shows: the mode, whether the LCD's Wi-Fi page is due, and the countdowns.
publish_state() {
    mode=sta page=0 next_probe="" hotspot_in=""
    case "$CURRENT_MODE" in
        STA)
            if [ "$FAIL_TIMER" -gt 0 ]; then
                mode=lost
                [ "$FAIL_TIMER" -ge "$LOST_PAGE_AFTER" ] && page=1
                hotspot_in=$((FAIL_TIMEOUT - FAIL_TIMER))
            fi
            ;;
        SILENT_AP)
            mode=silent_ap page=1
            # No countdown while someone is connected: the try waits for them to leave.
            wifi_configured && [ "$AP_CLIENT" != 1 ] && next_probe=$((AP_IDLE_TIMEOUT - AP_IDLE_TIMER))
            ;;
        PROBE) mode=probe page=1 ;;
        FULL_AP) mode=full_ap page=1 ;;
    esac
    configured=0
    wifi_configured && configured=1
    printf 'mode=%s\nsince=%s\npage=%s\nconfigured=%s\nnetwork=%s\nap_ssid=%s\nimprov_name=%s\nap_ip=%s\nnext_probe=%s\nhotspot_in=%s\nclient=%s\n' \
        "$mode" "$MODE_SINCE" "$page" "$configured" "$(configured_ssid)" "$RECOVERY_SSID" "$IMPROV_NAME" "$RECOVERY_IP" \
        "$next_probe" "$hotspot_in" "$AP_CLIENT" > "$STATE_FILE.tmp" && mv -f "$STATE_FILE.tmp" "$STATE_FILE"
}

# One pass of the supervisor, every PROBE_INTERVAL seconds (or at once on a trigger).
supervise_once() {
    # The full recovery mode first, whatever else is going on: the last resort.
    if [ -f "$FORCE_AP" ]; then
        rm -f "$FORCE_AP" "$FORCE_STA"
        log_msg "Immediate Failsafe Triggered (via button or $FORCE_AP)!"
        enter_hotspot FULL_AP
        return
    fi
    # A setup just made through the portal or BLE Improv, or "Try my Wi-Fi now".
    if [ -f "$FORCE_STA" ]; then
        rm -f "$FORCE_STA"
        log_msg "Trying the configured Wi-Fi now..."
        # Tell the screen first: starting the station blocks for several seconds.
        prev=$CURRENT_MODE
        enter_mode PROBE
        publish_state
        try_station "$prev"
        publish_state
        return
    fi

    case "$CURRENT_MODE" in
        STA)
            refresh_scan_cache
            if is_station_healthy; then
                if [ "$FAIL_TIMER" -gt 0 ]; then
                    log_msg "Wi-Fi link recovered! Resetting failure timer."
                    FAIL_TIMER=0
                fi
            elif ! wifi_configured; then
                log_msg "No Wi-Fi configured: opening the setup hotspot"
                enter_hotspot SILENT_AP
            else
                FAIL_TIMER=$((FAIL_TIMER + PROBE_INTERVAL))
                log_msg "Wi-Fi disconnected for ${FAIL_TIMER}s / ${FAIL_TIMEOUT}s..."
                # Trigger background reconnect request every 30s during outage
                if [ $((FAIL_TIMER % 30)) -eq 0 ]; then
                    wpa_cli -i wlan0 reconnect >/dev/null 2>&1
                fi
                if [ "$FAIL_TIMER" -ge "$FAIL_TIMEOUT" ]; then
                    enter_hotspot SILENT_AP
                fi
            fi
            ;;
        PROBE)
            if is_station_healthy; then
                log_msg "Wi-Fi connected."
                if [ -f "$PORTAL_CHIME_FLAG" ]; then
                    rm -f "$PORTAL_CHIME_FLAG"
                    play_provisioning_chime
                fi
                # Only now does the touch UI replace the full mode's screen, which says "connected" while the UI loads.
                if [ "$PROBE_RETURN" = FULL_AP ]; then
                    show_connected_screen
                    restore_touch_ui
                fi
                enter_mode STA
            else
                PROBE_TIMER=$((PROBE_TIMER + PROBE_INTERVAL))
                if [ "$PROBE_TIMER" -ge "$PROBE_TIMEOUT" ]; then
                    rm -f "$PORTAL_CHIME_FLAG"
                    if [ "$PROBE_RETURN" = FULL_AP ]; then
                        log_msg "The configured Wi-Fi did not connect within ${PROBE_TIMEOUT}s: back to the full setup mode"
                        enter_hotspot FULL_AP
                    else
                        log_msg "The configured Wi-Fi did not connect within ${PROBE_TIMEOUT}s: back to the setup hotspot"
                        enter_hotspot SILENT_AP
                    fi
                fi
            fi
            ;;
        SILENT_AP|FULL_AP)
            # BLE Improv is testing new credentials: do not touch wlan0 or dnsmasq.
            if [ -f "$BLE_ACTIVE" ]; then
                AP_IDLE_TIMER=0
                publish_state
                return
            fi
            ensure_ap_services_healthy
            # Someone at the device must always see how to set it up: without the touch UI, the full
            # mode's screen.
            if [ "$CURRENT_MODE" = SILENT_AP ]; then
                if update_recovery_active || gui_running; then
                    GUI_MISSING=0
                else
                    GUI_MISSING=$((GUI_MISSING + PROBE_INTERVAL))
                    if [ "$GUI_MISSING" -ge "$GUI_MISSING_TIMEOUT" ]; then
                        log_msg "The touch UI is gone during the setup hotspot: showing the recovery screen"
                        enter_hotspot FULL_AP
                        return
                    fi
                fi
            fi
            if has_active_ap_client; then
                AP_IDLE_TIMER=0
                AP_CLIENT=1
            else
                AP_CLIENT=0
                AP_IDLE_TIMER=$((AP_IDLE_TIMER + PROBE_INTERVAL))
                if [ "$AP_IDLE_TIMER" -ge "$AP_IDLE_TIMEOUT" ]; then
                    if wifi_configured; then
                        log_msg "No client connected to Recovery AP for ${AP_IDLE_TIMEOUT}s. Probing primary Wi-Fi..."
                        try_station "$CURRENT_MODE"
                    elif [ "$CURRENT_MODE" = FULL_AP ]; then
                        # Nothing to try: the hotspot stays, the touch UI comes back.
                        log_msg "No client connected to Recovery AP for ${AP_IDLE_TIMEOUT}s and no Wi-Fi configured: back to the touch UI"
                        release_display
                        enter_mode SILENT_AP
                    else
                        AP_IDLE_TIMER=0
                    fi
                fi
            fi
            ;;
    esac
    publish_state
}

daemon_is_running() {
    if [ -f "$PID_FILE" ]; then
        old_pid=$(cat "$PID_FILE" 2>/dev/null)
        if [ -n "$old_pid" ] && [ "$old_pid" != "$$" ] && kill -0 "$old_pid" 2>/dev/null; then
            return 0
        fi
    fi
    return 1
}

# Tests source this file for its functions only.
if [ -n "${MIXPAD_SOURCE_ONLY:-}" ]; then
    return 0
fi

# Handle direct CLI overrides (signal supervisor daemon if running to avoid race conditions)
case "$1" in
    ap|force_ap)
        if daemon_is_running; then
            touch "$FORCE_AP"
        else
            enter_hotspot FULL_AP
        fi
        exit 0
        ;;
    sta|station)
        if daemon_is_running; then
            touch "$FORCE_STA"
        else
            start_station_mode
        fi
        exit 0
        ;;
esac

# Ensure single supervisor daemon instance
if daemon_is_running; then
    old_pid=$(cat "$PID_FILE" 2>/dev/null)
    kill -9 "$old_pid" 2>/dev/null
fi
echo "$$" > "$PID_FILE"

# ------------------------------------------------------------------------------
# Main Supervisor Loop
# ------------------------------------------------------------------------------
enter_mode STA

# Ensure Bluetooth is powered down in normal Station mode at startup
hciconfig hci0 noscan 2>/dev/null
hciconfig hci0 down 2>/dev/null

if ! wifi_configured; then
    # A new or reset device: the setup hotspot at once, with the touch UI kept.
    log_msg "No Wi-Fi configured: opening the setup hotspot"
    wait_setup_names
    enter_hotspot SILENT_AP
# Only re-initialize station daemons if neither wpa_supplicant nor dhcpcd is running
# (At early boot, S36load_wifi_modules and S41dhcpcd have already launched them)
elif ! pidof wpa_supplicant >/dev/null 2>&1 || ! pidof dhcpcd >/dev/null 2>&1; then
    if ! is_station_healthy; then
        start_station_mode
    fi
fi
publish_state

while true; do
    # Sleep in 1s increments so button triggers ($FORCE_AP) respond within 1s
    tick=0
    while [ $tick -lt $PROBE_INTERVAL ]; do
        if [ -f "$FORCE_AP" ] || [ -f "$FORCE_STA" ]; then
            break
        fi
        portal_chime_check
        connected_screen_check && break
        sleep 1
        tick=$((tick + 1))
    done
    supervise_once
done
