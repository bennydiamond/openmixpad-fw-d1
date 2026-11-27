# Implementation Plan: Remote `climate` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for `climate` (thermostat / HVAC / mini-split) entities. It builds on the existing `ClimateCard` and `ClimateDetailsPopup` in `lib/widgets/climate_widget.dart` and reuses the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. `climate` Capability Set

`widget_sync.py` translates `ClimateEntityFeature` (`supported_features`) plus non-empty `hvac_modes` into normalized `capabilities`:

| HA Source (`ClimateEntityFeature` / attribute) | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| `hvac_modes` list has ≥ 1 mode | `hvac_mode` | Popup HVAC Mode page / quick mode pill |
| `TARGET_TEMPERATURE` | `target_temperature` | Popup Temp page `+/-` setpoint controls |
| `TARGET_TEMPERATURE_RANGE` | `target_temperature_range` | Popup Temp page Low / High dual setpoints |
| `TARGET_HUMIDITY` | `target_humidity` | Popup Options page Humidity `+/-` control |
| `FAN_MODE` | `fan_mode` | Popup Options page Fan Mode selector |
| `PRESET_MODE` | `preset_mode` | Popup Options page Preset Mode selector |
| `SWING_MODE` | `swing_mode` | Popup Options page Swing Mode selector |
| `SWING_HORIZONTAL_MODE` | `swing_horizontal_mode` | Popup Options page Horizontal Swing selector |
| `TURN_ON` | `turn_on` | Popup Power On when `off` |
| `TURN_OFF` | `turn_off` | Popup Power Off button |

*(Deprecated `AUX_HEAT` is intentionally omitted per Home Assistant 2024+ deprecation.)*

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Translate `supported_features` → `capabilities` & forward bounded option lists (`widget_sync.py`):**
   - Emit sorted `capabilities: list[str]` on `climate.*`.
   - Selectively forward bounded string lists that `_clean_attributes` otherwise drops:
     - `hvac_modes` (capped at 12 entries), `fan_modes` (capped at 16), `preset_modes` (capped at 16), `swing_modes` (capped at 12), `swing_horizontal_modes` (capped at 12) — each included only when the corresponding capability is present.
   - Preserve existing scalar bounds (`min_temp`, `max_temp`, `target_temp_step`, `min_humidity`, `max_humidity`, `temperature`, `target_temp_low`, `target_temp_high`, `current_temperature`, `current_humidity`, `hvac_action`, `fan_mode`, `preset_mode`, `swing_mode`).
   - Emit localized labels for `hvac_modes` / `fan_modes` / `preset_modes` / `swing_modes` via `StateWords` where Home Assistant provides translations.
2. **Service allowlist (`__init__.py`):**
   - Allow `domain == "climate"` with `service` in `{"set_temperature", "set_hvac_mode", "set_humidity", "set_fan_mode", "set_preset_mode", "set_swing_mode", "set_swing_horizontal_mode", "turn_on", "turn_off"}`.
   - Validate parameters:
     - `temperature`, `target_temp_low`, `target_temp_high`: numeric and clamped/checked against `[min_temp, max_temp]` when present; ensure `target_temp_low <= target_temp_high`.
     - `humidity`: integer within `[min_humidity, max_humidity]`.
     - `hvac_mode`, `fan_mode`, `preset_mode`, `swing_mode`, `swing_horizontal_mode`: validated against the entity's advertised mode list.

### 2.2 Go Daemons (`src/go/mixpad/`)

- Reuses the generic `ha_action` relay with no daemon changes (`climate` is already in `colourcat` and `const.py`).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Extend `ClimateDetailsPopup` (`lib/widgets/climate_widget.dart`):**
   - Snapshot `capabilities` in `initState` so `PageView` page count remains stable while open; auto-close after 12 s without touch (restarted on every button press/swipe).
   - **Page 1 — Temperature & Status (always first when `target_temperature` or `target_temperature_range` is supported):**
     - Current temperature & live `hvac_action` badge at top.
     - Large target readout with hold-to-repeat `-` / `+` buttons stepping by `target_temp_step` (default `0.5` for `°C`, `1.0` for `°F`), clamped to `[min_temp, max_temp]`.
     - **Debounce commit:** Adjust a local pending target immediately on tap/hold, and send `climate.set_temperature` 600 ms after the last tap (or immediately on popup close) so rapid stepping from 20°C → 22.5°C sends one clean service call rather than five.
     - **Range mode (`heat_cool` / `auto` with `target_temperature_range`):** Show two stacked compact rows (`Heat` low target `- / +` and `Cool` high target `- / +`), enforcing a minimum deadband (`target_temp_step`), sending both `target_temp_low` and `target_temp_high` together in `set_temperature`.
     - When `state == 'off'` and `turn_on` (or `hvac_mode`) is supported, show a clear **Turn On** / mode prompt.
   - **Page 2 — HVAC Mode (when `hvac_mode` is supported):**
     - Compact vertical list / 2-column grid of `hvac_modes` (each using its existing `climateStatusColor` + localized word, active mode highlighted), sending `climate.set_hvac_mode`.
   - **Page 3 — Fan, Preset, Swing & Humidity (included only if any of `fan_mode`, `preset_mode`, `swing_mode`, `swing_horizontal_mode`, `target_humidity` is present):**
     - Cycle/stepper pills for each supported attribute (tapping cycles to the next option in its advertised list or opens a sub-step, keeping every control non-scrolling within 170×320), plus `+/-` row for `target_humidity` if supported.
   - **Read-only Info fallback:** If `capabilities` is empty, keep the existing read-only `ClimateDetailsPopup` unchanged.
2. **Card wiring (`lib/widgets/tile_slot_view.dart`):**
   - `ClimateCard` already opens `ClimateDetailsPopup` on tap and receives `entityListenable`; wire `UiIpcService.instance.sendHaAction` inside `ClimateDetailsPopup` when `!isUnlisted && entity != null`.
3. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add keys for `climate.mode`, `climate.fan`, `climate.preset`, `climate.swing`, `climate.swing_h`, `climate.target_humidity`, `climate.heat_to`, `climate.cool_to`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying `ClimateEntityFeature` → `capabilities`, bounded mode list forwarding, temperature/humidity bounds validation, and allowlist enforcement.
- **Flutter (`scripts/test.sh flutter`):** Widget tests in `test/climate_widget_test.dart` covering single-setpoint heat-only thermostat, dual-setpoint `heat_cool` range thermostat, full mini-split (HVAC + fan + preset + swing), 600 ms debounce on rapid `+/-` stepping, and read-only fallback.
