# Home Assistant Entity Control & Capability Architecture

This document defines the architecture for controlling external Home Assistant entities (`media_player`, `light`, `switch`, `input_boolean`, `automation`, `button`, `input_button`, `scene`, `script`, `cover`, `valve`, `climate`, `fan`, `humidifier`, `water_heater`, `lock`, `alarm_control_panel`, `vacuum`, `lawn_mower`, `todo`, `number`, `input_number`, `select`, `input_select`, `date`, `time`, `datetime`, `input_datetime`, `siren`, `remote`, `update`, `timer`, `counter`) from the MixPad D1 touch UI, starting with remote `media_player` entities in a unified structure shared with the device's own `local_media` player.

---

## 1. Command Dispatch: Integration Relay vs. Direct HA REST API

Today, the MixPad is read-only for Home Assistant entities except for camera stream requests (`ha_request_stream`). Every control action from the MixPad can take one of two paths:

### Option A: Relay through the `openmixpad` Integration (Recommended)

```text
Flutter UI ──(Unix/TCP)──▶ mixpad_uid ──(D-Bus signal)──▶ mixpad_webd ──(WSS /api/ws)──▶ openmixpad (HA) ──▶ hass.services.async_call()
```

- **How it works:** Mirrors the existing `CameraStreamRequested` → `ha_request_stream` path:
  1. The UI sends a control command to `mixpad_uid` (e.g., `{"cmd":"ha_action","entity_id":"media_player.tv","service":"media_next_track","data":{}}`).
  2. `mixpad_uid` emits a D-Bus signal on `org.mixpad.UI` (`HAActionRequested`).
  3. `mixpad_webd` pushes `{"type":"ha_action","data":{...}}` over the active `/api/ws` WebSocket to `openmixpad`.
  4. `openmixpad` verifies `entity_id` is in the user's configured **controllable** allowlist (`controllable_entities`, §2) and dispatches `hass.services.async_call(domain, service, target={"entity_id": entity_id}, service_data=data)`.
- **What it requires:** No new credentials, no new network endpoints, and no TLS certificate changes. It reuses the existing cert-pinned, `ha_token`-authenticated `WSS /api/ws` connection.
- **Implications:**
  - **Least-privilege security:** The MixPad never possesses a Home Assistant Long-Lived Access Token. Even if flash on a wall switch is compromised, it can only invoke services on entities the administrator explicitly allowlisted in Home Assistant.
  - **Upgrade isolation:** If Home Assistant changes how an entity domain or service is controlled, the relay absorbs the change inside the `openmixpad` integration itself—avoiding having to build and ship a firmware update package to the MixPad D1 (which would likely still require an integration update anyway).
  - **Network resilience:** Works regardless of whether Home Assistant is behind a reverse proxy, Docker bridge NAT, or self-signed HTTPS, because Home Assistant initiates the outbound connection to the MixPad.
  - **Low latency:** Single persistent LAN WebSocket frame (~5–20 ms) directly into Home Assistant's asyncio event loop.
  - **Disconnect behavior:** If Home Assistant's WebSocket is offline, `mixpad_webd` fails fast (`ha not connected`) without blocking.

### Option B: Direct HA REST API Calls from `mixpad_webd`

```text
Flutter UI ──▶ mixpad_uid ──▶ mixpad_webd ──(HTTPS POST /api/services/<domain>/<service>)──▶ Home Assistant Core
```

- **What it would require:**
  1. **Authentication Token:** A Home Assistant **Long-Lived Access Token (LLAT)** (or OAuth2 token) stored on the MixPad (e.g. `/userdata/cfg/ha_link.json`). Home Assistant integrations cannot silently mint arbitrary LLATs without user auth interaction, so the user would have to manually create and paste a token (or approve an OAuth flow).
  2. **Reachable Endpoint URL:** A full base URL (`http(s)://<host>:<port><base_path>`). Currently `ha.hello` provides `ha_port` + `ha_ssl` and `mixpad_webd` infers the peer IP, which breaks behind reverse proxies, split-DNS hostnames, or Docker NAT.
  3. **TLS Trust:** If Home Assistant uses HTTPS with a private/self-signed certificate, the MixPad must pin or trust Home Assistant's CA/certificate for outbound requests.
- **Implications:**
  - **Broad credential blast radius:** An HA Long-Lived Access Token grants full API access to the entire Home Assistant instance (all entities, locks, alarms, scripts, and configuration), bypassing the allowlist threat model in [`secure_communication.md`](secure_communication.md).
  - **Duplicated validation & connection overhead:** `mixpad_webd` would have to manage outbound HTTP/TLS connection pooling, token expiry/revocation, and service validation separately from `openmixpad`.

### Decision

Use **Option A (Integration Relay over `/api/ws`)** for all actionable HA entity control. To give the UI immediate feedback on failures (e.g., offline player or rejected service), include a `req_id` and return an optional `ha.action_result` (`{"cmd":"ha.action_result","req_id":"...","ok":true|false,"error":"..."}`) over `/api/ws`.

### 1.1 Sensitive Action Argument Redaction Directive (`code`)

Every layer of the `ha_action` pipeline must treat `data.code` (used by `lock` and `alarm_control_panel` PIN entry) as a secret from day one:

1. **Flutter UI (`mixpad_flutter_gui`):** Keep entered PIN digits strictly in transient widget memory, never log them, and clear them immediately on submit, cancel, `dispose()`, or the 12 s popup timeout.
2. **Go Daemons (`mixpad_uid`, `mixpad_webd`):** Never log raw `ha_action` payloads. Any debug, audit, or error log must pass `data` through a shared sanitizer that replaces sensitive keys (`code`, `pin`, `password`, `token`) with `"***"`. Never write `ha_action` payloads to flash or `/tmp`.
3. **Home Assistant Integration (`openmixpad`):** Redact `code` (and any other secret key) in all debug/warning/error logs when validating or dispatching `ha_action` requests, and never echo `code` back in `ha.action_result.error`.
4. **Tests:** Unit tests in Go (`uid`/`webd`) and Python (`openmixpad`) must assert that a test PIN supplied in `data.code` does not appear anywhere in captured log output or `ha.action_result` error strings.

---

## 2. Two-Step Integration Allowlist & Read-Only vs. Control Widgets

To keep synced payloads lean and enforce least-privilege control, the `openmixpad` integration splits entity exposure into **two independent allowlists** configured across a **two-step** Configure / Reconfigure flow (`config_flow.py`, `strings.json`):

1. **Step 1 — Read-only entities (`exposed_entities`, existing key, default `[]`):**
   - Accepts **all** `SUPPORTED_EXPOSED_DOMAINS` (inherently read-only sensors *and* actionable domains like `lock`, `alarm_control_panel`, `climate`, `cover`, `media_player` for display-only tiles).
   - The dialog description explicitly explains why configuration is split into two steps (keeping read-only sensors/displays lean and strictly separated from device control) and notes that the **next step** configures actionable entities.
   - Backwards-compatible: existing installations upgrading to actionable firmware keep all previously exposed entities strictly read-only until the user opts them into Step 2.
2. **Step 2 — Actionable / Controllable entities (`controllable_entities`, new key, default `[]`):**
   - Filtered strictly to `SUPPORTED_CONTROLLABLE_DOMAINS` (only domains with supported control actions). Non-actionable Home Assistant domains — including `sensor`, `binary_sensor`, `weather`, `person`, `device_tracker`, `air_quality`, `image`, `geo_location`, `event`, `calendar`, `text`, `input_text`, `camera` (treated as non-actionable for now; see *Future Improvements* below), `sun`, `zone`, `schedule`, and `notify` — **must never** be selectable or accepted in `controllable_entities` (enforced both in `EntitySelectorConfig` and in backend option/action validation).
   - **Overlap is allowed:** a user may select the same actionable entity in **both** Step 1 and Step 2 if they want to place a read-only display tile on one page and a controllable tile on another. Selecting an entity only in Step 2 is also valid (no need to pick it twice).

### Widget Taxonomy & `openmixpad.*` Local Namespace

To eliminate naming ambiguity between on-device widgets and Home Assistant widgets—and avoid using a generic `local.*` domain that Home Assistant could someday claim—all on-device widgets use the reserved **`openmixpad.*`** entity namespace across a symmetric 2×2 `widget_type` model:

| Source \ Mode | Read-Only | Controllable |
| :--- | :--- | :--- |
| **On-device (`openmixpad.*`, works offline)** | `local_sensor` *(e.g. `openmixpad.power`, `openmixpad.illuminance`, `openmixpad.soc_temp`, or read-only `openmixpad.light` / `openmixpad.media_player`)* | `local_control` *(`openmixpad.light`, `openmixpad.media_player`, and future local device controls)* |
| **Home Assistant (`<domain>.*`)** | `ha_sensor` *(from Step 1 `exposed_entities`)* | `ha_control` *(from Step 2 `controllable_entities`)* |

- **Clean break (no backwards-compatibility shims):** Only four `widget_type` values are accepted: `"local_control"`, `"local_sensor"`, `"ha_control"`, and `"ha_sensor"`. All legacy `widget_type` aliases (`"main_switch"`, `"local_media_player"`, `"control"`, `"switch"`, `"light"`, `"climate"`, `"cover"`, `"sensor"`) are removed cleanly across `configd`, the Web Console, Flutter (`layout_config.dart` / `tile_slot_view.dart`), default page configs, and tests.
- Home Assistant dissociation (`haClear`) strips only HA slots (`ha_sensor` / `ha_control`) and preserves all `local_control` and `local_sensor` (`openmixpad.*`) slots.

### Sync, Editor, and UI Enforcement

| Layer | Behavior |
| :--- | :--- |
| **`widget_sync.py`** | Syncs the union `exposed_entities \| controllable_entities` once per entity (no duplicate state frames; `openmixpad.*` IDs are never subscribed in HA). Emits `readonly_allowed: bool` (`eid in exposed_entities`) and `controllable: bool` (`eid in controllable_entities` and domain in `SUPPORTED_CONTROLLABLE_DOMAINS`). Emits `capabilities` and bounded picker lists (`hvac_modes`, `source_list`, `options`, `effect_list`, `todo` `uid`s, etc.) **only** when `controllable == true`—keeping read-only entities maximally lean. |
| **`openmixpad` (`__init__.py`)** | `ha_action` strictly requires `entity_id in controllable_entities` and domain in `SUPPORTED_CONTROLLABLE_DOMAINS` (plus per-domain service/parameter allowlists). Camera live streaming (`ha_request_stream`) checks `exposed_entities` (`camera` is treated as non-actionable for now). |
| **`configd` (`validateUIPage`)** | Accepts strictly `"local_control"` (`openmixpad.light`, `openmixpad.media_player`), `"local_sensor"` (`openmixpad.*`), `"ha_control"`, and `"ha_sensor"` (with `colors` rule support on `"ha_sensor"`, `"ha_control"`, and `"local_sensor"`), removing all legacy `widget_type` aliases (`"main_switch"`, `"local_media_player"`, `"control"`, `"switch"`, `"light"`, `"climate"`, `"cover"`, `"sensor"`). |
| **Web Console LCD UI Editor (`index.html`)** | The *Add / Configure Widget* chooser lists **This device** (`local_control` for `openmixpad.light` & `openmixpad.media_player`, plus `local_sensor` for on-device read-only sensors) and Home Assistant entities grouped by domain. Each HA entity shows **visual tags** indicating which modes its allowlist membership permits (`Read-only` for `readonly_allowed`, `Control` for `controllable`, or both tags when in both allowlists); `openmixpad.*` local entities are exempt from HA allowlist badges (`Not in HA allowlist` / `Waiting for HA`). In the widget configuration view (alongside title, size, and colour), entities in **both** allowlists show a **dropdown** to choose between `ha_sensor` (Read-only) and `ha_control` (Control); entities in **only one** allowlist show a **fixed label** stating its mode (`Read-only` or `Control`). |
| **Flutter UI (`mixpad_flutter_gui`)** | Routes `local_control` (`openmixpad.light`, `openmixpad.media_player`) to local builders and `local_sensor` (`openmixpad.*`) to local read-only cards, with all legacy `widget_type` aliases removed from `SlotConfig`. Interactive HA controls are enabled **only** when `slot.isHaControl && entity.controllable && entity.capabilities.isNotEmpty`. A `"ha_sensor"` slot always renders read-only even if the same entity is also in `controllable_entities`. While a pushed detail popup is open, state-dependent action closures (such as play vs. pause or repeat cycling) must refresh from `entityListenable` on every live state update while keeping the initial `capabilities` snapshotted so `PageView` page lists remain stable. Applying a layout update (`set_layout` → `_applyLayout`) pops any open popup route (`popUntil(isFirst)`) so mode switches (`ha_control` → `ha_sensor`) or slot edits take effect immediately; if `entity.controllable` becomes `false` while a remote control popup is open, it drops controls and closes (`maybePop()`). **Every popup with more than one page must be steppable from the web console's LCD mirror:** it registers with `PopupNavigation` (`lib/services/popup_navigation.dart`) in `initState`, unregisters in `dispose`, and cycles its pages with wrap-around on the remote `prev` / `next` commands (`PopupNavigation.cyclePageController`), so a multi-page popup can be used from the browser without touch swipes. A popup with a single page needs nothing: `main.dart` already keeps `prev` / `next` from moving the page behind any open popup. A new multi-page popup adds a test that steps through its pages with `PopupNavigation.handleStep`. If an entity is removed from `controllable_entities` while remaining in `exposed_entities`, a `"ha_control"` slot degrades safely to read-only (and shows a revoked-control hint in the editor); if removed from both lists, it shows the existing **Not in HA allowlist** state. |

---

## 3. Capabilities Without Bitfields

Home Assistant represents entity capabilities as integer `IntFlag` bitmasks (`supported_features` on `State.attributes`, such as `MediaPlayerEntityFeature`, `LightEntityFeature`, `CoverEntityFeature`, `ClimateEntityFeature`, `FanEntityFeature`).

**We should not propagate integer bitfields into Go or Dart.** Bitmasks are opaque, tie Go and Dart code to Home Assistant's Python enum bit positions, and duplicate magic numbers across three languages.

Instead, translate `supported_features` **at the Home Assistant boundary** in [`widget_sync.py`](../../integrations/home_assistant/custom_components/openmixpad/widget_sync.py):

- `widget_sync.py` already runs in Home Assistant's Python environment with direct access to Home Assistant's entity feature enums (`MediaPlayerEntityFeature`, `LightEntityFeature`, etc.).
- Before sending an entity update in `ha_entities` / `ha_entity_states`, `widget_sync.py` resolves `supported_features` into a normalized list of named capability strings under `capabilities` (e.g. `["play", "pause", "volume_step"]`, or `["brightness", "color_temp", "rgb"]`).
- Both **Go** and **Dart** only ever inspect named capabilities (`caps.contains(...)`), never bitmasks.
- Local device entities (such as `local_media`) declare their static capability set using the exact same model, so local and remote widgets share one unified UI structure.

---

## 4. Generalizing to All Actionable HA Entities

All interactive entity domains share one generic command pipeline:

1. **`widget_sync.py`** emits `readonly_allowed` / `controllable` flags, plus normalized `capabilities` strings and bounded option/mode lists (e.g., `hvac_modes`, `preset_modes`, `options`, `effect_list`, `fan_speed_list`, `activity_list`, `available_tones`) **only** for entities in `controllable_entities`—keeping `_clean_attributes` scalar-only by default.
2. **Web Console & Flutter UI** let users place either a read-only tile (`widget_type: "ha_sensor"`, from `exposed_entities`) or an interactive control tile (`widget_type: "ha_control"`, from `controllable_entities`). Interactive tiles send `ha_action` (`entity_id`, `domain`, `service`, `data`, `req_id`) via `UiIpcService` → `mixpad_uid` → `mixpad_webd` → `openmixpad`. Swipe-safe `GestureDetector(onTap: ...)` and explicit confirmation/PIN guards on high-impact entities (`lock`, `alarm_control_panel`, `siren`, `update`, `garage`/`gate`/`gas` covers/valves, `restart` buttons) prevent accidental actuation on the 170×320 screen. **Extended-popup indicator:** every control widget (`ha_control` and `local_control`) that opens an extended control popup displays a subtle `Icons.tune` icon in the top-right corner (`13px` on `1u`, `16px` on `2u`/`3u`, `Colors.white54`), while read-only widgets that open an extended info popup (`ha_sensor` `media_player`, `weather`, `climate`, `water_heater`, `todo`, `vacuum`, `camera`, `person`, `lawn_mower` when details exist, `air_quality`, `calendar` when an event is present, `fan`, `humidifier`) display `Icons.info_outline` in the same corner (`13px` on `1u`, `16px` on `2u`/`3u`, `Colors.white54`), distinguishing popup-capable tiles from plain single-glance cards.
3. **`openmixpad`** enforces `entity_id in controllable_entities` and a per-domain safe service + parameter allowlist before calling `hass.services.async_call`, returning `ha.action_result` (`req_id`, `ok`, `error`) without storing Home Assistant credentials on the wall switch. Any sensitive argument (`data.code` for `lock` / `alarm_control_panel`) is redacted from logs across `mixpad_uid`, `mixpad_webd`, and `openmixpad` and is never written to flash.

### 4.1 Conventions Shared by Every Control Card and Popup

These rules were settled while building the first control cards (switch, trigger, fan) and apply to every domain plan below. A plan documents only what differs.

**Gestures and feedback**

- **A tap does the primary action, a long press opens the popup.** Gestures are `onTap` / `onLongPress`, never `onPointerDown`, so a swipe between pages always wins. The card never changes ahead of Home Assistant (no optimistic state); it redraws when the entity's state arrives.
- **A tap does nothing while the entity is `unavailable`** (or `unknown`, for a domain where that means "cannot act"). A one-shot action (`button`, `scene`, `script`) ignores a second tap within 500 ms.
- **An action that is easy to regret opens the popup on a tap instead:** a `restart` button, a closed gas valve, and the PIN-guarded domains (`lock`, `alarm_control_panel`).
- **The outcome reaches the card.** `ha_action_result` is delivered to the UI (`UiIpcService.sendHaActionForResult` waits for it by `req_id`); no answer within 6 s counts as a refusal (the integration is not connected). A one-shot card flashes its outline once when sent and rose for a second when refused; the trigger popup also says `Failed`. The other popups send their actions without waiting for the answer, and show whatever state Home Assistant then reports.
- **A card that counts time ("5 minutes ago": `button`, `input_button`, `scene`, `event`, `script`, a `timestamp` sensor, and the popups that show one) redraws once a minute (`MinuteTicker`), read-only cards included.

**What the integration allows**

- **Only the services the UI uses, each with checked arguments:** numbers are rounded and clamped to the range the UI offers, enumerations are matched exactly, a mode or preset must be one the entity lists, any other key is dropped. A service the UI never calls (for example `fan.increase_speed`) is not on the allowlist.
- **No free-form arguments.** A `script` is run with `script.turn_on`, which returns at once, and never with `variables`; the per-script service waits for the script to end and takes arguments, so it is refused. A panel of 170×320 cannot ask for them.
- **A capability follows what Home Assistant says the entity supports** (`supported_features`), so a control is offered only where Home Assistant's own dialog offers it. The one exception is the baseline every entity of a domain has (a fan can always be switched). An attribute that merely lists options is not a feature: the demo fan lists `preset_modes` without the preset flag, and Home Assistant offers it no presets, so neither do we.

**Icons**

- **Home Assistant's own icon, for the entity's current state**, resolved by the integration from Home Assistant's icon files and the whole Material Design Icons set, so nothing is listed by hand and the card changes icon when the entity does (`icon_svg`). The few domains whose defaults live only in Home Assistant's frontend code (`input_select`, `input_number`, `input_text`, `zone`, `sun`) have a short default in `mdi.py`.
- **A Material icon of the card's own until the first push after a boot** (`mixpad_webd` keeps the catalog in memory, so with Home Assistant down after a reboot a card has no icon from it). A card never needs an icon from Home Assistant to render, and an empty or malformed path falls back the same way.
- **Climate, weather and media player keep icons of their own** (animated, or tied to what they show).
- **Buttons inside a popup wear Home Assistant's icons too** where its own dialog draws them, sent with a controllable entity as `control_icons` (a map of name to path; the fan's speeds, oscillation and direction), each with a Material fallback.

**Popups**

- **One screen, no scrolling, unless the content is a list.** 12 s without a touch, a swipe up, or the close button closes it; it also closes when remote control of the entity is withdrawn.
- **Laid out as Home Assistant's own dialog:** a value that is one choice among a few (the speeds of a fan and its Off) is one list with Off as an entry, not a separate power button. A list too long for the screen steps or scrolls: arrows beyond three speeds; for presets, only the presets scroll, with a scrollbar in a gutter of its own and the Off entry pinned under them. A continuous level (a fan with a fine step) uses the dimmer's screen: a Close pill, one header button (icon, name, state; a tap switches), and the dimmer slider.
- **Every popup with more than one page registers with `PopupNavigation`** (see the Flutter UI row in §2) so the web console's prev / next buttons step its pages.
- **Preset and mode names are shown capitalised** (`auto` as `Auto`), as Home Assistant's dialog shows them; what is sent and compared is what the entity reports.

**Cards**

- **An entity with a level fills the card's backdrop with it, as a dimmer light does** (`paintProportionalBackdrop`: from the bottom on 2u and 3u, from the left on 1u); the icon and the value turn white to read over it. An entity with no level (off, or presets only) has the plain card.

### Intentionally Read-Only or Out-of-Scope Domains

- **`sensor`, `binary_sensor`, `weather`, `person`, `device_tracker`, `air_quality`, `image`, `geo_location`, `event`, `sun`, `zone`, `schedule`:** Non-actionable by nature; never permitted in `controllable_entities`.
- **`text` / `input_text`, `calendar` (`create_event`), `notify`:** Requiring free-form text entry on a 170×320 portrait touch panel is impractical without a cramped virtual keyboard; `text`/`input_text` (including hold-to-reveal for `password` mode) and `calendar` remain display-only and are excluded from `controllable_entities`.
- **Legacy `group`:** Modern Home Assistant exposes domain-specific helper groups (`light`, `switch`, `cover`, `fan`, `lock`, `media_player`), which work automatically under their own domains without a separate generic `group` widget.
- **`camera` (non-actionable for now):** Live HLS viewing already works via `ha_request_stream` for `camera` entities in `exposed_entities`, and `camera` is excluded from `SUPPORTED_CONTROLLABLE_DOMAINS` for now. Cameras require dedicated design work (especially models supporting two-way audio) before becoming actionable.

### Future Improvements

- **Local Read-Only Sensor Widgets (`local_sensor` / `openmixpad.*`):** Expose the MixPad's own on-device hardware sensors and local states as offline-capable `local_sensor` widgets with `colors` band/state rules—no Home Assistant connection required:
  - **Ambient light:** `openmixpad.illuminance` (STK3311-X lux sensor, `lx`).
  - **Dimmer power & energy (PL7211):** `openmixpad.power` (`W`), `openmixpad.voltage` (`V`), `openmixpad.current` (`A`), `openmixpad.energy_today` / `openmixpad.energy_yesterday` / `openmixpad.energy_total` (`kWh`), `openmixpad.dimmer_fault` (fault status).
  - **Thermal & connectivity:** `openmixpad.soc_temperature` (`°C`), `openmixpad.wifi_signal` (`dBm` / `%`), `openmixpad.wifi_ssid` (connected Wi-Fi SSID), `openmixpad.ha_connection` (HA link state).
  - **Device state & privacy:** `openmixpad.mic_muted` (hardware microphone mute latch), `openmixpad.night_mode` (night mode active), `openmixpad.clock` (offline local time/date), and read-only `local_sensor` views of `openmixpad.light` and `openmixpad.media_player`.
- **Dedicated Actionable Camera Widget (Two-Way Audio & Camera Controls):** Treat cameras as a specialized device class once low-latency `go2rtc` streaming and two-way microphone intercom are built ([`camera_video_and_two_way_audio.md`](camera_video_and_two_way_audio.md), [`web_api_and_ha_integration.md`](web_api_and_ha_integration.md) §5), combining live video/intercom with camera-specific controls such as toggleable motion detection (`camera.enable_motion_detection` / `disable_motion_detection`) and camera power (`turn_on` / `turn_off`).

---

## 5. Per-Entity Implementation Plans

Entity-specific capability mappings, bounded attribute lists, UI layouts, safety guards, and verification plans live under [`implementation_plans/`](implementation_plans/):

| Entity Domain(s) | Implementation Plan | Status |
| :--- | :--- | :--- |
| `media_player` | [`remote_media_player_control.md`](implementation_plans/remote_media_player_control.md) | Implemented |
| `light` | [`remote_light_control.md`](implementation_plans/remote_light_control.md) | Implemented |
| `switch`, `input_boolean`, `automation` | [`remote_switch_and_toggle_control.md`](implementation_plans/remote_switch_and_toggle_control.md) | Implemented |
| `button`, `input_button`, `scene`, `script` | [`remote_trigger_control.md`](implementation_plans/remote_trigger_control.md) | Implemented |
| `cover`, `valve` | [`remote_cover_and_valve_control.md`](implementation_plans/remote_cover_and_valve_control.md) | Implemented |
| `climate` | [`remote_climate_control.md`](implementation_plans/remote_climate_control.md) | Planned |
| `fan` | [`remote_fan_control.md`](implementation_plans/remote_fan_control.md) | Implemented |
| `humidifier`, `water_heater` | [`remote_humidifier_and_water_heater_control.md`](implementation_plans/remote_humidifier_and_water_heater_control.md) | Planned |
| `lock`, `alarm_control_panel` | [`remote_lock_and_alarm_control.md`](implementation_plans/remote_lock_and_alarm_control.md) | Planned |
| `vacuum`, `lawn_mower` | [`remote_vacuum_and_lawn_mower_control.md`](implementation_plans/remote_vacuum_and_lawn_mower_control.md) | Planned |
| `todo` | [`remote_todo_control.md`](implementation_plans/remote_todo_control.md) | Planned |
| `number`, `input_number`, `select`, `input_select`, `date`, `time`, `datetime`, `input_datetime` *(+ `text`/`input_text` rationale)* | [`remote_value_and_helper_control.md`](implementation_plans/remote_value_and_helper_control.md) | Planned |
| `siren`, `remote`, `update` | [`remote_siren_remote_and_update_control.md`](implementation_plans/remote_siren_remote_and_update_control.md) | Planned |
| `timer`, `counter` | [`remote_timer_and_counter_control.md`](implementation_plans/remote_timer_and_counter_control.md) | Planned |
