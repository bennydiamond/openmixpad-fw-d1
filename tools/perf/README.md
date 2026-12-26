# MixPad D1 UI performance tooling

Repeatable measurement of the Flutter touch UI on the device: inject (or record) a slider drag, trace the kernel while it happens, and get a one-screen summary of frame rate, render passes, per-thread CPU and what else was competing for the CPU.

Background and the numbers these tools produced are in [`docs/architecture/flutter_ui_performance_guidelines.md`](../../docs/architecture/flutter_ui_performance_guidelines.md).

| File | Runs on | Purpose |
| :--- | :--- | :--- |
| `perf_capture.sh` | host | One command: deploy helpers, run a drag, pull the capture, print the summary |
| `analyze.py` | host | Summarises a capture directory (can be re-run on old captures) |
| `build.sh` | host | Cross-compiles the two Go helpers into `bin/` (static arm64) |
| `touchinject/` | device | Synthesizes a finger drag on `/dev/input/event1` and logs every report |
| `touchrec/` | device | Records real touch reports (for a finger drag) |
| `device/capture.sh` | device | Arms ftrace + `dbus-monitor`, runs the drag, collects counters |

`bin/` and `captures/` are git-ignored. The rest of `tools/` (the flutter-elinux SDK) stays untracked.

## Quick start

Requirements: Go and Python 3 on the host; SSH access to the device with `mixpad_d1_ecdsa` in the repo root; `mixpad_gui` running on the device.

```bash
# Synthetic 5 s drag on the isolated test slider (page 0). Does not touch the lamp.
tools/perf/perf_capture.sh -p 0 baseline

# Same on the real dimmer page (page 1). THE LAMP FOLLOWS THE DRAG; brightness is restored afterwards.
tools/perf/perf_capture.sh -p 1 dimmer

# Faster reversals, longer run (arguments after -- go to touchinject)
tools/perf/perf_capture.sh -p 1 dimmer_fast -- -dur 8s -period 300ms

# Your own finger: the script waits up to 4 minutes for the first touch, then records 12 s
tools/perf/perf_capture.sh -p 1 -f 12 finger1
```

Other options: `-H host` (or `MIXPAD_HOST`), `-k keyfile` (or `MIXPAD_KEY`), `-o dir`. The raw capture is kept in `tools/perf/captures/<label>/`; re-analyse it any time with `tools/perf/analyze.py tools/perf/captures/<label>`.

To compare two builds, run the same command with two labels and compare the summaries. Use synthetic drags for comparisons: finger drags differ too much from run to run.

## Reading the summary

```
FRAMES
  presented            289  (57.9 fps)
  frame interval ms    p50 17   p90 17   p99 33   max 150   (16.7 = 60 fps)
  intervals > 34 ms    1 of 288
  GPU jobs per frame   2.1  (2 = single pass; each extra pass adds 2)

UI PROCESS THREADS      cpu/frame   %core   runnable-wait total   worst
  ui (Dart)               3.8 ms     22%            3 ms           0 ms
  raster (Skia)           3.5 ms     20%           10 ms           1 ms
  mali driver             0.7 ms      4%            2 ms           0 ms
```

| Line | Healthy | What a bad value means |
| :--- | :--- | :--- |
| fps / frame interval | ~58–60 fps, p90 17 ms | Frames are being dropped. Look at the lines below for why. |
| GPU jobs per frame | ~2 | Offscreen render passes: blur, `saveLayer` (`Opacity`, `ShaderMask`), anti-aliased clips. A blurred `BoxShadow` measured ~11. |
| ui cpu/frame | 3–4 ms | Too much Dart work per frame: rebuilding too much, per-event allocation, JSON/IO in the touch path. |
| raster cpu/frame | 3–4 ms | Expensive drawing. Goes with a high jobs-per-frame figure. |
| runnable-wait (total / worst) | tens of ms / a few ms | The thread was ready but not running: a CPU quota (check the cgroup line), too few cores, or a busy neighbour (check OTHER TASKS). |
| OTHER TASKS | every `mixpad_*` daemon in low single digits | A daemon reacting expensively to the drag. `mixpad_webd` + `dbus-daemon` + `mixpad_configd` once reached 28%. |
| userland cgroup | `throttled 0`, `UI threads in cgroup: 0` | The UI is under the 50% CPU quota. It must not be. |
| value staleness (dimmer page) | p50 10–30 ms | Touch input is reaching the Dart code late. |

Notes:
- **How frames are counted.** The raster thread blocks in an uninterruptible kernel wait once per presented frame (the page flip). The analyzer counts those waits (longer than 2 ms) inside the drag window. This is a kernel-side observation and does not rely on the in-app HUD, which under-reports.
- **A single long interval can appear.** Some runs show one interval of 100–150 ms in `max` (seen in one of two otherwise identical test-page runs). A possible cause is the one-off full-screen rebuild when a drag starts (`onDragStateChanged` calls `setState`); this has not been confirmed. Judge smoothness by p90/p99 and the `> 34 ms` count.
- **Value staleness** is only computed when the UI sent `SetBrightness` calls, i.e. on the dimmer page. It matches each call's value to the most recent finger position that maps to it, using the fader geometry in `lib/main.dart` (`--slider-top 78 --slider-height 230`). If the layout changes, pass new values to `analyze.py`.
- **It measures input-to-Dart and frame production, not photons.** There is no measurement of when a given frame's pixels reached the glass.

## What a capture does to the device

- Copies three files to `/tmp/perf_bin` (tmpfs; gone after a reboot).
- Enables four ftrace events (`sched_switch`, `mali_JM_SUBMIT`, `mali_JM_JOB_DONE`, `cpu_frequency`) with a 16 MB per-CPU buffer for the duration, then restores the previous ftrace settings, also on Ctrl-C.
- Runs `dbus-monitor` as an eavesdropping monitor for `SetBrightness` calls for the duration.
- With `-p`, changes the UI page and leaves it there.
- On the dimmer page, the lamp follows the drag; the previous brightness is read first and restored 3 s after release.
- Tracing itself costs a few percent of CPU. Compare captures with captures, not with untraced impressions.

## Recipes without the scripts

All of these run in an SSH session on the device.

### Is the UI CPU-throttled?
```sh
cat /dev/cgroup/cpu/userland/cpu.stat      # run before and after a drag; nr_throttled must not grow
cat /dev/cgroup/cpu/userland/tasks         # must not contain any id from: ls /proc/$(pidof mixpad_gui)/task
cat /sys/devices/system/cpu/online         # expected 0-3
```

### Per-thread CPU of the UI
```sh
P=$(pidof mixpad_gui)
for t in /proc/$P/task/*; do echo "$(cat $t/comm) $(awk '{print $14+$15}' $t/stat)"; done
```
Sample before and after a drag and subtract. Units are ticks: 100 per second per core. `io.flutter.ui` is Dart, the second thread named `mixpad_gui` is the raster thread, `mali-cmar-backe` is the Mali driver.

### Render passes per frame
```sh
cd /sys/kernel/debug/tracing
echo 0 > tracing_on; echo > trace; echo 8192 > buffer_size_kb
echo 1 > events/mali/mali_JM_SUBMIT/enable
echo 1 > tracing_on; sleep 5; echo 0 > tracing_on     # drag during the 5 s
grep -c mali_JM_SUBMIT trace                          # ~600 at 60 fps with one pass per frame
echo 0 > events/mali/mali_JM_SUBMIT/enable; echo > trace; echo 1408 > buffer_size_kb; echo 1 > tracing_on
```

### Does the UI go quiet when idle?
```sh
grep -E "gpu|vop" /proc/interrupts; sleep 10; grep -E "gpu|vop" /proc/interrupts   # counts must not change
```
If they keep climbing with nobody touching the panel, an animation ticker is still running (about 45% of a core).

### Is a daemon over-reacting to the UI?
```sh
top -d 1                                   # while dragging: mixpad_* daemons should stay in low single digits
/oem/mixpad_dbus_stats -dimmer             # look for method calls whose rate tracks the signal rate
dbus-monitor --system "eavesdrop=true,type='method_call'" | grep --line-buffered member=
```

### GPU load and frequency
```sh
cat /sys/class/devfreq/ff400000.gpu/load        # e.g. 7@200000000Hz while dragging
cat /sys/class/devfreq/ff400000.gpu/trans_stat  # frequency changes since boot (none seen so far)
```

### Temperature and CPU frequency
```sh
cat /sys/class/thermal/thermal_zone0/temp                           # milli-degrees C; first passive trip is 70000
cat /sys/devices/system/cpu/cpufreq/policy0/stats/time_in_state     # ticks spent at each frequency
```

### Touch panel rate
`mixpad_touch_stats` (`scripts/shell.sh docker/run.sh make go-mixpad_touch_stats` builds it into `build/arm64/`; the same for `mixpad_dbus_stats`) prints report rate and jitter while you drag. Expected: about 96 Hz, 10 ms spacing.

### Screenshot (to confirm a change did not alter pixels)
```sh
wget -O shot.png http://192.168.1.231/api/screen/capture
```

### Drive the UI without touching it
```sh
gdbus call --system --dest org.mixpad.UI --object-path /org/mixpad/UI --method org.mixpad.UI.SetPage 0
gdbus call --system --dest org.mixpad.UI --object-path /org/mixpad/UI --method org.mixpad.UI.Navigate next
```

## Using the helpers by hand

```sh
# on the device, after copying bin/touchinject there
/tmp/perf_bin/touchinject -hz 100 -dur 5s -period 600ms -y0 110 -y1 260 > /tmp/touch.log
/tmp/perf_bin/touchinject -h          # all options

/tmp/perf_bin/touchrec -dur 10s       # prints one line per real touch report
```

`touchinject` writes multitouch protocol A events, which is what the FT6336 driver emits, so the UI cannot tell them from a finger. X 85 is the horizontal centre of the panel; on both slider pages Y 110–260 stays inside the fader.

## Limits

- The device has ftrace but no `perf`, `strace` or `gdb`, and the Flutter engine is a release build with no VM service, so there is no Dart-level profile (no per-widget build times).
- The raster thread is found heuristically (the non-main thread that blocks once per frame). If the runner or engine changes its threading, check `threads.txt` in the capture.
- Thread and event names are specific to this kernel (4.4, Mali Bifrost `g2p0`).
