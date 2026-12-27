#!/usr/bin/env python3
"""Takes the gallery's pictures on a real device with the dev Home Assistant (scripts/ha.sh up in openmixpad-ha).

    python3 -I tools/gallery/capture.py [--device HOST] [--only pages,popups,animations,pageturns,local] [--name TEXT]

It replaces the device's first page and what the dev Home Assistant exposes, and puts both back when it ends.
The dimmer output is switched on for the dimmer pictures. Set MIXPAD_WEB_PASSWORD if the device has one.
"""

from __future__ import annotations

import argparse
import ast
import contextlib
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

# isort: off
# `device` puts the e2e helpers on the path, so it comes before them
from device import ROOT, Rig, local_env  # noqa: E402

sys.path.insert(0, str(ROOT / "tests" / "e2e_i18n"))

import pngio  # noqa: E402
import scenes  # noqa: E402
from ha_ws import HAWebSocket  # noqa: E402

# isort: on

OUT = ROOT / "docs" / "images" / "gallery"
# The domains the integration lets the device control (its const.py), read from the source so they cannot drift.
# A checkout of the openmixpad-ha repository, next to this one unless MIXPAD_HA_REPO says otherwise.
HA_REPO = Path(os.environ.get("MIXPAD_HA_REPO", ROOT.parent / "openmixpad-ha"))
CONST = HA_REPO / "custom_components" / "openmixpad" / "const.py"


def use_english(rig: Rig) -> None:
    """The gallery is in English: the dev Home Assistant's language and the LCD's. Both are left that way."""
    ws = HAWebSocket(rig.ha.token)
    try:
        if ws.language() != "en":
            ws.set_language("en")
    finally:
        ws.close()
    if rig.dev.call("GET", "/api/config/locale")["settings"]["language_lcd"] != "en":
        rig.dev.call("PUT", "/api/config/locale", {"language_lcd": "en"})


def controllable_domains() -> set[str]:
    tree = ast.parse(CONST.read_text())
    for node in tree.body:
        if isinstance(node, (ast.Assign, ast.AnnAssign)):
            target = node.targets[0] if isinstance(node, ast.Assign) else node.target
            if getattr(target, "id", "") == "SUPPORTED_CONTROLLABLE_DOMAINS":
                return set(ast.literal_eval(node.value))
    raise RuntimeError(f"no SUPPORTED_CONTROLLABLE_DOMAINS in {CONST}")


BATCH = 20  # entities exposed at once: the device refuses a Home Assistant message over 64 KiB


class Exposer:
    """Exposes the entities a scene needs, a batch at a time."""

    def __init__(self, rig: Rig) -> None:
        self.rig, self.now = rig, []

    def need(self, slots: list[dict], upcoming: list[list[dict]]) -> None:
        wanted = [s["entity_id"] for s in slots if not s["entity_id"].startswith("openmixpad.")]
        if all(i in self.now for i in wanted):
            return
        batch = list(dict.fromkeys(wanted + [d for i in wanted for d in scenes.DEPENDS.get(i, [])]))
        for later in upcoming:
            for s in later:
                eid = s["entity_id"]
                if len(batch) < BATCH and eid not in batch and not eid.startswith("openmixpad."):
                    batch.append(eid)
        domains = controllable_domains()
        self.rig.set_entity_lists(batch, [i for i in batch if i.split(".")[0] in domains])
        self.rig.wait_entities(batch)
        self.now = batch
        time.sleep(3)


def still(rig: Rig, name: str) -> bytes:
    png = rig.shot()
    (OUT / f"{name}.png").write_bytes(png)
    print(" ", name, flush=True)
    return png


def animate(frames: list[tuple[float, bytes]], name: str) -> None:
    """Writes an animated WebP that plays at the speed the frames were taken."""
    if len(frames) < 2:
        raise RuntimeError(f"{name}: only {len(frames)} frames")
    merged: list[list] = []  # [png, hundredths of a second]
    gaps = [b[0] - a[0] for a, b in zip(frames, frames[1:], strict=False)]
    gaps.append(sum(gaps) / len(gaps))
    for (_, png), gap in zip(frames, gaps, strict=True):
        delay = max(1, round(gap * 100))
        if merged and merged[-1][0] == png:
            merged[-1][1] += delay
        else:
            merged.append([png, delay])
    with tempfile.TemporaryDirectory() as tmp:
        cmd = ["magick", "-loop", "0"]
        for i, (png, delay) in enumerate(merged):
            path = Path(tmp) / f"{i:04}.png"
            path.write_bytes(png)
            cmd += ["-delay", f"{delay}x100", str(path)]
        cmd += ["-define", "webp:lossless=true", "-define", "webp:method=6", str(OUT / f"{name}.webp")]
        subprocess.run(cmd, check=True)
    print(
        f"  {name}: {len(frames)} frames, {len(merged)} distinct, {(OUT / f'{name}.webp').stat().st_size // 1024} kB",
        flush=True,
    )


def record(rig: Rig, name: str, seconds: float, actions: list[tuple[float, str]] | None = None) -> None:
    proc, _ = rig.burst(seconds)
    t0 = time.time()
    for at, command in actions or []:
        time.sleep(max(0.0, at - (time.time() - t0)))
        rig.screen(command)
    animate(rig.frames(proc), name)


def cards(png: bytes) -> list[pngio.Box]:
    return pngio.find_cards(pngio.decode(png), 14)


def long_press(rig: Rig, box: pngio.Box) -> None:
    rig.screen("long_press", (box.x0 + box.x1) // 2, (box.y0 + box.y1) // 2)
    time.sleep(1.8)


CAMERA_STILL = "/config/www/real.jpg"  # what camera.dev_stream_camera serves
CONTAINER = "mixpad-ha-dev-1"


@contextlib.contextmanager
def drawn_camera():
    """The dev camera serves a drawing while the pictures are taken: its own still is a real photograph."""
    with tempfile.TemporaryDirectory() as tmp:
        kept, drawn = Path(tmp) / "kept.jpg", Path(tmp) / "drawn.jpg"
        subprocess.run(["docker", "cp", f"{CONTAINER}:{CAMERA_STILL}", str(kept)], check=True, capture_output=True)
        subprocess.run(["magick", str(Path(__file__).with_name("driveway.svg")), str(drawn)], check=True)
        subprocess.run(["docker", "cp", str(drawn), f"{CONTAINER}:{CAMERA_STILL}"], check=True, capture_output=True)
        try:
            yield
        finally:
            subprocess.run(["docker", "cp", str(kept), f"{CONTAINER}:{CAMERA_STILL}"], check=True, capture_output=True)


def prepare_states(rig: Rig) -> None:
    rig.service("media_player", "media_play", "media_player.walkman")
    rig.service("light", "turn_on", "light.kitchen_lights", brightness_pct=70, rgb_color=[255, 147, 41])
    rig.service("switch", "turn_on", "switch.decorative_lights")
    rig.service("fan", "turn_on", "fan.ceiling_fan", percentage=67)
    rig.service("cover", "set_cover_position", "cover.living_room_window", position=70)
    rig.service("lock", "lock", "lock.front_door")
    rig.service("scene", "turn_on", "scene.scene1_on")
    rig.service("timer", "start", "timer.kitchen", duration="00:05:00")
    options = next(x for x in rig.ha.states() if x["entity_id"] == "select.speed")["attributes"]["options"]
    rig.service("select", "select_option", "select.speed", option=min(options, key=len))


def pages(rig: Rig, ex: Exposer, wanted: str) -> None:
    todo = [p for p in scenes.PAGES if wanted in p[0]]
    for i, (name, _, _, slots) in enumerate(todo):
        ex.need(slots, [p[3] for p in todo[i + 1 :]])
        rig.show(slots)
        time.sleep(3.0)
        still(rig, f"page_{name}")


def popups(rig: Rig, ex: Exposer, wanted: str) -> None:
    todo = [p for p in scenes.POPUPS if wanted in p[0]]
    for n, (name, _, slots, count) in enumerate(todo):
        ex.need(slots, [p[2] for p in todo[n + 1 :]])
        rig.show(slots)
        time.sleep(2.5)
        boxes = cards(rig.shot())
        if not boxes:
            print("  no card for", name)
            continue
        long_press(rig, boxes[0])
        for i in range(count):
            still(rig, f"popup_{name}_{i + 1}")
            if i + 1 < count:
                rig.screen("next")
                time.sleep(1.2)
        rig.screen("home")
        time.sleep(0.8)


def animations(rig: Rig, ex: Exposer, wanted: str) -> None:
    todo = [a for a in scenes.ANIMATIONS if wanted in a[0]]
    for n, (name, _, slots, seconds) in enumerate(todo):
        ex.need(slots, [a[2] for a in todo[n + 1 :]])
        rig.show(slots)
        time.sleep(3.0)
        record(rig, f"anim_{name}", seconds)
    if wanted in "popup":
        ex.need([ha_thermostat()], [])
        rig.show([ha_thermostat()])
        time.sleep(2.5)
        box = cards(rig.shot())[0]
        proc, _ = rig.burst(8)
        time.sleep(1.5)
        long_press(rig, box)
        for command in ("next", "next", "home"):
            rig.screen(command)
            time.sleep(1.3)
        animate(rig.frames(proc), "anim_popup")


def pageturns(rig: Rig, ex: Exposer, wanted: str) -> None:
    """Each popup with more than one page, stepping through them."""
    slots_of = {name: slots for name, _, slots, _ in scenes.POPUPS}
    todo = [t for t in scenes.PAGE_TURNS if wanted in t[0]]
    for n, (name, _, steps) in enumerate(todo):
        ex.need(slots_of[name], [slots_of[t[0]] for t in todo[n + 1 :]])
        rig.show(slots_of[name])
        time.sleep(2.5)
        long_press(rig, cards(rig.shot())[0])
        # a popup closes after 12 s without a touch, so the steps are kept close together
        actions = [(1.0 + 1.1 * i, command) for i, command in enumerate(steps)]
        record(rig, f"turn_{name}", 1.0 + 1.1 * len(steps), actions)
        rig.screen("home")
        time.sleep(0.8)


def ha_thermostat() -> dict:
    return scenes.ha("climate.ecobee", 3, "Bedroom")


def set_mode(rig: Rig, mode: str) -> None:
    """Dimmer or switch, saved and applied, as the web console does it: the screen follows the saved setting."""
    rig.dev.call("PUT", "/api/config/dimmer", {"mode": mode})
    rig.dev.call("POST", "/api/dimmer", {"mode": mode})


def restore_dimmer(rig: Rig, mode: str, brightness: str) -> None:
    """Puts the mode and the remembered level back, and checks: a lamp left in the wrong mode must not go unnoticed."""
    for _ in range(3):
        time.sleep(1.5)  # let the last change settle
        set_mode(rig, mode)
        rig.dev.call("PUT", "/api/config/dimmer", {"brightness": brightness})
        time.sleep(1.5)
        now = rig.dev.call("GET", "/api/dimmer")
        if now["Mode"] == mode and not now["State"]:
            return
    raise RuntimeError(f"could not restore the dimmer: {now['Mode']}, on={now['State']}")


def level(rig: Rig, percent: int) -> None:
    rig.dev.call("POST", "/api/dimmer", {"state": "on", "brightness_pct": percent} if percent else {"state": "off"})


def local(rig: Rig, ex: Exposer, wanted: str) -> None:
    """The device's own dimmer, in both modes. The lamp is lit for these, then left off in its first mode."""
    before = rig.dev.call("GET", "/api/config/dimmer")["settings"]
    others = [scenes.ro("sensor.gallery_temperature", 1), scenes.ha("cover.living_room_window", 1, "Window"),
              scenes.ro("weather.gallery_windy", 1)]  # fmt: skip
    try:
        set_mode(rig, "switch")
        for name, percent in (("switch_on", 100), ("switch_off", 0)):
            level(rig, percent)
            rig.show([scenes.light(3)])
            time.sleep(4.0)
            still(rig, f"local_{name}")
        set_mode(rig, "dimmer")
        for name, percent, slots in (
            ("dimmer_on", 65, [scenes.light(3)]),
            ("dimmer_off", 0, [scenes.light(3)]),
            ("2u", 65, [scenes.light(2), others[0]]),
            ("1u", 40, [scenes.light(1), others[1], others[2]]),
        ):
            level(rig, percent)
            if len(slots) > 1:
                ex.need(others, [])
            rig.show(slots)
            time.sleep(4.0)
            png = still(rig, f"local_{name}")
            if name == "2u":
                long_press(rig, cards(png)[0])
                still(rig, "popup_dimmer_1")
                time.sleep(7.0)  # the dimmer popup closes by itself
        level(rig, 15)
        rig.show([scenes.light(3)])
        time.sleep(4.0)
        proc, _ = rig.burst(6)
        time.sleep(1.0)
        # up and down in small steps, so the slider is seen to move
        for percent in [*range(15, 101, 5), *range(100, 14, -5)]:
            level(rig, percent)
            time.sleep(0.08)
        animate(rig.frames(proc), "anim_dimmer")
    finally:
        level(rig, 0)
        restore_dimmer(rig, before["mode"], before["brightness"])


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--device", default="", help="address (default: MIXPAD_DEVICE in scripts/local.env)")
    ap.add_argument("--only", default="pages,popups,animations,pageturns,local")
    ap.add_argument("--name", default="", help="only the pictures whose name contains this text")
    a = ap.parse_args()

    rig = Rig(a.device or local_env()["MIXPAD_DEVICE"].split("@")[-1])
    OUT.mkdir(parents=True, exist_ok=True)

    main_page = rig.dev.ui_config()["main_page"]
    exposed, controllable = rig.entity_lists()
    created: list[str] = []
    try:
        for entity_id, (state, attrs) in scenes.VIRTUAL.items():
            rig.ha.set_state(entity_id, state, attrs)
            created.append(entity_id)
        use_english(rig)
        prepare_states(rig)
        time.sleep(2)
        wanted = a.only.split(",")
        ex = Exposer(rig)
        with drawn_camera():
            for key, step in (
                ("pages", pages),
                ("popups", popups),
                ("animations", animations),
                ("pageturns", pageturns),
                ("local", local),
            ):
                if key in wanted:
                    print(key, flush=True)
                    step(rig, ex, a.name)
    finally:
        rig.dev.set_ui_config({"main_page": main_page})
        rig.screen("home")
        rig.set_entity_lists(exposed, controllable)
        for entity_id in created:
            rig.ha.delete_state(entity_id)
        rig.service("timer", "cancel", "timer.kitchen")
        print("restored the first page and the exposed entities", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
