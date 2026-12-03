# OpenMixPad TODOs

Central index of remaining planned features, UI migrations, and hardware verification items across the project. Each item links to the document that owns its design.

## UI & UX

- [ ] **Notification drawer priority system** — Keep Wi-Fi setup first and define priority ordering for Home Assistant alerts and system messages ([`wifi_recovery_and_provisioning.md`](architecture/wifi_recovery_and_provisioning.md#L323-L326)).
- [ ] **Popup `PopupSwipe` & `LoopingPageView` migration** — Move remaining multi-page popups (`light`, `cover`, `valve`, `todo`, `calendar`, `weather`) to `LoopingPageView` + `PopupSwipe`, and single-page popups (`camera`, `person`, `air_quality`, `lock`, `alarm`, `switch`, `trigger`, and read-only `vacuum`, `lawn_mower`, `humidifier`, `water_heater`, `media_player`, `fan`) to `PopupSwipe` ([`ui_design_guidelines.md`](architecture/ui_design_guidelines.md#L85)).
- [ ] **Vacuum & lawn mower fan speed localization** — Source fan speed labels from Home Assistant's language pack rather than key-based title-casing ([`remote_vacuum_and_lawn_mower_control.md`](architecture/implementation_plans/remote_vacuum_and_lawn_mower_control.md#L67)).

## Planned Feature Modules

- [ ] **Two-way intercom on camera/video overlay** — Push-to-Talk button streaming dual PDM MEMS microphone audio back to Home Assistant / `go2rtc`, plus hardware mic capture quality/gain testing ([`README.md`](../README.md#L71), [`camera_video_and_two_way_audio.md`](architecture/camera_video_and_two_way_audio.md#L243)).
- [ ] **Multi-room audio** — Optional `squeezelite` (`SlimProto`) or `wyoming-satellite` integration for Music Assistant ([`web_api_and_ha_integration.md`](architecture/web_api_and_ha_integration.md#L462)).
- [ ] **Bluetooth audio sink & BLE proxy** ([`README.md`](../README.md#L72)).
- [ ] **Recovery web factory reset** — Build the factory reset action designed for the recovery web page ([`software_updates.md`](architecture/software_updates.md#L84)).

## Platform & Hardware Verification

- [ ] **Multi-hour Flutter stability & memory soak** ([`flutter_upgrade_plan.md`](architecture/flutter_upgrade_plan.md#L86), [`own_flutter_runner_plan.md`](architecture/own_flutter_runner_plan.md#L124)).
- [ ] **Flutter backend tuning & docs** — Persistent cache path (`C4`), Dart heap threshold comparison (`C6`), backend benchmark repeat (`D3`), and doc updates (`D4`) ([`own_flutter_backend_plan.md`](architecture/own_flutter_backend_plan.md#L115-L139)).
- [ ] **Live DRM rendering test for `mixpad-update` splash** ([`software_update_redesign_plan.md`](architecture/software_update_redesign_plan.md#L90)).
- [ ] **Live physical-press test of HA button `event` entity** ([`web_api_and_ha_integration.md`](architecture/web_api_and_ha_integration.md#L417)).
- [ ] **In-wall thermal measurement** ([`lean_system_and_boot.md`](reverse_engineering/lean_system_and_boot.md#L291)).
