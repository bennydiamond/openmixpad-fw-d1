"""Runs a phase of the colour end-to-end tests and writes its report.

    MIXPAD_WEB_PASSWORD=... python3 -I tests/e2e_colours/run.py --phase 0 [--tier smoke|full] [--device HOST]

Needs the dev Home Assistant (scripts/ha.sh up in openmixpad-ha) and the device. See docs/architecture/widget_colour_rules_e2e_test_plan.md.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import cases as cases_mod  # noqa: E402
import checks  # noqa: E402
import report  # noqa: E402
from devapi import Device  # noqa: E402
from engine import Runner  # noqa: E402
from hapi import ROOT, HomeAssistant  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--phase", type=int, required=True, choices=range(0, 5))
    ap.add_argument("--tier", default="full", choices=("smoke", "full"))
    ap.add_argument("--device", default="192.168.1.231")
    ap.add_argument("--only", default="", help="run only the cases whose id contains this text")
    ap.add_argument("--out", default="")
    a = ap.parse_args()

    out = Path(a.out) if a.out else ROOT / "build" / "e2e" / "colour_rules" / f"phase{a.phase}"
    out.mkdir(parents=True, exist_ok=True)
    ha, dev = HomeAssistant(), Device(a.device)
    ha.login()
    dev.login()
    info = dev.call("GET", "/api/info") or {}
    commit = subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    cases = cases_mod.for_phase(a.phase, a.tier)
    if a.only:
        cases = [c for c in cases if a.only in c.id]
    print(f"phase {a.phase}, tier {a.tier}: {len(cases)} cases, {sum(len(c.steps) for c in cases)} steps", flush=True)

    runner = Runner(ha, dev, out)
    t0 = time.time()
    try:
        runner.setup(cases)
        checks.sample_memory(runner, "before")
        runner.execute(cases)
        checks.sample_memory(runner, "after")
        checks.run_validation(runner, a.phase)
        checks.run_pipeline(runner, "sensor.e2e_pipeline", {"device_class": "battery", "unit_of_measurement": "%"})
        checks.run_dialog_logic(runner)
        checks.sample_memory(runner, "end")
    finally:
        runner.cleanup()
    meta = {
        "phase": a.phase,
        "tier": a.tier,
        "commit": commit,
        "ha_version": ha.version(),
        "device": a.device,
        "device_info": {k: info.get(k) for k in ("version", "build", "hostname") if isinstance(info, dict)},
        "seconds": round(time.time() - t0),
        "date": time.strftime("%Y-%m-%d %H:%M"),
    }
    report.write(out, runner.run, meta)
    res = runner.run.results
    fails = [r for r in res if r.verdict == "fail"]
    bad_checks = [c for c in runner.run.checks if not c[2]]
    print(f"{len(runner.run.checks)} checks, {len(bad_checks)} failed", flush=True)
    print(f"{len(res)} steps: {sum(r.verdict == 'pass' for r in res)} pass, {len(fails)} fail, {sum(r.verdict == 'review' for r in res)} review", flush=True)
    print(f"report: {out / 'report.html'}")
    (out / "results.json").write_text(json.dumps([r.__dict__ | {"preview": r.preview.__dict__, "lcd": r.lcd.__dict__} for r in res], default=str, indent=1))
    return 1 if fails or bad_checks else 0


if __name__ == "__main__":
    sys.exit(main())
