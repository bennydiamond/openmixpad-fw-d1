# Implementation Plan: Remote `humidifier` and `water_heater` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for `humidifier` (including dehumidifiers) and `water_heater` entities. Both are single-target setpoint appliances with existing cards and popups (`lib/widgets/humidifier_widget.dart` and `lib/widgets/water_heater_widget.dart`) and reuse the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

**Status: implemented.**

---

## 1. Capability Sets

`widget_sync.py` emits `capabilities` for a controllable entity only.

### 1.1 `humidifier` (`HumidifierEntityFeature`)

Switching and the target humidity belong to the domain, so no flag says so and they are always there; the modes follow their flag. As in Home Assistant's own dialog, a list of modes without the flag offers nothing.

| Source | Capability | Popup |
| :--- | :--- | :--- |
| the domain | `turn_on`, `turn_off`, `toggle` | Card tap (`toggle`), popup power button |
| the domain | `set_humidity` | Target humidity page |
| `MODES` | `mode` | Mode buttons, or a Mode page |

### 1.2 `water_heater` (`WaterHeaterEntityFeature`)

| `WaterHeaterEntityFeature` | Capability | Popup |
| :--- | :--- | :--- |
| `TARGET_TEMPERATURE` | `target_temperature` | Target temperature page |
| `OPERATION_MODE` | `operation_mode` | Mode buttons, or a Mode page |
| `AWAY_MODE` | `away_mode` | Away switch |
| `ON_OFF` | `turn_on`, `turn_off` | Power button (only when `off` is not one of the modes) |

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Lists (`widget_sync.py`):** `available_modes` (at most 16) for a humidifier with `mode`, and `operation_list` (at most 12) for a water heater with `operation_mode`, each 32 characters at most.
2. **Service allowlist and argument checks:**
   - `humidifier`: `turn_on`, `turn_off`, `toggle` (no data); `set_humidity` with `humidity`, a number rounded and clamped to `min_humidity` / `max_humidity` (0 to 100 when not given); `set_mode` with `mode`, which must be one of `available_modes`.
   - `water_heater`: `turn_on`, `turn_off` (no data); `set_temperature` with `temperature`, clamped to `min_temp` / `max_temp`; `set_operation_mode` with `operation_mode`, which must be one of `operation_list`; `set_away_mode` with `away_mode`, a boolean. Anything else, and any other key, is refused or dropped.

### 2.2 Go Daemons (`src/go/mixpad/`)

- No change: the generic `ha_action` relay carries it, and both domains are already in `colourcat` and `const.py`.

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

The popups follow [`ui_design_guidelines.md`](../ui_design_guidelines.md) and are built from the shared pieces in `lib/widgets/popup_controls.dart` (`ControlPopupShell`, `SetpointStepper`, `OptionList`, `CellList`, `ChoiceCell`, `ButtonRow`), which the climate popup uses too.

1. **Humidifier card (`lib/widgets/humidifier_widget.dart`):** a tap **switches it** (`humidifier.toggle`; a humidifier is harmless to switch) and a long press opens the popup. A tap never changes the card ahead of Home Assistant and does nothing while it is `unavailable` or `unknown`. The corner badge becomes `tune`. Without remote control a tap opens the read-only popup as before.
2. **Humidifier popup (`lib/widgets/humidifier_control.dart`):** page 1 is the humidity now and what the device is doing (Humidifying, Drying), the **target humidity** large with big `-` and `+` (step `target_humidity_step`, 1 when not given; hold repeats; one `set_humidity` is sent 600 ms after the last tap or when the popup closes; limited to `min_humidity`..`max_humidity`), and under it a row with the power button. **With one or two modes they are buttons in that row**; with more they are page 2, a vertical list that scrolls. Off, page 1 is one big `Turn on` button.
3. **Water heater card (`lib/widgets/water_heater_widget.dart`):** **a tap opens the popup and changes nothing**: cutting the hot water by brushing the glass is too easy. `tune` badge when controllable; read-only as before otherwise.
4. **Water heater popup (`lib/widgets/water_heater_control.dart`):** page 1 is the temperature now and the mode, and the **target temperature** large with big `-` and `+` (step `target_temp_step`, else 0.5 for Celsius and 1 for Fahrenheit; limited to `min_temp`..`max_temp`; the same 600 ms debounce). **When the modes have a page of their own, page 1 is the setpoint alone and page 2 is the modes**, a vertical list that scrolls (the current mode lit), with the **Away** switch and the **power button** (only when the heater can be turned off and `off` is not one of its modes) **pinned under the list** so they stay in reach however many modes there are. When the Away switch, the power button and the modes all fit in three buttons (a heater with `eco` and `off`, and away), they are one row under the setpoint and the popup is one page. Off, page 1 is one big `Turn on` button, or `Pick a mode` when it cannot be turned on. **A water heater with no operation modes at all reports the state `unknown`; it is on, not unavailable**, and the card says `On`.
5. **Localisation (`src/i18n/en.json`, `fr.json`):** `humidifier.turn_on`, `humidifier.turn_off`, `humidifier.modes`, `water_heater.turn_on`, `water_heater.turn_off`, `water_heater.pick_mode`, `water_heater.away_on`, `water_heater.away_off`, `water_heater.modes`.

**Not done:** mode names are worded from their keys (`low_noise` is `Low noise`), not in Home Assistant's language; Home Assistant has translations for them that the integration does not send yet.

---

## 3. Verification

- **Python (`scripts/test.sh ha`, `tests/test_humidifier_water_heater_control.py`):** capabilities per feature, modes listed without their flag offering nothing, the bounded lists for a controllable entity only, each allowed service called with the right data, humidity and temperature clamped, a mode the entity does not list refused, other services refused, a non-controllable entity refused.
- **Flutter (`scripts/test.sh dart`, `test/humidifier_water_heater_control_test.dart`, and both popups in `test/popup_swipe_test.dart`):** what each control sends; the humidifier's tap, long press, offline and read-only behaviour; the water heater's tap that sends nothing; the target stepping with one call, the limits and the off page; the modes folded into the row or on a page of their own; every page of every variant without overflow; and the shared swipe checks (from the edge, from the title, pages with no end, up and down).
