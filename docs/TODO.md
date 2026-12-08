# OpenMixPad TODOs

Central index of remaining planned features, UI migrations, and hardware verification items across the project. Each item links to the document that owns its design.

## UI & UX

> Design & single source of truth for the HA notification & drawer priority system: [`ha_notifications_design.md`](architecture/ha_notifications_design.md).

- [ ] **HA overlaid notifications — Phase 1: Core volatile queue & drawer priority** — Volatile (RAM-only) HA `notify` action + WebSocket relay, basic overlaid popup with minimize/reopen, and Command Center + 5-tier drawer priority order (Wi-Fi setup/recovery first before media in Command Center) per [`ha_notifications_design.md`](architecture/ha_notifications_design.md).
- [ ] **HA overlaid notifications — Phase 2: Severity, tracking & lifecycle** — Severity levels (`critical`, `normal`, `silent`; critical may be acknowledgeable or non-acknowledgeable; silent cannot be acknowledgeable), explicit **Acknowledge / OK / Dismiss** in the popup window, `tag` replace & remote `clear`, `ttl` auto-expiry + max RAM queue cap, active/queued state reporting to HA, and HA `event` on dismissal/ack.
- [ ] **HA overlaid notifications — Phase 3: Actionable buttons & entity deep links** — Custom action buttons inside the popup window (tapping an actionable drawer item opens the popup to choose its action or ack) firing HA events, plus optional `entity_id` deep links (`camera.*`, `media_player.*`, etc.; each MixPad checks its own local allowlist and hides unexposed targets).
- [ ] **HA overlaid notifications — Phase 4: Chimes, sound volume & screen wake** — Optional sound/chime bundled with any severity (once, repeat interval, or pause between playbacks, stopping on dismiss): **non-critical** notifications follow night mode (LCD dim/off at night suppresses sound), while **critical** notifications override night mode and play at the volume defined by the HA notification action; plus `wake_screen` (+ backlight) on arrival and `keep_awake` while in the foreground.
- [ ] **HA overlaid notifications — Phase 5: Rich media (images & snapshots)** — Optional image or HA-proxied camera snapshot preview inside the notification popup.
- [ ] **Popup `PopupSwipe` & `LoopingPageView` migration** — Move remaining multi-page popups (`light`, `cover`, `valve`, `todo`, `calendar`, `weather`) to `LoopingPageView` + `PopupSwipe`, and single-page popups (`camera`, `person`, `air_quality`, `lock`, `alarm`, `switch`, `trigger`, and read-only `vacuum`, `lawn_mower`, `humidifier`, `water_heater`, `media_player`, `fan`) to `PopupSwipe` ([`ui_design_guidelines.md`](architecture/ui_design_guidelines.md#L85)).
- [ ] **Vacuum & lawn mower fan speed localization** — Source fan speed labels from Home Assistant's language pack rather than key-based title-casing ([`remote_vacuum_and_lawn_mower_control.md`](architecture/implementation_plans/remote_vacuum_and_lawn_mower_control.md#L67)).

## Planned Feature Modules

- [ ] **Two-way intercom on camera/video overlay** — Push-to-Talk button streaming dual PDM MEMS microphone audio back to Home Assistant / `go2rtc`, plus hardware mic capture quality/gain testing ([`README.md`](../README.md#L71), [`camera_video_and_two_way_audio.md`](architecture/camera_video_and_two_way_audio.md#L243)).
- [ ] **HA Voice Satellite (3 phases)** — Single source of truth in [`ha_voice_satellite_design.md`](architecture/ha_voice_satellite_design.md):
  - **Phase 1 — Audio pipeline & arbitration:** Open-source wake word (no Orvibo stock binaries), Wyoming mic streaming & TTS playback, mic/speaker priority arbiter (with placeholder for future whole-house/camera intercom), and HA + Web UI on/off toggle.
  - **Phase 2 — Web UI parameters & QoL:** Wake-word sensitivity, post-silence listening timeout, voice satellite master speaker volume, and follow-night-mode option.
  - **Phase 3 — Voice-reactive foreground screens:** Live amplitude feed + selectable animated visualizers (`Soundwave`, `Pulse Orb`, `Horizon Ribbon`, `Minimal Pill`) via Web UI toggle & dropdown.
- [ ] **Multi-room audio** — Optional `squeezelite` (`SlimProto`) or `wyoming-satellite` integration for Music Assistant ([`web_api_and_ha_integration.md`](architecture/web_api_and_ha_integration.md#L462)).
- [ ] **Bluetooth audio sink** ([`README.md`](../README.md#L72), [`web_api_and_ha_integration.md`](architecture/web_api_and_ha_integration.md) §5). The UART runs at 1.5 Mbaud (measured 2026-12-06), enough for A2DP.
- [ ] **HA Bluetooth proxy (on our fork of btproxy)** — Single source of truth in [`ha_bluetooth_proxy_design.md`](architecture/ha_bluetooth_proxy_design.md):
  - [x] **Phase 0 — Measurements and btproxy trial** (2026-12-06): UART at 1.5 Mbaud, btproxy works on kernel 4.4 with a one-line fix, Wi-Fi cost of a 100 % scan, raw HCI passive scan accepted.
  - **Phase 1 — btproxy running:** the fork [`btproxy-mixpad`](https://github.com/bennydiamond/btproxy-mixpad) (done: kernel 4.4 fix alone on its own branch for upstream, `mixpad` branch with it merged and modules vendored, submodule `src/go/btproxy` built and tested by its own `Makefile.mixpad` from our build, `build/arm64/btproxy` tracked, `-ha-controls=false` hides btproxy's Scanning switch and restart buttons; in the update package), `mixpad_btd` built (supervisor, flags, key, status on D-Bus `org.mixpad.Bluetooth`, `bluetooth` namespace, Tier 4 start, `RadioOwner`; dev-deployed and run once on the test device, device tests in the design's §12.2), the handoff in `wifi_failover.sh` (hotspot mode published first, 3 s wait for `/tmp/bt_owner`), `mixpad_btd` (start/stop with the Wi-Fi modes and Improv, flags, encryption key, status), bounded wait in `wifi_failover.sh`, `bluetooth` config namespace, web console Bluetooth tab (status + settings + encryption key; built), settings backup items (`ble_proxy`, `ble_proxy_pairings`, key with `homeassistant`; built), openmixpad on/off switch (built), `BLE proxy:` line in Quick Settings (built).
  - [x] **Phase 2 — Scan window & coexistence** (2026-12-07): raw HCI scan backend (window %, passive/active on kernel 4.4, kernel overwrite protection), connection scan window, `-control-socket` in `btproxy`; radio pressure from `mixpad_uid` / `mixpad_webd`, `coex_policy` in `mixpad_btd`, verified on device (`13.6 adv/s` at 9%, passive mode active, `camera video` reduces live to `1.68 adv/s`).
  - **Phase 3 — Console scan & pairing:** nearby devices list over the fork's control socket, pair (Just Works) and forget.
  - **Later — Bluetooth explorer** page/popup (GATT browsing), not now.
- [ ] **BLE Improv `Identify` capability** — Check the [Improv Wi-Fi BLE spec](https://www.improv-wifi.com/ble/) for the `Identify` capability (`0x01` in Capabilities characteristic, RPC command `0x02`) — specifically whether it runs on a fixed timer (e.g. ~30 s) or until stopped/provisioned — and implement it in `mixpad_ble_improv` + `mixpad_uid` / Flutter UI with a gentle repetitive chime and a visual cue on the LCD (e.g. pulsating star). [`wifi_recovery_and_provisioning.md`](architecture/wifi_recovery_and_provisioning.md) owns BLE Improv.
- [ ] **Recovery web factory reset** — Build the factory reset action designed for the recovery web page ([`software_updates.md`](architecture/software_updates.md#L84)).

## Platform & Hardware Verification

- [ ] **Failover display files in the full update package** — `deploy/package.json` ships `wifi_failover.sh` and `mixpad_portal` but not `mixpad_drm_view` nor the `/oem/*.raw` screens (`recovery_screen.raw`, `connecting_screen.raw`, `connected_screen.raw`), which only the one-time provisioning installs ([`provisioning_and_hardening.md`](architecture/provisioning_and_hardening.md)). Without them a package-updated device falls back to the plain recovery screen (no *Connecting* / *Connected* screens, no flicker-free swaps). Add them to the package, with their component versions ([`wifi_recovery_and_provisioning.md`](architecture/wifi_recovery_and_provisioning.md) owns the behaviour).
- [ ] **Multi-hour Flutter stability & memory soak** ([`flutter_upgrade_plan.md`](architecture/flutter_upgrade_plan.md#L86), [`own_flutter_runner_plan.md`](architecture/own_flutter_runner_plan.md#L124)).
- [ ] **Flutter backend tuning & docs** — Persistent cache path (`C4`), Dart heap threshold comparison (`C6`), backend benchmark repeat (`D3`), and doc updates (`D4`) ([`own_flutter_backend_plan.md`](architecture/own_flutter_backend_plan.md#L115-L139)).
- [ ] **Live DRM rendering test for `mixpad-update` splash** ([`software_update_redesign_plan.md`](architecture/software_update_redesign_plan.md#L90)).
- [ ] **Live physical-press test of HA button `event` entity** ([`web_api_and_ha_integration.md`](architecture/web_api_and_ha_integration.md#L417)).
- [ ] **In-wall thermal measurement** ([`lean_system_and_boot.md`](reverse_engineering/lean_system_and_boot.md#L291)).

## Bugs

_None open._
