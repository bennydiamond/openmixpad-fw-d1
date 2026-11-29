# Implementation Plan: Remote `cover` and `valve` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for motorized `cover` (blinds, shades, curtains, garage doors, gates) and `valve` (water, gas) entities. Both share the open/stop/close/position model and reuse the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. Capability Sets

### 1.1 `cover` (`CoverEntityFeature`)

| HA `CoverEntityFeature` | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| `OPEN` | `open` | Popup Open button |
| `CLOSE` | `close` | Popup Close button |
| `STOP` | `stop` | Popup Stop button (highlighted when `opening`/`closing`) |
| `SET_POSITION` | `set_position` | Popup Position slider / `+/-` stepper |
| `OPEN_TILT` | `open_tilt` | Popup Tilt page Open Tilt button |
| `CLOSE_TILT` | `close_tilt` | Popup Tilt page Close Tilt button |
| `STOP_TILT` | `stop_tilt` | Popup Tilt page Stop Tilt button |
| `SET_TILT_POSITION` | `set_tilt_position` | Popup Tilt page Tilt slider |

### 1.2 `valve` (`ValveEntityFeature`)

| HA `ValveEntityFeature` | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| `OPEN` | `open` | Popup Open button |
| `CLOSE` | `close` | Popup Close button |
| `STOP` | `stop` | Popup Stop button |
| `SET_POSITION` | `set_position` | Popup Position slider / `+/-` stepper |

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Translate `supported_features` → `capabilities` (`widget_sync.py`):**
   - For `cover.*`, translate `CoverEntityFeature` flags into sorted `capabilities`.
   - For `valve.*`, translate `ValveEntityFeature` flags into sorted `capabilities`.
   - Existing scalar attributes (`current_position`, `current_tilt_position`) are already forwarded by `_clean_attributes`.
2. **Service allowlist (`widget_sync.py`):**
   - `cover`: allow `{"open_cover", "close_cover", "stop_cover", "toggle", "set_cover_position", "open_cover_tilt", "close_cover_tilt", "stop_cover_tilt", "set_cover_tilt_position"}`.
     - Validate `position` / `tilt_position` as integer `0..100`.
   - `valve`: allow `{"open_valve", "close_valve", "stop_valve", "toggle", "set_valve_position"}`.
     - Validate `position` as integer `0..100`.

### 2.2 Go Daemons (`src/go/mixpad/`)

- Reuses the generic `ha_action` relay with no daemon changes (`cover` and `valve` are already in `colourcat` and `const.py`).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Card interaction safety (`lib/widgets/cover_widget.dart`, `lib/widgets/valve_widget.dart`, `lib/widgets/tile_slot_view.dart`):**
   - Pass `entityListenable` into `CoverCard` and `ValveCard` (currently neither takes it, since they had no popup) so their popups update live as the cover/valve moves (`opening` → `open`, live `current_position`).
   - **Single tap toggles, long press opens popup (with safety guard):** Tapping an interactive card toggles open/close, except for closed high-impact entities (`cover` with `device_class` in `{'garage', 'gate', 'door'}` and `valve` with `device_class == 'gas'`), where single tap opens the popup instead to prevent accidental actuation. Long pressing any interactive card opens the popup.
   - Inside the popup, those same high-impact entities require a hold-to-open confirmation on **Open** when currently `closed`, while **Close** and **Stop** remain single-tap for immediate safety.
2. **`CoverDetailsPopup` (`lib/widgets/cover_widget.dart`):**
   - Snapshot `capabilities` in `initState`; auto-close after 12 s without touch, swipe up or close button to dismiss.
   - Dynamic `PageView` built from capabilities:
     - **Main / Position page** (when any of `open`, `close`, `stop`, `set_position` is present):
       - Header: Title + live state word (`Opening`, `Open 65%`, `Closed`).
       - If `set_position`: compact vertical position fader (reusing `VerticalDimmerSlider` semantics—inverted top-to-bottom fill matching `CoverCard`, or standard 0% closed / 100% open with clear percentage readout, committing `set_cover_position` on release to avoid motor jitter) alongside Open / Stop / Close buttons.
       - If no `set_position`: three large stacked touch targets (Open, Stop if supported, Close) with orientation-appropriate icons (`keyboard_arrow_up`/`down` for vertical shades, `unfold_more`/`unfold_less` for horizontal curtains/gates).
     - **Tilt page** (included only if any `*_tilt` capability is present):
       - Shows `current_tilt_position` (`%`), tilt slider (if `set_tilt_position`, committing on release), and Open Tilt / Stop Tilt / Close Tilt buttons for supported actions.
   - If `capabilities` is empty, card remains read-only (no popup).
3. **`ValveDetailsPopup` (`lib/widgets/valve_widget.dart`):**
   - Single-page popup mirroring `CoverDetailsPopup`'s main page:
     - Live status + `current_position` (`%`) when reported.
     - Position fader (if `set_position`, commits `set_valve_position` on release) + Open / Stop / Close buttons (only supported actions rendered).
     - Extra confirmation prompt before opening a `gas` valve.
4. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add strings for `cover.open`, `cover.close`, `cover.stop`, `cover.tilt`, `valve.open`, `valve.close`, `valve.stop`, `safety.hold_to_open`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying `CoverEntityFeature` and `ValveEntityFeature` → `capabilities`, `position`/`tilt_position` range validation (`0..100`), and allowlist enforcement.
- **Flutter (`scripts/test.sh flutter`):** Widget tests in `test/cover_widget_test.dart` and `test/valve_widget_test.dart` covering open/close-only vs. position-capable vs. tilt-capable covers, motor-safe on-release position dispatch, live popup updates while moving, and safety confirmation for garage/gate/gas entities.
