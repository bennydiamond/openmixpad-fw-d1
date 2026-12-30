#!/usr/bin/env python3
"""Takes the pictures of the dimmer, button, SSH access and software update settings, without a device.

    python3 -I tools/gallery/settings.py [--out DIR]

The README's picture of the console is written to the parent of DIR.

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

STATIC = ROOT / "src" / "go" / "mixpad" / "internal" / "webd" / "static"
FILES = {"/": ("index.html", "text/html; charset=utf-8"), "/dark_icon.svg": ("dark_icon.svg", "image/svg+xml")}

THERMAL = {"soc_temp_c": 50.0, "gpu_temp_c": 48.5, "throttle_level": 0, "throttle_tier_name": "Tier 0 (Normal)"}
STATE = {
    "dimmer": {
        "State": True,
        "Mode": "dimmer",
        "Brightness": 25,
        "Curve": "linear",
        "MinOnBrightness": 10,
        "VoltageRms": 119.2,
        "PowerWatts": 11.4,
        "RawConductionStep": 362,
        "DspVersion": "2024-03-05:0x2A",
        "DspRunning": True,
        "AlarmStatus": "ok",
    },
    "button": {"pressed": False, "last_gesture": "none", "mic_hardware_muted": False},
    "config": {
        "dimmer": {
            "name": "Living Room",
            "mode": "dimmer",
            "curve": "linear",  # the one curve the page draws without the device's tables
            "min_step": "150",
            "max_step": "1024",
            "min_on": "10",
            "default_on": "25",
            "default_on_enabled": "false",
            "double_press_brightness": "100",
            "power_on": "restore",
            "fade_on_ms": "200",
            "fade_out_ms": "200",
        },
        "coordinator": {"listen_button": "true", "hold_ramp_enabled": "true"},
        "button": {"click_timeout_ms": "300", "hold_threshold_ms": "400", "hold_tick_ms": "120"},
        "display": {
            "brightness": "80",
            "auto_brightness": "true",
            "night_mode_enabled": "false",
            "night_start": "22:00",
            "night_end": "07:00",
            "night_brightness": "20",
            "button_popup_enabled": "true",
            "button_popup_timeout_sec": "10",
        },
    },
    "system": {
        "hostname": "openmixpad-000000",
        "ssid": "MyWiFi",
        "ip_addr": "192.168.1.50",
        "uptime_sec": 120600,
        "mem_avail_mb": 264,
        "mem_total_mb": 471,
    },
    "sensors": {
        "ambient_light": {"available": True, "illuminance_lux": 211.4, "category": "very_bright", "raw_adc": 2114},
        "system": {"wifi_rssi_dbm": -50, "wifi_signal_pct": 100},
    },
    "thermal": THERMAL,
    "ha": {"associated": True, "connected": True, "instance_name": "Home"},
    "media": {"volume_level": 0.7, "is_volume_muted": False},
}

# What the page asks for. Anything else gets a 404, as from a device without that feature.
ANSWERS = {
    "/api/state": STATE,
    "/api/thermal": THERMAL,
    "/api/wifi/status": {"connected": True, "wpa_state": "COMPLETED", "ssid": "MyWiFi", "ip": "192.168.1.50"},
    "/api/bluetooth": {"available": True, "State": "running", "HAClients": 1},
    "/api/voice/status": {"available": True, "enabled": True, "ha_connected": True, "state": "idle"},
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

# Pictures of the whole console. file, from the output directory: (tab, width, height; no height: down to the page's end)
VIEWS = {
    "web_dimmer.webp": ("dimmer", 1280, 900),
    "web_ux.webp": ("ux", 1280, 900),
    "../web_ui_sample.webp": ("dimmer", 1333, None),
}

# Stands in for the live connection, which this server does not have, so that the page shows it as up.
LIVE = "window.WebSocket = class { constructor() { setTimeout(() => this.onopen(), 0); } close() {} };"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self) -> None:  # noqa: N802 - the name http.server calls
        path = self.path.split("?")[0]
        if path in FILES:
            name, kind = FILES[path]
            self.answer(200, kind, (STATIC / name).read_bytes())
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


def save(browser: Browser, crop: str, target: Path) -> None:
    with tempfile.TemporaryDirectory() as tmp:
        png = Path(tmp) / "page.png"
        browser.screenshot(str(png))
        subprocess.run(
            ["magick", str(png), "-crop", crop, "+repage", "-define", "webp:lossless=true", str(target)], check=True
        )
    print(" ", target.stem, crop, flush=True)


def resize(browser: Browser, width: int, height: int) -> None:
    browser.call("Emulation.setDeviceMetricsOverride", width=width, height=height, deviceScaleFactor=1, mobile=False)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default=str(ROOT / "docs" / "images" / "gallery"))
    out = Path(ap.parse_args().out)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    browser = Browser(size=(1280, 2600))  # tall enough to need no scrolling
    try:
        browser.call("Page.addScriptToEvaluateOnNewDocument", source=LIVE)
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
            save(browser, crop, out / f"{name}.webp")
        for file, (tab, width, height) in VIEWS.items():
            resize(browser, width, height or 900)
            browser.eval(f"switchTab('{tab}')")
            browser.eval("new Promise(done => setTimeout(done, 1500))", await_promise=True)
            if not height:
                height = browser.eval("Math.ceil(document.querySelector('main').getBoundingClientRect().bottom)") + MARGIN
                resize(browser, width, height)
            save(browser, f"{width}x{height}+0+0", out / file)
    finally:
        browser.close()
        server.shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())
