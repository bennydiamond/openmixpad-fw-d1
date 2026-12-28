#!/usr/bin/env python3
"""Takes the gallery's pictures of the SSH access and software update settings, without a device.

    python3 -I tools/gallery/settings.py [--out DIR]

The web console's own page runs in a headless Chromium, and a small server on this PC answers it with made-up data.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests" / "e2e_i18n"))

from cdp import Browser  # noqa: E402

PAGE = ROOT / "src" / "go" / "mixpad" / "internal" / "webd" / "static" / "index.html"

# What the page asks for. Anything else gets a 404, as from a device without that feature.
ANSWERS = {
    "/api/auth/status": {"password_set": True, "authenticated": True},
    "/api/system/ssh": {
        "mode": "keys",
        "damaged": "",
        "applied": True,
        "keys": 1,
        "authorized_keys": "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAI... me@laptop\n",
        "default_password": False,
        "console_password_set": True,
    },
    "/api/update/status": {"current_version": "2026.12.7", "current_version_known": True, "update_check": True},
    "/api/update/components": {"components": []},
}

# name: (tab, the picture's first element, its last element)
SHOTS = {
    "web_ssh": (
        "system",
        "document.getElementById('sshStatusBadge').parentElement.parentElement",
        "document.getElementById('btnSaveSSH').parentElement",
    ),
    "web_update": (
        "update",
        "document.querySelector('#tab-update .card-header')",
        "document.getElementById('checkNowResult').parentElement",
    ),
}
MARGIN = 16


class Handler(BaseHTTPRequestHandler):
    def do_GET(self) -> None:  # noqa: N802 - the name http.server calls
        path = self.path.split("?")[0]
        if path == "/":
            self.answer(200, "text/html; charset=utf-8", PAGE.read_bytes())
        elif path in ANSWERS:
            self.answer(200, "application/json", json.dumps(ANSWERS[path]).encode())
        else:
            self.answer(404, "application/json", b"{}")

    def answer(self, code: int, kind: str, body: bytes) -> None:
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args: object) -> None:
        pass


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default=str(ROOT / "docs" / "images" / "gallery"))
    out = Path(ap.parse_args().out)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    browser = Browser(size=(1280, 2600))  # tall enough to need no scrolling
    try:
        browser.goto(f"http://127.0.0.1:{server.server_port}/", wait=2)
        browser.eval("document.getElementById('toast').style.display = 'none'")
        browser.eval("document.getElementById('cfg_sys_update_check').checked = true; showUpdateChannel()")
        for name, (tab, first, last) in SHOTS.items():
            browser.eval(f"switchTab('{tab}')")
            browser.eval("new Promise(done => setTimeout(done, 1500))", await_promise=True)
            x, y, w, h = browser.eval(
                f"(() => {{ const a = {first}.getBoundingClientRect(), b = {last}.getBoundingClientRect();"
                " return [a.left, a.top, a.width, b.bottom - a.top].map(Math.round); })()"
            )
            crop = f"{w + 2 * MARGIN}x{h + 2 * MARGIN}+{x - MARGIN}+{y - MARGIN}"
            with tempfile.TemporaryDirectory() as tmp:
                png = Path(tmp) / "page.png"
                browser.screenshot(str(png))
                subprocess.run(
                    ["magick", str(png), "-crop", crop, "+repage", "-define", "webp:lossless=true",
                     str(out / f"{name}.webp")], check=True
                )  # fmt: skip
            print(" ", name, crop, flush=True)
    finally:
        browser.close()
        server.shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())
