# MixPad D1 Ambient Light Sensor Monitor (`mixpad_light_sensor`)

Cross-compiled monitor utility for the **Sensortek STK3311-X / STK3331** optical ambient light sensor on the Orvibo MixPad D1.

## Hardware Summary
* **Chip**: Sensortek STK3311-X / STK3331 (PID `0x5B` in register `0x3E`)
* **Bus**: I2C-2 (`0xff1a0000`) @ slave address `0x57`
* **Sysfs Interface**: `/sys/class/sensor_class/light_value`
* **Optical Scale**: Gain $\times$64 $\rightarrow$ `Lux = Raw * 0.100`

## Build
```bash
make CC=aarch64-linux-gnu-gcc mixpad_light_sensor/mixpad_light_sensor
```

## Usage
```bash
# Interactive visual terminal mode
/userdata/mixpad_light_sensor

# Fast 10 Hz polling
/userdata/mixpad_light_sensor -i 100

# Scripting output (calibrated Lux float only)
/userdata/mixpad_light_sensor -r

# Raw ADC integer count only
/userdata/mixpad_light_sensor --raw-counts

# JSON streaming output
/userdata/mixpad_light_sensor -j

# Custom scaling factor
/userdata/mixpad_light_sensor -s 0.125
```

