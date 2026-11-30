# Implementation Plan: Remote `button`, `input_button`, `scene`, and `script` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for one-shot / triggerable Home Assistant domains (`button`, `input_button`, `scene`, and `script`). All four reuse the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

**Status: implemented.**

---

## 1. Domain Capability Sets

These domains represent momentary actions rather than persistent toggle states (except `script`, which stays `on` while it runs):

| HA Domain | Normalized Capabilities | HA Services | UI Surface |
| :--- | :--- | :--- | :--- |
| `button` | `["press"]` | `button.press` | Tap presses; long press opens `TriggerDetailsPopup` (Press) |
| `input_button` | `["press"]` | `input_button.press` | Tap presses; long press opens the popup (Press) |
| `scene` | `["activate"]` | `scene.turn_on` | Tap activates; long press opens the popup (Activate) |
| `script` | `["activate", "stop"]` | `script.turn_on`, `script.turn_off` | Tap runs; long press opens the popup (Run, and Stop while it runs) |

- **No arguments.** A script is never given `variables`: a 170×320 wall panel has no way to ask for them, so `script.turn_on` is always sent with empty data (a script with `fields` runs with their defaults). The integration drops any `variables` the device sends.
- **`script.turn_on`, never the per-script service.** `script.turn_on` starts the script and returns at once (`wait=False` in Home Assistant's own handler). The per-script service (`script.<name>`) waits for the script to finish and takes arguments, so it is refused: the action reply would be held for as long as the script runs.
- **Scenes** take no data either (`transition` is not offered).

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Domains (`const.py`):** `script` is added to `SUPPORTED_EXPOSED_DOMAINS` (`button`, `input_button` and `scene` already were); all four were already in `SUPPORTED_CONTROLLABLE_DOMAINS`.
2. **Icons:** nothing hand-listed. Home Assistant's own icon files give `mdi:palette` for a scene, `mdi:button-pointer` / `mdi:restart` for a button, and `mdi:script-text` / `mdi:script-text-play` (while running) for a script, through `icons.py`.
3. **Capabilities (`widget_sync.py`):** `press`, `activate` and `activate` + `stop` per the table, for a controllable entity only.
4. **Service allowlist (`widget_sync.py`):** `button.press` and `input_button.press`; `scene.turn_on`; `script.turn_on` and `script.turn_off`. All with empty data.
5. **`last_triggered`:** Home Assistant keeps it as a `datetime` in the state of a script or an automation; `_clean_attributes` keeps only text and numbers, so it is turned into an ISO string for that one key (it was dropped before, so the automation popup always said "never run").

### 2.2 Go Daemons (`src/go/mixpad/`)

- **Action transport:** reuses the `ha_action` relay with no change; the integration's `ha_action_result` already reaches the UI as a broadcast.
- **Colour catalogue:** no change. The four domains take the widget's single **accent colour** (set per widget in the web console, so a red button and a blue button can be told apart); none has states to colour (a button's and a scene's state is a timestamp, and a script's colour is the accent while it runs).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **The card is the read-only card (`lib/widgets/tile_slot_view.dart`, `lib/widgets/trigger_widget.dart`):** a `button`, `input_button`, `scene` or `script` placed as a control (`ha_control`, and the integration allows remote control of it) is drawn by the same code as when placed read-only, wrapped in `TriggerCard`. What it shows and how it is laid out are the same by construction, at every size: the time since it last happened (one line at 1u, the stacked day / date / time lines at 2u and 3u), `Never` with the "No event yet" chip when it has not, and Home Assistant's icon. The wrapper adds the `tune` corner badge and the gestures, and keeps the constraints its tile gives it.
   - **Script:** the value is `Running` (the accent colour) while the state is `on`, otherwise the time of `last_triggered` drawn like a scene's, or `Never`. The read-only script card shows the same.
2. **Tap (`onTap`, never `onPointerDown`, so a swipe between pages wins):** sends the action (`press`, `scene.turn_on`, `script.turn_on`) and never changes the card ahead of Home Assistant. Ignored while the state is `unavailable`; `unknown` (never pressed, never activated) is fine. A second tap within 500 ms is ignored. A `button` whose device class is `restart` opens the popup on a tap instead, so brushing past it never reboots a router.
3. **Feedback:** the card's outline flashes once for 350 ms when the request is sent (a one-shot timer, no animation running), and flashes rose for a second if Home Assistant did not do it. The answer comes from `ha_action_result` (`UiIpcService.sendHaActionForResult`); no answer in 6 s counts as a refusal (the integration is not connected).
4. **Long press, `TriggerDetailsPopup`:** the title, Home Assistant's icon, when it last happened (or `Running`), one button (Press, Activate or Run) and, for a running script, Stop. A refusal shows `Failed` for two seconds. 12 s inactivity auto-close, swipe up or the close button to leave, and it closes if remote control is lost, like the switch popup.
5. **Relative time stays fresh (`lib/widgets/minute_ticker.dart`):** a card that counts time ("5 minutes ago": button, input button, scene, event, script, and a `timestamp` sensor) is drawn again once a minute by a `MinuteTicker`, one timer per card that stops with it. This applies to the read-only cards too. The popup's last-activity text uses it as well.
6. **Localisation (`src/i18n/en.json`, `fr.json`):** `script.running`, `trigger.press`, `trigger.activate`, `trigger.run`, `trigger.stop`, `trigger.failed`, `trigger.last_activity`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`, `tests/test_trigger_control.py`):** capabilities of the four domains, none for a read-only one; `last_triggered` reaching the device as text; each allowed service called on the entity with only `entity_id`; `variables` stripped from `script.turn_on`; every other service (including the per-script one) refused; an entity not in `controllable_entities` refused. Icons per state in `tests/test_entity_icons.py`.
- **Flutter (`scripts/test.sh dart`, `test/trigger_widget_test.dart`):** the service each tap sends and that only a script can be stopped; tap, flash, refusal flash, 500 ms debounce, `unavailable` ignored and `unknown` run, the `restart` button opening the popup, no gesture without remote control; the popup (last activity, the button, Running and Stop, refusal); the control card showing the same words in the same places as the read-only card for every domain at every size; the script presentation; the once-a-minute redraw.
