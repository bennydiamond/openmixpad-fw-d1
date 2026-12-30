# MixPad D1 Web Console, WebSocket/REST API & Home Assistant Integration Roadmap

This document specifies the production HTTPS/WSS/SSE server (**`mixpad_webd`**) running on the Orvibo MixPad D1 (`:443` HTTPS, `:80` redirect in Station mode, and `127.0.0.1:8080` loopback-only), its complete WebSocket and REST API contract, and the architecture for integrating the device with **Home Assistant**, **Music Assistant**, and **Grafana / Prometheus / Loki**.

For the threat model, TLS certificate pinning, bearer token exchange, port isolation, and password recovery architecture, see [`secure_communication.md`](secure_communication.md).

---

## 1. `mixpad_webd` Architecture & Decoupled Design

The daemon is internally decoupled into two distinct architectural layers:

```
┌────────────────────────────────────────────────────────────────────────┐
│                   Transport Layer (mixpad/internal/webd)               │
│  - HTTP Route Multiplexer & Middleware (Auth, Gzip, Recovery, Limits)  │
│  - RFC 6455 WebSocket Engine (/api/ws) & JSON-RPC Dispatcher           │
│  - Server-Sent Events Engine (/api/events)                             │
│  - Prometheus Text-Format Exporter (/metrics)                          │
│  - Static Asset File Server (embed.FS + /oem/www ETag Caching)         │
└───────────────────────────────────┬────────────────────────────────────┘
                                    │ Calls Go device.Device interface
                                    ▼
┌────────────────────────────────────────────────────────────────────────┐
│              Core Domain & State Engine (mixpad/internal/device)       │
│  - System D-Bus Coordination (Dimmer, Energy, Button, Config daemons)  │
│  - In-Memory State Cache & Button Gesture Aggregator                   │
│  - Hardware Sysfs Telemetry (STK3311-X ALS, TSADC Thermal, BCT3220 LCD)│
│  - Network & Physical Block Storage Poller (wpa_cli, /proc/mounts)     │
│  - Event Pub/Sub Engine (Subscribe() -> <-chan Event, Broadcast())     │
└────────────────────────────────────────────────────────────────────────┘
```

- **Binary**: `/oem/mixpad_webd` (compiled from [`src/go/mixpad/cmd/mixpad_webd`](../../src/go/mixpad/cmd/mixpad_webd/main.go))
- **Core Engine**: [`src/go/mixpad/internal/device`](../../src/go/mixpad/internal/device) defines the protocol-agnostic `Device` interface, handles D-Bus method calls, subscribes to signals, monitors sysfs hardware, and manages event pub/sub.
- **HTTP Transport**: [`src/go/mixpad/internal/webd`](../../src/go/mixpad/internal/webd) handles pure transport concerns (HTTP request decoding, status codes, WebSocket framing, and SSE streaming).
- **Listeners**:
  - `:443` (primary HTTPS/WSS listener using a persistent self-signed ECDSA P-256 cert/key in `/userdata/cfg/tls.{crt,key}`)
  - `:80` (HTTP $\rightarrow$ HTTPS redirect in Wi-Fi Station mode; yielded to `mixpad_portal` during Wi-Fi Recovery SoftAP mode via [`services/wifi_failover.sh`](../../services/wifi_failover.sh))
  - `127.0.0.1:8080` (loopback-only HTTP for local health/IPC probes from `mixpad_updater`, `user_services.sh`, `mixpad_uid`, and `pw_recovery.sh`; not exposed on LAN)
- **Web UI Authentication & 10-Press Recovery**:
  - Optional password-only Web UI login stored as salted PBKDF2-HMAC-SHA256 in `system.web_password_hash` (`/userdata/cfg/system.json`, redacted from `/api/config`). Managed via `GET /api/auth/status` and `POST /api/auth/login|logout|password`.
  - Auth is bypassed in AP mode (`mixpad_portal` / Wi-Fi failover) so the user can set or reset the password in **System & Time**, and so a person joined to the setup hotspot can open the console at `https://10.201.126.1`. AP mode is a live pid in `/tmp/wifi_recovery_ap.pid` (full mode) or `/tmp/wifi_setup_ap.pid` (any setup hotspot).
  - Pressing the physical button **10 times** (`services/power-key.sh`, settled separately from the 7-press AP trigger) invokes `services/pw_recovery.sh`, displaying its built-in image (`mixpad_drm_view show builtin:pw_recovery`) on the LCD and unlocking the Web UI for **3 minutes** via loopback `POST /api/auth/recovery`. Saving a new password or waiting 3 minutes re-locks the Web UI and resumes the normal Flutter LCD UI.
- **Webroot & Asset Serving**:
  - Hybrid static filesystem: serves files from `/oem/www` (`-webroot /oem/www`) first if present on disk, and falls back transparently to the compiled-in `embed.FS` ([`internal/webd/static/index.html`](../../src/go/mixpad/internal/webd/static/index.html)).
  - Supports SHA-256 `ETag` conditional caching (`304 Not Modified`) and transparent `gzip` compression for HTML, JSON, JS, CSS, and text responses.
- **System Bus & Hardware Integration**:
  - Subscribes to System D-Bus signals on `org.mixpad.DimmerCoordinator`, `org.mixpad.Dimmer`, `org.mixpad.Button`, `org.mixpad.Energy`, and `org.mixpad.Config`.
  - Reads hardware sysfs sensors directly:
    - **Sensortek STK3311-X Ambient Light Sensor**: `/sys/class/sensor_class/light_value` (16-bit raw ADC count at Gain $\times 64 \rightarrow 0.100\text{ lx/count}$).
    - **Rockchip PX30/RK3326 TSADC Thermal Zones**: `/sys/class/thermal/thermal_zone0/temp` (`soc_temp_c`) and `thermal_zone1/temp` (`gpu_temp_c`).
    - **Broadchip BCT3220 LCD Backlight**: `/sys/class/backlight/backlight/{brightness,actual_brightness,max_brightness}`.
    - **Realtek RTL8723DS Wi-Fi Telemetry**: `wpa_cli -i wlan0 signal_poll` (true RF dBm, link speed, quality).
  - Structured access and error logging to `LOG_DAEMON` (`mixpad_webd` tag) respecting `syslog.max_severity`.

---

## 2. Bi-Directional WebSocket API (`ws://<host>/api/ws`)

For the Home Assistant integration (`openmixpad-ha`) and the dynamic Web Console, **WebSocket (`/api/ws`)** is the primary transport. A single persistent RFC 6455 connection provides both **zero-latency server push** and **id-correlated RPC commands**.

### 2.1 Server $\rightarrow$ Client Push Frames (`wsOpText`)

Immediately upon connection, the server sends a full `state` message, followed by real-time delta events whenever hardware or configuration state changes (plus a periodic `sensors` frame every 5 seconds and RFC 6455 `Ping` heartbeats every 30 seconds). A connection that sends nothing for **90 seconds** is closed (the web console reconnects); a connection that has said `ha.hello` (the Home Assistant integration, which pings every 5 s) is closed after **20 seconds** of silence, which is how the device notices a Home Assistant that went away without closing its connection:

```json
{
  "type": "state",
  "data": {
    "dimmer": { "...": "..." },
    "button": { "...": "..." },
    "display": { "...": "..." },
    "sensors": { "...": "..." },
    "config": { "...": "..." },
    "system": { "...": "..." },
    "media": { "state": "idle", "volume_level": 0.8, "is_volume_muted": false },
    "ha": { "associated": true, "connected": true, "instance_id": "...", "instance_name": "Home" }
  }
}
```

| Event `type` | Trigger | Example `data` Payload |
| :--- | :--- | :--- |
| **`state`** | Initial WebSocket connect | Complete state dictionary (`device_id`, `device_name`, `dimmer`, `button`, `display`, `sensors`, `energy`, `thermal`, `config`, `system`, and `ha`, the association status of 3, `GET /api/ha`). |
| **`dimmer`** | `org.mixpad.DimmerCoordinator.StateChanged` | `{" state": "ON", "powered": true, "brightness": 75, "brightness_255": 191, "Mode": "dimmer", "Curve": "logarithmic", "VoltageRms": 118.35, "PowerWatts": 42.4, "RawConductionStep": 768, "RelayClosed": true }` |
| **`button`** | `org.mixpad.Button.Action`, once per step of a gesture (below) | `{"last_gesture": "single_click", "last_duration_ms": 118, "press_count": 3, "pressed": false}` |
| **`display`** | `org.mixpad.Config.NamespaceChanged("display")` / `DisplayPowerChanged` / `org.mixpad.UI.CurrentPage` | `{"state": "ON", "brightness": 204, "brightness_pct": 80, "effective_brightness_pct": 80, "asleep": false, "night_active": false, "current_page": 0, "max_brightness": 255, "auto_brightness": true, "night_mode_enabled": false, "night_brightness": 20, "night_screen_off": false, "night_sleep_timeout_sec": 10, "night_wake_on_button": true, "night_start": "22:00", "night_end": "07:00"}` |
| **`sensors`** | Every 5 seconds | Full normalized hardware telemetry (`power_meter`, `ambient_light`, `thermal`, `display`, `button`, `system`). One frame is collected per interval and sent to every connection. Monitoring readings are read less often and repeated in between: `thermal` at most every 10 s, and the Wi-Fi network (`ssid`, empty while not connected) and signal, load, CPU usage, memory and storage fields of `system` every 30 s. |
| **`config`** | `org.mixpad.Config.NamespaceChanged` | `{"namespace": "dimmer", "settings": {"mode": "dimmer", "curve": "logarithmic", ...}}` |
| **`fault`** | `org.mixpad.Dimmer.HardwareFault` | `{"alarm_raw": 1, "alarm_status": "over_current"}` |
| **`energy`** | `org.mixpad.Energy.StateChanged` | The energy accumulator: `{"ActivePowerWatts": 0.95, "EnergyTodayKwh": 0.031, "EnergyTotalKwh": 0.475, "VoltageRMS": 119, ...}`. |
| **`thermal`** | A change made through `POST /api/thermal` (target temperature, manual override, governor) | The thermal status after the change (`soc_temp_c`, `tier`, `throttle_level`, ...); not sent periodically. |
| **`system`** | A change made through `/api/system/time`, or its NTP sync | The system info map (`device_name`, `hostname`, network, time). |
| **`ha`** | The association with Home Assistant, or its connection, changed | `{"associated": true, "connected": false, "instance_id": "...", "instance_name": "Home"}`: what the console's Home Assistant pill shows (grey: not associated, green: associated and connected, red: associated, not connected). |
| **`media`** | Playback state, volume, or mute changed (`mixpad/internal/media`) | `{"state": "playing", "volume_level": 0.65, "is_volume_muted": false, "media_content_id": "...", "media_content_type": "audio/mpeg", "media_title": "..."}`. |
| **`ha_dissociate`** | The user pressed *Remove association* in the console, with Home Assistant connected | `{}`, sent to the integration's connection only: it deletes the device from Home Assistant, which tells the device back (`POST /api/ha/dissociate`). |
| **`ha_request_icon`** | The user pressed *Request icon* in the console, with Home Assistant connected | `{}`, sent to the integration's connection only: the integration re-pushes the light entity's current icon (or clears it if none is set). |
| **`ha_request_stream`** | A camera card was tapped on the LCD (the screen asks `mixpad_uid`, which signals `mixpad_webd`) | `{"entity_id": "camera.door"}`, sent to the integration's connection only, for a camera in the allowlist: the integration asks Home Assistant for the camera's HLS stream and answers with the `ha.stream` command (`entity_id` and `url`, or `entity_id` and `error`). `mixpad_webd` resolves `url` against the Home Assistant host only and plays it in the device's video player (the one behind `/api/media`: hardware decoding, close button, 2x zoom and pan). |

**Button frames.** One physical action is several `button` frames, in this order (captured from a device; `last_duration_ms` is how long the button was down, 0 at `press`):

| Action | Frames |
| :--- | :--- |
| click | `press`, `release`, `single_click` (after the click window, 300 ms by default) |
| double / triple click | (`press`, `release`) twice / three times, then `double_click` / `triple_click` |
| hold | `press`, `hold_start` (at the hold threshold, 400 ms by default), `hold_tick` every `hold_tick_ms` (120 ms), then `release` and `hold_release` together |

Only `single_click`, `double_click`, `triple_click`, `hold_start` and `hold_release` are gestures; the others are steps, and a 2 s hold alone is 16 `hold_tick`s. `pressed` is true from `press` through the hold ticks. `press_count` counts every frame, not presses. The `state` and `sensors` frames repeat the last gesture in `last_gesture`, so a client must act on `button` frames only. Seven presses in quick succession put the device into Wi-Fi recovery mode (see [`wifi_recovery_and_provisioning.md`](wifi_recovery_and_provisioning.md)), whatever the gestures are.

### 2.2 Client $\rightarrow$ Server RPC Commands (`wsOpText`)

Clients send JSON command objects with an optional `id` (echoed back in the `"type": "result"` response):

```json
// 1. Control Dimmer (Home Assistant Light Entity style)
{ "id": 1, "cmd": "dimmer", "state": "ON", "brightness_pct": 75, "mode": "dimmer", "curve": "logarithmic" }
// or Home Assistant's 0..255 scale (`brightness` is the same thing under its older name):
{ "id": 2, "cmd": "dimmer", "state": "ON", "brightness_255": 191 }
// or action style:
{ "id": 3, "cmd": "dimmer", "action": "toggle" }
{ "id": 4, "cmd": "dimmer", "action": "step", "delta": -10 }

// Brightness is one setting with three spellings: `brightness_pct` (0..100), `brightness_255` and
// `brightness` (both 0..255). Send at most one; more than one is rejected. 0 is off, and any other
// value is on at 1% or more. The same applies to `POST /api/dimmer`. Careful: in the dimmer's *state*
// `brightness` is a percentage (75), but in a *command* it is 0..255, so echo `brightness_pct` back.

// 2. Control LCD Display Backlight
{ "id": 5, "cmd": "display", "state": "ON", "brightness_pct": 80, "auto_brightness": true }

// 3. Update or Reset Persistent Config Namespace (/userdata/cfg/<ns>.json)
{ "id": 6, "cmd": "config.set", "namespace": "syslog", "settings": { "enabled": "true", "server": "192.168.1.10", "max_severity": "info" } }
{ "id": 7, "cmd": "config.reset", "namespace": "dimmer" }

// 4. Remote UI Navigation / Touch Injection (org.mixpad.UI)
{ "id": 8, "cmd": "screen", "command": "settings" }
{ "id": 9, "cmd": "ui.set_page", "page": 1 }

// 5. Control Parallel Media Player (ALSA media PCM + Media mixer)
{ "id": 12, "cmd": "media", "action": "volume_set", "volume_level": 0.65 }
{ "id": 13, "cmd": "media", "action": "volume_mute", "is_volume_muted": true }
{ "id": 14, "cmd": "media", "action": "play_media", "media_content_id": "http://.../chime.mp3", "media_content_type": "audio/mpeg" }

// 6. Home Assistant association & entity feed (the integration; they need the connection they arrive on)
{ "id": 20, "cmd": "ha.hello", "instance_id": "<Home Assistant's installation id>", "ha_port": 8123, "ha_ssl": false }  // this connection is Home Assistant; port and TLS flag of its web server (for pictures)
{ "id": 21, "cmd": "ha.associate", "instance_id": "<id>", "instance_name": "Maison" }                  // enrol; refused if another instance has the device
{ "id": 22, "cmd": "ha.status" }

// 7. Query Snapshots / Heartbeat
{ "id": 9, "cmd": "get_state" }
{ "id": 10, "cmd": "get_sensors" }
{ "id": 11, "cmd": "ping" }
```

**RPC Response Format**:
```json
{
  "id": 1,
  "type": "result",
  "ok": true,
  "result": { "state": "ON", "powered": true, "brightness": 75, "brightness_255": 191 }
}
```

---

## 3. HTTP REST & Telemetry Endpoints

| Method & Path | Description |
| :--- | :--- |
| `GET /api/info` (or `/api/device`) | Device discovery manifest (`device_id`, `device_name`, `ha_instance_id`, `ha_instance_name`, `hostname`, `manufacturer`, `model`, `mac_addr`, `ip_addr`, `ssid`, `capabilities`, `endpoints`). Needs the password when one is set, like the rest of the API. |
| `GET /api/sensors` | Normalized SI + raw hardware sensor readings (`power_meter`, `ambient_light`, `thermal`, `display`, `button`, `dimmer`, `mic_hardware_muted`, `system`). |
| `GET /api/state` | Unified state snapshot across all domains (`device_id`, `model`, `sw_version`, `dimmer`, `display`, `button`, `thermal`, `energy`, `sensors`, `config`, `system`). |
| `GET /api/dimmer` | Current dimmer light entity state (`state`, `brightness`, `output_brightness`, `icon`, `icon_source` `"home_assistant"` \| `"builtin"`, ...) + `power_meter` telemetry. |
| `GET /api/dimmer/curves` | Returns the 8 dimming curve transfer tables directly from `pl7211` (single source of truth for the Web Console curve preview). |
| `POST \| PUT /api/dimmer` | Control dimmer via Home Assistant light payload (`{"state":"ON","brightness_pct":75}` or `brightness_255`, 0..255) or action payload. |
| `POST /api/dimmer/action` | Execute dimmer action (`on`, `off`, `toggle`, `brightness`, `step`, `mode`, `curve`, `reset_chip`). |
| `GET /api/media` | Current media player status (`state`, `volume_level`, `is_volume_muted`, `shuffle`, `repeat`, `media_content_id`, `media_content_type`, `media_title`, `media_artist`, `media_album_name`, `media_duration`, `media_position`, `video_active`), owned by `mixpad_uid` (`org.mixpad.UI.GetMediaStatus`) and forwarded by `mixpad_webd`. |
| `POST /api/media` | Control speaker and video playback/volume/mute (`action`: `play_media`, `stop`, `pause`, `resume`, `next_track`, `previous_track`, `shuffle_set`, `repeat_set`, `volume_set`, `volume_mute`, `volume_up`, `volume_down`) forwarded via `org.mixpad.UI.MediaControl` to `mixpad_uid`. Audio and video streams (HLS/RTSP/HTTP) run in `/userdata/flutter_gui/mixpad_gui --play-media` with zero-copy Rockchip VPU hardware decoding (`h264_rkmpp`/`hevc_rkmpp` `AV_PIX_FMT_DRM_PRIME`) and 2D RGA (`c_RkRgaBlit`) scaling into `/tmp/mixpad_video.shm`. |
| `GET /api/display` | Current BCT3220 LCD backlight hardware state + `display.json` settings + live `asleep`/`night_active`/`effective_brightness_pct`. |
| `POST \| PUT /api/display` | Control LCD backlight power (`state`: `"ON"`/`"OFF"`), `brightness` (`0..255` or `brightness_pct`: `0..100`), `auto_brightness`, `night_mode_enabled`, `night_start`, `night_end`, `night_brightness` (`1..100`), `night_screen_off`, `night_sleep_timeout_sec` (`1..3600`), `night_wake_on_button`, `auto_home_enabled`, and `auto_home_timeout_sec` (`1..3600`). |
| `GET /api/button` | Physical wall pushbutton state (`pressed`, `last_gesture`, `last_duration_ms`, `press_count`), gesture timing configuration, and `mic_hardware_muted` privacy latch state. |
| `POST /api/screen` | Send UI navigation command (`"home"`, `"settings"`, `"notifications"`, `"next"`, `"prev"`, `"wake"` to wake from Night Mode sleep via `org.mixpad.Config.WakeDisplay`) or touch click (`{"command": "click", "x": 85, "y": 160}`) to `org.mixpad.UI`. |
| `GET /api/screen/shot` (also `GET /api/screen`, `/api/screen/capture`) | The LCD as it is now, `image/png` 170x320, captured by `ffmpeg -f kmsgrab` (cached 350 ms). **Dropped until the touch UI has its first frame on the LCD**: `503`, `Retry-After: 2`, `{"error": "...", "ui_starting": true}`, and `ffmpeg` is not started. Before that frame the LCD shows the kernel's boot logo, whose framebuffer has no GEM object, and `GETFB` on it panics the Rockchip 4.4 kernel (twice in a row on 2026-11-29: a browser tab polling the capture across a reboot). `mixpad_webd` asks `mixpad_uid` on every request (`org.mixpad.UI.UIReady`, set by the UI's `ui_ready` message, see the [Flutter UI README](../../src/ui/mixpad_flutter_gui/README.md)), so nothing is stored and a restarted daemon is right at once; when `mixpad_uid` cannot be asked, the capture is dropped too. The *Screen* page shows "The LCD UI is starting…" in the LCD's place meanwhile and asks again every 2 s. |
| `POST /api/screen/preview` | Draw a draft widget offscreen, with the same code as a saved widget, without touching the LCD: body `{"slot": {"widget_type": ..., "size": ..., "entity_id": ..., "title": ..., "accent": ..., "layout": ...}}`, checked by the configuration daemon's own widget rules (so it is held to what a saved widget is: 400 with the reason otherwise, 503 when `mixpad_uid` is not there), sent through `org.mixpad.UI.PreviewWidget` as the screen command `preview_widget`, together with the state of the draft's entity (the UI only holds the states of entities that are on a page, so a new widget would otherwise be drawn as "Not in HA allowlist"; nothing is sent for an entity Home Assistant has not reported, or for the local light). The UI draws the widget in a render tree that is never shown and writes a 340x640 PNG (the page area at 2x) to `/tmp/mixpad_preview.png`; the request returns once that file exists (504 after 4 s without one). `GET` returns the picture as `image/png` (404 when there is none), and `DELETE` discards it (`preview_clear`). The old picture is removed before each request, so the one served always answers the latest. Nothing is shown on the LCD and a sleeping display stays asleep. |
| `GET /api/ha` | The Home Assistant association and light icon status: `{"associated", "instance_id", "instance_name", "connected", "light_icon", "light_icon_source"}`. `connected` is true while the integration of the associated instance has a WebSocket open (it said `ha.hello`, and keeps talking). Pushed as `ha` events, and in the first `state` frame. |
| `POST /api/ha/dissociate` | Remove the association. `{"instance_id": "..."}`: Home Assistant says it has removed the device (cleared if it is the associated instance; 409 for another). `{}`: the user, in the web console; with Home Assistant connected it is asked (a `ha_dissociate` push) to delete the device and the call returns once the association is gone (504 if it never confirms). With Home Assistant not connected the removal is disregarded (409 with `needs_confirm`) unless `{"force": true}`, which clears it here. |
| `POST /api/ha/request_icon` | Ask the connected Home Assistant instance (via a `ha_request_icon` push) to re-push the light entity's custom icon (`409` if not associated or not connected). |
| `GET /api/system/time` | Current local time/date/timezone/UTC offset, `ntp_enabled`, `ntp_servers`, `ntpd_running`, `rtc_available`, and available `timezones`. |
| `POST \| PUT /api/system/time` | Update `timezone`, `ntp_enabled`, `ntp_servers` (persisted via `org.mixpad.Config` `system` namespace) or set manual `datetime` / `date` + `time` and sync `/dev/rtc0` in UTC (`hwclock -w -u`). |
| `POST /api/system/time/sync` | Trigger immediate one-shot NTP clock sync (`ntpd -q -n`) and write `/dev/rtc0`. |
| `POST /api/system/reboot` | Commit settings and trigger device reboot (exposed in the Web UI `System & Time` tab reached via the header time pill). |
| `POST /api/system/factory-reset` | `{"keep_wifi": bool}`, `application/json` only. Records a factory reset with the recovery suite, answers `202`, then reboots; the erase runs at the next boot. Owned by [`boot_loop_recovery_and_factory_reset.md`](boot_loop_recovery_and_factory_reset.md) (section 8.1). |
| `GET /api/crash-reports` | The crash reports and the streak of failed boots, from `mixpad_updater crash list --json`. |
| `GET /api/crash-reports/<id>` | One crash report, as a `.txt.gz` attachment. |
| `DELETE /api/crash-reports[/<id>]` | Delete one crash report, or all of them. |
| `GET /api/backup/items` | The settings backup's items and what this device holds of each. Owned by [`settings_backup_and_restore.md`](settings_backup_and_restore.md) (section 5.3), as are the four below. |
| `POST /api/backup` | `{"items": [...]}`, `application/json` only. Writes the pending settings to flash, makes the archive in `/tmp`, answers its name and download path. |
| `GET /api/backup/<name>` | Downloads that archive once, then deletes it (also deleted after 10 minutes). |
| `POST /api/restore/inspect` | The archive as the body (32 MB at most). Keeps it in `/tmp` and answers what it holds, and whether it comes from this device. |
| `POST /api/restore` | `{"items": [...], "reset_first": bool}`, `application/json` only. Stages the inspected archive for the next boot and reboots (`202`). |
| `GET /api/config` | Return all configuration namespaces from `org.mixpad.Config`. |
| `GET /api/config/<ns>` | Return key-value settings for a single namespace (`dimmer`, `coordinator` [`listen_button`, `hold_ramp_enabled`], `button`, `display` [including `media_pause_timeout_sec`, `0..86400` s, default `300`, `0` = off; and `button_popup_enabled`, `button_popup_timeout_sec`, `1..300` s, default `10`], `system`, `network`, `mqtt`, `syslog`). |
| `POST \| PUT /api/config/<ns>` | Validate and persist updates to versioned JSON in `/userdata/cfg/` (e.g. `network.json` triggers `/oem/apply_network.sh` live). |
| `POST /api/config/<ns>/reset` | Restore factory defaults for the namespace's JSON file. |
| `GET /api/bluetooth` | The Bluetooth proxy's state: `mixpad_btd`'s `org.mixpad.Bluetooth` properties (`State`, `Detail`, `RadioOwner`, `HAClients`, `Connections`, `ConnectionSlots`, `AdvertRate`, `Restarts`, `LastError`, ...) and `available` (false when `mixpad_btd` does not answer). Its settings are the `bluetooth` namespace ([`ha_bluetooth_proxy_design.md`](ha_bluetooth_proxy_design.md) §5, §8.1). |
| `GET /api/bluetooth/key` | `{"key": "..."}`, btproxy's API encryption key for adding the proxy in Home Assistant; `Cache-Control: no-store`. 404 before btproxy's first start; 403 on the setup hotspot, whose console asks for no password. |
| `GET /api/wifi/status` | Current Wi-Fi link status (`connected`, `ssid`, `bssid`, `rssi`, `quality_pct`, `speed_mbps`, `freq`, `ip`, `mac`, `wpa_state`), and `default_recovery_ssid` and `default_improv_name`, the names of the recovery hotspot and of the Bluetooth setup while none is set. |
| `GET /api/wifi/scan` | Scan nearby 2.4 GHz SSIDs sorted by RSSI (`?refresh=1` triggers fresh `wpa_cli scan`). |
| `POST /api/wifi/connect` | Connect to Wi-Fi SSID (`{"ssid": "...", "password": "..."}`) via `wpa_cli` / `wpa_supplicant.conf`. |
| `GET /api/logs` | Query parsed syslog entries from `/var/log/messages` (`?limit=150&tag=mixpad_dimmerd&severity=info`). |
| `GET /api/events` | Server-Sent Events (SSE) push stream (`event: state\|dimmer\|button\|display\|sensors\|config\|fault`). |
| `GET /metrics` | Prometheus text exposition endpoint for Grafana Alloy / Prometheus scraping. |
| `GET /healthz` | Lightweight JSON health check (`ok`, `uptime_sec`, `sse_clients`). |

`power_meter.voltage_v` is in volts to 10 mV and `active_power_w` in watts to the milliwatt (both fractional: a bulb dimmed to 4% draws about 0.96 W); `estimated_current_a` is the power divided by the voltage, assuming a power factor of 1. The dimmer samples each every 10 s.

### Example `GET /api/sensors` Response
```json
{
  "ambient_light": {
    "available": true,
    "category": "dim_ambient",
    "illuminance_lux": 37.8,
    "raw_adc": 378,
    "unit": "lx"
  },
  "button": {
    "last_duration_ms": 135,
    "last_gesture": "single_click",
    "last_gesture_epoch_ms": 1794183900000,
    "last_gesture_sec_ago": 14,
    "last_gesture_time": "2026-11-08T20:25:00-05:00",
    "mic_hardware_muted": false,
    "press_count": 5,
    "pressed": false
  },
  "dimmer": {
    "brightness": 75,
    "brightness_255": 191,
    "powered": true,
    "state": "ON"
  },
  "display": {
    "asleep": false,
    "brightness": 204,
    "brightness_pct": 80,
    "effective_brightness_pct": 80,
    "max_brightness": 255,
    "night_active": false,
    "state": "ON"
  },
  "mic_hardware_muted": false,
  "power_meter": {
    "active_power_w": 42.4,
    "alarm_raw": 0,
    "alarm_status": "ok",
    "apparent_power_va": 42.0,
    "conduction_pct": 75.0,
    "conduction_step": 768,
    "dsp_running": true,
    "dsp_version": "2024-03-05:0x2A",
    "energy_today_kwh": 0.142,
    "energy_today_wh": 142.0,
    "energy_total_kwh": 12.450,
    "energy_yesterday_kwh": 0.310,
    "estimated_current_a": 0.358,
    "fault_active": false,
    "power_factor": 1.0,
    "reactive_power_var": 0.0,
    "relay_closed": true,
    "voltage_v": 118.35
  },
  "system": {
    "device_id": "mixpad_d1_001122123456",
    "disk_avail_mb": 169,
    "disk_total_mb": 183,
    "disk_used_mb": 14,
    "disk_used_pct": 7.6,
    "hostname": "mixpad-d1",
    "ip_addr": "192.168.1.231",
    "load_avg_1m": 1.07,
    "load_avg_5m": 1.14,
    "mac_addr": "00:11:22:12:34:56",
    "mem_avail_mb": 408,
    "mem_total_mb": 471,
    "mem_used_pct": 13.3,
    "ssid": "my-wifi-iot",
    "storage": [
      {
        "avail_mb": 169,
        "filesystem": "/dev/rkflash0p13",
        "fstype": "ext4",
        "mount": "/userdata",
        "total_mb": 183,
        "used_mb": 14,
        "used_pct": 7.6
      },
      {
        "avail_mb": 39,
        "filesystem": "/dev/rkflash0p10",
        "fstype": "ext4",
        "mount": "/orb_data",
        "total_mb": 42,
        "used_mb": 3,
        "used_pct": 7.1
      }
    ],
    "uptime_sec": 169462,
    "wifi_link_quality": 98,
    "wifi_link_speed_mbps": 72,
    "wifi_rssi_dbm": -53,
    "wifi_signal_pct": 98
  },
  "thermal": {
    "gpu_temp_c": 49.6,
    "soc_temp_c": 49.6,
    "unit": "°C"
  }
}
```

---

### Language (`locale`)

Documented in full in [`localisation_design.md`](localisation_design.md); the surface is:

- **Setting:** the `locale` configuration namespace (`GET`/`POST /api/config/locale`) holds `language_lcd` and `language_web`, each `auto` (the default: the language of the Home Assistant instance) or a language the device has a table for. Any other value is refused. The two are independent. `ha_link.instance_language` stores the instance's language (written by `mixpad_webd` when `ha.locale` arrives, cleared when the association is removed).
- **`GET /api/locale`** (public, like the page): `instance_language`, `languages` (the tables the device has), and for `lcd` and `web` the `setting` and the `language` in effect.
- **`GET /api/i18n/web/<language>`** (public): the web console's table for a language, English text to translation. English has none (the page is English at its source). `/i18n.js` is the translator; the *System* pill's *Language* card sets both languages.
- **`labels`:** each entity the integration sends carries `labels` (`state`, and `hvac_action` for a climate), Home Assistant's own words in the language of the LCD (the instance's on `auto`). They live in memory only, are never written to flash, and are absent for `unavailable` and `unknown`. `GET /api/ha/entities` shows them.
- **`set_strings`** (UI socket): `mixpad_uid` sends the LCD's language and its table whenever the setting or the instance language changes, and replays it to a UI that connects.

## 4. The Home Assistant Integration (`openmixpad-ha`)

A Home Assistant custom integration that gives the dimmer, its sensors and a subset of its settings to Home Assistant, and keeps a record on the device of which Home Assistant it belongs to. It talks to the device over the WebSocket of section 2 (`ws://<host>:<port>/api/ws`), so the device does not need a Home Assistant token and Home Assistant does not poll. It is built against Home Assistant 2026.10 (the version its tests pin; see `docker/README.md`).

The integration is its own repository, [bennydiamond/openmixpad-ha](https://github.com/bennydiamond/openmixpad-ha), which this one does not include. Its code is under `custom_components/openmixpad` and its tests under `tests` there, with its own scripts and CI; this document stays the owner of how it behaves on the device's side.

### 4.1 Installing and using it

1. Copy the folder `custom_components/openmixpad` (from the integration's repository) into the `custom_components` folder of the Home Assistant configuration, and restart Home Assistant.
2. *Settings, Devices & services, Add integration, OpenMixPad.* Enter the device's **IP address** (there is no discovery yet) and **port** (`443` for HTTPS/WSS). During initial setup, Home Assistant fetches and pins the device's TLS certificate SHA-256 fingerprint (`cert_sha256`, Trust-On-First-Use) so all `https://` and `wss://` traffic is encrypted and protected against LAN sniffing and MITM. If the device has no password, the next screen offers to set one. Two more screens then choose the read-only and the controllable entities (step 4); both can be left empty.
3. The device appears under the name set in its System & Time tab, with its entities, and the Home Assistant pill in the console's header turns green: the device is now associated with this Home Assistant (4.4).
4. **Entity Allowlist (Reconfigure / Configure)**: By default, no Home Assistant entities are exposed to the MixPad. When adding the device, or later with **Reconfigure** or **Configure** on the OpenMixPad integration entry, select the `sensor`, `binary_sensor`, `weather`, `climate`, `lock`, `cover`, `alarm_control_panel`, `vacuum`, `lawn_mower`, `person`, `device_tracker`, `media_player`, `calendar`, `todo`, `fan`, `humidifier`, `water_heater`, `valve`, `air_quality`, `camera`, and `image` entities, and the entities that hold one value (`number`, `select`, `text`, `date`, `time`, `datetime`, `button`, `event` and the `input_boolean`, `input_number`, `input_select`, `input_text`, `input_datetime` and `input_button`, `update`, `siren`, `remote` helpers), and `geo_location` entities, that the device may access; updates are pushed immediately. If a MixPad widget references an entity removed from the allowlist, the widget stays instantiated and clearly indicates it is not in the HA allowlist on both the LCD and Web UI Editor.
   **`person` and `device_tracker` limits**: both use the same card, which shows `Home`, `Away` or the zone name Home Assistant reports, and in the popup how long ago that changed, the tracker that reported it (its friendly name, which the integration looks up because the device only knows allowlisted entities), `gps_accuracy`, and the battery when the entity sends `battery_level` (trackers can; a person does not). The 2u and 3u cards also show how long the state has lasted and the battery (red at 15% or less); the 1u card shows neither, so they are only in its popup. The integration never sends location to the device: `latitude`, `longitude`, `altitude`, `vertical_accuracy`, `course` and `speed` are removed from every entity's attributes before they leave Home Assistant, so there is no map. The picture is not sent as an image: the integration forwards only the `entity_picture` address of an allowlisted person, tracker or media player (the same mechanism carries a media player's album art), and tells the device Home Assistant's port and TLS flag in `ha.hello`. The device fetches the picture itself, from the host its Home Assistant connection comes from and no other (no redirects to other hosts, at most 4 MiB), decodes JPEG or PNG, crops the middle square, scales it to 160x160 and writes a JPEG of about 10 KB to `/tmp/mixpad_pictures/` (a RAM disk). The entity it hands the LCD names that file (`picture_file`), so no image travels through D-Bus or JSON; the file name carries a hash of the content, so a changed picture is a new path and is loaded again. Nothing is kept across a restart, and a picture is fetched again only when its address changes (an uploaded picture gets a new address). When the fetch fails (an HTTPS certificate the device does not trust, an unreachable address, a format other than JPEG or PNG) the card shows an icon, and the device tries again after five minutes.
   **`calendar` limits**: a Home Assistant calendar entity carries one event only, the one in progress or else the next (`message`, `start_time`, `end_time`, `location`, `description`, `all_day`), and nothing when there is none. The card shows one event, chosen as below (usually that event): its title, and when (`Now · until 20:00`, `Today 19:30`, `Tomorrow`, `Wed 09:00`, `All day today`), the location on 2u and 3u, in green while it is on and blue when it is ahead; with no event it says "No upcoming events". The 2u and 3u cards also have a "Next:" line at the bottom (`Next: Dentist · Today 18:00`), the first event still to come after the one shown, and none when there is none. The 1u card has no room for it. The layout is planned against the card's real height: the title, the "when" line and the next line always stay, and when a long title or "when" leaves too little room the location is dropped first, then the calendar's name, then the icon shrinks; as a last resort the content scales down slightly, so nothing ever overflows. To let the popup browse, the integration also asks the calendar for its events (`calendar.get_events`, from 3 days back to 14 days ahead: a shorter window is a cheaper request for Home Assistant) when the device connects, when the calendar's event changes, and every 15 minutes, and sends the last three that have ended and the next eight that have not as `events`, so at most eleven however wide the window is, which is what bounds the size (each with a title up to 80 characters, start, end, all-day flag, location up to 80 and description up to 160). Times are sent as local text without a timezone (`2026-11-21 19:30`, or `2026-11-21` for an all-day date) and the device reads them as its own local time, so the device and Home Assistant must use the same timezone. The popup has one page per event, in time order (within a day the all-day events come first, as in an agenda, and an event that ended this afternoon comes after an all-day event of the same day, which is not over): swipe left and right to move between them. Which event the card shows and the popup opens on: the timed event that is happening now, since it is what matters right now; else an all-day event that covers today; else the next one to come; when everything is over the card shows the entity's own event (or "No upcoming events") and the popup opens on the most recent one. So with an all-day event and a meeting both on, the popup opens on the meeting and the all-day event is one swipe to the left. A past event is dimmed and struck through, marked "Ended" and says how long ago; the current one is marked "Now" and the next ones "Upcoming". Each page shows the title (two lines), the date and time, the location, and as much of the description as fits, and never scrolls. A page indicator (`3 / 11`) shows the position. Swipe up, the close button or 12 seconds without a touch closes the popup. A calendar that cannot list events (the service call fails) still shows its own event, as a single page. The calendar's event list is sent again with every state update the device receives for any widget, so keep the number of calendar widgets small.
   **Value-like domains** (`number`, `select`, `text`, `date`, `time`, `datetime`, `button`, `event`, `update`, `siren`, `remote`, `geo_location` and the `input_*` helpers): there is no widget of their own. They are shown by the Sensor widget, which prints the state with its unit, with these readings: a `number` or `input_number` shows its range as `Range 0–100` (its `min` and `max` are the range it can be set to, not readings); a `select` or `input_select` shows the chosen option as it is; a `text` or `input_text` shows its text, never a length range; when its mode is `password` the card shows `••••••` with `Hold to reveal`, and a long press shows the real value for 10 seconds (a second more for every 8 characters, up to 30, because a long one scrolls), counting down on the card, after which it is hidden again (this is a convenience, not security: the integration sends the real value to the device, anyone at the panel can long-press, and the web console shows the state in clear in its entity list and header badge, so what to expose is the administrator's decision, and a secret that must not be seen should not be in the allowlist; Home Assistant's `password` mode is only a hint for its own forms and does not hide the value anywhere else, see `secure_communication.md` section 4); an `input_boolean` reads `On` or `Off`; a `remote` reads the activity that is running (`current_activity`, for a hub that has activities, such as `Watch TV`; blue with the alert tint), `Off` when its state is `off` or the activity is `PowerOff` (Harmony's off activity), and plain `On` or `Off` for a remote with no activities (an `activity_list` is not forwarded, and nothing can be started or sent from the device); a `geo_location` (an event or object a feed places on the map: a fire, an earthquake, a storm) reads the distance from home, which is its state, with its unit (`14.3 km`; a feed in miles says `mi`), a chip `Level: <alert_level>` when it has one (on every size, the 1u card included), and under it, in the 2u and 3u cards, what exists of: its `category`, `type`, `event_type` or `status` as text (a line that only repeats the entity's name is left out) and `Magnitude <n>`; the feed's `source` is not shown; its `latitude` and `longitude` are never forwarded, like a person's (nothing but the distance and the descriptive fields leaves Home Assistant); the icon is the one the feed sends (a tornado, lightning), else a map marker; a `siren` reads `Sounding` (state `on`, red, with the alert tint) or `Silent` (state `off`, green), because `on` alone does not say what it is doing (its `available_tones` list is not forwarded, and nothing can be started or silenced from the device); an `update` reads `Update available` (state `on`, amber), `Up to date` (state `off`, green) or `Installing 42%` (while `in_progress`, blue, with the percentage when `update_percentage` is known), with `1.93.3 → 1.94.2` under it on the 2u and 3u cards (`Version 1.0.0` when up to date) and the update's `title` on the 3u card; the release summary and link are not shown, because they are long and nothing can be installed from the device. A moment is shown in the system language: how long ago or how far ahead when it is less than a day away (`5 minutes ago`, `in 20 minutes`), otherwise a day and a time (`Yesterday 06:00`, `Wed 18:30`, `Wed Jan 1, 2020 12:00`). This applies to an `event` (with its type under it, `single click`), a `button` and an `input_button` (the time they were last used), any sensor whose device class is `timestamp` (which used to show raw `2026-11-21T19:26:42+00:00`), a `datetime` or `input_datetime`, a `date` and a `time`. The time of day is always 24-hour (`18:30`). On the 2u and 3u cards a moment is split into its parts, each on its own line that scales down to fit and never scrolls: the weekday in full (`Wednesday`) or `Today`/`Tomorrow`/`Yesterday`, the calendar date when that does not place the day (with its year, in the language's order), and the time as the largest figure; within the coming week there is no date line, and a time alone or a phrase like `5 minutes ago` has nothing to split. The 1u card and the other one-line texts (the calendar's and the to-do list's labels) keep everything on one line with the short weekday. **Language:** all of these texts come from one module, `moment_format.dart`, which uses the `moment_dart` package (pinned in `pubspec.yaml`, MIT, no dependencies of its own, about 65 KB in `libapp.so`; it has English, French, German, Spanish, Italian, Portuguese, Polish, Russian, Turkish, Arabic, Japanese, Korean, Chinese and Mongolian). The parts are built from the moment's own weekday, day, month and year, never by cutting a formatted string. A widget never knows a language; `setUiLocale('fr')` changes them all, and a language the package does not have shows English. The UI calls `setUiLocale` when `mixpad_uid` sends `set_strings` (the LCD's language, see section 3, *Language*), so these moments follow the LCD's language. The rest of the card text (labels like `Humidifying`, `Never` or `Hold to reveal`) comes from the central table (`src/i18n/en.json`, `fr.json`) in that language, and a state word is Home Assistant's own (`labels`). A moment with a timezone is converted to the device's local time; one without is read as local time. A `button` or `event` that has never fired (its state is `unknown`) says `Never`. For every sensor-style entity `unavailable` (Home Assistant cannot reach it) reads `Offline`, while `unknown` (it has no value yet: a backup that never ran, nothing scheduled) reads `No value`, and `None` for a timestamp sensor, because that is not the same as offline. The integration gives each of these domains the icon Home Assistant uses for it (for example `mdi:ray-vertex` for a number), or the entity's own. Nothing can be changed from the card.
   **`camera` and `image` limits**: the card shows a snapshot that refreshes while it is on the screen, and tapping a camera plays its live stream in the device's video player.
   - **The snapshot.** The integration sends only the picture's address (`entity_picture`, which carries a token Home Assistant changes every 5 minutes; a camera's own `access_token` attribute is not forwarded, the address already carries it), and `mixpad_webd` fetches it from the Home Assistant host as for the other pictures, but keeps the proportions and the detail (avatars and album art stay a 160 px square). A JPEG whose long side is at most 1280 px (`picturePassMax`, twice the 640 px `pictureFitSize`) is written to `/tmp/mixpad_pictures/` exactly as it came, without decoding or encoding it on the device (re-encoding a camera's frame at the device's quality made it bigger, and each JPEG generation loses a little). A camera whose own frames are bigger than that is asked, through Home Assistant's camera proxy (`width` and `height`), for its frame scaled to fit 640 px: Home Assistant scales it with libjpeg-turbo, by a factor of n/8 that never goes below the size asked for. Only what is still too big, a PNG or a CMYK JPEG is decoded on the device, scaled to 640 px (with the RGA through `mixpad_drm_view`) and encoded again. The LCD decodes each snapshot at its own size, or at the half, quarter or eighth of it that still fills the box (never a size that would need a CPU resize: the GPU scales it), outside Flutter's image cache, and keeps only the one on show (`SnapshotLoader` in `snapshot_image.dart`). A new address means a new fetch, and a snapshot identical to the one on show (same content hash) is not sent to the LCD again. On top of that, `mixpad_webd` fetches a camera's snapshot again every second for a 2u or 3u card and every 2 seconds for a 1u card (`camera_refresh.go`), which reads as slow video without decoding anything. It does this only for the cameras on the page being shown (it follows the screen's current page and the saved layout), only while the display is awake, and not while the video player has the screen; a fetch that is still running is never started twice, a failed one is not retried for 10 s, and only one fetch in a minute is logged. An `image` entity is not refreshed this way: it changes when Home Assistant says so.
   - **The card** is a Camera widget (an `image` entity uses it too): 1u shows a 44 px thumbnail (the icon until the first snapshot arrives), the name and the state; 2u and 3u fill the card with the snapshot (cropped to the card, decoded at 480 px wide to save memory) with the name and state over a dark fade at the bottom. The state is a camera's own (`Streaming`, `Idle`, `Recording`, `Offline`) or, for an `image`, how long ago it changed (`5 minutes ago`).
   - **Tapping a camera card** asks for its stream at once and opens a popup saying `Starting video…`. The request goes screen → `mixpad_uid` (`{"cmd": "camera_stream", "entity_id": ...}` on its socket) → D-Bus signal `CameraStreamRequested` → `mixpad_webd` → the integration (`ha_request_stream`), which calls Home Assistant's own stream request for `hls` and answers with `ha.stream`; `mixpad_webd` then plays the stream with the same code as `POST /api/media` (`play_media`, `application/vnd.apple.mpegurl`), but through its own loopback proxy (next paragraph), not Home Assistant's address. Home Assistant is asked only when a card is tapped, never for every camera, because each stream costs the Home Assistant host. When the video player takes the screen the popup closes by itself. If no video starts within 8 s (the camera has no stream, Home Assistant is slow or not connected, the player cannot read it) the popup is what is left: it shows the camera's state, and the snapshot as a viewport (below). Tapping an `image` entity opens the same popup without asking for a stream.
   - **Why the stream goes through a proxy.** The video player is built on FFmpeg 4.1 (2019), which cannot play Home Assistant's HLS as it is: the playlists name their segments `./segment/0.m4s`, FFmpeg asks for that path exactly as written (`/api/hls/<token>/./segment/0.m4s`) and Home Assistant answers 404, so the player stops at the first segment (found with a debug run of the player's own open call on the device); Home Assistant also gzips its playlists whatever the client asks for. `mixpad_webd` therefore serves `GET /api/hls/...` on its loopback listener only (`hls_proxy.go`): it fetches from the Home Assistant host (and only `/api/hls/` there, after cleaning the path), returns playlists plain and uncompressed with the leading `./` taken out of the addresses, and passes the init section and the segments through unchanged. Other clients on the network get 403, and it answers 503 until Home Assistant has said hello.
   - **Delay of the live video.** Two settings decide how far behind the camera the picture is, and both matter. The video player opens live HLS at the newest segment (`live_start_index=-1`; FFmpeg's default is three segments back, which is about 18 s with Home Assistant's 6 s segments). Home Assistant's segment length then sets the rest: with its default Low-Latency HLS the segments are 6 s and the picture is about 7 s behind; with `stream:` / `ll_hls: false` in `configuration.yaml` the segments are 2 s and the picture is about 1 to 2 s behind (measured against a Reolink camera). Recommend `ll_hls: false` to anyone who wants to watch a camera on the LCD. The setting is global to Home Assistant's stream component, so it also changes the segments its other viewers get. Two-way audio cannot ride on HLS and needs its own low-latency path, which is not built. The problems met, the limits that remain (including a 4 to 5 s delay on reopening the popup), the cost of a newer FFmpeg and the go2rtc plan are in [`camera_video_and_two_way_audio.md`](camera_video_and_two_way_audio.md).
   - **The snapshot popup** is a viewport on the snapshot, decoded at its own size (half of it for a frame of 1280 px): it is scaled to the full height of the popup, so a landscape frame is wider than the screen; it starts on the middle of the frame, dragging pans left and right, double-tap zooms to 2x on the spot (and back, to the middle at normal size), and a pinch also works (a zoomed view pans in both directions). A swipe up closes the popup only at normal size (zoomed, the drag moves the view); the close button and 12 s without a touch also close it, and any touch or drag restarts that timer. The popup follows the entity, so a new snapshot replaces the old one without moving the view. This is a software viewport over that picture, not the video overlay's hardware crop, so a 2x zoom of it is as sharp as that picture, no sharper.
   - **What a stream needs.** Home Assistant must be able to build one: the camera has to offer a stream source (a camera that only gives still pictures, such as the demo cameras, cannot be streamed, and then only the snapshot is shown), and its codec has to be one the player decodes in hardware (H.264, H.265, VP8, VP9). The icons are Home Assistant's (`mdi:video`, `mdi:video-off`, `mdi:image`).
   **`air_quality` limits**: Home Assistant makes the entity's state the PM2.5 reading, and the other readings are attributes (`air_quality_index`, `particulate_matter_2_5`, `_10`, `_0_1`, `carbon_dioxide`, `carbon_monoxide`, `ozone`, `nitrogen_dioxide`, `nitrogen_monoxide`, `nitrogen_oxide`, `sulphur_dioxide`), each present only when the sensor has it. There is one unit for the entity (`unit_of_measurement`, usually µg/m³), which the card puts on the particle readings only. The card leads with the state when it is a number, always named `PM2.5` (Home Assistant defines the state as the PM2.5 reading, so it is graded even if the attribute differs or is missing), else with the index (`AQI`), else with the PM2.5 attribute. 1u: the name, then the number and, after it, what it is and its unit; 2u: the number large, what it is under it, and two more readings; 3u: up to five more, in the order above. A PM2.5 value in µg/m³ is coloured by the US EPA bands (up to 9 green, 35.4 yellow, 55.4 orange, 125.4 red, 225.4 purple, above that maroon); an index or any other reading is blue, because index scales differ by country, and no band words are shown (nothing to translate). When the PM2.5 reading is above the good band (more than 9) the card also tints its outline and backdrop in the band's colour, as the Sensor card does for a binary sensor that is on or an update that is waiting; good air, an index and any other reading keep the plain card. A plain `sensor` with the `pm25` device class uses the same six bands for its colour (it used to turn red above 35 and be green otherwise). `unavailable` reads `Offline` and no value at all reads `No value`. The icon is Home Assistant's `mdi:air-filter`. Tapping the card opens a popup with the main reading large and every other reading the sensor reports (up to ten) in two columns, each a name over its value, the PM2.5 one coloured by its band; it is one page that scales to fit, and closes with the close button, a swipe up, or after 12 s without a touch. Nothing can be changed.
   **`valve` limits**: a valve's state is `open`, `closed`, `opening` or `closing` (`unavailable` reads `Offline`, `unknown` reads `No value`); `current_position` (0-100) is there only for a valve that reports a position, `is_closed` is not used; a valve with no position (only open and closed) shows no percentage; one with a position shows it on every size: on the same line as the state on 1u (as its own piece, so it never scrolls away, with the whole width above it for the name), and as the big number with the state under it on 2u and 3u, with a proportional 2-stop gradient backdrop (left-to-right on 1u, bottom-to-top on 2u and 3u). Closed is green, open is blue (amber for a `gas` valve), opening and closing teal. The icon is Home Assistant's own (`mdi:valve-open`, `mdi:valve-closed`, `mdi:valve` while moving, `mdi:meter-gas` for gas). When the entity exposes `capabilities` (`open`, `close`, `stop`, `set_position`), the card shows the `Icons.tune` corner badge, a single tap toggles open/close (except a closed `gas` valve, which opens the popup instead for safety), and a long press opens `ValveDetailsPopup` with live state updates, supported Open/Stop/Close buttons, a vertical position fader (`set_valve_position` on release), and hold-to-open confirmation for closed `gas` valves.
   **`water_heater` limits**: a water heater's state is its operation mode (`eco`, `electric`, `performance`, `high_demand`, `heat_pump`, `gas`), or `off`; there is no separate on and off, and no flag for whether it is heating at this moment. `temperature` is the target (or `target_temp_low` and `target_temp_high` for a range), `current_temperature` the temperature now, only when there is a sensor, and `away_mode` is the text `on` or `off`. The unit is not an attribute, so the integration sends Home Assistant's own (the `unit` of the entity, as for climate). The 1u card shows the name and one line: `52°C → 55°C` (now to target), `Target 55°C` when there is no temperature now, or `Off`. The 2u and 3u cards show the temperature now as a large number (the target, labelled `Target`, when there is no reading), `Target 55°C` under it, and the mode with `Away` after it when away mode is on (`Eco · Away`); a heater that is off shows only `Off`. Eco is green, a heat pump teal, the other modes amber (they heat at full tilt), off dark gray. The popup (one page, never scrolls) shows the mode, the temperature now, the target and an `Away mode` pill, each only when reported; nothing but the state for a heater that is off. The icon is the one Home Assistant uses (`mdi:water-boiler` or `mdi:water-boiler-off`, sent as `icon_svg` from Home Assistant's own icon set, or the entity's own icon if it sets one), with a hot tub as the fallback; it does not animate. The modes a heater offers (`operation_list`) are a list and are not sent. Nothing can be changed from the card.
   **`humidifier` limits**: humidifiers (and dehumidifiers) differ in what they report, and the widget shows only what one sends. The state is `on` or `off`; `humidity` is the target; `current_humidity` the humidity now, only when there is a sensor; `action` (`humidifying`, `drying`, `idle`) only when the device says what it is doing; `mode` only when it has modes. A hygrostat, for one, may send only a target and a mode. The 1u card shows the name and one line: `45% → 65%` (now to target), `Target 50%` when there is no humidity now, or `Off`. The 2u and 3u cards show the humidity now as a large number (the target when that is all there is, labelled `Target`), `Target 65%` under it, and the action with the mode after it (`Humidifying · Eco`, or just `On`); a device that is off shows only `Off`. Humidifying is blue, drying teal, idle gray, off dark gray. The popup (one page, never scrolls) shows the action, the humidity now, the target and the mode as a pill, each only when reported; nothing but the state for a device that is off. The icon is the one Home Assistant uses (the integration sends `mdi:air-humidifier` or `mdi:air-humidifier-off` as `icon_svg`, read from Home Assistant's own icon set, or the device's own icon if it sets one), with a water drop as the fallback; it does not animate. Humidity is shown as a whole percent. The modes a device offers (`available_modes`) are a list and are not sent. Nothing can be changed from the card.
   **`fan` limits**: fans differ in what they report, and the widget shows only what a fan sends. The state is `on` or `off`; a speed (`percentage`, 0 to 100) comes only when the fan is on and has speeds; `preset_mode` only when it has presets; `oscillating` and `direction` only when it can. The 1u card shows the name and one line: the speed (`66%`), or the preset (`Auto`) when there is no speed, or `On`, or `Off`. The 2u and 3u cards show the same as a large line, the preset under a speed, and tags: the direction (`Forward` or `Reverse`) when the fan reports one, and `Oscillating` when it is on; a fan that is off, or reports neither, has no tags. Two tags are stacked, one per line and equally wide, so that their text can be large (about 14 px on 3u, 11 px on the shorter 2u, where the icon also shrinks a little); side by side in the card's width they would be about 10 px. The content sits a little above the middle of the card to leave room for them, and scales down slightly if a card is ever too small for it. The popup (one page, never scrolls) shows the speed in large type (the state, `On`, only for a fan without a speed, since a speed already says it is on; `Off` for a fan that is off), `Speed 2 of 3` for a fan with a few fixed speeds (its `percentage_step` is 20 or more), the preset, and the same tags, stacked and large when there are two (about 13 px); nothing for a fan that is off. The icon is the fan icon Home Assistant uses (the integration sends the `mdi:fan` or `mdi:fan-off` path as `icon_svg`, read from Home Assistant's own icon set, or the fan's own icon if it sets one), with a pinwheel as the fallback when no path arrives. It turns clockwise while the fan is on, once every 2.2 s at a crawl down to once every 0.5 s at full speed (1.4 s for a fan that reports no speed), counter-clockwise when its direction is `reverse`, and stands still when it is off or unavailable. A turning icon is a continuous animation, which keeps the screen redrawing and costs a large share of a core (see the performance guidelines); it runs only while a fan is on. The list of presets a fan offers (`preset_modes`) is a list and is not sent. Nothing can be changed from the card.
   **`todo` limits**: a Home Assistant to-do entity's state is only the number of open items, so the integration asks the list for its items (`todo.get_items`) when the device connects, when the count changes (renaming an item does not change it), and every 15 minutes, and sends them as `items`: the open ones in the list's own order (up to 20), then up to 5 done ones, each with its title (up to 80 characters), whether it is done, and its due date or time when the list has one (written as for calendars: local text without a timezone, so the device and Home Assistant must use the same timezone). Descriptions are not sent. The count shown always comes from the state, so it stays exact when the list holds more than 20 open items. The 1u card shows the count (`3 to do`, or `All done`), in blue, red when an open item is overdue, and green when all are done. The 2u and 3u cards show the name with the count on its own line under it, then as many open items as fit (a long item scrolls) (a due badge, `Today` or `Overdue`, only on those that need attention), then `+N more`; with nothing open they say `All done`, and before the items have arrived they show the count alone. The popup has a `To do` page (each open item on one line that scrolls when it is too long, with its due time on a line under it: `Due Today 18:00`, `Due Wed`, or `Overdue · Yesterday` in red) and, when there are done items, a `Done` page (dimmed and struck through) to swipe to, with a `1 / 2` indicator; neither page scrolls: as many items as fit, then `+N more`. Swipe up, the close button or 12 seconds without a touch closes the popup. Nothing can be ticked off from the card. Like the calendar's events, the items are sent again with every state update the device receives for any widget, so keep the number of to-do widgets small.
   **`media_player` limits**: for other Home Assistant media players, this is a read-only view (the device's own speaker uses the `local_media` widget with full local playback, volume, shuffle, and repeat controls, also reachable from the notification drawer's Now Playing button while playing or paused). The card shows the player's state (`playing`, `paused`, `buffering`, `idle`, `standby`, `on`, `off`), and while something is loaded its title and artist (for a series, the series name and then `S1 · E2 · Episode title`). When `media_duration` > 0 is reported, a read-only progress indicator ticks locally once per second from `media_position` and `media_position_updated_at`: a left-to-right colored backdrop fill on `1u`, a 4 px bar at the bottom on `2u`, a 4 px bar with `m:ss` elapsed/duration labels on `3u`, and a progress bar with `m:ss` labels under the Prev/Next buttons in the playback popup. The info popup adds the album, the volume (or Muted), the source and the app, when the player reports them, and a pill for each playback mode that is on: Shuffle, Repeat all or Repeat one (nothing when they are off). The pills share one line and scale down to fit it; with both on, the repeat pill shortens to All or One. The info popup is a single page and never scrolls: what is playing always shows, and the rest is added in this order only while it fits the screen: volume, shuffle/repeat, album, source, app (the art shrinks to make room, down to 64 px, and lower-priority rows are dropped before it shrinks further). The album art is fetched by the device the same way as a person's picture (above) from the address in `entity_picture`, which for a player is Home Assistant's own proxy (`/api/media_player_proxy/...?token=...&cache=...`, no login needed) and changes with each cover. The icon, when there is no art, follows the player's device class (a TV gets a TV) and the content type (a movie gets a film icon). When a player's art is hosted on an outside site instead (a streaming service's image server), the device does not fetch it and the card shows an icon. The device's log shows a picture's address without its query string, because the token is in it. Nothing can be controlled from a read-only HA `media_player` card.
   **`lawn_mower` limits**: Home Assistant's lawn mower entity carries only its state (`mowing`, `docked`, `paused`, `returning`, `idle`, `error`) and no standard attributes, and battery is a separate sensor entity, so it is not shown. The card opens a read-only popup only when the integration adds one of `mowed_area`, `mowing_time`, `current_zone`, `next_start`, or a `status` or `error` text that differs from the state; values are shown as sent, without a unit. Any other attribute is ignored.
   **`vacuum` limits**: the widget shows only what the vacuum entity itself carries: its state (`docked`, `cleaning`, `paused`, `returning`, `idle`, `error`), `fan_speed` and `fan_speed_list` (Home Assistant only sends these when the vacuum supports setting the fan speed), and a `status` or `error` attribute if the integration adds one. The popup also lists these integration-specific attributes when present: `cleaned_area`, `cleaning_time`, `current_room` and `filter_left`, shown as sent, without a unit (Home Assistant does not send one). Any other attribute is ignored. Current Home Assistant no longer puts the battery level on the vacuum entity (it is a separate `sensor` entity), so the card and popup show no battery; expose the battery as its own sensor widget instead. Cleaning areas and room maps (Home Assistant's `clean_area` feature) are not part of the entity state and are not shown.
   **Placing a widget on an LCD page** (web console, *LCD Pages*): *Add Widget* and the entity button on a widget row (the gear) open one in-page dialog (not a browser popup, so nothing can block it). The first step is a search box over the allowed entities, grouped by domain, that narrows as you type on the name, the entity id, the device class, the state and the domain's name. The domain groups start closed (a header with the number of entities in it), so the list stays short however many entities there are; a click opens or closes a group, a search opens the groups that match, and at most 150 entries are drawn (typing narrows the rest). Choosing an entity then shows the widget's name (empty means the entity's own name), layout and accent: the dialog is the only place where these and the entity are edited. The widget row on the page lists only what is not in the dialog: its kind, its size (a menu that offers only the sizes that still fit the page's 3 units; a new widget is given its size at the top of the add dialog, before the entity is chosen, because the size is meant to narrow the list of entities; this menu is the only way to change it afterwards), the order buttons and delete, plus the button that opens the dialog. The first entry of that list, under a *This device* header, is *Local light*, the device's own light (widget type `main_switch`), which has no entity and no name field, because it shows the device's name. **The preview** beside the settings is a picture drawn by the UI's own widget code, offscreen: while the dialog shows a chosen entity or the local light, the web console sends the draft (the slot as it would be saved) to `POST /api/screen/preview` on every change (after 300 ms without typing) and shows `GET /api/screen/preview` when the request returns. The UI draws it alone, so a new widget that is not on any page yet can be tuned, the LCD is not taken over, and nothing in the web page redraws a card (a redrawn copy would drift from the screen whenever a card changes). The dialog says so under the picture: Home Assistant sends state changes only for entities that are on a page, so a new widget shows the state the device last received (the catalogue's) until the *Refresh state from Home Assistant* button under the picture (`POST /api/ha/request_entities`, the same request as *Sync HA*) fetches the current one and the picture is drawn again. It is a single picture, not a live view: a widget bound to an entity shows that entity's state at the moment it was drawn, and a camera card shows its placeholder, not video. The picture is discarded when the dialog closes, saves, or goes back to the list. Why it is drawn this way (and never in HTML) is in [`lcd_ui_process_and_widget_preview.md`](lcd_ui_process_and_widget_preview.md). **Layout** (`layout` in the saved slot, absent for *Automatic*) lists the layouts of the widget's size: `row`, `centered`, `left`, `big_number`, `behind` on 1u; `centered`, `left`, `centered_tall`, `giant`, `behind` on 2u; `centered`, `left`, `table`, `centered_tall`, `behind` on 3u. The configuration daemon refuses a layout the size does not have; the dialog drops it when the size changes, and does not show the menu for a card that is drawn one way only (`wdLayoutsOf` in the page). What each looks like is in the [UI design guidelines](ui_design_guidelines.md). **Colours** (below the name, for an entity whose domain the catalogue lists; a setting that already exists stays editable): a checkbox turns them on, and the widget then carries `colors` in its saved slot, `{"bands": [{"color": "emerald"}, {"at": 12, "color": "#FFD60A"}, {"at": 35.5, "color": "rose"}], "states": {"on": "rose", "off": "emerald"}, "tint": true}`; `bands` colour a number, `states` colour a state (each member is optional, but one is needed). **What can be coloured is one list, `internal/colourcat`**, which the configuration daemon validates against and `GET /api/ha/colour-catalogue` serves to the dialog, so the page holds no list of states: the domains that take bands (`sensor` with a numeric state, `number`, `input_number`, `air_quality`), and the domains that take a colour per state with their states: `binary_sensor` (`on` and `off`, worded in the dialog by device class, "Open" and "Closed" for a door), `input_boolean`, `siren`, `remote` (`on`, `off`), `update` (`on`, `off`, `installing`), an enum `sensor` (its own options), and the cards of their own: `lock`, `cover`, `valve`, `alarm_control_panel`, `vacuum`, `lawn_mower`, `media_player`, `person` and `device_tracker` (`home`, `not_home` and `other` for any other zone), `camera` (`idle`, `recording`, `streaming`) and `calendar` (`on`, `off`); each lists its Home Assistant states in `internal/colourcat`. **Bands on another reading:** `colors.source` names the number the bands follow (`state`, the default, where the state is a number; else an attribute the catalogue lists as a `reading`): `climate` and `water_heater` (`current_temperature`, `temperature`), `humidifier` (`current_humidity`, `humidity`), `fan` (`percentage`), `cover` and `valve` (`current_position`) and `air_quality` (its eleven readings); `source` is required on a domain whose state is not a number, and the dialog offers it as *Colour the number by*. `climate`, `fan`, `humidifier` and `water_heater` also take a colour per state (a climate's and a humidifier's by their action, else their mode, `heating`, `cooling`, `heat`, `cool` and so on). The bands win while the reading is a number; the colour is the card's accent. `weather` has no colour rules. `geo_location` takes bands on its state (the distance) and a colour per alert level, keyed by the level as the feed writes it (free text, at most 64 characters), a level with a colour winning over the bands; it keeps the `tint` option. `todo` takes a colour for each of three derived states, `open` (items left, none overdue), `overdue` and `done` (all complete), with no tint and no bands. A card of its own has no separate tint (the catalogue says `no_tint`, the dialog hides the option and the validator refuses `tint`): the colour of a state is the card's accent, drawn as the card draws a chosen accent. `unavailable` and `unknown` can never be given a colour and stay grey. A colour is the accent names or `#RRGGBB`, never Auto or default; at most 16 states. The dialog warns, without refusing, beside a colour whose contrast against the card's `#161616` background is below 3:1. The bands format follows. The first band has no `at` and covers every value below the second; each later band starts at its `at` (the value is at or above it) and `at` strictly increases; at most 6 bands; a colour is an accent name or `#RRGGBB` (not Auto or default). `tint` (optional) also colours the card's outline and background. While a rule is on, the accent is hidden and saved as Auto: a rule decides the value's colour whenever the state is a number, so the accent could only show for a non-number state, which is not worth a second colour setting (turning the rule off brings the accent back). The dialog closes only with *Cancel*, the close button, a save or the Escape key; a click outside it does nothing, so unsaved changes are not lost by accident. The rule belongs to one widget, so two sensors of the same kind can have different thresholds, and it is dropped when another entity is chosen. The dialog offers presets (PM2.5 by US EPA bands, battery, CO₂, higher or lower is worse) as a starting point; the numbers are the person's to edit, because thresholds depend on the region and the sensor. The configuration daemon refuses `colors` on anything but a `sensor` widget, with the reasons above, for a saved page and for a preview alike. How the screen applies it is owned by the [Flutter UI README](../../src/ui/mixpad_flutter_gui/README.md#pages). Once an entity or the local light is chosen, the list is replaced by a chip saying what was chosen, with a *Change* button that goes back to the same list (and a *Keep ...* button there to return without changing); the choice cannot be switched any other way. **The local light widget is not tied to Page 0**: it can be put on any page, any number of times, or left out; Page 0 is the home page, the one page that cannot be deleted, and may be empty. What each does on the screen, and the rules the configuration daemon enforces, are owned by the [Flutter UI README](../../src/ui/mixpad_flutter_gui/README.md#pages) (*Pages*). (Before 2026-11-22 Page 0 had to contain exactly one local light and no other page could have one, and a `control` widget on pages 1 and up was an inert placeholder that did nothing when touched.) Every entity widget is saved with the widget type `sensor`: the screen picks the card from the entity's domain, and the configuration daemon accepts only `sensor`, `main_switch` (the local light, with `control`, `switch` and `light` as older names), `climate` and `cover`. Rooms are not offered yet: the catalogue carries no area.
5. To take it out, delete the device or the integration in Home Assistant, or use *Remove association* in the console's Home Assistant tab; both end the association on both sides and remove all HA-entity widgets from the MixPad layout.

To try the integration on a PC, or run its tests, use the scripts of its repository ([its README](https://github.com/bennydiamond/openmixpad-ha#developing)).

**Firmware releases offered.** The firmware update entity offers the latest stable release, or beta and release candidate versions too for a device on the beta channel: see [`software_updates.md`](software_updates.md) (*Releases and Update Channels*).

### 4.2 What it provides

Every entity id starts with the device name (4.3), for example `light.cuisine` and `sensor.cuisine_voltage`.

| Platform | Entities |
| :--- | :--- |
| `light` | The dimmer (on/off and brightness; on/off only while the device is in switch mode, 4.7) and the screen backlight. |
| `button` | `Wake screen` (`button.<name>_wake_screen`), which triggers device activity (`cmd: "screen", command: "wake"`) to wake the LCD out of Night Mode sleep for its configured timeout. |
| `media_player` | Built-in speaker (`MediaPlayerDeviceClass.SPEAKER`): `PLAY_MEDIA`, `STOP`, `PAUSE`, `PLAY`, `VOLUME_SET`, `VOLUME_MUTE`, `VOLUME_STEP`, and `BROWSE_MEDIA` (resolving `media-source://` and TTS URLs). |
| `sensor` | Voltage (V, to 10 mV), active power (W, to the milliwatt), current (A, calculated), energy today and total (kWh), illuminance (lx), processor temperature (diagnostic), conduction (diagnostic), and Wi-Fi signal (diagnostic, disabled by default). |
| `binary_sensor` | Output, fault (both diagnostic), microphone muted (diagnostic) and button pressed (disabled by default). |
| `event` | The front button: `single_click`, `double_click`, `triple_click`, `hold_start`, `hold_release`, with `duration_ms`. The steps in between (`press`, `release`, `hold_tick`) are not events. |
| `number` | Fade on and fade off time and minimum level (a dimmer only), multi-click window and hold time, night-mode brightness and screen timeout, and auto-return timeout. |
| `select` | Dimming curve (a dimmer only), what happens after a power loss, and `LCD page` (`select.<name>_lcd_page`, dynamically synced from `ui.main_page` / `ui.pages`, returning to `Page 0` if the selected page is deleted in the LCD UI Editor and following touchscreen swipes / auto-return to main page). |
| `switch` | Night mode (`LCD Night Mode Enable`), automatic brightness, night screen off, night wake on button, and auto-return to main page. `Bluetooth proxy` (`bluetooth.proxy_enabled`, [`ha_bluetooth_proxy_design.md`](ha_bluetooth_proxy_design.md) §8.2), only on firmware that has the `bluetooth` namespace; the entry reloads when an update brings it, as for a change of mode (4.6). |
| `time` | Night mode start and end. |

There is **no** dimmer/switch mode entity: the mode is changed on the device only, and the integration follows it (4.7). The advanced settings stay in the web console.

How it talks to the device: it reconnects by itself (the device is the server), sends a `ping` RPC every 5 s and treats 15 s without any frame as a dead link, so every entity is unavailable while the device is away (4.5 says what the user is told). State comes from the `state` frame and the pushed frames; the light is commanded with the `dimmer` command (brightness as `brightness_pct`; `brightness_255` also works), settings with `config.set` (string values, validated by `configd`), and the curve through the `dimmer` command so that it reaches the hardware. Firmware from before associations existed works as before, without them.

### 4.3 Names

The Home Assistant device, and so the start of every entity id (`light.cuisine`, `sensor.cuisine_voltage`), is the **device name** set in the System & Time tab of the web console (`system.device_name`, sent as `device_name` in `GET /api/info` and the state). A device with none set names itself `OpenMixPad-` and the last three bytes of its Wi-Fi MAC, so two units never share a name by default. The device's hostname comes from it too (accents lose their accent, other characters become hyphens), so the name is the one thing to set; syslog writes that hostname on every line. It is not the light's name (`dimmer.name`), which is what the touch screen shows. Unique ids come from the device id, so two units never clash even if they were given the same name: Home Assistant adds `_2` to the second one's ids. Home Assistant fixes an entity id when the entity is first registered, so renaming the device later renames it in Home Assistant but not the existing ids.

### 4.4 Association

A device is associated with one Home Assistant, identified by its installation id (`homeassistant.helpers.instance_id`, which survives a rename), and the device keeps it with the instance's name and a generated 256-bit bearer token (`ha_token`) in `ha_link.json` (config namespace `ha_link`, apart from the update intervals so resetting those never drops it). On `ha.associate`, the device returns `ha_token` over the TLS-encrypted connection; Home Assistant stores it and sends `Authorization: Bearer <ha_token>` on its later calls (when it uses the password instead: [`secure_communication.md`](secure_communication.md), section 4). Removing the association (`haClear`) wipes `ha_token`, clears the HA entity catalog, and strips all HA-entity widgets from `ui.main_page` and `ui.pages`. The integration says `ha.hello` on every connect and enrols with `ha.associate` when it sets up; the config flow refuses a device another Home Assistant has (`associated_elsewhere`), and so does setup if the device acquired another owner meanwhile. The device ends a Home Assistant connection that is silent for 20 s (the integration pings every 5 s), so the console's header pill is grey when there is no association, green when the associated instance is connected and red when it is not. Removing the device in Home Assistant (deleting the integration entry, or the device, which the integration allows and turns into the removal of its entry) tells the device (`POST /api/ha/dissociate`), best effort. The user can also remove the association in the web console's Home Assistant tab: with Home Assistant connected the device pushes `ha_dissociate`, the integration removes its entry, which tells the device back, so both sides end together. With Home Assistant not connected the console warns that it cannot be told and, if the user insists, clears it on the device; a Home Assistant that still has the device then enrols it again when it reconnects (it still considers the device its own). Firmware from before associations works as before, without them.

### 4.5 When the device cannot be reached

- **Reconfigure** on a device that is not connected asks for its address, port and password before the entities. An empty password keeps the saved one; a device that has no password gets the offer to set one, as when it is added. The new connection is saved before the entity screens, so closing the dialog there does not lose it. A device with another `device_id` is refused, and so is one that another Home Assistant has. On a connected device, Reconfigure only shows the entity screens.
- **Repairs**: a device offline for 10 minutes gets a repair in Home Assistant that points to Reconfigure and goes away when the device is back. The delay starts again when Home Assistant restarts. A device that answers but refuses both the token and the saved password gets Home Assistant's own sign-in repair at once, which opens the same address and password screen.

### 4.6 When a sensor is reported

A sensor that jitters by a hundredth of a watt would make Home Assistant record a new state every few seconds. Each of power, voltage, current, energy, illuminance, Wi-Fi signal and processor temperature has a **minimum** and a **maximum** interval (`homeassistant.<sensor>_min_sec` and `_max_sec`, set per sensor under the Home Assistant pill of the web console and read live from the device; the minimum cannot exceed the maximum) and a **deadband** (the sensor's `_delta`, a minimum change in its own unit, or, for power, voltage, current and illuminance, a built-in percentage of the value when that is larger: the deadband is the larger of the two). A reading is reported (1) never sooner than the minimum interval after the last report, however big the change: it is held and goes out with the latest value once the minimum has passed; (2) at once, once the minimum has passed, when it is more than the deadband away from the value last reported; (3) otherwise, if it differs at all, once the maximum interval has passed since the last report (a moving window: it restarts at every report, small or big, so with a 30 s maximum a report at T and at T+10 followed by tiny changes is flushed at T+40); (4) never, if it equals the value already reported. The defaults are power 0.02 W or 1%, voltage 0.2 V or 0.5%, current 5 mA or 2%, energy 0.001 kWh, illuminance 1 lx or 10%, Wi-Fi signal 3 dB, processor temperature 1 degree; with a delta of 0 every change counts (for the sensors that have no built-in percentage). Reconnecting reports the current values at once. The device itself publishes every reading; the dimmer measures power and voltage only every 10 s (current and energy follow) and the sensors frame goes out every 5 s with the processor temperature read at most every 10 s and the Wi-Fi signal every 30 s, so no sensor can update faster than that whatever its minimum. The policy is in [`reporting.py`](https://github.com/bennydiamond/openmixpad-ha/blob/main/custom_components/openmixpad/reporting.py).

### 4.7 Switch mode

There is no mode entity (the mode is changed on the device only), but the integration follows it. While the device is a switch the light is declared on/off only, so Home Assistant shows a toggle and not a slider that could only give 100%, and the settings that shape a dimmer (fade on, fade off, minimum level, dimming curve) are not provided at all and are removed from the entity registry if they were there. What happens after a power loss, the button timing and night mode mean the same for a switch and stay. When the mode changes while Home Assistant is running, the config entry reloads (a second of unavailability) and the entities follow the mode in both directions, with the same entity ids and the device's own values.

### 4.8 Light icon

When a custom `mdi:*` icon is set on the dimmer `light` entity in Home Assistant, the integration resolves its 24×24 SVG `d` path locally from Home Assistant's installed `hass_frontend` package (`hass_frontend/static/mdi/*.json`, requiring no internet access and automatically following Home Assistant's MDI version) and pushes `dimmer.icon` and `dimmer.icon_svg` over the WebSocket via `config.set`. Pushing happens on setup, on `entity_registry_updated` events for the entity, on reconnect, and when requested from the console.

The device persists `icon` and `icon_svg` in `dimmer.json` so the LCD keeps the icon across reboots even while Home Assistant is offline, and `mixpad_uid` forwards `icon_svg` to the Flutter UI, which scales and renders it in both dimmer and switch modes (falling back to the default power icon when empty or invalid). The API exposes the active icon and its source on `GET /api/dimmer` and `state.dimmer` (`icon`, `icon_source`: `"home_assistant"` or `"builtin"`) as well as on `GET /api/ha` (`light_icon`, `light_icon_source`). In the web console's **Home Assistant** tab, **Request icon** triggers `POST /api/ha/request_icon` to pull the current icon from a connected Home Assistant, and **Delete icon** (shown only when a custom icon is set) clears `dimmer.icon` and `dimmer.icon_svg` back to the default power icon until Home Assistant reconnects or pushes a new one.

### 4.9 Status

- **Tested live** (the real device and a real Home Assistant, `scripts/ha.sh check` in openmixpad-ha and by hand): the config flow, the entities and their states against the device's own API, the light, a number and a select, the sensor reporting rule with its settings changed live, switch mode and back, and the whole association life cycle (enrol, remove from either side, Home Assistant down, frozen and back, removal while it is away, re-association).
- **Tested live** (2026-12-08): the button `event` entity from physical presses: `single_click`, `double_click`, `triple_click`, and a hold (`hold_start`, then `hold_release` when the button is let go).
- **Not yet seen live:** long-run behaviour; choosing the entities while adding the device, reconnecting with Reconfigure, the repairs, and a firmware update after the password changed on the device (4.1 and 4.5; covered by the integration's unit tests).
- **Not built:** discovery (zeroconf) and encrypted transport, camera/intercom, and the BLE proxy. (The LCD entity feed and `media_player` speaker playback/volume/mute are implemented.)


## 5. Future Roadmap: Multimedia, Voice Intercom & Bluetooth Proxy

Because the MixPad D1 runs a full 64-bit Linux kernel with ALSA audio (`rk809` speaker + dual PDM MEMS microphones), BlueZ 5.64 + BlueALSA (`rtl8723ds` on `hci0`), and DRM graphics, the architecture is designed to expand beyond lighting/sensors into a multi-purpose room hub:

```mermaid
flowchart LR
    subgraph MixPad ["MixPad D1 (Linux + Go Daemons)"]
        DBUS["D-Bus Daemons<br/>(Dimmer, Button, Config)"] --> WEBD["mixpad_webd<br/>(REST + WebSocket /api/ws + Audio HTTP)"]
        MIC["Dual PDM MEMS Mics + RK809 Speaker<br/>(ALSA hw:0,0 & hw:0,1)"] --> STREAM["WebRTC / RTSP (go2rtc)<br/>& Wyoming / SlimProto"]
        BT["RTL8723DS Bluetooth<br/>(BlueZ + BlueALSA)"] -->|A2DP Sink PCM| WEBD
        BT -->|BLE HCI / GATT| WEBD
    end

    subgraph HA ["Home Assistant & Music Assistant"]
        CUSTOM["openmixpad-ha<br/>(Unified HA Integration)"]
        MA["Music Assistant"]
        WEBRTC["HA WebRTC / Intercom Card"]
    end

    WEBD <-->|WebSocket /api/ws<br/>Control, Sensors & BLE Proxy| CUSTOM
    WEBD -->|GET /api/audio/a2dp.wav<br/>Live Radio Stream URL| MA
    STREAM <-->|Two-Way Audio + Video Feed| WEBRTC
    STREAM <-->|Media Player / Voice Assist| CUSTOM
```

### Planned Feature Modules

1. **Entity feed for the touch screen (Home Assistant values on the LCD) — Implemented**:
   - The integration pushes the Home Assistant entity catalog and live state updates (`ha_entities` / `ha_entity_states`) over `/api/ws`; `mixpad_webd` persists the layout/values and `mixpad_uid` forwards them to the Flutter UI (Page 0 customization, HA widgets with `MarqueeText` overflow scrolling, custom accents, and Web UI layout editor). The widgets are the sensor tiles and the read-only cards for `weather`, `climate`, `lock`, `cover`, `alarm_control_panel`, `vacuum`, `lawn_mower`, `person` / `device_tracker`, `media_player`, `calendar`, `todo`, `fan`, `humidifier` and `water_heater`; what each shows, and what it cannot, is listed in 4.1 (step 4).
   - What an entity update carries: scalar attributes only (lists and objects are dropped, so `preset_modes`, `source_list` and `group_members` never reach the device), without any location (`latitude`, `longitude`, `altitude`, `vertical_accuracy`, `course`, `speed` are removed for every entity), and for a person, tracker or media player the `entity_picture` address. A `person` also carries `source_name`, the friendly name of its tracker, a `calendar` carries `events` and a `todo` carries `items`, short lists the integration fetches (see the `calendar` and `todo` notes in 4.1). An `ha.entity_states` update that leaves `attributes` out keeps the attributes the device already has; one that sends an empty `attributes` object clears them (a switched-off media player has none), so a stale title or picture never outlives its state.
   - Pictures (avatars, album art, camera and image snapshots): the device fetches them itself, scales them and gives the UI a file path, as described in 4.1 (the `person` note). The integration sends the address and the port of Home Assistant's web server in `ha.hello`; the device builds the URL from the address Home Assistant's connection comes from, and fetches only from that host.

2. **`media_player` Entity (Speaker & Hardware-Accelerated Video/Camera Stream Playback) — Implemented**:
   - Hardware: RK809 speaker amplifier (`Playback Path` `SPK_HP` / `OFF`, ALSA `pcm.!media` -> `softvol_media` `"Media Playback Volume"`), Rockchip VPU hardware video decoder (`h264_rkmpp`, `hevc_rkmpp`, `vp8_rkmpp`, `vp9_rkmpp`), and Rockchip 2D RGA (`librga.so.2`, `c_RkRgaBlit`).
   - Implemented:
     - `mixpad_uid` owns `media.Manager` directly (`org.mixpad.UI.GetMediaStatus`, `MediaControl`, `MediaStateChanged`), including in-memory track history, shuffle, repeat (`off`, `all`, `one` — `all` before `one`), 3-second `Previous()` restart-current-track threshold, configurable paused-playback auto-stop timeout (`display.media_pause_timeout_sec`, default `300` s, configured in Web Console *Device Experience → Media Playback*), and `Pdeathsig: SIGKILL` + shutdown `Stop()` cleanup so `mixpad_uid` restarts never leave orphaned playback processes; `mixpad_webd` only forwards control/status bindings (`GET/POST /api/media`, WS `cmd: "media"`), removing `mixpad_webd` from the media data path.
     - `/userdata/flutter_gui/mixpad_gui --play-media [--audio-only] <url>` decodes video via zero-copy `AV_PIX_FMT_DRM_PRIME` DMA-BUF descriptors and uses hardware RGA (`c_RkRgaBlit`) to downscale and convert `NV12 -> RGBA8888` directly into a fixed shared-memory double buffer (`/tmp/mixpad_video.shm`, two `170×320×4` ping-pong slots with zero per-frame memory allocations), rendered by a persistent Flutter external texture (`kFlutterDesktopPixelBufferTexture`) at ~7% total CPU. It emits `MIX_META:{"title":...,"artist":...,"album":...,"duration_sec":...}` on stdout so `mixpad_uid` populates embedded stream tags and `media_duration`.
     - The video overlay is closed by the close button (top right) or by a swipe **up that starts in the bottom 56 px** of the screen; a drag that starts anywhere else, in any direction, only pans a zoomed picture. The buffer `/tmp/mixpad_video.shm` is blanked by the screen, not the player, because the player is killed 80 ms after SIGTERM and cannot clean up: the screen asks the native side (`resetVideo` on the `org.mixpad/video` channel) to clear the frames, the zoom (`zoom_mode`, `pan_x_permille`, which belong to the screen) and `playing` when the overlay opens and again when it closes, so the last frame of the previous session is never shown. The overlay is up as soon as the player is launched, seconds before the first frame of a network stream, so the picture stays hidden behind a spinner and `Connecting...` until the player's `frames_presented` counter (`getFrames`, polled every 100 ms) is above 0. The player also clears the buffer and the zoom when it starts, and does not touch the zoom again, so a zoom asked for while a stream is still opening is kept.
     - Audio and video share the stream's MPEG-TS/container PTS clock (accounting for ALSA `snd_pcm_delay`) with pre-keyframe audio skip on mid-GOP live HLS/RTSP joins.
     - The video overlay pops immediately over any LCD screen, reserves a top 44 px safe zone for the floating top-left zoom button (`video_zoom_btn`) and top-right close button (`video_close_btn`), supports single/double tap (or top-left button) to zoom in up to `2.0x` (automatically capped so the video height is never clipped vertically) via hardware RGA source cropping from the full-resolution decoded VPU frame, horizontal drag-to-pan across the source frame while zoomed (`pan_x_permille` in `-1000..+1000`), and double-tap (or top-left button) to return to `1.0x` full view.
     - 3-way speaker volume/mute and playback sync across the LCD (`local_media` widget, notification drawer Now Playing button, Quick Settings `Vol` popup with hold-to-repeat `+/-`), Web Console main pane (+ conditional `Muted` header pill), and Home Assistant `media_player` (`PLAY_MEDIA`, `BROWSE_MEDIA`, `PLAY`, `PAUSE`, `STOP`, `NEXT_TRACK`, `PREVIOUS_TRACK`, `SHUFFLE_SET`, `REPEAT_SET`, `VOLUME_SET`, `VOLUME_MUTE`, `VOLUME_STEP`).
   - **Planned (Multi-Room)**: Optional `squeezelite` (`SlimProto`) or `wyoming-satellite` integration for synchronized Music Assistant multi-room audio.

3. **Microphone Source & Two-Way Video/Audio Intercom — Planned**:
   - Hardware: Dual PDM digital MEMS microphones (`hw:0,1`, channels 2 & 3 @ 16 kHz, gated by the physical microphone privacy latch `mic_hardware_muted`) + RK809 speaker + live hardware-decoded camera/doorbell video feed on the `170×320` LCD.
   - Requirements & Implementation:
     - **Overlaid Bottom Intercom / Push-to-Talk Button on the Video Player**: Because the video feed is composited as a standard Flutter `Texture` layer inside a `Stack`, a large bottom Intercom button (push-to-talk or toggle-to-talk) will be overlaid in the bottom zone of the video player screen alongside the top-left zoom and top-right close buttons. Flutter's `Stack` hit-testing captures touches on the overlaid Intercom button directly without triggering the underlying video zoom or horizontal pan gestures.
     - **`go2rtc` (WebRTC / RTSP Two-Way Audio Backchannel)**: Home Assistant Core (2024.11+) integrates `go2rtc` natively. While a doorbell or CCTV stream is playing on the LCD, pressing/holding the bottom Intercom button opens the ALSA PDM microphone capture stream (`hw:0,1`) and transmits upstream audio back to the camera/doorbell or Home Assistant **Two-Way WebRTC / RTSP Intercom** backchannel (with `/oem/lib/libnearfespx.so` AEC/beamforming to prevent speaker feedback).
     - **Future Actionable Camera Widget**: For now, `camera` remains a non-actionable domain in the Home Assistant integration allowlist (live HLS viewing only); a future dedicated actionable camera widget will pair two-way audio with camera-specific controls such as toggleable motion detection (`camera.enable_motion_detection` / `disable_motion_detection`) and power (`turn_on` / `turn_off`), tracked in [`camera_video_and_two_way_audio.md`](camera_video_and_two_way_audio.md) and [`ha_entity_control_design.md`](ha_entity_control_design.md).
     - **Wyoming Protocol**: Exposes the dual MEMS microphones to Home Assistant's **Assist** voice pipeline.

4. **Bluetooth A2DP Sink $\rightarrow$ Music Assistant Radio Station**:
   - Hardware: RTL8723DS Bluetooth (`hci0`) with `/usr/bin/bluealsa` (`--profile=a2dp-sink`).
   - Implementation:
     - A phone or tablet pairs to the MixPad D1 over Bluetooth and plays audio to the BlueALSA `a2dp-sink`.
     - `mixpad_webd` captures the PCM stream from BlueALSA and serves it as a live chunked HTTP audio stream (`GET http://<ip>/api/audio/a2dp.wav` or `.flac`).
     - **Music Assistant** adds `http://<ip>/api/audio/a2dp.wav` as a custom **Radio Station stream URL**, allowing Bluetooth audio sent to the wall switch to be broadcast across any speaker group in the home.

5. **Bluetooth BLE Proxy for Home Assistant**:
   - Designed in [`ha_bluetooth_proxy_design.md`](ha_bluetooth_proxy_design.md), which owns the topic (settings, handoff with BLE Improv, Wi-Fi coexistence, the web console page, the Home Assistant entities, the phases).
