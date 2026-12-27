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

The one drawer entry that does not come from Home Assistant is the device's own notice of a new release, a `silent`
row that Home Assistant neither clears nor counts: see [`software_updates.md`](software_updates.md).

---

## 2. Severity & Priority Model

### 2.1 Severity Levels

| Severity | Arrival Popup | Night-Mode Sound Rule |
| :--- | :--- | :--- |
| **`critical`** | **Popup** (`true`) | **Overrides night mode**; plays at HA-specified `volume` |
| **`normal`** *(default)* | **Popup** (`true`) | **Follows night mode** (suppressed when LCD is dimmed/off at night) |
| **`background`** | **Drawer-only** (no popup) | **Follows night mode** (suppressed when LCD is dimmed/off at night) |
| **`silent`** | **Drawer-only** (no popup) | **Follows night mode** (suppressed when LCD is dimmed/off at night) |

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
   4. **`normal` / `background` notifications** (newest first) — always below all `critical` notifications, even acknowledged ones.
   5. **`silent` notifications** (newest first) — always lowest priority.

When no Command Center item is active and no notifications are queued, the drawer shows `No new alerts`.

---

## 3. Popup Window Behaviour

The overlaid popup window is the single interaction surface for acknowledging, dismissing, or choosing actions on a notification.

- **Opening & drawer persistence:**
  - Opens automatically on arrival for `critical` and `normal` severities (`background` and `silent` arrive drawer-only).
  - Opens when the user taps any notification row in the drawer (including minimized popups and `background`/`silent` notifications that arrived drawer-only), **keeping the drawer open underneath** so users can review multiple notifications in sequence without re-pulling the drawer after each minimize or dismiss.
  - Dismissing the **last non-silent** notification (leaving zero notifications or only `silent` items) automatically closes the drawer.
  - If a transient widget popup (control or sensor) is open when an arrival popup triggers, the notification popup presents above it so alerts are never hidden.
  - **Popup superseding by priority:** An incoming popup supersedes an existing open popup only if its severity tier is **equal or higher** (`critical` > `normal`/`background` > `silent`); lower-priority arrivals stay queued in the drawer without interrupting the higher-priority popup. Updating an already-open notification in-place by `tag` keeps its popup open with the updated content (even for `background`/`silent`).
- **Minimizing vs. Dismissing:**
  - Every notification popup has a **Minimize** action (and top/bottom swipe-minimize when `PopupSwipe` is used) that closes the foreground popup while **keeping the notification in the drawer** (unacknowledged if it wasn't acknowledged yet).
  - **Dismissing / Acknowledging:**
    - Non-critical, non-actionable notifications (`normal` / `background` / `silent` without action buttons) can be swiped away left or right directly in the drawer, or dismissed from the popup in one tap.
    - **Drawer quick-actions (Phase 3, 1–2 actions max):** On non-critical notifications with 1–2 actions, swiping left-to-right reveals a confirm button for **action 1**, and swiping right-to-left reveals a confirm button for **action 2** (if 2 actions) or **Dismiss** (if 1 action) — Gmail-style — while tapping the row still opens the full popup. Only one drawer row may have a quick-action revealed at a time (swiping another row resets the first), and an idle revealed row auto-resets after 15 s. Notifications with 3+ actions (or `critical` notifications) require opening the popup.
    - `critical` notifications are dismissed from the popup in one tap (closing the popup, removing from the drawer, and emitting a `dismiss` event to HA).
    - **Sticky notifications (`sticky: true`):** Hide **Dismiss** in the popup and disable swipe-to-dismiss in the drawer while Home Assistant is connected; **Minimize** remains available (including on `critical` + `sticky`, keeping it in Tier 1 of the drawer without blocking the screen). Tapping a custom action button on a sticky notification fires `openmixpad_notification_action` and minimizes instead of removing it. Sticky notifications are cleared via `openmixpad.clear_notification`, `ttl` expiry, or replacing the same `tag` with a non-sticky notification (`sticky: false`).
    - **HA link severed (`!haConnected`):** Sticky notifications become dismissable on the device (both popup **Dismiss** and drawer swipe-to-dismiss), and custom action buttons (in the popup and drawer quick-actions) are greyed out and disabled so nothing gets stuck or sends dead actions.
    - **Hold to dismiss (`hold_to_confirm: true`):** Requires an 800 ms press-and-hold on **Dismiss** (with a fill progress bar in the popup and on 1-action drawer quick-dismiss) and disables horizontal swipe-to-dismiss on 0-action drawer rows.
- **No 12 s auto-close:** Unlike widget control popups, notification popups do **not** auto-close after 12 s of inactivity; they stay open until minimized, dismissed, or expired by `ttl`.
- **Accent colour (no severity pill):** The popup header gives full width to the title (no severity tag pill); both the popup and its drawer row are tinted with the notification's `color` (if specified) or the default severity accent (`critical` / `normal` / `silent`).

---

## 4. Audio, Night Mode & Screen Wake

- **Bundled sound / chime:** Any notification regardless of severity may carry a `sound` identifier (`chime`, `doorbell`, `alert`, `alarm`, `ping`, or a local file path / HTTP URL), played once on arrival on the independent ALSA `system` PCM (`-D system` / `System` mixer, so it mixes cleanly without altering `Media` playback). Recurring notifications or repeating chimes are driven by Home Assistant itself (`alert` entities, timers, or automation `repeat` loops using `tag` replacement and `clear_notification`) so nothing can get stuck if the HA link drops.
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
  - `severity`: `critical` | `normal` | `background` | `silent`
  - `tag`: optional string for in-place replacement of an existing notification
  - `color`: optional RGB accent color (`color_rgb` picker in HA, normalized to `#rrggbb`) overriding the default severity accent on the popup and drawer row
  - `ttl`: optional seconds until auto-expiry
  - `wake_screen`: boolean, `keep_awake`: boolean
  - `sound` / `chime`, `volume` (`0..100%`)
  - `sticky`: boolean (cannot be dismissed on device while HA is connected; Minimize-only, cleared via `clear_notification`, `tag` replace, or `ttl`; custom actions emit `openmixpad_notification_action` and minimize. If the HA link is severed, sticky notifications become dismissable and action buttons are greyed out/disabled.)
  - `image`: optional image / HA-proxied camera snapshot URL
  - `actions`: optional list of buttons (`{id, title, entity_id?}`)
- **`openmixpad.clear_notification`**: clears by `tag` (or clears all) on target MixPad(s).
- **HA Event (`openmixpad_notification_action`) & `EventEntity` (`event.<device>_notification`):**
  - Bus event `openmixpad_notification_action` fires with `{device_id, tag, action, severity}` whenever the user taps an action button or dismisses a notification (ideal for matching `tag` + `action` in automations/scripts).
  - Complemented by `event.<device>_notification` (`event_types: ["action", "dismiss"]` with `{tag, action, severity}` attributes) for UI automation triggers, Logbook history, and per-device `wait_for_trigger`.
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
- **Phase 3:** Actionable buttons & entity deep links (3 sub-phases):
  - **3a:** Custom action buttons (`{id, title}`) in the popup firing `openmixpad_notification_action`.
  - **3b:** Gmail-style drawer swipe left/right confirm buttons for non-critical 1–2 action items.
  - **3c:** Optional `entity_id` deep links checked against each MixPad's local `haEntities` allowlist.
- **Phase 4:** Bundled chimes played once on arrival (recurring alerts driven by HA automations/`alert` entities), night-mode override & `volume` for `critical`, `wake_screen`, and `keep_awake`.
- **Phase 5:** Rich media (`image` / HA-proxied camera snapshot preview inside the popup) + French HA service/selector translations.
- **Sticky alerts:** `sticky: true` (Minimize-only while HA is connected, cleared by `clear_notification` / `tag` replace / `ttl`), plus HA-disconnected fallback (sticky becomes dismissable and action buttons are greyed out/disabled).
- **Hold to dismiss:** Optional HA action toggle (`hold_to_confirm`) requiring an 800 ms press-and-hold on **Dismiss** to clear (and disabling casual drawer swipe-to-dismiss).
