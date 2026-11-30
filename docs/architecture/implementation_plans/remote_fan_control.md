# Implementation Plan: Remote `fan` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for `fan` entities. It builds on the read-only `FanCard` and `FanDetailsPopup` in `lib/widgets/fan_widget.dart` and reuses the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

**Status: implemented.**

---

## 1. `fan` Capability Set

`widget_sync.py` emits `capabilities` on every synced, controllable `fan.*` entity. Every fan can be switched, so `turn_on`, `turn_off` and `toggle` are always there; the rest follows `FanEntityFeature` (`supported_features`):

| HA `FanEntityFeature` | Capability | UI Surface |
| :--- | :--- | :--- |
| *(always)* | `turn_on`, `turn_off`, `toggle` | Card tap, popup Power button |
| `SET_SPEED` | `set_speed` | Popup speed control |
| `OSCILLATE` | `oscillate` | Popup Oscillate button |
| `DIRECTION` | `direction` | Popup Forward / Reverse button |
| `PRESET_MODE` | `preset_mode` | Popup page 2 presets |

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Capabilities and presets (`widget_sync.py`):** the table above. Presets need the `PRESET_MODE` flag, as in Home Assistant's own dialog: a fan that lists `preset_modes` without it (the demo fan does) is offered none, and neither is it offered by us. `preset_modes` is forwarded (at most 16 strings of 32 characters) for a controllable fan only. `percentage`, `percentage_step`, `preset_mode`, `oscillating` and `direction` already reached the device as scalar attributes.
2. **Service allowlist and argument checks (`widget_sync.py`, `_FAN_ALLOWED_SERVICES`, `_validate_fan_service_data`):**
   - `turn_on`, `turn_off`, `toggle`: no data.
   - `set_percentage`: `percentage`, a number, rounded and clamped to `0..100`.
   - `oscillate`: `oscillating`, a boolean.
   - `set_direction`: `direction`, `forward` or `reverse`.
   - `set_preset_mode`: `preset_mode`, which must be one of the entity's own `preset_modes`.
   - Not offered: `increase_speed` and `decrease_speed` (the UI sets a speed, it never steps one), and the speed or preset arguments of `turn_on`. Anything else, and any other key, is refused or dropped.

### 2.2 Go Daemons (`src/go/mixpad/`)

- No change: the generic `ha_action` relay carries it, and `fan` is already in `colourcat` and `const.py`.

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Card (`lib/widgets/fan_widget.dart`, `lib/widgets/tile_slot_view.dart`):** a fan placed as a control (`ha_control`, remote control allowed) gets `FanControls`. **A tap switches it (`fan.toggle`) and a long press opens the popup**, the same as the switch and trigger cards; the plan first had them the other way round. A tap never changes the card ahead of Home Assistant and does nothing while the fan is `unavailable` or `unknown`. Gestures are `onTap` / `onLongPress`, never `onPointerDown`, so a swipe between pages wins. The corner badge becomes `tune`. Without remote control the card is as before: read-only, a tap opens the read-only popup.
   **The backdrop shows the power:** a fan that is on and reports a speed fills its card's backdrop with it, as a dimmer light does (`fanFillFraction`, drawn by `paintProportionalBackdrop`): from the bottom on 2u and 3u, from the left on 1u. 66% fills two thirds; Low, Medium and High fill a third, two thirds and all of it, because they are the 33%, 67% and 100% the fan reports. The icon and the value turn white to read over the fill. A fan that is off, or has presets and no speed, has the plain card. This applies to the read-only card too.
2. **Popup (`FanDetailsPopup`, with `controls`):** 12 s inactivity close, swipe up or the close button to leave, and it closes if remote control is lost.
   - **Page 1, a fan with a few fixed speeds** (`percentage_step` of 20 or more: 2 to 5 speeds), laid out as Home Assistant's own dialog does: the speed (`67%`) or the state (`Off`) on top, then **one list of buttons, highest speed first and Off last**. **Off is an entry of the list, so there is no separate power button**; the entry that matches the fan is lit (Off when it is off), and a tap on Off does nothing while the fan is already off. A speed sends `set_percentage` with the percentage that selects it (a 3-speed fan: 33, 67, 100) and Off sends `turn_off`. A 3-speed fan shows Home Assistant's own icons and words (`fan-speed-1/2/3`, `fan-off`; Low, Medium, High); any other count shows numbers with the Material icon.
   - **More than three speeds (4 or 5):** a list of five or six buttons does not fit the 170×320 screen with the readout and the switches, so the list becomes a stepper: the readout, a line under it (`Speed 3 of 5`, or `Max` at the top speed), a **Faster** and a **Slower** arrow that move one speed (no wrap-around: Faster does nothing at the top, Slower does nothing at the lowest speed), and Off as its own button. On a fan that is off, Faster turns it on at the slowest speed. Two or three speeds stay a list.
   - **Why the list has no power button:** a fan that takes only a few speeds has nothing between them: Off and the speeds are one choice. A bare `turn_on` does not give a predictable "on": the integration picks the speed (the demo fan turns on at 67%, the middle of three), which is why a tap on the card, which sends `fan.toggle`, can land on a speed nobody chose. The popup therefore never turns a fan on without a speed.
   - **A fan with a fine step** (`_fineSpeedPage`) gets the dimmer's own screen: black, a `Close` pill at the top right instead of a title row, one 52 px header button (the fan's icon on the left, its name over `67%` or `OFF`, filled with the accent while it is on; a tap switches the fan), and the dimmer slider taking the rest, which sends `set_percentage` when released, snapped to the step. Oscillate and Forward / Reverse, if the fan has them, are a second page in the same frame.
   - **Page 1, a fan with presets and no speed** (`_presetListPage`): the active preset (or the state) on top, then **one list: the presets, then Off**, the active entry lit. Presets and Off are one choice here, as the speeds and Off are for a fan with a few speeds, so there is no power button and no preset page. A preset sets it (`set_preset_mode`); Off sends `turn_off` and does nothing on a fan that is already off. Up to four presets stretch to fill the area; with more, only the presets scroll (with a scrollbar in a gutter of its own, clear of the buttons) and **Off stays pinned under them**, so it is always in reach. Oscillate and Forward / Reverse, if the fan has them, get a second page.
   - **Page 2, to the right of the speed (`_optionsPage`):** Oscillate and Forward / Reverse (each only if supported) side by side on top, and the presets (`preset_mode`, non-empty `preset_modes`) filling the rest of the area, one button each, the active one lit (for a fan that also has a speed; a preset-only fan has them on page 1). Up to four presets stretch to fill the area, as the speeds do; more scroll. With no presets the two switches share the whole page. Swipe sideways, or `prev` / `next` from the web console's LCD mirror, to get there; dots under the pages show where you are.
   - **When there is no page 2:** a fan with nothing for it (no presets, and switches but no speed to share page 1 with) keeps its switches next to the power button on the one page.
   - `FanSpinner` still turns only while the fan is on. Its controller is now created in `initState`: it used to be created lazily, so a fan that had never turned created it for the first time while the tree was torn down.
   - **Details that matter:** the speed a fan runs at is the *nearest* level (a 3-speed fan reports 67% for Medium, and `67 / 33.33` is just over 2, so a rounded-up division lit High); a percentage halfway between two levels counts as the slower. The Off entry is always worded "Off", never Home Assistant's word for the fan's current state. Preset names are shown capitalised (`fanPresetLabel`). Fan fixtures for a dev Home Assistant: the demo fans cover three speeds and a preset list without the flag; a dev-only `dev_fan` component (not in the repo) added a ten-preset fan, a five-speed fan and a 1%-step fan.
3. **Localisation (`src/i18n/en.json`, `fr.json`):** `fan.turn_on`, `fan.turn_off`, `fan.oscillate`, `fan.speed_low`, `fan.speed_medium`, `fan.speed_high`, `fan.max`, `fan.faster`, `fan.slower`; the direction button reuses `fan.forward` and `fan.reverse`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`, `tests/test_fan_control.py`):** capabilities per feature, a fan that only switches, no capabilities or presets for a read-only fan, preset bounds, each allowed service called with the right data, clamping, bad arguments refused, a preset the fan does not offer refused, other services refused, a non-controllable fan refused.
- **Flutter (`scripts/test.sh dart`, `test/fan_control_test.dart`):** speed levels and what each control sends; tap switches and long press opens the popup; no action while offline or unknown; the read-only card unchanged; the popup for a 3-speed fan, a fine-step fan, and a fan that only switches; the preset page; every page and card size without overflow.
