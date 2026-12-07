# Orvibo MixPad D1 Hardware Analysis: Bluetooth & BLE Subsystem

## 1. Executive Summary

The Orvibo MixPad D1 (Model `2400000005`, PCB `V70X`) includes Bluetooth 4.2 (BR/EDR + BLE) integrated into the **Realtek RTL8723DS** wireless combo module.

While Wi-Fi operates over the SDIO interface (`mmc0`), Bluetooth is routed over dedicated hardware **UART1** (`/dev/ttyS1`) using the Realtek H5 3-wire packet protocol. `rtk_hciattach` opens it at 115,200 baud and switches to **1,500,000 baud** once the firmware is loaded (measured with `stty -F /dev/ttyS1` while running, 2026-12-06).

---

## 2. Hardware Architecture & Bus Interconnects

```
   ┌───────────────────────────────────────────────────────────────────┐
   │                    Rockchip RK3326 Application SoC                │
   │                                                                   │
   │   UART1 (/dev/ttyS1) ──► TX / RX / CTS / RTS (gpio51)             │
   │   RFKILL / Power Rail──► gpio63 (wifi_bt_en) & rfkill0            │
   └─────────────────────────────────┬─────────────────────────────────┘
                                     │
                             UART (115200 8N1)
                                     │
                                     ▼
   ┌───────────────────────────────────────────────────────────────────┐
   │                    Realtek RTL8723DS Combo Module                 │
   │                                                                   │
   │   - MAC Address (BD_ADDR): 00:11:22:12:34:57                      │
   │   - Protocol: Realtek H5 3-Wire Serial Protocol (rtk_h5)          │
   │   - Standard: Bluetooth 4.2 BR/EDR + BLE                          │
   │   - BlueZ Stack: BlueZ 5.64 (/usr/libexec/bluetooth/bluetoothd)   │
   │   - Audio Integration: BlueALSA 2.x (/usr/bin/bluealsa)           │
   └───────────────────────────────────────────────────────────────────┘
```

### Hardware Verification Details

```
hci0:   Type: Primary  Bus: UART
        BD Address: 00:11:22:12:34:57  ACL MTU: 1021:8  SCO MTU: 255:12
        UP RUNNING PSCAN ISCAN 
        Features: 0xff 0xff 0xff 0xfa 0xdb 0xbd 0x7b 0x87
        HCI Version: 4.1 (0x7)  Revision: 0xaaa8
        LMP Version: 4.1 (0x7)  Subversion: 0xa134
        Manufacturer: Realtek Semiconductor Corporation (93)
```

---

## 3. Software Initialization Pipeline

Bluetooth is initialized via `/oem/bt_server_init.sh` using the following steps:

1. **RFKill Power Rail Reset:**
   ```bash
   echo 0 > /sys/class/rfkill/rfkill0/state
   usleep 10000
   echo 1 > /sys/class/rfkill/rfkill0/state
   ```

2. **Kernel Driver Module (`hci_uart.ko`):**
   ```bash
   insmod /usr/lib/modules/hci_uart.ko
   ```

3. **HCI Line Discipline Attachment (`rtk_hciattach`):**
   ```bash
   start-stop-daemon -b -S -q -m -p /var/run/rtk_hciattach.pid \
       --exec /usr/bin/rtk_hciattach -- -n -s 115200 /dev/ttyS1 rtk_h5
   ```

4. **BlueZ Daemon Launch:**
   ```bash
   start-stop-daemon -b -S -q -m -p /var/run/bluetoothd.pid \
       --exec /usr/libexec/bluetooth/bluetoothd -- -C -n -d -E
   ```

5. **Interface Bring-Up:**
   ```bash
   hciconfig hci0 up
   hciconfig hci0 piscan
   ```

---

## 4. Operational Testing & Capabilities

### 4.1 BLE Device Discovery (Verified Active)
Scanning via `bluetoothctl --timeout 7 scan on` detects nearby BLE devices, trackers, and mesh beacons:

```
[NEW] Device 00:11:22:AA:00:01 00-11-22-AA-00-01
[NEW] Device 00:11:22:AA:00:03 00-11-22-AA-00-03
[NEW] Device 00:11:22:AA:00:02 00-11-22-AA-00-02
[NEW] Device 00:11:22:AA:00:04 MeshCore-<redacted>
```

### 4.2 Bluetooth Visibility & Discovery
To make the MixPad D1 visible to phones and external controllers:

```bash
hciconfig hci0 name 'MixPad-D1'
hciconfig hci0 piscan
bluetoothctl discoverable on
```

### 4.3 Bluetooth Audio Streaming (BlueALSA)
The system includes `bluealsa` and `bluealsa-aplay`, enabling:
* **A2DP Sink (Bluetooth Speaker Mode)**: Stream music from a smartphone to the MixPad D1's internal RK809 speaker.
  ```bash
  bluealsa -S --profile=a2dp-sink &
  bluealsa-aplay 00:00:00:00:00:00 &
  ```
* **A2DP Source (Headphone Mode)**: Stream audio from the MixPad D1 to external Bluetooth speakers or earbuds.
  ```bash
  bluealsa -S --profile=a2dp-source &
  ```

