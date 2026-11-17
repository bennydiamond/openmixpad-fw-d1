# MixPad D1 Web Console, WebSocket/REST API & Home Assistant Integration Roadmap

This document specifies the production HTTP/WebSocket/SSE server (**`mixpad_webd`**) running on the Orvibo MixPad D1 (`:80` and `:8080`), its complete WebSocket and REST API contract, and the architecture for integrating the device with **Home Assistant**, **Music Assistant**, and **Grafana / Prometheus / Loki**.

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
  - `:8080` (always active)
  - `:80` (active in Wi-Fi Station mode; gracefully yielded to `mixpad_portal` during Wi-Fi Recovery SoftAP mode via [`services/wifi_failover.sh`](../../services/wifi_failover.sh))
  - `:8443` (optional HTTPS/TLS listener when `-tls-cert` and `-tls-key` are supplied)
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

For custom Home Assistant integrations (`custom_components/openmixpad`) and the dynamic Web Console, **WebSocket (`/api/ws`)** is the primary transport. A single persistent RFC 6455 connection provides both **zero-latency server push** and **id-correlated RPC commands**.

### 2.1 Server $\rightarrow$ Client Push Frames (`wsOpText`)

Immediately upon connection, the server sends a full `state` message, followed by real-time delta events whenever hardware or configuration state changes (plus a periodic `sensors` frame every 5 seconds and RFC 6455 `Ping` heartbeats every 30 seconds):

```json
{
  "type": "state",
  "data": {
    "dimmer": { "...": "..." },
    "button": { "...": "..." },
    "display": { "...": "..." },
    "sensors": { "...": "..." },
    "config": { "...": "..." },
    "system": { "...": "..." }
  }
}
```

| Event `type` | Trigger | Example `data` Payload |
| :--- | :--- | :--- |
| **`state`** | Initial WebSocket connect | Complete state dictionary (`dimmer`, `button`, `display`, `sensors`, `config`, `system`). |
| **`dimmer`** | `org.mixpad.DimmerCoordinator.StateChanged` | `{" state": "ON", "powered": true, "brightness": 75, "brightness_255": 191, "Mode": "dimmer", "Curve": "logarithmic", "VoltageRms": 118.35, "PowerWatts": 42.4, "RawConductionStep": 768, "RelayClosed": true }` |
| **`button`** | `org.mixpad.Button.Action`, once per step of a gesture (below) | `{"last_gesture": "single_click", "last_duration_ms": 118, "press_count": 3, "pressed": false}` |
| **`display`** | `org.mixpad.Config.NamespaceChanged("display")` / `DisplayPowerChanged` | `{"state": "ON", "brightness": 204, "brightness_pct": 80, "effective_brightness_pct": 80, "asleep": false, "night_active": false, "max_brightness": 255, "auto_brightness": true, "night_mode_enabled": false, "night_brightness": 20, "night_screen_off": false, "night_sleep_timeout_sec": 10, "night_wake_on_button": true, "night_start": "22:00", "night_end": "07:00"}` |
| **`sensors`** | Every 5 seconds | Full normalized hardware telemetry (`power_meter`, `ambient_light`, `thermal`, `display`, `button`, `system`). |
| **`config`** | `org.mixpad.Config.NamespaceChanged` | `{"namespace": "dimmer", "settings": {"mode": "dimmer", "curve": "logarithmic", ...}}` |
| **`fault`** | `org.mixpad.Dimmer.HardwareFault` | `{"alarm_raw": 1, "alarm_status": "over_current"}` |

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

// 5. Home Assistant association (the integration; they need the connection they arrive on)
{ "id": 20, "cmd": "ha.hello", "instance_id": "<Home Assistant's installation id>" }                  // this connection is Home Assistant
{ "id": 21, "cmd": "ha.associate", "instance_id": "<id>", "instance_name": "Maison" }                  // enrol; refused if another instance has the device
{ "id": 22, "cmd": "ha.status" }

// 6. Query Snapshots / Heartbeat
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
| `GET /api/info` (or `/api/device`) | Device discovery manifest (`device_id`, `device_name`, `ha_instance_id`, `ha_instance_name`, `hostname`, `manufacturer`, `model`, `mac_addr`, `ip_addr`, `ssid`, `capabilities`, `endpoints`). |
| `GET /api/sensors` | Normalized SI + raw hardware sensor readings (`power_meter`, `ambient_light`, `thermal`, `display`, `button`, `dimmer`, `mic_hardware_muted`, `system`). |
| `GET /api/state` | Unified state snapshot across all domains (`device_id`, `model`, `sw_version`, `dimmer`, `display`, `button`, `thermal`, `energy`, `sensors`, `config`, `system`). |
| `GET /api/dimmer` | Current dimmer light entity state + `power_meter` telemetry. |
| `POST \| PUT /api/dimmer` | Control dimmer via Home Assistant light payload (`{"state":"ON","brightness_pct":75}` or `brightness_255`, 0..255) or action payload. |
| `POST /api/dimmer/action` | Execute dimmer action (`on`, `off`, `toggle`, `brightness`, `step`, `mode`, `curve`, `reset_chip`). |
| `GET /api/display` | Current BCT3220 LCD backlight hardware state + `display.json` settings + live `asleep`/`night_active`/`effective_brightness_pct`. |
| `POST \| PUT /api/display` | Control LCD backlight power (`state`: `"ON"`/`"OFF"`), `brightness` (`0..255` or `brightness_pct`: `0..100`), `auto_brightness`, `night_mode_enabled`, `night_start`, `night_end`, `night_brightness` (`1..100`), `night_screen_off`, `night_sleep_timeout_sec` (`1..3600`), and `night_wake_on_button`. |
| `GET /api/button` | Physical wall pushbutton state (`Pressed`, `LastGesture`), gesture timing configuration, and `mic_hardware_muted` privacy latch state. |
| `POST /api/screen` | Send UI navigation command (`"home"`, `"settings"`, `"notifications"`, `"next"`, `"prev"`) or touch click (`{"command": "click", "x": 85, "y": 160}`) to `org.mixpad.UI`. |
| `GET /api/ha` | The Home Assistant association: `{"associated", "instance_id", "instance_name", "connected"}`. `connected` is true while the integration of the associated instance has a WebSocket open (it said `ha.hello`, and keeps talking). Pushed as `ha` events, and in the first `state` frame. |
| `POST /api/ha/dissociate` | Remove the association. `{"instance_id": "..."}`: Home Assistant says it has removed the device (cleared if it is the associated instance; 409 for another). `{}`: the user, in the web console; with Home Assistant connected it is asked (a `ha_dissociate` push) to delete the device and the call returns once the association is gone (504 if it never confirms). With Home Assistant not connected the removal is disregarded (409 with `needs_confirm`) unless `{"force": true}`, which clears it here. |
| `GET /api/system/time` | Current local time/date/timezone/UTC offset, `ntp_enabled`, `ntp_servers`, `ntpd_running`, `rtc_available`, and available `timezones`. |
| `POST \| PUT /api/system/time` | Update `timezone`, `ntp_enabled`, `ntp_servers` (persisted via `org.mixpad.Config` `system` namespace) or set manual `datetime` / `date` + `time` and sync `/dev/rtc0` (`hwclock -w`). |
| `POST /api/system/time/sync` | Trigger immediate one-shot NTP clock sync (`ntpd -q -n`) and write `/dev/rtc0`. |
| `POST /api/system/reboot` | Commit settings and trigger device reboot (exposed in the Web UI `System & Time` tab reached via the header time pill). |
| `GET /api/config` | Return all configuration namespaces from `org.mixpad.Config`. |
| `GET /api/config/<ns>` | Return key-value settings for a single namespace (`dimmer`, `coordinator` [`listen_button`, `hold_ramp_enabled`], `button`, `display`, `system`, `network`, `mqtt`, `syslog`). |
| `POST \| PUT /api/config/<ns>` | Validate and persist updates to versioned JSON in `/userdata/cfg/` (e.g. `network.json` triggers `/oem/apply_network.sh` live). |
| `POST /api/config/<ns>/reset` | Restore factory defaults for the namespace's JSON file. |
| `GET /api/wifi/status` | Current Wi-Fi link status (`connected`, `ssid`, `bssid`, `rssi`, `quality_pct`, `speed_mbps`, `freq`, `ip`, `mac`, `wpa_state`). |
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

## 4. Future Roadmap: Multimedia, Voice Intercom & Bluetooth Proxy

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
        CUSTOM["custom_components/openmixpad<br/>(Unified HA Integration)"]
        MA["Music Assistant"]
        WEBRTC["HA WebRTC / Intercom Card"]
    end

    WEBD <-->|WebSocket /api/ws<br/>Control, Sensors & BLE Proxy| CUSTOM
    WEBD -->|GET /api/audio/a2dp.wav<br/>Live Radio Stream URL| MA
    STREAM <-->|Two-Way Audio + Video Feed| WEBRTC
    STREAM <-->|Media Player / Voice Assist| CUSTOM
```

### Planned Feature Modules

1. **Custom Home Assistant Integration (`custom_components/openmixpad`)**:
   - **State of the work.** The integration exists and passes its tests against a fake device (`scripts/test.sh ha`). `scripts/ha.sh check` also runs it against a real Home Assistant and a real device: config flow, entity states against the device's own API, and the light, a number and a select, each put back. That check passes; the button event, availability when the device goes away, and long-run behaviour have not been tried live. The list below is the target; what is built differs in these ways:
     - Entities: `light` (dimmer, and the screen backlight as a config entity), `sensor`, `binary_sensor`, `event`, `number` (fades and minimum level for a dimmer only, button timing, night-mode level and timeout), `select` (curve, power-on behaviour; the curve only for a dimmer), `switch` (night mode and its options), `time` (night start and end). There is **no** dimmer/switch mode entity: that stays on the device.
     - `event` (the button): fires for the five gestures above only. Not built yet: the entity feed below, media, camera and BLE.
     - Connection: the device is the server, so the integration reconnects. It sends a `ping` RPC every 5 s and treats 15 s without any frame as a dead link; entities are unavailable while the socket is down. Brightness is sent as `brightness_pct`, because `executeWSCommand` does not pass `brightness_255` on. Settings go through `config.set` (string values, ranges validated by `configd`); the curve goes through the `dimmer` command so it reaches the hardware.
     - Setup: host, port (8080 by default) and optional Basic-auth credentials, over plain `ws://`. No discovery yet.
     - Reporting: a sensor that jitters by a hundredth of a watt would make Home Assistant record a new state every few seconds. Each of power, voltage, current, energy, illuminance, Wi-Fi signal and processor temperature has a **minimum** and a **maximum** interval (`homeassistant.<sensor>_min_sec` and `_max_sec`, set per sensor under the Home Assistant pill of the web console and read live from the device; the minimum cannot exceed the maximum) and a **deadband** (the sensor's `_delta`, a minimum change in its own unit, or, for power, voltage, current and illuminance, a built-in percentage of the value when that is larger: the deadband is the larger of the two). A reading is reported (1) never sooner than the minimum interval after the last report, however big the change: it is held and goes out with the latest value once the minimum has passed; (2) at once, once the minimum has passed, when it is more than the deadband away from the value last reported; (3) otherwise, if it differs at all, once the maximum interval has passed since the last report (a moving window: it restarts at every report, small or big, so with a 30 s maximum a report at T and at T+10 followed by tiny changes is flushed at T+40); (4) never, if it equals the value already reported. The defaults are power 0.02 W or 1%, voltage 0.2 V or 0.5%, current 5 mA or 2%, energy 0.001 kWh, illuminance 1 lx or 10%, Wi-Fi signal 3 dB, processor temperature 1 degree; with a delta of 0 every change counts (for the sensors that have no built-in percentage). Reconnecting reports the current values at once. The device itself publishes every reading; the dimmer measures power and voltage only every 10 s (current and energy follow) and the sensors frame goes out every 5 s, so no sensor can update faster than that whatever its minimum. The policy is in `custom_components/openmixpad/reporting.py`.
     - Switch mode: there is no mode entity (the mode is changed on the device only), but the integration follows it. While the device is a switch the light is declared on/off only, so Home Assistant shows a toggle and not a slider that could only give 100%, and the settings that shape a dimmer (fade on, fade off, minimum level, dimming curve) are not provided at all and are removed from the entity registry if they were there. What happens after a power loss, the button timing and night mode mean the same for a switch and stay. When the mode changes while Home Assistant is running, the config entry reloads (a second of unavailability) and the entities follow the mode in both directions, with the same entity ids and the device's own values.
     - Association: a device is associated with one Home Assistant, identified by its installation id (`homeassistant.helpers.instance_id`, which survives a rename), and the device keeps it with the instance's name in `ha_link.json` (config namespace `ha_link`, apart from the update intervals so resetting those never drops it). The integration says `ha.hello` on every connect and enrols with `ha.associate` when it sets up; the config flow refuses a device another Home Assistant has (`associated_elsewhere`), and so does setup if the device acquired another owner meanwhile. The device ends a Home Assistant connection that is silent for 20 s (the integration pings every 5 s), so the console's header pill is grey when there is no association, green when the associated instance is connected and red when it is not. Removing the device in Home Assistant (deleting the integration entry, or the device, which the integration allows and turns into the removal of its entry) tells the device (`POST /api/ha/dissociate`), best effort. The user can also remove the association in the web console's Home Assistant tab: with Home Assistant connected the device pushes `ha_dissociate`, the integration removes its entry, which tells the device back, so both sides end together. With Home Assistant not connected the console warns that it cannot be told and, if the user insists, clears it on the device; a Home Assistant that still has the device then enrols it again when it reconnects (it still considers the device its own). Firmware from before associations works as before, without them.
     - Names: the Home Assistant device, and so the start of every entity id (`light.cuisine`, `sensor.cuisine_voltage`), is the **device name** set in the System & Time tab of the web console (`system.device_name`, sent as `device_name` in `GET /api/info` and the state). A device with none set names itself `OpenMixPad-` and the last three bytes of its Wi-Fi MAC, so two units never share a name by default. The device's hostname comes from it too (accents lose their accent, other characters become hyphens), so the name is the one thing to set; syslog writes that hostname on every line. It is not the light's name (`dimmer.name`), which is what the touch screen shows. Unique ids come from the device id, so two units never clash even if they were given the same name: Home Assistant adds `_2` to the second one's ids. Home Assistant fixes an entity id when the entity is first registered, so renaming the device later renames it in Home Assistant but not the existing ids.
   - **Planned: entity feed for the touch screen.** The integration, not the device, talks to Home Assistant's API: it pushes the list of entities the user exposed (a domain and entity filter in its options flow, like the HomeKit bridge) with their name, icon, unit and rendered state over the same WebSocket, and the device keeps the last values so its pages still draw when Home Assistant is down. Pages hold up to three tiles (1+1+1, 2+1, 1+2 or 3); the web console edits the layout. The device needs a read deadline on this socket so it can tell when Home Assistant has gone.
   - Connects to `ws://<host>/api/ws` and queries `GET /api/info` for automatic device discovery.
   - Registers all core entities under one unified MixPad D1 device:
     - `light.mixpad_dimmer` (brightness `0..255`, on/off, effect/curve selection)
     - `light.mixpad_display` (LCD backlight brightness & power)
     - `sensor.*` (Voltage `V`, Active Power `W`, Conduction `%`, Ambient Illuminance `lx`, SoC/GPU Temperature `°C`, Wi-Fi RSSI `dBm`)
     - `binary_sensor.*` (Physical Button Pressed, Hardware Fault Alarm, Relay Closed, Microphone Hardware Muted / Privacy Latch)
     - `event.mixpad_button` (`single_click`, `double_click`, `triple_click`, `hold_start`, `hold_release`)
     - `select.*` & `number.*` (Dimmer Mode, Dimming Curve, Fade Duration, Night Mode)

2. **`media_player` Entity (Speaker Playback for TTS, Chimes & Music Assistant)**:
   - Hardware: RK809 Class-D speaker amplifier (`amixer sset 'Playback Path' 'SPK_HP'`, ALSA `hw:0,0`).
   - Implementation:
     - **Direct HTTP Playback (`POST /api/media/play`)**: Accepts a media/TTS URL or audio upload from Home Assistant and streams it to ALSA.
     - **Synchronized Multi-Room Audio**: Run `squeezelite` (`SlimProto`) or `wyoming-satellite` on the MixPad so Music Assistant and Home Assistant see it as a native, low-latency synchronized speaker player.

3. **Microphone Source & Two-Way Video/Audio Intercom**:
   - Hardware: Dual PDM digital MEMS microphones (`hw:0,1`, channels 2 & 3 @ 16 kHz) + RK809 speaker + video/camera feed.
   - Implementation:
     - **`go2rtc` (WebRTC / RTSP)**: Home Assistant Core (2024.11+) integrates `go2rtc` natively. Running `go2rtc` (or Go RTSP/WebRTC streaming) on the MixPad bridges the ALSA PDM microphones, RK809 speaker, and video stream into a sub-200ms **Two-Way WebRTC Video Intercom** card in Home Assistant.
     - **Wyoming Protocol**: Exposes the dual MEMS microphones (with `/oem/lib/libnearfespx.so` AEC/beamforming) to Home Assistant's **Assist** voice pipeline.

4. **Bluetooth A2DP Sink $\rightarrow$ Music Assistant Radio Station**:
   - Hardware: RTL8723DS Bluetooth (`hci0`) with `/usr/bin/bluealsa` (`--profile=a2dp-sink`).
   - Implementation:
     - A phone or tablet pairs to the MixPad D1 over Bluetooth and plays audio to the BlueALSA `a2dp-sink`.
     - `mixpad_webd` captures the PCM stream from BlueALSA and serves it as a live chunked HTTP audio stream (`GET http://<ip>/api/audio/a2dp.wav` or `.flac`).
     - **Music Assistant** adds `http://<ip>/api/audio/a2dp.wav` as a custom **Radio Station stream URL**, allowing Bluetooth audio sent to the wall switch to be broadcast across any speaker group in the home.

5. **Bluetooth BLE Proxy for Home Assistant**:
   - Hardware: RTL8723DS (`hci0` on `/dev/ttyS1`). Note: during Wi-Fi Recovery SoftAP mode, `mixpad_ble_improv` owns `hci0` exclusively via `/tmp/ble_recovery_lock`; in normal Station mode, `hci0` is free for BLE proxying.
   - Implementation:
     - The custom Home Assistant integration subclasses `habluetooth.BaseHaRemoteScanner` and `HaBluetoothConnector`, forwarding raw BLE advertisements and GATT connections over `/api/ws` binary/JSON WebSocket frames (or ESPHome port `:6053`).
