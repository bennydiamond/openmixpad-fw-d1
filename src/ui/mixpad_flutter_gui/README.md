# mixpad_flutter_gui

The on-screen touch UI of the MixPad D1 (170x320 portrait): pages of tiles (the local light, with a power button and a vertical fader at 3u, and Home Assistant entities), a notification shade and a quick-settings sheet.

Before changing anything visual, read [`docs/architecture/flutter_ui_performance_guidelines.md`](../../../docs/architecture/flutter_ui_performance_guidelines.md). It lists what each effect costs on this hardware, with measurements.

## How it runs on the device

| Piece | Where | Notes |
| :--- | :--- | :--- |
| Runner binary | `/userdata/flutter_gui/mixpad_gui` | Built from [`elinux/runner/`](elinux/runner/) in this tree (flutter-elinux GBM backend; `docker/run.sh app-so` stages it in `build/flutter_gui/`). Launched as `mixpad_gui -r 0 -b bundle` from `/userdata/flutter_gui` with `LD_LIBRARY_PATH=bundle/lib`. Plan and history: [`own_flutter_runner_plan.md`](../../../docs/architecture/own_flutter_runner_plan.md). |
| Flutter engine and backend | `/userdata/flutter_gui/bundle/lib/libflutter_engine.so`, `libflutter_elinux_gbm.so` | The engine is the flutter-elinux SDK's prebuilt release engine (Flutter 3.27.1); the backend is built from source (`docker/run.sh backend`, patches in [`elinux/backend/`](elinux/backend/)). Both are shipped in the update package. No Dart VM service: no DevTools, no hot reload. |
| Our Dart code | `/userdata/flutter_gui/bundle/lib/libapp.so` | The AOT snapshot built from `lib/`. This is the only file a UI change needs to replace. |
| Assets and ICU data | `/userdata/flutter_gui/bundle/data/flutter_assets`, `.../data/icudtl.dat` | The Material icon font (trimmed at build time to the icons the app uses, so a new icon needs a new font), the manifests, and the engine's ICU data (the version must match the engine's). Built with the app and shipped in every package and dev deploy, six components named `mixpad_flutter_icu`, `_icons`, `_font_manifest`, `_asset_manifest`, `_notices` and `_shader_ink_sparkle`. |
| Launcher | [`services/user_services.sh`](../../../services/user_services.sh) | Starts the UI at `nice 0`. It is deliberately kept out of the 50% CPU cgroup. |

**What is still Orvibo's.** Only `bundle/lib/liborb_video_player_plugin.so`, kept as the reference for the planned
camera and intercom plugin. Nothing loads it: our runner never does, and the five Orvibo libraries it needs
(`libPPCS_API`, `libguiservice`, `libplatform`, `libvicenter_service`, `libzlog`) were deleted from the device, so
it cannot load as it stands. The Orvibo runner itself was replaced by the one in [`elinux/runner/`](elinux/runner/).
What the stock pieces were and did is in
`orvibo_flutter_runner_and_libs.md` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research));
how and why they were replaced, with measurements, is in
[`docs/architecture/own_flutter_runner_plan.md`](../../../docs/architecture/own_flutter_runner_plan.md).

What the runner is built from: the runner source in this tree; the GBM display backend `libflutter_elinux_gbm.so`,
built from Sony's `github.com/sony/flutter-embedded-linux` at a pinned commit with our patches
([`elinux/backend/`](elinux/backend/), `docker/run.sh backend`); and one prebuilt library from the flutter-elinux SDK,
Google's `libflutter_engine.so`. The runner source is the unmodified flutter-elinux template; what this device needs beyond upstream is in the backend patches. Nothing is loaded from `/rom/usr/share/libflutter` any more: `libinput` and `libudev` are the system's own. There is no shader-cache path: the backend
does not pass one to the engine, and the first-drag numbers in the plan showed no cost (backend plan, C4).

**Logging.** The backend is built with its logger on. It writes to standard error, which the launch lines pipe into
`logger`: the lines land in syslog (BusyBox `syslogd`, in RAM, 5 MB in two rotated files, lost at reboot) tagged
`mixpad_gui`, and `scripts/logs.sh gui` shows them. Nothing is written to flash. It prints warnings and errors only.
For more detail while debugging, start the runner by hand with `FLUTTER_LOG_LEVELS=INFO` (or `DEBUG`, `TRACE`) in its
environment; `FLUTTER_DRM_DEVICE` is set in the launch lines so that the one start-up warning about the default
device does not appear.

The UI renders straight to DRM/KMS through GBM + Mali EGL (`/dev/dri/card0`); there is no compositor. It needs exclusive use of the display, so `mixpad_drm_view` must not be holding it.

## How it talks to the rest of the system

The UI does not speak D-Bus. It connects to `mixpad_uid` over the Unix socket `/tmp/mixpad_ui.sock` (fallback: TCP `127.0.0.1:9090`) and exchanges newline-delimited JSON:

- UI → `mixpad_uid`: `{"cmd":"dimmer","brightness":NN}`, `{"cmd":"dimmer","state":true|false}`, `{"cmd":"wake_display"}`, media commands (`media_volume`, `media_mute`, `media_play`, `media_pause`, `media_stop`, `media_next`, `media_previous`, `media_shuffle`, `media_repeat`), `{"type":"state",...}` page reports, `{"cmd":"ui_ready"}`, and the Wi-Fi buttons `{"cmd":"wifi_setup_full"}` (the full setup mode, as 7 button presses) and `{"cmd":"wifi_try_now"}`.
- `mixpad_uid` → UI `{"cmd":"wifi_setup","mode":"sta|lost|silent_ap|probe|full_ap","page":bool,"configured":bool,"network":...,"ap_ssid":...,"improv_name":...,"ap_ip":...,"next_probe":s,"hotspot_in":s}` (seconds, -1 when none): what `wifi_failover.sh` is doing, from `/tmp/wifi_setup_state`, when it changes and to every UI that connects. `page` says the Wi-Fi page is due; nothing is sent by a supervisor that writes no state file. Design: [`wifi_recovery_and_provisioning.md`](../../../docs/architecture/wifi_recovery_and_provisioning.md), section 6.
- `mixpad_uid` → UI `{"cmd":"ble_proxy_status","state":"off|waiting_wifi|improv|bluetoothd|starting|running|stopping|restarting","ha_clients":n,"connections":n,"scan_failed":bool}`: the Home Assistant Bluetooth proxy, from `mixpad_btd` (`org.mixpad.Bluetooth`), when it changes and to every UI that connects; nothing while `mixpad_btd` does not answer. Quick Settings shows it as its `BLE proxy:` line (`lib/models/ble_proxy_status.dart`). Design: [`ha_bluetooth_proxy_design.md`](../../../docs/architecture/ha_bluetooth_proxy_design.md), section 8.3.
- `ui_ready` says the UI's first frame is on the LCD: the UI sends it once the engine reports its first frame timings, and again on every reconnection. `mixpad_uid` publishes it as the `UIReady` property of `org.mixpad.UI`, true until that connection closes. The web console's screen capture waits for it, because before that frame the LCD shows the kernel's boot logo and capturing the logo panics the kernel (see `GET /api/screen/shot` in [`web_api_and_ha_integration.md`](../../../docs/architecture/web_api_and_ha_integration.md)).
- `mixpad_uid` → UI `{"cmd":"ha_entity_states","entities":{id: entity, ...}}`: the Home Assistant entities, keyed by entity id. A UI that connects gets the full set, and so does every UI after Home Assistant disconnects, because the UI then empties its list. Otherwise it gets only the entities that changed, with `"partial": true` and the ids that left the set in `"removed"`. `HaEntityStore` (`lib/services/ha_entity_store.dart`) applies both.
- `mixpad_uid` → UI `{"cmd":"button_activity","gesture":"press|release|single_click|double_click|triple_click|hold_start|hold_tick|hold_release","timeout_sec":n}`: a gesture of the physical button. Sent only while the button controls the local light, the light is in dimmer mode and `display.button_popup_enabled` is on.
- `mixpad_uid` → UI: `dimmer_state` echoes (including physical button hold updates), `display_state` (`asleep`, `brightness_pct`, `night_active`), `media_state` (`state`, `volume_pct`, `muted`, `video_active`, `shuffle`, `repeat`, `media_title`, `media_artist`, `media_album_name`, `media_content_type`, `media_content_id`, `media_duration`, `media_position`), `set_entity_name`, navigation commands (`home`, `next`, `prev`, `set_page`, `settings`, `notifications`) and `click` injection.

`mixpad_uid` forwards dimmer commands to `org.mixpad.DimmerCoordinator` and display wake commands to `org.mixpad.Config.WakeDisplay`. See [`lib/services/ui_ipc_service.dart`](lib/services/ui_ipc_service.dart) and [`lib/services/hardware_service.dart`](lib/services/hardware_service.dart) (which rate-limits brightness sends to one per 100 ms).

### On-screen interaction behavior

- **Dimmer knob while light is OFF** ([`lib/main.dart`](lib/main.dart)): Dragging the vertical slider while `_powerState` is `false` only previews the target percentage locally (`Off · NN%` on the button label) without energizing the load. On finger release (`_onBrightnessChangeEnd`), the light turns ON (`immediate: true`) directly at the selected level.
- **Brightness popup on a button press**: `button_activity` opens the full-screen slider of the local light (`dimmer_popup`, the one a long press on its 1u/2u tile opens) above the pages, their popups, the video and the drawers, but below a notification, the voice screen and the deghoster. Each message, and each touch on the popup, restarts the countdown of `timeout_sec`; a finger resting on the slider holds it open. It is not drawn while the display sleeps, and opening the video player closes it. Opened by a long press, it closes after 6 s.
- **Physical button sync**: Incoming `dimmer_state` updates from `mixpad_uid` keep the slider knob and power state synchronized during physical wall-button holds (suppressed only within a 2 s grace window after local touch).
- **Main light swipe rejection**: `SwitchModeButton` and the 3u dimmer power button use `GestureDetector(onTap: ...)` rather than `onPointerDown` so horizontal page swipes in `PageView` win the gesture arena and reject accidental light toggles.
- **Local media player & notification drawer**: `local_media` (`MediaPlayerCard` in `1u`/`2u`/`3u`) and the notification drawer's Now Playing button (`notif_media_player_btn`, shown while `playing` or `paused`) open the 3-page `MediaPlayerDetailsPopup` (Volume with hold-to-repeat `+/-` shared with Quick Settings, Playback with Play/Pause/Prev/Next and a read-only progress bar, and Controls with Shuffle, Repeat `off → all → one → off`, and Stop). Read-only progress renders on `1u` as a left-to-right colored backdrop fill and on `2u`/`3u` as a bottom bar (with `m:ss` labels on `3u`).
- **Night Mode sleep veil & wake tap**: When `display_state` reports `asleep: true`, the app renders a pure `#000000` `display_sleep_veil` overlay with `AbsorbPointer` (also helping prevent static LCD knob ghosting). The first `onPointerDown` sends `{"cmd":"wake_display"}` and absorbs that gesture (`_absorbingWakeTap`) so waking the screen does not toggle the light or move the slider.

## Source layout

| File | Purpose |
| :--- | :--- |
| `lib/main.dart` | App shell, `PageView`, the local light tile and dimmer page, test-slider page with frame HUD, shade/sheet overlays, pre-blurred power-button glow |
| `lib/widgets/dimmer_slider.dart` | The vertical fader (`CustomPainter`, no blur, no clipping) |
| `lib/widgets/tile_slot_view.dart` | Tile pages |
| `lib/models/layout_config.dart` | Page/slot layout model |
| `lib/services/` | Socket bridge to `mixpad_uid` and brightness throttling |

### Pages

Page 0 is the home page: the screen returns to it (auto-return, a swipe up from another page), it is the one page that can never be deleted (so there is always at least one), and it is configured like any other page (`ui.main_page`; the others are `ui.pages`, up to 9). **The local light widget** (`widget_type` `main_switch`; `control`, `switch` and `light` are older names for it) drives the device's own light and has no entity. It is not tied to Page 0: it may be on any page, any number of times (each is the same light, drawn by `_buildMainWidget` in `lib/main.dart`: 1u and 2u the compact tile, 3u the full dimmer, the big switch button in switch mode), or on none at all, in which case Page 0 shows whatever else was placed there or nothing. A single large untitled light on Page 0 keeps the zero-margin full-screen dimmer layout. The widget never shows its own name, only the device's. The rules are enforced by `validateUIPage` in the configuration daemon (a page's widgets total at most 3 units) and drawn by `TileSlotPage`.

**State words.** A card never writes the word for a state itself. `HaEntityState.labels` holds the words Home Assistant sent with the entity (`state`, and the attributes `hvac_action` and `action`), in the language the device follows; the cards use them, and when there are none they fall back on `haEnglishWord` (`lib/l10n/ha_words.dart`), the device's permanent copy of Home Assistant's English (`lib/l10n/ha_words_en.g.dart`, generated by `scripts/i18n.sh sync`, never edited), looked up by the device class and then the domain. An unavailable or unknown entity is never given a word (its own `Offline`/`No value` text stays). A status line that is wider than its card scrolls one way, like every other long text (`MarqueeText`), instead of being cut. **Our own phrases** (every label, default name, relative time and Quick Settings text a card or the panel writes) come from `t('key', {params})` (`lib/l10n/strings.dart`) over `src/i18n/en.json` (`lib/l10n/strings_en.g.dart`, generated by `scripts/i18n.sh sync`); do not write a new English phrase in the UI: `scripts/i18n.sh check` fails on one that is not in the table or in `tools/i18n/literals_ignored.txt` (keys, units, developer output), and on a key the code uses that the table lacks. Dates and weekday names come from `moment_format.dart` (`setUiLocale`). The design and the cases still to decide are in [`localisation_design.md`](../../../docs/architecture/localisation_design.md).

**Card backdrop.** Every card draws its background with `cardBackdrop(tint, strong:)` in `lib/widgets/card_backdrop.dart`: a diagonal two-stop gradient from the card's colour (16 % alpha) to `#141418`, with an outline in that colour; a card nothing tints (`tint` null) gets the same shape in a neutral grey with the plain outline. Each card still decides for itself when it is tinted (the lock always, the Sensor card and the others for an alert or a chosen accent); the helper only draws. The cover card paints its own position fill, the camera card is covered by its picture (it draws the backdrop only where no picture covers it: the 1u card and a larger card with no picture yet), and the placeholders for an entity that is not allowed stay flat. Do not write a gradient in a card: the helper keeps the cost the same everywhere (measured in [`flutter_ui_performance_guidelines.md`](../../../docs/architecture/flutter_ui_performance_guidelines.md)).

**Colour rules.** A widget may carry `colors` (bands by the entity's numeric state, a colour per state, optional `tint`; the format and its limits are owned by [`web_api_and_ha_integration.md`](../../../docs/architecture/web_api_and_ha_integration.md), validated by `validateUIPage`). `SlotColors.colorFor` in `lib/models/layout_config.dart` picks the band; `_buildCard` in `lib/widgets/tile_slot_view.dart` then draws the Sensor card with that colour on the icon and the value, and on the outline and background when `tint` is set. It wins over the widget's accent and over the built-in colours (battery, CO₂, PM2.5 bands) while the state is a number; a state that is not a number keeps the card's own colours. **A colour per state** (`states`, for `binary_sensor`, `input_boolean`, `siren`, `remote`, `update` and an enum sensor on the Sensor card) colours the icon and the value of the state the entity is in and wins over bands; a state with no entry, `unavailable` and `unknown` keep the card's own colours. A coloured state is tinted only when `tint` is set, not by the card's built-in alert tint. **The cards of their own** (`lock`, `cover`, `valve`, `alarm_control_panel`, `vacuum`, `lawn_mower`, `media_player`, `person`/`device_tracker`, `camera`, `calendar`) take the colour of a state as their accent: `_buildCard` replaces the accent and marks it as chosen when `states` has an entry for the entity's state (`_colourStateKey`: a person or tracker in any zone but `home` and `not_home` is `other`), so the card colours its icon, status and outline the way it does for an accent a person chose (`climate`, `fan`, `humidifier`, `water_heater` are drawn the same way, and `SlotColors.bandColorFor` gives the colour of the band the reading named by `source` falls in, which wins while the reading is a number; a climate or humidifier is keyed by its `hvac_action` or `action`, else its mode or state; the air quality card follows the same `source`; a `todo` is keyed `open`, `overdue` or `done`, derived from its items and the clock, and a `geo_location` by its `alert_level` text when the Sensor card finds a colour for it, else by bands on its distance); a state with no entry, `unavailable` and `unknown` keep the card's own colours, and there is no `tint` on these cards. Only the generic Sensor card, the air quality card and those cards follow a rule (the air quality card applies it to its state, the PM2.5 reading, and it replaces the EPA bands); the other domain cards (climate, fan, humidifier, water heater, todo, weather) have their own status colours and ignore it. Without `colors` nothing changes.

**Widget preview.** The web console's widget dialog shows a picture of a draft widget (`preview_widget` with a `slot`, sent by `mixpad_uid`; `preview_clear` deletes the picture). `_renderPreview` in `lib/main.dart` draws it offscreen as a one-widget `TileSlotPage` in a render tree of its own ([`lib/services/offscreen_render.dart`](lib/services/offscreen_render.dart), never attached to the screen) and writes a PNG (the 170x320 page area at 2x) to `/tmp/mixpad_preview.png`, which `mixpad_webd` serves. The LCD is not touched and a card change needs no change to the preview. The technique, the options rejected and the rules for changing it are in [`lcd_ui_process_and_widget_preview.md`](../../../docs/architecture/lcd_ui_process_and_widget_preview.md).

**Wi-Fi setup.** From the `wifi_setup` message (see above) the UI shows three things, all in `lib/widgets/wifi_setup_widgets.dart`, with the state and the ring in `lib/models/wifi_setup.dart` and the wiring in `lib/main.dart`: a **Wi-Fi page**, the last page of the ring and so the one just left of page 0 (reached by swiping right from page 0), present while `page` is true; a small **icon on page 0** while the device has no Wi-Fi configured, which opens that page; and a **row in the notification drawer** in place of "No new alerts". The page and the row offer *Try my Wi-Fi now* (`wifi_try_now`) during the silent hotspot, which shows *Trying <network>…* at once, and *Set up Wi-Fi* (`wifi_setup_full`, after a confirmation, since it takes the screen) while the network is lost. Quick Settings shows the hotspot's name and address while it is open. The page joining or leaving the ring never changes the page on screen, except that a Wi-Fi page showing when it leaves goes to page 0. The design, the modes and the reasons are in [`wifi_recovery_and_provisioning.md`](../../../docs/architecture/wifi_recovery_and_provisioning.md), section 6.

An optional "Perf Test" page (`layout` `test_slider`) is an isolated test slider with no IPC and a frame-timing HUD. It is no longer part of the default layout (a new or reset device has page 0 only); a layout that names it still gets it. The HUD's numbers under-report; see the performance guidelines §7.1.

## Building

Requires the flutter-elinux SDK at `tools/flutter-elinux` (Flutter 3.27.1 / Dart 3.6.0; the `tools/` directory is not in git). The Dart SDK constraint is `>=3.6.0 <4.0.0`.

```bash
cd src/ui/mixpad_flutter_gui
../../../tools/flutter-elinux/bin/flutter-elinux build elinux --target-arch=arm64 --release
```

**The command ends with a linker error for the native runner; that is expected.** The runner in `elinux/runner` does not link against the device sysroot (`undefined reference to __isoc23_strtol`, `std::__throw_bad_array_new_length`). The Dart AOT step runs before it and succeeds. The artifact you need is:

```
.dart_tool/flutter_build/<hash>/app.so      # use the most recently modified one
```

A real Dart compile error appears earlier in the output as `lib/...dart:LINE:COL: Error:`; check for that before deploying, since a failed AOT step leaves the previous `app.so` in place. Static analysis:

```bash
../../../tools/flutter-elinux/flutter/bin/dart analyze lib
```

## Deploying

`/userdata` is writable, so no remount is needed.

```bash
APP=$(ls -t .dart_tool/flutter_build/*/app.so | head -1)
scp -O -i ../../../mixpad_d1_ecdsa "$APP" root@192.168.1.231:/userdata/flutter_gui/bundle/lib/libapp.so.new
ssh -i ../../../mixpad_d1_ecdsa root@192.168.1.231 '
  mv /userdata/flutter_gui/bundle/lib/libapp.so.new /userdata/flutter_gui/bundle/lib/libapp.so
  killall -9 mixpad_gui; sleep 1
  ( cd /userdata/flutter_gui
    export LD_LIBRARY_PATH=/userdata/flutter_gui/bundle/lib:$LD_LIBRARY_PATH
    export FLUTTER_DRM_DEVICE=/dev/dri/card0
    echo 200 > /proc/self/oom_score_adj
    exec nice -n 0 /userdata/flutter_gui/mixpad_gui -r 0 -b bundle
  ) 2>&1 </dev/null | logger -t mixpad_gui -p daemon.warning &'
```

Things to know:
- Copy to a `.new` name and `mv` it into place; overwriting `libapp.so` while the UI has it mapped can crash the running process.
- A UI started from an SSH session inherits the session's `nice -20` rather than the `nice 0` it gets at boot. For performance comparisons, compare builds started the same way, or reboot.
- The UI takes about 5 s to come up. Startup output goes to syslog under the tag `mixpad_gui` (`scripts/logs.sh gui`); a normal start prints nothing.
- Keep the previous `libapp.so` somewhere on `/userdata` until the new one is confirmed working; there is no other rollback.

## Verifying a change

- Visual: `wget -O shot.png http://192.168.1.231/api/screen/capture`.
- Performance: `tools/perf/perf_capture.sh -p 1 <label>` before and after the change (see [`tools/perf/README.md`](../../../tools/perf/README.md)); the manual checks are in the performance guidelines §7.
- Remote control without touching the panel: `gdbus call --system --dest org.mixpad.UI --object-path /org/mixpad/UI --method org.mixpad.UI.SetPage 0` (also `Navigate`, `Click`).
