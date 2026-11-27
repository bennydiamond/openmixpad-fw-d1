# Implementation Plan: Remote Value & Helper Entities (`number`, `select`, `date`, `time`, `datetime`, `input_*`)

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for Home Assistant's scalar value and helper domains:
> - **Numeric:** `number`, `input_number`
> - **Option pickers:** `select`, `input_select`
> - **Date & Time:** `date`, `time`, `datetime`, `input_datetime`
> - **Text (`text`, `input_text`):** Explicitly kept **read-only** on the 170×320 panel (rationale below).
>
> All actionable domains here currently render on the generic Sensor card (`lib/widgets/tile_slot_view.dart`) and reuse the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. Domain Capability Sets

None of these domains use `supported_features` bitmasks; capabilities are derived directly from domain and metadata attributes:

| HA Domain(s) | Normalized Capabilities | Required Metadata | HA Service | UI Surface |
| :--- | :--- | :--- | :--- | :--- |
| `number`, `input_number` | `["set_value"]` | `min`, `max`, `step`, `mode` (`slider` \| `box`) | `<domain>.set_value` | Tap opens numeric stepper / slider popup |
| `select`, `input_select` | `["select_option"]` | `options` (list of strings) | `<domain>.select_option` | Tap opens paginated option picker popup |
| `date` | `["set_date"]` | — | `date.set_value` | Tap opens `YYYY-MM-DD` column stepper popup |
| `time` | `["set_time"]` | — | `time.set_value` | Tap opens `HH:MM` (24h) column stepper popup |
| `datetime` | `["set_date", "set_time"]` | — | `datetime.set_value` | Tap opens 2-page Date + Time stepper popup |
| `input_datetime` | `["set_date"]` and/or `["set_time"]` | `has_date`, `has_time` | `input_datetime.set_datetime` | Tap opens Date, Time, or 2-page Date+Time stepper popup |
| `text`, `input_text` | `[]` *(read-only)* | — | *(none)* | Remains read-only (including existing hold-to-reveal for `mode == "password"`) |

### Why `text` / `input_text` Stay Read-Only

Typing arbitrary strings on a 170×320 portrait touch screen is unusable without a cramped virtual keyboard that violates our non-scrolling, large-touch-target UI ergonomics. `text` and `input_text` therefore remain display-only (with existing hold-to-reveal for `password` mode). If preset text selection is desired, Home Assistant's `input_select` is the right entity type.

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Capabilities & bounded `options` forwarding (`widget_sync.py`):**
   - Emit `capabilities` per the table above (`input_datetime` checks `attrs.get("has_date")` and `attrs.get("has_time")`).
   - For `select.*` and `input_select.*`, selectively forward `options` (capped at 32 strings, each ≤ 48 chars) that `_clean_attributes` currently strips, plus localized option labels via `StateWords` when available.
   - Existing scalar attributes (`min`, `max`, `step`, `mode`, `has_date`, `has_time`) are already preserved by `_clean_attributes`.
2. **Service allowlist (`__init__.py`):**
   - `number` / `input_number`: allow `{"set_value"}`; validate `value` as numeric within `[min, max]` when reported.
   - `select` / `input_select`: allow `{"select_option"}`; validate `option` is in the entity's current `options` list.
   - `date`: allow `{"set_value"}`; validate `date` matches `YYYY-MM-DD`.
   - `time`: allow `{"set_value"}`; validate `time` matches `HH:MM:SS` (or `HH:MM`).
   - `datetime`: allow `{"set_value"}`; validate `datetime` as ISO-8601 local/UTC datetime string (converted using HA's configured timezone if naive).
   - `input_datetime`: allow `{"set_datetime"}`; allow only `date` (`YYYY-MM-DD`), `time` (`HH:MM:SS`), or `datetime` matching `has_date` / `has_time`.
   - `text` / `input_text`: no services allowlisted.

### 2.2 Go Daemons (`src/go/mixpad/`)

- Reuses the generic `ha_action` relay with no daemon changes (all of these domains are already in `const.py` and `colourcat.go`).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Tap-to-popup wiring on Sensor card (`lib/widgets/tile_slot_view.dart`):**
   - When `_buildSensorCard` renders a `number`, `input_number`, `select`, `input_select`, `date`, `time`, `datetime`, or `input_datetime` entity with `!isUnlisted`, available state, and non-empty `capabilities`, wrap the card in `GestureDetector(onTap: ...)` opening the corresponding lightweight control popup (all auto-close after 12 s without touch, swipe up or close button to dismiss).
2. **`NumberControlPopup` (`lib/widgets/value_control_popups.dart`):**
   - Displays title, large formatted current value + unit, and `min–max` bounds.
   - If `mode == 'slider'` and `(max - min) / step >= 5`: renders a vertical fader (`VerticalDimmerSlider`-style, snapping to `step`) with fine `-` / `+` buttons; commits `<domain>.set_value` on release (or debounced 500 ms on button taps).
   - Otherwise (`mode == 'box'` or narrow range): renders large hold-to-repeat `-` / `+` buttons stepping by `step` (default `1`), debounced 500 ms before committing.
3. **`SelectControlPopup` (`lib/widgets/value_control_popups.dart`):**
   - Paginated list of `options` (up to 5 options per `PageView` page, never scrolling, active option highlighted with checkmark and accent border).
   - Tapping an option dispatches `<domain>.select_option` and closes or highlights immediately once state echoes.
4. **`DateTimeControlPopup` (`lib/widgets/value_control_popups.dart`):**
   - **Time page** (for `time`, `datetime`, `input_datetime` with `has_time`): two large hold-to-repeat columns (`HH` 00–23 and `MM` 00–59, stepping 5 min on hold) + **Set** button.
   - **Date page** (for `date`, `datetime`, `input_datetime` with `has_date`): compact `YYYY` / `MM` / `DD` `+/-` rows (clamping day to month length including leap years) + **Set** button.
   - Explicit **Set** button avoids sending half-edited intermediate dates/times to Home Assistant automations.
5. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add keys for `control.set`, `control.cancel`, `datetime.date`, `datetime.time`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying `capabilities` for each value/helper domain, `options` list capping, `min`/`max` validation on `set_value`, `option` membership validation, date/time format validation, and rejection of `text`/`input_text` actions.
- **Flutter (`scripts/test.sh flutter`):** Widget tests in `test/value_control_popups_test.dart` covering `number` slider vs. stepper mode + step snapping, `select` multi-page option list (> 5 options), `date`/`time`/`input_datetime` rollovers (Feb 28/29, 23:59 → 00:00) and explicit Set dispatch, and ensuring `text`/`input_text` stay read-only.
