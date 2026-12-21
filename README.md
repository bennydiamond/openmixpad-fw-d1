# MixPad Open Firmware

Open, fully local software for the **Orvibo MixPad D1** smart dimmer (model `2400000005`, PCB `V70X`).

The D1 is a wall dimmer with a small touch screen, built around a Rockchip RK3326 running Linux. Out of
the box it depends on Orvibo's cloud. This project replaces that software with daemons, drivers and a
touch UI that run entirely on the device, so it works offline.

You control the dimmer from the device itself (touch screen and physical button), from the embedded
web console, or over its REST and WebSocket API. The goal is to integrate it into **Home Assistant**
through a custom integration (planned). Sensor and health data can also be sent to outside collection
systems, such as a Prometheus scraper or a remote syslog server.

<p align="center">
  <img src="docs/images/bench.webp" alt="A MixPad D1 running the touch UI benchmark page, showing the slider, frame rate and GPU timings" width="300">
</p>

It started as a reverse-engineering effort. The notes from it are in [`docs/`](docs/), and the code
here is a clean-room implementation rather than a copy of the vendor's.

### About the AI behind it

This project relies heavily on AI. The initial investigation of how the system works was done with
[REA](https://github.com/morluto/rea), in particular its MCP tools, which were key to understanding the
interface to the baseboard and its Prolific PL7211 dimmer chip. Much of the code and documentation was
written with AI coding agents under the owner's direction, and tested on a real device. Thanks to the
REA authors for the tooling.

> **AI coding agents:** project context, commands and rules written for you are in
> [`AGENTS.md`](AGENTS.md). Start there.

## What it does

- **Dimming.** Drives the PL7211 dimmer chip directly: on/off, brightness, fades and dimming curves, with
  AC voltage, power and fault readings.
- **Touch UI.** A Flutter interface on the 170x320 screen, with a slider mode and a single-button
  *switch mode*.
- **Physical button.** Single, double and triple click, hold-to-ramp, and a hardware gesture for
  emergency recovery.
- **Ambient light sensor.** The STK3311 light sensor is read continuously and exposed as a sensor
  endpoint (illuminance in lux), so it can feed automations or external systems.
- **Web console and API.** A web UI plus a REST API and a WebSocket stream to control the dimmer and
  display and to read state and sensors (voltage, power, light, SoC temperature, Wi-Fi signal).
- **Data export.** A Prometheus `/metrics` endpoint to scrape, and optional forwarding of logs to a remote
  syslog server. These only send data out; they do not control the device.
- **Wi-Fi recovery.** If Wi-Fi is lost, or on request, the device opens a setup hotspot with a captive
  portal and a Bluetooth LE (Improv Wi-Fi) provisioning service.
- **Thermal protection.** A watchdog keeps the device below a temperature ceiling inside the wall box.
- **Safe updates.** A small C updater installs SHA-256-checked packages and keeps a permanent recovery
  suite, so a bad update should not lock you out.
- **Always-on remote access.** SSH (port 22, with a key or a password) and an emergency telnet console (port 23) start
  early in boot, before the rest of the system, and a watchdog restarts them within seconds if they die.
  They also run at the highest priority and are protected from the out-of-memory killer, so you can
  still get in when something else has gone wrong.
- **No cloud.** Nothing here talks to Orvibo.

## Status

| Area | State |
| :--- | :--- |
| Dimmer, touch UI, button, display, backlight, light sensor | Working |
| Web console, REST/WebSocket API, Prometheus metrics | Working |
| Wi-Fi recovery hotspot, captive portal, BLE provisioning | Working |
| Thermal watchdog, process priority tiers, SSH hardening | Working |
| Update packages: SHA-256-checked archives, pushed over SSH, uploaded in the web console, or fetched from a release URL after you confirm; each component has its own version | Working |
| Update failsafe: a permanent recovery suite (updater, emergency web interface, on-screen status) that lives on its own dedicated partition and is replaced in two slots, and an interrupted update puts the device into Recovery Mode on the next boot | Working |
| Home Assistant integration (`integrations/home_assistant`, a submodule; see [`web_api_and_ha_integration.md`](docs/architecture/web_api_and_ha_integration.md) §4 for how to install it): the dimmer and screen lights, sensors with per-sensor update intervals, the button as an event, a subset of the settings, and an association between a device and its Home Assistant shown by a pill in the web console. Tried on a real device with a real Home Assistant (`scripts/ha.sh check`); no discovery or encryption yet | In progress |
| Home Assistant entities on the touch screen, to control: lights and dimmers (RGB, colour temp, effects), switches/toggles, buttons/scenes/scripts, covers, valves, climates, fans, humidifiers, water heaters, locks, alarms (keypad-free), vacuums, lawn mowers, to-do lists, timers, counters, sirens, remotes, updates, numbers, selects, and dates/times | Working |
| Home Assistant values on the touch screen, to read only: sensors, binary sensors, weather, climate (with target temp), locks, covers, alarms, vacuums, lawn mowers, people (zone name only, never coordinates), media players (what is playing, with album art), calendars (the current or next event, browsable), to-do lists (the open items), fans, humidifiers, water heaters, valves, air quality sensors, and single values (numbers, selects, text, dates and times, buttons and events, update availability, sirens, remotes, camera and image snapshots, geo locations (the distance, never coordinates), and the helpers) | Working |
| Speaker and video player as a `media_player` (TTS, chimes, Music Assistant, and hardware-decoded HLS/RTSP/HTTP video streams with up to 2x RGA source-crop zoom and horizontal pan) | Working |
| Two-way intercom on the camera/video overlay (large bottom Push-to-Talk / Intercom button overlaid on the video feed, streaming dual PDM MEMS microphone audio back to Home Assistant / `go2rtc`) | Planned |
| Bluetooth audio sink and BLE proxy | Planned |

How updates and recovery work is in [`software_updates.md`](docs/architecture/software_updates.md) and
[`deploy/README.md`](deploy/README.md).

Remaining planned items and open TODOs are tracked in [`docs/TODO.md`](docs/TODO.md).

## Limitations

- **One hardware revision, one firmware.** Everything was developed and tested on model `2400000005`,
  PCB `V70X`, running Orvibo's latest official software update. The original software version (the one
  with the adb shell still open) has not been tried, and its libraries may differ from the ones in
  `sysroot/`. Other Orvibo hardware will probably not work unchanged.
- **You need root over SSH.** Installing this means getting a key onto the device; there is no
  one-click installer (see the [FAQ](#faq)). See [Your device](#your-device).
- **Telnet is an unsecured backdoor.** The emergency console on port 23 is always on and takes no
  password: anyone on your network can get a root shell. It is there to keep the device recoverable
  while this is still being developed, and it may be removed later. Keep the device on a trusted
  network, and do not expose it to the internet.
- **SSH accepts a password as well as keys.** The scripts here use a key, but the device's root
  password is a default documented in
  [`provisioning_and_hardening.md`](docs/architecture/provisioning_and_hardening.md). Change it if
  others share your network.
- **Flashing is at your own risk.** The recovery suite is built to keep the device reachable, but this
  is unofficial firmware on mains-connected hardware. Read the recovery docs before touching the update
  path.
- **Known issue: a Bluetooth tool can hang during the switch to Wi-Fi.** `bluetoothctl` sometimes never returns
  there; a timeout keeps it from blocking the Wi-Fi supervisor, but the cause is not found. Fix later; see
  [`wifi_recovery_and_provisioning.md`](docs/architecture/wifi_recovery_and_provisioning.md), section 6.8.
- **Closed parts remain.** The kernel, the Wi-Fi/Bluetooth firmware and the Mali GPU driver are the
  vendor's and are not rebuilt here.

## FAQ

**Why not just build a new Buildroot image for this device?**
Because the end goal is to install this without taking the dimmer off the wall. Flashing a new Buildroot
image through Rockchip's tools means opening the device and soldering onto it. So this project reuses the
Buildroot system the device already ships with (the same kernel, root filesystem and system libraries)
and adds its own software on top, over SSH. The root filesystem image is never rewritten.

**Is there a fully software-only way to take over a stock device?**
Not yet; finding one is the goal. Today a stock device is converted by hand over SSH (or the UART
console), following the procedure below, and there is no one-step installer. Orvibo's official OTA update
process is being looked into as a way to make the first step software-only too.

**How do I convert a stock device?**
Read [`lean_system_and_boot.md`](docs/reverse_engineering/lean_system_and_boot.md) for what the stock
system is and what gets removed or kept, then follow
[`provisioning_and_hardening.md`](docs/architecture/provisioning_and_hardening.md) for the procedure.
Once a device is converted, `scripts/deploy.sh` keeps it up to date.

**Can I go back to the stock software?**
Only before the cleanup step of the procedure, which deletes the stock applications from the device. The
rollback is described in `lean_system_and_boot.md`; after the cleanup, restoring Orvibo's software would
need a copy of it from elsewhere.

## Getting started

**You need:** Docker with the Compose plugin, on Linux or macOS. Nothing else: the compilers, Go and
Flutter all live in a container. To run what you build, you also need a MixPad D1 on your network that
you can `ssh` into as root with a key.

```bash
git clone --recurse-submodules https://github.com/bennydiamond/mixpad_rea && cd mixpad_rea
scripts/init.sh                  # gets the build images and the SDKs (a few minutes, ~1 GB)
$EDITOR scripts/local.env        # your device's address and ssh key (see "Your device" below)

scripts/build.sh                 # build everything, including both update packages
scripts/test.sh                  # unit tests
scripts/simulator.sh             # see the touch UI on your PC, no device needed
scripts/deploy.sh                # put what you built on your device
```

Building needs no device: the libraries the programs link against are committed in
[`sysroot/`](sysroot/), so a fresh clone builds the whole project.

### Your device

The scripts that talk to a device (`deploy.sh`, `status.sh`, `logs.sh`) read which one from
`scripts/local.env`, which git ignores. `init.sh` creates it from
[`scripts/local.env.example`](scripts/local.env.example):

```bash
MIXPAD_DEVICE=root@192.168.1.50       # the device's address (a bare IP means root@IP)
SSH_IDENTITY_FILE=mixpad_d1_ecdsa     # the ssh private key that logs in to it
```

A relative key path is relative to the repository root. To use another device for one command, pass
`--device` and `--identity`:

```bash
scripts/status.sh --device root@192.168.1.60 --identity ~/.ssh/other_key
```

The device accepts the public keys listed in `/oem/ssh_keys/authorized_keys`; setting that up is
described in [`lean_system_and_boot.md`](docs/reverse_engineering/lean_system_and_boot.md)
(*Persistent Root Access & SSH Keys*). Check it with `ssh -i <key> root@<address>`.

## Using it

<p align="center">
  <img src="docs/images/web_ui_sample.webp" alt="The web console: live dimmer control, sensor readings and the dimmer and coordinator settings" width="800">
</p>

Once running, the device serves its web console on `http://<device-ip>/`. The API is documented in
[`web_api_and_ha_integration.md`](docs/architecture/web_api_and_ha_integration.md).

```bash
curl http://<device-ip>/api/info        # device and version
curl http://<device-ip>/api/sensors     # voltage, power, light, temperature
curl http://<device-ip>/metrics         # Prometheus
```

Pressing the front button seven times in a row opens the recovery hotspot (`MixPad-D1-Recovery`).
Holding it for 30 seconds reboots the device.

The screen shows what state it is in. Normally it shows the standby screen (left). In recovery mode
(right) it tells you how to reach the device: join the `MixPad-D1-Recovery` hotspot and open the
captive portal, or provision Wi-Fi over Bluetooth LE from Home Assistant or Chrome.

<p align="center">
  <img src="assets/screens/home_assistant_screen.png" alt="The standby screen: the OpenMixPad logo and the word Standby" width="200">
  &nbsp;&nbsp;&nbsp;
  <img src="assets/screens/recovery_screen.png" alt="The recovery screen: hotspot name, portal address, BLE provisioning name and the 30 second reboot hint" width="200">
</p>

## Developing

Everything goes through [`scripts/`](scripts/); each script explains itself with `--help`.

| Script | Purpose |
| :--- | :--- |
| [`init.sh`](scripts/init.sh) | Set up a machine: pulls the published build images (or builds them), then the Flutter SDK, packages, Go modules. Safe to re-run. |
| [`build.sh`](scripts/build.sh) | No argument: everything. Otherwise a set (`go`, `native`, `flutter`, `full`, `ui`) or a component (`mixpad_webd`, ...). |
| [`test.sh`](scripts/test.sh) | Go, Flutter, shell, C recovery suite (`test.sh c`) and Home Assistant integration tests (`test.sh ha`). |
| [`lint.sh`](scripts/lint.sh) | `gofmt`, `go vet`, Dart analysis, `shellcheck`, `ruff`. `--fix` formats Go and Python. |
| [`ha.sh`](scripts/ha.sh) | A throwaway Home Assistant on this PC (`up`, `down`, `logs`, `reset`) and `check`, which adds your device to it through the real config flow and exercises it. |
| [`simulator.sh`](scripts/simulator.sh) | The touch UI in a window on your PC. `--mode switch` shows the single-button mode. |
| [`deploy.sh`](scripts/deploy.sh) | No argument: quick copy of everything built, then restart. A component name: just that one. `full` or `ui`: install an update package. `bootstrap`: first-time setup. `--dry-run` previews. |
| [`status.sh`](scripts/status.sh), [`logs.sh`](scripts/logs.sh) | Read a device's state and logs without changing it. |
| [`shell.sh`](scripts/shell.sh) | A shell in the build container. |
| [`clean.sh`](scripts/clean.sh) | Remove build outputs (`--all` also removes images and caches). |

A typical change to one daemon:

```bash
scripts/build.sh mixpad_webd
scripts/test.sh go
scripts/deploy.sh mixpad_webd
scripts/logs.sh -f mixpad_webd
```

To build an **update package** and install it on the device (everything runs in the build container):

```bash
scripts/build.sh full --version 2026.11.16   # Go, C and Flutter, then build/update/full/mixpad-update.tar.gz
scripts/deploy.sh full --dry-run             # say what it would do, touch nothing
scripts/deploy.sh full                       # send it over SSH and install it through the device's updater
scripts/status.sh                            # check the result: services, versions, file integrity
```

`scripts/build.sh` with no argument builds both packages; `--version` is only a label (the default is the build date
and time). For a UI-only change, `scripts/build.sh ui` and `scripts/deploy.sh ui` build and install the smaller `ui`
package (the web console and the whole Flutter stack); a `full` update ends with a reboot of the device (about a minute,
`deploy.sh` waits for it), a `ui` update does not. The device installs a package through its permanent recovery
suite (checked, with a fallback to recovery mode if the update fails), and the screen shows the progress. You can also
upload the `.tar.gz` in the web console (*Software Update*), or point the console at a hosted `mixpad-update.json`.
A first-time device needs `scripts/deploy.sh bootstrap` once (it installs the recovery suite). What a package contains
and how an update runs: [`deploy/README.md`](deploy/README.md) and
[`software_updates.md`](docs/architecture/software_updates.md).

A plain `scripts/deploy.sh` (no `full` or `ui`) is a dev deploy, not a package: it copies files and leaves the device's
installed-state record alone, so `status.sh` reports a file mismatch until a package is installed.

Things worth knowing before you start:

- The target is aarch64 Linux with **glibc 2.29** and BusyBox. The build container's toolchain is
  deliberately old to match: do not "modernise" it or link against the host's libc. See
  [`docker/README.md`](docker/README.md).
- Builds use no network: Go runs with `GOPROXY=off` from your module cache, and `scripts/init.sh` is
  what downloads things.
- Flutter is pinned (flutter-elinux, Flutter 3.27.1, Dart 3.6): no newer language features or packages. The previous
  stack, Flutter 3.0.4 / Dart 2.17, is kept on the branch `flutter-3.0.4`; how to go back is in
  [`flutter_upgrade_plan.md`](docs/architecture/flutter_upgrade_plan.md) (*Rolling back to 3.0.4*).
  UI performance on this GPU is tight; read
  [`flutter_ui_performance_guidelines.md`](docs/architecture/flutter_ui_performance_guidelines.md)
  before adding widgets.
- Scripts under `services/` run on BusyBox `ash`: no bashisms.
- Commits follow `type(scope): summary` (`feat`, `fix`, `build`, `docs`, ...), with a body explaining
  why. Update the docs in the same change as the behaviour they describe, in the document that owns the
  topic (the table below).

### Repository layout

| Path | Contents |
| :--- | :--- |
| `src/go/mixpad/` | Go daemons (D-Bus services, web console) and the update packager |
| `src/daemons`, `src/drivers`, `src/lib` | C and C++ daemons, peripheral drivers, shared libraries |
| `src/recovery` | The on-device updater and permanent recovery suite |
| `src/ui/mixpad_flutter_gui/` | Flutter touch UI |
| `services/` | Boot and runtime shell scripts installed on the device |
| `deploy/` | Update package spec and SSH push tooling |
| `integrations/home_assistant/` | The Home Assistant integration: a git submodule, its own repository ([`openmixpad-ha`](https://github.com/bennydiamond/openmixpad-ha)) |
| `tests/ha_live/` | End-to-end check of the integration against a real device (`scripts/ha.sh check`) |
| `scripts/`, `docker/`, `sysroot/` | The project's tooling, build container, and device libraries to link against |
| `docs/` | Documentation (below) |
| `tools/perf/` | UI performance tooling |

## Documentation

Detail lives in [`docs/`](docs/), not here.

| If you want to know about | Read |
| :--- | :--- |
| How the daemons talk to each other | [`dbus_daemons_and_ipc.md`](docs/architecture/dbus_daemons_and_ipc.md) |
| The web console and API | [`web_api_and_ha_integration.md`](docs/architecture/web_api_and_ha_integration.md) |
| How the LCD UI gets its widgets, and the widget preview (offscreen render) | [`lcd_ui_process_and_widget_preview.md`](docs/architecture/lcd_ui_process_and_widget_preview.md) |
| Camera video on the LCD: FFmpeg 4.1 limits, the HLS proxy, delay, a newer FFmpeg, two-way audio plan | [`camera_video_and_two_way_audio.md`](docs/architecture/camera_video_and_two_way_audio.md) |
| Wi-Fi failover, captive portal, BLE provisioning | [`wifi_recovery_and_provisioning.md`](docs/architecture/wifi_recovery_and_provisioning.md) |
| The Home Assistant Bluetooth proxy (design) | [`ha_bluetooth_proxy_design.md`](docs/architecture/ha_bluetooth_proxy_design.md) |
| Updates and recovery | [`software_updates.md`](docs/architecture/software_updates.md), [`deploy/README.md`](deploy/README.md) |
| Boot loops and factory reset (design) | [`boot_loop_recovery_and_factory_reset.md`](docs/architecture/boot_loop_recovery_and_factory_reset.md) |
| Settings backup and restore (design) | [`settings_backup_and_restore.md`](docs/architecture/settings_backup_and_restore.md) |
| Thermal control | [`thermal_watchdog_and_governor.md`](docs/architecture/thermal_watchdog_and_governor.md) |
| The stock Orvibo system: what ran on it, what we removed and kept, and why | [`lean_system_and_boot.md`](docs/reverse_engineering/lean_system_and_boot.md) |
| Converting a stock device: remote access, hardening, the install procedure | [`provisioning_and_hardening.md`](docs/architecture/provisioning_and_hardening.md) |
| Boot splash replacement | [`rockchip_boot_splash_replacement.md`](docs/architecture/rockchip_boot_splash_replacement.md) |
| Chips, pinout, display, touch, audio | [`docs/hardware/`](docs/hardware/) |
| How the vendor firmware works | [`docs/reverse_engineering/`](docs/reverse_engineering/) |
| UI performance reviews: what was measured, fixed and left open, review by review | [`ui_performance_review.md`](docs/architecture/ui_performance_review.md) |
| Process tiers, CPU and memory limits, the remote-access watchdog | [`process_priorities_and_resource_limits.md`](docs/architecture/process_priorities_and_resource_limits.md) |
| Working on a real device (rules for people and agents) | [`skills/mixpad-os/SKILL.md`](skills/mixpad-os/SKILL.md) |
| The build container | [`docker/README.md`](docker/README.md) |
| What is in `sysroot/` and its licenses | [`sysroot/README.md`](sysroot/README.md) |

## License

Free for noncommercial use: personal, hobby, research and noncommercial organizations. The project's own
work is licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE.md); commercial use needs a
separate license from the copyright holder. This is not an open-source license.

[`NOTICE`](NOTICE) lists what that license does **not** cover: the third-party libraries in `sysroot/`
(their licenses are in [`sysroot/README.md`](sysroot/README.md)), the vendor firmware kept for
interoperability research, and the Home Assistant integration in `integrations/home_assistant`, which is its
own repository under GPL-3.0-or-later.
