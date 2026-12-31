# MixPad Open Firmware

Open, fully local software for the **Orvibo MixPad D1** smart dimmer (model `2400000005`, PCB `V70X`).

The D1 is a wall dimmer with a small touch screen, built around a Rockchip RK3326 running Linux. Out of
the box it depends on Orvibo's cloud. This project replaces that software with daemons, drivers and a
touch UI that run entirely on the device, so it works offline.

You control it from the device itself (touch screen and physical button), from its web console, from
**Home Assistant** through the [OpenMixPad integration](https://github.com/bennydiamond/openmixpad-ha),
or over its REST and WebSocket API. The touch screen also controls and shows your other Home Assistant
entities, so the dimmer becomes a small room panel.

<p align="center">
  <img src="docs/images/bench.webp" alt="A MixPad D1 running the touch UI benchmark page, showing the slider, frame rate and GPU timings" width="300">
</p>

**See it:** the [screen gallery](docs/gallery.md) (cards, popups and animations) and the
[web interface](docs/web_interface.md) (LCD UI editor and web console).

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

For pictures, see the [screen gallery](docs/gallery.md) and the [web interface](docs/web_interface.md).

### On the wall

- **Dimming.** Drives the PL7211 dimmer chip directly: on/off, brightness, fades and dimming curves, with
  AC voltage, power, energy and fault readings. A single-button *switch mode* suits loads that must not be
  dimmed.
- **Touch UI.** A Flutter interface on the 170x320 screen: pages of 1u, 2u and 3u cards, popups,
  animated icons, a notification drawer and Quick Settings.
- **Physical button.** Single, double and triple click, hold-to-ramp, and a hardware gesture for
  emergency recovery. In dimmer mode a press also brings the brightness slider up on the screen for a moment.
- **Night mode and display care.** Scheduled dimming or screen-off, automatic brightness from the light
  sensor, return to the main page, and an LCD anti-retention cycle.

### With Home Assistant

- **The device in Home Assistant.** The dimmer and screen as lights, the speaker as a `media_player`, the
  sensors with their own update intervals, the front button as an event, and a subset of the settings.
- **Your entities on the screen.** You choose which entities the device may read, and which it may also
  control: lights, switches, covers, valves, climate, fans, humidifiers, water heaters, locks, alarms,
  vacuums, lawn mowers, media players, to-do lists, timers, helpers and more. Others are shown read only:
  sensors, weather, people, calendars, air quality and locations. Nothing is exposed until you choose it.
- **Cameras and video.** Snapshots on cards, live video with hardware decoding, zoom and pan, and overlay
  buttons on the video (a porch light or a door release next to the doorbell camera).
- **Notifications.** Home Assistant sends alerts to the screen, with severities, chimes, images and action
  buttons.
- **Voice satellite.** Wake word detection on the device and Home Assistant's Assist over Wyoming, with
  screens that react to the voice. Custom wake word models can be uploaded.
- **Bluetooth proxy.** The device relays nearby Bluetooth Low Energy devices to Home Assistant, using
  [our fork of btproxy](https://github.com/bennydiamond/btproxy-mixpad), with blocking and filtering in
  the web console.

### Set up and look after

- **Web console.** Settings, a live mirror of the screen, and an editor for the pages and cards that
  previews each card as the device will draw it, including its layout and colours by value or state.
- **Languages.** The screen and the web console speak English or French, following Home Assistant or set
  by hand.
- **API and data export.** A REST and WebSocket API, a Prometheus `/metrics` endpoint, and optional
  forwarding of logs to a remote syslog server.
- **Wi-Fi recovery.** If Wi-Fi is lost, or on request, the device opens a setup hotspot with a captive
  portal and a Bluetooth LE (Improv Wi-Fi) provisioning service.
- **Thermal protection.** A watchdog keeps the device below a temperature ceiling inside the wall box.
- **Updates and recovery.** SHA-256-checked packages installed by a small C updater with a permanent
  recovery suite, boot-loop detection, factory reset, and settings backup and restore.
- **Remote access.** SSH starts early in boot and is restarted if it dies, so you can still get in when
  something else has gone wrong.
- **No cloud.** Nothing here talks to Orvibo.

## Status

In daily development and use on one real device.

| Area | State |
| :--- | :--- |
| Dimmer, touch UI, button, display, backlight, light sensor | Working |
| Web console, LCD UI editor, REST/WebSocket API, Prometheus metrics | Working |
| Home Assistant integration and entities on the screen ([how to install](docs/architecture/web_api_and_ha_integration.md)) | Working; no network discovery, long-run behaviour not yet observed |
| Cameras, video and media player | Working |
| Notifications and voice satellite | Working |
| Bluetooth proxy | Working for advertisements; connections started by Home Assistant not yet tested with a real device |
| Wi-Fi recovery hotspot, captive portal, BLE provisioning | Working |
| Thermal watchdog, process priority tiers, updates, recovery suite | Working |
| Taking over a stock device over the air ([FAQ](#faq)) | Verified on three devices, each reached a different way |
| Our own operating system image (kept in a separate repository) | In development, never run on a device |
| Two-way intercom on the video screen | Planned |
| Bluetooth audio sink, multi-room audio | Planned |

Remaining items are tracked in [`docs/TODO.md`](docs/TODO.md).

## Limitations

- **One hardware revision, one firmware.** Everything was developed and tested on model `2400000005`,
  PCB `V70X`, running Orvibo's latest official software update. The original software version (the one
  with the adb shell still open) has not been tried, and its libraries may differ from the ones in
  `sysroot/`. Other Orvibo hardware will probably not work unchanged.
- **Installing takes some care.** It needs a Linux laptop and a few manual steps (see the [FAQ](#faq)).
  After that, everything goes over SSH (see [Your device](#your-device)).
- **SSH accepts a password as well as keys.** The scripts here use a key, but the device's root
  password is a default documented in
  [`provisioning_and_hardening.md`](docs/architecture/provisioning_and_hardening.md). Change it, or turn SSH
  passwords or SSH itself off, in the web console (*System & Time*, *SSH Access*): with the default password,
  anyone on your network can get a root shell. Keep the device on a trusted network, and do not expose
  it to the internet.
- **Security relies on a trusted home network.** Some traffic is not encrypted (voice, and pictures and video from Home
  Assistant), and the setup hotspot has no password. The [security audit](docs/security_audit_2026-12-27.md) lists the known
  problems, fixed or not, and what to do if you do not trust every device on your network.
- **Use your own SSH key.** [`mixpad_d1_ecdsa.pub`](mixpad_d1_ecdsa.pub) is the maintainer's public key. Put yours in
  `/oem/ssh_keys/authorized_keys` instead, or in the web console (*SSH Access*): the provisioner can generate one.
- **Flashing is at your own risk.** The recovery suite is built to keep the device reachable, but this
  is unofficial firmware on mains-connected hardware. Read the recovery docs before touching the update
  path.
- **No warranty, no liability.** This is unofficial firmware for mains-connected electrical hardware you
  install and operate at your own risk. It is provided "as is", with no warranty of any kind. To the
  fullest extent permitted by law, the authors accept no responsibility for any material damage, property
  loss, fire, or personal injury arising from installing, flashing, or using it. See [`LICENSE.md`](LICENSE.md).
- **Known issue: a Bluetooth tool can hang during the switch to Wi-Fi.** `bluetoothctl` sometimes never returns
  there; a timeout keeps it from blocking the Wi-Fi supervisor, but the cause is not found. Fix later; see
  [`wifi_recovery_and_provisioning.md`](docs/architecture/wifi_recovery_and_provisioning.md), section 6.8.
- **Closed parts remain.** The kernel, the Wi-Fi/Bluetooth firmware and the Mali GPU driver are the
  vendor's and are not rebuilt here.

## FAQ

**Why not just build a new Buildroot image for this device?**
Two reasons. Writing a whole image with Rockchip's tools means opening the device and soldering onto it,
while the goal is to install without taking the dimmer off the wall. And although an image of our own is
being developed, trying it is risky without a spare unit to experiment on: a bad
image could leave the only device unusable. The MixPad D1 is most likely discontinued, so spares will
only get harder to find. So the firmware reuses the system the device ships with (same kernel, root
filesystem and system libraries) and adds its software on top. The root filesystem image is never
rewritten.

**Is there a software-only way to take over a stock device?**
Yes. The stock updater does not check signatures, so a laptop can act as Orvibo's update server and have
the device install SSH, with nothing to open or solder. The device reaches the laptop through an access
point that the laptop runs, or through DNS overrides on your own network. This has been verified on three
real devices: one with the laptop posing as the home Wi-Fi, one with an access point that reused the name
and password of a temporary network, and one with DNS overrides in Pi-hole. A factory-reset device must
first join a Wi-Fi network with Internet access, because the stock Wi-Fi setup fails without it.
[mixpad-provisioner](https://github.com/bennydiamond/mixpad-provisioner) does the takeover for you and has the steps for each method; how it works:
[`stock_ota_takeover.md`](docs/architecture/stock_ota_takeover.md).

**How do I convert a stock device?**
Use [**mixpad-provisioner**](https://github.com/bennydiamond/mixpad-provisioner), a companion repository
with this one as a submodule. It takes over the device as above, backs up what it is about to change, and
installs the firmware in one pass. It needs a Linux laptop with Docker, and either a Wi-Fi adapter that can
be an access point or a DNS server where you can add overrides. To do it by hand instead, see
[`provisioning_and_hardening.md`](docs/architecture/provisioning_and_hardening.md). Once a device is
converted, `scripts/deploy.sh` keeps it up to date and the provisioner is no longer needed.

**Can I go back to the stock software?**
Not with a tested tool. Before it modifies anything, [the provisioner](https://github.com/bennydiamond/mixpad-provisioner) copies the partitions it will change
(`/oem`, `/userdata`, `/orb_data` and the overlay) to your computer, with checksums and notes on restoring
them. Restoring that backup has never been tried, and the optional boot splash replacement writes outside
those partitions. A revert command for the provisioner would be a welcome contribution. Keep the backup:
it is the only copy of your device's stock software.

## Getting started

**You need:** Docker with the Compose plugin, on Linux or macOS. Nothing else: the compilers, Go and
Flutter all live in a container. To run what you build, you also need a MixPad D1 on your network that
you can `ssh` into as root with a key.

```bash
git clone --recurse-submodules https://github.com/bennydiamond/openmixpad-fw-d1 && cd openmixpad-fw-d1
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
described in [`provisioning_and_hardening.md`](docs/architecture/provisioning_and_hardening.md). Check it with `ssh -i <key> root@<address>`.

## Using it

<p align="center">
  <img src="docs/images/web_ui_sample.webp" alt="The web console: live dimmer control, sensor readings and the dimmer settings" width="800">
</p>

What it looks like: [web interface](docs/web_interface.md).

Once running, the device serves its web console on `https://<device-ip>/`, with a certificate of its own
that your browser will ask you to accept (plain HTTP redirects there). The API is documented in
[`web_api_and_ha_integration.md`](docs/architecture/web_api_and_ha_integration.md).

```bash
curl -k https://<device-ip>/api/info        # device and version
curl -k https://<device-ip>/api/sensors     # voltage, power, light, temperature
curl -k https://<device-ip>/metrics         # Prometheus
```

Pressing the front button seven times in a row opens the recovery hotspot (`<hostname>-Recovery`, for example
`OpenMixPad-123456-Recovery`).
Holding it for 30 seconds reboots the device.

The screen shows what state it is in. Normally it shows the standby screen (left). In recovery mode
(right) it tells you how to reach the device: join the `<hostname>-Recovery` hotspot and open the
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
| [`test.sh`](scripts/test.sh) | Go, Flutter, shell, C recovery suite (`test.sh c`), and the check of Home Assistant's words (`test.sh i18n`). |
| [`lint.sh`](scripts/lint.sh) | `gofmt`, `go vet`, Dart analysis, `shellcheck`. `--fix` formats Go. |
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
[`software_updates.md`](docs/architecture/software_updates.md), which also explains releases and the opt-in beta channel.

A plain `scripts/deploy.sh` (no `full` or `ui`) is a dev deploy, not a package: it copies files and leaves the device's
installed-state record alone, so `status.sh` reports a file mismatch until a package is installed.

Things worth knowing before you start:

- The target is aarch64 Linux with **glibc 2.29** and BusyBox. The build container's toolchain is
  deliberately old to match: do not "modernise" it or link against the host's libc. See
  [`docker/README.md`](docker/README.md).
- Builds use no network: Go runs with `GOPROXY=off` from your module cache, and `scripts/init.sh` is
  what downloads things.
- Flutter is pinned (flutter-elinux, Flutter 3.27.1, Dart 3.6): no newer language features or packages. How to go back to the
  previous stack, Flutter 3.0.4 / Dart 2.17, is in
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
| `scripts/`, `docker/`, `sysroot/` | The project's tooling, build container, and device libraries to link against |
| `docs/` | Documentation (below) |
| `tools/perf/` | UI performance tooling |
| `tools/gallery/` | Takes the pictures of the [screen gallery](docs/gallery.md) and the [web interface](docs/web_interface.md) page |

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
| Security: the known problems, what is fixed and what is accepted | [`security_audit_2026-12-27.md`](docs/security_audit_2026-12-27.md), and the design in [`secure_communication.md`](docs/architecture/secure_communication.md) |
| Updates and recovery | [`software_updates.md`](docs/architecture/software_updates.md), [`deploy/README.md`](deploy/README.md) |
| Boot loops and factory reset (design) | [`boot_loop_recovery_and_factory_reset.md`](docs/architecture/boot_loop_recovery_and_factory_reset.md) |
| Settings backup and restore (design) | [`settings_backup_and_restore.md`](docs/architecture/settings_backup_and_restore.md) |
| Thermal control | [`thermal_watchdog_and_governor.md`](docs/architecture/thermal_watchdog_and_governor.md) |
| Converting a stock device: remote access, hardening, the install procedure | [`provisioning_and_hardening.md`](docs/architecture/provisioning_and_hardening.md) |
| Boot splash replacement | [`rockchip_boot_splash_replacement.md`](docs/architecture/rockchip_boot_splash_replacement.md) |
| Chips, pinout, display, touch, audio | [`docs/hardware/`](docs/hardware/) |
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
interoperability research. The [Home Assistant integration](https://github.com/bennydiamond/openmixpad-ha) is
a separate repository under GPL-3.0-or-later.
