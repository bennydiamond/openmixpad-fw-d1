# MixPad D1 Hardware Deep Dive: Display Backlight Subsystem

## 1. Hardware Architecture & Signal Routing

The MixPad D1 LCD backlight is powered by a high-efficiency constant-current white LED driver:

| Specification | Hardware Implementation |
| :--- | :--- |
| **Backlight Controller** | **Broadchip BCT3220** (or compatible KTD259B single-wire / PWM driver) |
| **Control Pin** | `GPIO0_B0` (GPIO 16 / pin `0x10`, `bl_en` in DTS) |
| **Brightness Range** | `0` (Off / minimum) to `255` (Full intensity) |
| **Max Brightness** | `255` (exposed via `max_brightness`) |
| **Power State** | `bl_power`: `0` (Power ON / Unblanked), `4` (Power Down / Sleep) |
| **Sysfs Path** | `/sys/class/backlight/backlight/` |
| **LCD Panel Power** | `enable-gpios = <0x69 0x0c 0x01>` (`GPIO3_B4` / GPIO 108) |
| **LCD Panel Reset** | `reset-gpios = <0x69 0x05 0x01>` (`GPIO3_A5` / GPIO 101) |

```mermaid
flowchart LR
    subgraph SoC ["Rockchip RK3326 SoC"]
        GPIO16["GPIO 16 (bl_en / PWM)"]
        GPIO108["GPIO 108 (Panel VCC Enable)"]
        DSI["MIPI-DSI Video Lanes"]
    end

    subgraph Backlight_Circuit ["LED Driver Circuit"]
        DRIVER["Broadchip BCT3220 Driver"]
        LEDS["Display Backlight White LED String"]
        GPIO16 -->|PWM / Pulse Train| DRIVER
        DRIVER -->|Constant Current| LEDS
    end

    subgraph Panel ["170x320 LCD Panel"]
        GPIO108 --> PANEL_PWR["Panel Logic Power"]
        DSI --> TFT["TFT LCD Pixel Matrix"]
        LEDS -.->|Backlight Illumination| TFT
    end
```

---

## 2. Kernel Interfaces & Controls

The driver exposes standard Linux backlight sysfs attributes:

| Sysfs Attribute | Access | Values | Function |
| :--- | :---: | :---: | :--- |
| `/sys/class/backlight/backlight/brightness` | `rw` | `0` – `255` | Direct brightness level. Writing `0` dims to minimum/off; writing `255` is maximum. |
| `/sys/class/backlight/backlight/actual_brightness`| `r` | `0` – `255` | Current hardware brightness acknowledged by driver. |
| `/sys/class/backlight/backlight/max_brightness` | `r` | `255` | Hardware upper limit. |
| `/sys/class/backlight/backlight/bl_power` | `rw` | `0` or `4` | `0`: `FB_BLANK_UNBLANK` (Power ON)<br/>`4`: `FB_BLANK_POWERDOWN` (Power OFF / Sleep) |

---

## 3. Are Any Other Controls Required?

For a full smart display deployment, three controls are essential:

1. **Direct Brightness Setting (`0..255` or `0%..100%`)**:
   * For explicit user control via UI sliders or Home Assistant integrations.
2. **Blanking / Sleep Power Control (`bl_power = 4` vs `0`)**:
   * Critical for Night Mode LCD sleep and screen timeout to prevent panel burn-in / static UI ghosting and minimize idle power consumption and thermal dissipation inside the wall box. Runtime Night Mode scheduling, touch/button wake timeouts, and sysfs writes (`brightness` + `bl_power`) are handled by `mixpad_configd` (`SyncDisplayBacklight`).
3. **Smooth Fade / Ramping Transitions**:
   * Ramping brightness over 300–500ms using cosine/linear easing rather than abrupt stepped changes gives a polished, premium aesthetic.
4. **Autonomous Ambient Light Tracking (Auto-Brightness)**:
   * Coupling the **Sensortek STK3311-X light sensor** to the backlight via a low-overhead daemon to automatically adjust screen brightness to match room ambient light (dimming at night to avoid glare).

---

## 4. Reconstructed Utility (`mixpad_backlight`)

* **Source**: [`reconstructed_programs/mixpad_backlight/mixpad_backlight.c`](../../src/drivers/mixpad_backlight/mixpad_backlight.c)
* **Binary on Target**: `/tmp/mixpad_backlight` (a bench tool: copy it to the device first, for example `scp <binary> root@<DEVICE_IP>:/tmp/`; it is not part of an update package)

### Usage Examples:
```bash
# Display current backlight status and meter
/tmp/mixpad_backlight

# Set brightness by percentage
/tmp/mixpad_backlight set 50%

# Set brightness by raw integer (0..255)
/tmp/mixpad_backlight set 200

# Smoothly fade to 100% over 500 ms
/tmp/mixpad_backlight fade 100% 500

# Smoothly fade to 0% over 500 ms (sleep)
/tmp/mixpad_backlight fade 0% 500

# Turn backlight OFF (blank screen)
/tmp/mixpad_backlight off

# Turn backlight ON
/tmp/mixpad_backlight on

# Toggle backlight power
/tmp/mixpad_backlight toggle

# Launch ambient light-tracking auto-brightness daemon
/tmp/mixpad_backlight auto
```

