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
  - **Phase 2 — Scan window & coexistence:** in the fork: HCI scan backend (window %, passive and active on kernel 4.4), connection scan window, control socket; radio pressure from `mixpad_uid`, reduce during video.
  - **Phase 3 — Console scan & pairing:** nearby devices list over the fork's control socket, pair (Just Works) and forget.
  - **Later — Bluetooth explorer** page/popup (GATT browsing), not now.
- [ ] **Recovery web factory reset** — Build the factory reset action designed for the recovery web page ([`software_updates.md`](architecture/software_updates.md#L84)).

## Platform & Hardware Verification

- [ ] **Multi-hour Flutter stability & memory soak** ([`flutter_upgrade_plan.md`](architecture/flutter_upgrade_plan.md#L86), [`own_flutter_runner_plan.md`](architecture/own_flutter_runner_plan.md#L124)).
- [ ] **Flutter backend tuning & docs** — Persistent cache path (`C4`), Dart heap threshold comparison (`C6`), backend benchmark repeat (`D3`), and doc updates (`D4`) ([`own_flutter_backend_plan.md`](architecture/own_flutter_backend_plan.md#L115-L139)).
- [ ] **Live DRM rendering test for `mixpad-update` splash** ([`software_update_redesign_plan.md`](architecture/software_update_redesign_plan.md#L90)).
- [ ] **Live physical-press test of HA button `event` entity** ([`web_api_and_ha_integration.md`](architecture/web_api_and_ha_integration.md#L417)).
- [ ] **In-wall thermal measurement** ([`lean_system_and_boot.md`](reverse_engineering/lean_system_and_boot.md#L291)).

## Bugs

- [ ] **BLE Improv is not restarted if it dies while the setup hotspot is up** — `bring_up_hotspot` in `services/wifi_failover.sh` starts the captive portal and BLE Improv together, but `ensure_ap_services_healthy` restarts only `mixpad_portal` (and dnsmasq, the console), so a crashed or OOM-killed `mixpad_ble_improv` leaves the hotspot without Improv until the next hotspot start. Restart it there like the portal (same limits: Tier 3, 48 MB, nice 0, oom 0); the pass already skips the check while `$BLE_ACTIVE` says Improv is testing credentials. Add the case to `services/tests/wifi_failover_test.sh`. [`wifi_recovery_and_provisioning.md`](architecture/wifi_recovery_and_provisioning.md) owns the behaviour. Fix on its own branch, not in the Bluetooth proxy work.
- [ ] **The Dart tests and the Dart analysis never run** — `scripts/test.sh dart` and `scripts/lint.sh` fail with "/preview/.packages does not exist. Did you run "flutter pub get"": `enter_app_copy` in `docker/run.sh` copies the app to `/preview` without `.dart_tool`, where Flutter keeps the package list, and nothing makes it again. Running `"$FLUTTER" pub get --offline` in the copy (from the host's pub cache, no network) before `flutter test` and `flutter analyze` fixes it: with it, the whole suite passed (435 tests, 1 skipped, 2026-12-06) and the analysis found no issues. [`docker/README.md`](../docker/README.md) owns the build container. Fix on its own branch, not in the Bluetooth proxy work.
