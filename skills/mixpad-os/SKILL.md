---
name: mixpad-os
description: Complete architecture, recovery failover, hardware drivers, priority tiers, and operational runbook for the Orvibo MixPad D1 smart wall dimmer switch (Rockchip RK3326).
---

# Orvibo MixPad D1: System Architecture, Failover & Operational Runbook

## 1. Hardware Profile & Subsystem Specifications

The **Orvibo MixPad D1** (Model `2400000005`, PCB `V70X`) is a smart in-wall dimmer switch running an embedded Linux system:

* **SoC**: Rockchip RK3326 (Quad-Core ARM Cortex-A35 @ 1.3GHz, Mali-G31 MP2 GPU).
* **RAM**: 512 MB LPDDR3 (471 MB usable, ~33 MB baseline footprint).
* **Storage**: 8 GB eMMC flash.
  * `/rom`: Read-only SquashFS root filesystem.
   * `/oem`: Read-write ext4 partition (103 MB total; 18 MB / 19% used after cleanup; mounted read-only `ro` during normal operation; remount via `mount -o remount,rw /oem`). Retains reusable libraries in `/oem/lib/` (`libduilite.so`, `libnearfespx.so`, `libspeex.so`, `libssl.so.1.1`, `libcrypto.so.1.1`) and 30mm dual-mic AEC/VAD DSP models in `/oem/config/speech/`.
  * `/userdata`: Read-write ext4 persistent storage (183 MB total; 2.3 MB / 2% used after removing 137 MB of stock Orvibo logs/state) for custom binaries, screen assets, and Wi-Fi configs (`/userdata/cfg/`).
  * `/orb_data`: Read-write ext4 partition (42 MB total; 810 KB / 3% used after removing 26 MB of factory demo MP3s in `/orb_data/local_music/`).
* **Display**: 170 × 320 LCD (MCU 8080 interface driven via Rockchip DRM dumb buffers).
  * **Critical Framebuffer Pitch**: Row stride is 64-byte aligned $\rightarrow$ **704 bytes per row** (`pitch = 704`). Raw pixel payload is $170 \times 4 = \mathbf{680\text{ bytes}}$ per row (24 bytes trailing padding per row). Reading raw linear frames without pitch adjustment results in 24px/line horizontal shearing.
* **Wi-Fi & Bluetooth**: Realtek RTL8723DS (SDIO Wi-Fi `wlan0`, UART Bluetooth `hci0` on `/dev/ttyS1` at 115200 baud via `rtk_hciattach`).
* **Audio**: Everest Semi ES8388 stereo codec (I2S) + dual PDM digital microphones (`vispeech`). Speaker amplifier unmuted via `amixer sset 'Playback Path' 'SPK_HP'`.
* **Hardware Physical Button**: Single momentary button on `/dev/input/event3` (`KEY_F2`, Linux event code 60).
* **Dimmer Subsystem**: Microchip/Puya PL7211 dedicated DSP dimmer controller. Hardware reset on GPIO 104 (`/sys/class/gpio/gpio104`), UART serialbus control on `/dev/ttyS5` at 115200 baud (8N1). `mixpad_dimmerd` owns the chip and telemetry; `mixpad_dimmer_coordinator` applies shared control policy and exposes `org.mixpad.DimmerCoordinator`; `mixpad_buttond` classifies and publishes button gestures. See `docs/architecture/dbus_daemons_and_ipc.md`.
* **Software Updates**: Optional-signature, SHA-256-validated packages, version/manifest semantics, release descriptors, and deployment flow are documented in [`docs/architecture/software_updates.md`](../../docs/architecture/software_updates.md); operator commands are in [`deploy/README.md`](../../deploy/README.md).

---

## 2. Process Architecture & Priority Tiers

The system uses a strictly bounded, 5-tier preemption and resource hierarchy managed by `/oem/proc_limits.sh`, initialized at early boot by `/etc/init.d/S50dropbear`, and orchestrated by `/oem/system_init.sh` and `/oem/user_services.sh`:

```
+-----------------------------------------------------------------------------------+
| TIER 0: CRITICAL REMOTE ACCESS (nice -15, OOM -1000)                               |
|   - Dropbear SSH (Port 22), Emergency Telnet (Port 23)                            |
|   - IMMUNE to OOM killer. Kernel will never reap. Guaranteed root access.         |
+-----------------------------------------------------------------------------------+
| TIER 1: HARDWARE FAILSAFE SUPERVISOR (nice -10, OOM -800)                          |
|   - mixpad_btn_daemon / btn_listener.sh (reads /dev/input/event3)                 |
|   - Emergency 30s continuous hold reboot & 7-press failover triggers.             |
+-----------------------------------------------------------------------------------+
| TIER 2: NETWORK SUPERVISOR (nice -5, OOM -500)                                    |
|   - wifi_failover.sh (Continuous station link monitor & failover coordinator)     |
+-----------------------------------------------------------------------------------+
| TIER 3: RECOVERY SERVICES (nice 0, OOM 0, Memory Capped)                          |
|   - mixpad_portal (Port 80 HTTP Captive Portal, capped at 32 MB)                   |
|   - mixpad_ble_improv (WebBluetooth Improv GATT daemon, capped at 48 MB)          |
|   - Prioritized OVER Userland UI for instant pairing and fast HTTP response.      |
+-----------------------------------------------------------------------------------+
| TIER 4: USERLAND UI & GRAPHICS (first sacrificial target under memory pressure)   |
|   - mixpad_gui (Flutter touch UI): nice 0, OOM +200, NO CPU quota (needs >50% of  |
|     a core to hold 60 fps during a drag; all 4 CPU cores are kept online for it). |
|   - mixpad_drm_view (DRM Display Orchestrator): nice +10, OOM +400, 64 MB cap,    |
|     HARD CFS CPU QUOTA in /dev/cgroup/cpu/userland (<=50% of one core).           |
+-----------------------------------------------------------------------------------+
```

### Resource Guardrails (`/oem/proc_limits.sh`):
1. **CPU Throttling**: `/dev/cgroup/cpu/userland` sets `cpu.cfs_quota_us = 50000` per 100000us period for background helpers launched through `proc_limits.sh run` (e.g. `mixpad_drm_view daemon`). The Flutter touch UI (`mixpad_gui`) is **not** in this cgroup: a 60 fps slider drag needs more than 50% of a core, and under the quota it dropped to ~29 fps.
2. **Flash Wear Protection**: `ulimit -c 0` disables core dump generation across all userland daemons.
3. **Memory Ceilings**: Enforced via `ulimit -v` in subshell launchers:
   - Screen Orchestrator: 64 MB (`ulimit -v 65536`)
   - Captive Portal: 32 MB (`ulimit -v 32768`)
   - BLE Improv: 48 MB (`ulimit -v 49152`)
4. **Dynamic Preemption Watchdog & Early-Boot `S50dropbear`**:
   - `/etc/init.d/S50dropbear` ([`services/S50dropbear`](file:///home/bennyboy/dev/mixpad_rea/services/S50dropbear)) overlays the stock init script to launch Dropbear SSH (Port 22), Emergency Telnet (Port 23), and the **5-second Tier 0 Keepalive Watchdog** at `S50` (immediately after `dhcpcd`, before `S98_lunch_init`).
   - **OverlayFS Modification Rule (Linux 4.4)**: Always remount `/overlay` `rw` (`mount -o remount,rw /overlay`) and write **directly through the merged path** (e.g. `/etc/init.d/S50dropbear`, `/etc/init.d/S98_lunch_init`, `/etc/power-key.sh`), never directly into `/overlay/upper/etc/...`, so the kernel OverlayFS driver updates its dcache cleanly.
   - **Telnet PTY Wrapper (`/tmp/telnet_sh.sh`)**: Because BusyBox lacks `telnetd`, port 23 runs via `inetd` -> `/tmp/telnet_sh.sh`. Standard `telnet <IP>` clients immediately send a 27-byte RFC 854 option-negotiation header on port 23 containing bytes `0x22` (`"`) and `0x27` (`'`), which would otherwise trap `/bin/sh` in an unclosed quote (`> `) and duplicate typed characters (`llss`). `/tmp/telnet_sh.sh` runs `dd bs=27 count=1 >/dev/null 2>&1` followed by `exec /usr/bin/socat - EXEC:/bin/sh,pty,stderr,setsid,sigint,sane,echo=0,igncr=1`, providing a clean interactive shell via `telnet 192.168.1.231`.
   - The 5-second keepalive loop in `/etc/init.d/S50dropbear` respawns Dropbear SSH, Telnet, and USB ADB (`adbd`) if any is missing (one `ps` scan per tick). It re-applies `nice -15` / `oom_score_adj -1000` through `/oem/proc_limits.sh protect` immediately after a respawn and otherwise once a minute. Do not put per-tick `pidof` chains or `protect` back into this loop: it runs above the UI's priority and that cost 23–37% of a core for ~1 s every 5 s.
   - **CPU cores**: `/oem/system_init.sh` keeps all four cores online and selects the `interactive` governor. Stock firmware offlined cores 2 & 3 for in-wall thermal headroom; the 4-core setup is bench-validated only (~52 °C after UI load, first passive trip 70 °C), so check `/sys/class/thermal/thermal_zone0/temp` on an installed unit.
   - `/etc/init.d/S98_lunch_init` ([`services/S98_lunch_init`](file:///home/bennyboy/dev/mixpad_rea/services/S98_lunch_init)) performs low-level hardware setup (stops `/dev/orb-watchdog`, enables DRM LCD, sets up 30 MB ZRAM swap, initializes ES8388 audio mixer gains) and calls `/oem/system_init.sh start`, which initializes cgroups/priorities, starts `mixpad_configd` (`org.mixpad.Config`), `mixpad_dimmerd` (`org.mixpad.Dimmer`), `btn_listener.sh`, and `wifi_failover.sh`, and finally calls `/oem/user_services.sh start` (for `mixpad_dimmer_coordinator`, `mixpad_buttond`, and user-facing UI `mixpad_drm_view`).
   - **Syslog, Configurable Hostname & `S01logging` OverlayFS Boot Order**:
     - At `S01` (`/etc/init.d/S01logging start`), `overlayfs` is not mounted yet (`S21mountall.sh` mounts `/overlay`, `/userdata`, and `/oem` at step `S21`). Thus `S01` executes the stock SquashFS `/rom/etc/init.d/S01logging`, which has an unquoted `SYSLOGD_ARGS=-n -s 5120 -b 2` bug on line 6 that starts a backgrounded `syslogd` without `-n` and leaves a stale parent PID in `/var/run/syslogd.pid`.
     - Once `S21mountall.sh` mounts `/overlay`, `/etc/init.d/S01logging` resolves to our overlaid [`services/S01logging`](file:///home/bennyboy/dev/mixpad_rea/services/S01logging).
     - At `S98`, `mixpad_configd` starts first, reads `/userdata/cfg/network.json` (`hostname`) and `/userdata/cfg/syslog.json` (`enabled`, `server`, `port`, `max_severity`), sets the kernel hostname, writes `/tmp/hostname` and `/tmp/syslogd.env`, and runs `/etc/init.d/S01logging restart`. This kills the early `S01` `syslogd` (`killall syslogd klogd`) and relaunches `syslogd` with `-n`, `-l <max_severity>`, and optional `-L -R <server>:<port>`. All services log under facility `daemon` (`LOG_DAEMON`) with RFC5424 severities (`emerg`..`debug`).
5. **ADB Daemon (`/usr/bin/adbd`) — USB vs. Wireless TCP/IP (Port 5555)**:
   - `/usr/bin/adbd` is installed in `/rom/usr/bin/adbd` and started at boot by `/etc/init.d/S50usbdevice` (configured via `usb_adb_en` in `/etc/init.d/.usb_config`).
   - Stock `/oem/orb_start.sh` killed `sshd` and `dropbear`, **not** `adbd`, though it called `set_otg_mode()` which switches `/sys/devices/platform/ff2c0000.syscon/ff2c0000.syscon:usb2-phy@100/otg_mode` if `/backup_data/usb_mode.cfg` exists.
   - By default, `S50usbdevice` mounts FunctionFS at `/dev/usb-ffs/adb` (`/dev/usb-ffs/adb/ep0`), which locks `adbd` into **USB-only transport** (requiring physical USB `D+`/`D-` wires on internal PCB header `CN3` pins 3 & 4).
   - Disassembly of `/rom/usr/bin/adbd` (`0x404bc0`–`0x404bd8`) shows that if `/dev/usb-ffs/adb/ep0` is absent (`umount /dev/usb-ffs/adb`), `adbd` prints `"adb service is not available. Falling back to TCP socket."` and listens on **TCP port 5555** (`init_socket_transport(5555)`), allowing wireless `adb connect 192.168.1.231:5555` (`adb shell`, `adb push`, `adb pull`).

---

## 3. Screen Orchestration Subsystem (`mixpad_drm_view`)

The display is managed exclusively by the Screen Orchestrator daemon (`/userdata/mixpad_drm_view`), which holds `/dev/dri/card0` and listens on UNIX domain socket `/tmp/mixpad_screen.sock`:

* **Priority 0 (Default / Standby)**: Home Assistant standby logo centered on 170×320 screen (`/userdata/home_assistant_screen.raw`). Active whenever higher priorities release.
* **Priority 1 (Dimmer UI)**: 15-second temporary display for dimmer brightness/state adjustments. Automatically reverts to Priority 0 when timeout expires.
* **Priority 10 (Recovery Mode)**: Wi-Fi Recovery & Setup screen (`/userdata/recovery_screen.raw`). Locks out lower priorities. Reverts cleanly upon successful Wi-Fi provisioning.

### Client IPC Commands:
* Take over for Recovery: `/userdata/mixpad_drm_view set recovery`
* Release Recovery: `/userdata/mixpad_drm_view release recovery`
* Inspect current screen: `/userdata/mixpad_drm_view status`

---

## 4. Wi-Fi Failover & Provisioning Architecture

### Dual Triggers:
1. **Physical Button Trigger**: 7 rapid presses of the toggle button within $\le 2$ seconds (`/oem/power-key.sh` creates `/tmp/wifi_force_ap`).
2. **Outage Watchdog Trigger**: 180 seconds of continuous loss of Wi-Fi connection or default gateway ping.

### Hardware Failsafe:
* **30-Second Continuous Button Hold**: Physical button held down continuously for 30 seconds triggers clean `sync; reboot -f`.

### Auto-Revert Self-Healing Watchdog:
* If no client connects to `MixPad-D1-Recovery` within **5 minutes (300 seconds)**, the supervisor automatically shuts down the AP, returns to station mode, reconnects to the home Wi-Fi network, and reverts the display to Home Assistant standby.

---

## 5. Resolved Failover & DHCP Root Causes

### Issue #1: SoftAP Broadcasting & DHCP Lease Assignment (RESOLVED)
* **Previous Symptom**: Devices (Android phones, laptops) associated with **`MixPad-D1-Recovery`**, but failed to obtain an IP address because `dnsmasq` had crashed at startup.
* **Root Causes Identified & Fixed**:
  1. **Stale In-Memory Daemon AST & Double-Spawn Race Condition**:
     - Previously, `/oem/power-key.sh` both touched `/tmp/wifi_force_ap` AND spawned a second `/oem/wifi_failover.sh ap &` instance simultaneously, while an older background `wifi_failover.sh` process kept its stale function definition (`--no-daemon=no`) in memory and killed the new `dnsmasq`.
     - **Fix**: Single-instance PID tracking (`/var/run/wifi_failover.pid`) with 1-second trigger polling (`/tmp/wifi_force_ap` and `/tmp/wifi_force_sta`) in [services/wifi_failover.sh](file:///home/bennyboy/dev/mixpad_rea/services/wifi_failover.sh).
  2. **`dnsmasq` Wildcard Socket Binding (`user=root`, no `bind-interfaces`, `no-resolv`)**:
     - Stock `/etc/group` has no `dip` group (requiring `user=root`), and `bind-interfaces` caused `Cannot assign requested address` or dropped broadcast `255.255.255.255:67` `DHCPDISCOVER` frames.
     - **Fix**: Generated `/tmp/dnsmasq.conf` with `user=root`, `dhcp-authoritative`, `no-resolv`, `address=/#/10.201.126.1`, and `dhcp-option=3/6/114`. Verified live in syslog: `dnsmasq-dhcp: DHCP, IP range 10.201.126.50 -- 10.201.126.150, lease time 12h`.
  3. **Station Daemon Teardown (`killall -9 dhcpcd wpa_supplicant` & `p2p0 down`)**:
     - Ensured `dhcpcd` is terminated with `SIGKILL` before AP mode so it cannot flush `10.201.126.1` from `wlan0`, and added `ensure_ap_services_healthy()` to the AP loop.

### Issue #2: Recovery Screen Layout Update (DEPLOYED)
* **Completed**: [src/drivers/mixpad_drm_view/make_recovery_image.py](file:///home/bennyboy/dev/mixpad_rea/src/drivers/mixpad_drm_view/make_recovery_image.py) includes the `5 MIN IDLE` header badge and `• Reverts to Wi-Fi if idle 5m` notice, deployed to `/userdata/recovery_screen.raw`.

### Issue #3: Captive Portal Wi-Fi SSID Scan Dropdown (RESOLVED)
* **Previous Symptom**: `/api/scan` returned `[]` in SoftAP mode, requiring manual SSID entry.
* **Root Causes Identified & Fixed**:
  1. **`ifconfig wlan0 down` Flushes `cfg80211` BSS Cache**: Bringing `wlan0` down before starting `hostapd` clears the kernel's `iw dev wlan0 scan dump` cache.
  2. **Blocking `iw dev wlan0 scan` on Realtek RTL8723DS**: Running synchronous `iw dev wlan0 scan` (or `scan ap-force`) can block indefinitely in `__skb_recv_datagram` if the Realtek `8723ds` driver does not emit the expected netlink multicast scan-complete event.
  3. **Fix**:
     - Use non-blocking `/usr/sbin/iw dev wlan0 scan trigger [ap-force]` followed by `sleep 2` and `/usr/sbin/iw dev wlan0 scan dump` to populate `/tmp/wifi_scan_cache.txt` both in Station mode and immediately before tearing down `wlan0` in [services/wifi_failover.sh](file:///home/bennyboy/dev/mixpad_rea/services/wifi_failover.sh).
     - Updated [src/daemons/mixpad_portal/mixpad_portal.c](file:///home/bennyboy/dev/mixpad_rea/src/daemons/mixpad_portal/mixpad_portal.c) (`scan_wifi_networks()`) to merge `/tmp/wifi_scan_cache.txt` and live `scan dump`, unescape `\xHH` UTF-8 SSIDs (e.g., `my-wifi-invités`), deduplicate multiple mesh BSSIDs by strongest RSSI, sort descending by RSSI, and provide a `Rescan` button (`/api/scan?refresh=1`).

### Issue #4: Improv Wi-Fi BLE Discovery in Chrome WebBluetooth & Home Assistant (RESOLVED)
* **Previous Symptom**: `MixPad-D1-Improv` appeared in Android's system Bluetooth Settings (via Classic BR/EDR inquiry), but did not appear in Chrome WebBluetooth (`https://www.improv-wifi.com`) or Home Assistant.
* **Root Causes Identified & Fixed**:
  1. **31-Byte Legacy BLE Advertisement Overflow in BlueZ 5.64**: BlueZ's `LEAdvertisingManager1` on Linux 4.4 emitted duplicate `Flags` AD elements and dropped the 18-byte 128-bit Improv Service UUID (`00467768-6228-2272-4663-277478268000`), omitted the Scan Response `LocalName`, and set a slow `1280ms` advertising interval. Chrome WebBluetooth filters strictly on the 128-bit Service UUID in the BLE advertisement.
  2. **SoftAP-to-Station Handoff on BLE Credential Write**: Previously, `mixpad_ble_improv` only called `wpa_cli reconfigure` when credentials were submitted, which failed when `hostapd` was running in Recovery AP mode.
  3. **Fix**:
     - Updated [src/daemons/mixpad_ble_improv/mixpad_ble_improv.c](file:///home/bennyboy/dev/mixpad_rea/src/daemons/mixpad_ble_improv/mixpad_ble_improv.c) (`apply_hci_ble_advertising()`) to program the RTL8723DS controller directly via `hcitool -i hci0 cmd` with an exact 31-byte Advertising Data PDU (`Flags 0x06` [3B] + `Service Data 0x4677` [10B] + `128-bit UUID` [18B]), an 18-byte Scan Response PDU (`Complete Local Name: MixPad-D1-Improv`), `100ms` advertising interval, and Classic BR/EDR inquiry scan disabled (`hciconfig hci0 noscan`).
     - Updated `handle_rpc_command()` to tear down `hostapd`/`dnsmasq` and start `wpa_supplicant` + `dhcpcd` when credentials arrive over BLE, report `STATE_PROVISIONED (0x04)` and the redirect URL over BLE GATT notifications, and then transition cleanly via `/oem/wifi_failover.sh sta`.
     - Added `evict_competing_bt_processes()` and `/tmp/ble_recovery_lock` so `mixpad_ble_improv` inspects `/proc/net/{hci,l2cap,rfcomm,sco}` and `/proc/<pid>/fd/*` at startup and every 4 seconds, forcefully evicting (`SIGKILL`) any non-system process holding Bluetooth sockets or running BLE scans (`LE_Set_Scan_Enable = 0x00`) while Recovery Mode is active, and shutting `hci0` `DOWN` when in normal Station mode.

### Issue #5: Static IP Addressing vs. DHCP in Main App, Failover Portal & BLE Improv (IMPLEMENTED)
* **Main Web UI (`/oem/mixpad_webd`)**:
  - Added dedicated **Wi-Fi Network** tab with real-time RF telemetry (RSSI dBm, quality %, link speed, BSSID, frequency, IP, MAC).
  - Added 2.4 GHz network scan dropdown with signal bars (`▂▄▆█`), password reveal toggle, and custom/hidden SSID support.
  - Added **IPv4 Addressing Mode** card (Automatic DHCP vs. Static IP with IP, Netmask, Gateway, DNS fields).
* **Captive Portal (`mixpad_portal.c`)**:
  - Added IPv4 Addressing selector and static IP fields to the recovery portal form (`PORTAL_HTML`).
  - Added input validation requiring an IP address when Static IP is selected.
  - Updates `/userdata/cfg/network.json` on connect: writes `dhcp=false` and static IP parameters when chosen; resets to `dhcp=true` when DHCP is selected.
* **BLE Improv DHCP Invariable Revert (`mixpad_ble_improv.c`)**:
  - The BLE Improv standard only transmits SSID and password. Whenever a user submits credentials via BLE Improv, it **unconditionally resets `/userdata/cfg/network.json` to `dhcp=true`** (clearing any static IP fields while preserving `hostname`), ensuring the device safely re-attaches to network routing.
* **Failover Watchdog Idle Timeout**:
  - If the 5-minute AP recovery idle timer expires without user interaction, `wifi_failover.sh` transitions back to station mode without touching `network.json`, preserving any previously configured Static IP in case the router was only temporarily rebooting.
* **Network Orchestrator (`services/apply_network.sh`)**:
  - Centralized shell orchestrator invoked on boot, failover handoff, and config changes:
    - If `dhcp=true`: terminates static overrides and starts/rebinds `dhcpcd wlan0 -AL -t 30 &`.
    - If `dhcp=false`: kills `dhcpcd`, runs `ifconfig wlan0 <ip> netmask <mask> up`, sets the default gateway route, and writes `/tmp/resolv.conf`.

---

## 6. Repository Layout & Key File Reference

```
mixpad_rea/
├── assets/
│   ├── screens/                  # Display bitmaps & raw DRM frames (170x320)
│   │   ├── ha_icon.png           # Home Assistant official logo
│   │   ├── home_assistant_screen.png / .raw (217,600 bytes, 32bpp BGRA)
│   │   └── recovery_screen.png / .raw (217,600 bytes, 32bpp BGRA)
│   └── audio/                    # Hardware audio validation recordings
│       ├── test_i2s.wav
│       ├── test_mic.wav
│       ├── test_mic_boosted.wav
│       └── test_mic_normalized.wav
├── docs/                         # Architecture, hardware, and decompilation dossiers
├── services/                     # System supervisors deployed to /etc & /oem
│   ├── S01logging                # BusyBox syslogd/klogd overlay sourcing /tmp/syslogd.env (/etc/init.d/S01logging)
│   ├── S50dropbear               # Early-boot SSH, Telnet & keepalive overlay (/etc/init.d/S50dropbear)
│   ├── S98_lunch_init            # Minimal hardware init overlay (/etc/init.d/S98_lunch_init)
│   ├── power-key.sh              # Physical button action overlay (/etc/power-key.sh)
│   ├── system_init.sh            # Core system hardening & failsafe orchestrator (/oem)
│   ├── user_services.sh          # User-facing UI & application launcher (/oem)
│   ├── proc_limits.sh            # Cgroup & ulimit resource controller (/oem)
│   ├── wifi_failover.sh          # 3-minute outage & button failover monitor (/oem)
│   ├── apply_network.sh          # Live IPv4 addressing manager (DHCP vs Static IP) (/oem)
│   └── btn_listener.sh           # Non-invasive /dev/input/event3 button reader (/oem)
├── src/                          # Cross-compiled C sources (glibc 2.29 aarch64)
│   ├── daemons/
│   │   ├── mixpad_btn_daemon/    # Hardware button event listener (KEY_F2)
│   │   ├── mixpad_portal/        # Lightweight captive portal HTTP server
│   │   └── mixpad_ble_improv/    # WebBluetooth Improv Wi-Fi GATT service
│   ├── drivers/
│   │   ├── mixpad_drm_view/      # Screen Orchestrator & image generators
│   │   └── mixpad_dimmer/        # PL7211 DSP UART driver
│   └── Makefile                  # Unified cross-compilation harness
└── skills/mixpad-os/SKILL.md     # This comprehensive skill guide
```

---

## 7. Operational Runbook: Deploying & Validating

### Target Device Credentials
* IP: `192.168.1.231` (Primary Wi-Fi) / `10.201.126.1` (Recovery AP)
* User: `root`
* SSH Key: `mixpad_d1_ecdsa` (`ssh -i mixpad_d1_ecdsa root@192.168.1.231`)
* Target Architecture: `aarch64` (glibc 2.29, kernel 4.4.194)

### Step 1: Remount /overlay and /oem as Read-Write
```bash
ssh -i mixpad_d1_ecdsa root@192.168.1.231 "mount -o remount,rw /overlay && mount -o remount,rw /oem"
```

### Step 2: Deploy Updated Scripts, Daemons & Assets
```bash
scp -i mixpad_d1_ecdsa services/S01logging services/S50dropbear services/S98_lunch_init root@192.168.1.231:/etc/init.d/
scp -i mixpad_d1_ecdsa services/power-key.sh root@192.168.1.231:/etc/power-key.sh
scp -i mixpad_d1_ecdsa services/proc_limits.sh services/btn_listener.sh services/wifi_failover.sh services/system_init.sh services/user_services.sh build/arm64/mixpad_configd build/arm64/mixpad_dimmerd build/arm64/mixpad_dimmer_coordinator build/arm64/mixpad_buttond build/arm64/mixpad_webd build/arm64/mixpad_dimmer root@192.168.1.231:/oem/
scp -i mixpad_d1_ecdsa src/daemons/mixpad_portal/mixpad_portal src/daemons/mixpad_ble_improv/mixpad_ble_improv src/drivers/mixpad_drm_view/mixpad_drm_view root@192.168.1.231:/userdata/
scp -i mixpad_d1_ecdsa assets/screens/recovery_screen.raw root@192.168.1.231:/userdata/recovery_screen.raw
ssh -i mixpad_d1_ecdsa root@192.168.1.231 "chmod 755 /etc/init.d/S01logging /etc/init.d/S50dropbear /etc/init.d/S98_lunch_init /etc/power-key.sh /oem/*.sh /oem/mixpad_* /userdata/mixpad_* && sync && mount -o remount,ro /overlay && mount -o remount,ro /oem"
```

### Step 3: Trigger Failover & Verify
1. Press button 7 times rapidly (or execute `/oem/wifi_failover.sh ap &`).
2. Screen displays updated **Wi-Fi Failover Active** screen with `5 MIN IDLE` badge.
3. Check `hostapd` and `dnsmasq` processes:
   ```bash
   ps aux | grep -E 'hostapd|dnsmasq|portal|improv'
   ```
4. Verify Wi-Fi SSID `MixPad-D1-Recovery` assigns DHCP lease `10.201.126.x`.
5. Connect to `http://10.201.126.1/` to submit Wi-Fi credentials.
6. Verify device connects to primary Wi-Fi, chime plays, and screen reverts to Home Assistant standby.

---

## 8. Web Console, WebSocket/REST API & Home Assistant Roadmap (`mixpad_webd`)

* **Daemon**: `/oem/mixpad_webd` listens on `:80` (Station mode) and `:8080`, serving the Web Console (with disk override support at `/oem/www`), bi-directional WebSocket RPC & push (`ws://<ip>/api/ws`), REST/sensor endpoints (`/api/info`, `/api/sensors`, `/api/dimmer`, `/api/display`, `/api/button`, `/api/screen`, `/api/config`, `/api/logs`, `/api/events`), and Prometheus metrics (`/metrics`).
* **Port 80 Coexistence**: `services/wifi_failover.sh` stops `mixpad_webd` before starting `mixpad_portal` (`:80`) in Recovery SoftAP mode and restarts `mixpad_webd` when returning to Station mode.
* **Full API & Future Roadmap**: See [`docs/architecture/web_api_and_ha_integration.md`](file:///home/bennyboy/dev/mixpad_rea/docs/architecture/web_api_and_ha_integration.md) for the complete WebSocket/REST specification and the roadmap for `custom_components/mixpad_d1`, `media_player` speaker output, two-way WebRTC audio/video intercom (`go2rtc` / Wyoming), Bluetooth A2DP sink $\rightarrow$ Music Assistant HTTP radio stream, and Bluetooth BLE proxy.
