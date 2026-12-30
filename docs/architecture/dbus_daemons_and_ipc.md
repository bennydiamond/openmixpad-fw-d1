# Distributed D-Bus Architecture, Dimmer Coordinator & Userland Button Router

This document specifies the distributed Inter-Process Communication (IPC) architecture for the Orvibo MixPad D1 userland stack, including the **Dimmer Coordinator (`mixpad_dimmer_coordinator`)**, **hardware adapter (`mixpad_dimmerd`)**, and **Userland Button Daemon (`mixpad_buttond`)**.

---

## 1. Distributed System Architecture & D-Bus Synchronization Model

### 1.1 Architectural Goals
The MixPad D1 software stack is designed as a **distributed, loosely coupled multi-daemon system** where each daemon has a single responsibility, owns its hardware or domain state, and reports all state changes on a shared system bus:
- **Hardware Daemons**: `mixpad_dimmerd` (PL7211 phase-cut dimmer & power telemetry), `mixpad_buttond` (physical button gesture classifier), `mixpad_uid` (UI coordinator), `mixpad_energyd` / sensor daemons.
- **Dimmer Coordinator**: `mixpad_dimmer_coordinator` consumes button actions, applies shared control policy, forwards commands to dimmerd, and exposes a combined state/control API for consumers.
- **Consumer & Bridge Daemons**: MQTT / Home Assistant bridge, local HTTP/WebSocket API server, on-screen GUI application, and CLI administration tools.

Because multiple consumers (MQTT client, GUI, HTTP server, automation scripts) need to observe state transitions and button events simultaneously (`1-to-N` fan-out) as well as send commands (`N-to-1` RPC), the **System D-Bus (`dbus-daemon --system` at `unix:path=/var/run/dbus/system_bus_socket`)** serves as the central message broker.

```mermaid
flowchart TD
    subgraph Hardware["Hardware & Kernel Layer"]
        PL7211["Prolific PL7211 MCU\n(/dev/ttyS5 + GPIO 104)"]
        KEY["Front Pushbutton\n(/dev/input/event3 KEY_F2)"]
    end

    subgraph Failsafe["Tier 1 Hardware Failsafe (Independent)"]
        BTN_SH["/oem/btn_listener.sh\n+ /etc/power-key.sh\n(7x Press -> AP, 30s Hold -> Reboot)"]
    end

    subgraph Daemons["Domain & Hardware Daemons"]
        DIMMERD["mixpad_dimmerd\n(org.mixpad.Dimmer)\nPL7211 adapter"]
        COORD["mixpad_dimmer_coordinator\n(org.mixpad.DimmerCoordinator)\ncontrol policy + status API"]
        BUTTOND["mixpad_buttond\n(org.mixpad.Button)"]
    end

    subgraph DBUS["System D-Bus Broker (/var/run/dbus/system_bus_socket)"]
        BUS(("dbus-daemon --system\n1-to-N Signal Fan-Out\n& Method Routing"))
    end

    subgraph Consumers["Multiple Concurrent Listeners & Controllers"]
        MQTT["MQTT / Home Assistant Bridge"]
        GUI["Local Screen UI Daemon"]
        HTTP["HTTP / WebSocket Server"]
        CLI["CLI Tools (gdbus / dbus-send)"]
    end

    PL7211 <-->|"115200 8N1\nDSP & Telemetry"| DIMMERD
    KEY -->|"evdev"| BTN_SH
    KEY -->|"evdev (non-exclusive)"| BUTTOND

    DIMMERD <-->|"hardware state + commands"| BUS
    COORD <-->|"control API + mirrored state"| BUS
    BUTTOND <-->|"Action(gesture, duration_ms)\n(publish only)"| BUS

    BUS <--> MQTT
    BUS <--> GUI
    BUS <--> HTTP
    BUS <--> CLI
```

---

### 1.2 Stateless Broker + Full State Synchronization Protocol
Although `dbus-daemon` itself does not store daemon state, our `org.mixpad.*` daemons implement a deterministic **3-part synchronization protocol** using standard `org.freedesktop.DBus.Properties` plus an explicit `EmitState()` broadcast method so that every daemon stays 100% in sync across starts, stops, and restarts:

1. **Consumer Startup / Restart Sync (Pull or Broadcast-Request)**:
   - When a listener (e.g., the MQTT daemon or GUI) starts or restarts, it can either:
     - Call standard **`org.freedesktop.DBus.Properties.GetAll("org.mixpad.DimmerCoordinator")`** to receive the combined key-value dictionary (`a{sv}`), including availability flags, **OR**
     - Call **`org.mixpad.DimmerCoordinator.EmitState()`** to request a full coordinator state broadcast.
2. **Producer Startup / Restart Sync (Automatic Announce)**:
   - Each daemon announces state after claiming its name. The coordinator also queries current dimmer and button name ownership and pulls dimmer state on connect/reconnect, so it works regardless of daemon startup order.
   - Consumers can watch the coordinator's `NameOwnerChanged` and `StateChanged` signals without polling.
3. **Live Delta & Telemetry Sync (`1-to-N` Fan-Out)**:
   - Whenever any configuration parameter, output state, brightness level, or hardware telemetry value (voltage, wattage, alarm) changes, the owning daemon emits:
     - Standard **`org.freedesktop.DBus.Properties.PropertiesChanged(s interface, a{sv} changed_properties, as invalidated)`**
     - **`org.mixpad.<Service>.StateChanged(a{sv} full_state)`**
   - The coordinator mirrors dimmer properties and republishes them on its own interface; telemetry ownership remains with dimmerd.

---

### 1.3 System D-Bus Security Policy (`/etc/dbus-1/system.d/org.mixpad.conf`)
Stock firmware shipped with a symlink `/rom/etc/dbus-1/system.d/com.orvibo.mixpadc.conf` $\rightarrow$ `/oem/config/com.orvibo.mixpadc.conf`. Because Option B cleanup removed Orvibo's `/oem/config` files, we replace that dangling symlink in `/overlay` with a dedicated, clean policy file at **`/etc/dbus-1/system.d/org.mixpad.conf`**:

```xml
<!DOCTYPE busconfig PUBLIC
 "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <policy user="root">
    <allow own_prefix="org.mixpad"/>
    <allow own="org.mixpad.DimmerCoordinator"/>
    <allow send_destination="org.freedesktop.DBus"/>
    <allow send_destination="org.mixpad.Dimmer"/>
    <allow send_destination="org.mixpad.Button"/>
    <allow send_destination="org.mixpad.DimmerCoordinator"/>
    <allow send_interface="org.mixpad.Dimmer"/>
    <allow send_interface="org.mixpad.Button"/>
    <allow send_interface="org.mixpad.DimmerCoordinator"/>
    <allow send_interface="org.freedesktop.DBus.Properties"/>
    <allow send_interface="org.freedesktop.DBus.Introspectable"/>
    <allow receive_sender="org.mixpad.Dimmer"/>
    <allow receive_sender="org.mixpad.Button"/>
    <allow receive_sender="org.mixpad.DimmerCoordinator"/>
    <allow receive_sender="org.freedesktop.DBus"/>
  </policy>
  <policy context="default">
    <allow send_destination="org.mixpad.Dimmer"/>
    <allow send_destination="org.mixpad.Button"/>
    <allow send_destination="org.mixpad.DimmerCoordinator"/>
    <allow receive_sender="org.mixpad.Dimmer"/>
    <allow receive_sender="org.mixpad.Button"/>
    <allow receive_sender="org.mixpad.DimmerCoordinator"/>
    <allow receive_sender="org.freedesktop.DBus"/>
  </policy>
</busconfig>
```

---

## 2. Dimmer Daemon Specification (`mixpad_dimmerd`)

### 2.1 Overview & Hardware Responsibilities
- **Binary Path**: `/oem/mixpad_dimmerd`
- **Persistent Config File**: `/userdata/cfg/dimmer.json`
- **D-Bus Bus Name**: `org.mixpad.Dimmer`
- **D-Bus Object Path**: `/org/mixpad/Dimmer`
- **D-Bus Interface**: `org.mixpad.Dimmer`
- **Hardware Interface**:
  - **UART Port**: `/dev/ttyS5` (`115200` baud, `8N1` raw termios — matches `src/go/mixpad/internal/pl7211/`)
  - **Hardware Reset Pin**: `GPIO 104` (`/sys/class/gpio/gpio104/value`, active-low reset pulse)
  - **Embedded DSP Firmware**: 2048-byte Prolific PL7211 microcode image (`2024-03-05`, checkflag `0x2A`) uploaded to SRAM `0x2800–0x2FFF` in 16-byte DMA bursts (`0x3805 = 0x10`).

### 2.2 PL7211 Lifecycle & Self-Healing Watchdog
1. **Startup Initialization**:
   - Reads `/userdata/cfg/dimmer.json` (creating default safe config if missing).
   - Opens `/dev/ttyS5` at `115200 8N1` (raw mode).
   - Probes PL7211 registers `0x3802` (DSP Control) and `0x2FFC` (4-byte SRAM Microcode Version).
   - **Zero-Flicker Warm Restart**: If `0x3802 == 0x80` and `0x2FFC == [24, 03, 05, 2A]`, the PL7211 is already running with valid microcode in SRAM; `mixpad_dimmerd` adopts the chip without pulsing `GPIO 104` so the physical light does not blink during a daemon restart.
   - **Cold Boot / Uninitialized Chip**: If `0x3802 != 0x80` or version check fails (or if `ResetChip()` is explicitly called):
     1. Pulses `GPIO 104` exactly as `hardwareResetPL7211()` does: drive `1` (20 ms) → `0` (100 ms, reset asserted) → `1` (wait 100 ms for bootloader ready).
     2. Disables DSP (`0x3802 = 0x00`), enables 16-byte burst mode (`0x3805 = 0x10`), writes all 128 chunks (2048 bytes) to `0x2800–0x2FFF`, and disables burst mode (`0x3805 = 0x00`).
     3. Verifies `0x2FFC == [24, 03, 05, 2A]`.
     4. Writes Magic Init (`0x3814 = 0x55`), Operational Mode (`0x380D = 0xD3`), Timeout (`0x380E = 0x03`), and starts the DSP engine (`0x3802 = 0x80`).
     5. Applies `PowerOnBehavior` (`"restore"`, `"off"`, or `"on"`).
   - **Saved settings and state**: at startup `mixpad_dimmerd` asks `org.mixpad.Config` for the `dimmer` namespace. If `configd` is not on the bus yet (both are restarted together, as a dev deploy does) it **waits up to 5 s** (asking every 200 ms) before it gives up. If `configd` still does not answer it comes up on defaults that cannot hurt: **switch mode, off**, and a lit lamp goes **straight to off in one latch**; it is never mirrored as ON first, which at the default brightness of 100 used to send a lamp lit at 4% to full. It logs `org.mixpad.Config did not answer within 5s: using the defaults (switch mode, off)`. With `configd` answering, a restart mirrors the live chip and touches nothing, as above.
2. **Periodic Telemetry & Brownout Watchdog Loop (Every 2 Seconds)**:
   - Reads `0x3802` (DSP running check), `0x3804` (output enable), `0x3916` (2-byte Alarm register), `0x3078` (6-byte RMS Voltage), and `0x3090` (6-byte Active Watts).
   - **Automatic Brownout Recovery**: Because the PL7211 stores its microcode in volatile SRAM, a brief AC mains glitch can reset the PL7211 MCU while the RK3326 SoC stays up. If the 2-second poll ever observes `0x3802 != 0x80`, `mixpad_dimmerd` automatically re-runs the DSP upload sequence and restores the output enable and conduction step within `< 400ms`.
   - Whenever `VoltageRms` or `PowerWatts` changes (published as soon as they are read, with no deadband and no rate limit; they are read once every 10 s, which is the poll schedule's doing, and which changes are sent on to Home Assistant is the integration's reporting rule) or `AlarmStatus` changes, `mixpad_dimmerd` emits `PropertiesChanged` and `StateChanged`.

---

### 2.3 D-Bus Properties (`org.mixpad.Dimmer`)

| Property Name | D-Bus Type | Access | Default | Description |
| :--- | :---: | :---: | :---: | :--- |
| **`Mode`** | `s` | R/W | `"switch"` | Operating mode: `"switch"` (on/off only: full conduction step `1024`, brightness constrained to `0%` or `100%`) or `"dimmer"` (continuous phase-cut dimming). |
| **`State`** | `b` | R/W | `false` | Current light output state (`true` = ON, `false` = OFF). |
| **`Brightness`** | `u` | R/W | `100` | Target brightness percentage (`0..100`; `0` = OFF, `1..100` in dimmer mode, `0` or `100` in switch mode). In dimmer mode, retained while `State == false` so turning ON restores previous brightness. |
| **`MinBrightnessStep`** | `u` | R/W | `150` | Minimum PL7211 conduction step (`1..1024`, where `1024` = 100%) mapped to `Brightness = 1%`. Prevents LED low-end flicker/dropout. |
| **`MaxBrightnessStep`** | `u` | R/W | `1024` | Maximum PL7211 conduction step (`1..1024`) mapped to `Brightness = 100%`. High-end trim ceiling. |
| **`Curve`** | `s` | R/W | `"scurve"` | Active dimming transfer curve: `"led_cutin"` (`0`), `"logarithmic"` (`1`), `"linear"` (`2`), `"incandescent"` (`3`), `"high_thresh"` (`4`), `"scurve"` (`5`), `"square"` (`6`), or `"exponential"` (`7`). |
| **`FadeOnMs`** | `u` | R/W | `200` | Smooth transition ramp time in milliseconds (`0..5000` ms) when turning ON or brightening in `"dimmer"` mode (`0` = instant step). Duration scales proportionally to brightness delta. |
| **`FadeOutMs`** | `u` | R/W | `200` | Smooth transition ramp time in milliseconds (`0..5000` ms) when turning OFF or dimming down in `"dimmer"` mode (`0` = instant step). Ramps down smoothly before disabling the output. Duration scales proportionally to brightness delta. |
| **`FadeMs`** | `u` | R/W | `200` | Legacy transition ramp alias (`0..5000` ms). Writing updates both `FadeOnMs` and `FadeOutMs`. |
| **`PowerOnBehavior`** | `s` | R/W | `"restore"` | Action on cold boot after AC power loss: `"restore"` (unified across modes: `Brightness = 0` always boots OFF, and any non-zero `Brightness` with `State = "on"` restores ON at `100%` in `"switch"` mode or the saved `Brightness` in `"dimmer"` mode), `"off"` (always boot OFF), or `"on"` (always boot ON). |
| **`DefaultOnBrightness`** | `u` | R/W | `0` | Brightness (`1..100`) to apply when turned on via `TurnOn()`/`Toggle()`. If `0`, restores the last active `Brightness`. |
| **`RawConductionStep`** | `u` | Read-Only | `0` | Actual 10-bit conduction step (`0..1024`) currently latched in PL7211 register `0x3825`. |
| **`RelayClosed`** | `b` | Read-Only | `false` | Output enable, register `0x3804` (`true` = `0x56` on, `false` = `0x16` off). The name is historical: **the board has no relay**. Two back-to-back MOSFETs switch the load in both modes, so off does not isolate the fixture: a small leakage current remains, which can make some LED bulbs glow faintly. Turn off the breaker before working on the fixture. |
| **`DspRunning`** | `b` | Read-Only | `true` | `true` when PL7211 DSP core register `0x3802 == 0x80`. |
| **`DspVersion`** | `s` | Read-Only | `"2024-03-05:0x2A"` | Microcode version read back from SRAM register `0x2FFC`. |
| **`VoltageRms`** | `d` | Read-Only | `120` | Live AC mains RMS voltage in Volts, to 10 mV, from register `0x3078` (`raw / 2^24`). Sampled every 10 s; published whenever it changes. |
| **`PowerWatts`** | `d` | Read-Only | `0` | Live load active power in Watts, to the milliwatt, from register `0x3090` (`raw / 2^24`). Sampled every 10 s (the stock firmware's staggered schedule); published whenever it changes. Both used to be whole numbers (`u`): a bulb dimmed to 4% read 0 W. |
| **`AlarmRaw`** | `u` | Read-Only | `0` | Raw 16-bit fault register value from `0x3916`. |
| **`AlarmStatus`** | `s` | Read-Only | `"ok"` | Decoded hardware alarm state: `"ok"`, `"power_fault"` (byte 0 bit 1), `"overtemp"` (byte 1 bit 6), or `"power_fault,overtemp"`. |

---

### 2.4 Dimming Curve Mapping (`Curve` → `RawConductionStep`)
Curves are 257-entry `uint16_t` lookup tables: indices `0..5` are the stock firmware's, checked entry by entry against `CURVE_0_Data` to `CURVE_5_Data` in `liborbdimmer.so` of the D1 update 3.4.5.619 ([`curves.go`](../../src/go/mixpad/internal/pl7211/curves.go)), and indices `6..7` add analytic quadratic (`square`) and `exponential` tables. For its own dimmer the stock firmware always uses table 5, which is why `"scurve"` is the default, and it sends the table value as it is (`c × 1024 / 65535`). The daemon uses only the shape of a table and stretches it over the configured window, so that Min and Max mean the same for every curve:

1. Convert percent to the table index: $b_{255} = \text{round}(B \times 255 / 100)$, with $B \in [1..100]$ (so $b_{255} \ge 3$).
2. Look up $c = \text{curve}[b_{255}]$, $c_{min} = \text{curve}[1]$, $c_{max} = \text{curve}[255]$.
3. Compress into the configured conduction window:

$$\text{RawConductionStep} = \text{Min} + \frac{(c - c_{min}) \times (\text{Max} - \text{Min})}{c_{max} - c_{min}}$$

where Min = `MinBrightnessStep` and Max = `MaxBrightnessStep`, using integer arithmetic and clamping to `1024`.

The names are this project's, kept for compatibility: the stock library only numbers its tables, and some names do not describe the shape. The web console shows the label.

| Curve ID | Curve Name | Label | Shape (`CURVE_<ID>_Data`) |
| :---: | :--- | :--- | :--- |
| `0` | `"led_cutin"` | Boost Above 98% | Nearly `scurve`; the final jump is spread over 99% and 100% |
| `1` | `"logarithmic"` | Boost Above 95% | Nearly straight to 95%, then steep |
| `2` | `"linear"` | Linear | Proportional (`index × 256`) |
| `3` | `"incandescent"` | Deep Dim | Roughly cubic: very gentle low end |
| `4` | `"high_thresh"` | Soft | Between linear and square, once its built-in floor is stretched out |
| `5` | `"scurve"` | Orvibo Stock | Straight to 99%, then a jump to the maximum. **Default**, also the fallback for invalid IDs |
| `6` | `"square"` | Square | Quadratic ($t^2$) |
| `7` | `"exponential"` | Exponential | $(10^t - 1)/9$ |

*(In `"switch"` mode, `State == true` always latches `RawConductionStep = 1024`, and `State == false` latches `RawConductionStep = 0`. **Switch mode never fades**, whatever `FadeOnMs`/`FadeOutMs` say: the output goes from 0 to 1024 and back in one latch, because the load may be a neon tube or a ballast that must not be ramped, and a mode change to `"switch"` while a fade is running cuts the fade and latches full at once. Only `applyFaded` starts a fade, and it does so only in dimmer mode. Measured on the development device with a 2500 ms fade-out set: dimmer mode 100% to off took 2.6 s; switch mode on to off took 0.03 s and off to on 0.04 s, which is the round trip of the measurement.)*

---

### 2.5 D-Bus Methods & Signals (`org.mixpad.Dimmer`)

#### Methods:
- **`TurnOn() -> (b ok)`**: Turns light output ON (applying `DefaultOnBrightness` if $>0$, else current `Brightness`).
- **`TurnOff() -> (b ok)`**: Turns light output OFF (sets conduction `0` and disables the output, `0x3804 = 0x16`).
- **`Toggle() -> (b new_state)`**: Flips `State` between ON and OFF and returns the new state.
- **`SetBrightness(u brightness) -> (b ok)`**: Sets `Brightness` (`1..100`). If `brightness == 0`, calls `TurnOff()`; if `brightness >= 1` and `State == false`, also turns output ON.
- **`StepBrightness(i delta_percent) -> (u new_brightness)`**: Adjusts `Brightness` by `delta_percent` (clamped to `1..100`), used for smooth button hold-to-dim ramping.
- **`SetMode(s mode) -> (b ok)`**: Switches between `"switch"` and `"dimmer"` mode and persists to `/userdata/cfg/dimmer.json`.
- **`SetRange(u min_step, u max_step) -> (b ok)`**: Updates `MinBrightnessStep` and `MaxBrightnessStep` (`1..1024`, `min_step <= max_step`) and immediately re-computes output step.
- **`SetCurve(s curve) -> (b ok)`**: Selects active dimming curve by name (`"led_cutin"`, `"logarithmic"`, `"linear"`, `"incandescent"`, `"high_thresh"`, `"scurve"`, `"square"`, `"exponential"`) or index (`"0"`..`"7"`).
- **`Configure(a{sv} settings) -> (b ok)`**: Batch-updates any writable properties (`Mode`, `Brightness`, `MinBrightnessStep`, `MaxBrightnessStep`, `Curve`, `FadeMs`, `PowerOnBehavior`, `DefaultOnBrightness`) atomically and saves to `/userdata/cfg/dimmer.json`.
- **`GetState() -> (a{sv} state)`**: Returns the full dictionary of all properties directly to the caller.
- **`EmitState() -> (b ok)`**: Forces `mixpad_dimmerd` to immediately broadcast `StateChanged(a{sv})` and `PropertiesChanged` to all bus listeners.
- **`ResetChip() -> (b ok)`**: Forces a hardware `GPIO 104` reset of the PL7211, re-uploads the 2048-byte DSP firmware blob, and restores the current output state.

#### Signals:
- **`StateChanged(a{sv} state)`**: Broadcasts the complete state dictionary on startup, whenever any property changes, and whenever `EmitState()` is called.
- **`HardwareFault(u alarm_raw, s alarm_status)`**: Broadcast immediately if register `0x3916` reports an over-temperature or power fault.
- **`org.freedesktop.DBus.Properties.PropertiesChanged(s interface, a{sv} changed, as invalidated)`**: Standard D-Bus property change notification.

### 2.6 Dimmer Coordinator (`mixpad_dimmer_coordinator`)

- **Binary Path**: `/oem/mixpad_dimmer_coordinator`
- **Persistent Button Policy**: `/userdata/cfg/dimmer_coordinator.json`
- **D-Bus Bus Name / Path / Interface**: `org.mixpad.DimmerCoordinator`, `/org/mixpad/DimmerCoordinator`, `org.mixpad.DimmerCoordinator`
- **Responsibilities**: Subscribe to `org.mixpad.Button.Action`; interpret gestures; forward commands to `org.mixpad.Dimmer`; mirror dimmer configuration, output state, and telemetry; report `DimmerAvailable`, `ButtonAvailable`, and `OutputSynchronized`.
- **State ownership in this implementation**: dimmerd remains the persisted authority for dimmer mode, brightness, and hardware output. The coordinator owns multi-source control policy (including `ListenButton` and ramp direction) and presents the shared API. A future migration can move the persisted dimmer model without changing consumers of `org.mixpad.DimmerCoordinator`.

The coordinator reconnects its D-Bus signal matches after bus restarts, re-queries current well-known-name owners, and fetches dimmer `GetAll` state on startup and whenever dimmerd reappears. This avoids depending on startup order or on receiving an earlier broadcast.

Button policy (persisted in `/userdata/cfg/dimmer_coordinator.json` via `org.mixpad.Config` under the `coordinator` namespace: `listen_button` [default `true`] and `hold_ramp_enabled` [default `true`]):

| Gesture | Coordinator reaction |
| :--- | :--- |
| `single_click` | `Toggle()` (when turning ON from OFF, restores previous brightness) |
| `double_click` | `SetBrightness(100)` |
| `hold_start` | If `hold_ramp_enabled=false` or `Mode=="switch"`, ignored completely. Otherwise, claims exclusive button hold ownership; if light is OFF, overrides previous brightness by calling `SetBrightness(1)` immediately, sets direction up, and starts a `500 ms` energize pause at 1%; else if brightness ≤10%, sets direction up; else if brightness ≥90%, sets direction down; otherwise retains direction |
| `hold_tick` | If `hold_ramp_enabled=false` or `Mode=="switch"`, ignored completely. Otherwise, waits out the `500 ms` energize pause when starting from OFF, then calls `StepBrightness(±5)` in the current direction (never reverses direction mid-hold when crossing 90%/10% or reaching 100%/1%); if ramping down and held at 1% for 1.5 s, calls `TurnOff()` |
| `hold_release` | If `hold_ramp_enabled=false` or `Mode=="switch"`, clears hold state without altering direction. Otherwise, releases button hold ownership; if OFF or ≤10% set direction up, else if ≥90% set direction down, otherwise flip direction for the next hold |

> [!TIP]
> **Hardware Mic Mute Independence**: The physical front button (`KEY_F2`) is wired on the PCB to an autonomous RC timing circuit that toggles the hardware microphone cut latch and Red LED after ~5 seconds of continuous hold. When `hold_ramp_enabled` is set to `false` or when configured in `switch` mode, users can hold the button for 5 seconds to toggle microphone privacy without altering light state or brightness level.

While a physical button hold is active (`hold_start` through `hold_release`), the physical button has strict precedence: external control calls (`TurnOn`, `TurnOff`, `Toggle`, `SetBrightness`, `StepBrightness`, `Configure`, etc.) are **immediately rejected** with `org.mixpad.Error.Busy` rather than queued, preventing stale MQTT/UI commands from executing when the user releases the button. `ListenButton=false` suppresses coordinator actions while buttond continues publishing gestures. Consumers should call this coordinator API rather than issue separate dimmerd calls so all control sources share the same interface.

---

## 3. Userland Button Daemon Specification (`mixpad_buttond`)

### 3.1 Two-Layer Separation of Concerns
The MixPad D1 has a single physical momentary push-button on the bottom bezel (`/dev/input/event3`, `EV_KEY`, `KEY_F2`, code `60`). To ensure userland customization can never compromise system recovery, button handling is split into two independent layers that read `/dev/input/event3` concurrently:

1. **Layer 1 — Tier 1 Hardware Failsafe (`/oem/btn_listener.sh` $\rightarrow$ `/etc/power-key.sh`)**:
   - Runs at `nice -10`. The shell scripts set their own `oom_score_adj` to -1000 (`evtest` is -800, set by `proc_limits.sh`).
   - Watches **only** for emergency hardware recovery sequences:
     - **7 rapid presses** ($\le 2\text{s}$ between presses) $\rightarrow$ triggers Wi-Fi Recovery SoftAP (`/tmp/wifi_force_ap`).
     - **30-second continuous hold** $\rightarrow$ reboots. This has two independent implementations: the timer in `power-key.sh` (it logs to `/dev/kmsg`, starts `sync` in the background, waits 3 seconds and runs `reboot -f`) and `/oem/mixpad_btn_daemon`, which does only this (see below). Either one reboots the device.
2. **Layer 2 — Userland Button Daemon (`mixpad_buttond` on D-Bus `org.mixpad.Button`)**:
   - Opens `/dev/input/event3` non-exclusively (`O_RDONLY`).
   - Classifies normal user gestures (`single_click`, `double_click`, `triple_click`, `hold_start`, `hold_tick`, `hold_release`) and **only publishes them** as `Action` signals. It has **no knowledge of the dimmer** and never calls any other daemon.
   - Gesture policy lives in `mixpad_dimmer_coordinator` (see §2.6). Other consumers can use the same coordinator API without duplicating button behavior.

---

### 3.2 Gesture Timing State Machine
- **Multi-Click Window (`ClickTimeoutMs`, default `300` ms)**:
  - When the button is pressed and released in `< 400` ms (`HoldThresholdMs`), the click counter increments.
  - Once `300` ms elapses after release without another press:
    - Count = 1 $\rightarrow$ emits `Action("single_click", press_duration_ms)`
    - Count = 2 $\rightarrow$ emits `Action("double_click", total_ms)`
    - Count = 3 $\rightarrow$ emits `Action("triple_click", total_ms)`
    - Count $\ge 4$ $\rightarrow$ ignored by userland (reserved for the 7-press failsafe in Layer 1).
- **Hold / Dimming Ramp (`HoldThresholdMs`, default `400` ms, `HoldTickMs`, default `120` ms)**:
  - If the button remains depressed for `400` ms:
    - Emits `Action("hold_start", 400)`.
    - Every `120` ms while still held (up to 10 seconds, well below the 30s reboot failsafe), emits `Action("hold_tick", elapsed_ms)`.
    - Upon release, emits `Action("hold_release", total_hold_ms)`.

---

### 3.3 D-Bus Properties, Methods & Signals (`org.mixpad.Button`)
- **Binary Path**: `/oem/mixpad_buttond`
- **Persistent Config File**: `/userdata/cfg/button.json`
- **D-Bus Bus Name**: `org.mixpad.Button`
- **D-Bus Object Path**: `/org/mixpad/Button`
- **D-Bus Interface**: `org.mixpad.Button`

#### Properties:
| Property Name | D-Bus Type | Access | Default | Description |
| :--- | :---: | :---: | :---: | :--- |
| **`ClickTimeoutMs`** | `u` | R/W | `300` | Multi-click grouping window in milliseconds (`150..800`). |
| **`HoldThresholdMs`** | `u` | R/W | `400` | Hold detection threshold in milliseconds (`250..1500`). |
| **`Pressed`** | `b` | Read-Only | `false` | Live physical key state (`true` while held down). |
| **`LastGesture`** | `s` | Read-Only | `"none"` | Most recent gesture emitted. |

#### Methods:
- **`Configure(a{sv} settings) -> (b ok)`**: Updates `ClickTimeoutMs` / `HoldThresholdMs` and saves to `/userdata/cfg/button.json`.
- **`GetState() -> (a{sv} state)`**: Returns all current button properties.
- **`EmitState() -> (b ok)`**: Broadcasts `StateChanged(a{sv})` and `PropertiesChanged` to all listeners.

#### Signals:
- **`Action(s gesture, u duration_ms)`**: Emitted on every physical event (`"press"`, `"release"`, `"single_click"`, `"double_click"`, `"triple_click"`, `"hold_start"`, `"hold_tick"`, `"hold_release"`).
- **`StateChanged(a{sv} state)`**: Emitted on startup, config change, and `EmitState()`.

---

### 3.4 Button Actions and Dimmer Control

`mixpad_buttond` publishes gestures; only `mixpad_dimmer_coordinator` subscribes and applies dimmer control policy. Its `ListenButton` property can disable this binding without stopping button event publication. `RampDirection` is coordinator state, not a dimmerd property.

## 4. CLI & Shell Reference (`gdbus` / `dbus-monitor`)

Because `/usr/bin/gdbus`, `/usr/bin/dbus-send`, and `/usr/bin/dbus-monitor` are built into `/rom`, any script or SSH session can inspect and control the dimmer through the coordinator:

```sh
# 1. Watch coordinator state changes, dimmer hardware faults, and button gestures
dbus-monitor --system "sender='org.mixpad.DimmerCoordinator'" \
  "sender='org.mixpad.Dimmer'" "sender='org.mixpad.Button'"

# 2. Request full coordinator state dictionary (consumer initial sync)
gdbus call --system --dest org.mixpad.DimmerCoordinator \
  --object-path /org/mixpad/DimmerCoordinator \
  --method org.freedesktop.DBus.Properties.GetAll "org.mixpad.DimmerCoordinator"

# 3. Ask the coordinator to broadcast its full state to all connected listeners
gdbus call --system --dest org.mixpad.DimmerCoordinator \
  --object-path /org/mixpad/DimmerCoordinator \
  --method org.mixpad.DimmerCoordinator.EmitState

# 4. Toggle light or set dimmer mode & brightness
gdbus call --system --dest org.mixpad.DimmerCoordinator \
  --object-path /org/mixpad/DimmerCoordinator \
  --method org.mixpad.DimmerCoordinator.Toggle

gdbus call --system --dest org.mixpad.DimmerCoordinator \
  --object-path /org/mixpad/DimmerCoordinator \
  --method org.mixpad.DimmerCoordinator.SetMode "dimmer"

gdbus call --system --dest org.mixpad.DimmerCoordinator \
  --object-path /org/mixpad/DimmerCoordinator \
  --method org.mixpad.DimmerCoordinator.SetBrightness 65

# 5. Make the light ignore the physical button (buttond keeps publishing events)
gdbus call --system --dest org.mixpad.DimmerCoordinator \
  --object-path /org/mixpad/DimmerCoordinator \
  --method org.freedesktop.DBus.Properties.Set org.mixpad.DimmerCoordinator ListenButton "<false>"
```


---

## 5. Implementation Choices

| Concern | Decision | Rationale |
| :--- | :--- | :--- |
| **Language** | **Go**, static `GOOS=linux GOARCH=arm64 CGO_ENABLED=0` binaries | Reuses the existing, hardware-validated PL7211 code, now in [`src/go/mixpad/internal/pl7211/`](../../src/go/mixpad/internal/pl7211) (framing/registers, `curves.go`, `dsp_blob.go`). No dependency on the device's glibc 2.29 or `/rom` libraries. |
| **D-Bus library** | [`github.com/godbus/dbus/v5`](https://github.com/godbus/dbus) (pure Go, includes `prop` and `introspect` helpers) | Implements the wire protocol directly against `/var/run/dbus/system_bus_socket` with no `libdbus-1` / `libgio-2.0` linkage. `prop.Properties` emits `PropertiesChanged` automatically. |
| **Code layout** | The PL7211 driver is in `src/go/mixpad/internal/pl7211/`, shared by `mixpad_dimmerd` and the existing `mixpad_dimmer` CLI | Prevents two copies of the register protocol from drifting apart. |
| **CLI control path** | `mixpad_dimmer` routes normal commands through `org.mixpad.DimmerCoordinator`; direct UART access requires explicit `--direct` | The coordinator is the shared control API; only dimmerd should own the UART (see §7). |
| **Button daemon** | Go, static, same toolchain; reads `struct input_event` (24 bytes on arm64) from `/dev/input/event3` | Replaces the shell/`evtest` approach for userland. The Tier 1 `btn_listener.sh` stays untouched. |

> [!NOTE]
> `src/daemons/mixpad_btn_daemon/` (C) is not the Layer 2 daemon specified here. It is the **30-second hold failsafe**: one small program that reads the button's input device directly (any device with `KEY_F2` that is not a touchscreen), at real-time priority (`SCHED_FIFO` 50), with its memory locked (`mlockall`) and `oom_score_adj` -1000, set by itself (`proc_limits.sh` deliberately leaves it alone). At 30 seconds it checks the key's real state (`EVIOCGKEY`, so a lost release event cannot cause a reboot), runs `sync` in a child for at most 3 seconds, then calls `reboot(2)` itself, with the sysrq trigger as a fallback. It needs no shell, `evtest`, `logger` or helper process at that moment. Options: `-d` (daemonize), `-t SECONDS`, `-n` (dry run, logs instead of rebooting). Started by `system_init.sh`; it logs to the kernel log (`dmesg | grep mixpad_btn`). If the kernel itself is hung nothing in userland can help, and the hardware watchdog resets the device instead.

---

## 6. Boot Integration & Priority Tier Placement

The dimmer hardware adapter starts in `system_init.sh` (core), not `user_services.sh`. The coordinator and button publisher are userland control components, so they start in `user_services.sh`:

| Daemon | Started By | Tier | `nice` / `oom_score_adj` | cgroup | Memory Cap | Respawn |
| :--- | :--- | :---: | :---: | :--- | :--- | :--- |
| `mixpad_dimmerd` | `/oem/system_init.sh`, after the `GPIO 104` export and before `user_services.sh` | **1** (hardware) | `-10` / `-800` | root (not throttled) | `ulimit -v 32768` | Supervisor loop, 2 s back-off |
| `mixpad_dimmer_coordinator` | `/oem/user_services.sh`, before buttond | **3** | `0` / `0` | root | Go heap limit | Supervisor loop, 2 s back-off |
| `mixpad_buttond` | `/oem/user_services.sh`, after coordinator | **3** | `0` / `0` | root | Go heap limit | Supervisor loop, 2 s back-off |
| `mixpad_energyd` | `/oem/user_services.sh` | **3** | `0` / `0` | root | Go heap limit | Started once (see note) |
| `mixpad_uid` | `/oem/user_services.sh` (Unix socket `/tmp/mixpad_ui.sock` + TCP `:9090` bridge to the Flutter UI) | **3** | `0` / `0` | root | Go heap limit | Started once (see note) |
| `mixpad_webd` | `/oem/user_services.sh` (Station mode `:80` & `:8080`) | **3** | `0` / `0` | root | Go heap limit | Re-launched by `wifi_failover.sh` on return to Station mode if missing |
| `mixpad_gui` (Flutter touch UI) | `/oem/user_services.sh` | **4** | `0` / `+200` | root (**no CPU quota**, see [`flutter_ui_performance_guidelines.md`](flutter_ui_performance_guidelines.md)) | none | Re-launched by `wifi_failover.sh` on return to Station mode if missing |
| `mixpad_btd` (Bluetooth proxy supervisor; its child `btproxy` inherits the tier, [`ha_bluetooth_proxy_design.md`](ha_bluetooth_proxy_design.md) §4.3) | `/oem/user_services.sh` | **4** | `+10` / `+400` | `/dev/cgroup/cpu/userland` | `GOMEMLIMIT` 12 MiB (btproxy 16 MiB) | `proc_limits.sh supervise`; it restarts btproxy itself |
| Future consumers (WebRTC/go2rtc, Wyoming) | `/oem/user_services.sh` | **4** | `+10` / `+400` | `/dev/cgroup/cpu/userland` | per daemon | Supervisor loop |

> [!NOTE]
> The "Supervisor loop, 2 s back-off" mechanism is implemented via `/oem/proc_limits.sh supervise <name> <command...>`. It enforces automatic restart with a 2 s back-off, tracks rapid crashes within a 60 s window, triggers an extended 60 s cooldown if a process crashes 5 times consecutively (preventing CPU/syslog thrashing), and traps `SIGTERM`/`SIGINT` for clean termination via `/oem/proc_limits.sh stop <name>`.

```mermaid
sequenceDiagram
    participant S30 as S30dbus
    participant S98 as S98_lunch_init
    participant SYS as system_init.sh
    participant DIM as mixpad_dimmerd
    participant USR as user_services.sh
    participant COORD as mixpad_dimmer_coordinator
    participant BTN as mixpad_buttond
    S30->>S30: dbus-daemon --system (reads system.d/org.mixpad.conf)
    S98->>SYS: start
    SYS->>SYS: proc_limits, export GPIO 104, btn_listener.sh, wifi_failover.sh
    SYS->>DIM: spawn (Tier 1)
    DIM->>DIM: adopt or init PL7211, apply PowerOnBehavior
    DIM-->>S30: RequestName org.mixpad.Dimmer + StateChanged(full)
    SYS->>USR: start
    USR->>COORD: spawn before buttond (Tier 3)
    COORD->>S30: RequestName org.mixpad.DimmerCoordinator
    COORD->>DIM: query current owner + GetAll (initial sync)
    USR->>BTN: spawn (Tier 3)
    BTN-->>S30: RequestName org.mixpad.Button + StateChanged(full)
    BTN->>COORD: Action(gesture, duration_ms)
    COORD->>DIM: Toggle / SetBrightness / StepBrightness
```

> [!IMPORTANT]
> `PowerOnBehavior` runs inside `mixpad_dimmerd`, about 15–25 s after AC power-up (when `S98` runs). Until then the PL7211 is in its post-reset state (output disabled, light off). An earlier start, such as a dedicated `S45` init script, can be considered later if this delay is noticeable.

---

## 7. Concurrency, Persistence & Flash-Wear Rules

### 7.1 Single UART owner
- `mixpad_dimmerd` takes an exclusive lock on `/var/run/mixpad_dimmerd.lock` (`flock`) and opens `/dev/ttyS5` with `TIOCEXCL`.
- All register traffic is serialized through **one goroutine** (a command queue). D-Bus method handlers enqueue requests and wait for the result, so telemetry polls never interleave with a brightness write mid-frame.
- `TurnOn`/`SetBrightness` commands preempt the 2 s telemetry poll (the poll yields between register reads).

### 7.2 Fades and hold-ramping
- Fades are generated in the daemon as interpolated steps written every 20 ms (`0x3803=0x58 → 0x3825 → 0x3803=0xD8`), cancelled and restarted from the *current* step when a new target arrives.
- `StepBrightness()` uses a fixed fade of `min(FadeMs, 100)` ms so that 120 ms hold ticks produce a continuous ramp instead of queued fades.

### 7.3 Signal-handler cost: never do a D-Bus round-trip per `StateChanged`
`StateChanged` and `PropertiesChanged` are high-rate signals: one `SetBrightness` produces several of them (dimmerd emits, the coordinator mirrors and re-emits, energyd follows the power change), and a slider drag sends `SetBrightness` four times a second. Whatever a consumer does in its signal handler is therefore multiplied.

- **Measured failure (fixed 2026-11-09)**: `mixpad_webd` looked for a `Name` key in every coordinator `StateChanged`, did not find it (the signal never carries it), and fell back to fetching all six config namespaces from `mixpad_configd`. During a drag `mixpad_configd` woke about 575 times a second, and `mixpad_webd` + `dbus-daemon` + `mixpad_configd` together burned about 28% of a core, directly competing with the UI's frame rate. Caching the name (invalidated on `NamespaceChanged`) brought the three down to about 8%.
- **Rule**: a signal handler must work from the signal's own payload plus cached state. Fetch configuration once at startup and refresh it only on `NamespaceChanged` / `NameOwnerChanged`. If a handler needs data the signal does not carry, add it to the emitter or cache it — do not call back.
- **How to spot it**: run `mixpad_dbus_stats` during a drag and look for method calls (`GetNamespace`, `GetAll`) whose rate tracks the signal rate; or compare `top` at idle (all daemons near 1%) against a drag.
- The remaining ~8% during a drag is the legitimate fan-out (full-state `a{sv}` dictionaries re-broadcast by two daemons plus the web event stream). If it ever matters, the next step is coalescing `StateChanged` in `busutil` to at most one emission per ~50 ms.

### 7.4 Persistence (`/userdata/cfg/dimmer.json`, `/userdata/cfg/dimmer_coordinator.json`, `/userdata/cfg/button.json`)
- Format: versioned JSON documents with `format`, `schema_version`, `owner`, `namespace`, and string-valued `data` fields.
- Writes are atomic: write `*.json.tmp` → `fsync` → `rename()`; a valid prior document is retained as `*.json.bak`.
- **Configuration** properties (`Mode`, `Curve`, ranges, `FadeMs`, `PowerOnBehavior`, `DefaultOnBrightness`, button settings) are written immediately on change.
- **Runtime state** (`State`, `Brightness`, needed for `PowerOnBehavior = "restore"`) is written with a **5 s debounce** and only when the value differs from what is on flash. A hold-ramp produces one write, not one per tick.

---

## 8. Failure Modes & Interactions

| Scenario | Behavior |
| :--- | :--- |
| `mixpad_dimmerd` crashes or restarts | Light output is preserved: the PL7211 keeps its last latched step and output enable. On restart the daemon **adopts** the running chip (no `GPIO 104` pulse) when `0x3802 == 0x80` and `0x2FFC` matches, then broadcasts `StateChanged`. Consumers see `NameOwnerChanged` and re-sync. |
| Warm SoC reboot while light is ON | [`services/system_init.sh`](../../services/system_init.sh#L35-L40) exports `GPIO 104` with atomic `echo high > /sys/class/gpio/gpio104/direction` instead of `out` followed by `1` (which briefly drove reset LOW on export). The PL7211 keeps its RAM microcode and output level undisturbed during boot until `mixpad_dimmerd` adopts it. |
| PL7211 brownout (MCU reset, SoC still up) | Detected by the 2 s poll (`0x3802 != 0x80`) → DSP re-upload → last state restored → `HardwareFault`/`StateChanged` emitted. |
| UART stops responding (3 consecutive poll timeouts) | `DspRunning = false`, `AlarmStatus = "comm_lost"`, then automatic `ResetChip()` with exponential back-off (2 s → 60 s max). |
| `dbus-daemon` restarts | All three daemons reconnect with back-off and re-claim their names; the coordinator re-subscribes, checks name owners, and fetches dimmer state. |
| `mixpad_buttond` down | No userland button actions. Layer 1 failsafes (7-press AP, 30 s reboot) are unaffected. |
| `mixpad_dimmer_coordinator` down | buttond continues publishing. The coordinator resubscribes and refreshes source availability after it restarts. |
| `mixpad_dimmerd` down | Coordinator exposes `DimmerAvailable=false` and retains cached state as unsynchronized; commands return a D-Bus error until dimmerd returns. |
| User performs the **7-press recovery** | If the gap between presses is longer than `ClickTimeoutMs` (300 ms), Layer 2 sees individual `single_click`s and toggles the light several times before Layer 1 enters AP mode. Presses closer together are grouped as a count ≥ 4 and ignored. This is accepted behavior; increasing `ClickTimeoutMs` reduces it. |
| User performs the **30 s reboot hold** | Layer 2 stops emitting `hold_tick` after 10 s, then idles until Layer 1 reboots the device. |
| Malformed method arguments (e.g. `SetBrightness(500)`) | D-Bus error `org.mixpad.Error.InvalidArgument`. The hardware is never touched with out-of-range values. |

---

## 9. Deployment Steps (D-Bus Policy via OverlayFS)

The stock symlink `/etc/dbus-1/system.d/com.orvibo.mixpadc.conf → /oem/config/com.orvibo.mixpadc.conf` now dangles (Option B cleanup). Following the OverlayFS rule (always write through the merged path):

```sh
mount -o remount,rw /overlay
rm -f /etc/dbus-1/system.d/com.orvibo.mixpadc.conf      # creates an overlay whiteout
cp org.mixpad.conf /etc/dbus-1/system.d/org.mixpad.conf # repo: services/dbus/org.mixpad.conf
sync && mount -o remount,ro /overlay

# Reload the policy without restarting the bus
dbus-send --system --type=method_call --dest=org.freedesktop.DBus \
  / org.freedesktop.DBus.ReloadConfig
```

> [!WARNING]
> `own_prefix` requires dbus ≥ 1.10. Check with `dbus-daemon --version` on the device before deploying. If the version is older, add an explicit `<allow own="org.mixpad.DimmerCoordinator"/>` (along with the existing service names).

Copy `services/dbus/org.mixpad.conf` through the merged `/etc/dbus-1/system.d/org.mixpad.conf` path while `/overlay` is writable, then call `org.freedesktop.DBus.ReloadConfig`. The policy must allow root daemons to own the coordinator name, coordinator calls to dimmerd and button-signal reception, and default-context consumers to call/listen to the coordinator. Verify with a coordinator `GetAll` and `Toggle`/`SetBrightness` call before testing the physical button. Copy the three Go binaries to `/oem` and follow the existing `/oem` read-only remount discipline. See §6 of [`provisioning_and_hardening.md`](provisioning_and_hardening.md).

---

## 10. Introspection XML (Interface Contract)

This XML is the canonical contract. Daemons serve it from `org.freedesktop.DBus.Introspectable.Introspect`, and consumers (MQTT bridge, GUI) should be written against it.

```xml
<node name="/org/mixpad/Dimmer">
  <interface name="org.mixpad.Dimmer">
    <property name="Mode"                type="s" access="readwrite"/>
    <property name="State"               type="b" access="readwrite"/>
    <property name="Brightness"          type="u" access="readwrite"/>
    <property name="MinBrightnessStep"   type="u" access="readwrite"/>
    <property name="MaxBrightnessStep"   type="u" access="readwrite"/>
    <property name="Curve"               type="s" access="readwrite"/>
    <property name="FadeOnMs"            type="u" access="readwrite"/>
    <property name="FadeOutMs"           type="u" access="readwrite"/>
    <property name="FadeMs"              type="u" access="readwrite"/>
    <property name="PowerOnBehavior"     type="s" access="readwrite"/>
    <property name="DefaultOnBrightness" type="u" access="readwrite"/>
    <property name="RawConductionStep"   type="u" access="read"/>
    <property name="RelayClosed"         type="b" access="read"/>
    <property name="DspRunning"          type="b" access="read"/>
    <property name="DspVersion"          type="s" access="read"/>
    <property name="VoltageRms"          type="d" access="read"/>
    <property name="PowerWatts"          type="d" access="read"/>
    <property name="AlarmRaw"            type="u" access="read"/>
    <property name="AlarmStatus"         type="s" access="read"/>
    <method name="TurnOn"><arg name="ok" type="b" direction="out"/></method>
    <method name="TurnOff"><arg name="ok" type="b" direction="out"/></method>
    <method name="Toggle"><arg name="new_state" type="b" direction="out"/></method>
    <method name="SetBrightness">
      <arg name="brightness" type="u" direction="in"/><arg name="ok" type="b" direction="out"/>
    </method>
    <method name="StepBrightness">
      <arg name="delta_percent" type="i" direction="in"/><arg name="new_brightness" type="u" direction="out"/>
    </method>
    <method name="SetMode">
      <arg name="mode" type="s" direction="in"/><arg name="ok" type="b" direction="out"/>
    </method>
    <method name="SetRange">
      <arg name="min_step" type="u" direction="in"/><arg name="max_step" type="u" direction="in"/>
      <arg name="ok" type="b" direction="out"/>
    </method>
    <method name="SetCurve">
      <arg name="curve" type="s" direction="in"/><arg name="ok" type="b" direction="out"/>
    </method>
    <method name="Configure">
      <arg name="settings" type="a{sv}" direction="in"/><arg name="ok" type="b" direction="out"/>
    </method>
    <method name="GetState"><arg name="state" type="a{sv}" direction="out"/></method>
    <method name="EmitState"><arg name="ok" type="b" direction="out"/></method>
    <method name="ResetChip"><arg name="ok" type="b" direction="out"/></method>
    <signal name="StateChanged"><arg name="state" type="a{sv}"/></signal>
    <signal name="HardwareFault"><arg name="alarm_raw" type="u"/><arg name="alarm_status" type="s"/></signal>
  </interface>
</node>

<node name="/org/mixpad/DimmerCoordinator">
  <interface name="org.mixpad.DimmerCoordinator">
    <property name="Mode"                type="s" access="readwrite"/>
    <property name="State"               type="b" access="readwrite"/>
    <property name="Brightness"          type="u" access="readwrite"/>
    <property name="MinBrightnessStep"   type="u" access="readwrite"/>
    <property name="MaxBrightnessStep"   type="u" access="readwrite"/>
    <property name="Curve"               type="s" access="readwrite"/>
    <property name="FadeOnMs"            type="u" access="readwrite"/>
    <property name="FadeOutMs"           type="u" access="readwrite"/>
    <property name="FadeMs"              type="u" access="readwrite"/>
    <property name="PowerOnBehavior"     type="s" access="readwrite"/>
    <property name="DefaultOnBrightness" type="u" access="readwrite"/>
    <property name="ListenButton"        type="b" access="readwrite"/>
    <property name="RampDirection"       type="s" access="read"/>
    <property name="RawConductionStep"   type="u" access="read"/>
    <property name="RelayClosed"         type="b" access="read"/>
    <property name="DspRunning"          type="b" access="read"/>
    <property name="DspVersion"          type="s" access="read"/>
    <property name="VoltageRms"          type="d" access="read"/>
    <property name="PowerWatts"          type="d" access="read"/>
    <property name="AlarmRaw"            type="u" access="read"/>
    <property name="AlarmStatus"         type="s" access="read"/>
    <property name="DimmerAvailable"     type="b" access="read"/>
    <property name="ButtonAvailable"     type="b" access="read"/>
    <property name="OutputSynchronized"  type="b" access="read"/>
    <method name="TurnOn"><arg name="ok" type="b" direction="out"/></method>
    <method name="TurnOff"><arg name="ok" type="b" direction="out"/></method>
    <method name="Toggle"><arg name="new_state" type="b" direction="out"/></method>
    <method name="SetBrightness"><arg name="brightness" type="u" direction="in"/><arg name="ok" type="b" direction="out"/></method>
    <method name="StepBrightness"><arg name="delta_percent" type="i" direction="in"/><arg name="new_brightness" type="u" direction="out"/></method>
    <method name="SetMode"><arg name="mode" type="s" direction="in"/><arg name="ok" type="b" direction="out"/></method>
    <method name="SetRange"><arg name="min_step" type="u" direction="in"/><arg name="max_step" type="u" direction="in"/><arg name="ok" type="b" direction="out"/></method>
    <method name="SetCurve"><arg name="curve" type="s" direction="in"/><arg name="ok" type="b" direction="out"/></method>
    <method name="Configure"><arg name="settings" type="a{sv}" direction="in"/><arg name="ok" type="b" direction="out"/></method>
    <method name="GetState"><arg name="state" type="a{sv}" direction="out"/></method>
    <method name="EmitState"><arg name="ok" type="b" direction="out"/></method>
    <method name="ResetChip"><arg name="ok" type="b" direction="out"/></method>
    <signal name="StateChanged"><arg name="state" type="a{sv}"/></signal>
  </interface>
</node>

<node name="/org/mixpad/Config">
  <interface name="org.mixpad.Config">
    <property name="Namespaces" type="s" access="read"/>
    <method name="GetNamespace">
      <arg name="namespace" type="s" direction="in"/>
      <arg name="values" type="a{ss}" direction="out"/>
    </method>
    <method name="GetAllNamespaces">
      <arg name="all" type="a{sa{ss}}" direction="out"/>
    </method>
    <method name="Set">
      <arg name="namespace" type="s" direction="in"/>
      <arg name="values" type="a{ss}" direction="in"/>
      <arg name="ok" type="b" direction="out"/>
    </method>
    <method name="ResetNamespace">
      <arg name="namespace" type="s" direction="in"/>
      <arg name="ok" type="b" direction="out"/>
    </method>
    <method name="EmitState"><arg name="ok" type="b" direction="out"/></method>
    <method name="Flush"><arg name="ok" type="b" direction="out"/></method>
    <method name="WakeDisplay"><arg name="ok" type="b" direction="out"/></method>
    <method name="GetDisplayPowerState">
      <arg name="asleep" type="b" direction="out"/>
      <arg name="brightness_pct" type="u" direction="out"/>
      <arg name="night_active" type="b" direction="out"/>
    </method>
    <method name="ReapplyDisplay">
      <arg name="asleep" type="b" direction="out"/>
      <arg name="brightness_pct" type="u" direction="out"/>
      <arg name="night_active" type="b" direction="out"/>
    </method>
    <signal name="NamespaceChanged">
      <arg name="namespace" type="s"/>
      <arg name="values" type="a{ss}"/>
    </signal>
    <signal name="DisplayPowerChanged">
      <arg name="asleep" type="b"/>
      <arg name="brightness_pct" type="u"/>
      <arg name="night_active" type="b"/>
    </signal>
    <signal name="StateChanged"><arg name="state" type="a{sv}"/></signal>
  </interface>
</node>

<node name="/org/mixpad/Button">
  <interface name="org.mixpad.Button">
    <property name="ClickTimeoutMs"        type="u" access="readwrite"/>
    <property name="HoldThresholdMs"       type="u" access="readwrite"/>
    <property name="Pressed"               type="b" access="read"/>
    <property name="LastGesture"           type="s" access="read"/>
    <method name="Configure">
      <arg name="settings" type="a{sv}" direction="in"/><arg name="ok" type="b" direction="out"/>
    </method>
    <method name="GetState"><arg name="state" type="a{sv}" direction="out"/></method>
    <method name="EmitState"><arg name="ok" type="b" direction="out"/></method>
    <signal name="Action"><arg name="gesture" type="s"/><arg name="duration_ms" type="u"/></signal>
    <signal name="StateChanged"><arg name="state" type="a{sv}"/></signal>
  </interface>
</node>
```

Error names: `org.mixpad.Error.InvalidArgument`, `org.mixpad.Error.HardwareUnavailable`, `org.mixpad.Error.Busy` (DSP upload in progress).

---

## 11. Central Configuration, Night Mode & Syslog Management (`mixpad_configd`)

`mixpad_configd` (`org.mixpad.Config` at `/org/mixpad/Config`) manages versioned JSON namespace files in `/userdata/cfg/` (`dimmer.json`, `dimmer_coordinator.json`, `button.json`, `display.json`, `system.json`, `network.json`, `homeassistant.json`, `ha_link.json`, `mqtt.json`, `syslog.json`). Each document records `format`, `schema_version`, `owner`, and `namespace`; writes use atomic replacement, `.json.bak` copy-on-write rotation, parent-directory `fsync()`, and backup recovery. Go persistence paths take an exclusive `flock()` on the stable sidecar `<file>.lock` with a 500 ms acquisition limit; the kernel releases locks when processes exit. The same sidecar protocol protects Wi-Fi credential writes and the energy store. Wi-Fi provisioning requests network updates through configd while it is available and otherwise uses the network lock for atomic fallback writes. Read-only consumers rely on atomic replacement and read a single snapshot; the Flutter UI reads `/userdata/cfg/dimmer.json`, `ui.json`, and `display.json` synchronously in `initState()` before the first frame (falling back to defaults if a file is missing or invalid) so the initial frame matches the saved mode and layout without flashing.

### `homeassistant` Namespace

How often, and on what change, the Home Assistant integration reports each sensor. For each of `power`, `voltage`, `current`, `energy` (both energy sensors), `illuminance`, `wifi_signal` and `soc_temperature` there are three keys: `<sensor>_min_sec` (`0..3600`, 0 is no limit) and `<sensor>_max_sec` (`5..3600`), the least and the most seconds between two reports, with the minimum not above the maximum (a write that would break that is refused as a whole, so the web console sends both ends together); and `<sensor>_delta` (a number from 0, in the sensor's own unit), the minimum change reported at once. For power, voltage, current and illuminance the integration also uses a built-in share of the value (1%, 0.5%, 2%, 10%) when that is larger than the delta, so the threshold grows with the load; that share is not a setting. Defaults (min/max s, delta): power `10/30`, `0.02 W`; voltage `10/30`, `0.2 V`; current `10/30`, `0.005 A`; energy `10/60`, `0.001 kWh`; illuminance `5/30`, `1 lx`; Wi-Fi signal `30/300`, `3 dB`; processor temperature `10/60`, `1 degree`. Edited under the Home Assistant pill of the web console and read live by the integration; nothing on the device itself reads them. The rule they feed is in [`web_api_and_ha_integration.md`](web_api_and_ha_integration.md).

### `ha_link` Namespace

Which Home Assistant instance the device is associated with: `instance_id` (empty means none, otherwise 1..64 letters, digits, dots, hyphens and underscores; Home Assistant's installation id) and `instance_name` (at most 64 printable characters, and only with an id). Written over the WebSocket by the integration (`ha.associate`) or cleared by `POST /api/ha/dissociate`, never typed by the user. Kept in its own file (`/userdata/cfg/ha_link.json`) and not in `homeassistant`, so that "Reset Home Assistant Defaults" in the web console, which resets the update intervals, cannot drop the association. Nothing on the device acts on it except the web console's pill and the `ha.*` commands of `mixpad_webd`.

### `display` & `system` Namespaces (Night Mode & Clock)
- **`display.json`** (scheduled Night Mode evaluated every 500 ms against `system.timezone` local time in [`system.go`](../../src/go/mixpad/internal/configd/system.go)):
  - `brightness` (`"80"`, `0..100`), `auto_brightness` (`"true"`), `night_mode_enabled` (`"false"`), `night_start` (`"22:00"`), `night_end` (`"07:00"`).
  - `night_brightness` (`"20"`, `1..100`): LCD brightness percentage used continuously during the night window when `night_screen_off` is `"false"`, or used on wake when `night_screen_off` is `"true"`.
  - `night_screen_off` (`"false"` default): when `"true"`, turns the LCD completely dark (`brightness=0`, `bl_power=4`, `asleep=true`) after idle timeout during night hours; when `"false"`, stays lit at `night_brightness`.
  - `night_sleep_timeout_sec` (`"10"` default, `1..3600`): seconds of inactivity before a woken night screen goes dark again. Touch events on `/dev/input/event1` (`BTN_TOUCH` / `EV_ABS`) wake the display and extend the timer during drags/interaction (`TouchDisplayActivity`).
  - `night_wake_on_button` (`"true"` default): controls whether `org.mixpad.Button.Action` wakes the darkened night screen. When `"false"`, pressing the physical button still toggles/dims the light without waking the screen.
  - `button_popup_enabled` (`"true"` default) and `button_popup_timeout_sec` (`"10"` default, `1..300`): the brightness slider the LCD shows on a press of the physical button. `mixpad_uid` passes every `org.mixpad.Button.Action` gesture to the touch UI (`button_activity`) while the button controls the light (`coordinator.listen_button`) and the light is in `dimmer` mode; otherwise nothing is sent, and the web console greys both settings out. The slider closes that many seconds after the last gesture or touch. These keys are here, and not in `button` or `coordinator`, because `mixpad_buttond` and `mixpad_dimmer_coordinator` also write those files, with only the keys they know. The slider does not light a dark night screen by itself: `night_wake_on_button` decides that.
  - Emits `DisplayPowerChanged(asleep, brightness_pct, night_active)`, consumed by `mixpad_uid` (which pushes `{"cmd":"display_state",...}` to Flutter so the UI paints `#000000` and absorbs the first wake tap via `wake_display`).
  - The backlight is written only when configd's own level changes, so anything else that changes the hardware is not undone by the normal 500 ms evaluation. `ReapplyDisplay` writes the effective level unconditionally and returns the state like `GetDisplayPowerState`; `mixpad_uid` calls it whenever a UI connects (falling back to `GetDisplayPowerState` on an older configd). This matters after an update: `mixpad_recovery_lcd` turns the backlight up (brightness 192, unblanked) to show its progress and leaves it up when it exits, while configd still held "asleep, 0%", so the UI drew its black veil over a lit screen until the next change of state (found 2026-11-16, a `ui` package installed from the web console during night mode).
- **`system.json`**:
  - `timezone` (IANA zone from `/usr/share/zoneinfo`, applied to `/etc/localtime` with brief `/overlay` rw/ro remount when needed), `ntp_enabled` (`"true"`), `ntp_servers` (default BusyBox/ntpd pool string). `device_name` (free text, at most 64 characters, empty by default): what the user calls the device in the System & Time tab. When it is empty the device names itself `OpenMixPad-` and the last three bytes of its Wi-Fi MAC (`OpenMixPad-123456`). Home Assistant builds its device name and entity ids from it, **and it is the sole owner of the device's hostname**: the hostname is the device name made into an RFC 1123 label (accents lose their accent, any other run of characters becomes one hyphen, at most 63 characters; `OpenMixPad-123456` is already one), applied with `sethostname(2)` by `mixpad_configd` whenever the name changes. BusyBox's `syslogd` writes the system hostname as the host of every line and has no option for another name, so syslog carries it too (`syslogd` is restarted when the name changes). A `hostname` left in an existing `network.json` or `syslog.json` is ignored when the file is read. It is not the light's name (`dimmer.name`), which is what the touch screen shows. `recovery_ssid` (at most 32 printable ASCII characters, empty by default) is the name of the recovery hotspot, and `improv_name` (likewise, at most 29) that of the Bluetooth setup; see [`wifi_recovery_and_provisioning.md`](wifi_recovery_and_provisioning.md).

### `syslog` and `network` System Namespaces
- **`network.json`**:
  - There is no `hostname` here any more: it comes from `system.device_name` (above). A `hostname` left in an existing `network.json` is ignored when the file is read and is gone the next time it is written.
  - `ssid`, `dhcp`, `ip`, `netmask`, `gateway`, `dns`: Network configuration parameters.
- **`syslog.json`**:
  - `enabled`: `"true"` or `"false"` (default `"false"`). When enabled with a valid `server`, BusyBox `syslogd` forwards logs via `-L -R <server>:<port>`.
  - `server`: Remote `rsyslog` / Alloy IP or hostname.
  - `port`: Remote UDP syslog port (`1..65535`, default `"514"`).
  - `max_severity`: Maximum RFC5424 severity logged and forwarded (`emerg`, `alert`, `crit`, `err`, `warning`, `notice`, `info`, `debug` / `verbose`; default `"info"`). Enforced both inside the Go daemons (`logx.SetMaxSeverity`) and via `syslogd -l <1..8>`.
  - `local_size_kb`: Local `/var/log/messages` max size in KB (`64..16384`, default `"5120"`).
  - `local_rotate`: Number of rotated local files (`0..9`, default `"2"`).

All MixPad services emit syslog records under facility `daemon` (`LOG_DAEMON`) with distinct `app-name` tags (`mixpad_configd`, `mixpad_dimmerd`, `mixpad_dimmer_coordinator`, `mixpad_buttond`, `mixpad_drm_view`, `mixpad_portal`, `mixpad_ble_improv`, `mixpad_wifi_failover`, `mixpad_power_key`, `mixpad_system_init`, `mixpad_user_services`).

### Boot-Order Behavior (`S01logging` vs. `S21mountall.sh` OverlayFS & `S98_lunch_init`)

*How our `S01logging` differs from stock, and why only provisioning installs it: [`provisioning_and_hardening.md`](provisioning_and_hardening.md) section 7.1.*
> [!IMPORTANT]
> **Why `mixpad_configd` Explicitly Restarts `/etc/init.d/S01logging` at `S98`**:
> 1. **At `S01` (`rcS` $\rightarrow$ `/etc/init.d/S01logging start`)**: Neither `/overlay`, `/userdata`, nor `/oem` is mounted yet (`S21mountall.sh` mounts them later at step `S21`). Therefore, `S01` executes the **stock** SquashFS `/rom/etc/init.d/S01logging`, which has an unquoted `SYSLOGD_ARGS=-n -s 5120 -b 2` bug on line 6. Because `-n` is dropped by that bug, the early `syslogd` forks into the background with default arguments and leaves a stale parent PID in `/var/run/syslogd.pid`.
> 2. **At `S21` (`/etc/init.d/S21mountall.sh`)**: Mounts `/userdata`, `/oem`, and pivots `/` onto `overlayfs` (`/overlay/upper` on top of `/`). From `S21` onward, `/etc/init.d/S01logging` resolves to our overlaid [`services/S01logging`](../../services/S01logging).
> 3. **At `S98` (`S98_lunch_init` $\rightarrow$ `/oem/system_init.sh` $\rightarrow$ `mixpad_configd`)**: `mixpad_configd` starts before all other MixPad daemons, loads `/userdata/cfg/system.json` (the device name), `/userdata/cfg/network.json` and `/userdata/cfg/syslog.json`, sets the kernel hostname (`sethostname(2)`) from the device name, writes `/tmp/hostname` and `/tmp/syslogd.env`, and invokes **`/etc/init.d/S01logging restart`**. Because `overlayfs` has been active since `S21`, this executes our overlaid `S01logging`, which runs `killall syslogd klogd` to clean up the early `S01` daemonized `syslogd` and relaunches `syslogd` in foreground-supervised mode (`-n`) with the configured hostname, `-l <max_severity>`, and optional `-L -R <server>:<port>` without needing to remount `/overlay` read-write at runtime.

### Runtime Configuration Examples via D-Bus
```bash
# Name the device (persisted to /userdata/cfg/system.json); the hostname follows (here: Office-lamp)
gdbus call --system --dest org.mixpad.Config \
  --object-path /org/mixpad/Config \
  --method org.mixpad.Config.Set \
  system "{'device_name': 'Office lamp'}"

# Enable remote rsyslog forwarding and set max severity (persisted to /userdata/cfg/syslog.json)
gdbus call --system --dest org.mixpad.Config \
  --object-path /org/mixpad/Config \
  --method org.mixpad.Config.Set \
  syslog "{'enabled': 'true', 'server': '192.168.1.10', 'port': '514', 'max_severity': 'info'}"
```

---

## 12. Implementation & Verification Roadmap

| Step | Deliverable | Verification on Device |
| :---: | :--- | :--- |
| 1 | `services/dbus/org.mixpad.conf` deployed via `/overlay`, dangling Orvibo symlink whited out | `ls -la /etc/dbus-1/system.d/` shows no dangling link; `ReloadConfig` returns without error; `dbus-daemon --version` checked |
| 2 | `src/go/pl7211/` shared package extracted from `mixpad_dimmer`; CLI still works with `--direct` | `mixpad_dimmer --direct verify-dsp` reports `2024-03-05 / 0x2A` |
| 3 | `mixpad_dimmerd` with properties, methods, signals, persistence | `gdbus introspect`, `GetAll`, `Toggle`/`SetBrightness` visibly drive the load; `dbus-monitor` shows `PropertiesChanged` |
| 4 | Self-healing: adopt on restart, brownout re-upload | `kill` the daemon → light stays at its level; `ResetChip` → recovers and restores previous step |
| 5 | `mixpad_buttond` gesture publisher + coordinator gesture policy and status API | Integration test verifies click/hold actions, coordinator status, and `ListenButton=false` while buttond continues publishing |
| 6 | Boot wiring for all three daemons and system D-Bus policy deployment via OverlayFS | Reboot → all three names owned; coordinator reports source availability; Layer 1 7-press and 30 s hold still work |
| 7 | `mixpad_webd` Web Console, WebSocket (`/api/ws`), REST/Sensors API (`/api/sensors`, `/api/dimmer`, `/api/display`, `/api/config`), and Prometheus `/metrics` | `http://192.168.1.231/` and `/api/ws` verified live; see [`web_api_and_ha_integration.md`](web_api_and_ha_integration.md) |
| 8 | Documentation sync: `provisioning_and_hardening.md` §6/§7, `web_api_and_ha_integration.md`, `skills/mixpad-os/SKILL.md`, `README.md` | Manual review |

### Open Questions
1. **Default `Mode`**: `"switch"` is the safe default for unknown loads. Should a freshly provisioned device default to `"dimmer"` instead?
2. **Telemetry precision**: answered. Both registers are fixed point with 24 fractional bits and the fraction is real, so `VoltageRms` and `PowerWatts` are `d` (volts to 10 mV, watts to the milliwatt). The estimated current in the web API is power divided by voltage, so it follows. See `docs/reverse_engineering/dimmer_subsystem.md` (register table) for the measurements.
3. **Boot latency**: is the ~15–25 s gap before `PowerOnBehavior` acceptable, or should `mixpad_dimmerd` move to an early `S45` init script?
