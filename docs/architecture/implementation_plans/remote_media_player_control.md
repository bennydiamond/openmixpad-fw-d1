# Implementation Plan: Remote `media_player` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for `media_player` entities. All transport, security (allowlist enforcement), and named-capability principles defined there apply here.

---

## 1. `media_player` Capability Set

`widget_sync.py` translates Home Assistant's `MediaPlayerEntityFeature` (`supported_features`) into normalized `capabilities` strings on every synced `media_player.*` entity:

| HA `MediaPlayerEntityFeature` | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| `PLAY` | `play` | Playback page Play button, card long-press |
| `PAUSE` | `pause` | Playback page Pause button, card long-press |
| `STOP` | `stop` | Controls page Stop button (or Playback if no Pause) |
| `PREVIOUS_TRACK` | `previous_track` | Playback page Prev button |
| `NEXT_TRACK` | `next_track` | Playback page Next button |
| `VOLUME_SET` | `volume_set` | Volume page +/- & percentage readout |
| `VOLUME_STEP` | `volume_step` | Volume page +/- (`volume_up` / `volume_down`) |
| `VOLUME_MUTE` | `volume_mute` | Volume page Mute button |
| `SHUFFLE_SET` | `shuffle_set` | Controls page Shuffle toggle |
| `REPEAT_SET` | `repeat_set` | Controls page Repeat cycle (`off → all → one → off`) |
| `TURN_ON` | `turn_on` | Playback page Power On when `off`/`standby` |
| `TURN_OFF` | `turn_off` | Controls page Power Off |
| `SELECT_SOURCE` | `select_source` | Source picker page (`source_list`, e.g., HDMI inputs / apps) |
| `SELECT_SOUND_MODE` | `select_sound_mode` | Sound Mode picker page (`sound_mode_list`, e.g., Stereo / Movie / Night) |

*(Even if `SEEK` is present, progress bars remain read-only on the 170×320 screen.)*

The device's own `local_media` player uses the same `MediaPlayerCapabilities` model with its static capability set:
`{'play', 'pause', 'stop', 'previous_track', 'next_track', 'volume_set', 'volume_step', 'volume_mute', 'shuffle_set', 'repeat_set'}`.

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Two-step allowlist config flow (`const.py`, `config_flow.py`, `strings.json`, `translations/`):**
   - Add `CONF_CONTROLLABLE_ENTITIES = "controllable_entities"` and `SUPPORTED_CONTROLLABLE_DOMAINS` (starting with `("media_player",)` and expanded by each subsequent domain plan).
   - Convert both `MixpadConfigFlow.async_step_reconfigure` and `MixpadOptionsFlow.async_step_init` into a **two-step** flow (per [`../ha_entity_control_design.md`](../ha_entity_control_design.md) §2):
     - **Step 1 (`exposed_entities`):** Same read-only entity selector accepting all `SUPPORTED_EXPOSED_DOMAINS`, with description text explaining why exposure is split into two steps (lean payloads + least-privilege security) and that the next window configures actionable entities.
     - **Step 2 (`controllable_entities`):** Actionable entity selector filtered strictly to `SUPPORTED_CONTROLLABLE_DOMAINS` (never allowing `sensor`, `camera`, or any non-actionable domain, enforced in both the selector and backend validation); overlapping actionable entities with Step 1 are explicitly allowed.
2. **Translate `supported_features` → `capabilities` (`custom_components/openmixpad/widget_sync.py`):**
   - Sync the union `exposed_entities | controllable_entities`, emitting `readonly_allowed: bool` (`eid in exposed_entities`) and `controllable: bool` (`eid in controllable_entities`).
   - Only when `controllable == True`: map `State.attributes.get("supported_features")` into a sorted `capabilities: list[str]` field on synced `media_player.*` entities (continuing to strip raw `supported_features` via `_SKIP_ATTR_KEYS`) and selectively forward bounded string lists `source_list` (capped at 24 entries, ≤ 40 chars each) when `select_source` is supported and `sound_mode_list` (capped at 16 entries, ≤ 40 chars each) when `select_sound_mode` is supported. Read-only `media_player.*` entities omit `capabilities` and picker lists.
   - For active remote `media_player` entities reporting `media_duration > 0`, push state/position updates on a **3000 ms** periodic interval (default `3000 ms`, structured so it can later be made configurable globally or per-entity).
3. **Relay `ha_action` WebSocket commands (`api.py`, `__init__.py`):**
   - Handle `kind == "ha_action"` in `MixpadClient._handle_message` (`api.py`), passing `{req_id, entity_id, domain, service, data}` to an `on_action_request` callback.
   - Validate `entity_id in controllable_entities`, `domain == "media_player"`, and `service` in `{media_play, media_pause, media_play_pause, media_stop, media_next_track, media_previous_track, volume_set, volume_mute, volume_up, volume_down, shuffle_set, repeat_set, turn_on, turn_off, select_source, select_sound_mode}`. For `select_source` / `select_sound_mode`, validate `source` against `source_list` and `sound_mode` against `sound_mode_list`.
   - Dispatch `hass.services.async_call("media_player", service, {ATTR_ENTITY_ID: entity_id, **data}, blocking=True)` and reply with `ha.action_result` (`{"cmd": "ha.action_result", "req_id": ..., "ok": true|false, "error": ...}`).
   - Enforce the sensitive-field log-redaction directive in [`../ha_entity_control_design.md`](../ha_entity_control_design.md) (§1.1) inside the shared `ha_action` handler from day one so future `lock`/`alarm_control_panel` PINs (`data.code`) are never logged.

### 2.2 Go Daemons & Web Console (`src/go/mixpad/`)

1. **`mixpad_uid` (`internal/uid/daemon.go`, `internal/uid/api.go`):**
   - Accept `{"cmd": "ha_action", "req_id": "...", "entity_id": "...", "domain": "...", "service": "...", "data": {...}}` from the Flutter UI socket.
   - Emit D-Bus signal `org.mixpad.UI.HAActionRequested(s payloadJSON)` (mirroring `CameraStreamRequested`).
   - Redact sensitive `data` keys (`code`) before logging any `ha_action` diagnostics (per [`../ha_entity_control_design.md`](../ha_entity_control_design.md) §1.1) and never persist `ha_action` payloads to flash.
2. **`mixpad_webd` (`internal/device/manager.go`, `internal/webd/websocket.go`):**
   - Subscribe to `HAActionRequested` and push `{"type": "ha_action", "data": <payload>}` over the active `/api/ws` Home Assistant connection.
   - Handle `cmd == "ha.action_result"` from Home Assistant and forward `ha_action_result` to `mixpad_uid` → Flutter UI.
   - Preserve `readonly_allowed`, `controllable`, and `capabilities` on cached `HAEntity` payloads served by `GET /api/ha/entities` and forwarded to `mixpad_uid`.
   - Apply the same sensitive-field log redaction (`data.code`) before logging any `ha_action` errors or debug traces.
3. **`mixpad_configd` (`internal/configd/daemon.go`) & Web Console LCD UI Editor (`internal/webd/static/index.html`):**
   - Clean-break refactor to the 2×2 `widget_type` set: accept strictly `"local_control"` (`openmixpad.light`, `openmixpad.media_player`), `"local_sensor"` (`openmixpad.*`, reserved for local read-only widgets), `"ha_control"`, and `"ha_sensor"` in `validateUIPage` (allowing `colors` rules on `"ha_sensor"`, `"ha_control"`, and `"local_sensor"`). Remove all legacy `widget_type` aliases (`"main_switch"`, `"local_media_player"`, `"control"`, `"switch"`, `"light"`, `"climate"`, `"cover"`, `"sensor"`) and update default page configs and `haClear` (preserving `local_control` and `local_sensor` slots).
   - Update the *Add / Configure Widget* dialog (`wdRenderList` / `wdPickEntity`) to render: **This device** (`local_control` with `openmixpad.light` & `openmixpad.media_player`, extensible for `local_sensor`), **HA Controls** (entities with `controllable == true`, saved as `widget_type: "ha_control"`), and **HA Read-only** (entities with `readonly_allowed == true`, saved as `widget_type: "ha_sensor"`). An entity in both HA allowlists appears in both HA sections.

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Entity & IPC plumbing (`lib/models/layout_config.dart`, `lib/services/ui_ipc_service.dart`):**
   - Parse `controllable` (`bool`, default `false`) and `capabilities` (`Set<String>`, default empty) from synced HA entity JSON on `HaEntityState`.
   - Clean-break refactor of `SlotConfig` to the 2×2 taxonomy (removing all legacy `widget_type` aliases): `isLocalControl` (`widgetType == 'local_control'`), `isLocalSensor` (`widgetType == 'local_sensor'`), `isHaControl` (`widgetType == 'ha_control'`), with `isDeviceLight => isLocalControl && entityId == 'openmixpad.light'` and `isDeviceMediaPlayer => isLocalControl && entityId == 'openmixpad.media_player'`. Update `UiLayout.defaultMainPage()` to emit `widgetType: 'local_control', entityId: 'openmixpad.light'`.
   - Add `UiIpcService.sendHaAction(String entityId, String domain, String service, [Map<String, dynamic>? data])`.
2. **Unified `MediaPlayerCapabilities` & `MediaPlayerControls` (`lib/widgets/media_player_widget.dart`):**
   - Replace static `bool can*` flags with `MediaPlayerCapabilities(Set<String> capabilities)`:
     - `MediaPlayerCapabilities.local()` for `local_media`.
     - `MediaPlayerCapabilities.fromHaEntity(HaEntityState)` reading `ent.capabilities` + `ent.state`.
   - `MediaPlayerControls.forHaEntity(HaEntityState)` dispatches `UiIpcService.instance.sendHaAction(ent.entityId, 'media_player', ...)` without optimistic local state mutation.
3. **Dynamic `MediaPlayerDetailsPopup` & `MediaVolumeControl` (`lib/widgets/media_player_widget.dart`):**
   - Snapshot `capabilities` in `initState` when the popup opens (keeping `PageView` page indices stable for the initial implementation).
   - Build pages dynamically from the snapshotted capabilities:
     - **Volume page:** Included only if `canVolumeSet || canVolumeStep || canMute`. For `volume_step`-only entities without `volume_level`, send `volume_up` / `volume_down` on tap and hold-to-repeat, and format any reported sound level in priority order: `%` → `dB` → supplied scale + unit → `--`.
     - **Playback page:** Included when any interactive capability exists; shows Play/Pause (or Power On when `off`/`standby` and `turn_on` is supported), Prev/Next row (only supported directions), and best-effort `MediaProgressBar` when `media_duration > 0`.
     - **Controls & Info page:** Shows only supported mode buttons (`shuffle_set`, `repeat_set` cycling `off → all → one → off`, `stop`, `turn_off`) and metadata rows (`album`, `source`, `sound_mode`, `app`).
     - **Source page:** Included only if `select_source` is supported and `source_list` is non-empty; paginated non-scrolling list (up to 5 per page, active `source` highlighted) dispatching `media_player.select_source`.
     - **Sound Mode page:** Included only if `select_sound_mode` is supported and `sound_mode_list` is non-empty; paginated non-scrolling list (active `sound_mode` highlighted) dispatching `media_player.select_sound_mode`.
   - If `capabilities` is empty, render the single read-only `_buildInfoPage`.
4. **Tile wiring (`lib/widgets/tile_slot_view.dart`, `lib/main.dart`):**
   - In `TileSlotPage`, pass `controls: (!slot.isHaControl || isUnlisted || entity == null || !entity.controllable) ? null : MediaPlayerControls.forHaEntity(entity)` to `MediaPlayerCard` so a `"ha_sensor"` slot always stays read-only even when the entity is in both HA allowlists.
   - Keep `local_media` in `main.dart` using `MediaPlayerCapabilities.local()`.

---

## 3. Verification

- **Python (`scripts/test.sh`):** Unit tests in `tests/test_config_flow.py`, `tests/test_widget_sync.py`, and `tests/test_media_player.py` verifying the two-step `exposed_entities` → `controllable_entities` flow (including overlapping entities), `readonly_allowed` / `controllable` flags, read-only entities omitting `capabilities` / picker lists, `supported_features` → `capabilities` translation, bounded `source_list` / `sound_mode_list` forwarding, `ha_action` rejecting read-only-only entities, `select_source` / `select_sound_mode` membership checks, `data.code` log redaction, service dispatch, `ha.action_result`, and 3000 ms active-media sync.
- **Go (`scripts/test.sh`):** Unit tests in `configd`, `uid`, and `webd` verifying strict 2×2 `widget_type` validation (`local_control` with `openmixpad.light`/`openmixpad.media_player`, `local_sensor`, `ha_control`, `sensor` with `colors`, and rejection of removed legacy aliases), `haClear` preserving `local_control`/`local_sensor` slots, `ha_action` IPC → D-Bus → WebSocket relay, `data.code` log redaction, and `ha.action_result` forwarding.
- **Flutter (`scripts/test.sh`):** Widget tests in `test/media_player_widget_test.dart` covering local vs. remote capability matrices (single-track, `volume_step`-only with dB/custom units/missing `volume_level`, ShareSync, Android TV, AVR with `source_list` + `sound_mode_list`), `"ha_sensor"` slot staying read-only vs. `"ha_control"` slot enabling controls, dynamic popup page counts, and capability snapshot stability while open.
