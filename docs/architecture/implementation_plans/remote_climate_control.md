# Implementation Plan: Remote `climate` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for `climate` (thermostat / HVAC / mini-split) entities. It builds on the existing `ClimateCard` and `ClimateDetailsPopup` in `lib/widgets/climate_widget.dart` and reuses the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

**Status: implemented.**

---

## 1. `climate` Capability Set

`widget_sync.py` translates `ClimateEntityFeature` (`supported_features`) into normalized `capabilities` (in this order), for a controllable entity only. As in Home Assistant's own dialog, a list of choices without its feature flag offers nothing (`fan_modes` listed without `FAN_MODE` gives no fan control).

| HA Source | Capability | Popup page |
| :--- | :--- | :--- |
| `hvac_modes` is non-empty (every thermostat has modes; no flag says so) | `hvac_mode` | Mode |
| `TARGET_TEMPERATURE` | `target_temperature` | Temperature (one setpoint) |
| `TARGET_TEMPERATURE_RANGE` | `target_temperature_range` | Temperature (low and high) |
| `TARGET_HUMIDITY` | `target_humidity` | Humidity |
| `FAN_MODE` | `fan_mode` | Fan |
| `PRESET_MODE` | `preset_mode` | Preset |
| `SWING_MODE` | `swing_mode` | Swing |
| `SWING_HORIZONTAL_MODE` | `swing_horizontal_mode` | Horizontal swing |
| `TURN_ON`, `TURN_OFF` | `turn_on`, `turn_off` | Temperature page when the thermostat is off |

*(The deprecated `AUX_HEAT` is left out.)*

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Lists and icons (`widget_sync.py`):** for a controllable climate, `hvac_modes` (at most 12), `fan_modes`, `preset_modes` (16), `swing_modes` and `swing_horizontal_modes` (12), each 32 characters at most and each only when its capability is present. `control_icons` carries the icons Home Assistant draws on its mode buttons (`hvac_off`, `hvac_heat`, `hvac_cool`, `hvac_heat_cool`, `hvac_auto`, `hvac_dry`, `hvac_fan_only`), each with a Material fallback on the device.
2. **Service allowlist and argument checks (`_CLIMATE_ALLOWED_SERVICES`, `_validate_climate_service_data`):**
   - `set_temperature` with `temperature`, `target_temp_low` and `target_temp_high` only, each a number clamped to the entity's `min_temp` / `max_temp`; a low above the high is refused. `hvac_mode`, `target_temp_step` and anything else are dropped.
   - `set_humidity`: `humidity`, a number clamped to `min_humidity` / `max_humidity`.
   - `set_hvac_mode`, `set_fan_mode`, `set_preset_mode`, `set_swing_mode`, `set_swing_horizontal_mode`: the choice must be one the entity lists.
   - `turn_on` and `turn_off`: no data. `set_aux_heat`, `toggle` and anything else are refused.

### 2.2 Go Daemons (`src/go/mixpad/`)

- No change: the generic `ha_action` relay carries it, and `climate` is already in `colourcat` and `const.py`.

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Card (`lib/widgets/climate_widget.dart`, `lib/widgets/tile_slot_view.dart`):** a climate placed as a control (`ha_control`, remote control allowed) gets `ClimateControls`. **A tap opens the popup and changes nothing**: turning a heating off by brushing the glass is too easy, so there is no tap action (the exception the shared conventions allow for). The corner badge becomes `tune`. Without remote control the card and popup are as before.
2. **Popup (`ClimateControlPopup`, `lib/widgets/climate_control.dart`): one page per thing to set**, because the screen is small and fingers are not: a page is either a setpoint with two big buttons, or **a vertical list of full-width buttons** (one choice, the current one lit; it scrolls when there are more than fit, with a scrollbar in a gutter of its own). The pages are fixed when the popup opens, in this order, with dots under them; swipe sideways, or `prev` / `next` from the web console's LCD mirror (wrapping), to change page. 12 s without a touch, a swipe up or the close button closes it, and it closes if remote control is withdrawn.
   - **Temperature:** the current temperature and the action (heating, cooling) on top, the target large under them, and a big `-` and `+` side by side. A tap steps once and holding steps on repeat (`onTap` / `onLongPress`, so a swipe between pages does not step). The target changes on the screen at once and **one `set_temperature` is sent 600 ms after the last tap**, or when the popup closes, so stepping from 20 to 22.5 sends one call. The step is `target_temp_step` (0.5 for Celsius and 1 for Fahrenheit when the entity does not say), and the buttons stop at `min_temp` and `max_temp`.
   - **Range (`heat_cool` on a thermostat with a range, or a range-only thermostat):** two stacked setpoints, `Heat to` and `Cool to`, each with its own `-` / `+`. Each sends both targets together, and the low can never come within one step of the high.
   - **Off:** while the thermostat is `off` the temperature page has nothing to set; it shows one big button, `Turn on` (`climate.turn_on`), or, when the thermostat cannot be turned on, `Pick a mode`.
   - **One setpoint and a few modes (a heat pump: Heat and Off) is a single page:** with `target_temperature` and no range, no fan, preset, swing or humidity, and at most three modes, the modes are not a page of their own but one row of big buttons under the `-` / `+` (also on the off page, where they pick the mode to turn it on). A thermostat with four or more modes, another page, or a range keeps the Mode page.
   - **Mode, Fan, Preset, Swing, Horizontal swing:** a vertical list of the entity's choices, the active one lit. A mode shows Home Assistant's icon for it and its word; the other choices are worded from their keys (`on_low` is `On low`).
   - **Humidity:** a setpoint like the temperature, with the current humidity under the title, stepping by `target_humidity_step` (1 when not given) within `min_humidity` and `max_humidity`.
3. **Localisation (`src/i18n/en.json`, `fr.json`):** `climate.swing_h`, `climate.target_humidity`, `climate.heat_to`, `climate.cool_to`, `climate.turn_on`, `climate.pick_mode`, `climate.humidity_now`.

**Not done:** the fan, preset and swing choices are worded from their keys, not in Home Assistant's language (Home Assistant has translations for them under `state_attributes`; `StateWords` sends only the state's and the action's words today). Mode words are Home Assistant's English. A thermostat whose `hvac_modes` has no `off` but which can be turned off has no way to do it from the popup.

---

## 3. Verification

- **Python (`scripts/test.sh ha`, `tests/test_climate_control.py`):** capabilities per feature, a list without its feature, the bounded lists for a controllable entity only, `control_icons`, each allowed service called with the right data, temperatures and humidity clamped, a low above the high refused, a choice the entity does not list refused, other services refused, a non-controllable entity refused.
- **Flutter (`scripts/test.sh dart`, `test/climate_control_test.dart`):** the helpers and what each control sends; a tap opens the popup and sends nothing; the pages and their order for a full thermostat and a heat-only one; the 600 ms debounce, the limits, the flush on close and hold-to-repeat; the range; the off page; the mode and option grids with the active entry lit; ten choices without a scrollbar and fourteen with one; humidity; every page of every variant without overflow; prev and next.
