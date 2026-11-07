# Distributed D-Bus Architecture, Dimmer Coordinator & Hardware Daemons

This document specifies the distributed Inter-Process Communication (IPC) architecture for the Orvibo MixPad D1 userland stack. **`mixpad_dimmer_coordinator`** is the shared control entry point: it interprets button gestures, forwards client commands to `mixpad_dimmerd`, and republishes dimmer status. **`mixpad_buttond`** reports physical button gestures only. In this initial implementation, `mixpad_dimmerd` still owns dimmer configuration and logical state; extracting that state into the coordinator is a subsequent migration step.

---

## 1. Distributed System Architecture & D-Bus Synchronization Model

### 1.1 Architectural Goals
The MixPad D1 software stack is designed as a **distributed, loosely coupled multi-daemon system** where each daemon has a single responsibility, owns its hardware or domain state, and reports all state changes on a shared system bus:
- **Hardware Daemons**: `mixpad_dimmerd` (PL7211 protocol, output application, dimmer state/configuration, and telemetry), `mixpad_buttond` (physical button gesture classifier), `mixpad_drm_view` (screen orchestrator), sensor/audio daemons.
- **Control Coordinator**: `mixpad_dimmer_coordinator` is the single client-facing dimmer API, owns button policy and its `ListenButton` setting, forwards control/configuration methods to dimmerd, and aggregates dimmer status for consumers.
- **Consumer & Bridge Daemons**: MQTT / Home Assistant bridge, local HTTP/WebSocket API server, on-screen GUI application, and CLI administration tools. Normal dimmer control uses the coordinator API; direct hardware access is reserved for explicit maintenance/bring-up.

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
        COORD["mixpad_dimmer_coordinator\n(org.mixpad.DimmerCoordinator)"]
        DIMMERD["mixpad_dimmerd\n(org.mixpad.Dimmer)"]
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

    DIMMERD <-->|"Dimmer methods + hardware status"| BUS
    COORD <-->|"Client API + replicated status"| BUS
    BUTTOND -->|"Action(gesture, duration_ms)"| BUS
    BUS <--> MQTT
    BUS <--> GUI
    BUS <--> HTTP
    BUS <--> CLI
```

---

### 1.2 Stateless Broker + Full State Synchronization Protocol
Although `dbus-daemon` itself does not store daemon state, the services implement a deterministic synchronization protocol using standard `org.freedesktop.DBus.Properties` plus `GetState()`/`EmitState()` methods:

1. **Consumer Startup / Restart Sync (Pull or Broadcast-Request)**:
   - A control client (e.g., the MQTT bridge or GUI) calls **`org.mixpad.DimmerCoordinator.GetState()`** or `Properties.GetAll` for a snapshot of dimmer state and hardware status.
   - The coordinator calls **`org.mixpad.Dimmer.GetState()`** after startup or a dimmer-daemon restart, then republishes the state. Control methods are forwarded to dimmerd.
2. **Producer Startup / Restart Sync (Automatic Announce)**:
   - On startup, `mixpad_dimmerd` loads configuration, initializes/adopts the chip, applies power-on behavior, and publishes state. The coordinator connects, snapshots dimmer state, and announces the mirrored status.
   - `mixpad_buttond` publishes its button state on startup. The coordinator watches `NameOwnerChanged` for dimmerd/buttond and resynchronizes state as needed.
3. **Live Delta & Telemetry Sync (`1-to-N` Fan-Out)**:
   - `mixpad_dimmerd` emits dimmer state and telemetry changes; the coordinator mirrors these for consumers. Each service emits:
     - Standard **`org.freedesktop.DBus.Properties.PropertiesChanged(s interface, a{sv} changed_properties, as invalidated)`**
     - **`org.mixpad.<Service>.StateChanged(a{sv} full_state)`**
   - Hardware telemetry is forwarded into coordinator state so clients can use one subscription.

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
    <allow send_destination="org.mixpad.Dimmer"/>
    <allow send_destination="org.mixpad.DimmerCoordinator"/>
    <allow send_destination="org.mixpad.Button"/>
    <allow send_interface="org.mixpad.Dimmer"/>
    <allow send_interface="org.mixpad.DimmerCoordinator"/>
    <allow send_interface="org.mixpad.Button"/>
    <allow send_interface="org.freedesktop.DBus.Properties"/>
    <allow send_interface="org.freedesktop.DBus.Introspectable"/>
    <allow receive_sender="org.mixpad.Dimmer"/>
    <allow receive_sender="org.mixpad.Button"/>
  </policy>
  <policy context="default">
    <allow send_destination="org.mixpad.Dimmer"/>
    <allow send_destination="org.mixpad.DimmerCoordinator"/>
    <allow send_destination="org.mixpad.Button"/>
    <allow receive_sender="org.mixpad.Dimmer"/>
    <allow receive_sender="org.mixpad.DimmerCoordinator"/>
    <allow receive_sender="org.mixpad.Button"/>
  </policy>
</busconfig>
```

---

## 2. Dimmer Daemon Specification (`mixpad_dimmerd`)

### 2.1 Overview & Hardware Responsibilities
- **Binary Path**: `/oem/mixpad_dimmerd` (or `/userdata/mixpad_dimmerd`)
- **Persistent configuration and logical state**: `/userdata/cfg/dimmer.conf` (current implementation; extraction to the coordinator remains future work).
- **D-Bus Bus Name**: `org.mixpad.Dimmer`
- **D-Bus Object Path**: `/org/mixpad/Dimmer`
- **D-Bus Interface**: `org.mixpad.Dimmer`
- **Responsibility**: own UART/GPIO access, PL7211 lifecycle and telemetry, and currently the dimmer's logical state/configuration and high-level D-Bus methods. Button policy is handled by the coordinator, not dimmerd.
- **Hardware Interface**:
  - **UART Port**: `/dev/ttyS5` (`115200` baud, `8N1` raw termios — matches `src/go/mixpad_dimmer/main.go`)
  - **Hardware Reset Pin**: `GPIO 104` (`/sys/class/gpio/gpio104/value`, active-low reset pulse)
  - **Embedded DSP Firmware**: 2048-byte Prolific PL7211 microcode image (`2024-03-05`, checkflag `0x2A`) uploaded to SRAM `0x2800–0x2FFF` in 16-byte DMA bursts (`0x3805 = 0x10`).

### 2.2 PL7211 Lifecycle & Self-Healing Watchdog
1. **Startup Initialization**:
   - Opens `/dev/ttyS5` at `115200 8N1` (raw mode).
   - Probes PL7211 registers `0x3802` (DSP Control) and `0x2FFC` (4-byte SRAM Microcode Version).
   - **Zero-Flicker Warm Restart**: If `0x3802 == 0x80` and `0x2FFC == [24, 03, 05, 2A]`, the PL7211 is already running with valid microcode in SRAM; `mixpad_dimmerd` adopts the chip without pulsing `GPIO 104` so the physical light does not blink during a daemon restart.
   - **Cold Boot / Uninitialized Chip**: If `0x3802 != 0x80` or the version check fails:
     1. Pulses `GPIO 104` exactly as `hardwareResetPL7211()` does: drive `1` (20 ms) → `0` (100 ms, reset asserted) → `1` (wait 100 ms for bootloader ready).
     2. Disables DSP (`0x3802 = 0x00`), enables 16-byte burst mode (`0x3805 = 0x10`), writes all 128 chunks (2048 bytes) to `0x2800–0x2FFF`, and disables burst mode (`0x3805 = 0x00`).
     3. Verifies `0x2FFC == [24, 03, 05, 2A]`.
     4. Writes Magic Init (`0x3814 = 0x55`), Operational Mode (`0x380D = 0xD3`), Timeout (`0x380E = 0x03`), and starts the DSP engine (`0x3802 = 0x80`).
     5. Applies `PowerOnBehavior` (`"restore"`, `"off"`, or `"on"`) from dimmerd's current config.
2. **Periodic Telemetry & Brownout Watchdog Loop (Every 2 Seconds)**:
   - Reads `0x3802` (DSP running check), `0x3804` (Relay state), `0x3916` (2-byte Alarm register), `0x3078` (6-byte RMS Voltage), and `0x3090` (6-byte Active Watts).
   - **Automatic Brownout Recovery**: Because the PL7211 stores its microcode in volatile SRAM, a brief AC mains glitch can reset the PL7211 MCU while the RK3326 SoC stays up. If the 2-second poll ever observes `0x3802 != 0x80`, `mixpad_dimmerd` re-runs the DSP upload sequence and restores the current output.
   - Whenever `VoltageRms` changes by $\ge 2\text{V}$, `PowerWatts` changes by $\ge 1\text{W}$, or `AlarmStatus` changes, `mixpad_dimmerd` emits `PropertiesChanged` and `StateChanged`.

---

### 2.3 D-Bus Properties (`org.mixpad.Dimmer`)

| Property Name | D-Bus Type | Access | Default | Description |
| :--- | :---: | :---: | :---: | :--- |
| **`Mode`** | `s` | R/W | `"switch"` | Operating mode: binary switch or phase-cut dimming. |
| **`State`** | `b` | R/W | `false` | Current logical light state. |
| **`Brightness`** | `u` | R/W | `100` | Target brightness percentage (`1..100`), retained while off. |
| **`MinBrightnessStep`** | `u` | R/W | `150` | Minimum mapped PL7211 conduction step. |
| **`MaxBrightnessStep`** | `u` | R/W | `1024` | Maximum mapped PL7211 conduction step. |
| **`Curve`** | `s` | R/W | `"logarithmic"` | Active dimming curve. |
| **`FadeMs`** | `u` | R/W | `200` | Brightness transition time (`0..5000` ms). |
| **`PowerOnBehavior`** | `s` | R/W | `"restore"` | Cold-boot behavior: restore, off, or on. |
| **`DefaultOnBrightness`** | `u` | R/W | `0` | Optional brightness applied by `TurnOn()`/`Toggle()`. |
| **`RawConductionStep`** | `u` | Read-Only | `0` | Actual 10-bit conduction step (`0..1024`) currently latched in PL7211 register `0x3825`. |
| **`RelayClosed`** | `b` | Read-Only | `false` | Physical air-gap relay state from register `0x3804` (`true` = `0x56` closed, `false` = `0x16` open). |
| **`DspRunning`** | `b` | Read-Only | `false` | `true` when PL7211 DSP core register `0x3802 == 0x80`. |
| **`DspVersion`** | `s` | Read-Only | `""` | Microcode version read back from SRAM register `0x2FFC`. |
| **`VoltageRms`** | `u` | Read-Only | `0` | Live AC mains RMS voltage in Volts from register `0x3078`. |
| **`PowerWatts`** | `u` | Read-Only | `0` | Live load active power in Watts from register `0x3090`. |
| **`AlarmRaw`** | `u` | Read-Only | `0` | Raw 16-bit fault register value from `0x3916`. |
| **`AlarmStatus`** | `s` | Read-Only | `"unknown"` | Decoded hardware alarm state: `"ok"`, `"power_fault"` (byte 0 bit 1), `"overtemp"` (byte 1 bit 6), `"power_fault,overtemp"`, or a communication fault. |

---

### 2.4 Dimming Curve Mapping (`Curve` → `RawConductionStep`)
Curves are **not** analytic formulas: they are the six 257-entry `uint16_t` lookup tables recovered from the stock firmware. `mixpad_dimmerd` applies the mapping algorithm, with the configured conduction window:

1. Convert percent to the table index: $b_{255} = \text{round}(B \times 255 / 100)$, with $B \in [1..100]$ (so $b_{255} \ge 3$).
2. Look up $c = \text{curve}[b_{255}]$, $c_{min} = \text{curve}[1]$, $c_{max} = \text{curve}[255]$.
3. Compress into the configured conduction window:

$$\text{RawConductionStep} = \text{Min} + \frac{(c - c_{min}) \times (\text{Max} - \text{Min})}{c_{max} - c_{min}}$$

where Min = `MinBrightnessStep` and Max = `MaxBrightnessStep`, using integer arithmetic and clamping to `1024`.

| Curve ID | Curve Name | Source Table | Best For |
| :---: | :--- | :--- | :--- |
| `0` | `"led_cutin"` | `CURVE_0_Data` — leading-edge LED with cut-in threshold | Standard dimmable LED bulbs with a sluggish low end |
| `1` | `"logarithmic"` | `CURVE_1_Data` — human-eye compensation (**default**, also the fallback for invalid IDs) | General purpose |
| `2` | `"linear"` | `CURVE_2_Data` — proportional (`index × 256`) | Testing and calibration |
| `3` | `"incandescent"` | `CURVE_3_Data` — exponential / square law | Halogen and incandescent filament loads |
| `4` | `"high_thresh"` | `CURVE_4_Data` — high-threshold anti-flicker LED | Drivers that flicker below a high conduction floor |
| `5` | `"scurve"` | `CURVE_5_Data` — smooth start/stop | Smooth transitions at both ends |

*(In `"switch"` mode, `State == true` maps to `RawConductionStep = 1024`, and `State == false` maps to `0`.)*

---

### 2.5 D-Bus Methods & Signals (`org.mixpad.Dimmer`)

#### Methods:
- **`TurnOn()`, `TurnOff()`, `Toggle()`, `SetBrightness(u)`, `StepBrightness(i)`**: High-level state/output operations.
- **`SetMode(s)`, `SetRange(u,u)`, `SetCurve(s)`, `Configure(a{sv})`**: Validate and persist dimmer configuration through the existing dimmerd implementation.
- **`GetState() -> (a{sv} state)`**: Returns all dimmer state and hardware telemetry.
- **`EmitState() -> (b ok)`**: Broadcasts dimmer state to listeners.
- **`ResetChip() -> (b ok)`**: Performs low-level controller recovery and reapplies current output.

#### Signals:
- **`StateChanged(a{sv} state)`**: Broadcasts complete dimmer state on startup and whenever a property changes.
- **`HardwareFault(u alarm_raw, s alarm_status)`**: Broadcast immediately if register `0x3916` reports an over-temperature or power fault.
- **`org.freedesktop.DBus.Properties.PropertiesChanged(s interface, a{sv} changed, as invalidated)`**: Standard D-Bus property change notification.

### 2.6 Dimmer Coordinator (`mixpad_dimmer_coordinator`)

- **Binary Path**: `/oem/mixpad_dimmer_coordinator` (or `/userdata/mixpad_dimmer_coordinator`)
- **D-Bus Bus Name / Object / Interface**: `org.mixpad.DimmerCoordinator` / `/org/mixpad/DimmerCoordinator` / `org.mixpad.DimmerCoordinator`
- **Coordinator-owned configuration**: `/userdata/cfg/dimmer_coordinator.conf` currently stores `ListenButton`; dimmerd continues to own `/userdata/cfg/dimmer.conf` and persists brightness/mode/configuration.
- **Control path**: clients call the coordinator. It serializes calls and forwards the existing dimmer methods (`Toggle`, `SetBrightness`, `Configure`, etc.) to `org.mixpad.Dimmer`. It does not expose a direct UART or hardware write path.
- **State model**: dimmer properties and telemetry are read from dimmerd and republished by the coordinator. `DimmerAvailable` and `ButtonAvailable` reflect service ownership. `OutputSynchronized` compares the latest dimmer output readings with the reported dimmer state.
- **Startup and recovery**: subscribe to `org.mixpad.Dimmer.StateChanged`, `org.mixpad.Button.Action`, and D-Bus `NameOwnerChanged`; query current service owners and dimmer state at startup. When dimmerd restarts, refresh the mirrored state. When the bus reconnects, reinstall matches and resynchronize.
- **Persistence**: `ListenButton` is saved atomically to `/userdata/cfg/dimmer_coordinator.conf`; all other dimmer settings and runtime state remain persisted by dimmerd in this implementation.

#### Coordinator properties and methods

The coordinator exposes dimmer properties (read/write through the coordinator), hardware observations, `ListenButton`, `RampDirection`, `DimmerAvailable`, `ButtonAvailable`, and `OutputSynchronized`. It forwards supported dimmer configuration through `Configure(a{sv})`; `ListenButton` is handled and persisted locally.

The forwarded user-facing methods are `TurnOn`, `TurnOff`, `Toggle`, `SetBrightness`, `StepBrightness`, `SetMode`, `SetRange`, `SetCurve`, `Configure`, `GetState`, and `EmitState`. Invalid values are returned as D-Bus errors from dimmerd; unavailable dimmerd is reported as `org.mixpad.Error.HardwareUnavailable`.

The coordinator publishes `StateChanged(a{sv})` and `PropertiesChanged` whenever its mirrored dimmer or local coordinator properties change. This first implementation makes the coordinator the common control and observation surface; moving the dimmer state/configuration owner from dimmerd remains the next architectural migration.

---

## 3. Userland Button Daemon Specification (`mixpad_buttond`)

### 3.1 Two-Layer Separation of Concerns
The MixPad D1 has a single physical momentary push-button on the bottom bezel (`/dev/input/event3`, `EV_KEY`, `KEY_F2`, code `60`). To ensure userland customization can never compromise system recovery, button handling is split into two independent layers that read `/dev/input/event3` concurrently:

1. **Layer 1 — Tier 1 Hardware Failsafe (`/oem/btn_listener.sh` $\rightarrow$ `/etc/power-key.sh`)**:
   - Runs at `nice -10`, `oom_score_adj -800`.
   - Watches **only** for emergency hardware recovery sequences:
     - **7 rapid presses** ($\le 2\text{s}$ between presses) $\rightarrow$ triggers Wi-Fi Recovery SoftAP (`/tmp/wifi_force_ap`).
     - **30-second continuous hold** $\rightarrow$ triggers immediate `sync; reboot -f`.
2. **Layer 2 — Userland Button Daemon (`mixpad_buttond` on D-Bus `org.mixpad.Button`)**:
   - Opens `/dev/input/event3` non-exclusively (`O_RDONLY`).
   - Classifies normal user gestures (`single_click`, `double_click`, `triple_click`, `hold_start`, `hold_tick`, `hold_release`) and **only publishes them** as `Action` signals. It has **no knowledge of the dimmer** and never calls any other daemon.
   - **The coordinator decides the built-in dimmer behavior.** It is the only dimmer-policy listener (see §3.4); consumers should use its shared API, although dimmerd's D-Bus API remains available while state ownership is being migrated. Repurposing the button is a coordinator configuration change (`ListenButton=false`), never a `buttond` change.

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
- **Binary Path**: `/oem/mixpad_buttond` (or `/userdata/mixpad_buttond`)
- **Persistent Config File**: `/userdata/cfg/button.conf`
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
- **`Configure(a{sv} settings) -> (b ok)`**: Updates `ClickTimeoutMs` / `HoldThresholdMs` and saves to `/userdata/cfg/button.conf`.
- **`GetState() -> (a{sv} state)`**: Returns all current button properties.
- **`EmitState() -> (b ok)`**: Broadcasts `StateChanged(a{sv})` and `PropertiesChanged` to all listeners.

#### Signals:
- **`Action(s gesture, u duration_ms)`**: Emitted on every physical event (`"press"`, `"release"`, `"single_click"`, `"double_click"`, `"triple_click"`, `"hold_start"`, `"hold_tick"`, `"hold_release"`).
- **`StateChanged(a{sv} state)`**: Emitted on startup, config change, and `EmitState()`.

---

### 3.4 Coordinator as a Button Listener (dimming policy lives in `mixpad_dimmer_coordinator`)

`mixpad_dimmer_coordinator` subscribes to `org.mixpad.Button.Action` and interprets gestures (when `ListenButton == true`, default). All dimming policy, including ramp direction, belongs to the coordinator. A GUI, MQTT bridge, or future touch interface gets the same behavior by calling the same coordinator methods.

| Gesture | Coordinator reaction |
| :--- | :--- |
| `single_click` | Toggle ON/OFF |
| `double_click` | `SetBrightness(100)` |
| `hold_start` | Boundary rule: brightness $\ge 90\%$ forces `RampDirection = "down"`; $\le 10\%$ forces `"up"`; otherwise keeps the current direction |
| `hold_tick` | `StepBrightness(±5)` in `RampDirection`; if the result reaches $\ge 90\%$ / $\le 10\%$ the direction is locked away from that end |
| `hold_release` | At $\ge 90\%$ stays `"down"`, at $\le 10\%$ stays `"up"`, otherwise flips direction for the next hold |

Coordinator properties: **`ListenButton`** (`b`, read/write; persisted as `listen_button`) and **`RampDirection`** (`s`, read-only). `ListenButton=false` makes the coordinator ignore the physical button while `buttond` keeps publishing.

## 4. CLI & Shell Reference (`gdbus` / `dbus-monitor`)

Because `/usr/bin/gdbus`, `/usr/bin/dbus-send`, and `/usr/bin/dbus-monitor` are built into `/rom`, any script or SSH session can inspect the daemons and control the dimmer through its coordinator:

```sh
# 1. Watch all live state changes and button gestures across the system
dbus-monitor --system "sender='org.mixpad.DimmerCoordinator'" "sender='org.mixpad.Dimmer'" "sender='org.mixpad.Button'"

# 2. Request full dimmer state dictionary ( Consumer initial sync )
gdbus call --system --dest org.mixpad.DimmerCoordinator \
  --object-path /org/mixpad/DimmerCoordinator \
  --method org.freedesktop.DBus.Properties.GetAll "org.mixpad.DimmerCoordinator"

# 3. Ask the coordinator to broadcast its full logical state to connected listeners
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
  --method org.mixpad.DimmerCoordinator.Configure "{'ListenButton': <false>}"
```


---

## 5. Implementation Choices

| Concern | Decision | Rationale |
| :--- | :--- | :--- |
| **Language** | **Go**, static `GOOS=linux GOARCH=arm64 CGO_ENABLED=0` binaries | Reuses the existing, hardware-validated PL7211 code in [`src/go/mixpad_dimmer/`](file:///home/bennyboy/dev/mixpad_rea/src/go/mixpad_dimmer) (`main.go` framing/registers, `curves.go`, `dsp_blob.go`). No dependency on the device's glibc 2.29 or `/rom` libraries. |
| **D-Bus library** | [`github.com/godbus/dbus/v5`](https://github.com/godbus/dbus) (pure Go, includes `prop` and `introspect` helpers) | Implements the wire protocol directly against `/var/run/dbus/system_bus_socket` with no `libdbus-1` / `libgio-2.0` linkage. `prop.Properties` emits `PropertiesChanged` automatically. |
| **Code layout** | Extract the PL7211 driver into a shared package (`src/go/pl7211/`), used by `mixpad_dimmerd` and the existing `mixpad_dimmer` CLI | Prevents two copies of the register protocol from drifting apart. |
| **CLI after migration** | `mixpad_dimmer` becomes a **D-Bus client** of `org.mixpad.DimmerCoordinator`; direct UART access remains available only with an explicit `--direct` flag for bring-up/recovery | The coordinator is the normal control/policy surface; dimmerd remains the logical-state/configuration owner during this staged migration and the sole normal UART owner (see §7). |
| **Button daemon** | Go, static, same toolchain; reads `struct input_event` (24 bytes on arm64) from `/dev/input/event3` | Replaces the shell/`evtest` approach for userland. The Tier 1 `btn_listener.sh` stays untouched. |

> [!NOTE]
> `src/daemons/mixpad_btn_daemon/` (C) is an earlier prototype and is not the Layer 2 daemon specified here. Retire it once `mixpad_buttond` is verified.

---

## 6. Boot Integration & Priority Tier Placement

The hardware adapter and its coordinator are both core dimmer services started by `system_init.sh`, before `user_services.sh`. The button event source remains in `user_services.sh`:

| Daemon | Started By | Tier | `nice` / `oom_score_adj` | cgroup | Memory Cap | Respawn |
| :--- | :--- | :---: | :---: | :--- | :--- | :--- |
| `mixpad_dimmerd` | `/oem/system_init.sh`, after the `GPIO 104` export | **1** (hardware) | `-10` / `-800` | root (not throttled) | `ulimit -v 32768` | Supervisor loop, 2 s back-off |
| `mixpad_dimmer_coordinator` | `/oem/system_init.sh`, after `mixpad_dimmerd` | **1** (core dimmer control) | `-10` / `-800` | root (not throttled) | `ulimit -v 32768` | Supervisor loop, 2 s back-off |
| `mixpad_buttond` | `/oem/user_services.sh` | **3** | `0` / `0` | root | `ulimit -v 16384` | Supervisor loop, 2 s back-off |
| Future consumers (MQTT bridge, HTTP API, GUI) | `/oem/user_services.sh` | **4** | `+10` / `+400` | `/dev/cgroup/cpu/userland` | per daemon | Supervisor loop |

```mermaid
sequenceDiagram
    participant S30 as S30dbus
    participant S98 as S98_lunch_init
    participant SYS as system_init.sh
    participant DIM as mixpad_dimmerd
    participant COORD as mixpad_dimmer_coordinator
    participant USR as user_services.sh
    participant BTN as mixpad_buttond
    S30->>S30: dbus-daemon --system (reads system.d/org.mixpad.conf)
    S98->>SYS: start
    SYS->>SYS: proc_limits, export GPIO 104, btn_listener.sh, wifi_failover.sh
    SYS->>DIM: spawn (Tier 1)
    DIM->>DIM: load dimmer.conf; adopt or initialize PL7211
    DIM->>DIM: apply PowerOnBehavior; publish dimmer state
    DIM-->>S30: RequestName org.mixpad.Dimmer + StateChanged(full)
    SYS->>COORD: spawn after hardware daemon is ready (Tier 1)
    COORD->>DIM: GetState and subscribe to StateChanged
    COORD-->>S30: RequestName org.mixpad.DimmerCoordinator + StateChanged(mirrored)
    SYS->>USR: start
    USR->>BTN: spawn (Tier 3)
    BTN-->>S30: RequestName org.mixpad.Button + StateChanged(full)
    BTN-->>COORD: Action via D-Bus subscription
```

> [!IMPORTANT]
> `PowerOnBehavior` currently runs inside `mixpad_dimmerd`, about 15–25 s after AC power-up (when `S98` runs). The coordinator starts afterward and becomes the control/status surface.

---

## 7. Concurrency, Persistence & Flash-Wear Rules

### 7.1 Single UART owner
- `mixpad_dimmerd` takes an exclusive lock on `/var/run/mixpad_dimmerd.lock` (`flock`) and opens `/dev/ttyS5` with `TIOCEXCL`.
- All register traffic is serialized through **one goroutine** (a command queue). D-Bus method handlers enqueue requests and wait for the result, so telemetry polls never interleave with a brightness write mid-frame.
- High-level dimmer commands are serialized by dimmerd's actor and preempt the 2 s telemetry poll (the poll yields between register reads).

### 7.2 Multi-source command arbitration
- Coordinator client commands and button actions are serialized by the coordinator before forwarding to dimmerd.
- There is no source-specific priority: the last command/action accepted by the coordinator wins. For the strongest single-writer guarantee, clients should use the coordinator rather than calling dimmerd directly.
- Dimmerd serializes hardware changes and cancels/restarts an in-progress fade from the current step when a new target arrives.

### 7.3 Fades and hold-ramping
- Fades are generated by `mixpad_dimmerd` as interpolated steps written every 20 ms (`0x3803=0x58 → 0x3825 → 0x3803=0xD8`), cancelled and restarted from the *current* step when a new target arrives.
- `StepBrightness()` uses a fixed fade of `min(FadeMs, 100)` ms so that 120 ms button hold ticks produce a continuous ramp instead of queued fades.

### 7.4 Persistence (`/userdata/cfg/dimmer.conf`, `/userdata/cfg/button.conf`)
- Format: simple `key=value` lines (readable from shell with `grep`/`cut`, no JSON parser needed on the device).
- Writes are atomic: write `*.conf.tmp` → `fsync` → `rename()`.
- `mixpad_dimmerd` currently owns and writes `/userdata/cfg/dimmer.conf` (configuration plus runtime state).
- `mixpad_dimmer_coordinator` writes only `/userdata/cfg/dimmer_coordinator.conf` (`ListenButton`) atomically. The coordinator is intended to absorb dimmer configuration/state persistence in a later migration.

---

## 8. Failure Modes & Interactions

| Scenario | Behavior |
| :--- | :--- |
| `mixpad_dimmerd` crashes or restarts | The PL7211 keeps its last output. Dimmerd adopts the running chip when firmware is valid, reloads config, and publishes state; coordinator observes `NameOwnerChanged` and refreshes its mirror. |
| `mixpad_dimmer_coordinator` crashes or restarts | Dimmerd and the PL7211 continue running independently. Coordinator reloads its `ListenButton` setting, resynchronizes dimmer state, and resumes button routing. |
| PL7211 brownout (MCU reset, SoC still up) | Detected by dimmerd's 2 s poll → DSP re-upload → current output restored → status forwarded by coordinator. |
| UART stops responding (3 consecutive poll timeouts) | `DspRunning = false`, `AlarmStatus = "comm_lost"`, then automatic low-level reset/re-upload with exponential back-off (2 s → 60 s max). Coordinator marks `DimmerAvailable`/`OutputSynchronized` accordingly. |
| `dbus-daemon` restarts | All three daemons reconnect with back-off and reclaim their names. Coordinator reinstalls signal matches and resynchronizes dimmer and button service ownership. |
| `mixpad_buttond` down | No userland button actions. Layer 1 failsafes (7-press AP, 30 s reboot) are unaffected. The coordinator continues accepting commands from other interfaces. |
| `mixpad_dimmerd` down | Coordinator retains its last mirrored snapshot, marks dimmer unavailable, and returns `org.mixpad.Error.HardwareUnavailable` for commands. It refreshes when dimmerd returns. |
| `mixpad_dimmer_coordinator` down | Button events may still be published, but no userland policy consumes them. Hardware retains its last output; clients cannot change logical state until the coordinator returns. |
| User performs the **7-press recovery** | If the gap between presses is longer than `ClickTimeoutMs` (300 ms), Layer 2 sees individual `single_click`s and toggles the light several times before Layer 1 enters AP mode. Presses closer together are grouped as a count ≥ 4 and ignored. This is accepted behavior; increasing `ClickTimeoutMs` reduces it. |
| User performs the **30 s reboot hold** | Layer 2 stops emitting `hold_tick` after 10 s, then idles until Layer 1 reboots the device. |
| Malformed coordinator method arguments (e.g. `SetBrightness(500)`) | D-Bus error `org.mixpad.Error.InvalidArgument`. The hardware is never touched with out-of-range values. |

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
> `own_prefix` requires dbus ≥ 1.10. Check with `dbus-daemon --version` on the device before deploying. If the version is older, replace `<allow own_prefix="org.mixpad"/>` with `<allow own="org.mixpad.Dimmer"/>`, `<allow own="org.mixpad.DimmerCoordinator"/>`, and `<allow own="org.mixpad.Button"/>`.

Binaries go to `/oem` (alongside `mixpad_dimmer`) and follow the existing `/oem` read-only remount discipline. Section 5.3 of [`provisioning_and_hardening.md`](file:///home/bennyboy/dev/mixpad_rea/docs/architecture/provisioning_and_hardening.md) must be updated with `org.mixpad.conf`, `mixpad_dimmerd`, `mixpad_dimmer_coordinator`, and `mixpad_buttond` once they are deployed.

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
    <property name="FadeMs"              type="u" access="readwrite"/>
    <property name="PowerOnBehavior"     type="s" access="readwrite"/>
    <property name="DefaultOnBrightness" type="u" access="readwrite"/>
    <property name="RawConductionStep"   type="u" access="read"/>
    <property name="RelayClosed"         type="b" access="read"/>
    <property name="DspRunning"          type="b" access="read"/>
    <property name="DspVersion"          type="s" access="read"/>
    <property name="VoltageRms"          type="u" access="read"/>
    <property name="PowerWatts"          type="u" access="read"/>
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
    <property name="FadeMs"              type="u" access="readwrite"/>
    <property name="PowerOnBehavior"     type="s" access="readwrite"/>
    <property name="DefaultOnBrightness" type="u" access="readwrite"/>
    <property name="ListenButton"        type="b" access="readwrite"/>
    <property name="RampDirection"       type="s" access="read"/>
    <property name="DimmerAvailable"     type="b" access="read"/>
    <property name="ButtonAvailable"     type="b" access="read"/>
    <property name="OutputSynchronized"  type="b" access="read"/>
    <property name="RawConductionStep"   type="u" access="read"/>
    <property name="RelayClosed"         type="b" access="read"/>
    <property name="DspRunning"          type="b" access="read"/>
    <property name="DspVersion"          type="s" access="read"/>
    <property name="VoltageRms"          type="u" access="read"/>
    <property name="PowerWatts"          type="u" access="read"/>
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

## 11. Implementation & Verification Roadmap

| Step | Deliverable | Verification on Device |
| :---: | :--- | :--- |
| 1 | `services/dbus/org.mixpad.conf` deployed via `/overlay`, dangling Orvibo symlink whited out | `ls -la /etc/dbus-1/system.d/` shows no dangling link; `ReloadConfig` returns without error; `dbus-daemon --version` checked |
| 2 | `src/go/pl7211/` shared package extracted from `mixpad_dimmer`; CLI still works with `--direct` | `mixpad_dimmer --direct verify-dsp` reports `2024-03-05 / 0x2A` |
| 3 | `mixpad_dimmerd` with PL7211 control, dimmer configuration/logical state, telemetry, and self-recovery; button policy removed | `gdbus introspect`, high-level control methods, `GetState`, and `dbus-monitor` confirm its current API and state reporting |
| 4 | `mixpad_dimmer_coordinator` control/status façade, local `ListenButton` persistence, button policy, and mirrored dimmer state; full state/configuration ownership migration remains future work | Coordinator `Toggle`/`SetBrightness` drive the load; status signals mirror dimmerd; invalid input is rejected; `ListenButton=false` disables coordinator button handling |
| 5 | `mixpad_buttond` gesture classifier (publish only) + coordinator listening to `Action` | `dbus-monitor` shows `Action` for single/double/triple/hold; `ListenButton=false` stops dimmer control while signals continue |
| 6 | Boot wiring (`system_init.sh`, `user_services.sh`) + tier enforcement in `proc_limits.sh` | Reboot → all three names owned on the bus; `PowerOnBehavior=restore` restores the last level once per boot; Layer 1 7-press and 30 s hold still work |
| 7 | Documentation sync: `provisioning_and_hardening.md` §5.3/§5.4, `skills/mixpad-os/SKILL.md`, `README.md` | Manual review |

### Open Questions
1. **Default `Mode`**: `"switch"` is the safe default for unknown loads. Should a freshly provisioned device default to `"dimmer"` instead?
2. **Telemetry precision**: `VoltageRms`/`PowerWatts` are integers. Do you want fixed-point (e.g. deci-volts, deci-watts) for the MQTT/Home Assistant energy dashboard?
3. **Boot latency**: is the ~15–25 s gap before coordinator reconciliation acceptable, or should the hardware daemon and coordinator move to an early `S45` init script?
