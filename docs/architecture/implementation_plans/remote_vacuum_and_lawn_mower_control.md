# Implementation Plan: Remote `vacuum` and `lawn_mower` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for autonomous robot entities (`vacuum` and `lawn_mower`). Both build on their existing cards and popups (`lib/widgets/vacuum_widget.dart` and `lib/widgets/lawn_mower_widget.dart`) and reuse the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

**Status: implemented.**

---

## 1. Capability Sets

`widget_sync.py` maps the supported-features flags to capabilities for a controllable entity (a flag a Home Assistant release no longer has is skipped).

### 1.1 `vacuum` (`VacuumEntityFeature`)

| Flag | Capability | Popup |
| :--- | :--- | :--- |
| `START` | `start` | The big button (Start, Resume when paused) |
| `PAUSE` | `pause` | The big button while it cleans |
| `STOP` | `stop` | Stop button (and the big button when it cannot pause) |
| `RETURN_HOME` | `return_home` | Dock button |
| `FAN_SPEED` | `fan_speed` | Fan speed choices |
| `LOCATE` | `locate` | Locate button |
| `CLEAN_SPOT` | `clean_spot` | Spot clean button |
| `CLEAN_AREA`, and at least one area mapped to a room | `clean_area` | Areas page |
| `TURN_ON`, `TURN_OFF` | `turn_on`, `turn_off` | Start and Stop for a vacuum that has no `START` / `STOP` |

*(The map and `SEND_COMMAND` are left out: they need more than a 170×320 screen can give. Room cleaning is the Areas page.)*

### 1.2 `lawn_mower` (`LawnMowerEntityFeature`)

| Flag | Capability | Popup |
| :--- | :--- | :--- |
| `START_MOWING` | `start_mowing` | The big button (Mow, Resume when paused) |
| `PAUSE` | `pause` | The big button while it mows |
| `DOCK` | `dock` | Dock button |
| `STOP` | `stop` | Stop button (and the big button when it cannot pause) |

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Capabilities and the fan speed list (`widget_sync.py`):** the tables above; `fan_speed_list` (at most 30 entries of 32 characters) for a controllable vacuum with `fan_speed`; and, for one with `CLEAN_AREA`, the areas it can clean as `cleaning_areas` (`id` and `name`, sorted by name, at most 30) with the `clean_area` capability. Home Assistant keeps the mapping of the vacuum's rooms to areas in the entity registry (`options.vacuum.area_mapping`), not in the state, so the integration reads it there; an area mapped to no room, or that no longer exists, is left out, and a vacuum with none has no capability.
2. **Service allowlist and argument checks:**
   - `vacuum`: `start`, `pause`, `stop`, `return_to_base`, `locate`, `clean_spot`, `turn_on`, `turn_off` (no data); `set_fan_speed` with `fan_speed`, which must be one of the vacuum's `fan_speed_list`; and `clean_area` with `cleaning_area_id`, a non-empty list (at most 30, once each) of areas the vacuum can clean. `send_command`, `clean_segments`, `toggle` and anything else are refused.
   - `lawn_mower`: `start_mowing`, `pause`, `dock`, `stop`, no data. Anything else is refused.

### 2.2 Go Daemons (`src/go/mixpad/`)

- No change: the generic `ha_action` relay carries it, and both domains are already in `colourcat` and `const.py`.

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

The popups follow [`ui_design_guidelines.md`](../ui_design_guidelines.md) and are built from `lib/widgets/popup_controls.dart` (`ControlPopupShell`, `CellList`, `ChoiceCell`, `ButtonRow`, and `BigButton` for the primary action).

1. **Cards (`vacuum_widget.dart`, `lawn_mower_widget.dart`):** **a tap opens the popup and never starts anything**: a robot that sets off when the glass is brushed is a nuisance. The corner badge becomes `tune` when it is controllable. A controllable mower card opens its popup on a tap even with no details to show; a read-only one is as before.
2. **Vacuum popup (`lib/widgets/vacuum_control.dart`):**
   - **Page 1:** the state (and the `error` or `status` text under it) and **one big button that follows the state**: Pause while it cleans (Stop when it cannot pause), Start otherwise, Resume when it is paused. Under it Dock (nothing to do while it is docked or already returning, so it is dimmed) and Stop (dimmed while docked; not drawn when it is the big button). Everything is dimmed while the vacuum is unavailable.
   - **Areas page (only when the vacuum has `clean_area` and at least one mapped area):** a vertical list that scrolls, one button per area, ticked or not (a clear fill and outline), and a **Clean** button pinned under it. The button is dimmed and reads `Select areas` until one is ticked, then `Clean Kitchen` for one area and `Clean multiple areas` for several, wrapping onto a second line if it is long. Pressing it sends the ticked areas in the list's order with `vacuum.clean_area` and clears the ticks. The ticks live only in the popup.
   - **Fan speed page:** the fan speeds, a vertical list that scrolls (the current one lit), as many as the vacuum has, **highest first** (Max, High, Medium, Min).
   - **Tools page:** Locate and Spot clean, only when the vacuum has them.
   - **Last page:** the details a vacuum reports (area, time, room, filter), only when it reports some.
3. **Lawn mower popup (`lib/widgets/lawn_mower_control.dart`):** page 1 is the state (and its `error` text) and the one big button (Pause while it mows, Mow otherwise, Resume when paused), with Dock and Stop under it; page 2 is the details (zone, area, time, next start, status, error), only when it reports some.
4. **Localisation (`src/i18n/en.json`, `fr.json`):** `vacuum.start`, `vacuum.resume`, `vacuum.pause`, `vacuum.stop`, `vacuum.dock`, `vacuum.locate`, `vacuum.spot`, `vacuum.tools`, `vacuum.details`, `vacuum.areas`, `vacuum.select_areas`, `vacuum.clean_named`, `vacuum.clean_multiple`, `lawn_mower.start`, `lawn_mower.resume`, `lawn_mower.pause`, `lawn_mower.stop`, `lawn_mower.dock`, `lawn_mower.details`.

**Fan speed localization (done 2026-12-08):** `StateWords.attribute_words_for` sends `fan_speed_labels` from Home Assistant's language pack (entity translation then domain fallback), and `vacuumFanSpeedLabel(raw, attrs)` uses it with title-case fallback when HA has no translation. **Not done:** the read-only vacuum and mower popups scroll their details' text but do not yet follow the popup swipe rules (see the guidelines' status).

---

## 3. Verification

- **Python (`scripts/test.sh ha`, `tests/test_vacuum_lawn_mower_control.py`):** capabilities per flag, the fan speed list needing its flag and a controllable entity and being bounded, each allowed service called with the right data, a fan speed the vacuum does not list refused, other services refused, a non-controllable entity refused.
- **Flutter (`scripts/test.sh dart`, `test/vacuum_lawn_mower_control_test.dart`, and both popups in `test/popup_swipe_test.dart`):** what each control sends and the `turn_on` / `turn_off` fallbacks; a tap that never starts; the big button and the secondary buttons for each state; an error line; the fan speeds, Locate and Spot on one page or on two; the details page only when there are details; unavailable; every page of every variant without overflow; and the shared swipe checks.
