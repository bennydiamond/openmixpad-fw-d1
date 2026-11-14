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
TIER 1  Hardware failsafe      nice -10  OOM -800    mixpad_btn_daemon / btn_listener.sh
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
runs a **5-second keepalive loop** that respawns Dropbear, telnet and the USB `adbd` if any is missing.

- Each tick does one process-table scan. After a respawn the loop re-applies `nice -15` and
  `oom_score_adj -1000` through `proc_limits.sh protect`; otherwise it does that once a minute.
- Do not put per-tick `pidof` chains or `protect` back into the loop. It runs above the UI's priority,
  and doing so cost 23–37% of a core for about a second every 5 seconds, which showed up as periodic UI
  hitches.
- Telnet is served through `inetd` and a small wrapper, because BusyBox on this device has no
  `telnetd`. Why the wrapper reads 27 bytes first is explained in
  [`provisioning_and_hardening.md`](provisioning_and_hardening.md) (Step 4.2).

## CPU cores and governor

`system_init.sh` keeps all four cores online and selects the `interactive` governor. Why this departs
from the stock firmware (which offlined two cores), and the caveat that it is only bench-validated, are
in [`provisioning_and_hardening.md`](provisioning_and_hardening.md) (section 5.2). Thermal control beyond
the kernel's trip points is in [`thermal_watchdog_and_governor.md`](thermal_watchdog_and_governor.md).
