# Process Priorities & Resource Limits

This document owns how the device keeps itself reachable and responsive: the five priority tiers, the
CPU and memory limits, the watchdog that keeps remote access alive, and the CPU core and governor
settings. Other documents link here instead of repeating it.

Everything is set up by `services/proc_limits.sh`, started early in boot by
`services/S50dropbear` and then by `services/system_init.sh` and `services/user_services.sh`.
The boot order itself is in [`provisioning_and_hardening.md`](provisioning_and_hardening.md).

## The five tiers

```text
TIER 0  Remote access          nice -15  OOM -1000   dropbear (SSH, 22), emergency telnet (23)
TIER 1  Hardware failsafe      nice -10  OOM -800    btn_listener.sh (mixpad_btn_daemon: real-time, OOM -1000, set by itself)
TIER 2  Network supervisor     nice  -5  OOM -500    wifi_failover.sh
TIER 3  Recovery services      nice   0  OOM    0    mixpad_portal (32 MB cap), mixpad_ble_improv (48 MB cap),
                                                     hostapd, dnsmasq
TIER 4  Userland UI            nice   0  OOM +200    mixpad_gui (Flutter): no CPU quota
                               nice +10  OOM +400    mixpad_drm_view: 64 MB cap, at most 50% of one core
```

Tier 0 is immune to the out-of-memory killer, so root access survives memory pressure. Tier 4 is the
first thing sacrificed. Recovery services (tier 3) rank above the UI so pairing and the captive portal
stay fast.

## Resource limits (`proc_limits.sh`)

1. **CPU.** `/dev/cgroup/cpu/userland` sets `cpu.cfs_quota_us = 50000` per 100000 µs period, for
   helpers started through `proc_limits.sh run` (for example `mixpad_drm_view daemon`). The Flutter UI
   is deliberately **not** in this cgroup: a 60 fps slider drag needs more than half a core, and under
   the quota it dropped to about 29 fps. The measurements are in
   [`flutter_ui_performance_guidelines.md`](flutter_ui_performance_guidelines.md).
2. **Flash wear.** `ulimit -c 0` disables core dumps for every userland daemon.
3. **Memory ceilings** (`ulimit -v` in the launching subshell): screen orchestrator 64 MB
   (`65536`), captive portal 32 MB (`32768`), BLE Improv 48 MB (`49152`).

## Keeping remote access alive

`services/S50dropbear` starts SSH and the emergency telnet console at boot step `S50`, right after
`dhcpcd` and before `S98_lunch_init`, so they do not depend on anything that can fail later. It then
runs a **5-second keepalive loop** that respawns Dropbear, telnet and the USB `adbd` if any is missing. The same loop arms and kicks the hardware watchdog (see "When the system hangs").

- The loop itself runs at nice -15 with OOM score -1000, set by `S50dropbear` as it starts it, and what it
  respawns inherits both.
- A tick starts no process but `sleep`: it checks the listening Dropbear (the pid in
  `/var/run/dropbear.pid`), `inetd` and `adbd` by reading `/proc/PID/stat` with the shell's own `read`.
  Only when one fails does it look further (the sockets listening on port 22, or a scan of `/proc`, also
  with `read`) and respawn what is missing. Dropbear is checked through its pid file because its SSH
  sessions are forks with the same name, adopted by init when the listener dies: a session left running
  must not keep a dead listener from being respawned, as it did when the loop looked for the name.
- After a respawn the loop re-applies the tiers through `proc_limits.sh protect`; otherwise it does that
  once a minute. `protect` runs at nice 0, and renices only a process whose nice value differs.
- Do not put per-tick `pidof` chains, process scans or `protect` back into the loop. It runs above the
  UI's priority, and doing so cost 23–37% of a core for about a second every 5 seconds, which showed up as
  periodic UI hitches.
- Telnet is served through `inetd` and a small wrapper, because BusyBox on this device has no
  `telnetd`. Why the wrapper reads 27 bytes first is explained in
  [`provisioning_and_hardening.md`](provisioning_and_hardening.md) (Step 4.2).

## When the system hangs

What recovers the device when something stops, and how:

| Failure | What recovers it |
| :--- | :--- |
| The UI, `mixpad_webd` or another daemon dies or hangs | The watchdog in `user_services.sh` restarts it; three quick failures send the device to Recovery Mode |
| SSH or telnet dies | The keepalive loop above respawns it within 5 seconds |
| The UI uses too much memory | The kernel's OOM killer kills it first (it runs at `oom_score_adj` 200, see below) and the watchdog restarts it |
| A kernel panic or oops | `kernel.panic=10` and `kernel.panic_on_oops=1` (set first thing in `S98_lunch_init`): the device reboots 10 seconds later |
| A hang without a panic, or the loop below dying | The **hardware watchdog**: the SoC resets about 30 seconds after the last kick |
| The same panic or reset at every boot (a boot loop) | Nothing yet: each of the above starts the next boot. Designed in [`boot_loop_recovery_and_factory_reset.md`](boot_loop_recovery_and_factory_reset.md) (a count of failed boots, read from pstore and written only after a failure; Recovery Mode after 5) |

**The hardware watchdog.** `/dev/orb-watchdog` has a 30-second window: writing `start` arms it, `kick` feeds it and
`stop` disarms it (these are the words Orvibo's own `monitor` used). The keepalive loop in `S50dropbear` arms it on its
first tick and kicks it on every tick, 5 seconds apart. That loop is the owner on purpose: it starts at `S50`, before
anything that can fail later; it runs at nice -15 with OOM immunity, so it keeps running when the UI and the rest are
starving; and if it cannot run at all, which is exactly a hung system, the reset follows. Feeding the watchdog from the UI
or from `mixpad_webd` would only detect those programs hanging, and `user_services.sh` already does that. Do not add
conditions that stop the kicks for a reason other than "the system is not running"; that is how a reboot loop starts.
`S98_lunch_init` used to write `stop` to the device at every boot; it no longer does.

- **Way out of a reboot loop or for maintenance:** while the file `/oem/watchdog.off` exists, the loop does not arm the
  watchdog (and disarms it if it was armed). Create it from SSH (`mount -o remount,rw /oem`, `touch`, `sync`) within the
  first 30 seconds after a boot, or at any time while the device is up.
- `S50dropbear stop` disarms it; `start` and `restart` arm it again on the next tick.
- Tested on 2026-11-15: with the loop killed (`kill -9`), the device stopped answering after about 39 seconds and
  was answering again after about 58, with no kernel dump (it is a hardware reset). A panic triggered with
  `echo c > /proc/sysrq-trigger` (sysrq has to be enabled first) rebooted the device 18 seconds later. Both came
  back to a normal UI, one watchdog and all services.

**The UI is killable.** `oom_score_adj` is inherited. A UI started from an SSH session (a dev deploy, a restart by hand)
inherits Dropbear's -1000 and is immune to the OOM killer until `proc_limits.sh protect` sets it to 200, up to a minute
later. So every place that launches the UI (`user_services.sh`, `wifi_failover.sh`, `deploy/dev-push.sh`) now writes 200
to `/proc/self/oom_score_adj` before it executes the runner. With that, a UI whose memory balloons is killed first and
restarted: a test that grew it by 80 MB per second was killed at about 400 MB within 6 seconds, restarted at the normal
72 MB, and no other process was touched.

**What happened on 2026-11-15.** A memory test, with the UI started by hand from an SSH session, ran the UI at
-1000. The OOM killer could not kill it, so it killed everything else it could find (the daemons, `wpa_supplicant`,
`ntpd`, `dhcpcd`) until nothing was killable, and the kernel panicked. With no automatic reboot after a panic, the
screen kept its last frame, the network and Bluetooth were gone, and the 30-second button hold (a userland script)
did nothing; only cutting the power recovered it. Repeating the test gave the same panic once more, which this time
rebooted by itself, and the kernel's record of it (the pstore files in `/sys/fs/pstore`, which survive a reboot and are
plain text) showed every kill. Memory cannot be capped by the kernel on this device: the kernel has no memory cgroup
(`/proc/cgroups` lists only `cpuset`, `cpu`, `cpuacct`, `devices` and `freezer`). A cap on the Dart heap
(`old-gen-heap-size`, backend patch 0004) did not limit the test and is not used.

**The 30-second button hold.** The goal: hold the button for 30 seconds and the device reboots, whatever state it is in.
No software can promise that literally, so it is layered, and each layer covers a different failure:

| Failure | What reboots the device |
| :--- | :--- |
| The UI or any daemon runs away, the system is slow or thrashing | `mixpad_btn_daemon`: one small program at real-time priority, memory locked, OOM score -1000, reading the button directly and calling `reboot(2)` itself; `sync` gets 3 seconds in a child. Measured with all four cores saturated by 8 busy loops: the reboot came exactly 5.0 s after a 5-second test hold |
| That program is gone or broken | The shell path (`btn_listener.sh` and the timer in `power-key.sh`), which is OOM -1000 and does the same |
| The kernel panics | `kernel.panic=10`: the kernel reboots itself after 10 seconds |
| The kernel hangs without a panic | The hardware watchdog: the SoC resets about 30 seconds after the last kick |
| Nothing in the SoC runs at all (power or hardware fault) | Nothing in software. The button is wired to the SoC and to an analog mic-mute latch only, not to a reset line, so power has to be cut |

It failed on 2026-11-15 because the kernel had panicked (no automatic reboot was configured, and no userland can answer a
dead kernel). Two weaknesses of the shell path were fixed at the same time. `proc_limits.sh protect` uses `pidof`, which
does not match shell scripts, so `btn_listener.sh` (and so the timer) ran at OOM score 0 instead of the documented -800
(`wifi_failover.sh` and `thermal_supervisor.sh` were in the same state, at 0 instead of -500 and -800, until
`proc_limits.sh` was given `script_pids`, which finds scripts by their command line): `btn_listener.sh` sets -1000 on
itself. A second old bug went with it: BusyBox `renice -n` adds to the current nice value, so every `protect` run lowered
the priorities again, down to -20; `set_proc_priority` now sets them, and they hold at the documented tiers. And the timer called `logger` and a blocking `sync` before it rebooted: it now writes to `/dev/kmsg`,
gives `sync` 3 seconds in the background, and runs `reboot -f`.

Tested on 2026-11-15 with a virtual button (`/dev/uinput`) and a 5-second hold: a full hold fires at 5.0 s, a release
after 3 s does nothing, the same under full CPU load, the program recovers when an input device vanishes, and without
`-n` it reboots the device itself, which came back healthy. The same was done with the shell timer by calling
`power-key.sh` directly. A physical 30-second press of the real button, done afterwards (2026-11-15), restarted the unit.

## CPU cores and governor

`system_init.sh` keeps all four cores online and selects the `interactive` governor. Why this departs
from the stock firmware (which offlined two cores), and the caveat that it is only bench-validated, are
in [`provisioning_and_hardening.md`](provisioning_and_hardening.md) (section 5.2). Thermal control beyond
the kernel's trip points is in [`thermal_watchdog_and_governor.md`](thermal_watchdog_and_governor.md).
