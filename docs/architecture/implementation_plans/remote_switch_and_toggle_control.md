# Implementation Plan: Remote `switch`, `input_boolean`, and `automation` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for binary on/off domains (`switch`, `input_boolean`, and `automation`). All three share a simple boolean state (`on`/`off`) and reuse the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. Domain Capability Sets

Home Assistant does not define `supported_features` bitmasks for `switch`, `input_boolean`, or `automation`. `widget_sync.py` emits deterministic domain capabilities:

| HA Domain | Normalized Capabilities | HA Services | UI Surface |
| :--- | :--- | :--- | :--- |
| `switch` | `["turn_on", "turn_off", "toggle"]` | `switch.turn_on`, `switch.turn_off`, `switch.toggle` | Single tap toggles power (`1u`/`2u`/`3u`); long press opens `SwitchDetailsPopup` |
| `input_boolean` | `["turn_on", "turn_off", "toggle"]` | `input_boolean.turn_on`, `input_boolean.turn_off`, `input_boolean.toggle` | Single tap toggles boolean (`1u`/`2u`/`3u`); long press opens `SwitchDetailsPopup` |
| `automation` | `["turn_on", "turn_off", "toggle", "trigger"]` | `automation.turn_on`, `automation.turn_off`, `automation.toggle`, `automation.trigger` | Single tap toggles enable/disable; long press opens `SwitchDetailsPopup` (toggle switch + Run now) |

*(Why `automation` does not toggle on bare tap: accidentally disabling a critical house automation while swiping or tapping is easy to miss, and users frequently want to **run** an automation as well as enable/disable it. Opening a compact 1-page popup on tap exposes both actions clearly.)*

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Allowlist & default icons (`const.py`, `mdi.py`):**
   - Add `"switch"` and `"automation"` to `SUPPORTED_EXPOSED_DOMAINS` (`"input_boolean"` is already present), and add `"switch"`, `"input_boolean"`, and `"automation"` to `SUPPORTED_CONTROLLABLE_DOMAINS` in `const.py`.
   - Add fallback icons in `mdi.py`:
     - `switch`: `mdi:power-plug` / `mdi:power-plug-off` (for `device_class == "outlet"`), else `mdi:toggle-switch-variant` / `mdi:toggle-switch-variant-off`.
     - `automation`: `mdi:robot` when `on`, `mdi:robot-off` when `off`.
   - **State-dependent icons (`icons.py`):** `icon` / `icon_svg` follow Home Assistant's own lookup order, re-evaluated on every state push so the card changes icon when the entity does (e.g. `toggle-switch-variant` ↔ `toggle-switch-variant-off`, outlet `power-plug` ↔ `power-plug-off`): the entity's `icon` attribute (fixed, including a registry override) → the platform's `icons.json` (`entity.<domain>.<translation_key>`, per state) → the domain's `entity_component.<device_class>` → `entity_component._`. Any `mdi:` name resolves to its path from the installed `hass_frontend` (the whole MDI set), so no icon is listed by hand. This applies to every domain, not just switches.
   - **Frontend-only defaults (`mdi.py`):** `input_select`, `input_number`, `input_text`, `zone` and `sun` have no entry in Home Assistant's icon files (the frontend keeps their defaults in its minified code, which cannot be read reliably), so `default_icon_for_entity` holds just those, plus `mdi:bookmark` for an unknown domain. It is not a table of icons per device class or state.
   - **Device before the first push:** `mixpad_webd` keeps the entity catalog in memory only, so after a reboot with Home Assistant down a card has no entity and no `icon_svg`. It draws a Material default chosen from the domain of the slot's entity id (`SwitchCard`: `switchFallbackIcon`; the generic card: `TileSlotPage.fallbackSensorIcon`), and Home Assistant's icon replaces it on the first push. Cards draw Home Assistant's icon (`icon_svg`) with their own Material icon as the default: light, switch, fan, humidifier, valve, water heater, air quality, camera, lock, cover, alarm, vacuum, lawn mower, calendar, to-do (its all-done tick stays ours), person (the picture still comes first) and the generic card. Climate, weather and media player keep icons of their own (animated, or tied to what they show). A card needs no icon from Home Assistant to render, and an empty or malformed path falls back the same way.
2. **Capability serialization (`widget_sync.py`):**
   - Emit `capabilities` per the table above for `switch.*`, `input_boolean.*`, and `automation.*`.
   - For `automation.*`, keep the existing scalar `last_triggered` attribute (already preserved by `_clean_attributes`).
3. **Service allowlist (`widget_sync.py`):**
   - `switch`: allow `{"turn_on", "turn_off", "toggle"}` with empty `data`.
   - `input_boolean`: allow `{"turn_on", "turn_off", "toggle"}` with empty `data`.
   - `automation`: allow `{"turn_on", "turn_off", "toggle", "trigger"}`. For `automation.trigger`, allow only optional `skip_condition: bool` (default `false` so automation conditions are respected unless explicitly bypassed).

### 2.2 Go Daemons (`src/go/mixpad/`)

- **Action transport:** Reuses the generic `ha_action` relay with no daemon changes.
- **Colour catalogue (`internal/colourcat/colourcat.go`):**
  - `"switch"` and `"input_boolean"` are already registered (`States: on, off`).
  - Add `"automation"` (`States: on, off`).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Swipe-safe toggle & long-press popup (`lib/widgets/switch_widget.dart`, `lib/widgets/tile_slot_view.dart`):**
   - `switch.*`, `input_boolean.*`, and `automation.*` keep/share the active `isSwitchCard` visual treatment (prominent icon, active state coloring, and `Icons.tune` corner badge when interactive).
   - Wrap interactive cards (when `!isUnlisted`, entity is available, and `capabilities.contains('toggle')`) in `GestureDetector(behavior: HitTestBehavior.opaque, onTap: ..., onLongPress: ...)`—never `onPointerDown`, so horizontal `PageView` swipes always win the gesture arena.
   - **Single tap (`onTap`)** dispatches `UiIpcService.instance.sendHaAction(ent.entityId, domain, 'toggle')` without mutating entity state optimistically; taps are ignored while `state` is `unavailable` or `unknown`.
   - **Long press (`onLongPress`)** opens the reusable `SwitchDetailsPopup` (`12 s` inactivity auto-close, swipe-up / close button).
2. **`SwitchDetailsPopup` (`lib/widgets/switch_widget.dart`):**
   - Reusable 1-page popup for `switch`, `input_boolean`, `automation`, and any future binary toggle domain.
   - Displays entity title, live state (`On` / `Off` or `Enabled` / `Disabled`), relative `last_triggered` timestamp when present, and a Home Assistant-style vertical capsule toggle switch (accent-tinted track + top thumb when `on`; dark track + bottom gray thumb when `off`, reusing the target entity's `iconSvg` or fallback icon inside the thumb).
   - Tapping the top/bottom half or dragging vertically dispatches `turn_on` / `turn_off`.
   - When `capabilities.contains('trigger')` (e.g. `automation`), renders a **Run now** button (`automation.trigger`, `{"skip_condition": false}`) below the switch.
3. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add keys for `automation.run_now`, `automation.enabled`, `automation.disabled`, `automation.last_triggered`, `automation.never_run`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying `capabilities` emission for `switch`, `input_boolean`, and `automation`; allowlist enforcement; `automation.trigger` rejecting arbitrary extra keys.
- **Go (`scripts/test.sh go`):** Unit tests verifying `colourcat.Lookup("automation")`.
- **Flutter (`scripts/test.sh flutter`):** Widget tests verifying tap-to-toggle dispatch for `switch` and `input_boolean`, unavailability guard, swipe rejection, and `automation` popup Run / Enable-Disable actions.
