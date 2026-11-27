# Implementation Plan: Remote `vacuum` and `lawn_mower` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for autonomous robot entities (`vacuum` and `lawn_mower`). Both build on their existing cards and popups (`lib/widgets/vacuum_widget.dart` and `lib/widgets/lawn_mower_widget.dart`) and reuse the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. Capability Sets

### 1.1 `vacuum` (`VacuumEntityFeature`)

| HA `VacuumEntityFeature` | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| `START` | `start` | Popup Start / Resume button |
| `PAUSE` | `pause` | Popup Pause button |
| `STOP` | `stop` | Popup Stop button |
| `RETURN_HOME` | `return_home` | Popup Dock / Return to base button |
| `FAN_SPEED` | `fan_speed` | Popup Fan Speed page (`fan_speed_list` picker) |
| `LOCATE` | `locate` | Popup Controls/Info page Locate ("Find me") button |
| `CLEAN_SPOT` | `clean_spot` | Popup Controls/Info page Spot Clean button |
| `TURN_ON` / `TURN_OFF` | `turn_on`, `turn_off` | Fallback Start/Stop when `START`/`STOP` absent |

*(Room/area maps and `SEND_COMMAND` are intentionally omitted on the 170×320 screen.)*

### 1.2 `lawn_mower` (`LawnMowerEntityFeature`)

| HA `LawnMowerEntityFeature` | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| `START_MOWING` | `start_mowing` | Popup Start Mowing button |
| `PAUSE` | `pause` | Popup Pause button |
| `DOCK` | `dock` | Popup Dock / Return button |

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Translate `supported_features` → `capabilities` & forward `fan_speed_list` (`widget_sync.py`):**
   - Map `VacuumEntityFeature` and `LawnMowerEntityFeature` into sorted `capabilities`.
   - For `vacuum.*`, selectively forward `fan_speed_list` (capped at 12 strings) when `fan_speed` capability is present.
   - Preserve existing scalar attributes (`fan_speed`, `status`, `error`, plus integration-specific readouts `cleaned_area`, `cleaning_time`, `current_room`, `filter_left`, `mowed_area`, `mowing_time`, `current_zone`, `next_start`).
2. **Service allowlist (`__init__.py`):**
   - `vacuum`: allow `{"start", "pause", "stop", "return_to_base", "locate", "clean_spot", "turn_on", "turn_off", "set_fan_speed"}`.
     - For `set_fan_speed`, validate `fan_speed` against the entity's `fan_speed_list`.
   - `lawn_mower`: allow `{"start_mowing", "pause", "dock"}` with empty `data`.

### 2.2 Go Daemons (`src/go/mixpad/`)

- Reuses the generic `ha_action` relay with no daemon changes (`vacuum` and `lawn_mower` are already in `colourcat` and `const.py`).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Interactive `VacuumDetailsPopup` (`lib/widgets/vacuum_widget.dart`):**
   - Card tap always opens the popup (no accidental 1-tap start from the card).
   - Snapshot `capabilities` in `initState`; auto-close after 12 s of inactivity, swipe up or close button to dismiss.
   - Dynamic `PageView`:
     - **Page 1 — Controls:**
       - Status icon, state word (`Cleaning`, `Docked`, `Paused`, `Returning`, `Error`), and error banner if present.
       - Primary state-aware action button:
         - When `cleaning`: **Pause** (`vacuum.pause`, or `stop` if no `pause`).
         - When `docked`, `idle`, `paused`, `returning`: **Start** (`vacuum.start`, or `turn_on` fallback).
       - Secondary action row (only supported buttons): **Dock** (`vacuum.return_to_base`), **Stop** (`vacuum.stop`), **Locate** (`vacuum.locate`), **Spot** (`vacuum.clean_spot`).
     - **Page 2 — Fan Speed (included only when `fan_speed` is supported and `fan_speed_list` is non-empty):**
       - Vertical list of fan speeds (highlighting current `fan_speed`), calling `vacuum.set_fan_speed`.
     - **Page 3 — Info (included only when extra telemetry attributes are present, or as sole read-only page if `capabilities` is empty):**
       - Existing `vacuumExtraAttributes` readout (`cleaned_area`, `cleaning_time`, `current_room`, `filter_left`, `status`, `error`).
2. **Interactive `LawnMowerDetailsPopup` (`lib/widgets/lawn_mower_widget.dart`):**
   - Currently `LawnMowerCard` only opens a popup when extra attributes exist; update it to open `LawnMowerDetailsPopup` whenever `capabilities.isNotEmpty || extraAttrs.isNotEmpty`.
   - **Page 1 — Controls:**
     - Status icon + state word (`Mowing`, `Docked`, `Paused`, `Returning`, `Error`).
     - State-aware primary button (**Pause** while `mowing`, **Mow** otherwise if `start_mowing` supported) + **Dock** (`lawn_mower.dock`) if supported.
     - Compact extra attributes (`current_zone`, `next_start`, `error`) below when space allows, or on Page 2 if ≥ 3 extra rows exist.
3. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add keys for `vacuum.start`, `vacuum.pause`, `vacuum.stop`, `vacuum.dock`, `vacuum.locate`, `vacuum.spot`, `vacuum.fan_speed`, `lawn_mower.start`, `lawn_mower.pause`, `lawn_mower.dock`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying `VacuumEntityFeature` & `LawnMowerEntityFeature` → `capabilities`, `fan_speed_list` forwarding & validation, and allowlist enforcement.
- **Flutter (`scripts/test.sh flutter`):** Widget tests in `test/vacuum_widget_test.dart` and `test/lawn_mower_widget_test.dart` covering state-dependent primary buttons (`cleaning` vs. `docked`), dynamic fan-speed page, lawn mower opening popup even with no extra attributes, and read-only fallback when `capabilities` is empty.
