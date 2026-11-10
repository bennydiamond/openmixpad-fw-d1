#!/bin/sh
# /oem/proc_limits.sh - Central Process Resource Limiter & Priority Supervisor
#
# Enforces:
# 1. CPU Quotas: Mounts cpu cgroup controller and throttles userland apps to <=50% core
# 2. Scheduling Preemption: SSH (nice -15) > Buttons (-10) > WiFi (-5) > Apps (+10)
# 3. OOM Protection: SSH (-1000 immune) > Buttons (-800) > WiFi (-500) > Apps (+300)
# 1. CPU Quotas: Mounts cpu cgroup controller and throttles userland UI to <=50% core
# 2. Scheduling Preemption:
#    Tier 0: SSH / Telnet (nice -15) - Immune
#    Tier 1: Hardware Buttons (nice -10) - Failsafe
#    Tier 2: Wi-Fi Supervisor (nice -5) - Privileged
#    Tier 3: Recovery Daemons (Portal & BLE Improv) (nice 0, unthrottled)
#    Tier 4: Userland UI / Graphics (nice 0, OOM +200, no CPU quota); background helpers via `run` (<=50% CPU cgroup)
# 3. OOM Protection: SSH (-1000) > Buttons (-800) > WiFi (-500) > Recovery (0) > UI (+400)
# 4. Memory Capping: ulimit -v address space caps to abort memory leaks before system lockup
# 5. Flash I/O Protection: ulimit -c 0 to prevent flash wear from core dumps

CGROUP_CPU_DIR="/dev/cgroup/cpu"
USERLAND_CGROUP="$CGROUP_CPU_DIR/userland"

init_resource_limits() {
    # 1. Mount CPU cgroup controller
    if [ ! -d "$CGROUP_CPU_DIR" ]; then
        mkdir -p "$CGROUP_CPU_DIR"
    fi
    if ! mountpoint -q "$CGROUP_CPU_DIR" 2>/dev/null; then
        mount -t cgroup -o cpu,cpuacct cgroup "$CGROUP_CPU_DIR" 2>/dev/null
    fi

    # 2. Configure 50% CPU hard quota for userland group
    # 2. Configure 50% CPU hard quota for Tier 4 userland UI group
    if [ -d "$CGROUP_CPU_DIR" ]; then
        mkdir -p "$USERLAND_CGROUP"
        # 100ms period (100000us), 50ms quota (50000us) -> max 50% of 1 CPU core
        echo 100000 > "$USERLAND_CGROUP/cpu.cfs_period_us" 2>/dev/null
        echo 50000 > "$USERLAND_CGROUP/cpu.cfs_quota_us" 2>/dev/null
    fi
}

set_proc_priority() {
    pid="$1"
    nice_val="$2"
    oom_adj="$3"
    [ -z "$pid" ] && return 1

    renice -n "$nice_val" -p "$pid" >/dev/null 2>&1
    if [ -f "/proc/$pid/oom_score_adj" ]; then
        echo "$oom_adj" > "/proc/$pid/oom_score_adj" 2>/dev/null
    fi
}

# Apply high priority and OOM immunity to critical infrastructure
# Apply high priority and OOM hierarchy to services
protect_critical_services() {
    # Tier 0: Remote Access (SSH, Telnet & USB ADB) - NEVER kill, highest priority
    for p in $(pidof dropbear inetd adbd); do
        set_proc_priority "$p" -15 -1000
    done

    # Tier 1: Hardware Button Daemon / Listener & Dimmer MCU - Failsafes must never stall
    for p in $(pidof mixpad_dimmerd mixpad_btn_daemon btn_listener.sh evtest); do
        set_proc_priority "$p" -10 -800
    done

    # Tier 2: Central Config Daemon & Wi-Fi Failover Supervisor - Privileged management
    for p in $(pidof mixpad_configd wifi_failover.sh); do
        set_proc_priority "$p" -5 -500
    done

    # Tier 3: Userland Button Daemon, Dimmer Coordinator, Energy Daemon, Web Daemon & Recovery Daemons (Captive Portal & BLE Improv)
    for p in $(pidof mixpad_buttond mixpad_dimmer_coordinator mixpad_energyd mixpad_webd mixpad_portal mixpad_ble_improv hostapd dnsmasq); do
        set_proc_priority "$p" 0 0
    done

    # Tier 4: Userland UI & Graphics - Responsive touch priority, sacrificial under severe memory pressure.
    # The touch UI is deliberately NOT placed in the 50% userland CPU cgroup: a 60 fps
    # slider drag needs ~45-70% of one core across its UI, raster and Mali threads, and
    # under the quota it was throttled in more than half of all 100 ms periods (29 fps,
    # stalls up to 50 ms). The quota stays for background helpers started via `run`.
    for p in $(pidof mixpad_gui orvibo-gui); do
        set_proc_priority "$p" 0 200
        if [ -f "$CGROUP_CPU_DIR/cgroup.procs" ] && grep -qx "$p" "$USERLAND_CGROUP/cgroup.procs" 2>/dev/null; then
            echo "$p" > "$CGROUP_CPU_DIR/cgroup.procs" 2>/dev/null
        fi
    done
}

# Launch an untrusted / background userland program inside resource bounds
# Usage: run_userland_limited <vmem_kb> <nice_val> <oom_adj> <command...>
run_userland_limited() {
    max_vmem_kb="$1"; shift
    nice_val="$1"; shift
    oom_adj="$1"; shift

    (
        # Flash I/O protection: disable core dump generation
        ulimit -c 0 2>/dev/null
        # Limit open file descriptors to prevent descriptor exhaustion
        ulimit -n 256 2>/dev/null
        # Enforce virtual memory ceiling if specified
        if [ "$max_vmem_kb" -gt 0 ] 2>/dev/null; then
            ulimit -v "$max_vmem_kb" 2>/dev/null
        fi

        exec nice -n "$nice_val" "$@"
    ) &
    child_pid=$!

    # Place child into throttled CPU cgroup
    if [ -f "$USERLAND_CGROUP/cgroup.procs" ]; then
        echo "$child_pid" > "$USERLAND_CGROUP/cgroup.procs" 2>/dev/null
    fi

    # Set sacrificial OOM score so OOM killer reaps this process first
    if [ -f "/proc/$child_pid/oom_score_adj" ]; then
        echo "$oom_adj" > "/proc/$child_pid/oom_score_adj" 2>/dev/null
    fi
}

case "$1" in
    init)
        init_resource_limits
        protect_critical_services
        ;;
    protect)
        protect_critical_services
        ;;
    run)
        shift
        run_userland_limited "$@"
        ;;
esac

