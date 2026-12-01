# Implementation Plan: Remote `lock` and `alarm_control_panel` Control

> **Global Architecture:** This plan implements [`../ha_entity_control_design.md`](../ha_entity_control_design.md) for security-sensitive entities (`lock` and `alarm_control_panel`). Both require deliberate confirmation / PIN entry on the 170×320 touch screen and strict secret redaction across logs. Reuses the generic `ha_action` / `ha.action_result` relay from [`remote_media_player_control.md`](remote_media_player_control.md).

---

## 1. Capability Sets

### 1.1 `lock` (`LockEntityFeature`)

| HA Source (`LockEntityFeature` / attributes) | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| Base domain (`lock`, `unlock`) | `lock`, `unlock` | Popup Lock button; Hold-to-Unlock (or PIN) button |
| `LockEntityFeature.OPEN` | `open` | Popup Hold-to-Unlatch (`Open`) button |
| `code_format` attribute is set (numeric regex) | `code_required` | Compact 3×4 numeric PIN pad before `unlock`/`open`/`lock` |

*(If a lock's `code_format` requires non-numeric text, emit `code_text_unsupported` instead of `code_required` and disable unlock on the 170×320 panel with a clear message.)*

### 1.2 `alarm_control_panel` (`AlarmControlPanelEntityFeature`)

`alarm_control_panel` is **keypad-free** on the 170×320 screen (a 3×4 digit keypad would squeeze 46×38 px keys onto 154 px of width, below the 44–48 px touch target rule in [`../ui_design_guidelines.md`](../ui_design_guidelines.md)):

| HA `AlarmControlPanelEntityFeature` / attribute | Normalized Capability | UI Surface |
| :--- | :--- | :--- |
| Base domain (`alarm_disarm`) when `code_format` is unset | `disarm` | Popup Hold-to-Disarm button (800 ms hold progress fill) |
| `ARM_HOME` (when `code_format` is unset or `code_arm_required == false`) | `arm_home` | Popup Arm Home button |
| `ARM_AWAY` (when `code_format` is unset or `code_arm_required == false`) | `arm_away` | Popup Arm Away button |
| `ARM_NIGHT` (when `code_format` is unset or `code_arm_required == false`) | `arm_night` | Popup Arm Night button |
| `ARM_VACATION` (when `code_format` is unset or `code_arm_required == false`) | `arm_vacation` | Popup Arm Vacation button |
| `ARM_CUSTOM_BYPASS` (when `code_format` is unset or `code_arm_required == false`) | `arm_custom_bypass` | Popup Arm Custom Bypass button |
| `TRIGGER` | `trigger` | Popup **Hold to Trigger** button on page 2 (800 ms hold progress fill) |

*(If `code_format` is set and `code_arm_required == true`, no control capabilities are emitted and the entity stays read-only. If `code_format` is set and `code_arm_required == false`, arming works without a code while the armed popup shows a "Disarm requires code" notice.)*

---

## 2. Security & Redaction Requirements

1. **Zero-persistence & log redaction:**
   - PIN codes (`data.code`) live strictly in transient widget memory while the keypad is open and are cleared immediately upon submit, cancel, or popup timeout (12 s).
   - `mixpad_uid`, `mixpad_webd`, and `openmixpad` **must redact `data.code`** (e.g., `"code": "***"`) in any debug/error log lines. Never persist `ha_action` payloads to flash.
2. **Transport security:**
   - PIN codes travel only over local loopback (`/tmp/mixpad_ui.sock` → System D-Bus → `mixpad_webd`) and the cert-pinned TLS `WSS /api/ws` link ([`../secure_communication.md`](../secure_communication.md)).
3. **No accidental 1-tap security actuation:**
   - Neither `LockCard` nor `AlarmCard` ever executes an action on card tap; tapping only opens the popup.
   - Unlocking / unlatching a code-free lock requires a deliberate **hold-to-confirm** (800 ms progress fill) or 2-step confirm button inside the popup, while **Locking** a lock or **Arming** a code-free alarm can be a crisp single tap inside the popup.
4. **Admin allowlist boundary:**
   - Exposing a lock or alarm for display (`exposed_entities`) is strictly separated from granting control (`controllable_entities`, both defaulting to `[]`; see [`../ha_entity_control_design.md`](../ha_entity_control_design.md) §2). A user can safely display a lock or alarm on a hallway panel as a read-only `"ha_sensor"` tile while withholding it from `controllable_entities`—or include it in both lists to place a read-only overview tile on one page and a PIN-gated `"ha_control"` tile on another.

---

## 3. Layer-by-Layer Changes

### 3.1 Home Assistant Integration (`integrations/home_assistant/`)

1. **Translate `supported_features` → `capabilities` (`widget_sync.py`):**
   - For `lock.*`: emit `["lock", "unlock"]`, plus `"open"` when `LockEntityFeature.OPEN`, plus `"code_required"` / `"code_text_unsupported"` derived from inspecting `attrs.get("code_format")`.
   - For `alarm_control_panel.*` (keypad-free): emit `"disarm"` only when `code_format` is unset/empty; emit supported `AlarmControlPanelEntityFeature` arm modes (`arm_home`, `arm_away`, `arm_night`, `arm_vacation`, `arm_custom_bypass`, omitting `trigger`) when `code_format` is unset or `code_arm_required` is false.
   - Keep `changed_by` scalar attribute on `alarm_control_panel.*` / `lock.*` for popup status info.
2. **Service allowlist (`widget_sync.py`):**
   - `lock`: allow `{"lock", "unlock", "open"}`; permit only optional `code: str` (max 16 chars) in `data`.
   - `alarm_control_panel`: allow `{"alarm_disarm", "alarm_arm_home", "alarm_arm_away", "alarm_arm_night", "alarm_arm_vacation", "alarm_arm_custom_bypass"}` with empty parameter sets (no `code` accepted).

### 3.2 Go Daemons (`src/go/mixpad/`)

- Reuses the generic `ha_action` relay; add a shared log-sanitization helper in `mixpad_uid` and `mixpad_webd` that strips/masks `"code"` before logging any `ha_action` error or debug trace.

### 3.3 Flutter UI (`src/ui/mixpad_flutter_gui/`)

1. **Reusable `PinKeypadWidget` (`lib/widgets/pin_keypad.dart`):**
   - Purpose-built for `170×320` portrait (width ~154 px inside popup margins):
     - Masked dot indicator row (`• • • •`, up to 8 digits) + action label (`Disarm`, `Unlock`) + error line.
     - 3×4 grid (`1`–`9`, `⌫`, `0`, `✓`) with ~46×38 px solid dark key caps (no blur, no `Opacity` widget, flat press highlight via color change).
     - Clears digits immediately on submit, cancel, `dispose()`, or 12 s inactivity timeout.
2. **`LockCard` & `LockDetailsPopup` (`lib/widgets/lock_widget.dart`, `lib/widgets/tile_slot_view.dart`):**
   - Pass `entityListenable` to `LockCard` so the popup reflects live transitions (`locking` → `locked`, `unlocking` → `unlocked`, `jammed`).
   - Popup shows current state, last changed time, and:
     - When `locked`: **Hold to Unlock** button (800 ms hold progress bar, or opens `PinKeypadWidget` if `code_required`).
     - When `unlocked`: **Lock** button (single tap → `lock.lock`, or PIN if `code_required`) + **Hold to Open** unlatch button if `open` capability is present.
     - When `jammed` / `locking` / `unlocking`: shows live status clearly and still allows retry (`Lock` / `Unlock`).
3. **`AlarmCard` & `AlarmControlPopup` (`lib/widgets/alarm_widget.dart`, `lib/widgets/alarm_control.dart`, `lib/widgets/tile_slot_view.dart`):**
   - Pass `entityListenable` and `AlarmControls` to `AlarmCard`.
   - `AlarmControlPopup` uses `ControlPopupShell` (1 page): shows live alarm status (`Disarmed`, `Armed Away`, `Arming`, `Triggered`) and `changed_by` when present:
     - When `disarmed`: `OptionList` of supported Arm buttons (`Arm Home`, `Arm Away`, `Arm Night`, `Arm Vacation`, `Custom Bypass`).
     - When armed / `arming` / `pending` / `triggered` / `disarming`: prominent **Hold to Disarm** button (800 ms hold progress fill) when `disarm` is in `capabilities`, or a `"Disarm requires code"` notice when `disarm` is omitted.
4. **Localisation (`src/i18n/en.json`, `fr.json`):**
   - Add keys for `alarm.arm_home`, `alarm.arm_away`, `alarm.arm_night`, `alarm.arm_vacation`, `alarm.arm_custom_bypass`, `alarm.disarm`, `alarm.hold_to_disarm`, `alarm.disarm_requires_code`, `alarm.changed_by`.

---

## 4. Verification

- **Python (`scripts/test.sh ha`):** Unit tests verifying `LockEntityFeature` & `AlarmControlPanelEntityFeature` → `capabilities`, `code_format` regex classification (numeric vs. text vs. none), `alarm_trigger` exclusion, `code` redaction in logs, and `ha.action_result` error reporting on wrong PIN.
- **Go (`scripts/test.sh go`):** Unit tests confirming `code` is redacted from any `mixpad_uid` / `mixpad_webd` log output for `ha_action`.
- **Flutter (`scripts/test.sh flutter`):** Widget tests in `test/lock_widget_test.dart`, `test/alarm_widget_test.dart`, and `test/pin_keypad_test.dart` covering hold-to-unlock cancellation on early release, PIN entry submit/clear/timeout, wrong-PIN error handling, and `code_text_unsupported` read-only fallback.
