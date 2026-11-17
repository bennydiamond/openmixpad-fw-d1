# Orvibo MixPad D1 Architecture: Wi-Fi Failover Recovery, Captive Portal & BLE Improv Provisioning

## 1. Executive Summary

The Orvibo MixPad D1 (Model `2400000005`, PCB `V70X`) incorporates both an **HTTP Captive Portal (`mixpad_portal`)** over the emergency recovery SoftAP hotspot (`MixPad-D1-Recovery`) and open-standard **Improv Wi-Fi BLE Provisioning (`mixpad_ble_improv`)**.

This allows zero-app onboarding directly from any smartphone or laptop:
- **Wi-Fi Captive Portal**: Connect to open SSID **`MixPad-D1-Recovery`** (`10.201.126.1/24`, DHCP range `10.201.126.50–150`). Android, iOS, macOS, and Windows automatically pop up the captive portal sign-in screen showing a deduplicated, RSSI-sorted dropdown of nearby 2.4 GHz Wi-Fi networks.
- **WebBluetooth / Home Assistant BLE**: Use Google Chrome / Microsoft Edge at [https://www.improv-wifi.com](https://www.improv-wifi.com) or the **Home Assistant Companion App**.

Both services are tied to the same dual-trigger failover architecture:
1. **7 Rapid Physical Button Presses** (via `btn_listener.sh` / `/etc/power-key.sh`).
2. **180-Second Continuous Wi-Fi Outage** (via `/oem/wifi_failover.sh`).
3. **3-Minute Idle Auto-Revert**: If no client connects to `MixPad-D1-Recovery` within 180 seconds (`AP_IDLE_TIMEOUT` in `services/wifi_failover.sh`), the device automatically exits recovery mode and retries the configured Wi-Fi network.

---

## 2. Improv Wi-Fi BLE GATT Specification

The daemon [`mixpad_ble_improv`](../../src/daemons/mixpad_ble_improv/mixpad_ble_improv.c) implements the official Improv Wi-Fi specification:

* **Primary Service UUID**: `00467768-6228-2272-4663-277478268000`
* **Advertised Local Name**: `MixPad-D1-Improv` (discoverable **only** while in Recovery Mode; `hci0` is brought `DOWN` and undiscoverable in normal Station Mode)

| Characteristic | UUID | Permissions | Implemented Behavior |
| :--- | :--- | :---: | :--- |
| **Current State** | `...-8001` | Read, Notify | `0x02` (Authorized / Ready to provision)<br/>`0x03` (Provisioning / Connecting)<br/>`0x04` (Provisioned / Successfully Connected) |
| **Error State** | `...-8002` | Read, Notify | `0x00` (No Error)<br/>`0x01` (Invalid RPC)<br/>`0x03` (Unable to Connect / Bad Password) |
| **RPC Command** | `...-8003` | Write | Receives `0x01` (Send Wi-Fi credentials) or `0x02` (Identify / Play chime) |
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
   • DHCP / SSH / Telnet • State: 0x02 (Ready)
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
3. **Credential Provisioning & Addressing Mode (`POST /api/connect`)**:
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
     - **LE Scan Response Data (`0x08|0x0009`, 18 bytes)**:
       - `11 09 "MixPad-D1-Improv"`: Complete Local Name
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
* **Success sound.** After a successful provisioning, `mixpad_ble_improv` and `mixpad_portal` play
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
[mixpad_ble_improv] BLE Advertisement 'MixPad-D1-Improv' active (Improv UUID: ...-8000).
```

### Testing Onboarding from Phone or PC
1. Open Google Chrome or Microsoft Edge at **[https://www.improv-wifi.com](https://www.improv-wifi.com)** or open the **Home Assistant Companion App** with Bluetooth enabled.
2. Click **"Connect device to Wi-Fi"**.
3. Select **`MixPad-D1-Improv`** in the Bluetooth scan list.
4. Enter your Wi-Fi SSID and password, and click **Save / Connect**.
5. The MixPad D1 connects to your Wi-Fi network, plays an audio confirmation chime, reverts the display to Home Assistant standby, shuts down `hci0` (`DOWN` / undiscoverable), and returns `http://192.168.1.xxx` to the client.
