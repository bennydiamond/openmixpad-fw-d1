# Orvibo MixPad D1: Device Tree & Hardware Architecture Reference

> **Document Version**: 1.0  
> **Source Artifact**: Live decompiled Device Tree Blob (`/sys/firmware/fdt` $\rightarrow$ `mixpad_d1.dts` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research)))  
> **Target SoC**: Rockchip RK3326 (Quad-Core ARM Cortex-A35, ARMv8-A 64-bit)  
> **Board Identifier**: `MixpadHostD` (`orbmodel=MixpadHostD`)

---

## 1. System Overview & Bus Topology

```mermaid
flowchart TD
    subgraph SoC ["Rockchip RK3326 Application Processor"]
        CPU["Quad-Core Cortex-A35 @ 1.3GHz<br/>(All 4 cores online; stock firmware offlined cores 2-3)"]
        GRF["General Register Files (GRF / PMUGRF)"]
        I2C0["I2C0 (0xff180000)"]
        I2C1["I2C1 (0xff190000)"]
        I2C2["I2C2 (0xff1a0000)"]
        UART1["UART1 (0xff150000)"]
        UART2["UART2 (0xff160000)"]
        UART5["UART5 (0xff170000)"]
        SDIO["SDIO mmc0 (0xff370000)"]
        DSI["MIPI-DSI (0xff450000)"]
        GPIO["GPIO Banks 0, 1, 2, 3"]
        PDM["PDM Audio (0xff0a0000)"]
    end

    subgraph Peripherals ["Board Components"]
        PMIC["RK817 PMIC / Audio Codec<br/>(I2C addr: 0x20)"]
        TOUCH["FocalTech FT6336 Touch IC<br/>(I2C addr: 0x38)"]
        LIGHT["Proximity & Light Sensor<br/>(I2C addr: 0x57)"]
        WIFI["Realtek RTL8723DS<br/>(Wi-Fi via SDIO, BT via UART1)"]
        CONSOLE["Hardware Debug Console<br/>(1.5M baud 8N1)"]
        DIMMER["Prolific PL7211 Dimmer MCU<br/>(115200 baud 8N1)"]
        SCREEN["Portrait LCD Display<br/>(170 x 320 resolution)"]
        BUTTON["Physical Button (KEY_F2)<br/>gpio3_A7 (pin 103)"]
        MIC_LATCH["Hardware Privacy Mute Latch<br/>(Autonomous 5s RC Timer + Red LED)"]
        MIC_STATUS["Mic Status Input (KEY_F5)<br/>gpio3_C6 (pin 118)"]
        DIM_RST["PL7211 Hardware Reset<br/>gpio3_A8 (pin 104)"]
    end

    I2C0 --> PMIC
    I2C1 --> TOUCH
    I2C2 --> LIGHT
    UART1 --> WIFI
    SDIO --> WIFI
    UART2 --> CONSOLE
    UART5 --> DIMMER
    DSI --> SCREEN
    GPIO --> BUTTON
    GPIO --> MIC_STATUS
    GPIO --> DIM_RST
    BUTTON -.-> MIC_LATCH
    MIC_LATCH --> MIC_STATUS
```

---

## 2. Complete GPIO Pinout Allocation Table

The RK3326 organizes pins into 4 banks of 32 pins (`gpio0` to `gpio3`), plus PMIC GPIOs on `rk817`:

### GPIO Bank 0 (`0xff040000`, Pins 0–31)
| Pin # | Kernel ID | DTS Name / Function | Direction | Default State | Connected Component / Role |
| :--- | :---: | :--- | :---: | :---: | :--- |
| **0** | `gpio0` | `bt_default_wake_host` | IN | HI | RTL8723DS Bluetooth Wake Host |
| **1** | `gpio1` | `bt_default_wake` | OUT | HI | Host Wake Bluetooth |
| **2** | `gpio2` | `reset` | OUT | HI | Bluetooth Module Reset line |
| **7** | `gpio7` | `bt_default_reset` | OUT | HI | Secondary Bluetooth Reset |
| **15** | `gpio15` | `fts_reset_gpio` | OUT | HI | FocalTech FT6336 Touch Screen Hardware Reset |
| **16** | `gpio16` | `backlight` | OUT | HI | LCD Backlight Power Enable (`bl-en`) |
| **17** | `gpio17` | `fts_irq_gpio` | IN | HI | FocalTech FT6336 Touch Interrupt (IRQ) |

### GPIO Bank 1 (`0xff250000`, Pins 32–63)
| Pin # | Kernel ID | DTS Name / Function | Direction | Default State | Connected Component / Role |
| :--- | :---: | :--- | :---: | :---: | :--- |
| **19** | `gpio51` | `bt_default_rts` | OUT | LO | UART1 Bluetooth Hardware Flow Control (RTS) |
| **31** | `gpio63` | `wifi_bt_en` | OUT | LO | RTL8723DS Wi-Fi & BT Combined Power Rail |

### GPIO Bank 2 (`0xff260000`, Pins 64–95)
| Pin # | Kernel ID | DTS Name / Function | Direction | Default State | Connected Component / Role |
| :--- | :---: | :--- | :---: | :---: | :--- |
| **2** | `gpio66` | `sw_led` (in stock) | IN | LO | Reserved / Auxiliary switch |
| **10** | `gpio74` | `demister` (in stock)| IN | LO | Mirror/Demister control line |

### GPIO Bank 3 (`0xff270000`, Pins 96–127) — Primary System & Control Bus
| Pin # | Kernel ID | DTS Name / Function | Direction | Default State | Connected Component / Role |
| :--- | :---: | :--- | :---: | :---: | :--- |
| **3** | `gpio99` | `sysfs` / Zigbee Reset | OUT | HI | On-board Zigbee / Secondary MCU Reset line |
| **4** | `gpio100`| `dc5v_detect` | IN | LO | Mains 5V DC Power Rail Detector |
| **5** | `gpio101`| `reset` | OUT | HI | Display panel hardware reset |
| **7** | `gpio103`| `button@1` (`key1`) | **IN** | **HI** | **Physical Button Event Input (`KEY_F2`, Code 60)** |
| **8** | `gpio104`| `sysfs` / Dimmer Reset | **OUT** | **HI** | **Prolific PL7211 Dimmer MCU Hardware Reset** |
| **12**| `gpio108`| `enable` | OUT | LO | Display panel power enable rail |
| **14**| `gpio110`| `zigbee_boot` | OUT | HI | Zigbee / MCU Boot mode selection line |
| **17**| `gpio113`| `sysfs` | IN | LO | Zigbee / MCU Status line |
| **18**| `gpio114`| `bottom_light_1` | IN/OUT | LO | Baseboard illumination driver channel 1 |
| **19**| `gpio115`| `bottom_light_2` | IN/OUT | LO | Baseboard illumination driver channel 2 |
| **20**| `gpio116`| `relay3` (auxiliary) | IN/OUT | LO | Auxiliary switched line |
| **22**| `gpio118`| `button@2` (`Mic Status`) | **IN** | **HI / LO** | **Hardware Privacy Latch State (`KEY_F5`, Code 63)** |

### PMIC GPIO (`rk817-gpio`, Pin 511)
| Pin # | Kernel ID | DTS Name / Function | Connected Component |
| :--- | :---: | :--- | :--- |
| **0** | `gpio511` | `rk817-gpio` | PMIC Auxiliary control / Sleep state |

---

## 3. Peripheral Controllers & Interfaces

### 3.1 UART Serial Ports
| Controller | Physical Address | Kernel Device | Baud Rate | Connected Hardware |
| :--- | :--- | :--- | :--- | :--- |
| **UART0** | `0xff030000` | `/dev/ttyS0` | — | Internal SoC test bus (unpopulated) |
| **UART1** | `0xff150000` | `/dev/ttyS1` | 115200 (1.5M max) | RTL8723DS Bluetooth HCI interface (`rtk_h5`) |
| **UART2** | `0xff160000` | `/dev/ttyS2` | **1,500,000 8N1** | **Hardware Debug Serial Console (PCB test pads)** |
| **UART3** | `0xff170000` | `/dev/ttyS3` | — | Auxiliary internal serial |
| **UART5** | `0xff1a0000` (muxed)| **`/dev/ttyS5`** | **115,200 8N1** | **Prolific PL7211 AC Phase-Cut Dimmer Microcontroller** |

### 3.2 I2C Buses
| Bus | Physical Address | Kernel Device | Speed | Attached Slave Devices |
| :--- | :--- | :--- | :--- | :--- |
| **I2C0** | `0xff180000` | `/dev/i2c-0` | 400 kHz | **RK817 PMIC & Audio Codec** (`0x20`) |
| **I2C1** | `0xff190000` | `/dev/i2c-1` | 400 kHz | **FocalTech FT6336 Touchscreen** (`0x38`) |
| **I2C2** | `0xff1a0000` | `/dev/i2c-2` | 100 kHz | **Proximity & Ambient Light Sensor** (`0x57`) |

### 3.3 Wi-Fi & Bluetooth Subsystem
- **Chipset**: Realtek RTL8723DS (Single-band 2.4GHz 802.11b/g/n + Bluetooth 4.2).
- **Wi-Fi Transport**: SDIO `mmc0` at `0xff370000` (`8723ds.ko`).
- **Bluetooth Transport**: UART1 at `/dev/ttyS1` attached via `rtk_hciattach -n -s 115200 /dev/ttyS1 rtk_h5`.
- **Supported Wireless Modes**: Station (Managed), SoftAP, IBSS, P2P.

---

## 4. Input Subsystem Event Mapping (`/dev/input/*`)

The Linux kernel registers five input event nodes:

| Device Node | Driver Name | Input Type | Event Codes Generated |
| :--- | :--- | :--- | :--- |
| **`/dev/input/event0`** | `rk8xx_pwrkey` | PMIC Power Key | `KEY_POWER` (116) |
| **`/dev/input/event1`** | `fts_ts` | Multi-touch digitizer | `ABS_MT_POSITION_X`, `ABS_MT_POSITION_Y` |
| **`/dev/input/event2`** | `adc-keys` | Analog resistor ladder | Optional accessory key codes |
| **`/dev/input/event3`** | **`gpio_keys`** | **Physical Buttons** | **`code 60 (KEY_F2)`: Physical Button Press**<br/>**`code 63 (KEY_F5)`: Hardware Mic Mute State** |
| **`/dev/input/event4`** | `lightsensor-level` | Ambient Light Sensor | `ABS_MISC` luminance levels |

---

## 5. Decompiled DTS: Hardware Button & Privacy Latch (`gpio_keys`)

Extracted verbatim from `mixpad_d1.dts` ([private research repository](https://github.com/bennydiamond/openmixpad-d1-research)):

```dts
gpio_keys {
    compatible = "gpio-keys";
    #address-cells = <0x01>;
    #size-cells = <0x00>;
    autorepeat;
    pinctrl-names = "default";
    pinctrl-0 = <0xcf>;

    button@1 {
        label = "key1";
        linux,code = <0x3c>;           /* Decimal 60: KEY_F2 */
        linux,input-type = <0x01>;     /* EV_KEY */
        gpios = <0x69 0x07 0x01>;      /* Phandle 0x69 (gpio3), Pin 7 (gpio-103), Active-Low */
        debounce-interval = <0x00>;    /* Instantaneous hardware reporting */
    };

    button@2 {
        label = "Mic Status";
        linux,code = <0x3f>;           /* Decimal 63: KEY_F5 */
        linux,input-type = <0x01>;     /* EV_KEY */
        gpios = <0x69 0x16 0x00>;      /* Phandle 0x69 (gpio3), Pin 22 (gpio-118), Active-High */
        debounce-interval = <0x64>;    /* 100ms debounce */
    };
};
```

---

## 6. The RED LED & Autonomous Hardware Privacy Latch

### 6.1 Physical Circuit Operation
The physical button on the front casing is wired in parallel to two distinct paths:
1. **SoC Logic Path**: Directly into pin `gpio3_A7` (`gpio-103`), generating `KEY_F2` events for software.
2. **Hardware Privacy Timer Latch**: Into an analog RC delay and flip-flop circuit located on the PCB.

When the user depresses the button and holds it continuously for **$\sim$5 seconds**:
- The analog RC threshold is reached, flipping the hardware latch state.
- **The latch output directly drives:**
  - **The RED LED** located underneath the button (ON $\leftrightarrow$ OFF).
  - **The Microphone VDD / Bias Rail**: Physically disconnects power to the onboard MEMS microphone array.
  - **The SoC Sense Line (`gpio-118` / `KEY_F5`)**: Sets the line `HI` when muted (LED ON) or `LO` when unmuted (LED OFF).

### 6.2 Software Control Reality
- **Can Software Turn the RED LED ON or OFF?**: **NO.** The LED is hardwired to the output of the hardware privacy latch. There is no software GPIO or PWM routed to override or control that LED independently.
- **Can Software Override the Mic Cutoff?**: **NO.** When the latch is in the muted state, power to the microphone hardware is physically disconnected on the PCB. No software command, driver, or remote exploit can re-enable the microphones.
- **Can Software Detect the State?**: **YES.** The RK3326 can query the state at any time via `gpio-118` or receive asynchronous notification via `KEY_F5` (code 63) on `/dev/input/event3`.
- **Restoration**: To turn off the RED LED and restore microphone power, a human must physically press and hold the button for 5 seconds again.

---

### 6.3 How to Query the RED LED & Mic Mute Status via Software

Software can determine whether the RED LED is lit and whether the microphones are powered using two methods:

#### Method 1: Instant Synchronous Query via Kernel DebugFS
Run directly from shell or read from a daemon:
```bash
cat /sys/kernel/debug/gpio | grep 'gpio-118'
```
**Interpretation**:
- `gpio-118 (...) in hi` $\rightarrow$ **RED LED is ON** | **Microphone is CUT OFF (Hardware Muted)**
- `gpio-118 (...) in lo` $\rightarrow$ **RED LED is OFF** | **Microphone is ACTIVE (Powered)**

#### Method 2: Instant Query via Sysfs (`/sys/class/gpio/gpio118`)
Export pin 118 once during boot (e.g., in `/oem/third_start.sh`):
```bash
if [ ! -d /sys/class/gpio/gpio118 ]; then
    echo 118 > /sys/class/gpio/export 2>/dev/null
fi
```
Then read the level instantaneously:
```bash
STATUS=$(cat /sys/class/gpio/gpio118/value)
if [ "$STATUS" = "1" ]; then
    echo "Privacy Mode: RED LED ON, Mic Disabled"
else
    echo "Normal Mode: RED LED OFF, Mic Enabled"
fi
```

#### Method 3: Asynchronous Event Notification via `/dev/input/event3` (`evdev`)
Listen to input events with `evtest` or standard `read(fd, &ev, sizeof(ev))`:
```bash
evtest /dev/input/event3 | while read -r line; do
    case "$line" in
        *"code 63 (KEY_F5), value 1"*)
            echo "Hardware Privacy Activated: RED LED ON, Mic Cut Off"
            ;;
        *"code 63 (KEY_F5), value 0"*)
            echo "Hardware Privacy Deactivated: RED LED OFF, Mic Restored"
            ;;
    esac
done
```
This is the exact event mechanism used by the stock `system_manager` binary (`OrbMicKeyThread`) to notify the rest of the system when a user toggles the privacy latch.


