# MixPad D1 Touchscreen Monitor (`mixpad_touch_monitor`)

Real-time capacitive touchscreen monitor and gesture analysis utility for the **FocalTech FT6336** digitizer on the Orvibo MixPad D1.

## Hardware Summary
* **Controller**: FocalTech FT6336 / FT6336U
* **Bus**: I2C-1 (`0xff190000`) @ slave address `0x38`
* **Input Device**: `/dev/input/event1` (`fts_ts`)
* **Resolution**: 170 $\times$ 320 pixels (Portrait)

## Build
```bash
make CC=aarch64-linux-gnu-gcc mixpad_touch/mixpad_touch_monitor
```

## Usage
```bash
# Interactive terminal display with gesture engine
/userdata/mixpad_touch_monitor

# Automatically exit after 5 touches
/userdata/mixpad_touch_monitor -c 5

# Stream JSON events
/userdata/mixpad_touch_monitor -j

# Stream raw kernel input events
/userdata/mixpad_touch_monitor -r
```

