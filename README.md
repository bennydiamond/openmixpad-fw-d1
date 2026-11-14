# Orvibo MixPad D1 - Reverse Engineering & Open Firmware Bring-Up

Comprehensive reverse engineering, hardware documentation, and clean-room standalone drivers/daemons for the **Orvibo MixPad D1 Smart Dimmer Switch** (Model `2400000005`, PCB `V70X`).

The goal of this project is to replace the proprietary Orvibo cloud software stack with a 100% local, lightweight, open solution suitable for Home Assistant, open-source home automation, and offline operation.

---

## Build, test and deploy: use the scripts

Everything you do with this project goes through the scripts in [`scripts/`](scripts/). They run the
toolchain in a Docker container, so the only thing your machine needs is **Docker with the Compose
plugin** (any Unix-like system). No Go, cross compiler, Flutter or CMake on the host.

| Script | What it does |
| :--- | :--- |
| [`scripts/init.sh`](scripts/init.sh) | One-time (and repeatable) setup: builds the Docker images, fetches the Flutter SDK, engine artifacts, packages and Go modules. |
| [`scripts/build.sh`](scripts/build.sh) | No argument: builds everything, including both update packages. With arguments: just those components or sets (`go`, `native`, `flutter`, `mixpad_webd`, `full`, `ui`, ...). |
| [`scripts/test.sh`](scripts/test.sh) | Runs the unit tests (Go, Flutter, shell script syntax). |
| [`scripts/shell.sh`](scripts/shell.sh) | A shell inside the build container, for anything else. |
| [`scripts/deploy.sh`](scripts/deploy.sh) | Puts what was built onto the device: no argument copies the built files straight in (fast dev loop); `full` or `ui` installs that update package through the real update path; `bootstrap` provisions a new device. |
| [`scripts/simulator.sh`](scripts/simulator.sh) | Compiles the Flutter UI for your PC and opens it in a window, to try layouts and widgets before flashing. |

```bash
scripts/init.sh                       # once
scripts/build.sh                      # everything; packages in build/update/full and build/update/ui
scripts/test.sh
scripts/simulator.sh --mode switch    # look at the UI on the PC

echo 'MIXPAD_DEVICE=root@192.168.1.50' >> scripts/local.env
scripts/build.sh mixpad_webd          # rebuild one daemon...
scripts/deploy.sh mixpad_webd         # ...and push just that file to the device
scripts/deploy.sh full                # or install the whole package like a user would
```

`init.sh` cannot invent the device's own libraries (`/lib`, `/rom/usr/lib`), which the C programs and
the Flutter runner link against. If `mixpad_d1_backup/rootfs_tree` is missing it tells you, and
`scripts/init.sh --sysroot-from root@DEVICE_IP` copies them from a device. Per-machine settings
(device address, ssh key) live in `scripts/local.env`, which is git-ignored.

How the container is built and why (the toolchain is deliberately old, to match the device's libc),
and the known limits, are in [`docker/README.md`](docker/README.md).

---

## Hardware Specifications

| Component | Hardware Details | Linux Interface | Driver / Tool |
| :--- | :--- | :--- | :--- |
| **SoC** | Rockchip RK3326 (Quad Cortex-A35 @ 1.3 GHz) | Linux 4.4.194 aarch64 | Stock Kernel |
| **Dimmer MCU** | Prolific PL7211 (Dedicated Triac Phase-Cut DSP) | UART5 (`/dev/ttyS5` @ 115200 8N1) | [`mixpad_dimmer_cli`](src/drivers/mixpad_dimmer_cli/) |
| **Display** | 170×320 Portrait LCD (Internal GRAM, MCU 8080 bus) | DRM/KMS (`/dev/dri/card0`, connector 66 `DPI-1`) | [`mixpad_drm_view`](src/drivers/mixpad_drm_view/) |
| **Touchscreen** | FocalTech FT6336 (Capacitive Digitizer) | I2C-1 @ 0x38 (`/dev/input/event1`) | [`mixpad_touch_monitor`](src/drivers/mixpad_touch/) |
| **Backlight** | Broadchip BCT3220 (8 discrete current levels) | `/sys/class/backlight/backlight` | [`mixpad_backlight`](src/drivers/mixpad_backlight/) |
| **Pushbutton** | Front Rocker Switch & Privacy Switch | `gpio_keys` (`/dev/input/event3`) | [`mixpad_btn_daemon`](src/daemons/mixpad_btn_daemon/) |
| **Light Sensor** | Sitronix STK3311-X (Ambient Light Sensor) | I2C-2 @ 0x57 (`/sys/class/i2c-dev/i2c-2`) | [`mixpad_light_sensor`](src/drivers/mixpad_light_sensor/) |
| **Audio Playback**| RK809 PMIC Integrated Class-D Diff Amp | ALSA (`hw:0,0` / default, routing `SPK_HP`) | ALSA / `aplay` |
| **Microphones** | Dual MEMS Microphones (PDM Channels 2 & 3 @ 16 kHz) | ALSA PDM (`hw:0,1` ch 2-3) | [`mixpad_mic_stream`](src/drivers/mixpad_audio/) |
| **Wi-Fi** | Realtek RTL8723DS SDIO | `wlan0` (`nl80211` / `wpa_supplicant`) | [`wifi_failover.sh`](services/wifi_failover.sh) |
| **Bluetooth/BLE** | Realtek RTL8723DS UART1 (`/dev/ttyS1` @ 115200) | BlueZ 5.64 (`hci0`) | [`mixpad_ble_improv`](src/daemons/mixpad_ble_improv/) |

---

## Repository Structure

```text
mixpad_rea/
├── assets/                            # Display bitmaps, raw DRM frames & audio recordings
│   ├── screens/                       # 170x320 raw BGRA frames (Home Assistant & Recovery)
│   └── audio/                         # Speaker & PDM microphone test captures
│
├── docs/
│   ├── hardware/                      # Hardware specifications, pinouts & buses
│   │   ├── pinout_and_device_tree.md  # SoC pinout, GPIO map, I2C/UART/PWM allocation
│   │   ├── display_mcu_panel.md       # MCU 8080 parallel bus, DPI-1, DRM dumb buffer model
│   │   ├── touchscreen_ft6336.md      # FT6336 I2C touch digitizer and gestures
│   │   ├── backlight_bct3220.md       # BCT3220 8-level physical current driver
│   │   ├── light_sensor_stk3311.md    # STK3311-X ALS raw ADC & sysfs interface
│   │   ├── audio_speaker_rk809.md     # RK809 Class-D differential audio codec & mixer routing
│   │   ├── microphone_pdm_mems.md     # Dual MEMS PDM mic capture on ch 2-3 @ 16 kHz
│   │   ├── bluetooth_rtl8723ds.md     # RTL8723DS UART1 Bluetooth/BLE architecture
│   │   ├── mixpad_d1.dts              # Decompiled device tree source
│   │   ├── mixpad_d1.dtb              # Compiled device tree blob
│   │   └── images/                    # PCB photos, chip closeups, and board traces
│   │
│   ├── reverse_engineering/           # Proprietary decompilation notes & firmware analysis
│   │   ├── 00_initial_teardown_dossier_v3_obsolete.md # Historical initial teardown & filesystem notes (superseded)
│   │   ├── ember_host_decompilation.md# Deep decompilation analysis of proprietary ember-host
│   │   ├── dimmer_subsystem.md        # Prolific PL7211 UART5 protocol reverse engineering
│   │   ├── touch_to_chip_chain.md     # Execution trace from touch digitizer to PL7211
│   │   ├── lean_system_and_boot.md    # Original boot sequence & bloat service audit
│   │   ├── pl7211_dsp_firmware.bin    # Extracted PL7211 DSP microcode binary
│   │   └── dumps/                     # String, symbol, and log message dumps
│   │
│   └── architecture/                  # System architecture specifications & guides
│       ├── wifi_recovery_and_provisioning.md # SoftAP Failover, Captive Portal & Improv Wi-Fi BLE architecture
│       ├── provisioning_and_hardening.md# SSH hardening, minimal rootfs & security setup
│       ├── dbus_daemons_and_ipc.md    # D-Bus IPC model, mixpad_configd, mixpad_dimmerd, coordinator & buttond
│       ├── flutter_ui_performance_guidelines.md # Measured Flutter UI costs, rules & profiling on the D1
│       └── web_api_and_ha_integration.md # mixpad_webd Web Console, WebSocket/REST API & Home Assistant roadmap
│
├── src/                               # Clean-room driver & software implementations
│   ├── drivers/                       # Standalone peripheral drivers and CLI tools
│   │   ├── mixpad_dimmer_cli/         # C++ PL7211 Dimmer MCU CLI & microcode loader
│   │   ├── mixpad_drm_view/           # Priority-based DRM/KMS Screen Orchestrator daemon
│   │   ├── mixpad_touch/              # FT6336 Touch coordinate & gesture monitor
│   │   ├── mixpad_backlight/          # BCT3220 8-level physical current backlight tool
│   │   ├── mixpad_light_sensor/       # STK3311-X ambient light sensor reader
│   │   └── mixpad_audio/              # PDM 16 kHz dual MEMS mic capture utility
│   │
│   ├── daemons/                       # Production helper daemons
│   │   ├── mixpad_btn_daemon/         # Pushbutton & privacy switch event supervisor
│   │   ├── mixpad_portal/             # Zero-dependency HTTP Captive Portal (port 80)
│   │   └── mixpad_ble_improv/         # Improv Wi-Fi BLE GATT provisioning daemon
│   │
│   ├── lib/                           # Reconstructed shared libraries
│   │   ├── ember-host/                # Clean-room serialbus engine & protocol parser
│   │   └── liborbdimmer/              # Dimmer curve mapping & compensation library
│   │
│   ├── go/                            # Go D-Bus Daemons & Web Console (src/go/mixpad)
│   │   ├── mixpad/cmd/mixpad_configd/            # Central CRC32/.bak config & rsyslog/hostname daemon (org.mixpad.Config)
│   │   ├── mixpad/cmd/mixpad_dimmerd/            # PL7211 UART5 hardware adapter & telemetry daemon (org.mixpad.Dimmer)
│   │   ├── mixpad/cmd/mixpad_dimmer_coordinator/ # Multi-source dimmer coordinator & button policy (org.mixpad.DimmerCoordinator)
│   │   ├── mixpad/cmd/mixpad_buttond/            # Physical button gesture classifier & publisher (org.mixpad.Button)
│   │   ├── mixpad/cmd/mixpad_webd/               # HTTP/WebSocket/SSE Web Console, REST API & Prometheus exporter (:80/:8080)
│   │   └── mixpad/cmd/mixpad_dimmer/             # Go PL7211 CLI & D-Bus client
│   │
│   ├── ui/mixpad_flutter_gui/         # Flutter touch UI (Dart AOT libapp.so for the on-device Flutter engine)
│   │
│   └── Makefile                       # Cross-compilation Makefile targeting glibc 2.29 & arm64 Go daemons
│
├── services/                          # Production runtime scripts & overlays (/etc & /oem)
│   ├── S01logging                     # BusyBox syslogd/klogd overlay sourcing /tmp/syslogd.env (/etc/init.d/S01logging)
│   ├── S50dropbear                    # Early-boot SSH/Telnet overlay & Tier-0 keepalive watchdog
│   ├── S98_lunch_init                 # Minimal hardware init overlay (/etc/init.d/S98_lunch_init)
│   ├── power-key.sh                   # Physical button action overlay (/etc/power-key.sh)
│   ├── system_init.sh                 # Core system hardening & failsafe orchestrator (/oem)
│   ├── user_services.sh               # User-facing UI & application launcher (/oem)
│   ├── proc_limits.sh                 # 5-tier CPU cgroup, OOM & memory limiter (/oem)
│   ├── wifi_failover.sh               # Wi-Fi supervisor, recovery SoftAP, Captive Portal & BLE (/oem)
│   ├── apply_network.sh               # Live IPv4 addressing manager (DHCP vs Static IP) (/oem)
│   └── btn_listener.sh                # Non-invasive /dev/input/event3 button reader (/oem)
│
├── scripts/                           # The way to build, test and deploy: init, build, test, shell, deploy, simulator
│
├── docker/                            # Build container (Dockerfile, compose.yaml) and what runs inside it
│
├── deploy/                            # Update package spec and SSH push tooling (driven by scripts/deploy.sh)
│
├── skills/                            # Agent skill specifications & operational runbooks
│   └── mixpad-os/SKILL.md             # Complete MixPad OS architecture & recovery guide
│
├── tools/
│   └── perf/                          # UI performance tooling: touch injector, ftrace capture & analyzer, recipes
│
└── build/                             # Build output (git-ignored apart from committed arm64 binaries)
```

---

## Building

`scripts/build.sh` (see above) cross-compiles for **aarch64 Linux (glibc 2.29)** inside the build
container. The Makefile in `src/` is what it drives, and `make -C src <target>` still works on a
host that has an `aarch64-linux-gnu` toolchain:

```bash
cd src
make CC=aarch64-linux-gnu-gcc CXX=aarch64-linux-gnu-g++   # drivers, libraries, C daemons
make go                                                   # Go daemons (or go-mixpad_webd, ...)
make build-mixpad_portal                                  # one component of deploy/package.json
```

## Software Updates

The Go packager builds a SHA-256-validated archive that can be pushed over SSH or
downloaded by the device after an explicit user action; the C `mixpad_updater` on
the device installs it. Packages are not signed: every entry is checked by SHA-256
and size. The device
needs no Python, rsync, or tar. See [`deploy/README.md`](deploy/README.md) for
package creation, HTTP installation, and rollout commands. The web console's
Software Update page can upload and verify a package, check a release URL, and
report installed component checksums. Each component carries its own SemVer
version. See
[`docs/architecture/software_updates.md`](docs/architecture/software_updates.md)
for package structure, validation behavior, and version semantics.

---

## Production Daemons & Failover Logic

### 1. Wi-Fi Failover, Captive Portal & BLE Provisioning (`services/wifi_failover.sh`)
- **Normal Operation**: When connected to Wi-Fi, the Screen Orchestrator (`mixpad_drm_view`) displays the Priority 0 Home Assistant standby screen (`/userdata/home_assistant_screen.raw`), the supervisor maintains a warm 2.4 GHz scan cache (`/tmp/wifi_scan_cache.txt`), and the Bluetooth radio remains quiet (`noscan` / `discoverable off`).
- **Failover Trigger**: Either **7 rapid button presses** or **180 seconds continuous Wi-Fi outage**:
  1. Switches the display via `mixpad_drm_view set recovery` (Priority 10) to `/userdata/recovery_screen.raw` (showing SoftAP details, `5 MIN IDLE` auto-revert notice, and 30s hard reboot instructions).
  2. Pre-caches nearby 2.4 GHz Wi-Fi networks (`iw dev wlan0 scan trigger` + `scan dump`) before bringing `wlan0` down.
  3. Raises an open recovery hotspot: `MixPad-D1-Recovery` (`10.201.126.1/24`), with `dnsmasq` distributing DHCP leases (`10.201.126.50–150`), RFC 8910 Captive Portal Option 114 (`http://10.201.126.1/`), and wildcard DNS hijacking (`address=/#/10.201.126.1`).
  4. Launches `mixpad_portal` (Port 80 HTTP Captive Portal with deduplicated/RSSI-sorted SSID dropdown and manualRescan) and `mixpad_ble_improv` (Improv Wi-Fi BLE GATT service).
  5. **Auto-Revert Watchdog**: If no client connects to the recovery SoftAP within **5 minutes (300s)**, automatically tears down the AP and returns to Station mode.
  6. When credentials are submitted via the Captive Portal or BLE Improv:
     - Writes `/userdata/cfg/wpa_supplicant.conf` and transitions back to Station mode.
     - Plays confirmation audio on the speaker.
     - Releases Priority 10 recovery display lock (`mixpad_drm_view release recovery`), returning the LCD to the Home Assistant standby screen.

### 2. 5-Tier Process Priority & Resource Guardrails (`services/proc_limits.sh`)
- **Tier 0 (Critical Remote Access)**: `dropbear` (SSH) & `inetd` (`nice -15`, `oom_score_adj -1000`).
- **Tier 1 (Hardware Failsafe)**: `mixpad_btn_daemon` / `btn_listener.sh` (`nice -10`, `oom_score_adj -800`).
- **Tier 2 (Network Supervisor)**: `wifi_failover.sh` (`nice -5`, `oom_score_adj -500`).
- **Tier 3 (Recovery Services)**: `mixpad_portal` (32 MB cap), `mixpad_ble_improv` (48 MB cap), `hostapd`, `dnsmasq` (`nice 0`, `oom_score_adj 0`).
- **Tier 4 (Userland UI)**: `mixpad_gui` Flutter touch UI (`nice 0`, `oom_score_adj +200`, **no CPU quota** — it needs more than half a core to hold 60 fps during a slider drag) and `mixpad_drm_view` (`nice +10`, `oom_score_adj +400`, 64 MB cap, throttled to $\le 50\%$ of one CPU core via `/dev/cgroup/cpu/userland`).
- **CPU cores**: all four Cortex-A35 cores stay online (stock firmware offlined two). See [`docs/architecture/flutter_ui_performance_guidelines.md`](docs/architecture/flutter_ui_performance_guidelines.md) for the measurements behind both choices.

### 3. Front Button & Privacy Switch (`mixpad_buttond` & `btn_listener.sh`)
- Monitors `/dev/input/event3` (`gpio_keys`).
- **Single / Double / Triple Click & Hold Ramping**: Published on System D-Bus (`org.mixpad.Button`) by `mixpad_buttond` and routed to `mixpad_dimmer_coordinator` (`org.mixpad.DimmerCoordinator`) and `mixpad_webd` WebSocket/SSE clients.
- **7 Rapid Presses**: Immediately triggers emergency Wi-Fi failover SoftAP + Captive Portal + BLE Improv (`/tmp/wifi_force_ap`).
- **30-Second Long Hold**: Initiates system emergency reboot (`sync; reboot -f`).

### 4. Web Console, WebSocket/REST API & Home Assistant Integration (`mixpad_webd`)
- Serves the modern interactive Web Console on `:80` (Station mode) and `:8080`, with hybrid disk override support (`/oem/www`), `ETag` conditional caching, and `gzip` compression.
- **Bi-Directional WebSocket (`ws://<ip>/api/ws`)**: Real-time push stream (`state`, `dimmer`, `button`, `display`, `sensors`, `config`, `fault`) and zero-overhead JSON RPC commands (`dimmer`, `display`, `config.set`, `config.reset`, `screen`, `ping`).
- **REST & Sensor Telemetry (`/api/info`, `/api/sensors`, `/api/dimmer`, `/api/display`, `/api/button`, `/api/config`, `/api/logs`, `/metrics`)**: Exposes PL7211 AC voltage/power/conduction/alarms, STK3311-X ambient light (`illuminance_lux`), RK3326 SoC/GPU thermal zones (`°C`), BCT3220 LCD backlight, and Wi-Fi RSSI for Home Assistant and Prometheus/Grafana.
- **Future Multimedia, Voice Intercom & BLE Proxy Roadmap**: Designed to pair with a unified `custom_components/mixpad_d1` Home Assistant integration, `media_player` speaker output, two-way WebRTC video/audio intercom (`go2rtc` / Wyoming), Bluetooth A2DP sink $\rightarrow$ Music Assistant HTTP radio stream, and Bluetooth BLE proxy. See [`docs/architecture/web_api_and_ha_integration.md`](docs/architecture/web_api_and_ha_integration.md).
