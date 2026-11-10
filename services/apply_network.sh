#!/bin/sh
# /oem/apply_network.sh - Apply network IP mode (DHCP vs Static) from /userdata/cfg/network.json

CONF_FILE="/userdata/cfg/network.json"
CONF_CONTENT=$(cat "$CONF_FILE" 2>/dev/null || true)

get_conf() {
    key="$1"
    def="$2"
    if [ -n "$CONF_CONTENT" ]; then
        val=$(printf '%s\n' "$CONF_CONTENT" | sed -n "s/^[[:space:]]*\"${key}\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\"[,]*[[:space:]]*$/\\1/p" | sed -n '1p')
        [ -n "$val" ] && { echo "$val"; return 0; }
    fi
    echo "$def"
}

DHCP=$(get_conf "dhcp" "true")
IP_ADDR=$(get_conf "ip_address" "")
NETMASK=$(get_conf "netmask" "255.255.255.0")
GATEWAY=$(get_conf "gateway" "")
DNS=$(get_conf "dns" "")
[ -z "$NETMASK" ] && NETMASK="255.255.255.0"

if [ "$DHCP" = "false" ] && [ -n "$IP_ADDR" ]; then
    logger -t mixpad_network -p daemon.notice "Applying Static IP configuration on wlan0: $IP_ADDR netmask $NETMASK gw $GATEWAY dns $DNS" 2>/dev/null || echo "mixpad_network: Static IP $IP_ADDR" > /dev/kmsg 2>/dev/null

    # 1. Stop DHCP client completely so it doesn't fight or overwrite the static IP
    killall -9 dhcpcd 2>/dev/null

    # 2. Configure interface address and netmask
    ifconfig wlan0 "$IP_ADDR" netmask "$NETMASK" up 2>/dev/null

    # 3. Configure default gateway route if provided
    if [ -n "$GATEWAY" ]; then
        route del default dev wlan0 2>/dev/null
        route add default gw "$GATEWAY" dev wlan0 2>/dev/null
    fi

    # 4. Configure DNS nameserver in /tmp/resolv.conf (which /etc/resolv.conf points to)
    if [ -n "$DNS" ]; then
        echo "nameserver $DNS" > /tmp/resolv.conf
    elif [ -n "$GATEWAY" ]; then
        echo "nameserver $GATEWAY" > /tmp/resolv.conf
    fi
else
    logger -t mixpad_network -p daemon.notice "Applying DHCP client configuration on wlan0" 2>/dev/null || echo "mixpad_network: DHCP on wlan0" > /dev/kmsg 2>/dev/null

    # Start or rebind dhcpcd
    if pidof dhcpcd >/dev/null 2>&1; then
        /sbin/dhcpcd -n wlan0 2>/dev/null || /sbin/dhcpcd wlan0 -AL -t 30 2>/dev/null &
    else
        killall -9 dhcpcd 2>/dev/null
        /sbin/dhcpcd wlan0 -AL -t 30 2>/dev/null &
    fi
fi
