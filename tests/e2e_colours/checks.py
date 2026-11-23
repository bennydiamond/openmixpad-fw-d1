"""The checks that are not one widget in one state: validation, the preview pipeline, the live LCD, the dialog's logic."""

from __future__ import annotations

import hashlib
import subprocess
import time
from pathlib import Path
from typing import Any

import pngio
from engine import Runner, check, page_json

ROOT = Path(__file__).resolve().parents[2]


def _slot(entity: str, colors: dict[str, Any] | None, size: str = "small", **extra: Any) -> dict[str, Any]:
    s: dict[str, Any] = {"widget_type": "sensor", "size": size, "entity_id": entity}
    if colors is not None:
        s["colors"] = colors
    s.update(extra)
    return s


def validation_cases(phase: int) -> list[tuple[str, dict[str, Any], bool]]:
    """(name, slot, accepted): what the preview endpoint (the same validator as saving) must say."""
    two = [{"color": "emerald"}, {"at": 12, "color": "rose"}]
    out: list[tuple[str, dict[str, Any], bool]] = [
        ("bands: one band", _slot("sensor.t", {"bands": [{"color": "rose"}]}), True),
        ("bands: six bands", _slot("sensor.t", {"bands": [{"color": "sky"}] + [{"at": i, "color": "sky"} for i in range(1, 6)]}), True),
        ("bands: negative and decimal at", _slot("sensor.t", {"bands": [{"color": "sky"}, {"at": -5.5, "color": "rose"}]}), True),
        ("bands: no bands", _slot("sensor.t", {"bands": []}), False),
        ("bands: seven bands", _slot("sensor.t", {"bands": [{"color": "sky"}] + [{"at": i, "color": "sky"} for i in range(1, 7)]}), False),
        ("bands: first band has at", _slot("sensor.t", {"bands": [{"at": 1, "color": "sky"}]}), False),
        ("bands: later band has no at", _slot("sensor.t", {"bands": [{"color": "sky"}, {"color": "rose"}]}), False),
        ("bands: at equal to the one before", _slot("sensor.t", {"bands": [{"color": "sky"}, {"at": 5, "color": "rose"}, {"at": 5, "color": "amber"}]}), False),
        ("bands: at decreasing", _slot("sensor.t", {"bands": [{"color": "sky"}, {"at": 5, "color": "rose"}, {"at": 2, "color": "amber"}]}), False),
        ("bands: empty colour", _slot("sensor.t", {"bands": [{"color": ""}]}), False),
        ("bands: default is not a colour", _slot("sensor.t", {"bands": [{"color": "default"}]}), False),
        ("bands: unknown colour", _slot("sensor.t", {"bands": [{"color": "neon_green"}]}), False),
        ("bands: huge at", _slot("sensor.t", {"bands": [{"color": "sky"}, {"at": 1e300, "color": "rose"}]}), False),
        ("colors on the local light", {"widget_type": "main_switch", "size": "small", "colors": {"bands": two}}, False),
        ("colors on a climate widget type", {"widget_type": "climate", "size": "small", "entity_id": "sensor.t", "colors": {"bands": two}}, False),
        ("colors with neither bands nor states", _slot("sensor.t", {"tint": True}), False),
        ("malformed colors", _slot("sensor.t", {"bands": "x"}), False),
    ]
    if phase >= 1:
        out += [
            ("states: binary sensor on and off", _slot("binary_sensor.d", {"states": {"on": "rose", "off": "emerald"}}), True),
            ("states: hex colour and tint", _slot("binary_sensor.d", {"states": {"on": "#FF6600"}, "tint": True}), True),
            ("states: update installing", _slot("update.u", {"states": {"installing": "sky"}}), True),
            ("states: enum sensor option", _slot("sensor.m", {"states": {"charging": "emerald", "Fully Charged": "sky"}}), True),
            ("states: unavailable is never coloured", _slot("binary_sensor.d", {"states": {"unavailable": "rose"}}), False),
            ("states: unknown is never coloured", _slot("binary_sensor.d", {"states": {"unknown": "rose"}}), False),
            ("states: not a state of the domain", _slot("binary_sensor.d", {"states": {"open": "rose"}}), False),
            ("states: on a number", _slot("number.n", {"states": {"on": "rose"}}), False),
            ("states: bands on a binary sensor", _slot("binary_sensor.d", {"bands": [{"color": "sky"}]}), False),
            ("states: default is not a colour", _slot("binary_sensor.d", {"states": {"on": "default"}}), False),
            ("states: unknown colour", _slot("binary_sensor.d", {"states": {"on": "neon"}}), False),
            ("states: source without bands", _slot("binary_sensor.d", {"states": {"on": "rose"}, "source": "state"}), False),
            ("states: more than 16", _slot("sensor.m", {"states": {f"s{i}": "sky" for i in range(17)}}), False),
        ]
    if phase >= 2:
        out += [
            ("cards: lock states", _slot("lock.l", {"states": {"locked": "emerald", "jammed": "#FF0000"}}), True),
            ("cards: alarm states", _slot("alarm_control_panel.a", {"states": {"armed_custom_bypass": "amber", "triggered": "rose"}}), True),
            ("cards: media player states", _slot("media_player.m", {"states": {"standby": "sky", "buffering": "amber"}}), True),
            ("cards: person other zone", _slot("person.p", {"states": {"home": "emerald", "other": "sky"}}), True),
            ("cards: device tracker other zone", _slot("device_tracker.d", {"states": {"other": "sky"}}), True),
            ("cards: camera states", _slot("camera.c", {"states": {"recording": "rose"}}), True),
            ("cards: calendar on", _slot("calendar.c", {"states": {"on": "amber"}}), True),
            ("cards: a state the domain does not have", _slot("lock.l", {"states": {"on": "rose"}}), False),
            ("cards: a zone name instead of other", _slot("person.p", {"states": {"work": "rose"}}), False),
            ("cards: unavailable on a lock", _slot("lock.l", {"states": {"unavailable": "rose"}}), False),
            ("cards: tint on a card of its own", _slot("lock.l", {"states": {"locked": "rose"}, "tint": True}), False),
            ("cards: bands on a cover (a later phase)", _slot("cover.c", {"bands": [{"color": "sky"}]}), False),
            ("cards: weather is never coloured", _slot("weather.w", {"states": {"sunny": "rose"}}), False),
            ("cards: image is not coloured", _slot("image.i", {"states": {"idle": "rose"}}), False),
        ]
    if phase >= 3:
        out += [
            ("readings: climate current temperature", _slot("climate.c", {"bands": [{"color": "sky"}, {"at": 20, "color": "rose"}], "source": "current_temperature"}), True),
            ("readings: climate target temperature", _slot("climate.c", {"bands": [{"color": "sky"}], "source": "temperature"}), True),
            ("readings: climate action and mode", _slot("climate.c", {"states": {"heating": "rose", "heat": "amber"}}), True),
            ("readings: fan percentage", _slot("fan.f", {"bands": [{"color": "sky"}], "source": "percentage"}), True),
            ("readings: humidifier humidity", _slot("humidifier.h", {"bands": [{"color": "sky"}], "source": "current_humidity"}), True),
            ("readings: water heater temperature", _slot("water_heater.w", {"bands": [{"color": "sky"}], "source": "temperature"}), True),
            ("readings: cover position", _slot("cover.c", {"bands": [{"color": "sky"}], "source": "current_position"}), True),
            ("readings: valve position", _slot("valve.v", {"bands": [{"color": "sky"}], "source": "current_position"}), True),
            ("readings: air quality carbon dioxide", _slot("air_quality.a", {"bands": [{"color": "sky"}], "source": "carbon_dioxide"}), True),
            ("readings: bands need a source on a climate", _slot("climate.c", {"bands": [{"color": "sky"}]}), False),
            ("readings: state is not a number on a climate", _slot("climate.c", {"bands": [{"color": "sky"}], "source": "state"}), False),
            ("readings: a reading the cover does not have", _slot("cover.c", {"bands": [{"color": "sky"}], "source": "tilt"}), False),
            ("readings: source without bands", _slot("fan.f", {"states": {"on": "rose"}, "source": "percentage"}), False),
            ("readings: tint on a climate", _slot("climate.c", {"states": {"heating": "rose"}, "tint": True}), False),
            ("readings: a mode on a fan", _slot("fan.f", {"states": {"heating": "rose"}}), False),
            ("readings: weather has no colour rules", _slot("weather.w", {"bands": [{"color": "sky"}], "source": "temperature"}), False),
        ]
    if phase >= 4:
        out += [
            ("special: geo location bands on the distance", _slot("geo_location.g", {"bands": [{"color": "sky"}, {"at": 10, "color": "rose"}]}), True),
            ("special: geo location alert level", _slot("geo_location.g", {"states": {"Emergency Warning": "rose", "Advice": "sky"}}), True),
            ("special: geo location level and bands and tint", _slot("geo_location.g", {"bands": [{"color": "sky"}], "states": {"Advice": "rose"}, "tint": True}), True),
            ("special: geo location unavailable level", _slot("geo_location.g", {"states": {"unavailable": "rose"}}), False),
            ("special: geo location reading", _slot("geo_location.g", {"bands": [{"color": "sky"}], "source": "magnitude"}), False),
            ("special: todo open, overdue and done", _slot("todo.t", {"states": {"open": "sky", "overdue": "rose", "done": "emerald"}}), True),
            ("special: todo is not a Home Assistant state", _slot("todo.t", {"states": {"needs_action": "rose"}}), False),
            ("special: todo has no bands", _slot("todo.t", {"bands": [{"color": "sky"}]}), False),
            ("special: todo has no tint", _slot("todo.t", {"states": {"done": "rose"}, "tint": True}), False),
            ("special: weather has no states", _slot("weather.w", {"states": {"sunny": "rose"}}), False),
            ("special: weather has no bands", _slot("weather.w", {"bands": [{"color": "sky"}]}), False),
            ("special: weather keeps its accent", {"widget_type": "sensor", "size": "medium", "entity_id": "weather.w", "accent": "violet"}, True),
        ]
    return out


def run_validation(r: Runner, phase: int) -> None:
    for name, slot, accepted in validation_cases(phase):
        status, png, err = r.dev.preview(slot)
        ok = (status == 200) if accepted else (status == 400)
        check(r.run, "validation", name, ok, f"HTTP {status}" + (f": {err[:120]}" if err and not ok else ""))


def _card(png: bytes) -> tuple[pngio.Image, pngio.Box] | None:
    img = pngio.decode(png)
    boxes = pngio.find_cards(img, 40)
    return (img, boxes[0]) if boxes else None


def run_pipeline(r: Runner, entity: str, attrs: dict[str, Any]) -> None:
    """The preview path: an entity on no page, an unlisted one, quick successive previews, delete, and the live LCD."""
    g = "preview pipeline"
    dev = r.dev
    # an entity that exists in Home Assistant and is exposed, but is on no page, is drawn with its state
    # Home Assistant streams the changes of the entities that are on a page only; an entity on none is as it was when the
    # catalogue was last pushed, so the person presses Refresh in the entity picker, and so does this test.
    r.ha.set_state(entity, "75", attrs)
    dev.call("POST", "/api/ha/request_entities", {})
    fresh = dev.wait_state(entity, "75")
    check(r.run, g, "Refresh in the picker brings the state of an entity on no page", fresh)
    time.sleep(0.8)
    bands = [{"color": "emerald"}, {"at": 50, "color": "rose"}]
    st, png, err = dev.preview(_slot(entity, {"bands": bands}, "medium"))
    m = None
    if png and (c := _card(png)):
        m = pngio.measure(c[0], c[1], 2.0)
    want = (0xFB, 0x71, 0x85)
    check(r.run, g, "an entity on no page is drawn with its state", bool(m and m.glyph and pngio.dist(m.glyph, want) < 45), f"HTTP {st} {err}"[:120])
    # an entity that is not exposed is drawn as unlisted (rose card), not as an error
    st, png, err = dev.preview(_slot("sensor.e2e_not_exposed", None, "medium"))
    ok = False
    if png and (c := _card(png)):
        mm = pngio.measure(c[0], c[1], 2.0)
        ok = bool(mm.glyph and pngio.dist(mm.glyph, want) < 45)
    check(r.run, g, "an entity that is not exposed is drawn as unlisted", ok, f"HTTP {st} {err}"[:120])
    # several previews in quick succession: the last one wins
    for i, (low, high) in enumerate([("sky", "amber"), ("violet", "cyan"), ("emerald", "rose")]):
        dev.call("POST", "/api/screen/preview", {"slot": _slot(entity, {"bands": [{"color": low}, {"at": 50, "color": high}]}, "small")})
    png = dev.call("GET", "/api/screen/preview", raw=True)
    ok = False
    if png and (c := _card(png)):
        mm = pngio.measure(c[0], c[1], 2.0)
        ok = bool(mm.glyph and pngio.dist(mm.glyph, want) < 45)  # 75 is in the last request's high band: rose
    check(r.run, g, "quick successive previews leave the last one", ok)
    # delete removes the picture
    dev.call("DELETE", "/api/screen/preview")
    res = dev.call("GET", "/api/screen/preview", raw=True)
    check(r.run, g, "DELETE removes the picture", not res)
    # the live LCD is untouched by a run of previews. A page that changes by itself (a name that scrolls) would hide that, so a
    # plain static widget is on the screen for this check.
    dev.set_ui_config({"main_page": page_json([{"widget_type": "sensor", "size": "small", "entity_id": entity, "title": "pipeline"}])})
    dev.home()
    dev.wake()
    time.sleep(3)
    before = dev.shot()
    time.sleep(0.5)
    before = dev.shot()
    for _ in range(8):
        dev.preview(_slot(entity, {"bands": bands, "tint": True}, "large"))
    time.sleep(0.5)
    after = dev.shot()
    a, b = pngio.decode(before), pngio.decode(after)
    diff = sum(1 for y in range(a.h) for x in range(0, a.w, 2) if a.px(x, y) != b.px(x, y))
    check(r.run, g, "the live LCD is untouched by previews", diff == 0, f"{diff} sampled pixels differ; " + hashlib.sha1(before).hexdigest()[:8])
    r.ha.delete_state(entity) if entity not in r.created else None


def run_dialog_logic(r: Runner) -> None:
    script = ROOT / "tests" / "e2e_colours" / "dialog_logic.js"
    if not script.exists():
        check(r.run, "dialog", "the dialog's colour logic (node)", False, "dialog_logic.js is missing")
        return
    res = subprocess.run(["node", str(script)], capture_output=True, text=True, timeout=60)
    check(r.run, "dialog", "the dialog's colour logic (node)", res.returncode == 0, (res.stdout + res.stderr).strip()[-200:])


def sample_memory(r: Runner, label: str) -> None:
    from devapi import gui_rss_kb

    r.run.memory_kb.append((label, gui_rss_kb()))
