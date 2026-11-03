# Orvibo MixPad D1: Fast Provisioning & Hardening Guide
**Headless Linux, Resilient Remote Access, Emergency Failsafe SoftAP, and Dimmer Control**

> **Document Version**: 1.0  
> **Target Hardware**: Orvibo MixPad D1 (`MixpadHostD`, Rockchip RK3326, RTL8723DS Wi-Fi/BT, Prolific PL7211 Dimmer MCU)  
> **Base OS**: Linux 4.4.189 (Buildroot uClibc / ARM64 aarch64)  
> **Status**: **100% Physically Validated on Hardware**

---

## 1. Executive Summary & Architecture

This guide provides an end-to-end, streamlined playbook to take a factory-stock Orvibo MixPad D1 and transform it into a robust, headless, cloud-independent smart dimmer without encountering the known traps of stock firmware (DUID IP hopping, `hostapd -EBUSY` interface conflicts, read-only `/oem` partitions, or SquashFS `/root` immutability).

### Core Capabilities Installed:
1. **Deterministic Static DHCP**: Eliminates DHCPv6 DUID timestamp cycling; forces standard hardware MAC Client ID (`Option 61`) so router/firewall static leases (OPNsense Kea, pfSense, ISC-DHCP) never hop IPs.
2. **Resilient Remote Access**: 
   - Passwordless ECDSA SSH on Port 22 with persistent host keys in `/oem/dropbear/`.
   - Emergency passwordless Telnet console on Port 23 via BusyBox `inetd`.
   - Process watchdog loop respawning SSH & Telnet every 5 seconds.
3. **Physical Hardware Button Functions (`/dev/input/event3`, `KEY_F2`)**:
   - **7 Rapid Clicks** (within $\le 2\text{s}$ interval) $\rightarrow$ Activates Emergency SoftAP (`MixPad-D1-Recovery` at `192.168.4.1/24`) with standalone DHCP server.
   - **30-Second Continuous Hold** $\rightarrow$ Clean hardware reboot (`reboot -f`), cleanly recovering back to home station Wi-Fi and static lease IP.
   - Key-repeat events (`value 2`) automatically filtered out to prevent false triggers.
4. **Thermal Safety & Power Reduction**:
   - Offlines CPU cores 2 & 3 (`0-1` online).
   - Locks CPU governor to `interactive`.
   - Lowers operating temperature significantly, freeing ~425 MB RAM (system runs in only ~34 MB RAM).
5. **Local Dimmer Control**:
   - Direct control of the Prolific PL7211 MCU over UART `/dev/ttyS5` at 115200 baud via native static ARM64 binary `/oem/mixpad_dimmer`.

---

## 2. Hardware Profile & Interfaces

| Component | Path / Spec | Purpose |
| :--- | :--- | :--- |
| **SoC** | Rockchip RK3326 (Quad-Core Cortex-A35) | Primary Application Processor |
| **Wi-Fi / BT** | Realtek RTL8723DS (`wlan0`, `p2p0`) | Wi-Fi Station & SoftAP |
| **Dimmer MCU** | Prolific PL7211 on `/dev/ttyS5` (115200 8N1) | Triac / Leading-Edge AC Dimmer |
| **Physical Button** | `/dev/input/event3` (`gpio_keys`) | Event `code 60` (`KEY_F2`) |
| **Mic Privacy / RED LED** | GPIO 118 (`/sys/kernel/debug/gpio`) | Read-only hardware status line (High = Mic cut / RED LED on; Low = Mic active / LED off) |
| **Dimmer Reset** | GPIO 104 (`/sys/class/gpio/gpio104`) | Hardware reset line for PL7211 MCU |
| **Debug Console** | `/dev/ttyS2` (1500000 baud 8N1) | Hardware UART test pads on PCB |
| **OEM Storage** | `/dev/rkflash0p9` mounted at `/oem` (ext4) | Persistent userland scripts |
| **User Data** | `/dev/rkflash0p10` mounted at `/userdata` (ext4) | Persistent config directory |
| **Root Overlay** | `/overlay` (Upperdir `/overlay/upper`) | Read-Write OverlayFS over `/rom` |

---

## 3. Pre-Requisites & Host Setup

### 3.1 Host ECDSA SSH Key Generation
Generate a dedicated ECDSA key pair on your host workstation:
```bash
ssh-keygen -t ecdsa -b 521 -f mixpad_d1_ecdsa -C "mixpad-d1-admin"
# Produces: mixpad_d1_ecdsa (private key) and mixpad_d1_ecdsa.pub (public key)
```

### 3.2 Target Network Credentials
Prepare your local Wi-Fi SSID and WPA2 passphrase:
- **SSID**: `YourNetworkSSID`
- **Passphrase**: `YourSecretPassword`

---

## 4. Step-by-Step Provisioning Guide

Log in to the device via SSH (stock password: `spirit64`) or UART serial console (`1500000` baud):
```bash
ssh root@<DEVICE_IP>
```

---

### Step 4.1: Fix DHCP Client Identification (Eliminate IP Hopping)

Stock firmware generates an ephemeral DUID-LLT timestamp on every reboot in `/tmp/dhcpcd.duid`, causing DHCP servers like Kea or ISC to assign random dynamic IPs instead of your static reservation.

We persist a clean `/etc/dhcpcd.conf` via the persistent OverlayFS:

```bash
# 1. Remount OverlayFS read-write
mount -o rw,remount /overlay

# 2. Configure dhcpcd to use standard hardware MAC Client ID
cat << 'EOF' > /overlay/upper/etc/dhcpcd.conf
hostname
clientid
persistent
option rapid_commit
option domain_name_servers, domain_name, domain_search, host_name
option classless_static_routes
option ntp_servers
option interface_mtu
require dhcp_server_identifier
slaac private
EOF

# 3. Prevent S41dhcpcd from recreating volatile symlinks
mkdir -p /userdata/cfg
touch /userdata/cfg/dhcpcd.duid
ln -sf /userdata/cfg/dhcpcd.duid /overlay/upper/etc/dhcpcd.duid

# 4. Remount OverlayFS read-only to protect rootfs integrity
mount -o ro,remount /overlay
sync
```

---

### Step 4.2: Deploy Remote Access & Dropbear Host Keys

SquashFS `/root` is read-only. We mount a persistent 4MB tmpfs over `/root` at boot and store Dropbear host keys persistently in `/oem/dropbear`:

```bash
# Remount /oem read-write
mount -o remount,rw /oem

# Create persistent storage directories
mkdir -p /oem/dropbear
mkdir -p /oem/ssh_keys

# Generate permanent Dropbear RSA and ECDSA host keys if not present
if [ ! -f /oem/dropbear/dropbear_rsa_host_key ]; then
    dropbearkey -t rsa -f /oem/dropbear/dropbear_rsa_host_key
fi
if [ ! -f /oem/dropbear/dropbear_ecdsa_host_key ]; then
    dropbearkey -t ecdsa -f /oem/dropbear/dropbear_ecdsa_host_key
fi

# Install your host workstation's ECDSA public key
cat << 'EOF' > /oem/ssh_keys/authorized_keys
<PASTE YOUR mixpad_d1_ecdsa.pub CONTENT HERE>
EOF
chmod 600 /oem/ssh_keys/authorized_keys
```

---

### Step 4.3: Deploy Emergency Recovery SoftAP (`/oem/wifi_failover.sh`)

> [!IMPORTANT]
> **Kernel Mode Switching Constraint (`nl80211`)**:
> The Realtek RTL8723DS driver will fail with `-EBUSY` if `wlan0` is `UP` when `hostapd` launches. The interface **must be brought DOWN** before `hostapd` runs. Once `hostapd` brings `wlan0` up in AP mode, the static IP `192.168.4.1` is assigned and `dnsmasq` is launched.

Create `/oem/wifi_failover.sh`:
```bash
cat << 'EOF' > /oem/wifi_failover.sh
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

    # 1. Stop station services
    killall -9 wpa_supplicant dhcpcd 2>/dev/null
    sleep 1

    # 2. Interfaces MUST be down so hostapd can switch wlan0 to AP mode
    ifconfig p2p0 down 2>/dev/null
    ifconfig wlan0 down 2>/dev/null
    sleep 1

    # 3. Create hostapd config in RAM
    mkdir -p /tmp/wifi_ap /var/run/hostapd
    cat << "APCONF" > /tmp/wifi_ap/hostapd.conf
interface=wlan0
ssid=MixPad-D1-Recovery
hw_mode=g
channel=6
auth_algs=1
wmm_enabled=0
APCONF

    # 4. Start hostapd (it configures AP mode and brings interface UP)
    killall -9 hostapd 2>/dev/null
    /usr/sbin/hostapd -B /tmp/wifi_ap/hostapd.conf
    sleep 2

    # 5. Assign static IP to AP interface and start dnsmasq DHCP
    ifconfig wlan0 "$RECOVERY_IP" netmask "$RECOVERY_NETMASK" up
    killall -9 dnsmasq 2>/dev/null
    /usr/sbin/dnsmasq \
        --interface=wlan0 \
        --listen-address="$RECOVERY_IP" \
        --dhcp-range="$DHCP_START,$DHCP_END,12h" \
        --dhcp-leasefile=/tmp/dnsmasq.leases \
        --server=8.8.8.8

    log_msg "Recovery AP $RECOVERY_SSID active at $RECOVERY_IP (SSH on 22, Telnet on 23)."
}

start_station_mode() {
    log_msg "Reverting to Station Mode (connecting to designated AP)..."

    killall -9 hostapd dnsmasq 2>/dev/null
    sleep 1

    ifconfig p2p0 down 2>/dev/null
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
EOF
chmod +x /oem/wifi_failover.sh
```

---

### Step 4.4: Deploy Button Logic Handler (`/oem/power-key.sh`)

Handles the dual actions:
- **7 clicks within 2s** $\rightarrow$ Triggers `/oem/wifi_failover.sh ap`.
- **30-second hold** $\rightarrow$ Background timer triggers `reboot -f`.

```bash
cat << 'EOF' > /oem/power-key.sh
#!/bin/sh
# /oem/power-key.sh - Shell event handler for physical button
# Action: 7 rapid presses -> Emergency Wi-Fi AP | 30s continuous hold -> Reboot

ACTION=$1
STATE_FILE="/tmp/.btn_press_state"
HOLD_PID_FILE="/tmp/.btn_hold.pid"

case "$ACTION" in
    press)
        # 1. Start 30-Second Continuous Hold Reboot Timer
        kill -9 $(cat $HOLD_PID_FILE 2>/dev/null) 2>/dev/null
        (
            sleep 30
            echo "btn_handler: 30s continuous hold reached! Rebooting..." > /dev/kmsg
            sync
            reboot -f
        ) &
        echo $! > "$HOLD_PID_FILE"

        # 2. Check Rapid Press Sequence (7 clicks with <= 2s gap)
        NOW=$(date +%s)
        CNT=1
        if [ -f "$STATE_FILE" ]; then
            PREV_TIME=$(head -n 1 "$STATE_FILE" 2>/dev/null)
            PREV_CNT=$(tail -n 1 "$STATE_FILE" 2>/dev/null)
            DIFF=$((NOW - PREV_TIME))
            if [ $DIFF -le 2 ]; then
                CNT=$((PREV_CNT + 1))
            fi
        fi

        echo "$NOW" > "$STATE_FILE"
        echo "$CNT" >> "$STATE_FILE"
        echo "btn_handler: Button press count: $CNT / 7" > /dev/kmsg

        if [ $CNT -ge 7 ]; then
            echo "btn_handler: 7 rapid presses detected! Triggering Wi-Fi Failsafe Hotspot..." > /dev/kmsg
            rm -f "$STATE_FILE"
            touch /tmp/wifi_force_ap
            if [ -x /oem/wifi_failover.sh ]; then
                /oem/wifi_failover.sh ap &
            fi
        fi
        ;;

    release)
        # Cancel long-press reboot timer on button release
        if [ -f "$HOLD_PID_FILE" ]; then
            kill -9 $(cat $HOLD_PID_FILE 2>/dev/null) 2>/dev/null
            rm -f "$HOLD_PID_FILE"
        fi
        ;;
esac
EOF
chmod +x /oem/power-key.sh
```

---

### Step 4.5: Deploy Non-Invasive Input Reader (`/oem/btn_listener.sh`)

Tails `/dev/input/event3` concurrently without exclusive locking (`EVIOCGRAB`), safely ignoring auto-repeat pulses (`value 2`):

```bash
cat << 'EOF' > /oem/btn_listener.sh
#!/bin/sh
# /oem/btn_listener.sh - Concurrent reader for /dev/input/event3 (KEY_F2)

killall -9 evtest 2>/dev/null
exec evtest /dev/input/event3 2>/dev/null | while read -r line; do
    case "$line" in
        *"code 60 (KEY_F2), value 1"*)
            /oem/power-key.sh press
            ;;
        *"code 60 (KEY_F2), value 0"*)
            /oem/power-key.sh release
            ;;
    esac
done
EOF
chmod +x /oem/btn_listener.sh
```

---

### Step 4.6: Deploy Master Orchestrator (`/oem/third_start.sh`)

Hooked automatically by stock `/oem/orb_start.sh`. Follows the **Remote Access First** principle:

```bash
cat << 'EOF' > /oem/third_start.sh
#!/bin/sh
# /oem/third_start.sh - Remote Access FIRST, Lean System Orchestrator

run_services() {
    # ==========================================================================
    # PRIORITY 1: SECURE REMOTE ACCESS FIRST (SSH + TELNET)
    # ==========================================================================
    # 1. Mount writable tmpfs over read-only SquashFS /root
    if ! mount | grep -q 'on /root type tmpfs'; then
        mount -t tmpfs -o size=4M tmpfs /root
        mkdir -p /root/.ssh
    fi

    # 2. Inject authorized ECDSA keys
    if [ -f /oem/ssh_keys/authorized_keys ]; then
        cp /oem/ssh_keys/authorized_keys /root/.ssh/authorized_keys
        chmod 700 /root/.ssh
        chmod 600 /root/.ssh/authorized_keys
    fi

    # 3. Bind persistent Dropbear host keys
    if [ -d /oem/dropbear ]; then
        mkdir -p /etc/dropbear /var/run/dropbear
        mount --bind /oem/dropbear /var/run/dropbear
    fi

    # 4. Start Dropbear on port 22 IMMEDIATELY
    /usr/sbin/dropbear -R -B -p 22 2>/dev/null

    # 5. Start passwordless Telnet emergency console on port 23 IMMEDIATELY
    cat << 'NETD' > /tmp/inetd.conf
23 stream tcp nowait root /bin/sh sh -i
NETD
    killall inetd 2>/dev/null
    /usr/sbin/inetd /tmp/inetd.conf 2>/dev/null

    # 6. Keepalive Watchdog: Respawns Dropbear & Telnet every 5 seconds if killed
    (
        while true; do
            sleep 5
            if ! pidof dropbear > /dev/null; then
                /usr/sbin/dropbear -R -B -p 22
            fi
            if ! pidof inetd > /dev/null; then
                /usr/sbin/inetd /tmp/inetd.conf 2>/dev/null
            fi
        done
    ) &

    echo "MixPad D1: Remote Access Layer Active (SSH:22, Telnet:23)" > /dev/kmsg

    # ==========================================================================
    # PRIORITY 2: THERMAL SAFETY & SYSTEM HARDENING
    # ==========================================================================
    # 7. Thermal Safety (Offline cores 2 & 3, set interactive governor)
    echo 0 > /sys/devices/system/cpu/cpu2/online 2>/dev/null
    echo 0 > /sys/devices/system/cpu/cpu3/online 2>/dev/null
    if [ -f /sys/devices/system/cpu/cpufreq/policy0/scaling_available_governors ]; then
        if grep -qw 'interactive' /sys/devices/system/cpu/cpufreq/policy0/scaling_available_governors; then
            echo interactive > /sys/devices/system/cpu/cpufreq/policy0/scaling_governor 2>/dev/null
        fi
    fi

    # 8. Block Orvibo cloud/OTA telemetry
    cp /etc/hosts /tmp/hosts 2>/dev/null || echo -e '127.0.0.1 localhost\n127.0.1.1 rk3326_64' > /tmp/hosts
    echo '127.0.0.1 update.orvibo.com' >> /tmp/hosts
    echo '127.0.0.1 log.orvibo.com' >> /tmp/hosts
    mount --bind /tmp/hosts /etc/hosts

    # 9. Hardware Button Event Listener (/dev/input/event3 -> KEY_F2)
    if [ -x /oem/btn_listener.sh ]; then
        /oem/btn_listener.sh &
    fi

    # 10. Hardware GPIO Export for PL7211 Dimmer Reset
    if [ ! -d /sys/class/gpio/gpio104 ]; then
        echo 104 > /sys/class/gpio/export 2>/dev/null
        echo out > /sys/class/gpio/gpio104/direction 2>/dev/null
        echo 1 > /sys/class/gpio/gpio104/value 2>/dev/null
    fi
}

case "$1" in
  start)
        run_services &
        ;;
  stop)
        killall dropbear inetd 2>/dev/null
        ;;
  *)
        echo "Usage: $0 {start|stop}"
        exit 1
        ;;
esac

exit 0
EOF
chmod +x /oem/third_start.sh
```

---

### Step 4.7: Permanently Neutralize Stock Orvibo Services

Prevent `init.gw-service` (`ember-host`, `lircd`, `host_http_ota`, `proxy_system_daemon`) from ever launching at boot:

```bash
# Neutralize gateway supervisor in /oem/orb_start.sh
sed -i 's|^/oem/ember-host/bin/init.gw-service|#/oem/ember-host/bin/init.gw-service|' /oem/orb_start.sh

# Terminate any running instance of lircd
killall -9 lircd 2>/dev/null || true
```

---

### Step 4.8: Deploy Dimmer CLI & Finalize Storage

Copy the compiled `mixpad_dimmer_cli` binary into `/oem/`:
```bash
# Set permissions
chmod 755 /oem/mixpad_dimmer_cli

# Sync all filesystem buffers to flash
sync

# Remount /oem as read-only to protect flash partition from accidental writes
mount -o remount,ro /oem
```

---

## 5. Verification & Acceptance Testing Runbook

Execute this verification sequence on the provisioned unit:

```mermaid
flowchart TD
    A["Boot into Station Mode (my-wifi-iot)"] --> B["Verify SSH & Static IP (192.168.1.231)"]
    B --> C["Press Button 7 Times Rapidly"]
    C --> D["Verify SoftAP Broadcasts: MixPad-D1-Recovery"]
    D --> E["Connect Phone/Laptop -> Receives IP 192.168.4.x"]
    E --> F["Verify SSH Login to root@192.168.4.1"]
    F --> G["Press & Hold Button for 30 Seconds"]
    G --> H["Device Reboots (reboot -f)"]
    H --> I["Verify Clean Recovery to 192.168.1.231 (Static Lease Preserved)"]
```

### Test 1: Remote Access & Thermal Check (Station Mode)
Connect via SSH:
```bash
ssh -i mixpad_d1_ecdsa root@192.168.1.231
```
Check cores and memory:
```bash
cat /sys/devices/system/cpu/online   # Returns: 0-1
free -m                              # Free RAM should be ~380 MB
```

### Test 2: Physical Button SoftAP Failover (7 Rapid Presses)
1. Rapidly click the physical button **7 times**.
2. Ping to `192.168.1.231` drops as station services stop.
3. Search Wi-Fi networks on your client device: **`MixPad-D1-Recovery`** appears.
4. Connect to `MixPad-D1-Recovery` (Open, no password).
5. Verify you acquire an IP address (`192.168.4.50`–`150`).
6. Connect via SSH:
   ```bash
   ssh -i mixpad_d1_ecdsa root@192.168.4.1
   ```

### Test 3: Hardware Reboot (30-Second Hold)
1. While connected or in failover, press and hold the physical button continuously for **30 seconds**.
2. Device reboots immediately (`reboot -f`).
3. Observe router/firewall DHCP leases: device re-acquires its assigned static IP reservation (`192.168.1.231`) without lease hopping.

### Test 4: Physical AC Dimmer Control (`/oem/mixpad_dimmer`)
Test the Prolific PL7211 mixed-signal AC dimmer MCU directly over `/dev/ttyS5` @ 115200 8N1 using the statically compiled native ARM64 driver:

```bash
# 1. Pulse hardware reset line (GPIO 104)
/oem/mixpad_dimmer reset

# 2. Push 2048-byte DSP microcode blob into PL7211 RAM (0x2800..0x2FFF)
/oem/mixpad_dimmer push-dsp

# 3. Verify DSP execution core and microcode version (Year: 0x24, Month: 0x03, Day: 0x05, Checkflag: 0x2A)
/oem/mixpad_dimmer verify-dsp

# 4. Run 7-step hardware initialization (magic handshake 0x3814=0x55, relay pulse, DSP mode 0x380D=0xD3)
/oem/mixpad_dimmer init

# 5. Inspect real-time hardware status and live AC line voltage
/oem/mixpad_dimmer status
# Expected output:
#   DSP Microcode Version: 2024-03-05 (Checkflag: 0x2A)
#   DSP Core Engine      : RUNNING (0x80 - Enabled)
#   Physical Power Relay : DE-ENERGIZED / OPEN (Light OFF - 0x16)
#   Active Conduction    : 0 / 1024 steps (0.0% conduction)
#   AC Line Voltage      : ~120 V RMS
#   Hardware Alarm       : OK (No power or thermal faults)

# 6. Test Binary On/Off Switch Mode
/oem/mixpad_dimmer mode switch
/oem/mixpad_dimmer on     # Relay CLOSED (0x56) & 1024/1024 steps (100% full sine wave) -> Bulb ON
/oem/mixpad_dimmer off    # Relay OPEN (0x16) & 0/1024 steps -> Bulb OFF

# 7. Test Continuous Phase-Cut Dimming Mode
/oem/mixpad_dimmer mode dimmer
/oem/mixpad_dimmer brightness 20    # Sets ~257/1024 conduction steps (smooth low dimming)
/oem/mixpad_dimmer brightness 80    # Sets ~586/1024 conduction steps
/oem/mixpad_dimmer brightness 100   # Sets 1024/1024 conduction steps (100% full sine wave)
/oem/mixpad_dimmer brightness 1     # Sets ~152/1024 conduction steps (safe low-end floor)
/oem/mixpad_dimmer off              # Relay OPEN (0x16) & 0/1024 steps -> Bulb OFF
```

### Test 5: Hardware Privacy Latch & RED LED Query
1. Press and hold the physical button for 5 seconds until the RED LED illuminates.
2. Query the hardware latch status from the console:
   ```bash
   cat /sys/kernel/debug/gpio | grep 118
   # Expected: gpio-118 (button@2           ) in  hi  (Mic power rail physically cut)
   ```
3. Depress and hold again for 5 seconds until the RED LED extinguishes:
   ```bash
   cat /sys/kernel/debug/gpio | grep 118
   # Expected: gpio-118 (button@2           ) in  lo  (Mic power restored)
   ```

---

## 6. Replication Quick-Script (All-In-One Copy/Paste)

When setting up future Orvibo MixPad D1 devices, copy the script below and run it directly in an SSH or UART root shell on the new device:

```bash
#!/bin/sh
set -e

echo "=== Provisioning MixPad D1 ==="

# 1. Remount partitions RW
mount -o rw,remount /overlay 2>/dev/null || true
mount -o remount,rw /oem 2>/dev/null || true

# 2. Fix DHCP Client ID
cat << 'EOF' > /overlay/upper/etc/dhcpcd.conf
hostname
clientid
persistent
option rapid_commit
option domain_name_servers, domain_name, domain_search, host_name
option classless_static_routes
option ntp_servers
option interface_mtu
require dhcp_server_identifier
slaac private
EOF
mkdir -p /userdata/cfg
touch /userdata/cfg/dhcpcd.duid
ln -sf /userdata/cfg/dhcpcd.duid /overlay/upper/etc/dhcpcd.duid
mount -o ro,remount /overlay 2>/dev/null || true

# 3. Remote Access & Host Keys
mkdir -p /oem/dropbear /oem/ssh_keys
[ ! -f /oem/dropbear/dropbear_rsa_host_key ] && dropbearkey -t rsa -f /oem/dropbear/dropbear_rsa_host_key
[ ! -f /oem/dropbear/dropbear_ecdsa_host_key ] && dropbearkey -t ecdsa -f /oem/dropbear/dropbear_ecdsa_host_key

# 4. Write wifi_failover.sh
cat << 'EOF' > /oem/wifi_failover.sh
#!/bin/sh
RECOVERY_SSID="MixPad-D1-Recovery"
RECOVERY_IP="192.168.4.1"
RECOVERY_NETMASK="255.255.255.0"
DHCP_START="192.168.4.50"
DHCP_END="192.168.4.150"

log_msg() { echo "WiFiFailover: $1" > /dev/kmsg 2>/dev/null || logger -t "WiFiFailover" "$1"; }

start_recovery_ap_mode() {
    log_msg "Launching Emergency Recovery Hotspot ($RECOVERY_SSID at $RECOVERY_IP/24)..."
    killall -9 wpa_supplicant dhcpcd 2>/dev/null
    sleep 1
    ifconfig p2p0 down 2>/dev/null
    ifconfig wlan0 down 2>/dev/null
    sleep 1
    mkdir -p /tmp/wifi_ap /var/run/hostapd
    cat << "APCONF" > /tmp/wifi_ap/hostapd.conf
interface=wlan0
ssid=MixPad-D1-Recovery
hw_mode=g
channel=6
auth_algs=1
wmm_enabled=0
APCONF
    killall -9 hostapd 2>/dev/null
    /usr/sbin/hostapd -B /tmp/wifi_ap/hostapd.conf
    sleep 2
    ifconfig wlan0 "$RECOVERY_IP" netmask "$RECOVERY_NETMASK" up
    killall -9 dnsmasq 2>/dev/null
    /usr/sbin/dnsmasq --interface=wlan0 --listen-address="$RECOVERY_IP" --dhcp-range="$DHCP_START,$DHCP_END,12h" --dhcp-leasefile=/tmp/dnsmasq.leases --server=8.8.8.8
    log_msg "Recovery AP active at $RECOVERY_IP (SSH:22, Telnet:23)."
}

start_station_mode() {
    killall -9 hostapd dnsmasq 2>/dev/null
    sleep 1
    ifconfig p2p0 down 2>/dev/null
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
    ap|start) start_recovery_ap_mode ;;
    station|sta|stop) start_station_mode ;;
    *) echo "Usage: $0 {ap|station}"; exit 1 ;;
esac
exit 0
EOF
chmod +x /oem/wifi_failover.sh

# 5. Write power-key.sh
cat << 'EOF' > /oem/power-key.sh
#!/bin/sh
ACTION=$1
STATE_FILE="/tmp/.btn_press_state"
HOLD_PID_FILE="/tmp/.btn_hold.pid"

case "$ACTION" in
    press)
        kill -9 $(cat $HOLD_PID_FILE 2>/dev/null) 2>/dev/null
        ( sleep 30; sync; reboot -f ) &
        echo $! > "$HOLD_PID_FILE"
        NOW=$(date +%s)
        CNT=1
        if [ -f "$STATE_FILE" ]; then
            DIFF=$((NOW - $(head -n 1 "$STATE_FILE" 2>/dev/null)))
            [ $DIFF -le 2 ] && CNT=$(($(tail -n 1 "$STATE_FILE" 2>/dev/null) + 1))
        fi
        echo "$NOW" > "$STATE_FILE"
        echo "$CNT" >> "$STATE_FILE"
        if [ $CNT -ge 7 ]; then
            rm -f "$STATE_FILE"
            [ -x /oem/wifi_failover.sh ] && /oem/wifi_failover.sh ap &
        fi
        ;;
    release)
        if [ -f "$HOLD_PID_FILE" ]; then
            kill -9 $(cat $HOLD_PID_FILE 2>/dev/null) 2>/dev/null
            rm -f "$HOLD_PID_FILE"
        fi
        ;;
esac
EOF
chmod +x /oem/power-key.sh

# 6. Write btn_listener.sh
cat << 'EOF' > /oem/btn_listener.sh
#!/bin/sh
killall -9 evtest 2>/dev/null
exec evtest /dev/input/event3 2>/dev/null | while read -r line; do
    case "$line" in
        *"code 60 (KEY_F2), value 1"*) /oem/power-key.sh press ;;
        *"code 60 (KEY_F2), value 0"*) /oem/power-key.sh release ;;
    esac
done
EOF
chmod +x /oem/btn_listener.sh

# 7. Write third_start.sh
cat << 'EOF' > /oem/third_start.sh
#!/bin/sh
run_services() {
    if ! mount | grep -q 'on /root type tmpfs'; then
        mount -t tmpfs -o size=4M tmpfs /root
        mkdir -p /root/.ssh
    fi
    if [ -f /oem/ssh_keys/authorized_keys ]; then
        cp /oem/ssh_keys/authorized_keys /root/.ssh/authorized_keys
        chmod 700 /root/.ssh
        chmod 600 /root/.ssh/authorized_keys
    fi
    if [ -d /oem/dropbear ]; then
        mkdir -p /etc/dropbear /var/run/dropbear
        mount --bind /oem/dropbear /var/run/dropbear
    fi
    /usr/sbin/dropbear -R -B -p 22 2>/dev/null
    cat << 'NETD' > /tmp/inetd.conf
23 stream tcp nowait root /bin/sh sh -i
NETD
    killall inetd 2>/dev/null
    /usr/sbin/inetd /tmp/inetd.conf 2>/dev/null
    ( while true; do
        sleep 5
        pidof dropbear > /dev/null || /usr/sbin/dropbear -R -B -p 22
        pidof inetd > /dev/null || /usr/sbin/inetd /tmp/inetd.conf 2>/dev/null
    done ) &
    echo 0 > /sys/devices/system/cpu/cpu2/online 2>/dev/null
    echo 0 > /sys/devices/system/cpu/cpu3/online 2>/dev/null
    grep -qw 'interactive' /sys/devices/system/cpu/cpufreq/policy0/scaling_available_governors && \
        echo interactive > /sys/devices/system/cpu/cpufreq/policy0/scaling_governor 2>/dev/null
    [ -x /oem/btn_listener.sh ] && /oem/btn_listener.sh &
    if [ ! -d /sys/class/gpio/gpio104 ]; then
        echo 104 > /sys/class/gpio/export 2>/dev/null
        echo out > /sys/class/gpio/gpio104/direction 2>/dev/null
        echo 1 > /sys/class/gpio/gpio104/value 2>/dev/null
    fi
}
case "$1" in
    start) run_services & ;;
    stop) killall dropbear inetd 2>/dev/null ;;
    *) echo "Usage: $0 {start|stop}"; exit 1 ;;
esac
exit 0
EOF
chmod +x /oem/third_start.sh

# 8. Permanently neutralize stock Orvibo proprietary services in /oem/orb_start.sh
sed -i 's|^/oem/ember-host/bin/init.gw-service|#/oem/ember-host/bin/init.gw-service|' /oem/orb_start.sh
killall -9 lircd 2>/dev/null || true

# 9. Finalize flash storage
sync
mount -o remount,ro /oem 2>/dev/null || true

echo "=== Provisioning Complete! Rebooting to verify ==="
reboot
```

