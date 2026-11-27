# Implementation Plan: Remote `switch`, `input_boolean`, and `automation` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for binary on/off domains (`switch`, `input_boolean`, and `automation`). All three share a simple boolean state (`on`/`off`) and reuse the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. Domain Capability Sets

Home Assistant does not define `supported_features` bitmasks for `switch`, `input_boolean`, or `automation`. `widget_sync.py` emits deterministic domain capabilities:

| HA Domain | Normalized Capabilities | HA Services | UI Surface |
| :--- | :--- | :--- | :--- |
| `switch` | `["turn_on", "turn_off", "toggle"]` | `switch.turn_on`, `switch.turn_off`, `switch.toggle` | Card tap toggles power (`1u`/`2u`/`3u`) |
| `input_boolean` | `["turn_on", "turn_off", "toggle"]` | `input_boolean.turn_on`, `input_boolean.turn_off`, `input_boolean.toggle` | Card tap toggles boolean (`1u`/`2u`/`3u`) |
| `automation` | `["turn_on", "turn_off", "toggle", "trigger"]` | `automation.turn_on`, `automation.turn_off`, `automation.toggle`, `automation.trigger` | Tap opens popup (Enable/Disable + Run now); long-press toggles enable/disable |

*(Why `automation` does not toggle on bare tap: accidentally disabling a critical house automation while swiping or tapping is easy to miss, and users frequently want to **run** an automation as well as enable/disable it. Opening a compact 1-page popup on tap exposes both actions clearly.)*

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Allowlist & default icons (`const.py`, `mdi.py`):**
   - Add `"switch"` and `"automation"` to `SUPPORTED_EXPOSED_DOMAINS` (`"input_boolean"` is already present), and add `"switch"`, `"input_boolean"`, and `"automation"` to `SUPPORTED_CONTROLLABLE_DOMAINS` in `const.py`.
   - Add fallback icons in `mdi.py`:
     - `switch`: `mdi:power-plug` / `mdi:power-plug-off` (for `device_class == "outlet"`), else `mdi:toggle-switch-variant` / `mdi:toggle-switch-variant-off`.
     - `automation`: `mdi:robot` when `on`, `mdi:robot-off` when `off`.
2. **Capability serialization (`widget_sync.py`):**
   - Emit `capabilities` per the table above for `switch.*`, `input_boolean.*`, and `automation.*`.
   - For `automation.*`, keep the existing scalar `last_triggered` attribute (already preserved by `_clean_attributes`).
3. **Service allowlist (`__init__.py`):**
   - `switch`: allow `{"turn_on", "turn_off", "toggle"}` with empty `data`.
   - `input_boolean`: allow `{"turn_on", "turn_off", "toggle"}` with empty `data`.
   - `automation`: allow `{"turn_on", "turn_off", "toggle", "trigger"}`. For `automation.trigger`, allow only optional `skip_condition: bool` (default `false` so automation conditions are respected unless explicitly bypassed).

### 2.2 Go Daemons (`src/go/mixpad/`)

- **Action transport:** Reuses the generic `ha_action` relay with no daemon changes.
- **Colour catalogue (`internal/colourcat/colourcat.go`):**
  - `"switch"` and `"input_boolean"` are already registered (`States: on, off`).
  - Add `"automation"` (`States: on, off`).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Swipe-safe toggle behavior (`lib/widgets/tile_slot_view.dart`):**
   - `switch.*` and `input_boolean.*` keep their existing Sensor-card layouts (`isSwitchCard` already provides a prominent icon on `switch.`; extend that active visual treatment to `input_boolean.` as well).
   - Wrap interactive `switch.*` and `input_boolean.*` cards (when `!isUnlisted`, entity is available, and `capabilities.contains('toggle')`) in `GestureDetector(behavior: HitTestBehavior.opaque, onTap: ...)`—never `onPointerDown`, so horizontal `PageView` swipes always win the gesture arena.
   - On tap, dispatch `UiIpcService.instance.sendHaAction(ent.entityId, domain, 'toggle')` with brief tap-press visual feedback (e.g., border highlight until state update or 400 ms) without mutating entity state optimistically.
   - Ignore taps while `state` is `unavailable` or `unknown`.
2. **`AutomationCard` / popup (`lib/widgets/tile_slot_view.dart` or `lib/widgets/automation_widget.dart`):**
   - Card displays icon, title, Enabled/Disabled state (`on`/`off` via `entity.stateWord`), and on `2u`/`3u` the relative `last_triggered` time via `moment_format.dart`.
   - Short tap opens a 1-page popup (`12 s` inactivity auto-close, swipe-up / close button):
     - Status badge + `Last triggered` timestamp.
     - Primary button: **Run now** (`automation.trigger`, `{"skip_condition": false}`).
     - Toggle button: **Enabled / Disabled** (`automation.toggle`).
   - Long-press on the card directly toggles enable/disable (`automation.toggle`).
3. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add keys for `automation.run_now`, `automation.enabled`, `automation.disabled`, `automation.last_triggered`, `automation.never_run`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying `capabilities` emission for `switch`, `input_boolean`, and `automation`; allowlist enforcement; `automation.trigger` rejecting arbitrary extra keys.
- **Go (`scripts/test.sh go`):** Unit tests verifying `colourcat.Lookup("automation")`.
- **Flutter (`scripts/test.sh flutter`):** Widget tests verifying tap-to-toggle dispatch for `switch` and `input_boolean`, unavailability guard, swipe rejection, and `automation` popup Run / Enable-Disable actions.
