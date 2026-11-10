#!/bin/sh
# Device-side capture for one drag. Run by ../perf_capture.sh; can also be run by hand.
#
#   capture.sh inject <label> [touchinject args...]   synthetic drag
#   capture.sh finger <label> [seconds]               wait for a real touch, then record
#
# Needs /tmp/perf_bin/touchinject and /tmp/perf_bin/touchrec.
# Writes /tmp/perf_<label>/: trace.txt (ftrace), dbus.log (SetBrightness calls with
# values), touch.log (injected or recorded reports), threads.txt, counters.txt.
# Restores ftrace settings (tracing_on, buffer size, clock) on exit.

MODE=$1; LABEL=$2
[ -n "$MODE" ] && [ -n "$LABEL" ] || { echo "usage: $0 inject|finger <label> [args]" >&2; exit 2; }
shift 2
BIN=/tmp/perf_bin
OUT=/tmp/perf_$LABEL
T=/sys/kernel/debug/tracing
EVENTS="sched/sched_switch mali/mali_JM_SUBMIT mali/mali_JM_JOB_DONE power/cpu_frequency"

GUI=$(pidof mixpad_gui | awk '{print $1}')
[ -n "$GUI" ] || { echo "mixpad_gui is not running" >&2; exit 1; }
[ -d "$T" ] || { echo "ftrace not available at $T" >&2; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"

counters() {
    echo "## $1"
    echo "cgroup_userland $(tr '\n' ' ' < /dev/cgroup/cpu/userland/cpu.stat 2>/dev/null)"
    n=0; for t in $(ls /proc/$GUI/task); do grep -q -x "$t" /dev/cgroup/cpu/userland/tasks 2>/dev/null && n=$((n + 1)); done
    echo "gui_threads_in_userland_cgroup $n"
    echo "cpus_online $(cat /sys/devices/system/cpu/online)"
    echo "governor $(cat /sys/devices/system/cpu/cpufreq/policy0/scaling_governor)"
    echo "gpu_freq $(cat /sys/class/devfreq/ff400000.gpu/cur_freq 2>/dev/null)"
    echo "soc_temp_mC $(cat /sys/class/thermal/thermal_zone0/temp)"
    echo "freq_time_in_state $(tr '\n' ' ' < /sys/devices/system/cpu/cpufreq/policy0/stats/time_in_state)"
    grep -E "gpu|vop|fts_ts" /proc/interrupts | awk '{s=0; for (i=2; i<=NF && $i ~ /^[0-9]+$/; i++) s+=$i; print "irq", $NF, s}'
}

ORIG_ON=$(cat $T/tracing_on); ORIG_KB=$(cat $T/buffer_size_kb | awk '{print $1}'); ORIG_CLOCK=$(sed 's/.*\[\(.*\)\].*/\1/' $T/trace_clock)
restore() {
    echo 0 > $T/tracing_on
    for e in $EVENTS; do echo 0 > $T/events/$e/enable; done
    echo > $T/trace
    echo "$ORIG_KB" > $T/buffer_size_kb
    echo "$ORIG_CLOCK" > $T/trace_clock
    echo "$ORIG_ON" > $T/tracing_on
    [ -n "$DM" ] && kill "$DM" 2>/dev/null
}
trap restore EXIT INT TERM

echo 0 > $T/tracing_on; echo > $T/trace
echo 16384 > $T/buffer_size_kb
echo mono > $T/trace_clock
for e in $EVENTS; do echo 1 > $T/events/$e/enable; done

dbus-monitor --system "eavesdrop=true,type='method_call',member='SetBrightness'" > "$OUT/dbus.log" 2>&1 &
DM=$!
sleep 0.5
counters before > "$OUT/counters.txt"

case "$MODE" in
inject)
    echo 1 > $T/tracing_on
    $BIN/touchinject "$@" > "$OUT/touch.log" || exit 1
    ;;
finger)
    SECS=${1:-12}
    echo "Waiting up to 4 minutes for a touch; then recording ${SECS}s. Drag now." >&2
    R=$($BIN/touchrec -first -wait 240s)
    [ "$R" = "TOUCH" ] || { echo "no touch seen ($R)" >&2; exit 3; }
    echo 1 > $T/tracing_on
    $BIN/touchrec -dur "${SECS}s" > "$OUT/touch.log"
    ;;
*)
    echo "unknown mode $MODE" >&2; exit 2 ;;
esac

sleep 0.7
echo 0 > $T/tracing_on
counters after >> "$OUT/counters.txt"
cat $T/trace > "$OUT/trace.txt"

{
    echo "GUI $GUI"
    for t in /proc/$GUI/task/*; do echo "TID ${t##*/} $(cat $t/comm)"; done
} > "$OUT/threads.txt"
echo "mode $MODE" >> "$OUT/counters.txt"
echo "captured $(wc -l < "$OUT/trace.txt") trace lines in $OUT"
