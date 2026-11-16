#!/usr/bin/env python3
"""Turns a soak run (tools/soak/soak.sh) into a report: does anything leak?

    analyze.py RUN_DIR > RUN_DIR/report.md

The question for each process is the same: after a warm-up, does its resident memory keep growing? It is answered with the
growth in kB over the stimulus phase (median of the last samples against the median of the samples a warm-up after the
stimulus began) and the least-squares slope in MB per hour, next to the same numbers for the baseline phase (no stimulus).
Also reported: restarts (a pid change), unreachable gaps, OOM lines, pstore dumps, thread and open-file counts, system memory,
/tmp and the syslog size, temperature, and whether /oem stayed read-only.
"""
import csv
import os
import statistics
import sys
import time

PROCS = ["mixpad_gui", "mixpad_webd", "mixpad_configd", "mixpad_uid", "mixpad_dimmerd", "mixpad_energyd",
         "mixpad_thermald", "mixpad_dimmer_coordinator", "mixpad_buttond", "mixpad_btn_daemon"]
WARMUP_BASE = 10 * 60      # seconds ignored at the start of the baseline
WARMUP_STIM = 20 * 60      # seconds ignored at the start of the stimulus phase
FLAT_KB = 3 * 1024         # growth over the stimulus phase under this is "flat"
FLAT_SLOPE_MB_H = 0.5


def load(run):
    rows, header, unreachable = [], None, []
    with open(os.path.join(run, "samples.csv")) as f:
        reader = csv.reader(f)
        header = next(reader)
        for r in reader:
            if len(r) >= 2 and r[1] == "UNREACHABLE":
                unreachable.append(int(r[0]))
            elif len(r) == len(header):
                rows.append(dict(zip(header, r)))
    return header, rows, unreachable


def phases(run):
    p = {}
    path = os.path.join(run, "phases.txt")
    if os.path.exists(path):
        for line in open(path):
            k, v = line.split()
            p[k] = int(v)
    return p


def num(row, key):
    try:
        return float(row[key])
    except (KeyError, ValueError):
        return 0.0


def slope_mb_per_hour(points):
    """Least-squares slope of (t seconds, kB) points, in MB per hour."""
    if len(points) < 3:
        return None
    ts = [t for t, _ in points]
    vs = [v for _, v in points]
    mt, mv = statistics.mean(ts), statistics.mean(vs)
    den = sum((t - mt) ** 2 for t in ts)
    if den == 0:
        return None
    return sum((t - mt) * (v - mv) for t, v in points) / den * 3600 / 1024


def window(series, lo, hi):
    return [(t, v) for t, v in series if lo <= t < hi and v > 0]


def med(points):
    vals = [v for _, v in points]
    return statistics.median(vals) if vals else None


def fmt_kb(v):
    return "n/a" if v is None else "%.1f MB" % (v / 1024)


def fmt_slope(s):
    return "n/a" if s is None else "%+.2f MB/h" % s


def main():
    run = sys.argv[1]
    _, rows, unreachable = load(run)
    ph = phases(run)
    if not rows:
        print("# Soak report\n\nNo samples.")
        return
    t0 = int(num(rows[0], "t"))
    t1 = int(num(rows[-1], "t"))
    base0 = ph.get("baseline_start", t0)
    stim0 = ph.get("stimulus_start")
    stim1 = ph.get("settle_start", ph.get("restore_start", t1))
    settle1 = ph.get("restore_start", t1)

    def clock(t):
        return time.strftime("%F %T", time.localtime(t))

    out = []
    out.append("# Soak report\n")
    out.append("- Run: `%s`" % os.path.basename(os.path.abspath(run)))
    out.append("- From %s to %s (%.1f h), %d samples, %d unreachable" % (clock(t0), clock(t1), (t1 - t0) / 3600, len(rows), len(unreachable)))
    if stim0:
        out.append("- Baseline %s to %s, stimulus %s to %s, settling to %s" % (
            clock(base0), clock(stim0), clock(stim0), clock(stim1), clock(settle1)))
    else:
        out.append("- No stimulus phase was reached (the run was too short).")

    # ---- per process
    out.append("\n## Resident memory\n")
    out.append("| process | start | end | peak (HWM) | baseline slope | stimulus slope | stimulus growth | restarts | threads | open files |")
    out.append("| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- | :--- |")
    verdicts = {}
    for n in PROCS:
        series = [(int(num(r, "t")), num(r, n + "_rss")) for r in rows]
        live = [(t, v) for t, v in series if v > 0]
        if not live:
            out.append("| %s | not running | | | | | | | | |" % n)
            continue
        pids = [int(num(r, n + "_pid")) for r in rows if num(r, n + "_pid") > 0]
        restarts = sum(1 for a, b in zip(pids, pids[1:]) if a != b)
        hwm = max(num(r, n + "_hwm") for r in rows)
        thr = [int(num(r, n + "_thr")) for r in rows if num(r, n + "_thr") > 0]
        fds = [int(num(r, n + "_fds")) for r in rows if num(r, n + "_fds") > 0]
        base_end = stim0 if stim0 else t1
        b = window(series, base0 + WARMUP_BASE, base_end)
        s = window(series, (stim0 or t1) + WARMUP_STIM, stim1) if stim0 else []
        growth = None
        if len(s) >= 6:
            first = med(s[:max(3, len(s) // 20)])
            last = med(s[-max(3, len(s) // 20):])
            growth = last - first
        sl_b, sl_s = slope_mb_per_hour(b), slope_mb_per_hour(s)
        verdicts[n] = (growth, sl_s, restarts)
        out.append("| %s | %s | %s | %s | %s | %s | %s | %d | %d to %d | %d to %d |" % (
            n, fmt_kb(live[0][1]), fmt_kb(live[-1][1]), fmt_kb(hwm), fmt_slope(sl_b), fmt_slope(sl_s),
            "n/a" if growth is None else "%+.1f MB" % (growth / 1024), restarts,
            min(thr), max(thr), min(fds), max(fds)))

    # ---- verdict
    out.append("\n## Verdict\n")
    g = verdicts.get("mixpad_gui")
    if g is None:
        out.append("- The UI was not running.")
    elif g[0] is None:
        out.append("- UI: not enough stimulus-phase samples to judge.")
    else:
        # Growing needs both: real growth over the phase and a steady slope. A slope alone, over a short window, is noise
        # (a 2 hour run read +0.54 MB/h while the process ended smaller than it began).
        flat = g[0] < FLAT_KB or (g[1] is not None and g[1] < FLAT_SLOPE_MB_H)
        out.append("- **UI (mixpad_gui): %s.** Growth over the stimulus phase %+.1f MB, slope %s (growing means at least %.0f MB and at least %.1f MB/h)." % (
            "FLAT" if flat else "GROWING", g[0] / 1024, fmt_slope(g[1]), FLAT_KB / 1024, FLAT_SLOPE_MB_H))
    growing = [n for n, (gr, sl, _) in verdicts.items()
               if n != "mixpad_gui" and gr is not None and gr >= FLAT_KB and (sl is None or sl >= FLAT_SLOPE_MB_H)]
    out.append("- Other processes growing past the same threshold: %s." % (", ".join(growing) if growing else "none"))
    restarted = [n for n, (_, _, r) in verdicts.items() if r]
    out.append("- Restarts (a pid change): %s." % (", ".join("%s x%d" % (n, verdicts[n][2]) for n in restarted) if restarted else "none"))

    # ---- the system
    def col(key, conv=float):
        return [conv(num(r, key)) for r in rows]

    out.append("\n## System\n")
    ma = col("memavail")
    out.append("- MemAvailable: start %.0f MB, end %.0f MB, lowest %.0f MB" % (ma[0] / 1024, ma[-1] / 1024, min(ma) / 1024))
    tmp = col("tmp_used")
    out.append("- /tmp used: start %.1f MB, end %.1f MB, highest %.1f MB" % (tmp[0] / 1024, tmp[-1] / 1024, max(tmp) / 1024))
    msg = col("messages")
    out.append("- Syslog (/tmp/messages): start %.0f kB, end %.0f kB" % (msg[0] / 1024, msg[-1] / 1024))
    temps = [x / 1000 for x in col("temp") if x > 0]
    if temps:
        out.append("- SoC temperature: lowest %.1f C, highest %.1f C" % (min(temps), max(temps)))
    out.append("- Load average: median %.2f, highest %.2f" % (statistics.median(col("load")), max(col("load"))))
    oem = sorted(set(r["oem"] for r in rows))
    out.append("- /oem mount seen as: %s" % ", ".join(oem))
    out.append("- OOM lines in the kernel log: %d at the start, %d at the end; pstore dumps: %d at the start, %d at the end (more at the end means a crash)" % (
        int(col("oom")[0]), int(col("oom")[-1]), int(col("pstore")[0]), int(col("pstore")[-1])))
    if unreachable:
        gaps, run_start, prev = [], unreachable[0], unreachable[0]
        for t in unreachable[1:]:
            if t - prev > 150:
                gaps.append((run_start, prev))
                run_start = t
            prev = t
        gaps.append((run_start, prev))
        out.append("- Unreachable: %d samples in %d gap(s): %s" % (
            len(unreachable), len(gaps), "; ".join("%s to %s" % (time.strftime("%T", time.localtime(a)), time.strftime("%T", time.localtime(b))) for a, b in gaps[:8])))
    ups = col("uptime")
    resets = sum(1 for a, b in zip(ups, ups[1:]) if b < a)
    out.append("- Device reboots seen (uptime went backwards): %d" % resets)

    out.append("\n## Files\n")
    out.append("`samples.csv` (one row a minute), `snapshots.txt` (where the UI's memory is, hourly), `events.log`, `phases.txt`, `final/`.")
    print("\n".join(out))


if __name__ == "__main__":
    main()
