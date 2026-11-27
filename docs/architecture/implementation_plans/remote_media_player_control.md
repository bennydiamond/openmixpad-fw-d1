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

*(Even if `SEEK` is present, progress bars remain read-only on the 170×320 screen.)*

The device's own `local_media` player uses the same `MediaPlayerCapabilities` model with its static capability set:
`{'play', 'pause', 'stop', 'previous_track', 'next_track', 'volume_set', 'volume_step', 'volume_mute', 'shuffle_set', 'repeat_set'}`.

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Translate `supported_features` → `capabilities` (`custom_components/openmixpad/widget_sync.py`):**
   - For `media_player.*` entities, map `State.attributes.get("supported_features")` into a sorted `capabilities: list[str]` field on the synced entity payload, while continuing to strip raw `supported_features` via `_SKIP_ATTR_KEYS`.
   - For active remote `media_player` entities reporting `media_duration > 0`, push state/position updates on a **3000 ms** periodic interval (default `3000 ms`, structured so it can later be made configurable globally or per-entity).
2. **Relay `ha_action` WebSocket commands (`api.py`, `__init__.py`):**
   - Handle `kind == "ha_action"` in `MixpadClient._handle_message` (`api.py`), passing `{req_id, entity_id, domain, service, data}` to an `on_action_request` callback.
   - Validate `entity_id in exposed_entities`, `domain == "media_player"`, and `service` in `{media_play, media_pause, media_play_pause, media_stop, media_next_track, media_previous_track, volume_set, volume_mute, volume_up, volume_down, shuffle_set, repeat_set, turn_on, turn_off}`.
   - Dispatch `hass.services.async_call("media_player", service, {ATTR_ENTITY_ID: entity_id, **data}, blocking=True)` and reply with `ha.action_result` (`{"cmd": "ha.action_result", "req_id": ..., "ok": true|false, "error": ...}`).

### 2.2 Go Daemons (`src/go/mixpad/`)

1. **`mixpad_uid` (`internal/uid/daemon.go`, `internal/uid/api.go`):**
   - Accept `{"cmd": "ha_action", "req_id": "...", "entity_id": "...", "domain": "...", "service": "...", "data": {...}}` from the Flutter UI socket.
   - Emit D-Bus signal `org.mixpad.UI.HAActionRequested(s payloadJSON)` (mirroring `CameraStreamRequested`).
2. **`mixpad_webd` (`internal/device/manager.go`, `internal/webd/websocket.go`):**
   - Subscribe to `HAActionRequested` and push `{"type": "ha_action", "data": <payload>}` over the active `/api/ws` Home Assistant connection.
   - Handle `cmd == "ha.action_result"` from Home Assistant and forward `ha_action_result` to `mixpad_uid` → Flutter UI.

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Entity & IPC plumbing (`lib/models/ha_entity.dart`, `lib/services/ui_ipc_service.dart`):**
   - Parse `capabilities` (`Set<String>`) from synced HA entity JSON (defaulting to empty set when absent).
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
     - **Controls & Info page:** Shows only supported mode buttons (`shuffle_set`, `repeat_set` cycling `off → all → one → off`, `stop`, `turn_off`) and metadata rows (`album`, `source`, `app`).
   - If `capabilities` is empty, render the single read-only `_buildInfoPage`.
4. **Tile wiring (`lib/widgets/tile_slot_view.dart`, `lib/main.dart`):**
   - In `TileSlotPage`, pass `controls: isUnlisted || entity == null ? null : MediaPlayerControls.forHaEntity(entity)` to `MediaPlayerCard`.
   - Keep `local_media` in `main.dart` using `MediaPlayerCapabilities.local()`.

---

## 3. Verification

- **Python (`scripts/test.sh`):** Unit tests in `tests/test_widget_sync.py` and `tests/test_media_player.py` verifying `supported_features` → `capabilities` translation, `ha_action` allowlist enforcement, service dispatch, `ha.action_result`, and 3000 ms active-media sync.
- **Go (`scripts/test.sh`):** Unit tests in `uid` / `webd` verifying `ha_action` IPC → D-Bus → WebSocket relay and `ha.action_result` forwarding.
- **Flutter (`scripts/test.sh`):** Widget tests in `test/media_player_widget_test.dart` covering local vs. remote capability matrices (single-track, `volume_step`-only with dB/custom units/missing `volume_level`, ShareSync, Android TV), dynamic popup page counts, and capability snapshot stability while open.
