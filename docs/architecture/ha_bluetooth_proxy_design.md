# Home Assistant Bluetooth Proxy Design

> **Status:** Phases 1, 2, and 3 built and dev-deployed, 2026-12-08 (tracked in [`docs/TODO.md`](../TODO.md)). Phase 0
> (measurements on the device, and a trial of [btproxy](https://github.com/yuzi-co/btproxy)) is done: §3. The proxy is
> **our fork of btproxy** (owner, 2026-12-06), changed for this kernel and radio: §4.2. Phase 1 is built and verified
> (§9, §12.1). Phase 2 (raw HCI scan, control socket, radio pressure and coexistence) is built, dev-deployed on the
> test device and verified for passive scanning, 9 % default window, and live `camera video` coexistence (§12.1.2).
> Phase 3 (passive 1024-entry nearby devices supervisor, dynamic search/sort/max-age filtering, and persistent
> non-random MAC block/unblock in the console) is built, unit-tested, and dev-deployed on the test device for final
> human validation (§8.1, §9).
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
2. **Reuse the protocol, own the radio.** The proxy is **our fork** of [btproxy](https://github.com/yuzi-co/btproxy)
   (§4), an MIT-licensed Go program that Home Assistant adopts like an ESP32 proxy. Its ESPHome API side, which is
   what Home Assistant talks to, stays as upstream wrote it. Its Bluetooth side is ours to change: the scan on
   kernel 4.4 (window, passive and active), run-time control and a local control socket (§4.2). `mixpad_btd`
   supervises it, configures it and shows its state.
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
  way: drive the scan with raw HCI commands, as the table shows works, instead of the kernel's discovery. That is the
  main change in our fork (§4.2).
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
        SUP["mixpad_btd (new, Go, small)<br/>supervises btproxy"] -->|"start / stop, flags"| BTP["btproxy (our fork)<br/>kernel backend + HCI scan"]
        SUP <-->|"control socket<br/>scan profile, pause, devices, pair"| BTP
        BTP -->|mgmt, raw HCI, L2CAP sockets| HCI[("hci0<br/>RTL8723DS")]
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
- **Two device pages, soft-linked** (checked 2026-12-07, Home Assistant 2026.10.4). Our integration registers the
  MixPad with its Wi-Fi MAC as a network connection (`entity.py`), and btproxy's ESPHome device carries the MAC of
  the first network interface (`-mac`, set explicitly to `wlan0`'s). Recent Home Assistant no longer merges devices
  of different integrations that share a connection: each keeps its own page, and the MixPad's page lists the proxy
  under **Linked devices** (*These devices share hardware with this device and are managed by other integrations*),
  `<hostname>-ble` under ESPHome. That is the intended result and needs nothing from us beyond the shared MAC. The
  proxy's entities (diagnostic sensors only, below) are on the linked page.
- **What btproxy adds to that page**: diagnostic sensors (advertisement rate, connection slots, success rate,
  memory, the scan setting, the last problem). Upstream also adds a **Scanning** switch and restart buttons, which
  the fork leaves out (next to our on/off switch they confuse, §8.2), and a firmware update entity (turned off with
  `-update-check=false`, since our update packages carry it).
- **Encryption.** Without a key the ESPHome API takes anyone on the network. `mixpad_btd` generates a key once
  (32 random bytes, `/userdata/cfg/btproxy.key`, root only) and starts btproxy with `-encryption-key-file`. The web
  console shows it, with a copy button, for Home Assistant's "encryption key" prompt when the discovered proxy is
  added. (btproxy's `-encryption-provision`, where Home Assistant sets the key itself, leaves the API open to the
  first comer until Home Assistant adopts it; not used.)

### 4.2 Our fork of btproxy

**Why a fork** (owner, 2026-12-06): the changes below reshape btproxy's scan around this kernel and this radio. Waiting
for upstream to accept them, or carrying a pile of patches on its releases, would cost more than owning the code.

**What stays upstream's:** the ESPHome API server (`internal/api`, protobuf and Noise), mDNS, the GATT client and the
connection slots, pairing, the bonds, the status file and the metrics. That is everything Home Assistant sees, so
Home Assistant keeps adopting the proxy through its ESPHome integration (§4.1).

**What we change:**

| Change | Why | Notes |
| :--- | :--- | :--- |
| **Kernel 4.4: a management command the kernel does not know** returns 0 from `write`, then the kernel sends its "unknown command" reply as usual. Go reports the 0-byte write as `unexpected EOF`, so btproxy never sees the reply and never falls back to active scanning | Without it btproxy cannot scan at all on this kernel | 6 lines in `mgmtSocket.Command` (`internal/ble/kernel/linux.go`): treat `io.ErrUnexpectedEOF` as written and wait for the reply. Built and tested on the device (Phase 0) |
| **An HCI scan backend.** `LE Set Scan Parameters` / `LE Set Scan Enable` on a raw HCI socket, instead of the kernel's discovery: interval and window (`-scan-interval`, `-scan-window`), **scan type passive or active**, the duplicate filter **off**. Advertisements are still read from the HCI monitor, as now | Passive scanning and a window on a kernel without advertisement monitors; 25 times more reports than discovery (§3) | Phase 0 checked that the controller and kernel accept the commands. Home Assistant's run-time mode requests (`bluetooth_scanner_set_mode`) set the scan type; `scan_mode` (§5) can pin it |
| **A connection scan window**, as ESPHome's `connection_scan_window`: a smaller window while a connection is open | Scanning does not take a connection's radio time | The existing pause around a connect attempt stays: many controllers refuse `LE Create Connection` while scanning |
| **A control socket** (`-control-socket /tmp/btproxy.sock`, root only, one JSON object per line): set the scan profile (interval, window, type), pause and resume, subscribe to advertisements, pair, unpair, list the bonds | Run-time changes without a restart (a restart drops the connections and makes the proxy unavailable in Home Assistant for seconds): the video back-off of §7 happens every time a camera opens. It also gives `mixpad_btd` the console's scan and pairing without an ESPHome API client | Applied in place: the current profile is replaced between two scan windows |
| **No Scanning switch and no restart buttons** in the ESPHome entities | Our switch is the on/off (§8.2), and `mixpad_btd` owns the scan: a second switch could leave the proxy in a state it did not choose | **Done**: `-ha-controls=false` (fork commit `9fbc83b`). The entities are not listed, and a command for them from an entity Home Assistant still remembers is ignored. The default keeps upstream's behaviour |

**Risks to check in Phase 2:**

- **The kernel does not know about our scan.** On 4.4 it may start its own passive background scan (for a pending
  LE connection or an auto-connect device), which overwrites our scan parameters, and it may disable scanning around a
  connection it creates. The backend has to read `LE Set Scan Parameters` / `Enable` commands back from the HCI
  monitor and restore its profile when something else changed it.
- **The RTL8723DS's limits:** the smallest window it honours, and whether a 100 % window at a 320 ms interval leaves
  any time for Wi-Fi (Phase 0 measured that the kernel's 11.25 ms / 11.25 ms did).

**How the fork is kept:**

- **A repository of its own, a fork of upstream on GitHub**:
  [`bennydiamond/btproxy-mixpad`](https://github.com/bennydiamond/btproxy-mixpad) (owner, 2026-12-06), next to this
  repository under the same account, with upstream as a remote. Its `MIXPAD.md` describes the branches for
  readers of the fork. Its branches:

  | Branch | Holds | Starts from |
  | :--- | :--- | :--- |
  | `master` | Upstream's `master`, unchanged: the base for merges and for upstream branches | Upstream |
  | `fix/kernel-4.4-unknown-mgmt-command` | **Only** the kernel 4.4 fix, with a test, written to upstream's conventions: ready to offer as a pull request later (§11). Rebased on upstream's `master` before it is offered. **Done** | Upstream `master` at `ca04371` (v0.10.0 and a README change; the version tried in Phase 0) |
  | `mixpad` | **Our implementation**: the fix branch merged in, the vendored Go modules, `MIXPAD.md`, `Makefile.mixpad` and `-ha-controls` (**done**); then the HCI scan backend, the connection scan window and the control socket. The only branch this repository uses (§4.4) | Same |

  Any later change that is useful upstream gets the same treatment: its own branch from upstream, merged into
  `mixpad`. Our own changes live only in `mixpad`.
- **Changes in their own files** where possible (a `hciscan` package next to the kernel backend, a `control` package),
  and **nothing of upstream deleted**, even unused (the BlueZ D-Bus backend, the update check, which is off by
  flag): merging an upstream release then touches few lines.
- **Upstream releases are merged on purpose**, not automatically: read the changelog, merge, run our tests, test on
  the device.
- **Upstream releases reach `mixpad` through `master`**: update `master` from upstream, merge `master` into `mixpad`. Once
  upstream has merged one of our fix branches, the merge brings it back and the branch is deleted.
- Offering the kernel 4.4 fix upstream is an outward action, done only when the owner says so (§11).

### 4.3 `mixpad_btd` (new daemon, small)

**Built** (2026-12-06): `cmd/mixpad_btd` and `internal/btd` in `src/go/mixpad`. First run on the test device the
same day (§12.1).

- **Tier 4** (`nice +10`, `oom_score_adj +400`, `userland` CPU cgroup), started by `user_services.sh` under
  `proc_limits.sh supervise`: the slot reserved for "BLE proxy" in `dbus_daemons_and_ipc.md` §6. The limits are set
  in the shell that becomes the supervisor, before anything starts, so that `mixpad_btd` and btproxy inherit them.
- **Memory:** `GOMEMLIMIT` (12 MiB for `mixpad_btd`, 16 MiB for btproxy, `GOGC=50`), like our other Go daemons. An
  address-space cap (`ulimit -v`) does not suit Go programs, which reserve far more address space than they use.
- It **starts and stops btproxy** by the rules of §6, builds btproxy's flags from the settings (§5), and, in Phase 2,
  turns radio pressure (§7) into scan profiles sent over the control socket (§4.2). All the decisions are in one
  step function that takes the time, run every second and on every settings change, so that the tests drive it with
  a fake device and a fake btproxy.
- **btproxy dies with it**: btproxy is started with a parent-death signal (SIGTERM), so a `mixpad_btd` that is killed
  (the supervisor gives SIGKILL a second after SIGTERM) never leaves btproxy holding the radio. At start it also
  stops any btproxy left running.
- It reads btproxy's state from `-status-file /tmp/btproxy-status.json` (every 5 s, JSON; older than 15 s counts as
  unknown) and publishes it as **`org.mixpad.Bluetooth`**, with the standard properties of `busutil` (as
  `org.mixpad.Energy`: `PropertiesChanged`, `StateChanged`, `GetState`) for `mixpad_webd` and `mixpad_uid`:
  `State` (`off`, `waiting_wifi`, `improv`, `bluetoothd`, `starting`, `running`, `stopping`, `restarting`), `Detail`
  (why, in words), `RadioOwner` (`btproxy`, `improv` or `none`: who holds the Bluetooth side), `Enabled`, `Pid`, `HAClients`, `Connections`, `ConnectionSlots`, `AdvertRate`, `ScanFailed`,
  `Restarts`, `LastError`. btproxy's metrics are not read: the status file has what the console and the LCD show.
- **The D-Bus policy** (`services/dbus/org.mixpad.conf`) lists `org.mixpad.Bluetooth`. `full` update packages ship it
  as `/oem/dbus/org.mixpad.conf` and `system_init.sh` copies it to `/etc` at boot (`software_updates.md`). A dev deploy
  does both: `scripts/deploy.sh dbus_policy` writes it to `/oem/dbus` and through the merged `/etc` path, and reloads the bus. Without it no other
  daemon can call `mixpad_btd`, and on the test device `mixpad_btd` could not own its name either.
- For the console's supervisor view and runtime filtering (Phase 3) it uses the **control socket** too: `seen`
  reads btproxy's 1024-entry RAM-only device cache and `set_adv_deny` updates `adv_deny` / `adv_deny_random` live
  without restarting btproxy or clearing the cache. Published on D-Bus via `GetDevices`. No ESPHome API client is
  needed in `mixpad_btd`.
- Its name must not contain `ble_proxy` or `bt_proxy`, which Improv kills by name.

### 4.4 Building and shipping the fork

- **Source in the repository, pinned**: the submodule `src/go/btproxy` follows the fork's **`mixpad` branch**
  (`branch = mixpad` in `.gitmodules`, URL `../btproxy-mixpad.git`, relative like `integrations/home_assistant`'s),
  pinned at a commit of that branch. Moving to a newer `mixpad` commit is a deliberate submodule update in this
  repository (`git submodule update --remote src/go/btproxy`, then commit the new pointer).
- **The fork builds itself; this repository decides when** (owner, 2026-12-06). How btproxy is built and tested lives
  in the fork, in `Makefile.mixpad` on the `mixpad` branch (`build OUT=<path>`, `test`, `version`). This repository
  provides the toolchain and calls it: `src/Makefile`'s `btproxy` target (part of `go`, so of every full build), and
  `scripts/build.sh btproxy` for it alone. A change to how the fork builds then stays in the fork.
- **Pure Go, built by our container, without network** (a project rule): no cgo anywhere, `CGO_ENABLED=0`, static,
  4.3 MB for arm64; its Go modules vendored on the `mixpad` branch (`go mod vendor`, all MIT or BSD) and built with
  `-mod=vendor GOPROXY=off`. Same Go version as ours (1.27.4). Two builds of a commit are identical byte for byte.
- **Its version** is `<upstream release>-mixpad+<fork commit>` (`0.10.0-mixpad+e3cf205`), set through upstream's own
  `main.version`; `UPSTREAM_VERSION` in `Makefile.mixpad` is raised when a newer upstream release is merged. It shows
  in btproxy's log, its status and its metrics.
- **The binary is tracked**, `build/arm64/btproxy`, like the other binaries in `build/arm64/` (owner, 2026-12-06):
  a rebuild that changes it is committed with the submodule move that caused it, never with an unrelated feature.
- **Tested by `scripts/test.sh go`**, through the fork's `test` target: `gofmt`, `go vet`, and upstream's tests that
  need no cgo or radio (with the `nobluez` and `nonoise` tags too). `go test -race`, which upstream also runs, needs
  cgo and a native C compiler, which our container does not have. The tests we add for the HCI scan backend (command
  encoding, profile changes, restoring the profile when the kernel overwrote it, against a fake HCI socket) and the
  control socket live in the fork and run the same way.
- Installed by the update package like our daemons (an entry in `deploy/package.json`, added with `mixpad_btd` in
  Phase 1, so that it never ships without its supervisor); listed in `NOTICE` with btproxy's MIT licence and copyright, a
  note that it is modified, and its dependencies' licences.
- Updating it is then: merge upstream into `mixpad` through `master` (§4.2), move the submodule, rebuild, test on the
  device.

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
| `scan_mode` | `auto`, `passive`, `active` | `auto` | `-scan-mode`, the HCI scan type (§4.2); `auto` leaves it to Home Assistant |
| `coex_policy` | `ignore`, `reduce`, `pause` | **`reduce`** (owner) | run-time changes, §7 |
| `adv_deny` | list (addresses, prefixes, `uuid:`, `mfr:`, `ibeacon:`, `eddystone:`, `altbeacon:`) | empty | `-adv-deny` at start, updated live via `set_adv_deny` without restart |
| `adv_deny_notes` | JSON map `{ "<target>": { "name": "...", "note": "..." } }` | empty | web console metadata only (advertised name + user description; never passed to btproxy) |
| `adv_deny_random` | bool | `false` | `-adv-deny-random` (drops phones' private addresses, and with them phone presence) |
| `avoid_wifi` | bool | `true` | `-avoid-wifi <wlan0 channel>`, read from `iw dev wlan0 info` when btproxy starts and when the channel changes |
| `friendly_name` | text | the device name | `-friendly-name` |

Fixed, not settings: `-backend kernel`, `-adapter hci0`, `-listen :6053`, `-mdns-iface wlan0`, `-mac <wlan0 MAC>`,
`-name <hostname>-ble`, `-bond-dir /userdata/lib/btproxy` (written only when a device pairs),
`-encryption-key-file /userdata/cfg/btproxy.key`, `-update-check=false`, `-ha-controls=false`, `-status-file
/tmp/btproxy-status.json`; in Phase 2, `-control-socket /tmp/btproxy.sock`. (`-stall-timeout` is for the BlueZ
backend only, and the metrics are not read, §4.3.) `scan_window_pct` and `coex_policy` are stored but not applied
until the fork's HCI scan exists (Phase 2). The Wi-Fi channel for `-avoid-wifi` comes from `wpa_cli -i wlan0
status` (`freq=`) when btproxy starts; a change of channel takes effect at its next start.

- **`-avoid-wifi`** keeps BLE connections off the Bluetooth data channels that overlap the Wi-Fi channel (the
  device's Wi-Fi was on channel 2 during Phase 0). It does not change scanning, which uses the advertising channels.
  btproxy reports whether the controller took the command; to check on the RTL8723DS.
- **Backup (built):** the settings file is the `ble_proxy` item, the bonds in `/userdata/lib/btproxy` the
  `ble_proxy_pairings` item (identity), and the key file is in the `homeassistant` item; `settings_backup_and_restore.md`
  §3 owns the items. A factory reset erases all three (`boot_loop_recovery_and_factory_reset.md`).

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
| `sta` → `lost` (outage) | `mixpad_btd` sees the mode change (it reads the state file every second) and stops btproxy with SIGTERM: it drops its connections, sends mDNS goodbyes and exits. `mixpad_btd` then brings `hci0` down and empties `/tmp/bt_owner`. Improv is at least 180 s away |
| `sta` → `full_ap` (7 presses, at any moment), or any entry into a hotspot | **Built** (2026-12-06): entering a hotspot mode (`enter_hotspot`) publishes the mode before the hotspot starts, as a try of the network already did, so `mixpad_btd` stops btproxy while the hotspot comes up (several seconds). Before it starts `bluetoothd` and Improv, `bring_up_hotspot` **waits up to 3 s** (`wait_bluetooth_released`) for `/tmp/bt_owner` to be empty or to name a process that is gone. It continues after 3 s regardless: the hotspot has priority. Improv's own eviction (it kills any process holding a Bluetooth socket) is the backstop: it would kill a stuck btproxy. `mixpad_btd` does not restart btproxy while the lock exists |
| Hotspot → `sta` | Unchanged: `start_station_mode` kills Improv and `bluetoothd`, disables advertising and brings `hci0` down (each tool under `timeout 3`). After 10 s of `sta`, `mixpad_btd` brings `hci0` up, sends an HCI Reset (clearing Improv's advertising data), and starts btproxy |
| btproxy crashes | `mixpad_btd` restarts it with a back-off (2 s, doubling, up to 60 s), only while §6.1 holds |

- `/tmp/bt_owner` (RAM): `btproxy <pid>` while btproxy runs, else empty; written by `mixpad_btd` only. Improv's
  own lock is `/tmp/ble_recovery_lock`. `mixpad_btd` publishes both as `RadioOwner` (§4.3) for the web console and
  the LCD; the files stay the handoff, so that `wifi_failover.sh` and Improv never depend on D-Bus or on
  `mixpad_btd`.
- Nothing in this path calls `bluetoothctl`, which can hang (`wifi_recovery_and_provisioning.md` §6.8).
- The rule of `wifi_recovery_and_provisioning.md` §6.3 is unchanged: the two never share the Bluetooth side, and the
  hotspot always wins. The changes to `wifi_failover.sh`: the hotspot mode published before the hotspot starts, and
  the bounded wait before Improv.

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

**The switching between Wi-Fi and Bluetooth is not ours to do.** It happens in the chip's firmware and Realtek's
Wi-Fi driver, at a scale of milliseconds that user space could not follow. The Bluetooth controller only takes the
radio for what it was asked to do: during a scan, for the window of each interval (29 ms of every 320 ms at 9 %);
for a connection, its connection events. The rest of the time the radio is Wi-Fi's. So what we control is how much
Bluetooth asks for: the scan window and type, and how many connections are open. The Phase 0 result fits this: at
100 % Wi-Fi slowed down but kept working. Whether the Wi-Fi driver also gets reports of Bluetooth activity (which
lets it plan around a busy link such as A2DP) is not known on this build; it does not matter for scanning.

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
| `critical` | Camera video on screen, intercom, voice session, update download | Window 2 % (1280 ms / 30 ms) | Scanning paused (control socket); connections kept | The setting |

- A pause longer than **10 minutes** falls back to 2 %, so that Home Assistant does not mark every device as gone
  during a long camera session.
- Leaving a level is delayed by 5 s, so that a short gap between two tracks does not restart the scan.
- `mixpad_btd` applies the levels through the fork's control socket (§4.2), without restarting btproxy. Until Phase 2
  builds it, only the window of the settings is used.
- The web console shows the level and why (`critical: camera video`).
- To measure once the window exists: the camera video at 9 % and 2 %, and with one open connection.

---

## 8. User interface

### 8.1 Web console: the Bluetooth page

A new **Bluetooth** pill, with texts in the web tables (English and French, `localisation_design.md`).
**Built** (Phase 1 status and settings): the **Bluetooth** tab and header pill, `GET /api/bluetooth` and `GET
/api/bluetooth/key` (`web_api_and_ha_integration.md` §3); not yet: btproxy's version and radio pressure (Phase 2).
The key is not served on the setup hotspot, whose console asks for no password.

- **Status** (Phase 1): btproxy running or not and **why** (`off`, `waiting for Wi-Fi`, `Wi-Fi setup in progress
  (Improv)`, `starting`, `failed: <last problem>`); Home Assistant connected; scanning or idle, passive or active;
  advertisements per second; connections in use out of the slots; radio pressure; btproxy's version. From btproxy's
  status file and metrics, through `mixpad_btd`.
- **Settings** (Phase 1): the proxy toggle; slots (1 to 3); scan window (%); scan mode; coexistence policy; the
  advertisement filter; keep connections off the Wi-Fi channel; the **encryption key** to give Home Assistant (shown on
  request, with copy), and how to add the proxy in Home Assistant. A short note under the toggle: *Home Assistant
  decides which devices to connect to. Pair here only devices that require it.*
- **Bluetooth Devices Management** (Phase 3, separated below proxy configuration):
  - **Blocked Devices** (placed above Nearby Devices so the dynamic scan table never pushes it down): lists persisted
    `adv_deny` entries from `/userdata/cfg/bluetooth.json` with their advertised name (kept in sync when the device's
    advertised name changes), an inline custom description field + **Save** (`POST /api/bluetooth/block/note`, stored in
    `bluetooth.adv_deny_notes`), and **Unblock** (`POST /api/bluetooth/block`).
  - **Nearby Devices**: always-on passive supervisor table backed by btproxy's 1024-entry RAM-only `seen` cache
    (oldest `last_heard` evicted when full; never logged; zero extra radio cost) via `GET /api/bluetooth/devices`,
    polling every 2 s while the tab is open. Includes a live search bar (name, MAC, details), **Hide random MACs**
    toggle (keeps detected beacons visible), **Hide beacons** toggle, **Connectable** filter (`All devices`, `Connectable only`, `Non-connectable only`), **Max age** filter
    (`10s`..`1h`, `All`), clickable sorting on **Address** (ascending default), **Name**, **Signal**, and **Last
    Heard**, click-to-highlight row tracking across live re-sorts, expandable `▸`/`▾` advertisement details (Flags, TX Power, Appearance, iBeacon, Eddystone-UID, AltBeacon,
    Manufacturer Data, Service UUIDs, Service Data), and **Block / Unblock** for public MACs, static-random MACs
    (`0xC0..0xFF`), and rotating-random devices emitting static unencrypted beacon IDs (`ibeacon:`, `eddystone:`,
    `altbeacon:`).

### 8.2 Home Assistant

| Entity | From | Behaviour |
| :--- | :--- | :--- |
| `switch.<device>_bluetooth_proxy` | **openmixpad** (owner: the on/off switch only, 2026-12-06; **built**) | `proxy_enabled`. Off: btproxy stops, and its ESPHome entry shows unavailable until it is turned on again. Available while the proxy cannot run (Wi-Fi setup): the switch is the setting, not the state |
| Diagnostic sensors, update entity off | btproxy (ESPHome) | As listed in §4.1 |
| `switch.<proxy>_scanning`, restart buttons | btproxy (ESPHome) | Not created: `-ha-controls=false` (§4.2) |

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
  **Built (Phase 1):** `mixpad_uid` reads `org.mixpad.Bluetooth` in its 5-second poll and sends `ble_proxy_status`
  when it changes and to every UI that connects (`uid/ble_proxy.go`; the message is in the Flutter UI README); the UI
  words it (`models/ble_proxy_status.dart`): Off, Waiting for Wi-Fi, Paused: Wi-Fi setup, Paused: Bluetooth in use,
  Starting, Stopping, Waiting for Home Assistant, Scanning (`· N connected`), Failed, coloured as the HA line. No
  line while `mixpad_btd` does not answer. Not yet: the number of devices heard (btproxy does not report it) and
  `reduced: camera video` (Phase 2).
- **Passkey pairing** is not possible with btproxy. If it is ever needed, the LCD is where a passkey shown by the
  MixPad would appear; not planned.

---

## 9. Phased rollout

Tracked in [`docs/TODO.md`](../TODO.md).

- **Phase 0 — Measurements and btproxy trial: done** (§3).
- **Phase 1 — btproxy running, advertisements and connections**: the fork with the kernel 4.4 fix and the submodule
  (**done**, §4.2); `-ha-controls` (**done**); the fork in the build and tests (**done**, §4.4); `mixpad_btd` (start/stop by §6, flags from §5, the key, status to D-Bus; **built**, with the
  `bluetooth` namespace, its start in `user_services.sh` and both programs in the update package, §4.3);
  the bounded wait in `wifi_failover.sh`; the `bluetooth` namespace; the console's status and settings (**built**, §8.1); the
  openmixpad switch (**built**); the `BLE proxy:` line in Quick Settings (**built**, §8.3). Tests: `mixpad_btd`'s state machine and flag building in Go, with a fake
  btproxy; the handoff in `services/tests/wifi_failover_test.sh`; the integration's tests; on the device, Wi-Fi test 2
  of `provisioning_and_hardening.md` §8 with the proxy on, and a first adoption by Home Assistant (one device page or
  two, §4.1). **State:** all built; the settings backup items too (`settings_backup_and_restore.md`). Dev-deployed and
  run once on the test device (§12.1); the device tests of §12.2 are the owner's. Left before a release: the
  integration's branch merged into its `main` (`NOTICE` and the D-Bus policy in update packages are done).
- **Phase 2 — Scan window and coexistence**: **built and verified on the test device** (2026-12-07, §12.1.2):
  in the fork, the HCI scan backend (window, passive and active, kernel 4.4 overwrite protection), the connection scan
  window and the control socket (`-control-socket /tmp/btproxy.sock`, §4.2); radio pressure (`SetRadioPressure`) from
  `mixpad_uid` and `mixpad_webd`; `coex_policy` (`reduce`, `pause` with 10 min fallback, `ignore`) with 5 s hysteresis
  in `mixpad_btd`; `Version` and `RadioPressure` in the web console and `Reduced:` / `Paused:` in Quick Settings. Still
  to check under load: connection-scan-window with an active BLE connection and formal Wi-Fi throughput measurement
  during camera video.
- **Phase 3 — Passive nearby devices & persistent blocking in the console**: **built and dev-deployed on the test
  device** (2026-12-08, §8.1):
  passive 1024-entry RAM-only `seen` cache + rich AD decoding (Flags, TX Power, Appearance, Manufacturer Data, iBeacon,
  Eddystone-UID, AltBeacon, Service UUIDs, Service Data) and runtime `set_adv_deny` on `-control-socket` in `btproxy`;
  `GetDevices` and live `SetAdvFilter` sync in `mixpad_btd`; `adv_deny` static-beacon rules + `adv_deny_notes` in
  `mixpad_configd`; `/api/bluetooth/devices`, `/api/bluetooth/block`, and `/api/bluetooth/block/note` in `mixpad_webd`;
  and the **Bluetooth Devices Management** subsection (**Blocked Devices** with live-synced names & custom notes +
  **Nearby Devices** with search, random-MAC toggle, connectable filter, max-age filter, Address-default sorting,
  expandable details, and public / static-random / static-beacon blocking) in the web console.
- **Later, not now — Bluetooth explorer**: an advanced page (web console, and perhaps an LCD popup following
  `ui_design_guidelines.md`) to inspect one device the way phone apps such as nRF Connect do: its advertisement decoded,
  then connect and browse its services and characteristics and read their values. A connection from it takes a slot.

---

## 10. Decided (owner, 2026-12-06)

1. **Transport:** first answer "our own `/api/ws`" (the earlier recommendation); then, to maintain less software, the owner
   asked to evaluate btproxy and use it directly if it can be controlled as needed. Phase 0 shows that it can, with the
   changes of §4.2. The design now uses **btproxy and the ESPHome API**. To confirm (§11).
5. **Fork btproxy** and change it as far as this system needs (window, passive and active scans on kernel 4.4),
   rather than offer every change upstream first and wait (§4.2).
2. **Proxy off by default. Scan window configurable as a percentage. Connection slots configurable, 1 to 3. Reduce the
   scan while video plays**, as in §7.2.
3. **Home Assistant: the on/off switch only** (no preset or window entity).
4. **The LCD: the proxy's state in the settings drawer** (Quick Settings).

## 11. Open (owner)

1. **Confirm the ESPHome API** over our own WebSocket transport, knowing it adds an ESPHome entry in Home Assistant
   (as a linked device page, §4.1). The fork does not change this choice. Home Assistant does
   accept proxies that are not ESPHome devices: any integration can register a remote scanner with its Bluetooth
   stack (`habluetooth`), as the Shelly and Ruuvi Gateway integrations do for advertisements. But connections
   through such a scanner need a Bleak client backend written for it (GATT, notifications, pairing, slot
   accounting), the part `bleak-esphome` already does for ESPHome, built on internals of Home Assistant that change
   between releases. Over our `/api/ws`, that is the fork's API side rewritten plus that backend in openmixpad, both
   ours to maintain.
2. **When to offer the fix branch** to btproxy's maintainer as an issue and a pull request (decided: later; the fork
   and its branches are decided, §4.2).
3. **Default window**: 9 % (12 reports a second here) or more for presence and room tracking (31 %: 47 a second), now
   that the Wi-Fi cost of 100 % is known to be moderate.

## 12. Testing on the device

### 12.1 What was checked at the first run (2026-12-06)

A dev deploy to the test device (`scripts/deploy.sh dbus_policy mixpad_btd btproxy mixpad_webd mixpad_uid
mixpad_configd user_services wifi_failover`), then:

- `mixpad_btd` runs under `proc_limits.sh supervise`, one supervisor, at nice +10, `oom_score_adj` 400, in the
  `userland` CPU cgroup, 7 MB resident. The first start from an SSH session gave nice -5 (the session runs at -15 and
  the start added 10); the start now sets +10 (`renice` without `-n`).
- Proxy off (the default): `State` `off`, `RadioOwner` `none`, no btproxy, `hci0` down.
- Proxy turned on (`proxy_enabled=true`): btproxy started about 10 s later, made `/userdata/cfg/btproxy.key`
  (0600), brought `hci0` up and ran with the kernel 4.4 fix (no `unexpected EOF` at start). Same limits as
  `mixpad_btd`, 6 MB resident. `State` `running`, "waiting for Home Assistant", `RadioOwner` `btproxy`,
  `/tmp/bt_owner` naming it. Its log: "avoiding BLE data channels 2-10" (Wi-Fi on channel 2), mDNS as
  `<hostname>-ble.local` on `wlan0`, encryption on.
- Proxy turned off again: btproxy stopped, `RadioOwner` `none`, `/tmp/bt_owner` empty, `hci0` down.
- Advertisements stayed at 0/s: **btproxy scans only while a client is subscribed to advertisements**, so the rate
  stays 0 until Home Assistant has adopted the proxy. That is expected, not a fault.

Not checked yet: restarts and failures, the Wi-Fi handoff, the backup items. Those are §12.2.

### 12.1.1 Second run, with Home Assistant (2026-12-07)

Dev deploy as above, on a Home Assistant 2026.10.4 test instance (`scripts/ha.sh up`). The proxy was turned on with the
`switch.<device>_bluetooth_proxy` entity, then adopted through the ESPHome integration with the key from the console.

- **Passed (tests 1, 2, 3, 4, 7, 19):** off by default, turn on, the key shown and copied, adoption, and the console
  tab and the LCD by eye, in English and French (owner). Home Assistant's scanner for the proxy lists 26 devices after
  a few minutes at 3.6 advertisements a second; its mode is *Active*, *passive unavailable* (the kernel scan, §4.2:
  Phase 2 replaces it).
- **Test 5 (one page or two): two, soft-linked** under *Linked devices* on the MixPad's page (§4.1); the intended result.
- **Test 6 (hidden controls):** the proxy's device has only diagnostic sensors and one binary sensor (Bluetooth
  stack): no *Scanning* switch and no restart buttons.
- **Test 9 passes:** off, btproxy stopped, `RadioOwner` `none`, `hci0` down, the proxy's entities `unavailable` (the
  ESPHome entry itself stays *loaded*, as Home Assistant retries the connection); on, btproxy back and Home Assistant
  connected within 30 s.
- **Test 11 passes** (over SSH, `killall -9 btproxy` twice within a minute): the first restart 2 s later, the second
  4 s later, `Restarts` 2, last error `btproxy exited (signal: killed)`. The pill colour was not looked at.
- **Test 12 passes:** after `killall mixpad_btd` the supervisor started it again and btproxy with it; one btproxy at
  a time (`pidof`), Home Assistant connected.
- **Test 18 passes:** after a reboot `mixpad_btd` and btproxy both run at nice +10, `oom_score_adj` 400, btproxy
  within a minute of boot, `RadioOwner` `btproxy`, Home Assistant connected again with no action.
- **Test 10 passes** (owner, from the console; checked on the device): saving 3 slots and a new scan mode stopped
  btproxy ("settings changed") and started it again a second later with `-connections 3`; `Restarts` stayed 0.
- **Tests 13 and 14 pass** (2026-12-07): 7 button presses started BLE Improv (`MixPad-D1-Improv` provisioned cleanly); after rejoining `sta`, `mixpad_btd` restarted `btproxy` (`Restarts: 0`), Home Assistant reconnected automatically (`HAClients: 1`, `12.8 adv/s`).
- **Test 15 passes** (2026-12-07): blocking the MixPad in UniFi triggered `Wi-Fi mode lost` (`mixpad_btd` stopped `btproxy` within 1 s) and silent failover; after unblocking and rejoining `sta` (verified both via SoftAP captive portal and via BLE Improv provisioning), `btproxy` restarted (`Restarts: 0`, `Pid: 10801`) and Home Assistant reconnected (`12.58 adv/s`).
- **Test 16 passes** (2026-12-07): 30-minute soak with live camera video playing (`RadioPressure: critical`, `ScanReduced: true`, `AdvertRate: 1.15 /s`). Same PIDs throughout (`btproxy` `10801`, `mixpad_btd` `22345`), `Restarts: 0`, `HAClients: 1`, `LastError: ""`; RSS stayed flat (`btproxy` `8,168 KB` → `7,884 KB`, `mixpad_btd` `8,424 KB` → `8,444 KB`, ~15.9 MiB combined).
- **Test 8 partial pass** (2026-12-07): connected through `openmixpad-123456-ble` (`aioesphomeapi`) to an Android nRF Connect peripheral (`MixPadTest`, `0x4708bf92e7ab`, random address, `RSSI -72`), negotiated `MTU 517`, discovered 8 GATT services, held the link 8 s, and disconnected cleanly. (Caught and fixed a Phase 2 `hciscan.go` bug where `onHCICommand` reacted to the kernel's own passive connect scan and sent a redundant `LE Set Scan Enable` disable.) **Note:** an end-to-end Home Assistant integration-driven active connection (e.g. SwitchBot, lock, or LED BLE) has not been tested yet due to lack of a physical connectable HA-supported BLE device on hand.
- Still open: 17.

### 12.1.2 Phase 2 run: HCI scan and coexistence (2026-12-07)

Dev deploy (`dbus_policy`, `btproxy`, `mixpad_btd`, `mixpad_uid`, `mixpad_webd`, `ui`) to the test device, running
against Home Assistant 2026.10.4:

- **Passive & active HCI scan on kernel 4.4:** Home Assistant's ESPHome device (`openmixpad-123456-ble`,
  `0.10.0-mixpad+9fbc83b.dirty`) reports `Scan setting: Passive` (`Advertisement source: HCI monitor`), with the
  activity log showing live transitions (`Active` → `Passive`). `Advertisements dropped: 0`, `Last problem: none`,
  `8.1 MiB` resident after `9,900 s` uptime.
- **9 % default scan window (`320 ms` / `29 ms`):** `13.6 adv/s` (matching Phase 0's `12–14 adv/s` prediction),
  forwarding 20+ nearby BLE devices in Home Assistant's Advertisement monitor.
- **End-to-end BTHome v2 sensor:** Home Assistant auto-discovered an Android nRF Connect BTHome v2 advertiser
  (`MixPadTest 85A8`, UUID `0xFCD2`) through `openmixpad-123456-ble`, decoded Temperature and Humidity (`25.1 °C`,
  `50.55%`), and updated live when the advertised payload changed.
- **Camera video coexistence:**
  - Snapshot-only 3u camera widget on the LCD leaves `RadioPressure: normal` (no unnecessary reduction).
  - Opening a live HLS camera stream in the camera popup triggers `RadioPressure: critical`,
    `RadioPressureReason: camera video`, `ScanReduced: true`, dropping `AdvertRate` live to `1.68 /s` (2 % profile,
    `1280 ms` / `30 ms`) with `Restarts: 0`.

### 12.2 Test plan (owner, from another computer)

**Setup.** Build (`scripts/build.sh`) and deploy from any computer with this repository. The device comes from
`scripts/local.env` (`MIXPAD_DEVICE`, `SSH_IDENTITY_FILE`) or `--device root@<address> --identity <key>`, never from a
document:

```sh
scripts/deploy.sh dbus_policy mixpad_btd btproxy mixpad_webd mixpad_uid mixpad_configd user_services wifi_failover
scripts/status.sh          # mixpad_btd running; the integrity mismatch after a dev deploy is expected
```

Useful while testing (read-only):

```sh
scripts/logs.sh -f -g btproxy        # btproxy's own lines, forwarded by mixpad_btd ("btproxy: ...")
scripts/logs.sh -f mixpad_btd        # starts, stops, restarts and why
ssh root@<device> 'dbus-send --system --print-reply --dest=org.mixpad.Bluetooth /org/mixpad/Bluetooth \
    org.mixpad.Bluetooth.GetState'   # the whole state: State, Detail, RadioOwner, HAClients, AdvertRate, ...
ssh root@<device> 'cat /tmp/bt_owner; cat /tmp/btproxy-status.json; hciconfig'
```

**Is the proxy hearing devices?** The console's Bluetooth tab shows advertisements per second, once Home Assistant is
subscribed (above). The devices themselves are listed by Home Assistant: *Settings → Devices & services →
Bluetooth*, the proxy's adapter, *Advertisement monitor* (address, name, signal, source; the source is the proxy's
name). The console's own list of nearby devices is Phase 3 (§8.1), not built.

| # | Test | Steps | Pass when |
| :--- | :--- | :--- | :--- |
| 1 | Off by default | After the deploy, open the console's **Bluetooth** tab and the LCD's Quick Settings | Tab: *Off*, radio *Free*; pill grey; Quick Settings: `BLE proxy: Off` (grey); `hciconfig`: `hci0` DOWN |
| 2 | Turn on | Tab: switch on, **Save** | Within ~15 s: tab *Waiting for Home Assistant*, radio *Bluetooth proxy*; pill amber; Quick Settings `Waiting for Home Assistant` (amber); log `btproxy started` |
| 3 | Key | Tab: **Show Key**, **Copy** | A 44-character base64 key; copy works (or the page says to copy by hand on plain HTTP) |
| 4 | Adoption | Home Assistant: *Settings → Devices & services*; the ESPHome discovery `<hostname>-ble` (else **Add integration → ESPHome**, the device's address, port 6053); paste the key | The entry is added; tab and Quick Settings: *Home Assistant connected* / `Scanning` (blue); advertisements per second above 0 |
| 5 | One device page or two | Home Assistant: the MixPad's device page | The proxy's entities on the MixPad's page (shared Wi-Fi MAC), or note that it is a second device. **Result: a second page, listed under *Linked devices* on the MixPad's page** (§4.1); passes |
| 6 | Hidden controls | The proxy's ESPHome device | No *Scanning* switch and no restart buttons (`-ha-controls=false`); diagnostic sensors present |
| 7 | Devices heard | *Advertisement monitor* (above) for a few minutes | Nearby BLE devices with the proxy as source; a known sensor's readings update in Home Assistant |
| 8 | A connection | A device Home Assistant connects to (a lock, a plant sensor, a SwitchBot, ...) | It connects through the proxy; tab *Connections 1 / 2*; Quick Settings `Scanning · 1 connected` |
| 9 | openmixpad switch | Home Assistant: `switch.<device>_bluetooth_proxy` off, then on | Off: btproxy stops, the ESPHome entry unavailable, tab *Off*; on: back within ~15 s and reconnected |
| 10 | Settings restart it | Tab: slots 3, scan mode *Passive*, **Save** | Log: btproxy stopped and started with `-connections 3 -scan-mode passive`; *Restarts* stays 0 (an intended restart) |
| 11 | Crash and back-off | `ssh root@<device> killall -9 btproxy`, twice within a minute | Restarted after 2 s, then 4 s; *Restarts* 1, then 2, with the last error; pill red while it waits |
| 12 | Daemon restart | `ssh root@<device> killall mixpad_btd` | The supervisor restarts it; btproxy stopped with it and started again; never two btproxy (`pidof btproxy`) |
| 13 | Wi-Fi handoff (Wi-Fi test 2) | Proxy on and adopted; press the button 7 times (or `/oem/wifi_failover.sh ap`) | btproxy stops at once (log, `RadioOwner` none); the hotspot and BLE Improv come up together; *MixPad-D1-Improv* is seen by a phone; provisioning through Improv works (`provisioning_and_hardening.md` §8, test 2) |
| 14 | Back to Wi-Fi | After test 13 the device rejoins the network | btproxy starts again ~10 s after `sta`; Home Assistant reconnects without action |
| 15 | Outage | Turn the access point off for 1 minute, then on (or move the device out of range) | btproxy stops at the first failed check (`lost`), starts ~10 s after the link is back |
| 16 | Load | Proxy adopted and scanning, 30 minutes; open a camera popup on the LCD meanwhile | `mixpad_btd` + btproxy under ~20 MB together, CPU low (`top`); the LCD, the light and the camera unaffected; no Wi-Fi drop |
| 17 | Backup | Console: *System & Time → Backup and Restore* | Items *Bluetooth proxy* and *Bluetooth proxy pairings* (the latter marked *this device*); the Home Assistant link item now includes the key. Restoring needs the recovery suite from an update package, not a dev deploy |
| 18 | Reboot | `reboot` with the proxy on | After boot: `mixpad_btd` at nice +10 under its supervisor; btproxy running ~10 s after Wi-Fi; Home Assistant reconnects |
| 19 | French | Console and LCD in French | Every text of the tab and the Quick Settings line translated |

Record failures with `scripts/logs.sh -n 2000 > device.log` and the output of `GetState`. When done, leave the proxy on
or off as wanted; `scripts/deploy.sh full` (an update package) clears the integrity mismatch of the dev deploy.
