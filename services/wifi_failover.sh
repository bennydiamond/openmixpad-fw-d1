#!/bin/sh
# /oem/wifi_failover.sh - Continuous Wi-Fi Monitor with 3-Minute Recovery SoftAP Fallback
#
# Behaviors:
# 1. Continuous Health Monitoring:
#    - Monitors link status (wpa_state=COMPLETED, valid IPv4 address, and gateway ping).
# 2. 3-Minute (180s) Grace Period:
#    - If connection drops (router reboot, AP channel hop, interference), the timer starts.
#    - Re-attempts station link every 5 seconds.
#    - If connection recovers within 180s, the timer resets to 0 with zero interruption.
# 3. Emergency SoftAP Failover:
#    - After 180 seconds of continuous outage (or 7 button clicks), tears down station mode.
#    - Spawns hostapd (SSID: MixPad-D1-Recovery, open/no password, Channel 6).
#    - Spawns dnsmasq DHCP & Captive Portal DNS server (10.201.126.1, leasing 10.201.126.50-150).
#    - Spawns mixpad_portal (Port 80 HTTP Captive Portal) and mixpad_ble_improv (BLE Improv).
# 4. Admin Session Protection:
#    - While an administrator PC/phone is connected to the recovery AP, the AP stays online.
# 5. Periodic Self-Healing:
#    - If no client connects to the recovery AP within 3 minutes, it attempts a probe of the main AP.

FAIL_TIMEOUT=180      # 3 minutes continuous outage before raising AP
AP_IDLE_TIMEOUT=180   # 3 minutes idle in AP mode without client before reverting to Station mode
PROBE_INTERVAL=5      # Health check every 5 seconds
RECOVERY_SSID="MixPad-D1-Recovery"
RECOVERY_IP="10.201.126.1"
DHCP_START="10.201.126.50"
DHCP_END="10.201.126.150"
PID_FILE="/var/run/wifi_failover.pid"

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

start_station_mode() {
    log_msg "Switching to Station Mode (connecting to configured AP)..."
    rm -f /tmp/wifi_recovery_ap.pid
    rm -f /tmp/ble_provisioning_active
    killall mixpad_ble_improv 2>/dev/null
    killall -9 hostapd dnsmasq mixpad_ble_improv mixpad_portal 2>/dev/null
    /usr/bin/hcitool -i hci0 cmd 0x08 0x000a 00 >/dev/null 2>&1
    bluetoothctl discoverable off 2>/dev/null
    hciconfig hci0 noscan 2>/dev/null
    # Bring hci0 down and stop bluetoothd in Station mode so Bluetooth is completely off
    hciconfig hci0 down 2>/dev/null
    killall bluetoothd 2>/dev/null
    sleep 1

    # Kill recovery DRM display viewer so /dev/dri/card0 is free for Flutter UI
    killall -9 mixpad_drm_view 2>/dev/null
    fuser -k -9 /dev/dri/card0 /dev/fb0 2>/dev/null
    rm -f /tmp/mixpad_screen.sock
    sleep 1

    # Restart user services & Flutter UI if not running (unless updating or in Recovery Mode)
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
    fi

    ifconfig p2p0 down 2>/dev/null
    ifconfig wlan0 down 2>/dev/null
    sleep 1
    ifconfig wlan0 0.0.0.0 up 2>/dev/null
    sleep 1

    killall -9 wpa_supplicant dhcpcd 2>/dev/null
    /usr/sbin/wpa_supplicant -u -B -i wlan0 -c /userdata/cfg/wpa_supplicant.conf 2>/dev/null
    sleep 2
    if [ -x /oem/apply_network.sh ]; then
        /oem/apply_network.sh
    else
        /sbin/dhcpcd wlan0 -AL -t 30 2>/dev/null &
    fi

    # Ensure mixpad_webd is running on :80/:8080 in Station mode (unless updating or in Recovery Mode)
    if ! update_recovery_active && [ -x /oem/mixpad_webd ] && ! pidof mixpad_webd >/dev/null 2>&1; then
        (
            ulimit -c 0
            export GOMEMLIMIT=16MiB GOGC=50
            exec nice -n 0 /oem/mixpad_webd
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
    killall -9 mixpad_drm_view 2>/dev/null
    fuser -k -9 /dev/dri/card0 /dev/fb0 2>/dev/null
    sleep 1

    # 3. Launch mixpad_drm_view in show mode with recovery screen
    DRM_VIEW_BIN=""
    if [ -x /oem/mixpad_drm_view ]; then
        DRM_VIEW_BIN="/oem/mixpad_drm_view"
    fi

    RECOVERY_RAW=""
    if [ -f /oem/recovery_screen.raw ]; then
        RECOVERY_RAW="/oem/recovery_screen.raw"
    fi

    if [ -n "$DRM_VIEW_BIN" ] && [ -n "$RECOVERY_RAW" ]; then
        $DRM_VIEW_BIN show "$RECOVERY_RAW" >/dev/null 2>&1 &
        log_msg "Recovery screen displayed via $DRM_VIEW_BIN."
    else
        log_msg "ERROR: mixpad_drm_view or recovery_screen.raw not found!"
    fi
}

start_recovery_ap_mode() {
    log_msg "Launching Emergency Recovery Hotspot ($RECOVERY_SSID)..."
    # Tells the UI watchdog in user_services.sh to leave the display and port 80 alone (see
    # is_update_or_recovery_active). Removed again in start_station_mode.
    echo "$$" > /tmp/wifi_recovery_ap.pid
    rm -f /tmp/ble_provisioning_active

    # Forcefully acquire display first so user immediately sees recovery status
    takeover_display_recovery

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

    # Tear down station daemons with SIGKILL so dhcpcd cannot wipe AP IP,
    # release port 80 from mixpad_webd, and tell mixpad_recovery_web to yield :80 (keeping :8080 active).
    killall mixpad_webd 2>/dev/null
    killall -USR1 mixpad_recovery_web 2>/dev/null
    killall -9 wpa_supplicant dhcpcd hostapd dnsmasq 2>/dev/null
    sleep 1

    ifconfig p2p0 down 2>/dev/null
    ifconfig wlan0 down 2>/dev/null
    sleep 1

    mkdir -p /tmp/wifi_ap /var/run/hostapd
    cat << 'EOF' > /tmp/wifi_ap/hostapd.conf
interface=wlan0
ctrl_interface=/var/run/hostapd
ctrl_interface_group=0
ssid=MixPad-D1-Recovery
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

    # 4. Ensure rtk_hciattach & bluetoothd (-C -n -E for BlueZ GATT Manager) are running for BLE Improv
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
    if [ -x /oem/mixpad_ble_improv ]; then
        (
            ulimit -c 0 2>/dev/null
            ulimit -n 256 2>/dev/null
            ulimit -v 49152 2>/dev/null
            exec nice -n 0 /oem/mixpad_ble_improv
        ) &
        ble_pid=$!
        echo 0 > "/proc/$ble_pid/oom_score_adj" 2>/dev/null
    fi

    # 6. Launch HTTP Captive Portal Daemon (Tier 3: 32MB cap, nice 0, oom 0 - prioritized over UI)
    killall -9 mixpad_portal 2>/dev/null
    if [ -x /oem/mixpad_portal ]; then
        (
            ulimit -c 0 2>/dev/null
            ulimit -n 256 2>/dev/null
            ulimit -v 32768 2>/dev/null
            exec nice -n 0 /oem/mixpad_portal
        ) &
        portal_pid=$!
        echo 0 > "/proc/$portal_pid/oom_score_adj" 2>/dev/null
    fi

    log_msg "Emergency Open AP '$RECOVERY_SSID', Captive Portal, and BLE Improv active."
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
    # Ensure captive portal is alive
    if [ -x /oem/mixpad_portal ] && ! pidof mixpad_portal >/dev/null 2>&1; then
        log_msg "Respawning mixpad_portal..."
        (
            ulimit -c 0 2>/dev/null
            ulimit -n 256 2>/dev/null
            ulimit -v 32768 2>/dev/null
            exec nice -n 0 /oem/mixpad_portal
        ) &
    fi
}

has_active_ap_client() {
    # 1. Check associated stations via iw (cfg80211 kernel station list)
    if iw dev wlan0 station dump 2>/dev/null | grep -q '^Station'; then
        return 0
    fi

    # 2. Check via hostapd_cli
    if [ -x "$HOSTAPD_CLI_BIN" ]; then
        sta_cnt=$($HOSTAPD_CLI_BIN -i wlan0 all_sta 2>/dev/null | grep -E '^[0-9a-f]{2}:[0-9a-f]{2}:' | wc -l)
        [ "$sta_cnt" -gt 0 ] && return 0
    fi

    # 3. Check ARP cache for associated clients reachable on wlan0
    arp_cnt=$(arp -an 2>/dev/null | grep -v '<incomplete>' | grep 'wlan0' | wc -l)
    [ "$arp_cnt" -gt 0 ] && return 0

    return 1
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

# Handle direct CLI overrides (signal supervisor daemon if running to avoid race conditions)
case "$1" in
    ap|force_ap)
        if daemon_is_running; then
            touch /tmp/wifi_force_ap
        else
            start_recovery_ap_mode
        fi
        exit 0
        ;;
    sta|station)
        if daemon_is_running; then
            touch /tmp/wifi_force_sta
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
CURRENT_MODE="STA"
FAIL_TIMER=0
AP_IDLE_TIMER=0

# Ensure Bluetooth is powered down in normal Station mode at startup
hciconfig hci0 noscan 2>/dev/null
hciconfig hci0 down 2>/dev/null

# Only re-initialize station daemons if neither wpa_supplicant nor dhcpcd is running
# (At early boot, S36load_wifi_modules and S41dhcpcd have already launched them)
if ! pidof wpa_supplicant >/dev/null 2>&1 || ! pidof dhcpcd >/dev/null 2>&1; then
    if ! is_station_healthy; then
        start_station_mode
    fi
fi

while true; do
    # Sleep in 1s increments so button triggers (/tmp/wifi_force_ap) respond within 1s
    tick=0
    while [ $tick -lt $PROBE_INTERVAL ]; do
        if [ -f /tmp/wifi_force_ap ] || [ -f /tmp/wifi_force_sta ]; then
            break
        fi
        sleep 1
        tick=$((tick + 1))
    done

    # Check for external force AP trigger from button daemon or user
    if [ -f /tmp/wifi_force_ap ]; then
        rm -f /tmp/wifi_force_ap
        log_msg "Immediate Failsafe Triggered (via button or /tmp/wifi_force_ap)!"
        start_recovery_ap_mode
        CURRENT_MODE="AP"
        FAIL_TIMER=0
        AP_IDLE_TIMER=0
        continue
    fi

    # Check for external force STA trigger from captive portal or BLE Improv
    if [ -f /tmp/wifi_force_sta ]; then
        rm -f /tmp/wifi_force_sta
        log_msg "Provisioning complete! Returning to Station Mode..."
        start_station_mode
        CURRENT_MODE="STA"
        FAIL_TIMER=0
        AP_IDLE_TIMER=0
        continue
    fi

    if [ "$CURRENT_MODE" = "STA" ]; then
        # Keep a warm multi-SSID Wi-Fi scan cache in RAM while in Station mode
        if [ ! -s /tmp/wifi_scan_cache.txt ] || [ "$(wc -l < /tmp/wifi_scan_cache.txt 2>/dev/null || echo 0)" -lt 4 ]; then
            /usr/sbin/iw dev wlan0 scan trigger 2>/dev/null
            sleep 2
            /usr/sbin/iw dev wlan0 scan dump 2>/dev/null | grep -E 'SSID:|signal:' > /tmp/wifi_scan_cache.new 2>/dev/null
            if [ -s /tmp/wifi_scan_cache.new ]; then
                mv -f /tmp/wifi_scan_cache.new /tmp/wifi_scan_cache.txt
            fi
        fi

        if is_station_healthy; then
            if [ $FAIL_TIMER -gt 0 ]; then
                log_msg "Wi-Fi link recovered! Resetting failure timer."
                FAIL_TIMER=0
            fi
        else
            FAIL_TIMER=$((FAIL_TIMER + PROBE_INTERVAL))
            log_msg "Wi-Fi disconnected for ${FAIL_TIMER}s / ${FAIL_TIMEOUT}s..."

            # Trigger background reconnect request every 30s during outage
            if [ $((FAIL_TIMER % 30)) -eq 0 ]; then
                wpa_cli -i wlan0 reconnect >/dev/null 2>&1
            fi

            # Check if grace period expired
            if [ $FAIL_TIMER -ge $FAIL_TIMEOUT ]; then
                start_recovery_ap_mode
                CURRENT_MODE="AP"
                FAIL_TIMER=0
                AP_IDLE_TIMER=0
            fi
        fi

    elif [ "$CURRENT_MODE" = "AP" ]; then
        # If BLE Improv is actively testing new station credentials, do not touch wlan0 or dnsmasq!
        if [ -f /tmp/ble_provisioning_active ]; then
            AP_IDLE_TIMER=0
            continue
        fi

        # Keep AP IP, dnsmasq, and captive portal alive
        ensure_ap_services_healthy

        if has_active_ap_client; then
            # Admin client is connected to Recovery AP - protect the session!
            AP_IDLE_TIMER=0
        else
            # No client connected to Recovery AP; track idle time
            AP_IDLE_TIMER=$((AP_IDLE_TIMER + PROBE_INTERVAL))

            # After idle timeout in AP mode, attempt one station retry in case router came back
            if [ $AP_IDLE_TIMER -ge $AP_IDLE_TIMEOUT ]; then
                log_msg "No client connected to Recovery AP for ${AP_IDLE_TIMEOUT}s. Probing primary Wi-Fi..."
                start_station_mode
                CURRENT_MODE="STA"
                FAIL_TIMER=0
                AP_IDLE_TIMER=0
            fi
        fi
    fi
done
