# Implementation Plan: Remote `fan` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for `fan` entities. It builds on the existing `FanCard` and `FanDetailsPopup` in `lib/widgets/fan_widget.dart` and reuses the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. `fan` Capability Set

`widget_sync.py` translates `FanEntityFeature` (`supported_features`) into normalized `capabilities` strings on every synced `fan.*` entity:

| HA `FanEntityFeature` | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| `TURN_ON` (or always implied for toggleable fans) | `turn_on` | Card long-press, Popup Power button |
| `TURN_OFF` (or always implied for toggleable fans) | `turn_off` | Card long-press, Popup Power button |
| `SET_SPEED` | `set_speed` | Popup Speed `+/-` stepper (or discrete speed buttons) |
| `OSCILLATE` | `oscillate` | Popup Oscillate toggle pill |
| `DIRECTION` | `direction` | Popup Forward / Reverse toggle pill |
| `PRESET_MODE` | `preset_mode` | Popup Preset Mode selector page / pills |

*(Note: In Home Assistant, older fan integrations may omit explicit `TURN_ON`/`TURN_OFF` flags while still supporting `fan.turn_on`/`fan.turn_off`/`fan.toggle`; `widget_sync.py` always includes `turn_on` and `turn_off` unless `supported_features == 0` and the integration marks it read-only, or follows HA's standard `fan.toggle` availability.)*

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Translate `supported_features` → `capabilities` & forward `preset_modes` (`widget_sync.py`):**
   - Map `FanEntityFeature` flags into sorted `capabilities`.
   - Selectively forward `preset_modes` (capped at 16 strings, each ≤ 32 chars) only when `preset_mode` capability is present.
   - Keep existing scalar attributes (`percentage`, `percentage_step`, `preset_mode`, `oscillating`, `direction`).
2. **Service allowlist (`__init__.py`):**
   - Allow `domain == "fan"` with `service` in `{"turn_on", "turn_off", "toggle", "set_percentage", "increase_speed", "decrease_speed", "oscillate", "set_direction", "set_preset_mode"}`.
   - Validate parameters:
     - `percentage`: integer `0..100`.
     - `oscillating`: boolean.
     - `direction`: `"forward"` or `"reverse"`.
     - `preset_mode`: validated against the entity's `preset_modes` list.

### 2.2 Go Daemons (`src/go/mixpad/`)

- Reuses the generic `ha_action` relay with no daemon changes (`fan` is already in `colourcat` and `const.py`).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Card interaction (`lib/widgets/fan_widget.dart`):**
   - Short tap opens `FanDetailsPopup` (same as today).
   - Long-press toggles power (`fan.toggle`), giving quick one-touch control without opening the popup while preserving swipe safety (`GestureDetector`).
2. **Interactive `FanDetailsPopup` (`lib/widgets/fan_widget.dart`):**
   - Snapshot `capabilities` in `initState`; auto-close after 12 s of inactivity (restarted on touch), swipe up or close button to dismiss.
   - **Page 1 — Power & Speed:**
     - Top header: Fan name + spinning/static icon + Power On/Off button (`fan.toggle`).
     - When `set_speed` is supported:
       - **Discrete-speed fan (`percentage_step >= 20`, e.g., 3-speed or 4-speed):** Render large numbered speed pills (`1`, `2`, `3`, ... or percentage labels) plus `Off`, calling `fan.set_percentage` directly—much faster and less error-prone on a 170×320 screen than dragging a tiny slider.
       - **Fine-grained speed fan (`percentage_step < 20`, e.g., 1% or 10%):** Render large percentage readout with hold-to-repeat `-` / `+` buttons stepping by `max(percentage_step, 10)` (or `percentage_step`), debounced 400 ms before dispatching `fan.set_percentage`.
     - Quick toggle pills at bottom (when space allows and supported): **Oscillate** (`fan.oscillate`) and **Direction** (`fan.set_direction` toggling `forward` ↔ `reverse`).
   - **Page 2 — Presets (included only when `preset_mode` is supported and `preset_modes` is non-empty):**
     - Vertical stack of preset buttons (up to 5 per page, highlighting active `preset_mode`), calling `fan.set_preset_mode`.
   - **Performance note ([`flutter_ui_performance_guidelines.md`](../flutter_ui_performance_guidelines.md)):** Keep `FanSpinner` running only while the fan is `on` and visible; do not add extra continuous animations to buttons or speed transitions.
3. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add keys for `fan.power`, `fan.speed`, `fan.presets`, `fan.direction`, `fan.oscillate`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying `FanEntityFeature` → `capabilities`, `preset_modes` capping, parameter validation (`percentage` 0..100, `direction` enum, `preset_mode` membership), and allowlist enforcement.
- **Flutter (`scripts/test.sh flutter`):** Widget tests in `test/fan_widget_test.dart` covering on/off-only fan, 3-speed discrete fan (`percentage_step == 33.3`), 1%-step fan with hold-to-repeat, oscillate + direction toggles, and preset mode selection.
