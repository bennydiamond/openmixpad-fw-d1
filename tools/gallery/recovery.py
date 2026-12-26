#!/usr/bin/env python3
"""Takes the gallery's pictures of the updater and Recovery Mode, without a device.

    python3 -I tools/gallery/recovery.py [--out DIR]

Nothing is updated or recovered. The recovery suite's own programs are built for this PC in the build container:
mixpad_recovery_lcd draws each screen into a file (--dump-ppm), and mixpad_recovery_web serves its page from a
made-up root folder with --no-services, on port 18443 for as long as the pictures take.
"""

from __future__ import annotations

import argparse
import shlex
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests" / "e2e_i18n"))

from cdp import Browser  # noqa: E402

PORT = 18443
NAME = "mixpad-gallery-recovery"
WORK = ROOT / "build" / "host" / "gallery"
IP = "192.168.1.50"
VERSION = "2026.12.20"

SCREENS = {
    "lcd_updating": ["--state", "UPDATING", "--progress", "62", "--msg", "Installing mixpad_webd"],
    "lcd_verifying": ["--state", "VERIFYING", "--msg", "Verifying mixpad_dimmerd"],
    "lcd_restarting": ["--state", "RESTARTING", "--msg", "Checking the new version..."],
    "lcd_recovery": ["--state", "RECOVERY", "--ip", IP],
    "lcd_failed": ["--state", "FAILED", "--ip", IP],
    "lcd_erasing": ["--state", "ERASING"],
    "lcd_restoring": ["--state", "RESTORING"],
    # the button held during boot, after this many milliseconds
    "lcd_button_held": ["--gate-preview", "3000"],
    "lcd_button_countdown": ["--gate-preview", "10000"],
    "lcd_button_armed": ["--gate-preview", "20000"],
}


def container_script() -> str:
    work, src = shlex.quote(str(WORK)), shlex.quote(str(ROOT / "src" / "recovery"))
    cc = f'cc -O1 -std=gnu11 -DMIXPAD_VERSION=\\"{VERSION}\\"'
    lines = [
        "set -e",
        f"w={work}; r={src}",
        f'{cc} -I/usr/include/libdrm -o $w/lcd $r/mixpad_recovery_lcd.c $r/boot_gate.c -ldrm',
        f"{cc} -o $w/mixpad_updater $r/mixpad_updater.c $r/boot_guard.c $r/backup.c $r/pkg_stream.c $r/sha256.c -lz",
        f"{cc} -o $w/mixpad_recovery_web $r/mixpad_recovery_web.c $r/pkg_stream.c $r/sha256.c -lz",
    ]
    for name, args in SCREENS.items():
        lines.append(f"$w/lcd --no-stdin {shlex.join(args)} --dump-ppm $w/{name}.ppm")
    lines += [
        # the made-up device the page reports on
        "d=$w/root",
        "mkdir -p $d/orb_data $d/tmp $d/userdata/cfg",
        f'echo \'{{"version": "{VERSION}"}}\' > $d/userdata/update-manifest.json',
        "for f in ui.json system.json dimmer.json wpa_supplicant.conf; do echo '{}' > $d/userdata/cfg/$f; done",
        f"exec $w/mixpad_recovery_web --recovery --root $d --no-services --port {PORT} --http-port 0 "
        "--status-file $d/tmp/status.json",
    ]
    return "\n".join(lines)


def wait_server(server: subprocess.Popen) -> None:
    for _ in range(600):
        if server.poll() is not None:
            raise SystemExit("the build or the recovery page failed (see above)")
        try:
            urllib.request.urlopen(f"http://127.0.0.1:{PORT}/api/update/status", timeout=1)
            return
        except OSError:
            time.sleep(0.5)
    raise SystemExit("the recovery page did not start")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default=str(ROOT / "docs" / "images" / "gallery"))
    out = Path(ap.parse_args().out)

    WORK.mkdir(parents=True)  # fails on a leftover folder rather than serving what is in it
    # not run_in: the container needs a name, to be stopped by
    run = f"dc --progress quiet run --rm -T --name {NAME} build sh -c {shlex.quote(container_script())}"
    server = subprocess.Popen(["bash", "-c", f". scripts/lib.sh && prepare && {run}"], cwd=ROOT)
    browser = None
    try:
        wait_server(server)
        for name in SCREENS:
            subprocess.run(["magick", str(WORK / f"{name}.ppm"), str(out / f"{name}.png")], check=True)
            print(" ", name, flush=True)
        browser = Browser(size=(1280, 1700))
        browser.goto(f"http://127.0.0.1:{PORT}/", wait=4)
        png = WORK / "recovery.png"
        browser.screenshot(str(png))
        subprocess.run(["magick", str(png), "-define", "webp:lossless=true", str(out / "web_recovery.webp")], check=True)
        print("  web_recovery", flush=True)
    finally:
        if browser:
            browser.close()
        subprocess.run(["docker", "stop", NAME], capture_output=True)
        server.wait(timeout=60)
        subprocess.run(["rm", "-rf", str(WORK)], check=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
