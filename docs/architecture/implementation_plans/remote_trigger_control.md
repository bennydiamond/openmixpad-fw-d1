# Implementation Plan: Remote `button`, `input_button`, `scene`, and `script` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for one-shot / triggerable Home Assistant domains (`button`, `input_button`, `scene`, and `script`). All four reuse the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. Domain Capability Sets

These domains represent momentary actions rather than persistent toggle states (except `script`, which stays `on` while a multi-step script is executing):

| HA Domain | Normalized Capabilities | HA Services | UI Surface |
| :--- | :--- | :--- | :--- |
| `button` | `["press"]` | `button.press` | Card tap triggers press; shows last-pressed time |
| `input_button` | `["press"]` | `input_button.press` | Card tap triggers press; shows last-pressed time |
| `scene` | `["activate"]` | `scene.turn_on` | Card tap activates scene; shows last-activated time |
| `script` | `["run", "stop"]` | `script.turn_on`, `script.turn_off` | Card tap runs script (or opens/stops when currently `on`) |

*(Scripts requiring interactive input `fields` are outside the scope of a 170×320 wall panel: invoking `script.turn_on` without `variables` works cleanly for parameterless scripts and scripts with defaults.)*

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Allowlist & default icons (`const.py`, `mdi.py`):**
   - Add `"scene"` and `"script"` to `SUPPORTED_EXPOSED_DOMAINS` (`"button"` and `"input_button"` are already present), and add `"button"`, `"input_button"`, `"scene"`, and `"script"` to `SUPPORTED_CONTROLLABLE_DOMAINS` in `const.py`.
   - Add fallback icons in `mdi.py`:
     - `scene`: `mdi:palette`.
     - `script`: `mdi:script-text-outline` (or `mdi:script-text-play` while `on`).
2. **Capability serialization (`widget_sync.py`):**
   - Emit `capabilities` per the table above for `button.*`, `input_button.*`, `scene.*`, and `script.*`.
   - Keep `last_triggered` scalar attribute on `script.*` (already preserved by `_clean_attributes`).
3. **Service allowlist (`__init__.py`):**
   - `button`: allow `{"press"}` with empty `data`.
   - `input_button`: allow `{"press"}` with empty `data`.
   - `scene`: allow `{"turn_on"}` with optional `transition` (`0..10`) or empty `data`.
   - `script`: allow `{"turn_on", "turn_off"}` with empty `data` (never accept arbitrary `variables` payloads from the wall switch).

### 2.2 Go Daemons (`src/go/mixpad/`)

- **Action transport:** Reuses the generic `ha_action` relay with no daemon changes.
- **Colour catalogue (`internal/colourcat/colourcat.go`):**
  - Add `"script"` (`States: on, off`) so a running script can optionally take a custom state color.
  - `button`, `input_button`, and `scene` have timestamp states, so they continue using the widget's single accent color (no state-colour rules).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Card presentation (`lib/widgets/tile_slot_view.dart`):**
   - `button.*`, `input_button.*`, and `scene.*` already format their timestamp state via `isMoment` + `moment_format.dart` (`Never` when `unknown`, relative time when recent).
   - Add `script.*` presentation in `_presentSensor`:
     - While `state == 'on'`: shows `Running` (localized via `t('script.running')`) with `isActiveAlert: true` (highlighted accent border/backdrop).
     - While `state == 'off'`: shows `Idle` (or `last_triggered` relative time on `2u`/`3u` details).
   - Add subtle visual affordance (e.g., compact pill or button-press border flash) distinguishing actionable trigger tiles from passive read-only `event.*` tiles.
2. **Tap dispatch & feedback (`lib/widgets/tile_slot_view.dart`):**
   - Use `GestureDetector(behavior: HitTestBehavior.opaque, onTap: ...)` for swipe rejection.
   - Include a short debounce (500 ms) to prevent accidental double-triggers from a bouncy finger tap.
   - Dispatch mapping:
     - `button` → `sendHaAction(id, 'button', 'press')`
     - `input_button` → `sendHaAction(id, 'input_button', 'press')`
     - `scene` → `sendHaAction(id, 'scene', 'turn_on')`
     - `script`: when `state == 'off'` → `sendHaAction(id, 'script', 'turn_on')`; when `state == 'on'` → `sendHaAction(id, 'script', 'turn_off')` (stops the running script).
   - **High-impact safety for `button` `device_class == 'restart'`:** Require a 2-step confirmation (tap opens a compact `Restart?` / `Cancel` inline confirm or 1-page popup, or hold-to-confirm) so brushing past a wall switch never reboots a router or server.
   - **Visual confirmation:** On tap, briefly flash the card border/accent for 350 ms using a one-shot `AnimatedContainer` (stops cleanly; no continuous ticker per [`flutter_ui_performance_guidelines.md`](../flutter_ui_performance_guidelines.md)). If `ha.action_result` returns `ok: false`, flash a brief rose border/message (`Failed`).
3. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add keys for `script.running`, `script.idle`, `trigger.confirm_restart`, `trigger.confirm`, `trigger.cancel`, `action.failed`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying `capabilities` for `button`, `input_button`, `scene`, and `script`; allowlist enforcement; rejecting non-empty `variables` on `script.turn_on`.
- **Go (`scripts/test.sh go`):** Unit tests verifying `colourcat.Lookup("script")`.
- **Flutter (`scripts/test.sh flutter`):** Widget tests verifying tap dispatch, 500 ms double-tap debounce, `script` run vs. stop depending on state, confirmation guard on `device_class == 'restart'` buttons, and no action when `unavailable`.
