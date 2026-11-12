# Orvibo MixPad D1: Fast Provisioning & Hardening Guide
**Headless Linux, Resilient Remote Access, Emergency Failsafe SoftAP, and Dimmer Control**

> **Document Version**: 2.0  
> **Target Hardware**: Orvibo MixPad D1 (`MixpadHostD`, Rockchip RK3326, RTL8723DS Wi-Fi/BT, Prolific PL7211 Dimmer MCU)  
> **Base OS**: Linux 4.4.194 (Buildroot glibc 2.29 / ARM64 aarch64)  
> **Status**: **100% Physically Validated on Hardware**

---

## 1. Executive Summary & Architecture

This guide provides an end-to-end, streamlined playbook to take a factory-stock Orvibo MixPad D1 and transform it into a robust, headless, cloud-independent smart dimmer without encountering the known traps of stock firmware (DUID IP hopping, `hostapd -EBUSY` interface conflicts, read-only `/oem` partitions, or SquashFS `/root` immutability).

### Core Capabilities Installed:
1. **Deterministic Static DHCP**: Eliminates DHCPv6 DUID timestamp cycling; forces standard hardware MAC Client ID (`Option 61`) so router/firewall static leases (OPNsense Kea, pfSense, ISC-DHCP) never hop IPs.
2. **Resilient Early-Boot Remote Access (`S50dropbear`, Tier 0 Priority, `nice -15`, `OOM -1000`)**: 
   - Early-boot `/etc/init.d/S50dropbear` overlay starts Dropbear SSH (Port 22), Emergency Telnet (Port 23), and the **5-second Tier 0 Keepalive Watchdog** immediately after `dhcpcd`, completely independent of `S98_lunch_init`.
   - Passwordless ECDSA SSH on Port 22 with persistent host keys in `/oem/dropbear/`.
   - Emergency passwordless Telnet console on Port 23 via BusyBox `inetd` + `/tmp/telnet_sh.sh` (`dd bs=27 count=1` + `socat` PTY wrapper).
   - Continuous 5-second respawn check for Dropbear, Telnet, and USB ADB (`adbd`), done with a single process-table scan per tick. Priorities and OOM-immunity (`-1000`) are re-applied through `proc_limits.sh protect` right after any respawn and otherwise once a minute. (Running `protect` on every tick cost 23–37% of a core for about a second every 5 s and showed up as periodic UI hitches.)
3. **Physical Hardware Button Functions (`/dev/input/event3`, `KEY_F2`) & Automatic Failover**:
   - **7 Rapid Clicks** (within $\le 2\text{s}$ interval) **or 180s Wi-Fi Outage** $\rightarrow$ Activates Emergency Recovery Mode:
     - **Open SoftAP**: `MixPad-D1-Recovery` at `10.201.126.1/24` (DHCP `10.201.126.50–150`).
     - **HTTP Captive Portal (`mixpad_portal`)**: Port 80 captive portal with deduplicated, RSSI-sorted 2.4 GHz Wi-Fi SSID dropdown and on-demand rescan.
     - **Improv Wi-Fi BLE (`mixpad_ble_improv`)**: Advertises `MixPad-D1-Improv` (discoverable **only** in Recovery Mode; evicts any competing Bluetooth processes and shuts `hci0` `DOWN` in Station Mode) for Chrome WebBluetooth (`https://www.improv-wifi.com`) and the Home Assistant Companion App.
     - **5-Minute Idle Auto-Revert**: Automatically exits recovery mode and retries station Wi-Fi if no client connects within 300 seconds.
   - **30-Second Continuous Hold** $\rightarrow$ Clean hardware reboot (`reboot -f`), cleanly recovering back to home station Wi-Fi and static lease IP.
   - Key-repeat events (`value 2`) automatically filtered out to prevent false triggers.
4. **Display UI (`mixpad_gui`) & Recovery Fallback (`mixpad_drm_view`)**:
   - In normal operation, the Flutter touch UI (`/userdata/flutter_gui/mixpad_gui`) renders directly to `/dev/dri/card0` (170×320 via GBM + Mali EGL) and receives D-Bus/IPC state through `mixpad_uid`. During emergency Wi-Fi failover, `wifi_failover.sh` stops `mixpad_gui` and uses `mixpad_drm_view show` to display `/userdata/recovery_screen.raw`.
5. **CPU, Thermal & Memory Footprint**:
   - Keeps all four CPU cores online (`0-3`) so the touch UI can hold 60 fps; thermal protection is the kernel `power_allocator` zone (passive trips at 70 °C / 85 °C). Stock firmware and earlier revisions of this stack offlined cores 2 & 3; the 4-core setup is bench-validated only (~52 °C after UI load), see the warning in [`lean_system_and_boot.md`](../reverse_engineering/lean_system_and_boot.md) §1 item 4.
   - Locks CPU governor to `interactive` (idles at 408 MHz).
   - Removing the stock Orvibo daemons frees ~425 MB RAM (system runs in only ~34 MB RAM) and removes their constant CPU load.
6. **Local Dimmer Control**:
   - Direct control of the Prolific PL7211 MCU over UART `/dev/ttyS0` at 115200 baud via native static ARM64 binary `/oem/mixpad_dimmer`.

---

## 2. Hardware Profile & Interfaces

| Component | Path / Spec | Purpose |
| :--- | :--- | :--- |
| **SoC** | Rockchip RK3326 (Quad-Core Cortex-A35) | Primary Application Processor |
| **Wi-Fi / BT** | Realtek RTL8723DS (`wlan0`, `p2p0`) | Wi-Fi Station & SoftAP |
| **Dimmer MCU** | Prolific PL7211 on `/dev/ttyS5` (115200 8N1) | Triac / Leading-Edge AC Dimmer |
| **Physical Button** | `/dev/input/event3` (`gpio_keys`) | Event `code 60` (`KEY_F2`) |
| **Mic Privacy / RED LED** | GPIO 118 (`/sys/kernel/debug/gpio`) | Read-only hardware status line (High = Mic cut / RED LED on; Low = Mic active / LED off); exposed via `/api/sensors` and `/api/button` as `mic_hardware_muted`. |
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

Log in to the device via SSH (password: `mixpad`) or UART serial console (`1500000` baud):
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

### Step 4.2: Deploy Early-Boot Remote Access (`S50dropbear`), Dropbear Keys & Telnet PTY Wrapper

SquashFS `/root` is read-only. We mount a 4 MB `tmpfs` over `/root` at early boot (`S50dropbear`) and store Dropbear host keys persistently in `/oem/dropbear`:

```bash
# 1. Remount /oem read-write
mount -o remount,rw /oem

# 2. Create persistent storage directories
mkdir -p /oem/dropbear
mkdir -p /oem/ssh_keys

# 3. Generate permanent Dropbear RSA and ECDSA host keys if not present
if [ ! -f /oem/dropbear/dropbear_rsa_host_key ]; then
    dropbearkey -t rsa -f /oem/dropbear/dropbear_rsa_host_key
fi
if [ ! -f /oem/dropbear/dropbear_ecdsa_host_key ]; then
    dropbearkey -t ecdsa -f /oem/dropbear/dropbear_ecdsa_host_key
fi

# 4. Install your host workstation's ECDSA public key
cat << 'EOF' > /oem/ssh_keys/authorized_keys
<PASTE YOUR mixpad_d1_ecdsa.pub CONTENT HERE>
EOF
chmod 600 /oem/ssh_keys/authorized_keys
```

Deploy [`services/S50dropbear`](file:///home/bennyboy/dev/mixpad_rea/services/S50dropbear) directly through the merged `/etc/init.d/S50dropbear` path so SSH and Telnet come up at `S50` (before `S98_lunch_init` / `/oem/orb_start.sh` ever runs):

```bash
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "mount -o remount,rw /overlay"
scp -i mixpad_d1_ecdsa services/S50dropbear root@<DEVICE_IP>:/etc/init.d/S50dropbear
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "chmod 755 /etc/init.d/S50dropbear && sync && mount -o remount,ro /overlay"
```

> [!NOTE]
> **Why `/tmp/telnet_sh.sh` Uses `dd bs=27 count=1` + `socat`**:
> BusyBox on the MixPad D1 was compiled without `telnetd`, so port 23 is served via `inetd` (`23 stream tcp nowait root /tmp/telnet_sh.sh telnet_sh.sh`). When a standard `telnet <IP>` client connects to TCP port 23, it immediately transmits a 27-byte RFC 854 option negotiation burst (`ff fd 03 ... ff fb 22 ff fb 27 ...`) containing literal byte values `0x22` (`"`) and `0x27` (`'`). If `/bin/sh` reads that raw socket directly, it interprets those bytes as an unclosed quote string and traps the user at a `> ` continuation prompt, while client-side line mode echoes every typed character twice (`llss`).
>
> `/tmp/telnet_sh.sh` solves both issues cleanly without custom binaries:
> 1. `dd bs=27 count=1 >/dev/null 2>&1` swallows the initial 27-byte RFC 854 negotiation header sent by `telnet`.
> 2. `exec /usr/bin/socat - EXEC:/bin/sh,pty,stderr,setsid,sigint,sane,echo=0,igncr=1` allocates a real pseudo-terminal (`pty`) with remote echo disabled (`echo=0`, preventing duplicated characters) and carriage returns stripped (`igncr=1`).
> *(Note: Because the wrapper consumes the 27-byte Telnet negotiation header, connect using standard `telnet 192.168.1.231` rather than raw `nc`.)*

---

### Step 4.3: Deploy Emergency Recovery Supervisor (`/oem/wifi_failover.sh`)

> [!IMPORTANT]
> **Kernel Mode Switching & Scan Cache Constraints (`nl80211`)**:
> 1. The Realtek RTL8723DS driver will fail with `-EBUSY` if `wlan0` is `UP` when `hostapd` launches. Additionally, bringing `wlan0` down flushes the kernel's `cfg80211` BSS scan table, and synchronous `iw dev wlan0 scan` can block indefinitely in `__skb_recv_datagram`.
> 2. Therefore, `wifi_failover.sh` pre-caches visible 2.4 GHz networks to `/tmp/wifi_scan_cache.txt` using non-blocking `iw dev wlan0 scan trigger` + `sleep 2` + `iw dev wlan0 scan dump` before bringing `wlan0` down, then launches `hostapd`, assigns `10.201.126.1/24`, starts `dnsmasq` (with wildcard Captive Portal DNS `address=/#/10.201.126.1` and DHCP Option 114), and spawns `/userdata/mixpad_portal` and `/userdata/mixpad_ble_improv`.
> 3. In Station Mode, `wifi_failover.sh` explicitly brings `hci0` `DOWN` (`hciconfig hci0 down`) so Bluetooth is completely off and undiscoverable during normal operation, while `mixpad_ble_improv` brings `hci0` `UP` (`MixPad-D1-Improv`) and evicts any competing Bluetooth socket holders (`evict_competing_bt_processes()`) only while Recovery Mode is active.

Deploy [`services/wifi_failover.sh`](file:///home/bennyboy/dev/mixpad_rea/services/wifi_failover.sh) to `/oem/wifi_failover.sh`:
```bash
scp -i mixpad_d1_ecdsa services/wifi_failover.sh root@<DEVICE_IP>:/oem/wifi_failover.sh
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "chmod +x /oem/wifi_failover.sh"
```

---

### Step 4.4: Deploy Button Logic Overlay (`/etc/power-key.sh`) & Input Reader (`/oem/btn_listener.sh`)

[`services/power-key.sh`](file:///home/bennyboy/dev/mixpad_rea/services/power-key.sh) is overlaid directly onto `/etc/power-key.sh` via `/overlay` (no bind-mount needed) and handles:
- **7 clicks within 2s** $\rightarrow$ Triggers `/oem/wifi_failover.sh ap`.
- **30-second hold** $\rightarrow$ Background timer triggers `reboot -f`.

[`services/btn_listener.sh`](file:///home/bennyboy/dev/mixpad_rea/services/btn_listener.sh) tails `/dev/input/event3` (`KEY_F2`) concurrently without exclusive locking (`EVIOCGRAB`), ignoring auto-repeat pulses (`value 2`) and invoking `/etc/power-key.sh`:

```bash
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "mount -o remount,rw /overlay"
scp -i mixpad_d1_ecdsa services/power-key.sh root@<DEVICE_IP>:/etc/power-key.sh
scp -i mixpad_d1_ecdsa services/btn_listener.sh root@<DEVICE_IP>:/oem/btn_listener.sh
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "chmod 755 /etc/power-key.sh /oem/btn_listener.sh && sync && mount -o remount,ro /overlay"
```

---

### Step 4.5: Deploy Streamlined `S98_lunch_init`, `/oem/system_init.sh` & `/oem/user_services.sh`

Instead of running Orvibo's stock `S98_lunch_init` (`hardware_init`, `userdata_config_init`, `export_system_gpio`, and `/oem/orb_start.sh`), we overlay [`services/S98_lunch_init`](file:///home/bennyboy/dev/mixpad_rea/services/S98_lunch_init) directly onto `/etc/init.d/S98_lunch_init`:
1. **`/etc/init.d/S98_lunch_init`**: Disables `/dev/orb-watchdog`, enables the DRM LCD connector (`card0-DSI-1`), initializes 30 MB ZRAM swap, configures ES8388 audio codec gains (`/oem/acodec-gain.sh`), applies VM writeback sysctls, and invokes `/oem/system_init.sh start`.
2. **[`/oem/system_init.sh`](file:///home/bennyboy/dev/mixpad_rea/services/system_init.sh)**: Verifies `S50dropbear` remote access, initializes the 5-tier cgroup/OOM hierarchy via [`/oem/proc_limits.sh`](file:///home/bennyboy/dev/mixpad_rea/services/proc_limits.sh), selects the `interactive` governor (all four cores stay online), exports `GPIO 104` (PL7211 reset), starts Tier 1 `btn_listener.sh` and Tier 2 `wifi_failover.sh` early, and finally delegates to `/oem/user_services.sh start`.
3. **[`/oem/user_services.sh`](file:///home/bennyboy/dev/mixpad_rea/services/user_services.sh)**: Launches the Flutter touch UI (`/userdata/flutter_gui/mixpad_gui`) and the userland daemons (`mixpad_dimmer_coordinator`, `mixpad_buttond`, `mixpad_energyd`, `mixpad_uid`, `mixpad_webd`) at `nice 0`. The touch UI is Tier 4 for OOM purposes (`OOM +200`) but is **not** CPU-throttled: only background helpers started through `proc_limits.sh run` (such as `/userdata/mixpad_drm_view daemon`, launched by `wifi_failover.sh`) go into the $\le 50\%$ CPU cgroup with a 64 MB memory cap, `nice +10` and `OOM +400`.

```bash
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "mount -o remount,rw /overlay"
scp -i mixpad_d1_ecdsa services/S98_lunch_init root@<DEVICE_IP>:/etc/init.d/S98_lunch_init
scp -i mixpad_d1_ecdsa services/proc_limits.sh services/system_init.sh services/user_services.sh root@<DEVICE_IP>:/oem/
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "chmod 755 /etc/init.d/S98_lunch_init /oem/proc_limits.sh /oem/system_init.sh /oem/user_services.sh && sync && mount -o remount,ro /overlay"
```

---

### Step 4.6: Deploy Recovery Daemons, Screen Assets & Dimmer CLI

Copy the cross-compiled userland daemons and screen frames into `/userdata/` and `/oem/`:
```bash
scp -i mixpad_d1_ecdsa \
    src/daemons/mixpad_portal/mixpad_portal \
    src/daemons/mixpad_ble_improv/mixpad_ble_improv \
    src/drivers/mixpad_drm_view/mixpad_drm_view \
    assets/screens/home_assistant_screen.raw \
    assets/screens/recovery_screen.raw \
    root@<DEVICE_IP>:/userdata/

scp -i mixpad_d1_ecdsa src/drivers/mixpad_dimmer/mixpad_dimmer root@<DEVICE_IP>:/oem/mixpad_dimmer

ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "chmod 755 /userdata/mixpad_portal /userdata/mixpad_ble_improv /userdata/mixpad_drm_view /oem/mixpad_dimmer && sync && mount -o remount,ro /oem"
```

---

### Step 4.7: Clean Up Stock Orvibo Bloatware & Logs (`/oem`, `/userdata` & `/orb_data`)

Stock `/oem` (103 MB) ships at **95% capacity** (only 5.4 MB free), `/userdata` (183 MB) accumulates over **137 MB** of Orvibo `zlog` and SQLite telemetry logs, and `/orb_data` (42 MB) holds **26 MB** of factory demo MP3 songs.

We remove the obsolete Orvibo applications, gateway binaries, cloud scripts, logs, and demo music while **retaining reusable DSP/codec/TLS libraries** on `/oem`:
- `/oem` usage drops from **95% $\rightarrow$ 19%** (`18M` used / `78M` free)
- `/userdata` usage drops from **79% $\rightarrow$ 2%** (`2.3M` used / `177M` free)
- `/orb_data` usage drops from **65% $\rightarrow$ 3%** (`810K` used / `39M` free)

```bash
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "mount -o remount,rw /oem && \
  rm -rf /oem/app /oem/ember-host /oem/thirdparty /oem/dimmer_demo /oem/mixpad_dimmer_cli \
         /oem/orb_start.sh /oem/orb_start.sh.bak /oem/bt_server_init.sh /oem/wifi_monitor.sh \
         /oem/zlog_convert.sh /oem/zlog_convert_monitor.sh /oem/data_collection.sh \
         /oem/upload_log.sh /oem/upload_log_new.sh /oem/snapshot.sh /oem/factory_start.sh \
         /oem/file_convert.sh /oem/mixpad_gui_start.sh /oem/orb_crontab.sh /oem/orb_disk_monitor.sh \
         /oem/set_turn_boot_logo /oem/system_get_music /oem/osversion /oem/version /oem/version.json /oem/.ash_history && \
  find /oem/lib -mindepth 1 ! -name 'libssl.so.1.1' ! -name 'libcrypto.so.1.1' ! -name 'libspeex.so' ! -name 'libduilite.so' ! -name 'libnearfespx.so' -exec rm -rf {} + && \
  find /oem/config -mindepth 1 -maxdepth 1 ! -name 'cacert.pem' ! -name 'speech' ! -name 'speech.conf' -exec rm -rf {} + && \
  rm -rf /userdata/log /userdata/orvibo-host /userdata/orvibo-vifamily /userdata/orvibo-gui \
         /userdata/orvibo-matterApp /userdata/orvibo-monitor /userdata/config/blackboard.ini \
         /userdata/config/blackboard.ini_bak /userdata/physical_model /userdata/hardware \
         /userdata/crontab /userdata/data_collect /userdata/data_collection /userdata/res \
         /userdata/system /userdata/system_update_tmp /userdata/tmp_update_pack \
         /userdata/update_rst.txt /userdata/factoryResult.json /userdata/factoryPcbaResult.json && \
  rm -rf /orb_data/local_music && \
  sync && mount -o remount,ro /oem"
```

---

## 5. Complete Partition & File Manifest (Removed vs. Retained vs. Custom Added)

This section serves as the specification for automated provisioning scripts, detailing every file removed from stock firmware, every stock file intentionally kept, every file added by our stack, and the required order of operations.

### 5.1 What Was Removed (~235 MB Total Freed)

| Partition | Removed Path(s) | Size Freed | Description |
| :--- | :--- | :--- | :--- |
| **`/oem`** | `/oem/app/` | `40.0 MB` | Stock Orvibo binaries (`guiservice`, `vicenter`, `vispeech`, `vifamily`, `intercom`, `matterApp`, `monitor`, `blackboard_server`, `system_manager`, `resourcemanager`, `audio_manager`, `mixpad_music`, `product_config_init`, `flutter-gui/`, `factory_test.tar.gz`, `aging_test.tar.gz`). |
| **`/oem`** | `/oem/lib/*` *(except 5 kept libs)* | `12.1 MB` | Orvibo-specific shared libraries (`libmatterLib.so`, `liborb_video_player_plugin.so`, `libDeviceIo.so`, `liborbhal.so`, `libdds.so`, `libauth_rk3326.so`, `libnanomsg*`, `libapr*`, `libzlog*`, `libPPCS_API.so`, `libvicenter_service.so`, `libguiservice.so`, `libmigu.so`, `libmxml*`, `liborb_data_collection*`, `liborb_localnet.so`, `libplatform.so`). |
| **`/oem`** | `/oem/config/*` *(except `cacert.pem`, `speech/`, `speech.conf`)* | `7.0 MB` | Stock Orvibo databases & Mandarin TTS (`homemate.db`, `tts/`, `product/`, `class/`, `protocol/`, `session/`, `CA/`, `server_CA/`, ` proxy_sn/`, `wifimusic.tar.gz`, `irdata.tar.gz`, `app.ini`, `blackboard.ini`, `vifamily.conf`, `zlog.conf*`, etc.). |
| **`/oem`** | `/oem/ember-host/` | `11.0 MB` | Orvibo gateway suite (`ember_main`, `lircd`, `host_http_ota`, `proxy_system_daemon`, `mesh_provisioner`, `ftool`, `init.gw-service`). |
| **`/oem`** | `/oem/thirdparty/` | `1.7 MB` | Orvibo third-party cloud plugins (`midea/`). |
| **`/oem`** | `/oem/orb_start.sh`, `/oem/orb_start.sh.bak`, `/oem/bt_server_init.sh`, `/oem/wifi_monitor.sh`, `/oem/zlog_convert.sh`, `/oem/zlog_convert_monitor.sh`, `/oem/data_collection.sh`, `/oem/upload_log.sh`, `/oem/upload_log_new.sh`, `/oem/snapshot.sh`, `/oem/factory_start.sh`, `/oem/file_convert.sh`, `/oem/mixpad_gui_start.sh`, `/oem/orb_crontab.sh`, `/oem/orb_disk_monitor.sh`, `/oem/set_turn_boot_logo`, `/oem/system_get_music`, `/oem/osversion`, `/oem/version`, `/oem/version.json`, `/oem/.ash_history` | `~135 KB` | Legacy Orvibo startup, telemetry upload, log rotation, cron, and GUI wrapper scripts. |
| **`/userdata`** | `/userdata/log/` | `115.0 MB` | Historical Orvibo `zlog` and syslog archives. |
| **`/userdata`** | `/userdata/orvibo-host/` | `13.0 MB` | Orvibo `vicenter` SQLite databases and `elog_file.log.*`. |
| **`/userdata`** | `/userdata/orvibo-vifamily/` | `8.2 MB` | Orvibo cloud home-automation state & logs. |
| **`/userdata`** | `/userdata/orvibo-gui/`, `/userdata/orvibo-matterApp/`, `/userdata/orvibo-monitor/`, `/userdata/config/blackboard.ini*`, `/userdata/physical_model/`, `/userdata/hardware/`, `/userdata/crontab/`, `/userdata/data_collect*`, `/userdata/res/`, `/userdata/system*`, `/userdata/tmp_update_pack/`, `/userdata/update_rst.txt`, `/userdata/factory*Result.json` | `~500 KB` | Orvibo runtime state, IPC files, OTA staging directories, and factory test symlinks. |
| **`/orb_data`** | `/orb_data/local_music/` | `26.0 MB` | 8 factory-preloaded demo MP3 songs for `mixpad_music`. |

---

### 5.2 What Stock Files Were Retained (And Why)

| Partition | Retained Path(s) | Size | Why It Is Kept |
| :--- | :--- | :--- | :--- |
| **`/rom`** | Entire `/rom` SquashFS | `70 MB` (RO) | Base Buildroot Linux 4.4 OS, kernel modules (`8723ds.ko`, `hci_uart.ko`), ALSA (`libasound`), FFmpeg 4.1 (`libavcodec`/`libavformat`), Rockchip MPP (`librockchip_mpp`), Mali-G31 Wayland/EGL, DRM (`libdrm`), Dropbear, BusyBox, `wpa_supplicant`, `dhcpcd`, `hostapd`, `dnsmasq`, `socat`, `adbd`. |
| **`/oem`** | `/oem/acodec-gain.sh` | `1 KB` | Sets ALSA mixer paths and gains on the ES8388 audio codec (`Playback Path = SPK_HP`, DAC/ADC volume levels) at boot. |
| **`/oem`** | `/oem/lib/libduilite.so`, `/oem/lib/libnearfespx.so`, `/oem/config/speech/`, `/oem/config/speech.conf` | `~10.7 MB` | Hardware-calibrated AISpeech DSP library and 30mm dual-microphone + 1 speaker reference AEC/beamforming/NR/VAD coefficient models (`sspe_aec_*_30mm_ch4_2mic_1ref_*.bin`, `vad_aihome_v0.12c.bin`). |
| **`/oem`** | `/oem/lib/libspeex.so` | `179 KB` | Speex audio codec and voice preprocessing library (not present in `/rom/usr/lib`). |
| **`/oem`** | `/oem/lib/libssl.so.1.1`, `/oem/lib/libcrypto.so.1.1`, `/oem/config/cacert.pem` | `~3.2 MB` | OpenSSL 1.1 (TLS 1.2/1.3) and Mozilla Root CA bundle (`/rom/usr/lib` only contains older OpenSSL 1.0.0). |
| **`/userdata`** | `/userdata/wifi_chip`, `/userdata/bt_pcba_test`, `/userdata/bin/dnsmasq.conf` | `~12 KB` | Used by `/etc/init.d/S36load_wifi_modules` (`rk_wifi_init`) during early boot to load `8723ds.ko` without rescanning buses. |
| **`/userdata`** | `/userdata/cfg/wpa_supplicant.conf`, `/userdata/cfg/hosts` | `~8 KB` | Persistent Wi-Fi station credentials and `/etc/hosts` target. |
| **`/userdata`** | `/userdata/config/speech/278589220.txt` | `4 KB` | Offline device license profile for `libduilite.so`. |
| **`/userdata`** | `/userdata/lib/bluetooth/` | `64 KB` | Persistent BlueZ adapter cache symlinked from `/var/lib/bluetooth`. |
| **`/userdata`** | `/userdata/recovery/` | `52 KB` | Rockchip bootloader recovery metadata. |
| **`/backup_data`** | `/backup_data/*` | `31 KB` | Factory calibration / MAC / serial metadata (untouched). |

---

### 5.3 What We Implemented & Added Ourselves

| Target Path on Device | Repo Source Path | Purpose |
| :--- | :--- | :--- |
| **`/etc/init.d/S01logging`** *(via `/overlay`)* | [`services/S01logging`](file:///home/bennyboy/dev/mixpad_rea/services/S01logging) | BusyBox `syslogd` + `klogd` init script sourcing `/tmp/syslogd.env` and `/tmp/hostname` written by `mixpad_configd`. Fixes stock unquoted `SYSLOGD_ARGS` bug and cleans up the early pre-overlay (`S01`) `syslogd` via `killall syslogd klogd` when `mixpad_configd` restarts logging at `S98` (after `S21mountall.sh` mounts `/overlay`). |
| **`/etc/dbus-1/system.d/org.mixpad.conf`** *(via `/overlay`)* | [`services/dbus/org.mixpad.conf`](file:///home/bennyboy/dev/mixpad_rea/services/dbus/org.mixpad.conf) | Authorizes `org.mixpad.Config`, `org.mixpad.Dimmer`, `org.mixpad.DimmerCoordinator`, and `org.mixpad.Button` ownership, daemon-to-daemon calls/signals, and local consumer access. Install through the merged `/etc` path and reload D-Bus policy. |
| **`/etc/dhcpcd.conf`** *(via `/overlay`)* | Generated in Step 4.1 | Forces `clientid` (hardware MAC Option 61) instead of ephemeral `duid` to prevent DHCP lease hopping. |
| **`/etc/dhcpcd.duid`** *(via `/overlay`)* | Symlink $\rightarrow$ `/userdata/cfg/dhcpcd.duid` | Prevents `S41dhcpcd` from symlinking `/etc/dhcpcd.duid` to volatile `/tmp/dhcpcd.duid`. |
| **`/etc/init.d/S50dropbear`** *(via `/overlay`)* | [`services/S50dropbear`](file:///home/bennyboy/dev/mixpad_rea/services/S50dropbear) | Early-boot remote access (`S50`): mounts `/oem/shadow.custom`, `/root` tmpfs + `authorized_keys`, `/oem/dropbear` host keys, starts Dropbear SSH (`22`) and Telnet (`23` via `/tmp/telnet_sh.sh` `dd bs=27 count=1` + `socat` PTY), and launches the **5s Tier-0 Keepalive Watchdog** for `dropbear`, `inetd`, and USB `adbd` (one process scan per tick; `proc_limits.sh protect` only after a respawn or once a minute). |
| **`/etc/init.d/S98_lunch_init`** *(via `/overlay`)* | [`services/S98_lunch_init`](file:///home/bennyboy/dev/mixpad_rea/services/S98_lunch_init) | Replaces Orvibo's `S98_lunch_init` and `orb_start.sh`: stops `/dev/orb-watchdog`, enables DRM LCD (`card0-DSI-1`), configures 30 MB `zram0` swap, runs `/oem/acodec-gain.sh`, sets VM writeback sysctls, and calls `/oem/system_init.sh start`. |
| **`/etc/power-key.sh`** *(via `/overlay`)* | [`services/power-key.sh`](file:///home/bennyboy/dev/mixpad_rea/services/power-key.sh) | Physical button handler: 7 rapid presses ($\le 2\text{s}$ gap) $\rightarrow$ triggers `/oem/wifi_failover.sh ap`; 30s continuous hold $\rightarrow$ `sync; reboot -f`. |
| **`/oem/shadow.custom`** | Generated on device | Sets persistent `root` password hash to `mixpad` (`$1$82736451$D4SKnuSj45URRHZiL9UYp.`). |
| **`/oem/dropbear/*`** & **`/oem/ssh_keys/authorized_keys`** | Generated / copied from host | Persistent RSA/ECDSA SSH host keys and admin workstation ECDSA public key. |
| **`/oem/proc_limits.sh`** | [`services/proc_limits.sh`](file:///home/bennyboy/dev/mixpad_rea/services/proc_limits.sh) | Mounts `/dev/cgroup/cpu/userland` ($\le 50\%$ CPU cap, used only for helpers started via `proc_limits.sh run`; the Flutter UI `mixpad_gui` is explicitly kept out of it) and enforces the 5-tier `nice` & `oom_score_adj` hierarchy. |
| **`/oem/system_init.sh`** | [`services/system_init.sh`](file:///home/bennyboy/dev/mixpad_rea/services/system_init.sh) | Core system orchestrator: verifies `S50dropbear`, initializes `proc_limits.sh`, selects the `interactive` governor (all four cores stay online), exports `GPIO 104` (PL7211 reset), starts Tier 2 `mixpad_configd`, Tier 1 `mixpad_dimmerd`, Tier 1 `btn_listener.sh` and Tier 2 `wifi_failover.sh`, and calls `/oem/user_services.sh start`. |
| **`/oem/user_services.sh`** | [`services/user_services.sh`](file:///home/bennyboy/dev/mixpad_rea/services/user_services.sh) | Launches `mixpad_dimmer_coordinator` before `mixpad_buttond`, plus `mixpad_uid`, `mixpad_energyd`, `mixpad_webd`, and the Flutter touch UI (`/userdata/flutter_gui/mixpad_gui`). |
| **`/oem/btn_listener.sh`** | [`services/btn_listener.sh`](file:///home/bennyboy/dev/mixpad_rea/services/btn_listener.sh) | Non-exclusive `evtest` reader on `/dev/input/event3` (`KEY_F2`, `code 60`) invoking `/etc/power-key.sh`. |
| **`/oem/wifi_failover.sh`** | [`services/wifi_failover.sh`](file:///home/bennyboy/dev/mixpad_rea/services/wifi_failover.sh) | Continuous station monitor, SSID scan cache manager, and SoftAP (`MixPad-D1-Recovery` @ `10.201.126.1`) + Captive Portal + BLE Improv coordinator with 5-minute idle auto-revert. |
| **`/oem/mixpad_configd`** | [`src/go/mixpad/cmd/mixpad_configd/`](file:///home/bennyboy/dev/mixpad_rea/src/go/mixpad/cmd/mixpad_configd) | Central configuration manager (`org.mixpad.Config` on D-Bus): owns versioned JSON namespace files in `/userdata/cfg/`, with owner/schema metadata, `.bak` fallback, self-healing on `Load()`, and live hostname / `rsyslog` (`S01logging`) management. |
| **`/oem/mixpad_dimmerd`** | [`src/go/mixpad/cmd/mixpad_dimmerd/`](file:///home/bennyboy/dev/mixpad_rea/src/go/mixpad/cmd/mixpad_dimmerd) | Stateless Prolific PL7211 hardware dimmer daemon (`org.mixpad.Dimmer` on D-Bus) with zero-flicker adoption, brownout self-healing, smooth fading, and staggered 10s power/alarm telemetry. |
| **`/oem/mixpad_dimmer_coordinator`** | [`src/go/mixpad/cmd/mixpad_dimmer_coordinator/`](file:///home/bennyboy/dev/mixpad_rea/src/go/mixpad/cmd/mixpad_dimmer_coordinator) | Stateless shared control policy (`org.mixpad.DimmerCoordinator`): consumes button gestures, forwards commands, mirrors dimmer state, and exposes the consumer API. |
| **`/oem/mixpad_buttond`** | [`src/go/mixpad/cmd/mixpad_buttond/`](file:///home/bennyboy/dev/mixpad_rea/src/go/mixpad/cmd/mixpad_buttond) | Stateless userland gesture classifier (`org.mixpad.Button` on D-Bus): publishes click/hold gestures only; coordinator decides what they mean. |
| **`/oem/mixpad_dimmer`** | [`src/go/mixpad/cmd/mixpad_dimmer/`](file:///home/bennyboy/dev/mixpad_rea/src/go/mixpad/cmd/mixpad_dimmer) | Unified CLI tool controlling the dimmer via D-Bus or direct UART (`--direct`). |
| **`/userdata/cfg/*.json`** & **`*.json.bak`** | Managed by `mixpad_configd` | Versioned persistent settings (`dimmer.json`, `dimmer_coordinator.json`, `button.json`, `display.json`, `network.json`, `mqtt.json`, `syslog.json`); config access is serialized using stable `.lock` sidecars. |
| **`/userdata/mixpad_drm_view`** | [`src/drivers/mixpad_drm_view/`](file:///home/bennyboy/dev/mixpad_rea/src/drivers/mixpad_drm_view) | DRM dumb-buffer raw frame renderer (`/dev/dri/card0`, 704B stride) used by `wifi_failover.sh` in `show` mode to display `recovery_screen.raw`. |
| **`/userdata/mixpad_portal`** | [`src/daemons/mixpad_portal/`](file:///home/bennyboy/dev/mixpad_rea/src/daemons/mixpad_portal) | Port 80 HTTP Captive Portal daemon with RSSI-sorted 2.4 GHz SSID scan dropdown. |
| **`/userdata/mixpad_ble_improv`** | [`src/daemons/mixpad_ble_improv/`](file:///home/bennyboy/dev/mixpad_rea/src/daemons/mixpad_ble_improv) | WebBluetooth / Home Assistant Improv Wi-Fi GATT daemon (`MixPad-D1-Improv`) with competing BT process eviction. |
| **`/userdata/home_assistant_screen.raw`** & **`/userdata/recovery_screen.raw`** | [`assets/screens/`](file:///home/bennyboy/dev/mixpad_rea/assets/screens) | Pre-rendered 170×320 BGRA raw screen frames (217,600 bytes each). |

---

### 5.4 Ordered Sequence for Automated Provisioning Script

To ensure a fresh device can never lose remote access mid-provisioning even if power is interrupted, an automated provisioning script must execute in this exact 8-step order:

1. **Build Host Binaries**: Build native drivers with `make -C src`; cross-compile `mixpad_configd`, `mixpad_dimmerd`, `mixpad_buttond`, `mixpad_dimmer_coordinator`, and the CLI with `make -C src go`.
2. **Remount Writable Partitions (`rw`)**: Unmount any active `/etc/power-key.sh` or `/etc/hosts` bind mounts, then run `mount -o remount,rw /oem && mount -o remount,rw /overlay`.
3. **Stage Persistent Auth & Host Keys on `/oem` First**:
   - Create `/oem/shadow.custom` (root password `mixpad`).
   - Generate `/oem/dropbear/dropbear_{rsa,ecdsa}_host_key` if absent.
   - Install `/oem/ssh_keys/authorized_keys` (`chmod 600`).
4. **Apply Early-Boot, Logging, DHCP & D-Bus Overlays (`/etc/...` via `/overlay`)**:
   - Write `/etc/dhcpcd.conf` (`clientid`) and symlink `/etc/dhcpcd.duid -> /userdata/cfg/dhcpcd.duid`.
   - Copy `services/S01logging` to `/etc/init.d/S01logging` (`chmod 755`). *(Note: at boot, `S01` runs before `S21mountall.sh` mounts `/overlay`, so the stock SquashFS `/rom/etc/init.d/S01logging` starts a temporary `syslogd`; once `mixpad_configd` starts at `S98`, `/overlay` is mounted and `mixpad_configd` invokes `/etc/init.d/S01logging restart`, which cleans up the early `S01` `syslogd` and relaunches `syslogd` with `/tmp/hostname` and `/tmp/syslogd.env`.)*
   - Copy `services/S50dropbear` directly to `/etc/init.d/S50dropbear` (`chmod 755`) and run `/etc/init.d/S50dropbear restart` immediately so SSH (Port 22), Telnet (Port 23), and the 5s keepalive watchdog are active before touching anything else.
   - Copy `services/dbus/org.mixpad.conf` to `/etc/dbus-1/system.d/org.mixpad.conf` through the merged path, then reload with `dbus-send --system --type=method_call --dest=org.freedesktop.DBus / org.freedesktop.DBus.ReloadConfig`.
5. **Copy Core Supervisors & Dimmer Daemons to `/oem`**:
   - Copy `proc_limits.sh`, `btn_listener.sh`, `wifi_failover.sh`, `system_init.sh`, `user_services.sh`, `mixpad_configd`, `mixpad_dimmerd`, `mixpad_buttond`, `mixpad_dimmer_coordinator`, and `mixpad_dimmer` to `/oem/` (`chmod 755` on binaries/scripts).
6. **Copy Daemons & Screen Assets to `/userdata`**:
   - Copy `mixpad_portal`, `mixpad_ble_improv`, `mixpad_drm_view`, `home_assistant_screen.raw`, and `recovery_screen.raw` to `/userdata/` (`chmod 755` on binaries).
7. **Apply `power-key.sh` & `S98_lunch_init` Overlays (`/etc/...` via `/overlay`)**:
   - Copy `services/power-key.sh` to `/etc/power-key.sh` and `services/S98_lunch_init` to `/etc/init.d/S98_lunch_init` (`chmod 755`) **only after** `/oem/system_init.sh` and `/oem/user_services.sh` are already in place on `/oem`.
8. **Purge Stock Orvibo Bloatware, Lock Partitions (`ro`), and Reboot**:
   - Execute the cleanup commands across `/oem`, `/userdata`, and `/orb_data` (Step 4.7).
   - Run `sync && mount -o remount,ro /overlay && mount -o remount,ro /oem && reboot`.

---

## 6. Verification & Acceptance Testing Runbook

Execute this verification sequence on the provisioned unit:

```mermaid
flowchart TD
    A["Boot into Station Mode (my-wifi-iot)"] --> B["Verify SSH & Static IP (192.168.1.231) & hci0 DOWN"]
    B --> C["Press Button 7 Times Rapidly"]
    C --> D["Verify SoftAP (MixPad-D1-Recovery @ 10.201.126.1) & BLE (MixPad-D1-Improv)"]
    D --> E["Provision via Captive Portal (http://10.201.126.1/) or BLE Improv"]
    E --> F["Verify Chime Plays, Screen Reverts to HA Standby, & hci0 DOWN"]
    F --> G["Press & Hold Button for 30 Seconds"]
    G --> H["Device Reboots (reboot -f)"]
    H --> I["Verify Clean Recovery to 192.168.1.231 (Static Lease Preserved)"]
```

### Test 1: Remote Access & Thermal Check (Station Mode)
Connect via SSH:
```bash
ssh -i mixpad_d1_ecdsa root@192.168.1.231
```
Check cores, memory, and confirm Bluetooth is off in normal Station Mode:
```bash
cat /sys/devices/system/cpu/online   # Returns: 0-3
cat /sys/class/thermal/thermal_zone0/temp   # ~45000-52000 on the bench; first passive trip is 70000
free -m                              # Free RAM should be ~380 MB
hciconfig hci0                       # Shows: DOWN
```

### Test 2: Physical Button SoftAP & BLE Improv Failover (7 Rapid Presses)
1. Rapidly click the physical button **7 times**.
2. LCD switches to the **Wi-Fi Failover Active** screen (`5 MIN IDLE` badge).
3. **Option A — Wi-Fi Captive Portal**:
   - Connect to open SSID **`MixPad-D1-Recovery`** (acquires `10.201.126.50`–`150`).
   - Captive portal (`http://10.201.126.1/`) opens automatically and populates the dropdown with all nearby 2.4 GHz SSIDs (click **↻ Rescan** to refresh).
   - Select your SSID, enter the passphrase, and submit.
4. **Option B — Improv Wi-Fi via BLE**:
   - Open Chrome (`https://www.improv-wifi.com`) or the **Home Assistant Companion App**.
   - Select **`MixPad-D1-Improv`**, enter Wi-Fi credentials, and submit.
5. Verify the MixPad plays the confirmation chime, connects to your primary Wi-Fi (`192.168.1.231`), shuts `hci0` `DOWN`, and returns the LCD to the Home Assistant standby screen.

### Test 3: Hardware Reboot (30-Second Hold)
1. While connected or in failover, press and hold the physical button continuously for **30 seconds**.
2. Device reboots immediately (`reboot -f`).
3. Observe router/firewall DHCP leases: device re-acquires its assigned static IP reservation (`192.168.1.231`) without lease hopping.

### Test 4: Physical AC Dimmer Control (`/oem/mixpad_dimmer`)
Test the Prolific PL7211 mixed-signal AC dimmer MCU directly over `/dev/ttyS0` @ 115200 8N1 using the statically compiled native ARM64 driver:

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

## 7. Automated Host Deployment Bundle

To provision a fresh MixPad D1 from your workstation in one pass:

```bash
# 1. Build all ARM64 binaries (glibc 2.29 target)
make -C src CC=aarch64-linux-gnu-gcc

# 2. Remount /overlay and /oem RW on target
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "mount -o remount,rw /overlay && mount -o remount,rw /oem"

# 3. Copy overlaid init/button scripts, /oem supervisors, and C/Go daemons
scp -i mixpad_d1_ecdsa services/S01logging services/S50dropbear services/S98_lunch_init root@<DEVICE_IP>:/etc/init.d/
scp -i mixpad_d1_ecdsa services/power-key.sh root@<DEVICE_IP>:/etc/power-key.sh
scp -i mixpad_d1_ecdsa services/proc_limits.sh services/btn_listener.sh services/wifi_failover.sh services/system_init.sh services/user_services.sh build/arm64/mixpad_configd build/arm64/mixpad_dimmerd build/arm64/mixpad_dimmer_coordinator build/arm64/mixpad_buttond build/arm64/mixpad_dimmer root@<DEVICE_IP>:/oem/
scp -i mixpad_d1_ecdsa \
    src/daemons/mixpad_portal/mixpad_portal \
    src/daemons/mixpad_ble_improv/mixpad_ble_improv \
    src/drivers/mixpad_drm_view/mixpad_drm_view \
    assets/screens/home_assistant_screen.raw \
    assets/screens/recovery_screen.raw \
    root@<DEVICE_IP>:/userdata/

# 4. Set permissions, sync, and lock /overlay & /oem RO
ssh -i mixpad_d1_ecdsa root@<DEVICE_IP> "chmod 755 /etc/init.d/S01logging /etc/init.d/S50dropbear /etc/init.d/S98_lunch_init /etc/power-key.sh /oem/*.sh /oem/mixpad_* /userdata/mixpad_portal /userdata/mixpad_ble_improv /userdata/mixpad_drm_view && sync && mount -o remount,ro /overlay && mount -o remount,ro /oem"
```
