# Camera & Video Overlay Action Bundles — Design Document

**Status:** Proposed (Design)  
**Related:** [`camera_video_and_two_way_audio.md`](camera_video_and_two_way_audio.md), [`web_api_and_ha_integration.md`](web_api_and_ha_integration.md), [`ui_design_guidelines.md`](ui_design_guidelines.md)

---

## 1. Overview & Motivation

When viewing a live camera feed on the MixPad D1's 240×320 portrait LCD (for example, a front-door or driveway camera), users frequently want immediate access to 1 or 2 related Home Assistant controls or sensors without closing the video, navigating back to a widget page, and tapping another tile:

- **Controls:** Toggle a porch/flood light (`light.*`, `switch.*`), lock/unlock a door (`lock.*`), open/close a garage door (`cover.*`), or trigger a user-defined `button.*` / `script.*` / `scene.*` (for example, a custom HA script that temporarily unlocks a door and re-locks it).
- **Sensors:** Glanceable status pills such as motion, person, or door/window state (`binary_sensor.*`, `sensor.*`).

This document defines how **Camera & Video Overlay Bundles** are configured, stored, matched to both device-initiated and Home Assistant-initiated video feeds, rendered in the **bottom two-fifths of the LCD**, and optionally surfaced on **3u camera widgets**.

---

## 2. User Experience & LCD Layout (240×320)

### 2.1 Fullscreen Video Popup Overlay

During fullscreen video playback (`_videoActive` in `main.dart`):

- **Top three-fifths (~192 px):** Unobstructed video viewport (`Texture(_videoTextureId)`), keeping the existing **Zoom (`2×`)** button at top-left and **Close (`×`)** button at top-right.
- **Bottom two-fifths (~128 px):** Semi-transparent dark overlay bar (`Color(0xC80B0E14)` with subtle top hairline `Colors.white12`) anchored to the bottom of the screen when the playing feed has 1 or 2 valid bundled entities, **stacked vertically** (one button above the other) for full-width labels on the narrow portrait LCD:
  - **1 bundled entity:** Single full-width button (`72 px` bar height).
  - **2 bundled entities:** Two stacked full-width buttons (`128 px` bar height, `6 px` vertical gap).
  - **0 bundled entities (or all filtered/removed):** The bottom-third bar is not rendered; the video uses the full 240×320 frame unchanged.
- **Zoomed (`2×`) mode:** When the user taps Zoom to pan around the image, the bottom-third bar collapses (or hides while zoomed) so it never blocks pan/zoom gestures, returning when zoomed back out.
- **Coexistence with future Two-Way Intercom:** When Push-to-Talk mic streaming ([`camera_video_and_two_way_audio.md`](camera_video_and_two_way_audio.md#L243)) is added later, the PTT control can sit as a compact pill just above or alongside the bottom-third bar without redesigning the bundle layout.

### 2.2 Supported Bundled Entity Behaviors

All bundled entities must come from the MixPad's existing **`ha_entities` allowlist** (reusing the same HA state & action dispatch pipeline):

| Domain | Overlay Behaviour | Safety / Notes |
| :--- | :--- | :--- |
| `light`, `switch`, `input_boolean` | **1-tap toggle** (`turn_on` / `turn_off`), lit accent tint when `on` | Immediate optimistic feedback via HA state push |
| `lock` | **Hold-to-unlock / 1-tap lock** (reusing `HoldConfirmButton` 800 ms pattern) | Prevents accidental door unlocks from a stray tap on the video (temporary-unlock flows should use a user-defined HA `button.*` / `script.*`) |
| `cover`, `valve` | **Cycle / Open / Close** (or `HoldConfirmButton` for garage/gate safety when configured) | Shows transitional state (`opening` / `closing`) |
| `button`, `script`, `scene` | **1-tap trigger** (`press` / `turn_on`) with brief active flash | Stateless trigger |
| `binary_sensor`, `sensor` | **Read-only live status tile** (icon + entity label + localized state/unit) | Updates live while video is open |

### 2.3 Optional 3u Camera Widget Strip

On **3u camera widgets** (`CameraCard` on widget pages), an optional per-bundle toggle (**"Show on 3u widget"**) renders the same 1–2 compact entity chips in the bottom third of the 3u card:
- Tapping a bundled **control** chip dispatches its HA action directly without starting the heavy video stream.
- Tapping the **camera snapshot area** (top two-thirds of the 3u card) opens the camera popup / fullscreen video stream as today.

---

## 3. Configuration, Storage & Web UI

### 3.1 Storage Schema (`mixpad_configd`)

Store overlay bundles in `mixpad_configd` under the `ui` namespace (e.g. `ui.camera_bundles`, persisted in `/userdata/config/` and included in settings backup/restore alongside `ha_link` and `ui`):

```json
{
  "camera.front_door": {
    "show_on_3u": true,
    "slots": [
      {
        "entity_id": "script.front_door_temp_unlock",
        "label": "Temp Unlock"
      },
      {
        "entity_id": "light.porch",
        "label": "Porch"
      }
    ]
  }
}
```

- **Key:** Target `camera.*` (or `media_player.*` video feed) entity ID in the allowlist.
- **`slots`:** Ordered array of **at most 2** entries (`entity_id` and optional `label` override).

### 3.2 Web UI Workflow

Configured exclusively in a dedicated **Camera & Media Overlays** section in the MixPad Web UI (`mixpad_webd` `static/index.html`) — not in Home Assistant's config flow or as an extra step when adding entities to the allowlist:

- Lists all `camera.*` and video-capable `media_player.*` entities currently in the MixPad's `ha_entities` allowlist.
- For each feed, lets the user pick Slot 1 and Slot 2 from dropdowns populated **exclusively from currently allowlisted entities** of supported domains, set an optional custom `label`, and toggle **Show on 3u widget**.

---

## 4. Automatic Feed Identification (Device & HA-Initiated)

For the MixPad to display the right bundle automatically, the Flutter UI needs to know **which** `camera.*` (or `media_player.*`) entity corresponds to the active video stream:

1. **Device-initiated camera tap (`requestCameraStream`):**
   - `camera_stream.go` (`playCameraStream(id, ...)`) already knows the exact `camera.*` `entity_id`.
   - Forward `MediaEntityID: id` in `wsCommand` → `mixpad_uid` `media_status` (`media_entity_id`) → Flutter `main.dart` (`_videoEntityId`).
2. **Home Assistant-initiated `media_player.play_media`:**
   - When HA calls `media_player.play_media` on the MixPad entity (e.g. `media-source://camera/camera.front_door`, `/api/camera_proxy_stream/camera.front_door`, or a camera stream passed from an automation):
     - **Integration (`integrations/home_assistant`):** In `media_player.async_play_media`, if `media_content_id` references a `camera.*` entity (e.g. `media-source://camera/<id>` or `camera.<id>`), attach `media_entity_id` to the `media.control` WebSocket payload.
     - **`mixpad_webd` fallback matching:** If `media_entity_id` is absent, inspect `media_content_id` for `camera.<name>` patterns, or match `media_title` (case-insensitive exact match) against allowlisted `camera.*` / `media_player.*` friendly names when unambiguous.
   - `mixpad_uid` includes `media_entity_id` in its `media_status` broadcast and clears it when playback stops (`!videoActive`).

---

## 5. Corner Cases & Error Handling

| Corner Case | Required Behaviour |
| :--- | :--- |
| **Bundled entity is `unavailable` or `unknown`** | Button is greyed out and non-interactive (`onTap: null`); shows muted `"Unavailable"` status. Sensor pills show `"Unavailable"`. |
| **HA link severed (`!haConnected`)** | All bundled control buttons are greyed out and disabled so nothing dispatches dead actions; the video **Close (`×`)** button remains active. |
| **Bundled target entity removed from allowlist** | Both `webd` and Flutter UI filter `bundle.slots` against live `haEntities` at render time. A removed entity immediately disappears from the overlay (if 1 of 2 remains, it expands to full width). Web UI flags orphaned slots on the next edit/save. |
| **Camera / MediaPlayer removed from allowlist** | `knownCamera(id)` already refuses stream requests for un-allowlisted cameras. Any stored bundle whose key is no longer in `haEntities` is ignored on device and flagged/prunable in the Web UI. |
| **Audio-only `play_media` (music/TTS)** | Non-video `media_player` playback does not open `_videoActive` fullscreen overlay, so no camera bundle is shown. |

---

## 6. Phased Implementation Plan

1. **Phase 1 — Storage, Web UI & Fullscreen Video Overlay (Buttons + Sensors):**
   - `ui.camera_bundles` in `mixpad_configd` + `/api/ha/camera_bundles` (or `/api/config`) in `mixpad_webd`.
   - Web UI bundle editor on the HA allowlist.
   - `media_entity_id` propagation from `camera_stream.go` → `mixpad_uid` → Flutter `main.dart`.
   - Bottom-third overlay widget in fullscreen video with 1–2 allowlisted controls/sensors + `unavailable` / `!haConnected` / allowlist-removal guards.
2. **Phase 2 — Automatic HA-Initiated Feed Matching:**
   - `integrations/home_assistant` `media_player.async_play_media` forwarding `media_entity_id` for `camera.*` / `media-source://camera/...`, plus `webd` URL/title matching fallback.
3. **Phase 3 — 3u Camera Widget Integration:**
   - Optional bottom-third bundle strip on 3u `CameraCard` widgets (`show_on_3u`).
