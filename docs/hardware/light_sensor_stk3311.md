# MixPad D1 Hardware Deep Dive: Ambient Light Sensor (STK3311-X / STK3331)

## 1. Hardware Overview & Architecture

The MixPad D1 integrates an ambient light and proximity sensor located on the front top bezel adjacent to the dual MEMS microphone apertures. The sensor continuously monitors environmental ambient lighting to facilitate automatic LCD backlight dimming, day/night theme transitions, and front-panel proximity detection.

| Specification | Hardware Implementation |
| :--- | :--- |
| **Chip Model** | **Sensortek STK3311-X / STK3331** Optical Combo Sensor |
| **Product ID (PID)** | `0x5B` (Register `0x3E`) |
| **Revision ID (RID)**| `0x00` (Register `0x3F`) |
| **I2C Bus Controller**| `i2c2` (`0xff1a0000`, Rockchip RK3399/RK3326 I2C IP) |
| **I2C Slave Address**| `0x57` (7-bit address) |
| **Bus Speed** | 100 kHz standard mode |
| **SCL / SDA Pins** | `GPIO3_C5` (SCL) / `GPIO3_C4` (SDA) |
| **Interrupt Mode** | Polling mode (`irq_enable = 0`, DTS `poll_delay_ms = <0xc8>` = 200 ms) |
| **Default ALS Gain** | **Gain $\times$64** (Register `0x02` = `0x32`) |

```mermaid
flowchart LR
    subgraph MixPad_Top_Bezel ["MixPad D1 Bezel & Optical Path"]
        AMB[Ambient Light / Photons] --> GLASS[Protective Bezel Glass]
        GLASS --> DIE[Sensortek STK3311 Photodiode]
    end

    subgraph Sensor_Silicon ["Sensortek STK3311-X (0x57 on I2C-2)"]
        DIE --> ADC[16-bit Integrating ADC]
        ADC --> REGS["Data Registers: 0x13 (MSB), 0x14 (LSB)"]
        CTRL["ALSCTRL (0x02): Gain x64 (0x32)"] --> ADC
    end

    subgraph Kernel_Space ["Linux Kernel (4.4.194 aarch64)"]
        REGS -->|I2C-2 Polling @ 5 Hz| KDRV["Rockchip ls_stk3x3x Driver"]
        KDRV -->|Unscaled Raw ADC Count| SYSFS["/sys/class/sensor_class/light_value"]
    end

    subgraph User_Space ["User Space Application Layer"]
        SYSFS --> APP["mixpad_light_sensor CLI"]
        APP -->|Scale: x0.100| CALC["Calibrated Illuminance (Lux)"]
    end
```

---

## 2. Kernel Driver & Sysfs Reverse Engineering

### 2.1 Driver Identification
The MixPad D1 kernel (`Linux 4.4.194 aarch64`) does **not** compile the standard mainline Linux IIO driver (`CONFIG_IIO_STK3310`). Instead, it uses Rockchip's legacy vendor input subsystem driver:
* **Driver Source**: `drivers/input/sensors/ls/ls_stk3x3x.c`
* **Device Tree Binding**:
  ```dts
  ls_stk3x3x: light@57 {
      compatible = "ls_stk3x3x";
      status = "okay";
      reg = <0x57>;
      type = <0x05>;
      irq_enable = <0x00>;
      poll_delay_ms = <0xc8>;      /* 200 ms polling period (5.0 Hz) */
      phandle = <0xfe>;
  };
  ```

### 2.2 Why Sysfs Outputs Raw ADC Counts (Not Lux)
Disassembly of `light_read_value` and `stk_als_cal` directly from the decompressed kernel image (`Image`) revealed why `/sys/class/sensor_class/light_value` reports numbers like `2500` instead of `250`:

1. **Hardware Read**: `light_read_value` reads 2 bytes from I2C registers `0x13` (MSB) and `0x14` (LSB) and constructs a 16-bit word (`be16_to_cpu`).
2. **Calibration Bypass**: `stk_als_cal` inspects offset `0x201` (`ldrb w1, [x0, #513]`) for a device-tree factory calibration flag. Because no factory calibration curves are defined in the MixPad D1 device tree, the code takes the fast exit branch `tbz w1, #1, 0x13c`.
3. **Pass-Through Output**: At branch `0x13c`, the raw 16-bit integer is written directly to the output buffer without scaling.
4. **Conclusion**: `/sys/class/sensor_class/light_value` is **100% bit-for-bit identical** to the unscaled hardware ADC count.

---

## 3. Optical Conversion Scale & Mathematical Model

### 3.1 Register `0x02` (`ALSCTRL`) Bit Breakdown
Direct register query on the MixPad D1 via `i2cget -f -y 2 0x57 0x02` returns **`0x32`**:

$$\text{Binary: } \mathbf{00110010}_2$$

| Bits | Field | Value | Hardware State |
| :---: | :---: | :---: | :--- |
| `[7:6]` | `PRS_ALS` | `00`b | Interrupt persistence: 1 conversion period |
| `[5:4]` | `GAIN_ALS` | `11`b | **Sensitivity Gain: $\times$64** |
| `[3:0]` | `IT_ALS` | `0010`b | Integration Time step index 2 (~50 ms) |

### 3.2 Standard Scaling Table (Sensortek STK3310/STK3311)
Per the Sensortek datasheet and Linux kernel `drivers/iio/light/stk3310.c`:

$$\text{Scale Table } (\text{Lux per raw count}):$$
* **Gain $\times$1 (`00`b)**: $6.400\text{ lux / count}$
* **Gain $\times$4 (`01`b)**: $1.600\text{ lux / count}$
* **Gain $\times$16 (`10`b)**: $0.400\text{ lux / count}$
* **Gain $\times$64 (`11`b, Active)**: **$0.100\text{ lux / count}$**

### 3.3 Formula & Ground-Truth Lighting Levels

$$\text{Illuminance (Lux)} = \text{Raw ADC Count} \times 0.100 \quad \left(\text{or } \text{Lux} = \frac{\text{Raw Count}}{10}\right)$$

| Environment | Raw Count Range | Calibrated Lux Range | Category Display |
| :--- | :---: | :---: | :--- |
| **Sensor Covered / Pitch Dark** | `0` – `20` | $0.0$ – $2.0\text{ lx}$ | `Pitch Dark / Covered` |
| **Dim Bedroom / Nightlight** | `20` – `250` | $2.0$ – $25.0\text{ lx}$ | `Very Dim (Night / Twilight)` |
| **Living Room Ambient** | `250` – `1000` | $25.0$ – $100.0\text{ lx}$ | `Dim Ambient (Living Room)` |
| **Standard Office / Desk Lamp**| `1000` – `4000`| $100.0$ – $400.0\text{ lx}$ | `Normal Indoor (Office / Work Desk)` |
| **Daylight Window / Bright Studio**| `4000` – `10000`| $400.0$ – $1000.0\text{ lx}$ | `Bright Indoor (Studio / Daylight)` |
| **Direct Spotlight / Overcast Day**| `10000` – `50000`| $1000.0$ – $5000.0\text{ lx}$ | `High Brightness (Spotlight)` |
| **Direct Sunlight / Phone Torch** | $> 50000$ | $> 5000.0\text{ lx}$ | `Intense Light (Direct Sunlight)` |

---

## 4. Reconstructed Monitor Utility (`mixpad_light_sensor`)

The reconstructed program is located at:
* Source: [`reconstructed_programs/mixpad_light_sensor/mixpad_light_sensor.c`](../../src/drivers/mixpad_light_sensor/mixpad_light_sensor.c)
* Target Deployment: `/tmp/mixpad_light_sensor` (a bench tool: copy it to the device first, for example `scp <binary> root@<DEVICE_IP>:/tmp/`; it is not part of an update package)

### Features
1. **Accurate Calibrated Lux**: Applies the exact $0.100$ scale factor while preserving raw integer telemetry.
2. **Dynamic Visual Meter**: Real-time terminal progress bar with ANSI color coding based on qualitative illuminance tier.
3. **Direct I2C Hardware Fallback**: If the sysfs node is unmounted or missing, automatically falls back to direct register queries via `/dev/i2c-2` using `I2C_SLAVE_FORCE`.
4. **Integration Ready**:
   * `-r, --raw`: Prints calibrated lux float for shell scripting.
   * `--raw-counts`: Prints raw integer counts.
   * `-j, --json`: Streaming JSON for Home Assistant / MQTT daemons.
   * `-i, --interval <ms>`: Configurable sampling frequency (default 250 ms / 4 Hz).
   * `-s, --scale <factor>`: User-definable calibration multiplier.

### Example Run
```text
[root@rk3326_64:/tmp]# /tmp/mixpad_light_sensor
=========================================================================
 MixPad D1 Ambient Light Sensor (Sensortek STK3311/STK3331)
=========================================================================
Hardware Target : I2C-2 @ 0x57 (Claimed by kernel driver: ls_stk3x3x)
Data Source     : /sys/class/sensor_class/light_value
Gain / Scale    : Gain x64 (Scale: 0.100 lux/count -> Lux = Raw * 0.100)
Polling Rate    : 250 ms (4.0 Hz)
Control         : Press Ctrl+C to terminate and view session statistics
-------------------------------------------------------------------------
[13:02:18.512] Lux:  372.3 lx (Raw:  3723) | [██████████░░░░░░░░░░░░░░░░░░]  37% | Normal Indoor (Office / Work Desk)
[13:02:18.765] Lux:  381.2 lx (Raw:  3812) | [██████████░░░░░░░░░░░░░░░░░░]  38% | Normal Indoor (Office / Work Desk)
[13:02:19.018] Lux:  357.6 lx (Raw:  3576) | [██████████░░░░░░░░░░░░░░░░░░]  35% | Normal Indoor (Office / Work Desk)
^C
=========================================================================
 Session Summary:
   Duration     : 00m 08s
   Total Samples: 32
   Min Reading  :  357.6 lx (Raw Count: 3576)
   Max Reading  :  381.2 lx (Raw Count: 3812)
   Average Lux  :  371.4 lx
=========================================================================
```

