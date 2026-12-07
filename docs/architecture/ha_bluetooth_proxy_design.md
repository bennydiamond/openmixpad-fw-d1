# Home Assistant Bluetooth Proxy Design

> **Status:** Design / Planned, 2026-12-06 (tracked in [`docs/TODO.md`](../TODO.md)). Nothing is built. Phase 0
> (measurements on the device, and a trial of [btproxy](https://github.com/yuzi-co/btproxy)) is done: §3.
> **Owns:** the BLE proxy, its settings, its sharing of the radio with Wi-Fi, its handoff with BLE Improv, the
> web console's Bluetooth page and the Bluetooth entities in Home Assistant.
> **Does not own:** the Bluetooth hardware ([`bluetooth_rtl8723ds.md`](../hardware/bluetooth_rtl8723ds.md)), BLE
> Improv and the Wi-Fi modes ([`wifi_recovery_and_provisioning.md`](wifi_recovery_and_provisioning.md)), process
> tiers ([`dbus_daemons_and_ipc.md`](dbus_daemons_and_ipc.md) §6), the A2DP sink
> ([`web_api_and_ha_integration.md`](web_api_and_ha_integration.md) §5), Bluetooth pairings in backups
> ([`settings_backup_and_restore.md`](settings_backup_and_restore.md)).

---

## 1. Goals and constraints

1. **A Home Assistant Bluetooth proxy**: the MixPad's radio extends Home Assistant's Bluetooth range. It forwards
   advertisements (sensors, beacons, trackers) and lends **connection slots**, so that Home Assistant integrations
   that must connect to a device (locks, some lights, plant sensors) can connect through the MixPad.
2. **As little of our own code as possible.** The proxy itself is [btproxy](https://github.com/yuzi-co/btproxy)
   (§4), an actively maintained Go program that Home Assistant adopts like an ESP32 proxy. Our code supervises it,
   configures it and shows its state.
3. **On/off from two places**: the web console's new **Bluetooth** page, and a `switch` on the MixPad's device page in
   Home Assistant. Both change the same setting.
4. **Wi-Fi recovery comes first.** BLE Improv owns the Bluetooth side of the radio whenever the setup hotspot is
   up. The proxy runs only in `sta` (owner's decision, 2026-11-30, `wifi_recovery_and_provisioning.md` §6.7). The
   handoff is in §6.
5. **No Home Assistant, no scanning** (§6.3).
6. **The radio is shared with Wi-Fi.** The proxy backs off when the device streams video or voice (§7).
7. **Bluetooth stays off when nothing uses it**, as it is today in `sta`: `hci0` down, `bluetoothd` stopped.

---

## 2. What a Home Assistant Bluetooth proxy can be configured to do

The reference is ESPHome's `bluetooth_proxy` and `esp32_ble_tracker`. Home Assistant's Bluetooth stack
(`habluetooth`, `bleak-esphome`) is written around them, so their options are what a proxy is expected to
offer. Two different settings are both called "active". Keeping them apart avoids most confusion:

| Setting | ESPHome name | What it means | Who controls it |
| :--- | :--- | :--- | :--- |
| **Connections** (proxy "active") | `bluetooth_proxy: active` | The proxy accepts GATT connections from Home Assistant. Off: advertisements only | The proxy (setting) |
| **Scan type** (scan "active" / "passive") | `scan_parameters: active` | Active: after an advertisement, the proxy sends a scan request and gets the scan response (often the device's name). Passive: listens only. Passive costs no battery on the remote devices and is enough for normal operation; active mostly helps when a device is first added | **Home Assistant, at run time.** With a proxy that reports its state and mode, Home Assistant asks for passive or active and opens short active windows when one of its integrations needs them. A fixed setting on the proxy is a fallback |
| **Scan interval** | `interval` (default 320 ms, 2.5 ms to 10.24 s, 0.625 ms steps) | How often a scan window starts | The proxy |
| **Scan window** | `window` (30 ms without Wi-Fi coexistence; = interval with it) | How long it listens in each interval. `window / interval` is the share of Bluetooth airtime used for scanning | The proxy |
| **Connection scan window** | `connection_scan_window` (30 ms) | A smaller window used while a connection is open, so scanning does not take the connection's radio time | The proxy |
| **Connection slots** | `connection_slots` (3; up to 9, 5 recommended at most) | How many devices Home Assistant may connect to through the proxy at once. A device that stays connected keeps its slot | The proxy. Home Assistant reads the free count |
| **GATT service cache** | `cache_services` (on) | Remember a device's services to make reconnecting faster | The proxy, or Home Assistant (remote caching) |
| **Pairing / bonding** | feature flag `PAIRING` | Home Assistant may ask the proxy to pair (bond) with a device | The proxy offers it. Home Assistant uses it |
| **Clear cache** | feature flag `CACHE_CLEARING` | Home Assistant may tell the proxy to forget a device's cached services | Same |

### 2.1 Which proxy connects to a device

In Home Assistant's model the **proxy does not choose devices to connect to**. A Home Assistant integration asks
to connect to an address, and Home Assistant picks among the connectable scanners that have recently heard that
address and have a free slot. So "which device to connect to" is not a setting a proxy has. What a proxy can
filter is which advertisements it forwards (btproxy's `-adv-allow` / `-adv-deny`); a device it does not forward is
one Home Assistant will not connect to through it.

### 2.2 Do devices need to be paired through the proxy?

Mostly no. Most Home Assistant Bluetooth integrations connect without a Bluetooth bond. Where a device needs a
secret, it is usually an application key that Home Assistant keeps in its own configuration and sends over the
connection (a lock's key, a sensor's bind key). Home Assistant opens these connections on demand. A smaller set
of devices refuse to be read or written until they are **bonded** at the Bluetooth level:

- **The bond lives on the proxy that paired**, under its adapter's address. A bonded device may then ignore every
  other proxy (btproxy's README reports one that did). The device stays tied to this MixPad.
- **btproxy pairs "Just Works" only**: when Home Assistant asks for it, or by itself when a device refuses a read
  for lack of encryption. A device that insists on a passkey or a number comparison does not pair (§8.3).

The web console therefore needs **scan, pair and forget**, not "connect": a connection opened from the console would
only take a slot Home Assistant expects to have.

---

## 3. Phase 0: what was measured on the device (2026-12-06)

btproxy 0.10.0 (arm64 release, then a patched build, §4.2) was run from `/tmp`, on the loopback address only,
without mDNS, against an `aioesphomeapi` client through an SSH tunnel. Afterwards the device was put back as it was
(`hci0` down, nothing left in `/tmp`).

| Question | Result |
| :--- | :--- |
| **Rate of the Bluetooth UART** | **1,500,000 baud** while running (`rtk_hciattach` starts at 115200 and switches after loading the firmware). About 150 KB/s: no limit for the proxy, and enough for A2DP |
| **btproxy on kernel 4.4** | Its kernel backend starts (no `bluetoothd`, no D-Bus), powers `hci0` on, and serves the ESPHome API (feature flags 255: everything). **Scanning fails** until a one-line fix (§4.2). With it: scanner `RUNNING`, 30 devices heard in 60 s, 7.4 MB resident, CPU near zero |
| **Passive scanning in btproxy** | Not on this kernel: btproxy's passive mode needs advertisement monitors (kernel 5.10+). It logs `this kernel has no advertisement monitors, scanning actively only` |
| **Advertisements forwarded by btproxy** | 4 to 5 a second. Its scan is the kernel's discovery, which keeps the controller's duplicate filter on: each device is reported about once per 10.24 s discovery cycle (90th percentile of the gap between two reports of a device: 10.7 s) |
| **The kernel's discovery listens all the time** | On 4.4 its scan interval and window are both 11.25 ms: **100 % of Bluetooth airtime**, with no setting in btproxy |
| **Cost to Wi-Fi of that 100 % scan** | 8 MB transfers over SSH, 4 alternating rounds, idle vs scanning: **download 9.7 → 8.3 Mbit/s (−15 %), upload 19.9 → 16.2 Mbit/s (−19 %)**; ping to the router slightly higher and more variable. Wi-Fi: channel 2, RSSI −49 dBm, 72 Mbit/s link |
| **Our own scan through raw HCI commands** | Accepted on this kernel and controller (`LE Set Scan Parameters` and `LE Set Scan Enable`, status 0). **Passive works.** Advertising reports per second, duplicate filter off, interval 320 ms: passive 100 % **122**, 31 % **47**, 9 % **12**, passive 2 % (interval 1280 ms) **3**, active 9 % **14** |

What this means:

- **btproxy is the right base.** It does everything a proxy must, on our kernel, with one small fix.
- **Its scan is the weak part on this kernel.** Our requirements (passive scanning, a window in percent, backing off
  under video) and the quality of the data (25 times more reports with the duplicate filter off) all point the same
  way: drive the scan with raw HCI commands, as the table shows works, instead of the kernel's discovery. That is a
  feature to add to btproxy (§4.2).
- **The cost of scanning to Wi-Fi is real but moderate** at 100 %: camera video (1 to 4 Mbit/s) still fits. A smaller
  window while video plays is still worth having, and at 9 % the cost should be small (to measure once the window
  exists).

---

## 4. Architecture

```mermaid
flowchart LR
    subgraph MixPad
        WF["wifi_failover.sh<br/>(mode: sta / lost / silent_ap / probe / full_ap)"] -->|/tmp/wifi_setup_state| SUP
        IMP["mixpad_ble_improv<br/>(hotspot modes only)"] -.->|/tmp/ble_recovery_lock| SUP
        CFG["mixpad_configd<br/>bluetooth.json"] --> SUP
        UID["mixpad_uid<br/>(video, media, voice state)"] -->|radio pressure| SUP
        SUP["mixpad_btd (new, Go, small)<br/>supervises btproxy"] -->|"start / stop, flags,<br/>scan profile"| BTP["btproxy (third party)<br/>kernel backend"]
        BTP -->|mgmt, HCI, L2CAP sockets| HCI[("hci0<br/>RTL8723DS")]
        SUP <-->|D-Bus org.mixpad.Bluetooth| WEBD["mixpad_webd<br/>REST + /api/ws"]
    end
    BTP <-->|"ESPHome API :6053, encrypted<br/>mDNS _esphomelib._tcp"| HAE["Home Assistant<br/>ESPHome integration"]
    WEBD <-->|/api/ws| HAO["openmixpad integration<br/>(the on/off switch)"]
```

### 4.1 btproxy, and how Home Assistant sees it

- **Home Assistant adopts it through its own ESPHome integration** (discovered over mDNS, port 6053). All of Home
  Assistant's proxy features come with it: the scanner state and mode, the short active windows, the slot
  accounting, pairing, cache clearing, connection parameters. This replaces the custom scanner and bleak backend
  the first version of this design planned in our integration (owner's decision 1 is now this; §11).
- **One device page.** Our integration registers the MixPad with its Wi-Fi MAC as a network connection
  (`entity.py`), and btproxy's ESPHome device carries the MAC of the first network interface (`-mac`, set
  explicitly to `wlan0`'s). Home Assistant merges devices that share a connection, so the proxy's entities should
  appear on the MixPad's own page, under two integrations. To confirm with the first Home Assistant trial.
- **What btproxy adds to that page**: diagnostic sensors (advertisement rate, connection slots, success rate,
  memory, the scan setting, the last problem), a **Scanning** switch, restart buttons (disabled by default), and a
  firmware update entity (turned off with `-update-check=false`, since our update packages carry it). Its Scanning
  switch next to ours is confusing (§8.2).
- **Encryption.** Without a key the ESPHome API takes anyone on the network. `mixpad_btd` generates a key once
  (32 random bytes, `/userdata/cfg/btproxy.key`, root only) and starts btproxy with `-encryption-key-file`. The web
  console shows it, with a copy button, for Home Assistant's "encryption key" prompt when the discovered proxy is
  added. (btproxy's `-encryption-provision`, where Home Assistant sets the key itself, leaves the API open to the
  first comer until Home Assistant adopts it; not used.)

### 4.2 What btproxy needs before we use it

| Change | Why | Size |
| :--- | :--- | :--- |
| **Kernel 4.4: a management command the kernel does not know** returns 0 from `write`, then the kernel sends its "unknown command" reply as usual. Go reports the 0-byte write as `unexpected EOF`, so btproxy never sees the reply and never falls back to active scanning | Without it btproxy cannot scan at all on this kernel | 6 lines in `internal/ble/kernel/linux.go` (`mgmtSocket.Command`): treat `io.ErrUnexpectedEOF` as written and wait for the reply. Built and tested on the device |
| **A raw HCI scan**: `-scan-interval` and `-scan-window` (or a percentage), driving `LE Set Scan Parameters` / `LE Set Scan Enable` on a raw socket with the duplicate filter off, instead of the kernel's discovery. Advertisements are already read from the HCI monitor; the pause around a connect stays | Passive scanning and a window on kernels without advertisement monitors; 25 times more reports than discovery here (§3). Useful upstream for every older kernel (routers, old boards) | A new scan path in the kernel backend. Phase 0 checked that the controller and kernel accept it |
| **Changing the scan at run time from the host**: pause, resume, and switch between two scan settings, without a restart (a restart drops the connections and makes the proxy unavailable in Home Assistant for seconds) | The video back-off of §7 happens every time a camera opens | Small: a signal (`SIGUSR1` / `SIGUSR2`) or a Unix socket; or `mixpad_btd` uses the ESPHome API locally (§4.3) for pause, and only the window needs new code |
| Optional: a flag to leave out the Scanning switch and the restart buttons | Our switch is the on/off (§8.2) | Small |

**Upstream first.** These are offered to btproxy as issues and pull requests, so that we use its releases rather
than carry a fork. Until they are merged, we build from a pinned upstream commit with our patches (§4.4). Opening
the issues and pull requests is an outward action, done when the owner says so.

### 4.3 `mixpad_btd` (new daemon, small)

- Go, in `src/go/mixpad`. **Tier 4** (`nice +10`, `oom_score_adj +400`, `userland` cgroup), started by
  `user_services.sh` under `proc_limits.sh supervise`: the slot already reserved for "BLE proxy" in
  `dbus_daemons_and_ipc.md` §6. btproxy runs as its child, so it inherits the tier; the memory cap goes on btproxy
  (target 24 MB of address-space headroom over the measured 7.4 MB resident, to check under load).
- It **starts and stops btproxy** by the rules of §6, builds btproxy's flags from the settings (§5), and turns radio
  pressure (§7) into scan changes.
- It reads btproxy's state from `-status-file /tmp/btproxy-status.json` (every 5 s, JSON) and its numbers from
  `-metrics 127.0.0.1:9101` (Prometheus text, loopback only), and publishes them on D-Bus
  (`org.mixpad.Bluetooth`: `GetStatus`, signal `StatusChanged`) for `mixpad_webd` and `mixpad_uid`.
- For the console's scan and pairing (Phase 3) and for pausing the scan, it is a **local ESPHome API client** of
  btproxy (btproxy takes 16 clients): subscribe to raw advertisements, `bluetooth_device_pair` / `unpair`, the Scanning
  switch, `bluetooth_scanner_set_mode`. A Go ESPHome API client is protobuf over TCP with the Noise handshake;
  btproxy's own `internal/api` has both sides and is MIT.
- Its name must not contain `ble_proxy` or `bt_proxy`, which Improv kills by name.

### 4.4 Building and shipping btproxy

- **Source in the repository, pinned**: a git submodule of the upstream repository at a release tag, like
  `integrations/home_assistant`, with our patches as files applied by the build until upstream has them.
- **Built by our container, without network** (a project rule): its Go modules vendored (`go mod vendor`), all
  MIT or BSD. Same Go version as ours (1.27.4). `CGO_ENABLED=0`, static, about 4.3 MB.
- Installed by the update package like our daemons; listed in `NOTICE` with its MIT licence (and its dependencies'
  licences).
- Updating btproxy is then: move the submodule to the new tag, rebuild, test on the device.

---

## 5. Settings: `mixpad_configd` namespace `bluetooth`

`/userdata/cfg/bluetooth.json`, read and written like the other namespaces (`GET`/`POST /api/config/bluetooth`).
Most keys become btproxy flags; `mixpad_btd` restarts btproxy when one changes (rare: settings, not run-time
changes).

| Key | Values | Default | btproxy |
| :--- | :--- | :--- | :--- |
| `proxy_enabled` | bool | **`false`** (owner, 2026-12-06) | btproxy runs or not |
| `connection_slots` | **1 to 3** (owner) | `2` | `-connections` |
| `scan_window_pct` | **1 to 100 %** (owner: the window as a percentage) | `9` | `-scan-interval 320ms -scan-window <pct × 320 ms>` (§4.2); the interval fixed at 320 ms, ESPHome's default |
| `scan_mode` | `auto`, `passive`, `active` | `auto` | `-scan-mode`; `auto` leaves it to Home Assistant |
| `coex_policy` | `ignore`, `reduce`, `pause` | **`reduce`** (owner) | run-time changes, §7 |
| `adv_deny` | list (addresses, prefixes, `uuid:`, `mfr:`) | empty | `-adv-deny` |
| `adv_deny_random` | bool | `false` | `-adv-deny-random` (drops phones' private addresses, and with them phone presence) |
| `avoid_wifi` | bool | `true` | `-avoid-wifi <wlan0 channel>`, read from `iw dev wlan0 info` when btproxy starts and when the channel changes |
| `friendly_name` | text | the device name | `-friendly-name` |

Fixed, not settings: `-listen :6053`, `-mdns-iface wlan0`, `-mac <wlan0 MAC>`, `-name <hostname>-ble`,
`-bond-dir /userdata/lib/btproxy` (written only when a device pairs), `-encryption-key-file`, `-update-check=false`,
`-status-file`, `-metrics 127.0.0.1:9101`, `-stall-timeout 3m`.

- **`-avoid-wifi`** keeps BLE connections off the Bluetooth data channels that overlap the Wi-Fi channel (the
  device's Wi-Fi was on channel 2 during Phase 0). It does not change scanning, which uses the advertising channels.
  btproxy reports whether the controller took the command; to check on the RTL8723DS.
- The file joins the settings items of the backup (owner: `settings_backup_and_restore.md`), and so does
  `/userdata/lib/btproxy` (the bonds: an identity item, like `bluetooth`, useful only on the same device). A factory
  reset erases both. The key file goes with the Home Assistant link items: restoring it on another device would
  make Home Assistant connect to the wrong proxy with a valid key.

---

## 6. Ownership of the radio: Improv, the Wi-Fi modes and Home Assistant

### 6.1 When btproxy runs

`mixpad_btd` runs btproxy only when **all** of these hold:

1. `proxy_enabled` is on.
2. `/tmp/wifi_setup_state` says `mode=sta`, and has said so for **10 s** (so that the 30 s `probe` and a flapping
   link do not start it). `probe`, `lost`, `silent_ap` and `full_ap` all stop it.
3. `/tmp/ble_recovery_lock` is absent, or names a process that is gone.
4. `bluetoothd` is not running (btproxy's kernel backend refuses to share the controller with it; in `sta`,
   `wifi_failover.sh` has already stopped it).

### 6.2 Handoff with BLE Improv

| Event | Who does what |
| :--- | :--- |
| `sta` → `lost` (outage) | `mixpad_btd` sees the mode change (inotify on the state file, with a 2 s poll as fallback) and stops btproxy with SIGTERM: it drops its connections, sends mDNS goodbyes and exits. `mixpad_btd` then brings `hci0` down and empties `/tmp/bt_owner`. Improv is at least 180 s away |
| `sta` → `full_ap` (7 presses, at any moment) | `wifi_failover.sh` writes the mode first, then **waits up to 3 s** for `/tmp/bt_owner` to be empty before starting `bluetoothd` and Improv. It continues after 3 s regardless: the hotspot has priority. Improv's own eviction (it kills any process holding a Bluetooth socket) is the backstop: it would kill a stuck btproxy. `mixpad_btd` does not restart btproxy while the lock exists |
| Hotspot → `sta` | Unchanged: `start_station_mode` kills Improv and `bluetoothd`, disables advertising and brings `hci0` down (each tool under `timeout 3`). After 10 s of `sta`, `mixpad_btd` brings `hci0` up, sends an HCI Reset (clearing Improv's advertising data), and starts btproxy |
| btproxy crashes | `mixpad_btd` restarts it with a back-off (2 s, doubling, up to 60 s), only while §6.1 holds |

- `/tmp/bt_owner` (RAM): `btproxy <pid>`, `improv <pid>`, or empty. The web console shows it.
- Nothing in this path calls `bluetoothctl`, which can hang (`wifi_recovery_and_provisioning.md` §6.8).
- The rule of `wifi_recovery_and_provisioning.md` §6.3 is unchanged: the two never share the Bluetooth side, and the
  hotspot always wins. The only change to `wifi_failover.sh` is the bounded wait before Improv.

### 6.3 Without Home Assistant

btproxy **scans only while a client is subscribed** (its scanner reports `idle` otherwise, as measured in Phase 0).
Home Assistant connects to btproxy, not the other way round, so btproxy has to be running and listening for Home
Assistant to come; it then costs about 7 MB of memory and no radio time. When Home Assistant disconnects (restart,
network loss), btproxy drops the connections and stops scanning by itself. Nothing more is needed on our side.

---

## 7. Sharing the radio with Wi-Fi

The RTL8723DS is a 2.4 GHz-only combo chip: Wi-Fi (`wlan0`, 802.11n 1x1) and Bluetooth share the band and, on a
module of this kind, very likely one antenna. Its firmware shares the air by time division. Phase 0 measured the cost
of a 100 % scan: about −15 % download and −19 % upload (§3). The proxy's own traffic also rides on Wi-Fi.

### 7.1 What competes for the radio

| Consumer | Radio | Load | Sensitive to | Status |
| :--- | :--- | :--- | :--- | :--- |
| Camera video on the LCD (HLS via the device's proxy) | Wi-Fi down | Sustained, about 1 to 4 Mbit/s | Stalls, buffering | Built |
| `media_player` audio streams, TTS | Wi-Fi down | 64 to 320 kbit/s | Underruns | Built |
| Pictures (album art, snapshots) | Wi-Fi down | Bursts | Little | Built |
| Update package download, settings backup | Wi-Fi down / up | Large, one-off | Little (time only) | Built |
| Home Assistant WebSocket, and the ESPHome API's advertisement batches | Wi-Fi both ways | Small, constant | Latency | Built / this design |
| Wi-Fi background scans, roaming, `probe` | Wi-Fi | Short, a few times an hour | — | Built |
| Two-way intercom (go2rtc) | Wi-Fi both ways | About 100 kbit/s each way, plus video | **Latency, jitter** | Planned |
| Voice satellite (Wyoming): 16 kHz mic up, TTS down | Wi-Fi both ways | 256 kbit/s up during a session | **Latency** | Planned |
| Multi-room audio (squeezelite) | Wi-Fi down | Sustained, synchronised | **Jitter** | Planned |
| BLE scanning | Bluetooth receive | The window: 1 to 100 % | — | This design |
| BLE connections | Bluetooth both ways | A connection event every 7.5 ms to 4 s; kept off the Wi-Fi channel by `-avoid-wifi` | Missed events, then disconnects | This design |
| A2DP sink | Bluetooth (classic) receive | About 330 kbit/s, continuous | **Underruns** | Planned |

### 7.2 Radio pressure and what the proxy does

`mixpad_uid` already knows when the video overlay is open and when media plays; `mixpad_webd` knows about a
download; the voice satellite and the intercom will report their sessions. They publish a **radio pressure** level to
`mixpad_btd` (a D-Bus property, the highest level wins):

| Level | When | `coex_policy = reduce` (default) | `pause` | `ignore` |
| :--- | :--- | :--- | :--- | :--- |
| `normal` | None of the below | `scan_window_pct` | Same | Same |
| `elevated` | Audio streaming, multi-room, A2DP sink | Window capped at 9 % | Same as `reduce` | The setting |
| `critical` | Camera video on screen, intercom, voice session, update download | Window 2 % (1280 ms / 30 ms) | Scanning paused (the Scanning switch off through the local API); connections kept | The setting |

- A pause longer than **10 minutes** falls back to 2 %, so that Home Assistant does not mark every device as gone
  during a long camera session.
- Leaving a level is delayed by 5 s, so that a short gap between two tracks does not restart the scan.
- `mixpad_btd` applies the levels through btproxy's run-time control (§4.2). Until that exists, `pause` works through
  the local ESPHome API and `reduce` cannot be applied: only the window of the settings is used.
- The web console shows the level and why (`critical: camera video`).
- To measure once the window exists: the camera video at 9 % and 2 %, and with one open connection.

---

## 8. User interface

### 8.1 Web console: the Bluetooth page

A new **Bluetooth** pill, with texts in the web tables (English and French, `localisation_design.md`).

- **Status** (Phase 1): btproxy running or not and **why** (`off`, `waiting for Wi-Fi`, `Wi-Fi setup in progress
  (Improv)`, `starting`, `failed: <last problem>`); Home Assistant connected; scanning or idle, passive or active;
  advertisements per second; connections in use out of the slots; radio pressure; btproxy's version. From btproxy's
  status file and metrics, through `mixpad_btd`.
- **Settings** (Phase 1): the proxy toggle; slots (1 to 3); scan window (%); scan mode; coexistence policy; the
  advertisement filter; keep connections off the Wi-Fi channel; the **encryption key** to give Home Assistant (shown on
  request, with copy), and how to add the proxy in Home Assistant. A short note under the toggle: *Home Assistant
  decides which devices to connect to. Pair here only devices that require it.*
- **Nearby devices** (Phase 3): **Scan** lists the devices heard (address and type, name, signal, last heard,
  connectable, manufacturer, service UUIDs), sorted by signal and updated live, from `mixpad_btd`'s local subscription
  to btproxy. Held in RAM only and never logged: neighbours' phones show up here. A subscription makes btproxy scan,
  so the console's scan is limited to 60 s and needs §6.1.
- **Paired devices** (Phase 3): the bonds in `/userdata/lib/btproxy`, each with **Forget** (`unpair` through the local
  API); **Pair** on a scanned device (`pair` through the local API, Just Works only).

### 8.2 Home Assistant

| Entity | From | Behaviour |
| :--- | :--- | :--- |
| `switch.<device>_bluetooth_proxy` | **openmixpad** (owner: the on/off switch only, 2026-12-06) | `proxy_enabled`. Off: btproxy stops, and its ESPHome entry shows unavailable until it is turned on again. Available while the proxy cannot run (Wi-Fi setup): the switch is the setting, not the state |
| Diagnostic sensors, update entity off | btproxy (ESPHome) | As listed in §4.1 |
| `switch.<proxy>_scanning`, restart buttons | btproxy (ESPHome) | Hidden by the flag of §4.2 if upstream takes it; otherwise disabled by default in Home Assistant (the buttons already are) and documented: our switch is the on/off, theirs pauses scanning only |

Home Assistant's own Bluetooth pages (Settings → Bluetooth: the advertisement monitor and the connection list) also show
what the proxy hears.

### 8.3 On the LCD

- **The settings drawer shows the proxy's state** (owner, 2026-12-06): the Quick Settings sheet (swipe up from the
  bottom of page 0, `_buildQuickSettingsSheet` in `main.dart`) gets a `BLE proxy:` line under its `HA:` line, in the
  same style: `off`, `waiting for Home Assistant`, `scanning · N devices` (with `· N connected` when there are
  connections), `reduced: camera video`, `paused: Wi-Fi setup`, `failed`. Read-only: turning it on and off is done from
  the console or Home Assistant. Long texts scroll (`MarqueeText`, as the Wi-Fi line does). `mixpad_uid` gets the
  state from `mixpad_btd` on D-Bus and sends it to the UI with the system status. Texts in the LCD tables, English and
  French.
- **Passkey pairing** is not possible with btproxy. If it is ever needed, the LCD is where a passkey shown by the
  MixPad would appear; not planned.

---

## 9. Phased rollout

Tracked in [`docs/TODO.md`](../TODO.md).

- **Phase 0 — Measurements and btproxy trial: done** (§3).
- **Phase 1 — btproxy running, advertisements and connections**: the kernel 4.4 fix (upstream, or as a patch); btproxy
  in the repository and the build (§4.4); `mixpad_btd` (start/stop by §6, flags from §5, the key, status to D-Bus);
  the bounded wait in `wifi_failover.sh`; the `bluetooth` namespace; the console's status and settings; the
  openmixpad switch; the `BLE proxy:` line in Quick Settings. Tests: `mixpad_btd`'s state machine and flag building in Go, with a fake
  btproxy; the handoff in `services/tests/wifi_failover_test.sh`; the integration's tests; on the device, Wi-Fi test 2
  of `provisioning_and_hardening.md` §8 with the proxy on, and a first adoption by Home Assistant (one device page or
  two, §4.1).
- **Phase 2 — Scan window and coexistence**: the raw HCI scan and the run-time control in btproxy (§4.2, upstream
  first); radio pressure from `mixpad_uid`; the window and the policy applied; the measurements of §7.2.
- **Phase 3 — Nearby devices and pairing in the console** (§8.1): the local ESPHome API client in `mixpad_btd`.
- **Later, not now — Bluetooth explorer**: an advanced page (web console, and perhaps an LCD popup following
  `ui_design_guidelines.md`) to inspect one device the way phone apps such as nRF Connect do: its advertisement decoded,
  then connect and browse its services and characteristics and read their values. A connection from it takes a slot.

---

## 10. Decided (owner, 2026-12-06)

1. **Transport:** first answer "our own `/api/ws`" (the earlier recommendation); then, to maintain less software, the owner
   asked to evaluate btproxy and use it directly if it can be controlled as needed. Phase 0 shows that it can, with the
   changes of §4.2. The design now uses **btproxy and the ESPHome API**. To confirm (§11).
2. **Proxy off by default. Scan window configurable as a percentage. Connection slots configurable, 1 to 3. Reduce the
   scan while video plays**, as in §7.2.
3. **Home Assistant: the on/off switch only** (no preset or window entity).
4. **The LCD: the proxy's state in the settings drawer** (Quick Settings).

## 11. Open (owner)

1. **Confirm btproxy** over our own WebSocket transport, knowing it adds an ESPHome entry in Home Assistant (merged into
   the MixPad's device page if §4.1 holds).
2. **Upstream:** may we open the issue and pull request for the kernel 4.4 fix, and propose the raw HCI scan and the
   run-time control to btproxy's maintainer? Or carry them as patches first?
3. **Default window**: 9 % (12 reports a second here) or more for presence and room tracking (31 %: 47 a second), now
   that the Wi-Fi cost of 100 % is known to be moderate.
