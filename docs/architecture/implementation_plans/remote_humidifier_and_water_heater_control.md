# Implementation Plan: Remote `humidifier` and `water_heater` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for `humidifier` (including dehumidifiers) and `water_heater` entities. Both are single-target setpoint appliances with existing cards and popups (`lib/widgets/humidifier_widget.dart` and `lib/widgets/water_heater_widget.dart`) and reuse the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. Capability Sets

### 1.1 `humidifier` (`HumidifierEntityFeature`)

| HA Source (`HumidifierEntityFeature` / base services) | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| Base domain (`turn_on` / `turn_off` / `toggle`) | `on_off` | Card long-press, Popup Power button |
| Base domain (`set_humidity`) | `set_humidity` | Popup Target Humidity `+/-` stepper |
| `HumidifierEntityFeature.MODES` | `modes` | Popup Mode selector (page 2 or pill list) |

### 1.2 `water_heater` (`WaterHeaterEntityFeature`)

| HA `WaterHeaterEntityFeature` | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| `ON_OFF` | `on_off` | Popup Power On/Off button |
| `TARGET_TEMPERATURE` | `target_temperature` | Popup Target Temp `+/-` stepper |
| `OPERATION_MODE` | `operation_mode` | Popup Operation Mode selector (`eco`, `heat_pump`, `electric`, `off`, ...) |
| `AWAY_MODE` | `away_mode` | Popup Away Mode toggle pill |

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Translate `supported_features` → `capabilities` & forward bounded mode lists (`widget_sync.py`):**
   - For `humidifier.*`:
     - Emit `capabilities` (`on_off`, `set_humidity`, plus `modes` if `HumidifierEntityFeature.MODES`).
     - Selectively forward `available_modes` (capped at 16 strings) when `modes` is supported.
     - Keep scalar attributes (`humidity`, `current_humidity`, `min_humidity`, `max_humidity`, `mode`, `action`).
   - For `water_heater.*`:
     - Emit `capabilities` from `WaterHeaterEntityFeature`.
     - Selectively forward `operation_list` (capped at 12 strings) when `operation_mode` is supported.
     - Keep scalar attributes (`temperature`, `current_temperature`, `min_temp`, `max_temp`, `operation_mode`, `away_mode`).
2. **Service allowlist (`__init__.py`):**
   - `humidifier`: allow `{"turn_on", "turn_off", "toggle", "set_humidity", "set_mode"}`.
     - Validate `humidity` as integer within `[min_humidity, max_humidity]` (default `0..100`).
     - Validate `mode` against `available_modes`.
   - `water_heater`: allow `{"turn_on", "turn_off", "set_temperature", "set_operation_mode", "set_away_mode"}`.
     - Validate `temperature` as numeric within `[min_temp, max_temp]` when reported.
     - Validate `operation_mode` against `operation_list`.
     - Validate `away_mode` as boolean.

### 2.2 Go Daemons (`src/go/mixpad/`)

- Reuses the generic `ha_action` relay with no daemon changes (`humidifier` and `water_heater` are already in `colourcat` and `const.py`).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Interactive `HumidifierDetailsPopup` (`lib/widgets/humidifier_widget.dart`):**
   - Card short tap opens popup; long-press toggles power (`humidifier.toggle`).
   - Snapshot `capabilities` in `initState`; auto-close after 12 s without touch, swipe up or close button to dismiss.
   - **Page 1 — Power & Target Humidity:**
     - Current humidity & live action (`Humidifying`, `Drying`, `Idle`, `Off`) + Power toggle button.
     - Target humidity readout (`65%`) with hold-to-repeat `-` / `+` buttons (step `1%` on tap, `5%` on hold, clamped to `[min_humidity, max_humidity]`), debounced 500 ms before sending `humidifier.set_humidity`.
   - **Page 2 — Modes (included only if `modes` capability and `available_modes` non-empty):**
     - Vertical list of mode buttons (active mode highlighted), calling `humidifier.set_mode`.
2. **Interactive `WaterHeaterDetailsPopup` (`lib/widgets/water_heater_widget.dart`):**
   - Card short tap opens popup (no blind long-press power-off to avoid accidentally cutting hot water).
   - Snapshot `capabilities` in `initState`; auto-close after 12 s without touch.
   - **Page 1 — Target Temperature & Away Mode:**
     - Current tank temperature + current mode badge.
     - When `target_temperature` is supported: target readout with hold-to-repeat `-` / `+` steppers (step `1°`, clamped to `[min_temp, max_temp]`), debounced 600 ms before calling `water_heater.set_temperature`.
     - When `away_mode` is supported: **Away Mode** toggle pill calling `water_heater.set_away_mode(away_mode: !current)`.
     - When `on_off` is supported (and `off` is not solely handled via `operation_list`): Power button calling `water_heater.turn_on` / `turn_off`.
   - **Page 2 — Operation Mode (included only if `operation_mode` and `operation_list` non-empty):**
     - Vertical list of operation modes (`Eco`, `Heat pump`, `Electric`, `High demand`, `Off`, ...) using existing `waterHeaterColor` accents, calling `water_heater.set_operation_mode`.
3. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add keys for `humidifier.modes`, `water_heater.modes`, `water_heater.away_on`, `water_heater.away_off`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying capability translation, `available_modes` / `operation_list` forwarding, bounds clamping (`min_humidity`/`max_humidity`, `min_temp`/`max_temp`), and allowlist enforcement.
- **Flutter (`scripts/test.sh flutter`):** Widget tests in `test/humidifier_widget_test.dart` and `test/water_heater_widget_test.dart` covering setpoint stepping + debounce, mode selection, away mode toggle, and read-only fallback when `capabilities` is empty.
