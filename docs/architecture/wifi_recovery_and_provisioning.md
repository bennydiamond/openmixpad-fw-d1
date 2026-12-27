# Orvibo MixPad D1 Architecture: Wi-Fi Failover Recovery, Captive Portal & BLE Improv Provisioning

## 1. Executive Summary

The Orvibo MixPad D1 (Model `2400000005`, PCB `V70X`) incorporates both an **HTTP Captive Portal (`mixpad_portal`)** over the emergency recovery SoftAP hotspot (`<hostname>-Recovery`) and open-standard **Improv Wi-Fi BLE Provisioning (`mixpad_ble_improv`)**.

This allows zero-app onboarding directly from any smartphone or laptop:
- **Wi-Fi Captive Portal**: Connect to open SSID **`<hostname>-Recovery`** (`10.201.126.1/24`, DHCP range `10.201.126.50–150`). Android, iOS, macOS, and Windows automatically pop up the captive portal sign-in screen showing a deduplicated, RSSI-sorted dropdown of nearby 2.4 GHz Wi-Fi networks.
- **WebBluetooth / Home Assistant BLE**: Use Google Chrome / Microsoft Edge at [https://www.improv-wifi.com](https://www.improv-wifi.com) or the **Home Assistant Companion App**.

The user can name the hotspot in the console's **Wi-Fi** tab (`system.recovery_ssid`: at most 32 characters, the limit
of an SSID, and printable ASCII, all the recovery screen can draw). Left empty, it is the hostname, cut to 23
characters, and `-Recovery`, so that several devices can be told apart. `<hostname>-Recovery` stands for either in this
document. `mixpad_configd` writes the name to `/tmp/recovery_ssid`, and `wifi_failover.sh` reads it when the hotspot
opens, so a change never renames a hotspot in use; without that file the name is `MixPad-D1-Recovery`.

The name of the Bluetooth setup works the same way, in the same tab: `system.improv_name`, or the hostname, at most 29
characters (a BLE scan response holds no more), through `/tmp/improv_name`, with `MixPad-D1-Improv` as the fallback.

Both services are tied to the same dual-trigger failover architecture:
1. **7 Rapid Physical Button Presses** (via `btn_listener.sh` / `/etc/power-key.sh`).
2. **180-Second Continuous Wi-Fi Outage** (via `/oem/wifi_failover.sh`).
3. **3-Minute Idle Auto-Revert**: If no client connects to `<hostname>-Recovery` within 180 seconds (`AP_IDLE_TIMEOUT` in `services/wifi_failover.sh`), the device automatically exits recovery mode and retries the configured Wi-Fi network.

Section 6 designs the next behaviour (not built yet): the hotspot opened without leaving the touch UI, at once on
a device with no Wi-Fi, and a Wi-Fi setup page on the LCD.

---

## 2. Improv Wi-Fi BLE GATT Specification

The daemon [`mixpad_ble_improv`](../../src/daemons/mixpad_ble_improv/mixpad_ble_improv.c) implements the official Improv Wi-Fi specification:

* **Primary Service UUID**: `00467768-6228-2272-4663-277478268000`
* **Advertised Local Name**: the hostname, or the name the user chose (section 1; discoverable **only** while in Recovery Mode; `hci0` is brought `DOWN` and undiscoverable in normal Station Mode)

| Characteristic | UUID | Permissions | Implemented Behavior |
| :--- | :--- | :---: | :--- |
| **Current State** | `...-8001` | Read, Notify | `0x02` (Authorized / Ready to provision)<br/>`0x03` (Provisioning / Connecting)<br/>`0x04` (Provisioned / Successfully Connected) |
| **Error State** | `...-8002` | Read, Notify | `0x00` (No Error)<br/>`0x01` (Invalid RPC)<br/>`0x03` (Unable to Connect / Bad Password) |
| **RPC Command** | `...-8003` | Write | Receives `0x01` (Send Wi-Fi credentials) or `0x02` (Identify: wakes LCD, shows pulsating star + loud 5 s chime via `org.mixpad.UI.BLEImprovIdentify`, with local `aplay` fallback) |
| **RPC Result** | `...-8004` | Read, Notify | Length-prefixed URL array (`http://<device_ip>`) once connected |
| **Capabilities** | `...-8005` | Read | Returns `0x01` (Identify capability supported) |

---

## 3. End-to-End Orchestration Architecture

```
                       [ Trigger Events ]
                               │
       ┌───────────────────────┴───────────────────────┐
       ▼                                               ▼
[Physical Button KEY_F2]                      [Wi-Fi Watchdog Loop]
  7 Rapid Presses                             No Wi-Fi for 180s (Outage)
       │                                               │
       └───────────────────────┬───────────────────────┘
                               │
                               ▼
               ┌───────────────────────────────┐
               │    ENTER RECOVERY MODE        │
               │   (/oem/wifi_failover.sh ap)  │
               └───────────────┬───────────────┘
                               │
         ┌─────────────────────┼─────────────────────┐
         ▼                     ▼                     ▼
   [ SoftAP Hotspot ]    [ BLE Improv Service ] [ Internal Speaker ]
   • SSID: MixPad-D1-    • Name: MixPad-D1-     • Audio Chime Alert
     Recovery              Improv               • Play Setup Chime
   • IP: 10.201.126.1    • UUID: ...-8000
   • DHCP / SSH          • State: 0x02 (Ready)
   • HTTP Captive Portal • Evicts competing BT
         │                     │
         └──────────┬──────────┘
                    │ User submits SSID & Password (via BLE or Hotspot)
                    ▼
     ┌───────────────────────────────────────────────┐
     │ 1. Write /userdata/cfg/wpa_supplicant.conf    │
     │ 2. Attempt Station Connection (wlan0)         │
     └──────────────────────┬────────────────────────┘
                            │
              ┌─────────────┴─────────────┐
              ▼ (Success: Got IP)         ▼ (Failure: Bad Key/Timeout)
      [ PROVISIONED ]             [ RETRY ]
      • BLE State: 0x04           • BLE Error: 0x03 (Auth fail)
      • Play Audio Chime          • Stay in Hotspot & BLE mode
      • Return device URL via BLE • User retries with correct key
      • Shut down AP & hci0 DOWN
      • Return to normal mode
```

---

## 4. Software Implementation Details

### 4.1 HTTP Captive Portal (`mixpad_portal.c`)
The daemon [`mixpad_portal.c`](../../src/daemons/mixpad_portal/mixpad_portal.c) is a zero-dependency C HTTP server listening on port 80:
1. **Captive Portal Detection Interception**:
   Redirects `/generate_204`, `/gen_204`, `/hotspot-detect.html`, `/canonical.html`, `/connecttest.txt`, `/ncsi.txt`, `/success.txt`, and any unknown path via `HTTP 302 Found` to `http://10.201.126.1/`, paired with `dnsmasq` wildcard DNS (`address=/#/10.201.126.1`) and DHCP Option 114 (`dhcp-option=114,http://10.201.126.1/`).
2. **Wi-Fi SSID Scanner (`GET /api/scan` & `GET /api/scan?refresh=1`)**:
   - Because `ifconfig wlan0 down` clears the kernel `cfg80211` BSS scan table before `hostapd` starts, `wifi_failover.sh` pre-caches visible 2.4 GHz networks to `/tmp/wifi_scan_cache.txt` using non-blocking `/usr/sbin/iw dev wlan0 scan trigger` + `sleep 2` + `/usr/sbin/iw dev wlan0 scan dump`.
   - On initial portal page load (`window.onload`), the browser fetches `/api/scan`, which reads `/tmp/wifi_scan_cache.txt` and `iw dev wlan0 scan dump` immediately.
   - Clicking **↻ Rescan** in the UI calls `/api/scan?refresh=1`, which triggers a fresh hardware scan in AP mode (`iw dev wlan0 scan trigger ap-force` + `sleep 2` + `iw dev wlan0 scan dump`).
   - SSIDs are UTF-8 unescaped (`\xHH`), deduplicated across multiple mesh BSSIDs (retaining the strongest RSSI per SSID), and sorted by signal strength descending.
3. **Web console link.** The page tells a person on the hotspot that the full web console is also open, without a
   password, at `https://10.201.126.1` (the browser warns about the device's own certificate). `mixpad_webd` keeps
   running on the hotspot for it (section 6.3).
4. **Credential Provisioning & Addressing Mode (`POST /api/connect`)**:
   - Accepts `ssid`, `password`, `dhcp` (`true`|`false`), `ip`, `netmask`, `gw`, and `dns`.
   - **Static IP Support**: The captive portal includes an **IPv4 Addressing** selector (`Automatic (DHCP)` or `Static IP`). When `Static IP` is chosen, fields for IP, Subnet Mask (default `255.255.255.0`), Default Gateway, and DNS are revealed and validated.
   - Updates `/userdata/cfg/wpa_supplicant.conf` with Wi-Fi credentials.
   - Updates `/userdata/cfg/network.json`:
     - If **Static IP** is chosen: sets `dhcp=false` and saves `ip_address`, `netmask`, `gateway`, and `dns`.
     - If **DHCP** is chosen (or defaulted): resets `dhcp=true` and clears static IP fields.
     - Does not write a hostname: the hostname comes from the device name (`system.json`).
   - Plays confirmation audio chime and invokes `/oem/wifi_failover.sh sta`, which executes `/oem/apply_network.sh` to configure the network.

### 4.2 BLE Improv Daemon (`mixpad_ble_improv.c`)
The daemon [`mixpad_ble_improv.c`](../../src/daemons/mixpad_ble_improv/mixpad_ble_improv.c) uses GLib's **GDBus** (`libgio-2.0.so` and `libglib-2.0.so`) to communicate asynchronously with the system **BlueZ 5.64** daemon over `/var/run/dbus/system_bus_socket`, paired with direct HCI LE advertising configuration (`hcitool -i hci0 cmd`):

1. **Pre-Emptive Bluetooth Hardware Eviction & Exclusivity (`evict_competing_bt_processes`)**:
   - Creates `/tmp/ble_recovery_lock` containing `mixpad_ble_improv`'s PID while Recovery Mode is active (removed on exit) so any normal-mode Bluetooth service (such as a future BLE proxy) knows not to start.
   - Scans `/proc/net/hci`, `/proc/net/l2cap`, `/proc/net/rfcomm`, and `/proc/net/sco` for active `AF_BLUETOOTH` kernel socket inodes, maps them against `/proc/<pid>/fd/*`, and forcefully terminates (`SIGKILL`) any process holding a Bluetooth socket or matching BLE tools/proxies (`hcidump`, `btmon`, `hcitool`, `bluetoothctl`, `gatttool`, `btmgmt`, `*ble_proxy*`, `*bt_proxy*`), while preserving `bluetoothd`, `rtk_hciattach`, and `mixpad_ble_improv` itself.
   - Runs at daemon startup and every 4 seconds inside `ensure_hci_adv_periodic()`, while also issuing `LE_Set_Scan_Enable = 0x00` (`hcitool -i hci0 cmd 0x08 0x000c 00 00`) to disable any active BLE scanning on the controller.
2. **Object Manager & GATT Registration**:
   Exports `/org/bluez/improv` (`org.freedesktop.DBus.ObjectManager.GetManagedObjects`) and registers the 5 Improv GATT characteristics via `org.bluez.GattManager1.RegisterApplication`.
3. **Exact 31-Byte BLE Advertisement & Scan Response (`apply_hci_ble_advertising`)**:
   - On Rockchip kernel 4.4.194, BlueZ 5.64's `LEAdvertisingManager1` MGMT builder drops the 18-byte 128-bit Service UUID (`00467768-6228-2272-4663-277478268000`), omits Scan Response `LocalName`, and defaults to a slow `1280ms` advertising interval.
   - To ensure instant discovery in **Google Chrome WebBluetooth** (which filters strictly on the 128-bit UUID `00467768-6228-2272-4663-277478268000`) and **Home Assistant Improv BLE** (which filters on 16-bit Service Data `0x4677`), `mixpad_ble_improv` programs the RTL8723DS controller directly via HCI commands:
     - **LE Advertising Data (`0x08|0x0008`, 31 bytes exact)**:
       - `02 01 06`: Flags (`LE General Discoverable | BR/EDR Not Supported`)
       - `09 16 77 46 <state> 01 00 00 00 00`: Service Data for UUID `0x4677` (6 bytes: state + identify capability)
       - `11 07 00 80 26 78 74 27 63 46 72 22 28 62 68 77 46 00`: Complete 128-bit Service UUID `00467768-6228-2272-4663-277478268000`
     - **LE Scan Response Data (`0x08|0x0009`)**:
       - `<length> 09 <name>`: Complete Local Name
     - **LE Advertising Parameters (`0x08|0x0006`)**:
       - `100ms` interval (`0x00A0`), connectable undirected (`ADV_IND`), Classic BR/EDR inquiry scan disabled (`hciconfig hci0 noscan`).
4. **Credential Extraction, Force-Revert to DHCP & Validation**:
   - Unpacks the TLV payload (`[0x01] [Total Length] [SSID Length] [SSID bytes...] [Pass Length] [Pass bytes...]`).
   - **Invariable Revert to DHCP**: Because the BLE Improv standard protocol only carries SSID and password, receiving credentials over BLE Improv **always resets `/userdata/cfg/network.json` back to `dhcp=true`**, whether reusing the previous SSID or configuring a new one. Any previously stored static IP parameters are cleared, and `/oem/apply_network.sh` binds `dhcpcd`.
5. **SoftAP-to-Station Handoff & `/tmp/ble_provisioning_active` Lock**:
   - Creates `/tmp/ble_provisioning_active` so the `wifi_failover.sh` supervisor pauses `ensure_ap_services_healthy()` and does not overwrite `wlan0`'s newly leased station IP back to `10.201.126.1` during the 15-second connection test.
   - Stops `hostapd`/`dnsmasq`, writes `/userdata/cfg/wpa_supplicant.conf`, calls `/oem/apply_network.sh` (which runs `dhcpcd wlan0 -AL -t 30 &`), and polls `wlan0` every 500ms for up to 15 seconds until a valid station IPv4 lease is acquired.
   - On success, emits `STATE_PROVISIONED (0x04)` and the length-prefixed redirect URL (`http://<ip>`) over BLE GATT notifications, waits 1.5 seconds for the BLE client to receive the packet, and invokes `/oem/wifi_failover.sh sta` (which shuts `hci0` `DOWN` and reverts the screen to Home Assistant standby).
   - On failure (wrong password or timeout), emits `ERROR_UNABLE_CONNECT (0x03)` and `STATE_AUTHORIZED (0x02)` and restores `hostapd` + `dnsmasq` so the user can immediately retry.

### 4.3 Network Addressing Manager (`apply_network.sh`)
The helper script [`services/apply_network.sh`](../../services/apply_network.sh) reads `/userdata/cfg/network.json` and applies IPv4 addressing live:
* **DHCP Mode (`dhcp=true`)**: Kills static routing overrides and spawns `/sbin/dhcpcd wlan0 -AL -t 30 &` (or triggers rebind via `dhcpcd -n wlan0`).
* **Static IP Mode (`dhcp=false`)**:
  - Kills running `dhcpcd` instances (`killall dhcpcd`).
  - Sets interface IP and subnet mask: `ifconfig wlan0 <ip_address> netmask <netmask> up`.
  - Sets default gateway route: `route add default gw <gateway> dev wlan0`.
  - Configures DNS resolvers in `/tmp/resolv.conf`.
* **Failover Watchdog Idle Timeout Preservation**: When the 3-minute AP recovery timeout expires without user action, `wifi_failover.sh` re-enters station mode via `/oem/apply_network.sh` **without** touching `network.json`. Existing static IP assignments remain active if the router was simply power-cycling.
   - On success, emits `STATE_PROVISIONED (0x04)` and the length-prefixed redirect URL (`http://<ip>`) over BLE GATT notifications, waits 1.5 seconds for the BLE client to receive the packet, and invokes `/oem/wifi_failover.sh sta` (which shuts `hci0` `DOWN` and reverts the screen to Home Assistant standby).
   - On failure (wrong password or timeout), emits `ERROR_UNABLE_CONNECT (0x03)` and `STATE_AUTHORIZED (0x02)` and restores `hostapd` + `dnsmasq` so the user can immediately retry.

### 4.4 Interplay with the UI watchdog, and the success sound
* **The UI watchdog stays out while the hotspot is up.** `wifi_failover.sh` writes its pid to
  `/tmp/wifi_recovery_ap.pid` when it starts the recovery hotspot and removes it when it returns to station
  mode. While that pid is alive, the watchdog in `user_services.sh` does not restart `mixpad_gui` (which would
  cover the recovery screen) or `mixpad_webd` (which would take port 80 from the captive portal). Both did before
  this was added.
* **Success sound.** `mixpad_ble_improv` plays it after its own connection test succeeds. `mixpad_portal` does not: it only
  leaves `/tmp/wifi_portal_chime`, and `wifi_failover.sh` plays the sound the second the station of the `probe` is
  healthy, so a wrong password stays silent. The sound is
  `/userdata/audio/provisioning_success.wav` with `aplay`, falling back to the stock chime
  `/oem/config/tts/volume_control_sound.wav` if it exists. The repository ships a default chime,
  [`assets/sounds/provisioning_success.wav`](../../assets/sounds/provisioning_success.wav) (synthesised, no
  third-party licence), which the install steps copy there only if no file exists, so an owner's own sound is never
  overwritten. Replace the file with any WAV `aplay` can play to change it; without a file, provisioning is silent.

---

## 5. Live Verification

On the MixPad D1, running `/oem/mixpad_ble_improv` logs:

```console
[root@rk3326_64:~]# /oem/mixpad_ble_improv
[mixpad_ble_improv] Starting MixPad D1 Improv Wi-Fi BLE Provisioning Daemon...
[mixpad_ble_improv] Event loop running. Ready for incoming BLE provisioning connections.
[mixpad_ble_improv] Improv GATT Service registered successfully with BlueZ.
[mixpad_ble_improv] BLE Advertisement 'OpenMixPad-123456' active (Improv UUID: ...-8000).
```

### Testing Onboarding from Phone or PC
1. Open Google Chrome or Microsoft Edge at **[https://www.improv-wifi.com](https://www.improv-wifi.com)** or open the **Home Assistant Companion App** with Bluetooth enabled.
2. Click **"Connect device to Wi-Fi"**.
3. Select the device (its hostname by default) in the Bluetooth scan list.
4. Enter your Wi-Fi SSID and password, and click **Save / Connect**.
5. The MixPad D1 connects to your Wi-Fi network, plays an audio confirmation chime, reverts the display to Home Assistant standby, shuts down `hci0` (`DOWN` / undiscoverable), and returns `http://192.168.1.xxx` to the client.

---

## 6. Wi-Fi setup with the touch UI kept (design, not built, 2026-11-30)

### 6.1 Why

Today every way into the hotspot (180 s without Wi-Fi, or 7 presses) kills the touch UI and shows a still image
(its built-in recovery image, through `mixpad_drm_view`). A device with no Wi-Fi at all, just reset or new, waits 3
minutes before anything can be set up, and nothing on the screen says what is happening until then. A device whose
router is only down loses its UI for as long as the router is.

### 6.2 What the owner wants (decided 2026-11-30)

1. **The UI is never killed for Wi-Fi**, except by the full setup mode of today, entered by 7 presses or by the
   new button below. That mode stays as it is, **with its high priority**: it is the last resort that must work
   when nothing else does.
2. **No Wi-Fi configured** (a reset or new device: no `network={...}` block in
   `/userdata/cfg/wpa_supplicant.conf`): the hotspot, the captive portal and BLE Improv start **at once**, the UI
   stays.
3. **Wi-Fi configured but not connected**:
   - **after 30 s**, a **Wi-Fi setup page** appears to the **left of page 0** (a person who knows swipes right
     from page 0 to it). It does not change page 0, nor which page is on screen. Its button starts the full setup
     mode (UI killed). The notification drawer gets the same button.
   - **after 3 min**, the hotspot, portal and BLE Improv start **silently**: the UI stays. Every 3 minutes the
     device tries its Wi-Fi again, in case the router came back. While the silent hotspot is up, the page and the
     drawer offer **Try my Wi-Fi now**, which skips the wait.

### 6.3 Modes of `wifi_failover.sh`

| Mode | Entered | The radio | The screen | Left |
| :--- | :--- | :--- | :--- | :--- |
| `sta` | Connected | Station | Touch UI | Outage: `lost` |
| **`silent_ap` from the start** | **A new or reset device: no Wi-Fi configured** (no `network={...}` block in `wpa_supplicant.conf`). Entered as soon as `wifi_failover.sh` starts, with no 30 s or 3 min wait | Hotspot, portal, BLE Improv | **Touch UI kept**, with the Wi-Fi page and a **Wi-Fi setup icon on page 0** (6.5) | Wi-Fi set through the portal or BLE: `sta`. Nothing to probe until then. Full button or 7 presses: `full_ap` |
| `lost` | Not connected, Wi-Fi configured | Station, reconnecting (as today) | Touch UI; from 30 s the Wi-Fi page and the drawer button | Connected: `sta`. 180 s: `silent_ap`. Full button or 7 presses: `full_ap` |
| `silent_ap` | 180 s in `lost`, Wi-Fi configured | Hotspot, portal, BLE Improv (as today's AP) | **Touch UI kept**; page and drawer show the hotspot and *Try my Wi-Fi now* | Wi-Fi set through the portal or BLE: `sta`. Every 180 s without a client on the hotspot, and on *Try now*: `probe`. Full button or 7 presses: `full_ap` |
| `probe` | From `silent_ap` | Station, **30 s** (owner's decision: plenty to reassociate with a router that is there) | Touch UI | Connected: `sta`. 30 s without: back to `silent_ap`, or to `full_ap` when the try started from it |
| `full_ap` | 7 presses, the full button, `wifi_failover.sh ap` | Hotspot, portal, BLE Improv | **Today's still image; the UI killed** | **Unchanged from today**, including its 3-minute idle return to the station |

- **The full mode keeps its priority.** `/tmp/wifi_force_ap` (the 7 presses) is read every second, as today, and
  wins from every mode, including `silent_ap` (the hotspot stays up, the screen is taken). Nothing new runs before
  it in the loop; `wifi_failover.sh` stays at nice −5, Tier 2.
- **No device stays without instructions.** In `silent_ap`, if `mixpad_gui` is not running for 20 s (a crash,
  the OOM killer, an install), `wifi_failover.sh` takes the screen as in `full_ap`: someone at the device always
  sees how to set it up.
- **A try from `full_ap` keeps a still image.** A *connecting* image replaces the recovery screen while it runs, without flicker: the full mode starts `mixpad_drm_view show builtin:recovery builtin:connecting builtin:connected`, and the supervisor swaps the image with `SIGUSR1` (connecting), `SIGUSR2` (recovery) and `SIGHUP` (connected) instead of restarting the viewer. The *connected* image appears the second the network is confirmed (the main loop checks every second) and stays while the touch UI loads, which takes a few seconds. The images are built into `mixpad_drm_view` (from `assets/screens/*.raw`, made by `make_recovery_image.py` and `make_connecting_image.py` in `src/drivers/mixpad_drm_view/`), so the supervisor script and the viewer are two separate components of the package and must be installed together. The handover to the touch UI kills the viewer and starts the UI, whose display start-up makes the kernel switch the screen off and on once (`vop_crtc_enable` in the log): one brief flicker, known and accepted. A viewer that gives up the display first (`drmDropMaster`) was tried and made no difference. The touch UI is not restarted (`restore_touch_ui`) until the network is
  confirmed: while `probe` runs the recovery screen stays, and a failed try returns to `full_ap` (hotspot up again), never
  to the touch UI. Only a connected `sta` gives the screen back. A try from `silent_ap` has the touch UI running all along.
- **A client on the hotspot is protected**, as today: no probe while someone is connected to `<hostname>-Recovery`.
- **A device with no Wi-Fi configured** has nothing to probe: it stays in `silent_ap` until it is set up.
- **Bluetooth.** BLE Improv is part of the Wi-Fi setup: it runs **whenever the hotspot is up**, in `silent_ap`
  and `full_ap`, and stops with it. Bluetooth will serve other purposes later, but **only in `sta`**, connected
  to a configured network: the two never share the radio's Bluetooth side. Leaving `sta` (to `lost`) stops those
  other uses; entering a hotspot mode starts Improv (owner's decision, 2026-11-30). The handoff between Improv and
  the planned BLE proxy is designed in [`ha_bluetooth_proxy_design.md`](ha_bluetooth_proxy_design.md) §5.
- **The web console stays up on the hotspot**, on HTTPS (`https://10.201.126.1`) and without a password (owner's
  decision, 2026-11-30; 6.8): `wifi_failover.sh` restarts it with `-port80=false`, because the portal holds port 80,
  and starts it again if it dies. Recovery Mode keeps it off (it runs its own pages). Leaving the hotspot restarts it
  as normal, with its :80 redirect. The UI needs only `mixpad_uid`, which keeps running.

### 6.4 Between `wifi_failover.sh`, `mixpad_uid` and the UI

- **State**: `wifi_failover.sh` writes `/tmp/wifi_setup_state` (RAM) at every change: `mode=`, `since=` (uptime),
  `configured=0|1`, `ap_ssid=<hostname>-Recovery`, `improv_name=<hostname>`, `ap_ip=10.201.126.1`, `next_probe=` (seconds, in `silent_ap`).
  `mixpad_uid` reads it in its existing 5-second poll (the one that already feeds the drawer's Wi-Fi icon) and
  sends it to the UI with the system status.
- **Commands**: the UI sends `wifi_setup_full` (`mixpad_uid` creates `/tmp/wifi_force_ap`, as the 7 presses do)
  and `wifi_try_now` (`/tmp/wifi_force_sta`, which already means "go back to the station" for the portal and BLE
  Improv after a setup; from `silent_ap` it now starts a `probe`).
- **The UI watchdog** (`user_services.sh`) leaves the screen alone only in `full_ap`: the marker it reads,
  `/tmp/wifi_recovery_ap.pid`, is written in `full_ap` only. In `silent_ap` it goes on restarting a crashed UI. It
  skips its checks of `mixpad_webd` while `mixpad_portal` runs, so on the hotspot `wifi_failover.sh` itself keeps the
  console (`ensure_console_in_hotspot`), `mixpad_portal`, and BLE Improv (`ensure_improv_in_hotspot`, unless
  `/tmp/ble_provisioning_active` is present) alive.
- **A second marker, `/tmp/wifi_setup_ap.pid`,** is written whenever the hotspot is up, silent or full, and removed on
  leaving it. The web console reads both markers (`apMarkers` in `webd/auth.go`) to know it is on a setup hotspot,
  where it asks for no password; the full mode's marker alone would have left the silent hotspot's console
  password-protected. A marker whose process is gone counts for nothing.
- **The screen is freed only after the still image.** `start_station_mode` used to free `/dev/dri/card0` every
  time, which would have killed the touch UI at each try from `silent_ap`; `release_display` now does it only
  when `mixpad_drm_view` runs. Leaving `full_ap` with no network configured goes back to `silent_ap`: the marker
  removed, the UI watchdog starts the UI again, the hotspot stays.
- **Entering a hotspot publishes the mode first** (`enter_hotspot`), as a try of the network does: the screen knows,
  and `mixpad_btd` stops the Bluetooth proxy while the hotspot comes up. Before `bluetoothd` and BLE Improv start,
  `bring_up_hotspot` waits up to 3 s for `/tmp/bt_owner` to be released, then goes on regardless
  ([`ha_bluetooth_proxy_design.md`](ha_bluetooth_proxy_design.md) §6.2).
- **After the full mode,** a try of the network that fails continues in `silent_ap` (the touch UI back), not in a
  new 3-minute station grace period.

### 6.5 On the LCD

**The Wi-Fi setup page**, to the left of page 0, only while the mode is `lost` (from 30 s) or `silent_ap`:

| Mode | The page shows |
| :--- | :--- |
| `lost` | *Not connected to <network>* and for how long; *The setup hotspot opens by itself in m:ss*; **Set up Wi-Fi now** (full mode, after a confirmation: *The screen shows the setup instructions until the device is set up, or 3 minutes without anyone connecting*) |
| `silent_ap`, Wi-Fi configured | *Setup hotspot open: <hostname>-Recovery*, *Open 10.201.126.1 once connected, or use Bluetooth (Improv, <hostname>)*; *Next try of <network> in m:ss*, or *Next try paused: a device is connected to the hotspot* while a client is associated (the supervisor publishes `client=1`); **Try my Wi-Fi now** (no full-mode button: the hotspot is already up) |
| `silent_ap`, no Wi-Fi configured | The same hotspot and Bluetooth instructions, *This device has no Wi-Fi yet* |
| `probe` | *Trying <network>…* with a progress bar, no buttons. The screen shows it the moment *Try my Wi-Fi now* is pressed (the supervisor also publishes `probe` before its blocking start of the station), and keeps it up to 8 s over a report that still says `silent_ap` |

- **Placing it.** The pages wrap around today (after the last page comes page 0). The Wi-Fi page joins the ring
  at its start: swiping right from page 0 reaches it, swiping left from it returns to page 0. Adding or removing it
  never changes the page on screen. If it is on screen when the Wi-Fi comes back, the UI goes to page 0. The
  return-to-main-page timer works as on any other page.
- **A new or reset device** (no Wi-Fi configured) shows a **small Wi-Fi setup icon** in a corner of page 0,
  above the light's controls without moving them. A tap goes to the Wi-Fi page. It disappears once a network is
  configured. It is the one addition to page 0, so that a new owner sees where to start (owner's decision); a
  configured device whose router is down gets no icon, only the page and the drawer.
- **The notification drawer** gets one Wi-Fi row while the page exists: in `lost`, *Wi-Fi not connected* and
  **Set up Wi-Fi**; in `silent_ap`, *Setup hotspot open* and **Try my Wi-Fi now** (and, configured or not,
  **Set up Wi-Fi** for the full mode, `lost` only). Texts of the drawer row that are wider than the row scroll (`MarqueeText`). Quick Settings shows the hotspot's name and address while it is open.
- Texts go in the LCD's tables, English and French (`localisation_design.md`).
- **The performance test page** (`test_slider` layout) leaves the **default** layout: `defaultUIPagesJSON` in
  `configd/daemon.go` becomes empty, so a new or reset device has page 0 only. The layout and its code stay, and a
  device that already has the page keeps it until its owner removes it in the editor.

### 6.6 Implementation plan

1. **`wifi_failover.sh`** (done): the modes of 6.3 in `supervise_once`, the state file (`publish_state`),
   `silent_ap` without the screen (`start_silent_ap`; the hotspot itself in `bring_up_hotspot`, shared with
   `start_full_ap`), `probe`, the start with no Wi-Fi configured, the takeover when the UI is missing. Tested in
   the shell suite with stubs (`services/tests/wifi_failover_test.sh`).
2. **`mixpad_uid`** (done, `uid/wifi_setup.go`): the state from `/tmp/wifi_setup_state`, read in the 5-second
   poll, sent as a `wifi_setup` message when it changes and to every UI that connects; the commands
   `wifi_setup_full` and `wifi_try_now`. The message is in the UI's README. Go tests.
3. **The UI** (done): `models/wifi_setup.dart` (the message, and `WifiPageRing`, the ring's arithmetic),
   `widgets/wifi_setup_widgets.dart` (the page, the icon, the drawer row, the confirmation), and the wiring in
   `main.dart`. The Wi-Fi page is the last page of the ring, so it is the one just left of page 0; when it joins or
   leaves the ring the page on screen stays (the ring is re-centred on it), except that a Wi-Fi page showing when it
   leaves goes to page 0. In the drawer the Wi-Fi row takes the place of "No new alerts", and scrolls. The Wi-Fi
   page reports the ring index just after the layout pages as its page number. The confirmation before the full
   mode keeps its buttons pinned and scrolls only its note. Texts in `src/i18n/en.json` and `fr.json` (`wifi.*`).
   `configd` and the UI's own default layout no longer hold the performance test page (a layout that asks for
   `test_slider` still gets it). Tests: `test/wifi_setup_test.dart` (the model, the ring, every widget, the fit of the
   170 x 320 page in every mode) and `test/wifi_setup_app_test.dart` (the real app against a fake `mixpad_uid`: the
   ring, the page on screen kept, the icon, the buttons, the drawer).
4. **On the device**: a reset without Wi-Fi (the hotspot at once, the UI kept); the router "gone" (the network
   disabled with `wpa_cli`): the page at 30 s, the silent hotspot at 3 minutes, a probe every 3 minutes, *Try now*;
   the full mode from the page, the drawer and 7 presses; a setup through the portal and through BLE Improv from
   `silent_ap`; the icon on page 0 of a reset device.

### 6.7 Decided (owner, 2026-11-30)

1. A new or reset device starts the silent hotspot at once, and shows a small Wi-Fi setup icon on page 0.
2. The probe lasts 30 s.
3. BLE Improv runs whenever the hotspot is up; other Bluetooth uses, later, only when connected (`sta`).

### 6.8 Later (owner, 2026-11-30)

- **A priority system for the notification drawer:** see [`ha_notifications_design.md`](ha_notifications_design.md) (which owns the drawer priority order and places Wi-Fi setup/recovery actions before media controls in the Command Center).
- **Browse the standard web console from the setup hotspot: done (2026-11-30).** A phone joined to
  `<hostname>-Recovery` can open the normal web console, `https://10.201.126.1` (HTTPS port 443; the certificate is
  the device's own, so the browser warns), as well as the Wi-Fi selection page; the captive portal still opens by
  itself and says so, with the link. The owner decided that the console asks for **no password** on the hotspot: the
  rule it already had in full mode (`isAPModeActive()`, shown in its settings as "AP mode (auth bypassed)"), now also
  for the silent hotspot. Worth knowing: the hotspot is open (no Wi-Fi password) and the console can restart the
  device, install a package and change every setting, so anyone in radio range of a device being set up can use it
  while the hotspot is up (3 minutes after a button press, until set up on a new device). A later hardening could
  show a short code on the LCD that the console asks for when there is no password, or limit the pages to what
  setup needs. The portal page is English only, like the rest of that page (it has no language support).


- **Known issue, to fix later: `bluetoothctl` can hang (found 2026-11-30).** During the switch to station mode, `start_station_mode` runs `bluetoothctl discoverable off`, which sometimes never returns (bluetoothd busy). It left the supervisor waiting in `do_wait`, so the state stayed on `probe` and the LCD kept showing "Trying Wi-Fi…". Not fixed at the root: the cause of the hang is unknown. Mitigated: the Bluetooth tool calls in `start_station_mode` run under `timeout 3`, so a hung call can no longer block the supervisor. To do: find why `bluetoothctl` hangs (a race with `killall bluetoothd`, or the order of `hciconfig down`), and whether the call is needed at all before bluetoothd is killed.

**Client detection.** A client is a station in `iw dev wlan0 station dump` or `hostapd_cli all_sta`. The ARP cache is consulted only when neither tool exists: its entries outlive a client that left, which kept the hotspot busy and the configured network from ever being tried again.
