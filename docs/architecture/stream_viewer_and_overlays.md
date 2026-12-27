# Stream Viewer, Zoom/Pan, and Camera Entity Overlays

Reference for how live video playback, hardware/source-crop zoom and pan, overlay-aware framing, and bundled Home Assistant entity overlays work end-to-end on the MixPad D1 (`170×320` portrait LCD). For FFmpeg 4.1 HLS proxy constraints, segment delay, and the `go2rtc` / two-way audio roadmap, see [`camera_video_and_two_way_audio.md`](camera_video_and_two_way_audio.md). For the original overlay bundle feature design, see [`camera_overlay_bundles_design.md`](camera_overlay_bundles_design.md).

---

## 1. End-to-End Component Ownership

| Layer | File(s) | Responsibility |
| :--- | :--- | :--- |
| **HA Integration** | [`media_player.py`](https://github.com/bennydiamond/openmixpad-ha/blob/main/custom_components/openmixpad/media_player.py), [`widget_sync.py`](https://github.com/bennydiamond/openmixpad-ha/blob/main/custom_components/openmixpad/widget_sync.py) | Resolves `media-source://camera/...` in `async_play_media` and forwards `media_entity_id` + `media_title`; handles `ha_request_stream` (`camera.async_request_stream`); subscribes to entities referenced in `ui.camera_bundles`. |
| **`mixpad_webd`** | [`camera_stream.go`](../../src/go/mixpad/internal/webd/camera_stream.go), [`hls_proxy.go`](../../src/go/mixpad/internal/webd/hls_proxy.go), [`server.go`](../../src/go/mixpad/internal/webd/server.go) | Relays `ha_request_stream` / `ha.stream`; infers `media_entity_id` via `matchMediaEntityID` when `play_media` omits it; rewrites HA `/api/hls/...` URLs through `localHLSURL` (`127.0.0.1:8080/api/hls/...`) to strip `./` prefixes and gzip for FFmpeg 4.1. |
| **`mixpad_uid`** | [`player.go`](../../src/go/mixpad/internal/media/player.go), [`daemon.go`](../../src/go/mixpad/internal/uid/daemon.go) | Owns playback lifecycle, spawns `mixpad_gui --play-media`, and broadcasts `media_status` (`video_active`, `media_entity_id`, `state`) to Flutter over Unix socket IPC. |
| **Flutter UI** | [`main.dart`](../../src/ui/mixpad_flutter_gui/lib/main.dart), [`camera_widget.dart`](../../src/ui/mixpad_flutter_gui/lib/widgets/camera_widget.dart), [`camera_video_overlay_bar.dart`](../../src/ui/mixpad_flutter_gui/lib/widgets/camera_video_overlay_bar.dart) | Renders the fullscreen `Texture`, "Connecting..." spinner, zoom/close buttons, pan/zoom/swipe gestures, `CameraVideoOverlayBar`, and optional 3u `CameraCard` compact strip (`show_on_3u`). |
| **Flutter Runner (C++)** | [`flutter_window.cc`](../../src/ui/mixpad_flutter_gui/elinux/runner/flutter_window.cc), [`video_shm.h`](../../src/ui/mixpad_flutter_gui/elinux/runner/video_shm.h) | Maps `/tmp/mixpad_video.shm`, registers the external pixel-buffer texture (`MixpadVideo` MethodChannel: `getTextureId`, `setZoom`, `resetVideo`, `getFrames`), and writes UI-owned `zoom_mode`, `pan_x_permille`, and `overlay_bottom_px`. |
| **Media Player (C)** | [`mixpad_media_player.c`](../../src/ui/mixpad_flutter_gui/elinux/runner/mixpad_media_player.c) | Decodes frames via FFmpeg/RKMPP, applies source-crop zoom/pan and overlay-aware vertical framing (`sws_scale`), and double-buffers RGBA frames into `/tmp/mixpad_video.shm`. |

---

## 2. Starting a Stream (Device-Initiated vs HA-Initiated)

### 2.1 Device-Initiated (`CameraCard` tap)
1. Tapping a live `CameraCard` ([`camera_widget.dart`](../../src/ui/mixpad_flutter_gui/lib/widgets/camera_widget.dart)) opens `CameraPopup` (showing a snapshot preview while waiting) and sends `request_camera_stream` (`entity_id`) through `mixpad_uid` → `mixpad_webd` → HA `widget_sync.py`.
2. HA calls `camera.async_request_stream(hass, entity_id, "hls")` and replies with `ha.stream`.
3. `playCameraStream` in [`camera_stream.go`](../../src/go/mixpad/internal/webd/camera_stream.go) rewrites the URL through `localHLSURL` and invokes `executeMediaCommand` with `Action: "play_media"` and `MediaEntityID: id`.
4. `mixpad_uid` sets `video_active = true` and `media_entity_id = id`, causing `main.dart` to open the fullscreen video overlay.
5. **Popup race guard:** `CameraPopup` listens to `videoActiveNotifier`. In `CameraPopup.initState`, if `videoActiveNotifier.value` is already `true` (meaning `video_active` flipped before `CameraPopup` mounted), it immediately schedules `Navigator.of(context).pop()` so the stale snapshot popup does not remain underneath the fullscreen player and intercept the close button.

### 2.2 HA-Initiated (`media_player.play_media`)
1. In [`media_player.py`](https://github.com/bennydiamond/openmixpad-ha/blob/main/custom_components/openmixpad/media_player.py), `async_play_media` extracts `media_entity_id` via `_extract_media_entity_id` from:
   - `extra.media_entity_id` / `extra.entity_id` / `metadata.entity_id`, or
   - `media-source://camera/<id>`, `/api/camera_proxy_stream/camera.<id>`, or `camera.<id>` in `media_id` or the resolved URL.
   If `media_title` is empty, it also populates it from `hass.states.get(media_entity_id).name`.
2. On the device, `executeMediaCommand` in [`server.go`](../../src/go/mixpad/internal/webd/server.go) runs two steps for `play_media`:
   - **Fallback entity matching (`matchMediaEntityID`):** If `MediaEntityID` is empty, it inspects `MediaContentID` for `media-source://camera/...` or `camera.<name>` in the allowlist, or falls back to a case-insensitive exact match of `MediaTitle` against allowlisted `camera.*` / `media_player.*` friendly names (only when unambiguous).
   - **Mandatory HLS proxy rewrite:** If `MediaContentID` resolves onto the HA host (`s.picBase.resolve`) and has prefix `/api/hls/`, `s.localHLSURL` rewrites it to `http://127.0.0.1:8080/api/hls/...` (preserving `?authSig=...`). **Without this, FFmpeg 4.1 hangs/404s** because HA serves gzipped playlists with `./segment/0.m4s` relative paths.

---

## 3. Shared-Memory Double Buffer & Startup Race Prevention

Video frames pass between `mixpad_media_player` and Flutter's GL texture via `/tmp/mixpad_video.shm` (`mixpad_video_shm_t` in [`video_shm.h`](../../src/ui/mixpad_flutter_gui/elinux/runner/video_shm.h)):
- **Dimensions:** `MIXPAD_VIDEO_W = 170`, `MIXPAD_VIDEO_H = 320`, `slots[2][170 * 320 * 4]` (RGBA).
- **Atomic header fields:** `active_slot` (`0` or `1`), `frame_seq`, `playing`, `zoom_mode` (`0` or `1`), `pan_x_permille` (`-1000..1000`), `frames_presented`, and `overlay_bottom_px` (`0`, `72`, or `128`, clamped `0..200`).

### Ownership & Race Avoidance
When a stream starts, `mixpad_uid` notifies `main.dart` (`video_active: true`) at the same time `mixpad_media_player` is spawned:
1. `main.dart` calls `_startVideoFramePoll()`, which invokes `resetVideo` (blanks `slots`, resets `zoom_mode`/`pan_x_permille`/`overlay_bottom_px`/`frames_presented`) and immediately calls `_setVideoZoom(false)` with the current `_videoOverlayBottomPx()`.
2. `mixpad_media_player.c`'s `init_video_shm()` **only** zeroes the entire struct when `g_shm->magic != MIXPAD_VIDEO_MAGIC` (first-ever creation). On subsequent stream starts, it clears only `slots[0..1]`, `playing`, `frames_presented`, and bumps `frame_seq` — leaving `zoom_mode`, `pan_x_permille`, and `overlay_bottom_px` untouched so it cannot race and wipe values Flutter just wrote.
3. `_startVideoFramePoll()` polls `getFrames` every `100 ms`; once `frames > 0`, it cancels the timer, re-applies `_setVideoZoom(_videoZoomed, panX: _videoPanX)` as a belt-and-suspenders guard, and sets `_videoHasFrame = true` (switching from the "Connecting..." spinner to the `Texture`).

---

## 4. Zoom, Pan & Gesture State Machine

### 4.1 Flutter Controls ([`main.dart`](../../src/ui/mixpad_flutter_gui/lib/main.dart))
- **Zoom in/out:**
  - Top-left `video_zoom_btn` toggles `_videoZoomed`.
  - Single tap on the video viewport zooms in (`_applyVideoZoomState(true)`).
  - Double-tap on the zoomed viewport (`_videoUnzoomDoubleTapTimer`, `350 ms` window) zooms out. A `320 ms` `_videoZoomInGuardTimer` (`_videoJustZoomedIn`) after zooming in prevents a fast double-tap from immediately unzooming.
- **Horizontal pan (zoomed only):**
  - `Listener` tracks pointer movement with a `4.0 px` horizontal slop (`totalDx > 4.0 && totalDx > totalDy`) before entering pan mode (`_videoPanMoved = true`, cancelling any pending unzoom tap).
  - Drag delta maps linearly across `90.0 px` full sweep: `_videoPanX = (_videoPanX - dx / 90.0).clamp(-1.0, 1.0)`.
  - Values within `|panX| < 0.06` snap to `0.0` (center deadband).
- **MethodChannel coalescing (`_setVideoZoom`):**
  - `_videoZoomInFlight` / `_videoPendingZoomed` / `_videoPendingPanX` ensure at most one `setZoom` platform call is in flight at a time, coalescing intermediate drag updates to the latest state.
- **Closing & Auto-Home:**
  - Top-right `video_close_btn` (`×`) or upward swipe from the bottom strip (`verticalVelocity < -250`) stops playback (`_blankVideo()` + `sendMediaStop()`), resets `_videoZoomed = false` and `_videoPanX = 0.0`, and clears `_videoActive`.
  - `_resetAutoHomeTimer()` keeps postponing auto-home while `_videoActive` is `true`.

### 4.2 Player Zoom & Pan Math ([`mixpad_media_player.c`](../../src/ui/mixpad_flutter_gui/elinux/runner/mixpad_media_player.c))
- `MIXPAD_VIDEO_ZOOM_FACTOR` is `2.0f`.
- Let `top_safe_y = 44` (reserving `y = 0..43` for the top zoom/close buttons) and `max_video_h = 276` (`320 - 44`).
- Base fit scale: `base_scale = min(170 / src_w, 276 / src_h)`.
- Effective scale: `scale = min(base_scale * (cur_zoom ? 2.0f : 1.0f), 276 / src_h)`.
  - Notice `scale` is capped at `276 / src_h` (full vertical fit within `max_video_h`) so landscape feeds zoom horizontally up to 2× without exceeding the screen's aspect-fit height ceiling.
- Destination width/height (even-aligned): `dst_w = min(170, src_w * scale) & ~1`, `dst_h = min(320, src_h * scale) & ~1`, horizontally centered (`dst_x = (170 - dst_w) / 2 & ~1`).
- Source crop width: `src_crop_w = round(dst_w / scale) & ~1`.
- Horizontal pan (`cur_pan_x` in `-1000..1000`):
  - `max_offset_x = even_src_w - src_crop_w`
  - `src_x = clamp(max_offset_x / 2 + (max_offset_x * cur_pan_x) / 2000, 0, max_offset_x) & ~1`.

---

## 5. Overlay-Aware Vertical Framing (1:2 Crop Rule)

Whenever `cur_zoom` or `cur_overlay_h` (`overlay_bottom_px`) changes, `mixpad_media_player.c` recomputes `dst_y`, `dst_h`, `src_y`, and `src_crop_h` and clears both shm slots (`clear_back_slots = 2`) so no stale border pixels remain:

Let `overlay_top = 320 - cur_overlay_h` (e.g. `248` for 1 button, `192` for 2 buttons):

1. **No overlay (`cur_overlay_h == 0`):**
   - `dst_h` is capped to `276`, centered vertically on the `320 px` screen, clamped below `top_safe_y = 44`.
2. **Overlay active, fits below top buttons (`dst_h <= overlay_top - 44`):**
   - Centered vertically in the unobstructed band `44..overlay_top` (`dst_y = (44 + (overlay_top - 44 - dst_h) / 2) & ~1`). No clipping top or bottom.
3. **Overlay active, taller than `overlay_top - 44` but fits in `0..overlay_top` (`dst_h <= overlay_top`):**
   - Centered vertically in `0..overlay_top` (`dst_y = ((overlay_top - dst_h) / 2) & ~1`). Stream stays completely above the overlay buttons while using the top margin.
4. **Overlay active, zoomed stream exceeds `overlay_top` (`dst_h > overlay_top`):**
   - Let `excess = dst_h - overlay_top`.
   - Top crop is `1/3` of `excess`: `top_crop = (excess / 3) & ~1` (`src_y` advances by `round(top_crop / scale) & ~1`, `src_crop_h = even_src_h - src_y`, `dst_y = 0`, `dst_h -= top_crop`).
   - The remaining **`~2/3` of `excess`** extends underneath the semi-transparent `CameraVideoOverlayBar`, preserving a **1:2** ratio between pixels cropped at the top and pixels tucked under the overlay.

---

## 6. Entities Overlay (`CameraVideoOverlayBar` & 3u Strip)

- **Configuration:** Stored in `mixpad_configd` under `ui.camera_bundles` (keyed by `camera.*` / `media_player.*` entity ID, with `show_on_3u` and up to 2 `slots`: `{entity_id, label}`). Edited in the Web UI under **Camera & Media Overlays**.
- **Height coupling:** `_videoOverlayBottomPx()` in [`main.dart`](../../src/ui/mixpad_flutter_gui/lib/main.dart) counts how many configured slots are currently present in `_haEntities` and reports `0` (none), `72` (1 slot), or `128` (2 slots) to `setZoom`. It is also re-sent if `set_camera_bundles` arrives while `_videoActive` is `true`.
- **Interactive & sensor behavior ([`camera_video_overlay_bar.dart`](../../src/ui/mixpad_flutter_gui/lib/widgets/camera_video_overlay_bar.dart)):**
  - Stacked vertically (up to 2 rows) at the bottom in fullscreen, and rendered as a compact strip at the bottom of 3u `CameraCard` tiles when `show_on_3u` is enabled.
  - **Supported actions:** `light` (`toggle`), `switch`/`input_boolean` (`toggle`), `fan` (`toggle`), `siren` (`toggle`), `cover`/`valve` (`open_cover`/`close_cover` or `open_valve`/`close_valve`), `script`/`button`/`input_button` (`turn_on` / `press`), and `lock` (`lock` on tap when unlocked; **800 ms press-and-hold** with progress fill to `unlock` when locked).
  - **Read-only sensors:** `binary_sensor` and `sensor` render live state/unit without tap dispatch.
  - **Safety/corner cases:** Entities removed from the allowlist are filtered out immediately; `unavailable`/`unknown` entities or `!haConnected` disable button interaction and show muted status.
