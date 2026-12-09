# Home Assistant Overlaid Notifications & Drawer Priority Design

> **Status:** Design / Planned (tracked in 5 incremental phases in [`docs/TODO.md`](../TODO.md)).
> **Related docs:** [`ui_design_guidelines.md`](ui_design_guidelines.md), [`wifi_recovery_and_provisioning.md`](wifi_recovery_and_provisioning.md#L323-L328), [`web_api_and_ha_integration.md`](web_api_and_ha_integration.md), [`dbus_daemons_and_ipc.md`](dbus_daemons_and_ipc.md).

---

## 1. Goals & Core Constraints

1. **Volatile (RAM-only) lifecycle:** Notifications are **never** written to flash (`/userdata/`, `persistconf`, etc.). A device reboot or daemon restart clears all notifications, and **dissociating** the MixPad from its Home Assistant instance immediately wipes any notifications from that instance.
2. **Every notification lives in the drawer:** Whether or not it opens a foreground popup on arrival, every active notification is queued in the top notification drawer in strict priority order.
3. **Always recoverable:** Any foreground notification popup can be **minimized** back into the drawer regardless of severity. Tapping a notification in the drawer opens (or restores) its popup window.
4. **HA-trackable & automatable:** Notifications support `tag`-based replacement and remote `clear`, report active/critical counts back to Home Assistant, and emit HA events on acknowledge, dismissal, or custom action button tap.
5. **170×320 ergonomics:** Follows [`ui_design_guidelines.md`](ui_design_guidelines.md) — large touch targets (≥ 44–48 px), anti-clutter layout, and swipe-safe scrolling.

---

## 2. Severity & Priority Model

### 2.1 Severity Levels

| Severity | Arrival Popup (`show_popup`) | Acknowledgeable? | Night-Mode Sound Rule |
| :--- | :--- | :--- | :--- |
| **`critical`** | **Always forced** (`true`) | Optional (`acknowledgeable: true \| false`) | **Overrides night mode**; plays at HA-specified `volume` |
| **`normal`** *(default)* | Optional (`show_popup: true \| false`) | Optional (or swipe/button dismiss) | **Follows night mode** (suppressed when LCD is dimmed/off at night) |
| **`silent`** | Optional (`show_popup: true \| false`) | **Never** (`false` enforced) | **Follows night mode** (suppressed when LCD is dimmed/off at night) |

### 2.2 Notification Drawer Layout & Priority Order

The top notification drawer ([`main.dart`](../../src/ui/mixpad_flutter_gui/lib/main.dart)) has two regions:

1. **Immutable Header** — Cannot be moved, hidden, or removed:
   - Drawer title (`Notifications`)
   - Status icons: Home Assistant connection, Wi-Fi signal, and local media mute indicator
   - Close chevron (`keyboard_arrow_up`)
2. **Scrollable Body (strict top-to-bottom priority order):**
   1. **Unacknowledged or non-acknowledgeable `critical` notifications** (newest first) — trump the Command Center so urgent alerts are immediately visible when the drawer opens.
   2. **Command Center group** — always visible at the top of the drawer when freshly pulled, unless trumped by tier (1):
      - `WifiSetupShadeRow` (when `_wifiSetup.page` is active; pinned ahead of Now Playing within Command Center)
      - Local media *Now Playing* button (when local media is `playing` or `paused`)
   3. **Acknowledged `critical` notifications** — lower priority than Command Center, but always above `normal` and `silent`.
   4. **`normal` notifications** (newest first) — always below all `critical` notifications, even acknowledged ones.
   5. **`silent` notifications** (newest first) — always lowest priority.

When no Command Center item is active and no notifications are queued, the drawer shows `No new alerts`.

---

## 3. Popup Window Behaviour

The overlaid popup window is the single interaction surface for acknowledging, dismissing, or choosing actions on a notification.

- **Opening:**
  - Opens automatically on arrival when `show_popup: true` (always forced for `critical`).
  - Opens when the user taps any notification row in the drawer (including minimized popups and actionable `normal`/`silent` notifications that arrived drawer-only).
  - If a transient widget popup (control or sensor) is open when an arrival popup triggers, the notification popup presents above it so alerts are never hidden.
- **Minimizing vs. Dismissing:**
  - Every notification popup has a **Minimize** action (and top/bottom swipe-minimize when `PopupSwipe` is used) that closes the foreground popup while **keeping the notification in the drawer** (unacknowledged if it wasn't acknowledged yet).
  - **Dismissing / Acknowledging:**
    - `normal` / `silent` notifications can be dismissed from the popup (or optionally via swipe if `dismiss_on_swipe` is enabled; `normal` without `acknowledgeable` can also clear on dismiss).
    - `critical` notifications with `acknowledgeable: true` show an explicit **Acknowledge** button: acknowledging moves the notification from tier (1) to tier (3) (below Command Center), stops any repeating chime, and emits an HA event, while keeping it in the drawer until explicitly dismissed/cleared.
    - `critical` notifications with `acknowledgeable: false` (or `require_dismiss: true`) require an explicit **OK / Dismiss** (or action) button to clear.
- **No 12 s auto-close:** Unlike widget control popups, notification popups do **not** auto-close after 12 s of inactivity; they stay open until minimized, dismissed, or expired by `ttl`.

---

## 4. Audio, Night Mode & Screen Wake

- **Bundled sound / chime:** Any notification regardless of severity may carry a sound/chime identifier (played through the existing local media / chime pipeline), with playback mode:
  - `once` (default)
  - `interval` (repeat every N seconds)
  - `pause` (wait N seconds after playback finishes before repeating)
  - Repeating chimes stop immediately when the notification is **acknowledged** or **dismissed** (minimizing does *not* silence an unacknowledged critical alert unless acknowledged/dismissed).
- **Night mode:**
  - `normal` and `silent` notifications suppress audio when night mode is active (LCD dimmed/off at night).
  - `critical` notifications override night mode and play at the explicit `volume` (`0..100%`) specified in the HA action.
- **Screen wake & keep awake:**
  - `wake_screen: true`: turns on / wakes the LCD and restores active backlight on notification arrival.
  - `keep_awake: true`: inhibits display sleep while the notification popup is in the foreground (released as soon as the popup is minimized or dismissed).

---

## 5. Home Assistant Integration & Multi-Device Deep Links

### 5.1 Services & Events (`integrations/home_assistant/`)

- **`openmixpad.notify`** (targeting one or more MixPad devices, or an area):
  - `title`, `message`
  - `severity`: `critical` | `normal` | `silent`
  - `tag`: optional string for in-place replacement of an existing notification
  - `show_popup`: boolean (forced `true` for `critical`)
  - `acknowledgeable`: boolean (`false` forced for `silent`)
  - `ttl`: optional seconds until auto-expiry
  - `wake_screen`: boolean, `keep_awake`: boolean
  - `sound` / `chime`, `sound_mode` (`once` | `interval` | `pause`), `sound_interval`, `volume`
  - `image`: optional image / HA-proxied camera snapshot URL
  - `actions`: optional list of buttons (`{id, title, entity_id?}`)
- **`openmixpad.clear_notification`**: clears by `tag` (or clears all) on target MixPad(s).
- **HA Event (`openmixpad_notification_action`):** Fired back to Home Assistant with `{device_id, tag, action}` whenever the user taps an action button, acknowledges, or dismisses a notification.
- **HA State Reporting:** Expose active/critical notification count (e.g. `sensor` / attribute on the MixPad device) so HA automations know whether a notification is currently displayed or queued.

### 5.2 Multi-Device `entity_id` Deep Links

Home Assistant's `services.yaml` `entity` selector cannot dynamically filter its dropdown by a *different* target MixPad device's allowlist (especially when a single `notify` call targets multiple MixPads). Therefore:

- The HA service schema uses a standard `entity` selector for optional action `entity_id` deep links (e.g., `camera.*`, `media_player.*`).
- At display time, **each MixPad checks its own local `haEntities` allowlist**: if the `entity_id` is exposed on that panel, the popup renders the deep-link button (opening that entity's existing popup/feed); if not exposed on that unit, that button is cleanly omitted.

---

## 6. Daemon Ownership & Transport

1. **HA → `mixpad_webd` → `mixpad_uid`:** Delivered over the existing HA WebSocket link (`ha_notify`, `ha_notify_clear`) to `mixpad_uid`.
2. **Volatile RAM queue in `mixpad_uid`:** `mixpad_uid` owns the in-memory queue (capped, e.g., 20 active notifications, `ttl` sweep), coordinates `wake_screen` / `keep_awake` with display power control and chime playback with `mixpad_webd` / audio, and broadcasts the current queue + foreground trigger to the Flutter UI (`mixpad_gui`) over the existing UI IPC socket.
3. **UI → `mixpad_uid` → `mixpad_webd` → HA:** Flutter sends `notify_ack`, `notify_dismiss`, `notify_minimize`, and `notify_action` over UI IPC; `mixpad_uid` updates the RAM queue, stops chimes / releases `keep_awake`, and relays events + active count back to Home Assistant.

---

## 7. Phased Rollout

Tracked in [`docs/TODO.md`](../TODO.md):
- **Phase 1:** Core volatile RAM queue, `openmixpad.notify`, basic overlaid popup, minimize/reopen, and 5-tier drawer priority order.
- **Phase 2:** Severity rules (`critical` / `normal` / `silent`), `acknowledgeable`, `tag` replace & `clear`, `ttl` + queue cap, HA state reporting, and `openmixpad_notification_action` events.
- **Phase 3:** Custom action buttons + local-allowlist-checked `entity_id` deep links.
- **Phase 4:** Bundled chimes (`once` / `interval` / `pause`), night-mode override & `volume` for `critical`, `wake_screen`, and `keep_awake`.
- **Phase 5:** Rich media (`image` / HA-proxied camera snapshot preview inside the popup).
