# Implementation Plan: Remote `siren`, `remote`, and `update` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for the three specialized actionable domains already exposed in `const.py` and displayed via the generic Sensor card: `siren`, `remote` (e.g., Harmony / Apple TV / IR hubs), and `update` (firmware / HA add-on updates). All three reuse the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. Capability Sets

### 1.1 `siren` (`SirenEntityFeature`)

| HA `SirenEntityFeature` | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| `TURN_ON` | `turn_on` | Popup Hold-to-Sound button (guarded to prevent accidental activation) |
| `TURN_OFF` | `turn_off` | Popup prominent single-tap **Silence** button when `on` |
| `TONES` | `tones` | Popup Tone selector (`available_tones`) |
| `VOLUME_SET` | `volume_set` | Popup Volume `+/-` control (`0..100%`) |
| `DURATION` | `duration` | Optional duration preset chips (`5s`, `15s`, `30s`, `60s`) |

### 1.2 `remote` (`RemoteEntityFeature`)

| HA Source (`RemoteEntityFeature` / base domain) | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| Base domain (`turn_on`, `turn_off`, `toggle`) | `on_off` | Popup Power On / Off button (and card long-press toggle) |
| `RemoteEntityFeature.ACTIVITY` + non-empty `activity_list` | `activity` | Popup Activity picker list (`Watch TV`, `Play PS5`, `PowerOff`, ...) |

*(Intentionally omitted: `remote.send_command`, `remote.learn_command`, and `remote.delete_command`. Home Assistant `remote` entities do not advertise a standard discoverable list of button commands, so free-form command sending is impractical on a generic wall widget.)*

### 1.3 `update` (`UpdateEntityFeature`)

| HA `UpdateEntityFeature` | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| `INSTALL` | `install` | Popup **Install** button (with 2-step confirmation) when update is available (`state == 'on'`) |
| `BACKUP` | `backup` | Optional "Backup first" toggle inside the Install confirmation view |
| Base domain (`skip`, `clear_skipped`) | `skip` | Popup **Skip** button (or **Clear Skipped** if `skipped_version` matches `latest_version`) |

---

## 2. Layer-by-Layer Changes

### 2.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Translate `supported_features` → `capabilities` & forward bounded lists (`widget_sync.py`):**
   - `siren.*`: translate `SirenEntityFeature` into sorted `capabilities`; selectively forward `available_tones` (capped at 16 strings; normalize dict-keyed tones to a sorted list of tone keys) when `tones` is supported.
   - `remote.*`: emit `on_off`, plus `activity` if `RemoteEntityFeature.ACTIVITY` and `activity_list` is non-empty; selectively forward `activity_list` (capped at 16 strings).
   - `update.*`: translate `UpdateEntityFeature` (`install`, `backup`), plus `skip`; keep existing scalar attributes (`installed_version`, `latest_version`, `skipped_version`, `in_progress`, `update_percentage`, `title`).
2. **Service allowlist (`__init__.py`):**
   - `siren`: allow `{"turn_on", "turn_off", "toggle"}`. On `turn_on`, allowlist optional `tone` (validated against `available_tones`), `volume_level` (`0.0..1.0`), and `duration` (`1..300` s).
   - `remote`: allow `{"turn_on", "turn_off", "toggle"}`. On `turn_on`, allow only optional `activity` (validated against `activity_list`). Explicitly reject `send_command`, `learn_command`, and `delete_command`.
   - `update`: allow `{"install", "skip", "clear_skipped"}`. On `install`, allow only optional `backup: bool` (only when `BACKUP` capability is present). Never allow arbitrary `version` strings.

### 2.2 Go Daemons (`src/go/mixpad/`)

- Reuses the generic `ha_action` relay with no daemon changes (`siren`, `remote`, and `update` are already in `const.py` and `colourcat.go`).

### 2.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Tap-to-popup wiring (`lib/widgets/tile_slot_view.dart`):**
   - Wrap interactive `siren.*`, `remote.*`, and `update.*` Sensor cards in `GestureDetector(onTap: ...)` opening their respective compact popups (12 s inactivity auto-close, swipe up or close button to dismiss). Never blind-trigger a siren or install a firmware update on bare card tap.
2. **`SirenControlPopup` (`lib/widgets/siren_remote_update_popups.dart`):**
   - When `state == 'on'` (Sounding): large full-width red/emerald **Silence** button (`siren.turn_off`, single tap, instant).
   - When `state == 'off'` (Silent): optional Tone picker & Volume/Duration presets (if supported), plus a **Hold to Sound** button (800 ms hold progress) calling `siren.turn_on` so nobody accidentally sets off a siren.
3. **`RemoteControlPopup` (`lib/widgets/siren_remote_update_popups.dart`):**
   - Header: Remote name + current activity / On-Off status + Power button (`remote.turn_off` when on, `remote.turn_on` when off).
   - When `activity` is supported: paginated list of `activity_list` items (active `current_activity` highlighted), tapping an item dispatches `remote.turn_on(activity: selected)`.
   - If no activities are supported (`capabilities == {'on_off'}`), card tap may toggle directly or open a simple On/Off popup (long-press toggles directly either way).
4. **`UpdateControlPopup` (`lib/widgets/siren_remote_update_popups.dart`):**
   - Shows `title`, `installed_version → latest_version`, and live progress (`Installing 42%` when `in_progress == true`, disabling buttons while installing).
   - When `state == 'on'` (Update available) and `install` is supported:
     - **Install** button transitions to an in-popup confirmation view (`Install <latest_version>?`, optional `Backup` checkbox if `backup` capability present, **Confirm** / **Cancel**), preventing accidental firmware reboots.
     - Secondary **Skip** button calls `update.skip`.
   - When `state == 'off'` and `skipped_version` is set: **Clear skipped** button calls `update.clear_skipped`.
5. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add keys for `siren.silence`, `siren.hold_to_sound`, `siren.tone`, `remote.activities`, `remote.power`, `update.install`, `update.confirm_install`, `update.backup`, `update.skip`, `update.clear_skipped`.

---

## 3. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying capability translation, `available_tones` / `activity_list` forwarding & validation, `remote.send_command` rejection, `siren` duration/volume bounds, and `update.install` backup flag validation.
- **Flutter (`scripts/test.sh flutter`):** Widget tests in `test/siren_remote_update_popups_test.dart` covering single-tap siren silence vs. hold-to-sound, remote activity selection, update 2-step confirmation + in-progress lock-out, and read-only fallback when `capabilities` is empty.
