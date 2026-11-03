#!/bin/sh
# /oem/wifi_failover.sh - SoftAP Fallback and Station Mode Recovery

RECOVERY_SSID="MixPad-D1-Recovery"
RECOVERY_IP="192.168.4.1"
RECOVERY_NETMASK="255.255.255.0"
DHCP_START="192.168.4.50"
DHCP_END="192.168.4.150"

log_msg() {
    echo "WiFiFailover: $1" > /dev/kmsg 2>/dev/null || logger -t "WiFiFailover" "$1"
}

start_recovery_ap_mode() {
    log_msg "Launching Emergency Recovery Hotspot ($RECOVERY_SSID at $RECOVERY_IP/24)..."

    # Stop station daemons
    killall -9 wpa_supplicant dhcpcd 2>/dev/null
    sleep 1

    # Configure interface with static recovery IP
    ifconfig wlan0 down 2>/dev/null
    sleep 1
    ifconfig wlan0 "$RECOVERY_IP" netmask "$RECOVERY_NETMASK" up 2>/dev/null
    sleep 1

    # Generate hostapd config in RAM
    mkdir -p /tmp/wifi_ap
    cat << 'APCONF' > /tmp/wifi_ap/hostapd.conf
interface=wlan0
driver=nl80211
ssid=MixPad-D1-Recovery
hw_mode=g
channel=6
auth_algs=1
wmm_enabled=0
APCONF

    # Start hostapd
    killall -9 hostapd 2>/dev/null
    /usr/sbin/hostapd -B /tmp/wifi_ap/hostapd.conf 2>/dev/null

    # Start dnsmasq for DHCP leasing on 192.168.4.0/24
    killall -9 dnsmasq 2>/dev/null
    /usr/sbin/dnsmasq \
        --interface=wlan0 \
        --listen-address="$RECOVERY_IP" \
        --dhcp-range="$DHCP_START,$DHCP_END,12h" \
        --dhcp-leasefile=/tmp/dnsmasq.leases \
        --server=8.8.8.8 2>/dev/null

    log_msg "Recovery AP '$RECOVERY_SSID' active at $RECOVERY_IP (SSH on 22, Telnet on 23)."
}

start_station_mode() {
    log_msg "Reverting to Station Mode (connecting to designated AP)..."

    killall -9 hostapd dnsmasq 2>/dev/null
    sleep 1

    ifconfig wlan0 down 2>/dev/null
    sleep 1
    ifconfig wlan0 0.0.0.0 up 2>/dev/null
    sleep 1

    killall -9 wpa_supplicant dhcpcd 2>/dev/null
    /usr/sbin/wpa_supplicant -u -B -i wlan0 -c /userdata/cfg/wpa_supplicant.conf -d &
    sleep 2
    /sbin/dhcpcd -f /etc/dhcpcd.conf &
}

case "$1" in
    ap|start)
        start_recovery_ap_mode
        ;;
    station|sta|stop)
        start_station_mode
        ;;
    *)
        echo "Usage: $0 {ap|station}"
        exit 1
        ;;
esac

exit 0
