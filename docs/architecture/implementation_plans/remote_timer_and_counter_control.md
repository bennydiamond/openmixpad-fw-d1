# Implementation Plan: Remote `timer` and `counter` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for two commonly used Home Assistant helper domains currently missing from `SUPPORTED_EXPOSED_DOMAINS`: `timer` (kitchen/bedtime/laundry countdowns) and `counter` (incremental tally helpers). Both fit naturally on a 170×320 wall panel and reuse the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. Domain Capability Sets

Neither `timer` nor `counter` uses `supported_features` bitmasks; capabilities are deterministic per domain:

| HA Domain | Normalized Capabilities | HA Services | UI Surface |
| :--- | :--- | :--- | :--- |
| `timer` | `["start", "pause", "cancel", "finish", "change"]` | `timer.start`, `timer.pause`, `timer.cancel`, `timer.finish`, `timer.change` | Live countdown `TimerCard` (`1u`/`2u`/`3u`); tap opens Start / Pause / Cancel / `+1m` / `-1m` popup |
| `counter` | `["increment", "decrement", "reset", "set_value"]` | `counter.increment`, `counter.decrement`, `counter.reset`, `counter.set_value` | Sensor-style card; tap opens `-` / `+` / Reset popup (or inline `-` / `+` on `3u`) |

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Allowlist & default icons (`const.py`, `mdi.py`):**
   - Add `"timer"` and `"counter"` to both `SUPPORTED_EXPOSED_DOMAINS` and `SUPPORTED_CONTROLLABLE_DOMAINS` in `const.py`.
   - Add fallback icons in `mdi.py`:
     - `timer`: `mdi:timer-outline` (when `idle`), `mdi:timer-sand` (when `active`), `mdi:timer-pause-outline` (when `paused`).
     - `counter`: `mdi:counter`.
2. **Capability & attribute serialization (`widget_sync.py`):**
   - Emit `capabilities` per the table above for `timer.*` and `counter.*`.
   - Preserve existing scalar attributes already kept by `_clean_attributes`:
     - `timer`: `duration` (`HH:MM:SS`), `remaining` (`HH:MM:SS`), `finishes_at` (ISO-8601 UTC timestamp when `active`).
     - `counter`: `initial`, `step`, `minimum`, `maximum`.
   - **No periodic polling needed for `timer`:** Just like `media_player` elapsed progress, Home Assistant sends `finishes_at` once when a timer starts or changes, and the Flutter UI ticks the remaining countdown locally once per second while visible.
3. **Service allowlist (`__init__.py`):**
   - `timer`: allow `{"start", "pause", "cancel", "finish", "change"}`.
     - For `start` / `change`, allow only optional `duration` (validated as `HH:MM:SS`, `+/-HH:MM:SS`, or integer seconds within `-86400..86400`).
   - `counter`: allow `{"increment", "decrement", "reset", "set_value"}`.
     - For `set_value`, validate `value` as integer within `[minimum, maximum]` when present.

### 2.2 Go Daemons (`src/go/mixpad/`)

- **Action transport:** Reuses the generic `ha_action` relay with no daemon changes.
- **Colour catalogue (`internal/colourcat/colourcat.go`):**
  - Register `"timer"` (`States: active, paused, idle`, `NoTint: true`).
  - Register `"counter"` (`Bands: true`, numeric state).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Routing & model (`lib/models/layout_config.dart`, `lib/widgets/tile_slot_view.dart`):**
   - Add `SlotConfig.isTimer => widgetType == 'timer' || entityId.startsWith('timer.')` and register `slot.isTimer` in `_hasOwnCard`.
   - Route `slot.isTimer` to `TimerCard` (`lib/widgets/timer_widget.dart`).
   - Render `counter.*` on the generic Sensor card (with `minimum`/`maximum` range hint on `2u`/`3u`) and wire tap to `CounterControlPopup`.
2. **`TimerCard` & `TimerDetailsPopup` (`lib/widgets/timer_widget.dart`):**
   - **Local 1-second tick:** While `state == 'active'` and `finishes_at` parses to a valid `DateTime`, run a lightweight 1 Hz `Timer.periodic` inside `TimerCard` / `TimerDetailsPopup` (isolated inside a `RepaintBoundary` on the countdown text, stopped immediately when `idle`/`paused` or disposed—keeping resting CPU at ~2% per [`flutter_ui_performance_guidelines.md`](../flutter_ui_performance_guidelines.md)).
   - **Card layouts (`1u` / `2u` / `3u`):**
     - Shows icon, title, countdown (`MM:SS` or `H:MM:SS` when `active`/`paused`, or configured `duration` / `Idle` when `idle`), and a thin read-only progress bar when `duration > 0` and active/paused.
     - Semantic colors: active emerald/sky, paused amber, idle slate (overridden by custom slot accent or `colourcat` state color).
     - Short tap opens `TimerDetailsPopup`; long-press toggles start/pause (`timer.pause` if `active`, `timer.start` if `idle`/`paused`).
   - **`TimerDetailsPopup`:**
     - Live large countdown readout.
     - State-aware controls:
       - `idle`: **Start** (`timer.start`) + quick duration presets (`+1m`, `+5m`, `+10m`, or configured default duration).
       - `active`: **Pause** (`timer.pause`), **-1m** / **+1m** (`timer.change` with `duration: "-60"` / `"60"`), and **Cancel** (`timer.cancel`).
       - `paused`: **Resume** (`timer.start` with empty `data`), **Cancel** (`timer.cancel`), and **Finish** (`timer.finish`).
     - Auto-closes after 12 s without touch (swipe up or close button to dismiss).
3. **`CounterControlPopup` (`lib/widgets/value_control_popups.dart`):**
   - Large current count readout + bounds (`min–max` if set).
   - Large `-` (`counter.decrement`, disabled at `minimum`) and `+` (`counter.increment`, disabled at `maximum`) buttons, plus a secondary **Reset** button (`counter.reset`, confirming or showing initial value).
4. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add keys for `name.timer`, `timer.start`, `timer.pause`, `timer.resume`, `timer.cancel`, `timer.finish`, `timer.idle`, `counter.reset`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying `timer` and `counter` in `SUPPORTED_EXPOSED_DOMAINS`, `capabilities` emission, `duration` format validation on `timer.start`/`timer.change`, `minimum`/`maximum` validation on `counter.set_value`, and allowlist enforcement.
- **Go (`scripts/test.sh go`):** Unit tests verifying `colourcat.Lookup("timer")` and `colourcat.Lookup("counter")`.
- **Flutter (`scripts/test.sh flutter`):** Widget tests in `test/timer_widget_test.dart` and `test/value_control_popups_test.dart` covering 1 Hz local countdown from `finishes_at`, timer stop on dispose/idle, state-aware Start/Pause/Resume/Cancel/`+/-1m` dispatch, and counter increment/decrement/reset boundary disabling.
