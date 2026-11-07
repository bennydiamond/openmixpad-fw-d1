# MixPad D1 Backlight Controller (`mixpad_backlight`)

Backlight brightness and power management utility for the **Broadchip BCT3220** LED driver on the Orvibo MixPad D1.

## Hardware Summary
* **Controller**: Broadchip BCT3220 constant-current LED driver
* **GPIO Pin**: GPIO 16 (`GPIO0_B0`, pin `0x10`, `bl_en` in DTS)
* **Brightness Range**: `0` to `255` (`/sys/class/backlight/backlight/brightness`)
* **Power State**: `/sys/class/backlight/backlight/bl_power` (`0` = ON, `4` = OFF)

## Build
```bash
make CC=aarch64-linux-gnu-gcc mixpad_backlight/mixpad_backlight
```

## Usage
```bash
# Query status & meter
/userdata/mixpad_backlight

# Set brightness
/userdata/mixpad_backlight set 50%
/userdata/mixpad_backlight set 220

# Smoothly fade to target level
/userdata/mixpad_backlight fade 100% 500
/userdata/mixpad_backlight fade 20% 300

# Power management
/userdata/mixpad_backlight on
/userdata/mixpad_backlight off
/userdata/mixpad_backlight toggle

# Ambient light auto-brightness daemon
/userdata/mixpad_backlight auto
```

