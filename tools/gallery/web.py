#!/usr/bin/env python3
"""Takes the gallery's pictures of the web console, the LCD UI editor mostly, in a headless Chromium.

    python3 -I tools/gallery/web.py [--device HOST] [--out DIR]

For these pictures the device gets demo pages and the dev Home Assistant exposes demo entities only; names and
addresses that identify the network are replaced in the browser. Everything is put back at the end. The Wi-Fi and log
tabs are left out: they are made of the owner's own data.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

# isort: off
# `device` puts the e2e helpers on the path, so it comes before them
from device import ROOT, Rig, local_env  # noqa: E402

sys.path.insert(0, str(ROOT / "tests" / "e2e_i18n"))

import capture  # noqa: E402
import scenes  # noqa: E402
from cdp import Browser  # noqa: E402

# isort: on

MAIN = [scenes.light(2), scenes.ro("weather.gallery_partly", 1)]
PAGES = [
    ("climate", [scenes.ha("climate.ecobee", 2, "Bed"), scenes.ha("cover.living_room_window", 1, "Window")]),
    ("sensors", [scenes.ro("sensor.gallery_co2", 2, colors=scenes.BANDS_CO2), scenes.ha("fan.ceiling_fan", 1, "Fan")]),
]
CAMERA = "camera.dev_stream_camera"
BUNDLES = {CAMERA: {"show_on_3u": True, "slots": [{"entity_id": "light.dev_porch_light", "label": "Porch"}]}}
TABS = ["dimmer", "ux", "homeassistant", "voice", "thermal", "system"]  # settings.py takes the update tab

# Run before each picture: replaces what identifies the owner's network in the page's text.
MASK = r"""
(() => {
  const swaps = [
    [/OpenMixPad-[0-9A-F]{6}/gi, 'OpenMixPad-000000'],
    [/openmixpad[_-][0-9a-f]{6}/gi, 'openmixpad-000000'],
    [/\b(192\.168|10\.\d+|172\.(1[6-9]|2\d|3[01]))\.\d+\.\d+\b/g, '192.168.1.50'],
    [/\b([0-9A-F]{2}:){5}[0-9A-F]{2}\b/gi, '00:00:00:00:00:00'],
    [/Instance id: \S+/g, ''],
  ];
  const clean = s => swaps.reduce((t, [a, b]) => t.replace(a, b), s);
  const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  for (let n = walk.nextNode(); n; n = walk.nextNode()) {
    const t = clean(n.nodeValue);
    if (t !== n.nodeValue) n.nodeValue = t;
  }
  // the header's line under the name is the Wi-Fi network's name and the address
  // The page rewrites these as frames arrive, so they are hidden behind stand-ins it does not know.
  for (const [id, text] of [['hdrNetwork', 'MyWiFi • 192.168.1.50'], ['pillWiFiText', 'Wi-Fi: MyWiFi']]) {
    const real = document.getElementById(id);
    if (!real || real.dataset.masked) continue;
    const stand = document.createElement('span');
    stand.textContent = text;
    real.dataset.masked = '1';
    real.style.display = 'none';
    real.after(stand);
  }
  document.querySelectorAll('input, textarea').forEach(e => {
    if (e.type !== 'password') { e.value = clean(e.value); e.placeholder = clean(e.placeholder || ''); }
  });
})()
"""


def shot(b: Browser, out: Path, name: str) -> None:
    """Saves the view as web_<name>.webp; a dialog is cut out of the dimmed page around it."""
    b.eval(MASK)
    png = out / f"web_{name}.png"
    b.screenshot(str(png))
    crop = ["-crop", "570x780+355+60", "+repage"] if name.startswith("dialog_") else []
    subprocess.run(
        ["magick", str(png), *crop, "-define", "webp:lossless=true", str(png.with_suffix(".webp"))], check=True
    )
    png.unlink()
    print(" ", name, flush=True)


def size(b: Browser, width: int, height: int) -> None:
    b.call("Emulation.setDeviceMetricsOverride", width=width, height=height, deviceScaleFactor=1, mobile=False)


def page(ident: str, slots: list) -> dict:
    return {"id": ident, "title": "", "layout": "widgets", "justify": "top", "slots": slots}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--device", default="")
    ap.add_argument("--out", default=str(capture.OUT))
    a = ap.parse_args()
    host = a.device or local_env()["MIXPAD_DEVICE"].split("@")[-1]
    out = Path(a.out)

    rig = Rig(host)
    before = rig.dev.ui_config()
    exposed, controllable = rig.entity_lists()
    used = [s for slots in [MAIN, *(p[1] for p in PAGES)] for s in slots]
    ids = [s["entity_id"] for s in used if not s["entity_id"].startswith("openmixpad.")]
    ids += [CAMERA, "light.dev_porch_light", "switch.decorative_lights", "lock.front_door", "media_player.walkman"]
    created: list[str] = []
    browser = None
    try:
        for entity_id, (state, attrs) in scenes.VIRTUAL.items():
            rig.ha.set_state(entity_id, state, attrs)
            created.append(entity_id)
        capture.use_english(rig)
        domains = capture.controllable_domains()
        rig.set_entity_lists(ids, [i for i in ids if i.split(".")[0] in domains])
        rig.wait_entities(ids)
        rig.dev.set_ui_config(
            {
                "main_page": json.dumps(page("page_0", MAIN)),
                "pages": json.dumps([page(n, s) for n, s in PAGES]),
                "camera_bundles": json.dumps(BUNDLES),
            }
        )
        rig.screen("wake")
        rig.screen("home")
        time.sleep(3)

        browser = Browser(size=(1280, 900))
        browser.goto(f"https://{host}/", wait=3)
        for tab in TABS:
            browser.eval(f"switchTab('{tab}')")
            time.sleep(2)
            shot(browser, out, tab)
        # the editor is long: a tall window shows the screen mirror and the pages together
        size(browser, 1280, 1400)
        browser.eval("switchTab('screen')")
        time.sleep(4)
        shot(browser, out, "editor")
        size(browser, 1280, 900)
        for name, script in (
            ("light", "openWidgetDialog('main', 0)"),
            ("weather", "openWidgetDialog('main', 1)"),
            ("colours", "openWidgetDialog('1', 0)"),
            ("picker", "openWidgetDialog('main', 1); wdStartPicking()"),
        ):
            browser.goto(f"https://{host}/", wait=3)
            browser.eval("switchTab('screen')")
            time.sleep(2)
            browser.eval(script)
            time.sleep(5)
            shot(browser, out, f"dialog_{name}")
    finally:
        if browser:
            browser.close()
        rig.dev.set_ui_config({k: before[k] for k in ("main_page", "pages", "camera_bundles")})
        rig.screen("home")
        rig.set_entity_lists(exposed, controllable)
        for entity_id in created:
            rig.ha.delete_state(entity_id)
        print("restored the pages and the exposed entities", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
