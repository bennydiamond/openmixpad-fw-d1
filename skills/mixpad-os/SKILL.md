---
name: mixpad-os
description: Where everything about the Orvibo MixPad D1 smart dimmer (Rockchip RK3326) is documented, and the rules for working on a real device: reading it, changing it, and keeping it recoverable.
---

# MixPad D1: working on the system

This file owns two things: the map of where each topic is documented, and the rules for touching a
real device. It does not repeat what the documents below say; read them for the detail.

## Where things are documented

The documents fall in two groups. Most of the work on this project is on the UI and the web front end,
so the first group is what to read by default. The second group is the stable base layer (hardware,
boot, the daemons underneath): it rarely needs changing, it is long, and it is not needed for UI work,
so leave it unread unless the person asks for it or the task cannot be done without it. When it is
relevant, tell the person it exists so they can ask for it to be loaded.

### UI and front end: read by default

| Topic | Owner |
| :--- | :--- |
| What the project is, status, limits, how to start, commands | [`README.md`](../../README.md) (`scripts/` each have `--help`) |
| Rules for AI agents, conventions | [`AGENTS.md`](../../AGENTS.md) |
| UI design guidelines: gestures, popups, the swipe rules (from the edge, with no end), the anti-clutter pattern | [`ui_design_guidelines.md`](../../docs/architecture/ui_design_guidelines.md) |
| Flutter UI performance rules and measurements | [`flutter_ui_performance_guidelines.md`](../../docs/architecture/flutter_ui_performance_guidelines.md) |
| UI performance reviews: measurements, fixes and open findings, by date | [`ui_performance_review.md`](../../docs/architecture/ui_performance_review.md) |
| Replacing Orvibo's Flutter runner with our own (plan and progress) | [`own_flutter_runner_plan.md`](../../docs/architecture/own_flutter_runner_plan.md) |
| Moving the UI to a newer Flutter (limits, measurements, plan and progress) | [`flutter_upgrade_plan.md`](../../docs/architecture/flutter_upgrade_plan.md) |
| Web console, REST and WebSocket API, the Home Assistant integration (how to install and use it, the association, the update intervals) and what is still planned | [`web_api_and_ha_integration.md`](../../docs/architecture/web_api_and_ha_integration.md) |
| Controlling external Home Assistant entities (integration relay vs. direct REST API, named capabilities without bitfields, unified `media_player` design) | [`ha_entity_control_design.md`](../../docs/architecture/ha_entity_control_design.md) |
| How the LCD UI process gets its widgets, and the widget preview (offscreen render, why the web page never draws a widget) | [`lcd_ui_process_and_widget_preview.md`](../../docs/architecture/lcd_ui_process_and_widget_preview.md) |
| Colour configuration of every widget type (bands, per state, per reading) and its end-to-end test plan | [`widget_colour_configuration_design.md`](../../docs/architecture/widget_colour_configuration_design.md), [`widget_colour_rules_e2e_test_plan.md`](../../docs/architecture/widget_colour_rules_e2e_test_plan.md) |
| Language and locale: following Home Assistant's language, its state words, our own central strings, and the end-to-end test plan | [`localisation_design.md`](../../docs/architecture/localisation_design.md), [`localisation_e2e_test_plan.md`](../../docs/architecture/localisation_e2e_test_plan.md) |
| Home Assistant Bluetooth proxy (design): settings, handoff with BLE Improv, Wi-Fi coexistence, the web console's Bluetooth page | [`ha_bluetooth_proxy_design.md`](../../docs/architecture/ha_bluetooth_proxy_design.md) |
| Home Assistant notifications on the LCD (design): the volatile queue, the popup, severities, the notification drawer's priority order | [`ha_notifications_design.md`](../../docs/architecture/ha_notifications_design.md) |
| Home Assistant voice satellite (design): wake word, Wyoming, the microphone and speaker arbiter, voice-reactive screens | [`ha_voice_satellite_design.md`](../../docs/architecture/ha_voice_satellite_design.md) |
| Camera video on the LCD: FFmpeg 4.1 limits, the HLS proxy, delay, evaluating a newer FFmpeg, the go2rtc and two-way audio plan | [`camera_video_and_two_way_audio.md`](../../docs/architecture/camera_video_and_two_way_audio.md) |
| Stream viewer, zoom/pan, shm double buffer, startup race avoidance, 1:2 overlay-aware framing, and camera entity overlays | [`stream_viewer_and_overlays.md`](../../docs/architecture/stream_viewer_and_overlays.md) |
| The build container, the simulator, published images | [`docker/README.md`](../../docker/README.md) |
| Libraries the build links against, and their licenses | [`sysroot/README.md`](../../sysroot/README.md) |

### Base layer: only when asked

| Topic | Owner |
| :--- | :--- |
| Chips, pinout, display, touch, audio, Bluetooth | [`docs/hardware/`](../../docs/hardware/) |
| Screen priorities and `mixpad_drm_view` commands | the header of [`mixpad_drm_view.c`](../../src/drivers/mixpad_drm_view/mixpad_drm_view.c) |
| The stock Orvibo system, what was removed and kept, and why | [`lean_system_and_boot.md`](../../docs/reverse_engineering/lean_system_and_boot.md) |
| Making a stock device ready for our software (the install procedure) | [`provisioning_and_hardening.md`](../../docs/architecture/provisioning_and_hardening.md) |
| Regaining SSH on a factory-stock device over the air (laptop softAP + spoofed Orvibo OTA), the step before provisioning | [`stock_ota_takeover.md`](../../docs/architecture/stock_ota_takeover.md); tool in [`stock-takeover/`](../../stock-takeover/) |
| Process tiers, CPU and memory limits, the remote-access watchdog | [`process_priorities_and_resource_limits.md`](../../docs/architecture/process_priorities_and_resource_limits.md) |
| Wi-Fi failover, captive portal, BLE provisioning, static IP | [`wifi_recovery_and_provisioning.md`](../../docs/architecture/wifi_recovery_and_provisioning.md) |
| D-Bus services, button gestures, dimmer coordination | [`dbus_daemons_and_ipc.md`](../../docs/architecture/dbus_daemons_and_ipc.md) |
| Thermal control | [`thermal_watchdog_and_governor.md`](../../docs/architecture/thermal_watchdog_and_governor.md) |
| Update packages, integrity, recovery suite, interrupted updates | [`software_updates.md`](../../docs/architecture/software_updates.md); operator commands in [`deploy/README.md`](../../deploy/README.md) |
| Boot-loop detection, when a boot is healthy, Recovery and Safe Mode at boot, factory reset (web, recovery page, button held at boot) | [`boot_loop_recovery_and_factory_reset.md`](../../docs/architecture/boot_loop_recovery_and_factory_reset.md) |
| Settings backup and restore: the items, the archive, the web console and recovery page flows, applying at boot | [`settings_backup_and_restore.md`](../../docs/architecture/settings_backup_and_restore.md) |
| Boot splash replacement | [`rockchip_boot_splash_replacement.md`](../../docs/architecture/rockchip_boot_splash_replacement.md) |
| Stock Orvibo HomeAI OTA pipeline, zip handling, and `RKFW`/`RKAF` `.img` structure | [`homeai_ota_process.md`](../../docs/reverse_engineering/homeai_ota_process.md) |
| How the vendor firmware works (reverse engineering) | [`docs/reverse_engineering/`](../../docs/reverse_engineering/) |

When two documents disagree, the owner wins and the other is wrong: fix it, do not add a third copy.

## Rules for a real device

A device is real hardware that a person owns, on mains power.

1. **Find the device from the config, never from a document.** Its address and ssh key come from
   `scripts/local.env` or `--device` / `--identity`. Do not hard-code a device address into a document or
   a command.
2. **Read first.** `scripts/status.sh` (versions, file integrity, services, interrupted updates) and
   `scripts/logs.sh` only read. Use them before and after any change.
3. **Change only through `scripts/deploy.sh`**, and only when the person asked for a deployment.
   `--dry-run` shows what it would do. A dev deploy leaves the update manifest untouched, so
   `status.sh` then reports an integrity mismatch; that is expected, and installing an update package
   clears it.
4. **Keep it recoverable.** SSH, the emergency web interface and the permanent recovery suite must keep
   working. Read [`software_updates.md`](../../docs/architecture/software_updates.md) and the process
   document above before touching the update path, `services/`, `/orb_data` or the keepalive loop.
5. **If you must change a file by hand**, `/overlay` and `/oem` are read-only in normal operation:
   remount them read-write (`mount -o remount,rw /overlay`, `... /oem`), write **through the merged
   path** (`/etc/init.d/...`, never `/overlay/upper/etc/...`, or the kernel's OverlayFS cache goes
   stale on Linux 4.4), then `sync` and remount read-only. The deploy scripts already do all of this.
6. **BusyBox `ash` only** on the device: no bashisms in anything under `services/`.

## Checking recovery after a change

To check that the Wi-Fi failover still works, press the front button seven times (or run
`/oem/wifi_failover.sh ap`) and follow the acceptance test in
[`provisioning_and_hardening.md`](../../docs/architecture/provisioning_and_hardening.md) (§8, Test 2).
