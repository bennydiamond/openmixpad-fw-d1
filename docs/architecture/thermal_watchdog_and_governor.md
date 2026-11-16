# Thermal Watchdog & Adaptive Governor Architecture

## 1. Overview & Physical Constraints

The MixPad D1 operates inside a standard in-wall electrical gang box. This environment imposes severe thermal constraints:
1. **Enclosed Chassis**: No active cooling, fans, or exterior airflow; thermal dissipation relies entirely on chassis conduction into the wall cavity.
2. **High Electrical Dimming Loads**: When dimming an attached lighting circuit up to 300W+, the internal solid-state power switches (triacs / MOSFETs) generate significant heat in the same compact physical enclosure.
3. **SoC Thermal Limits**: The Rockchip PX30 / RK3326 (quad-core ARM Cortex-A35 + Mali-G31 GPU) can reach 70–80°C under continuous 4-core rendering workloads. Unmanaged junction temperatures could trigger kernel thermal trip points (passive trip at 70°C and 85°C; critical shutdown at 115°C).

To guarantee safety, hardware longevity, and optimal UI fluidity without spontaneous thermal reboots, the system employs **`mixpad_thermald`**: an active PID thermal watchdog daemon, supervised by **`thermal_supervisor.sh`**, enforcing a strict **$\le 65^\circ\text{C}$** ceiling.

```
                      +-----------------------------------+
                      |       thermal_supervisor.sh       |
                      |   (1 Hz heartbeat & stall probe)  |
                      +-----------------+-----------------+
                                        | checks /var/run/thermal_watchdog.alive
                                        v
+------------------+         +--------------------+         +--------------------+
|  sysfs Sensors   | ------> |  mixpad_thermald   | ------> | Hardware Actuators |
| thermal_zone0/1  |  1000ms |   PID Controller   |  Tier   | - CPU Hotplug (0-3)|
| (SoC / GPU °C)   |         |   & Hysteresis     |  0..4   | - cpufreq max cap  |
+------------------+         +---------+----------+         | - Governor policy  |
                                       |                    | - GPU devfreq cap  |
                                       | D-Bus IPC          | - Backlight clamp  |
                                       v                    +--------------------+
                           org.mixpad.Thermal
                             |              |
                    +--------v-------+  +---v-------------+
                    |  mixpad_webd   |  | Future Services |
                    |  REST & Web UI |  | (Gatekeeper)    |
                    +----------------+  +-----------------+
```

---

## 2. Throttling Action Hierarchy & Tiers

The watchdog implements 5 progressive throttling tiers. Rather than merely capping CPU frequency, the daemon controls a complete multi-subsystem toolbox:

| Tier | State | Trigger Criteria | Active Cores | Max CPU Freq | CPU Governor | GPU Max Freq | Backlight Clamp |
| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **0** | **Normal** | $< 58^\circ\text{C}$ ($P_{\text{out}} \le 0.15$) | **4** (`cpu0..3`) | 1512 MHz | `interactive` | 520 MHz | 255 (100%) |
| **1** | **Mild** | $58^\circ\text{C} - 62^\circ\text{C}$ ($P_{\text{out}} \le 0.45$) | **4** (`cpu0..3`) | 1200 MHz | `interactive` | 400 MHz | 255 (100%) |
| **2** | **Moderate** | $62^\circ\text{C} - 65^\circ\text{C}$ ($P_{\text{out}} \le 0.70$) | **2** (`cpu0..1`) | 1008 MHz | `interactive` | 300 MHz | 255 (100%) |
| **3** | **Aggressive** | $65^\circ\text{C} - 72^\circ\text{C}$ ($P_{\text{out}} \le 0.90$) | **2** (`cpu0..1`) | 816 MHz | `conservative` | 200 MHz | 160 (63%) |
| **4** | **Critical** | $\ge 72^\circ\text{C}$ ($P_{\text{out}} > 0.90$) | **2** (`cpu0..1`) | 816 MHz | `powersave` | 200 MHz | 100 (39%) |

### Throttling Actuator Details
1. **CPU Hotplugging (`/sys/devices/system/cpu/cpu[2,3]/online`)**:
   - Disabling cores 2 and 3 cuts active dynamic capacitance and leakage by $\approx 45\%$.
   - Cores 0 and 1 remain dedicated to the Flutter UI compositor and high-priority D-Bus daemons.
2. **CPU Frequency Cap (`scaling_max_freq`)**:
   - Throttles frequencies through calibrated intermediate steps (1512 $\rightarrow$ 1200 $\rightarrow$ 1008 $\rightarrow$ 816 MHz).
3. **CPU Governor (`scaling_governor`)**:
   - Shifts from responsive `interactive` (which spikes frequency on any UI frame) to `conservative` or `powersave`, eliminating thermal spikes during transient load.
4. **GPU Devfreq (`/sys/class/devfreq/ff400000.gpu/max_freq`)**:
   - Caps the Mali-G31 GPU from 520 MHz down to 200 MHz, reducing graphic compute dissipation.
5. **Backlight Clamping (`/sys/class/backlight/backlight/brightness`)**:
   - High display LED brightness produces localized heat immediately adjacent to the LCD glass and touch digitizer. Clamping to 160 or 100 during critical events reduces module thermals.

---

## 3. PID Loop & Anti-Cycling Hysteresis

The watchdog executes an active Proportional-Integral-Derivative (PID) loop evaluated every $1000\,\text{ms}$:

$$e(t) = \max(T_{\text{soc}}, T_{\text{gpu}}) - T_{\text{target}}$$

where $T_{\text{target}} = 65.0^\circ\text{C}$ by default.

### Derivative Rate-Clamping Filter
Raw sensor readings from `/sys/class/thermal/thermal_zone0/temp` occasionally fluctuate between sample ticks. To prevent single-sample anomalies from producing huge derivative spikes:
$$\frac{dT}{dt} = \text{clamp}\left(\frac{T(t) - T(t-1)}{\Delta t}, -2.0, +2.0\right)\ \left[\frac{^\circ\text{C}}{\text{s}}\right]$$

### Anti-Windup Integral Filter
The integral accumulator is strictly bounded to $[-20.0, +20.0]$ to eliminate reset windup during extended cold or hot operating cycles:
$$I(t) = \text{clamp}\left(I(t-1) + e(t) \cdot \Delta t, -20.0, +20.0\right)$$

### Asymmetric Escalation / Recovery Hysteresis
- **Escalation (Performance Throttling)**: Occurs **immediately** upon crossing a tier boundary. If the device heats up, throttling engages within 1 second.
- **De-escalation (Performance Restoration)**: Requires temperatures to remain continuously below the lower tier threshold for at least **10 seconds** (`stableWindow`). This prevents rapid toggling/hunting between tiers when operating near boundary temperatures.

---

## 4. Syslog & Heartbeat Protocol

`mixpad_thermald` logs all major operational events to syslog via standard POSIX `logx`:

1. **Launch Notice** (`daemon.notice`):
   ```
   [NOTICE] mixpad_thermald started (PID: 1845, target: 65.0C, max: 75.0C, baseline gov: interactive)
   ```
2. **Periodic Heartbeat** (`daemon.info`, every 60 seconds):
   ```
   [INFO] [HEARTBEAT] SoC: 54.2C, GPU: 53.0C | Tier: 0 (Normal) | Cores: 4, Freq: 1512MHz, Gov: interactive | PID err: -10.8C
   ```
3. **Throttling Escalation** (`daemon.warning`):
   ```
   [WARN] [THROTTLE ESCALATION] Tier 0 -> Tier 2: disabling cores 2-3, capping freq to 1008MHz (Temp: 63.4C, Target: 65.0C)
   ```
4. **Throttling Recovery** (`daemon.notice`):
   ```
   [NOTICE] [THROTTLE RECOVERY] Tier 2 -> Tier 1: re-enabling cores 2-3, freq 1200MHz (Temp: 59.1C, Target: 65.0C)
   ```
5. **Planned / Unplanned Termination Notice** (`daemon.notice`):
   ```
   [NOTICE] mixpad_thermald shutting down on signal terminated, restoring baseline performance profile
   ```

---

## 5. D-Bus IPC & Performance Gatekeeper

`mixpad_thermald` owns the D-Bus bus name **`org.mixpad.Thermal`** at path **`/org/mixpad/Thermal`**.

### Methods
- **`GetStatus() -> (s status_json)`**: Returns the complete live telemetry payload (temperatures, active tier, active cores, frequencies, PID diagnostics, uptime, and last heartbeat).
- **`SetTargetTemp(d target_temp_c) -> (b ok)`**: Dynamically updates the PID regulation setpoint (allowed range: $50.0 - 75.0^\circ\text{C}$).
- **`SetGovernor(s governor) -> (b ok)`**: Updates the baseline operating governor (e.g. `interactive` vs `conservative`).
- **`SetThrottleTier(i tier) -> (b ok)`**: Forces manual override tier ($0..4$) or resets to $-1$ for automatic regulation.
- **`ResetDefaults() -> (b ok)`**: Restores factory thermal setpoints ($65^\circ\text{C}$ target, $75^\circ\text{C}$ max limit).

### Gatekeeper Pattern
Any other daemon or script wishing to modify CPU frequencies, governor profiles, or core online states must invoke `org.mixpad.Thermal` rather than writing directly to sysfs. This prevents third-party tools or user scripts from accidentally bypassing emergency thermal safeties.

---

## 6. Supervisor Architecture (`thermal_supervisor.sh`)

To guard against daemon deadlocks, memory exhaustion, or unexpected process termination, **`services/thermal_supervisor.sh`** runs continuously as a lightweight POSIX shell monitor:

```bash
/oem/thermal_supervisor.sh &
```

### Monitoring Loop (1 Hz)
1. **Liveness Check**: Verifies that `mixpad_thermald` PID is present and in active state (not zombie `Z`).
2. **Heartbeat Stall Detection**: `/var/run/thermal_watchdog.alive` holds `COUNTER UNIXTIME`. The daemon replaces the file (writes a temporary file, then renames it, so a reader never sees it empty) after every control-loop tick, and COUNTER goes up by one each time. Every second the supervisor asks only whether COUNTER is *different* from the last look (never "greater", so a wrap would not matter, and the wall clock, which time sync can step, is not used). A new pid restarts the count. When it has not changed for 4 checks in a row (about 4 s), the watchdog is declared **stalled**. An empty or unreadable file is read once more before it counts.

   *History.* On 2026-11-16 the supervisor killed a healthy daemon about once an hour. The daemon wrote the file with a plain write, which empties it first; the supervisor read it in that moment, got nothing, took it for a heartbeat from 1970 and declared a stall. A soak run with per-step tick timing and stall dumps showed the daemon was fine (longest tick 49 ms, asleep in `epoll_wait`), so the file is now replaced atomically and holds a counter, and that tooling was removed. A confirmation soak of 2 hours had no kill.
3. **Automated Recovery**:
   - Forcibly kills the stalled process (`kill -9`).
   - Cleans up stale PID and status locks.
   - Respawns `/oem/mixpad_thermald`.
   - Records incident to syslog (`daemon.err`).
4. **Emergency Thermal Failsafe Mode**:
   - If `mixpad_thermald` fails to recover after **3 consecutive respawn attempts** within 30 seconds:
     - Disables cores 2 and 3: `echo 0 > /sys/devices/system/cpu/cpu2/online` and `cpu3/online`.
     - Caps frequency: `echo 816000 > /sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq`.
     - Sets conservative governor: `echo conservative > /sys/devices/system/cpu/cpufreq/policy0/scaling_governor`.
     - Caps GPU devfreq: `echo 200000000 > /sys/class/devfreq/ff400000.gpu/max_freq`.
     - Logs critical alert: `logger -p daemon.crit "[EMERGENCY] thermal watchdog failed to respawn after 3 attempts. Hardware clamped to failsafe mode."`.
     - Sets `/var/run/thermal_watchdog.status` to `EMERGENCY_FAILSAFE`.

---

## 7. Web UI & REST API Integration

The MixPad web management interface (`mixpad_webd`) surfaces real-time thermal telemetry:

1. **Status Bar Pill (`#pillThermal`)**:
   - Displays real-time SoC temperature (e.g. `SoC: 54.2°C`).
   - Dynamic health dot color:
     - **Green (`.live`)**: $< 60^\circ\text{C}$ (Normal operation).
     - **Yellow (`.warn`)**: $60 - 70^\circ\text{C}$ (Moderate regulation active).
     - **Red (`.err`)**: $\ge 70^\circ\text{C}$ (Critical throttling or failsafe).
   - One-click navigation directly to the Thermal & Watchdog tab.
2. **Dedicated Config Pane Tab ("Thermal & Watchdog")**:
   - **8-Metric Telemetry Grid**: SoC Temp, GPU Temp, Active Throttling Tier, Core Count, Max CPU Freq, Governor, GPU Freq, and Watchdog/Supervisor liveness.
   - **PID Diagnostics Display**: Real-time error $e(t)$, Proportional term, Accumulated Integral term, and Filtered Derivative rate of change.
   - **Interactive Setpoint Controls**: Configurable target temperature ($50-75^\circ\text{C}$), critical threshold, and baseline governor selection.
   - **Emergency Override Controls**: Buttons to trigger immediate emergency failsafe throttling or restore automatic regulation.
3. **REST Endpoints**:
   - `GET /api/thermal`: Returns live thermal status, PID parameters, and supervisor state.
   - `POST /api/thermal`: Accepts JSON payload (`target_temp`, `max_temp`, `governor`, `emergency_override`).

