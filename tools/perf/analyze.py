#!/usr/bin/env python3
"""Summarise one capture directory produced by perf_capture.sh.

usage: analyze.py <capture_dir> [--slider-top PX] [--slider-height PX]

Reports, for the drag window:
  * frames presented, fps and frame-interval percentiles
  * GPU jobs per frame (2 = one clean pass; more means offscreen render passes)
  * CPU per frame for the UI, raster and Mali driver threads, and how long each
    sat runnable but not running (what a CPU quota or a busy neighbour looks like)
  * the busiest other tasks
  * cgroup throttling, core count, governor, temperature
  * touch report rate, and (dimmer page only) how stale the brightness values the
    UI sent were relative to the finger

How frames are counted: the raster thread blocks in an uninterruptible (D state)
kernel wait once per presented frame while it waits for the page flip. Waits
shorter than 2 ms are ignored (they are other, brief kernel waits).

--slider-top/--slider-height describe the dimmer page's fader in panel pixels
(defaults 78 and 230 match lib/main.dart) and are only used for the staleness figure.
"""
import argparse
import collections
import os
import re
import sys

SW = re.compile(r'\s(\d+\.\d+): sched_switch: prev_comm=(.*?) prev_pid=(\d+) prev_prio=\d+ '
                r'prev_state=(\S+) ==> next_comm=(.*?) next_pid=(\d+)')
TS = re.compile(r'\s(\d+\.\d+): (\w+):')


def pctl(xs, q):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(len(xs) * q))] if xs else float('nan')


def load_threads(path):
    gui, tids = None, {}
    for line in open(path):
        p = line.split(None, 2)
        if p[0] == 'GUI':
            gui = p[1]
        elif p[0] == 'TID':
            tids[p[1]] = p[2].strip()
    return gui, tids


def load_touch(path):
    """Returns (reports, window): reports = [(realtime, y)], window = (mono0, mono1) or None."""
    reports, mono = [], []
    for line in open(path):
        p = line.split()
        if not p:
            continue
        if p[0] in ('T', 'H'):
            reports.append((float(p[1]), int(p[3])))
            mono.append(float(p[2]))
        elif p[0] == 'E':
            reports.append((float(p[1]), int(p[4])))
    return reports, ((mono[0], mono[-1]) if mono else None)


def load_counters(path):
    sect, out = None, {'before': {}, 'after': {}}
    for line in open(path):
        p = line.split()
        if not p:
            continue
        if p[0] == '##':
            sect = p[1]
        elif p[0] == 'mode':
            out['mode'] = p[1]
        elif sect:
            key = ' '.join(p[:2]) if p[0] == 'irq' else p[0]
            out[sect][key] = p[2:] if p[0] == 'irq' else p[1:]
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('dir')
    ap.add_argument('--slider-top', type=float, default=78.0)
    ap.add_argument('--slider-height', type=float, default=230.0)
    a = ap.parse_args()
    d = a.dir

    gui, tids = load_threads(os.path.join(d, 'threads.txt'))
    reports, window = load_touch(os.path.join(d, 'touch.log'))
    counters = load_counters(os.path.join(d, 'counters.txt'))
    gui_tids = set(tids)

    # ---- pass over the trace
    last_in, off_at = {}, {}
    oncpu = collections.Counter()       # pid -> seconds on CPU (inside window)
    by_comm = collections.Counter()     # comm -> seconds on CPU (inside window)
    waits = collections.defaultdict(list)  # pid -> [(start, end, state)]
    submits = []
    t_first = t_last = None
    for line in open(os.path.join(d, 'trace.txt'), errors='replace'):
        m = SW.search(line)
        if m:
            t, pc, pp, ps, nc, npid = m.groups()
            t = float(t)
            if t_first is None:
                t_first = t
            t_last = t
            if pp in last_in:
                s = last_in.pop(pp)
                if window is None or (s >= window[0] and t <= window[1]):
                    oncpu[pp] += t - s
                    by_comm[pc if pp not in gui_tids else 'mixpad_gui:' + tids[pp]] += t - s
            if pp in gui_tids:
                off_at[pp] = (t, ps)
            last_in[npid] = t
            if npid in off_at:
                s, st = off_at.pop(npid)
                waits[npid].append((s, t, st))
            continue
        if 'mali_JM_SUBMIT' in line:
            m = TS.search(line)
            if m:
                submits.append(float(m.group(1)))
    if t_first is None:
        sys.exit('no sched_switch events in trace.txt')
    if window is None:
        window = (t_first, t_last)
    w0, w1 = window
    span = w1 - w0
    inwin = lambda t: w0 <= t <= w1

    # ---- identify threads
    ui = next((t for t, n in tids.items() if n == 'io.flutter.ui'), None)
    mali = next((t for t, n in tids.items() if n.startswith('mali-cmar')), None)
    # raster thread: blocks in D once per frame. Flutter 3.0.4 named it after the process; newer engines name it
    # io.flutter.raster (the kernel keeps 15 characters). It is never the main thread.
    cands = [t for t, n in tids.items() if t != gui and (n.startswith('io.flutter.rast') or
             not n.startswith(('io.', 'mali', 'dart', 'Dart')))]
    raster = max(cands, key=lambda t: sum(1 for w in waits[t] if w[2].startswith('D')), default=None)
    if not ui or not raster:
        sys.exit('could not identify the UI/raster threads; see threads.txt')

    flips = [w[1] for w in waits[raster] if w[2].startswith('D') and (w[1] - w[0]) >= 0.002 and inwin(w[1])]
    frames = len(flips)
    gaps = [(b - x) * 1000 for x, b in zip(flips, flips[1:])]
    jobs = sum(1 for t in submits if inwin(t))

    print('capture: %s   mode: %s   drag window: %.2f s' % (d, counters.get('mode', '?'), span))
    print()
    print('FRAMES')
    print('  presented            %d  (%.1f fps)' % (frames, frames / span if span else 0))
    if gaps:
        print('  frame interval ms    p50 %.0f   p90 %.0f   p99 %.0f   max %.0f   (16.7 = 60 fps)'
              % (pctl(gaps, .5), pctl(gaps, .9), pctl(gaps, .99), max(gaps)))
        print('  intervals > 34 ms    %d of %d' % (sum(1 for g in gaps if g > 34), len(gaps)))
    print('  GPU jobs per frame   %.1f  (2 = single pass; each extra pass adds 2)' % (jobs / frames if frames else 0))
    print()
    print('UI PROCESS THREADS      cpu/frame   %core   runnable-wait total   worst')
    for name, tid in (('ui (Dart)', ui), ('raster (Skia)', raster), ('mali driver', mali), ('platform', gui)):
        if not tid:
            continue
        r = [(w[1] - w[0]) * 1000 for w in waits[tid] if w[2].startswith('R') and inwin(w[0])]
        print('  %-20s %6.1f ms  %5.0f%%   %10.0f ms       %5.0f ms'
              % (name, oncpu[tid] * 1000 / frames if frames else 0, oncpu[tid] / span * 100,
                 sum(r), max(r) if r else 0))
    print()
    print('OTHER TASKS (percent of one core during the drag)')
    others = [(c, v) for c, v in by_comm.most_common(40)
              if not c.startswith(('mixpad_gui:', 'swapper', '<idle>', 'touchinject', 'touchrec'))]
    print('  ' + ',  '.join('%s %.1f%%' % (c, v / span * 100) for c, v in others[:10]))
    print()
    print('SYSTEM')
    b, af = counters['before'], counters['after']
    try:
        cb = dict(zip(b['cgroup_userland'][0::2], map(int, b['cgroup_userland'][1::2])))
        ca = dict(zip(af['cgroup_userland'][0::2], map(int, af['cgroup_userland'][1::2])))
        print('  userland cgroup      throttled %d of %d periods, %.0f ms  (UI threads in cgroup: %s)'
              % (ca['nr_throttled'] - cb['nr_throttled'], ca['nr_periods'] - cb['nr_periods'],
                 (ca['throttled_time'] - cb['throttled_time']) / 1e6,
                 af.get('gui_threads_in_userland_cgroup', ['?'])[0]))
    except (KeyError, ValueError, IndexError):
        pass
    print('  cpus online %s   governor %s   gpu %s Hz   soc %.1f C'
          % (af.get('cpus_online', ['?'])[0], af.get('governor', ['?'])[0], af.get('gpu_freq', ['?'])[0],
             int(af.get('soc_temp_mC', ['0'])[0]) / 1000))
    try:
        fb = dict(zip(b['freq_time_in_state'][0::2], map(int, b['freq_time_in_state'][1::2])))
        fa = dict(zip(af['freq_time_in_state'][0::2], map(int, af['freq_time_in_state'][1::2])))
        tot = sum(fa[k] - fb[k] for k in fa) or 1
        print('  cpu freq residency   ' + '  '.join('%d MHz %d%%' % (int(k) // 1000, (fa[k] - fb[k]) * 100 // tot)
                                                     for k in fa if fa[k] - fb[k] > 0))
    except (KeyError, ValueError):
        pass

    # ---- touch
    print()
    print('TOUCH')
    if len(reports) > 1:
        dt = [(y[0] - x[0]) * 1000 for x, y in zip(reports, reports[1:]) if y[0] - x[0] < 0.2]
        print('  reports %d   interval p50 %.1f ms (%.0f Hz)   max %.1f ms'
              % (len(reports), pctl(dt, .5), 1000 / pctl(dt, .5), max(dt)))

    calls = []
    lines = open(os.path.join(d, 'dbus.log'), errors='replace').read().split('\n')
    for i, l in enumerate(lines):
        m = re.search(r'method call time=([\d.]+) .*destination=org\.mixpad\.DimmerCoordinator', l)
        if m and i + 1 < len(lines) and 'uint32' in lines[i + 1]:
            calls.append((float(m.group(1)), int(lines[i + 1].split()[1])))
    calls = [c for c in calls if reports and reports[0][0] <= c[0] <= reports[-1][0]]
    if not calls:
        print('  no SetBrightness calls during the drag (not the dimmer page?): staleness not computed')
        return

    def pct(y):
        travel = a.slider_height - 26.0
        fp = min(max(y - a.slider_top - 13.0, 0.0), travel)
        return max(1, min(100, round(min(max(1.0 - fp / travel, 0.01), 1.0) * 100)))

    ages = []
    for t, v in calls:
        for rt, y in reversed(reports):
            if rt <= t and abs(pct(y) - v) <= 1:
                ages.append((t - rt) * 1000)
                break
    print('  SetBrightness calls  %d  (%.1f per second)' % (len(calls), len(calls) / (reports[-1][0] - reports[0][0])))
    if ages:
        print('  value staleness ms   p50 %.0f   p90 %.0f   max %.0f   (age of the finger position each call carried; %d of %d matched)'
              % (pctl(ages, .5), pctl(ages, .9), max(ages), len(ages), len(calls)))


if __name__ == '__main__':
    main()
