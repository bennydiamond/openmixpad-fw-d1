"""Runs scenarios: for each one, the same widget is checked in the dialog's preview and on the real LCD."""

from __future__ import annotations

import json
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pngio
from devapi import Device
from hapi import HomeAssistant
from pngio import Rgb

PREVIEW_SCALE = 2.0  # the preview is 340x640 for the 170x320 page
LCD_SCALE = 1.0

NAMED: dict[str, Rgb] = {
    "amber": (0xFF, 0x95, 0x00),
    "sky": (0x38, 0xBD, 0xF8),
    "emerald": (0x34, 0xD3, 0x99),
    "rose": (0xFB, 0x71, 0x85),
    "violet": (0xA7, 0x8B, 0xFA),
    "cyan": (0x22, 0xD3, 0xEE),
}
PLAIN_FILL: Rgb = (0x16, 0x16, 0x16)
PLAIN_OUTLINE: Rgb = (0x26, 0x26, 0x26)
WEIGHT = {"small": 1, "medium": 2, "large": 3}


def colour_rgb(name: str) -> Rgb:
    n = name.strip().lower()
    return NAMED[n] if n in NAMED else pngio.hex_to_rgb(n)


@dataclass
class Expect:
    """What a view must show. `glyph` is a colour name or hex, "baseline" (the same as without any setting), or None
    (not checked). `tint` is True (the card takes the glyph colour), False (the plain card), "baseline" or None."""

    glyph: str | None = None
    tint: bool | str | None = None
    # For a card that paints its colour as a fill, an outline or a glyph (the cards of their own): `where` is a colour that
    # must show somewhere on the card, `absent` are colours that must show nowhere on it.
    where: str | None = None
    absent: tuple[str, ...] = ()


@dataclass
class Step:
    label: str
    state: str
    expect: Expect
    attrs: dict[str, Any] | None = None  # replaces the entity's attributes for this step (an update being installed)


@dataclass
class Case:
    id: str
    group: str
    entity_id: str
    entity_attrs: dict[str, Any]
    slot: dict[str, Any]  # the widget as saved (with `colors`), without entity_id
    steps: list[Step]
    rule_less: dict[str, Any] | None = None  # the same widget without the setting, for "baseline"
    real: bool = False  # a real entity of the dev Home Assistant: it is only read, never created, driven or deleted


@dataclass
class ViewResult:
    verdict: str  # pass, fail, review
    detail: str
    glyph: Rgb | None = None
    fill: Rgb | None = None
    outline: Rgb | None = None
    picture: str = ""


@dataclass
class StepResult:
    case: str
    group: str
    step: str
    state: str
    slot: dict[str, Any]
    expect: dict[str, Any]
    preview: ViewResult
    lcd: ViewResult
    cross: str  # pass, fail or ""
    verdict: str
    seconds: float = 0.0


@dataclass
class Run:
    results: list[StepResult] = field(default_factory=list)
    page_saves: int = 0
    render_ms: list[float] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    checks: list[tuple[str, str, bool, str]] = field(default_factory=list)  # (group, name, passed, detail)
    memory_kb: list[tuple[str, int]] = field(default_factory=list)


def _near(a: Rgb, b: Rgb, tol: float) -> bool:
    return pngio.dist(a, b) <= tol


def _flat(a: Rgb, b: Rgb, tol: int) -> bool:
    return all(abs(a[i] - b[i]) <= tol for i in range(3))


def _same_hue(a: Rgb, b: Rgb) -> bool:
    """Whether two outline colours are of the same colour (cosine of the angle between them), or both grey."""
    ca, cb = pngio.chroma(a) >= 24, pngio.chroma(b) >= 24
    if not ca and not cb:
        return True
    if ca != cb:
        return False
    # Anti-aliasing mixes the grey of the card into a thin line or small text, so the grey part (the smallest channel) is
    # taken off before the angle is measured.
    a = tuple(x - min(a) for x in a)  # type: ignore[assignment]
    b = tuple(x - min(b) for x in b)  # type: ignore[assignment]
    dot = sum(a[i] * b[i] for i in range(3))
    return dot / ((sum(x * x for x in a) ** 0.5) * (sum(x * x for x in b) ** 0.5) or 1) >= 0.985


def judge(m: pngio.Metrics, expect: Expect, baseline: pngio.Metrics | None, lcd: bool) -> tuple[str, str]:
    """Compares measurements with an expectation: ("pass" | "fail" | "review", why)."""
    gtol, ftol = (60, 12) if lcd else (42, 8)
    problems: list[str] = []
    glyph_want: Rgb | None = None
    if expect.glyph == "baseline":
        glyph_want = baseline.glyph if baseline else None
    elif expect.glyph:
        glyph_want = colour_rgb(expect.glyph)
    review = False

    def shows(colour: str, every: bool = False) -> bool:
        want = colour_rgb(colour)
        # `every`: any colour cluster of the card counts (a card has several: the icon, a status line, badges). The check
        # that a colour is absent looks at the dominant one only, so a blended edge cannot give a false alarm.
        found = list(m.glyphs) if every else ([m.glyph] if m.glyph is not None and m.glyph_px >= (6 if lcd else 20) else [])
        if any(_same_hue(g, want) if lcd else _near(g, want, gtol) for g in found):
            return True
        return any(pngio.chroma(p) >= 24 and _same_hue(p, want) for p in (m.fill, m.outline))

    if expect.where and not shows(expect.where, every=True):
        problems.append(f"{expect.where} is not shown on the card (glyph {m.glyph}, fill {m.fill}, outline {m.outline})")
    for colour in expect.absent:
        if shows(colour):
            problems.append(f"{colour} is shown on a card where no colour was set for this state")
            break
    if expect.glyph is not None:
        if glyph_want is None and expect.glyph == "baseline":
            if baseline is None:
                review = True
            elif m.glyph is not None and m.glyph_px >= (6 if lcd else 20):
                problems.append(f"coloured glyph {m.glyph} where the card without a setting has none")
        elif glyph_want is None:
            pass
        elif m.glyph is None or m.glyph_px < (6 if lcd else 20):
            problems.append(f"no coloured glyph found (wanted {glyph_want})")
        elif not (_same_hue(m.glyph, glyph_want) if lcd else _near(m.glyph, glyph_want, gtol)):
            # On the panel thin text and small icons are anti-aliased, so only their colour (hue) is compared there; the
            # preview, drawn at twice the size, is compared exactly.
            problems.append(f"glyph {m.glyph}, wanted {glyph_want}")
    if expect.tint is not None:
        if expect.tint == "baseline":
            same_outline = baseline is not None and (
                _same_hue(m.outline, baseline.outline) if lcd else _flat(m.outline, baseline.outline, ftol)
            )
            if baseline is None or not (_flat(m.fill, baseline.fill, ftol) and same_outline):
                problems.append(f"card {m.fill}/{m.outline} differs from the card without a setting")
        elif expect.tint:
            base = glyph_want or (colour_rgb(expect.glyph) if expect.glyph and expect.glyph != "baseline" else None)
            if base is None:
                review = True
            else:
                fill = pngio.blend(base, 0.14)
                outline = pngio.blend(base, 0.75, over=fill)
                if not _flat(m.fill, fill, ftol):
                    problems.append(f"fill {m.fill}, wanted {fill}")
                # On the panel the 1 px border is anti-aliased, so only its colour (hue) is compared, not its brightness.
                if not (_same_hue(m.outline, outline) if lcd else _flat(m.outline, outline, ftol + 8)):
                    problems.append(f"outline {m.outline}, wanted {outline}")
        else:
            if not _flat(m.fill, PLAIN_FILL, ftol) and not _flat(m.fill, (0x16, 0x16, 0x1A), ftol):
                problems.append(f"fill {m.fill} is not the plain card")
            if pngio.chroma(m.outline) >= 24:
                problems.append(f"outline {m.outline} is coloured on a card that must be plain")
    if problems:
        return "fail", "; ".join(problems)
    if review:
        return "review", "nothing to compare with"
    return "pass", ""


def page_json(slots: list[dict[str, Any]]) -> str:
    return json.dumps({"id": "e2e", "title": "", "layout": "widgets", "justify": "top", "slots": slots}, separators=(",", ":"))


def pack_pages(cases: list[Case]) -> list[list[Case]]:
    """Groups cases into pages of at most three units, keeping their order."""
    pages: list[list[Case]] = []
    for c in sorted(cases, key=lambda c: -WEIGHT[c.slot["size"]]):
        w = WEIGHT[c.slot["size"]]
        for p in pages:
            if sum(WEIGHT[x.slot["size"]] for x in p) + w <= 3 and len(p) < 3:
                p.append(c)
                break
        else:
            pages.append([c])
    return pages


class Runner:
    def __init__(self, ha: HomeAssistant, dev: Device, out: Path, log: Callable[[str], None] = print) -> None:
        self.ha, self.dev, self.out, self.log = ha, dev, out, log
        self.run = Run()
        (out / "png").mkdir(parents=True, exist_ok=True)
        self.created: list[str] = []
        self.allow_before: list[str] = []
        self.ui_before: dict[str, str] = {}
        self.virtual: set[str] = set()

    # ---- setup and cleanup ----
    def setup(self, cases: list[Case]) -> None:
        self.ui_before = self.dev.ui_config()
        self.allow_before = self.ha.allowlist()
        ids = []
        # an entity that is exposed but on no page, for the preview pipeline checks
        self.ha.set_state("sensor.e2e_pipeline", "0", {"device_class": "battery", "unit_of_measurement": "%"})
        ids.append("sensor.e2e_pipeline")
        self.virtual = {"sensor.e2e_pipeline"}
        for c in cases:
            if c.entity_id not in ids:
                ids.append(c.entity_id)
                if not c.real:
                    self.ha.set_state(c.entity_id, "0", c.entity_attrs)
                    self.virtual.add(c.entity_id)
        self.created = [i for i in ids if i not in self.allow_before]
        if self.created:
            self.ha.set_allowlist(self.allow_before + self.created)
        end = time.time() + 40
        while time.time() < end:
            have = self.dev.entities()
            if all(i in have for i in ids):
                break
            time.sleep(1)
        else:
            raise RuntimeError("the device did not see the test entities: " + ", ".join(i for i in ids if i not in have))

    def cleanup(self) -> None:
        try:
            if self.ui_before:
                self.dev.set_ui_config({k: v for k, v in self.ui_before.items() if k in ("main_page", "pages")})
                self.dev.home()
        finally:
            if self.created:
                self.ha.set_allowlist(self.allow_before)
            for i in self.created:
                if i in self.virtual:  # a real entity is never deleted
                    self.ha.delete_state(i)

    # ---- one scenario ----
    def _save(self, name: str, view: str, png: bytes) -> str:
        fn = f"{name}.{view}.png"
        (self.out / "png" / fn).write_bytes(png)
        return fn

    def _preview(self, slot: dict[str, Any]) -> tuple[bytes | None, str]:
        t = time.time()
        st, png, err = self.dev.preview(slot)
        self.run.render_ms.append((time.time() - t) * 1000)
        return png, "" if st == 200 else f"preview {st}: {err}"

    def execute(self, cases: list[Case], only: Callable[[Case], bool] | None = None) -> None:
        todo = [c for c in cases if only is None or only(c)]
        pages = pack_pages(todo)
        for pi, page in enumerate(pages, 1):
            slots = [dict(c.slot, entity_id=c.entity_id, icon="") for c in page]
            sent = page_json(slots)
            res = self.dev.set_ui_config({"main_page": sent})
            self.run.page_saves += 1
            if isinstance(res, dict) and res.get("_status"):
                self.run.notes.append(f"saving page {pi} failed: {res}")
                continue
            back = json.loads(self.dev.ui_config()["main_page"])["slots"]
            want = [json.loads(sent)["slots"][i].get("colors") for i in range(len(slots))]
            got = [sl.get("colors") for sl in back]
            if want != got:
                self.run.checks.append(("saved widgets", f"page {pi} round trip", False, f"saved {want}, read back {got}"))
            self.dev.wake()
            self.dev.home()
            time.sleep(2.5)
            self.log(f"page {pi}/{len(pages)}: {', '.join(c.id for c in page)}")
            for ci, case in enumerate(page):
                for step in case.steps:
                    self._step(case, ci, len(page), step)

    def _step(self, case: Case, index: int, count: int, step: Step) -> None:
        t0 = time.time()
        attrs = step.attrs if step.attrs is not None else case.entity_attrs
        if case.real:
            waited = True
        else:
            self.ha.set_state(case.entity_id, step.state, attrs)
            waited = self.dev.wait_state(case.entity_id, step.state)
        time.sleep(0.9)
        name = f"{case.id}.{step.label}".replace(" ", "_").replace("/", "-")
        slot = dict(case.slot, entity_id=case.entity_id)
        base_slot = dict(case.rule_less or {k: v for k, v in case.slot.items() if k != "colors"}, entity_id=case.entity_id)

        base_m: pngio.Metrics | None = None
        if step.expect.glyph == "baseline" or step.expect.tint == "baseline":
            png, err = self._preview(base_slot)
            if png:
                img = pngio.decode(png)
                boxes = pngio.find_cards(img, 40)
                if boxes:
                    base_m = pngio.measure(img, boxes[0], PREVIEW_SCALE)

        pv = ViewResult("fail", "state not seen by the device" if not waited else "")
        png, err = self._preview(slot)
        if png:
            img = pngio.decode(png)
            boxes = pngio.find_cards(img, 40)
            if not boxes:
                pv = ViewResult("fail", "no card in the preview", picture=self._save(name, "preview", png))
            else:
                m = pngio.measure(img, boxes[0], PREVIEW_SCALE)
                v, why = judge(m, step.expect, base_m, lcd=False)
                pv = ViewResult(v, why, m.glyph, m.fill, m.outline, self._save(name, "preview", png))
        elif err:
            pv = ViewResult("fail", err)

        lv = self._lcd(name, case, index, count, step, base_m)
        cross = ""
        if pv.glyph and lv.glyph and step.expect.where is None and not step.expect.absent:
            cross = "pass" if _same_hue(pv.glyph, lv.glyph) else "fail"
        verdict = "pass"
        if "fail" in (pv.verdict, lv.verdict, cross):
            verdict = "fail"
        elif "review" in (pv.verdict, lv.verdict):
            verdict = "review"
        self.run.results.append(
            StepResult(case.id, case.group, step.label, step.state, case.slot, step.expect.__dict__, pv, lv, cross, verdict, time.time() - t0)
        )
        if verdict == "fail":
            self.log(f"  FAIL {name}: preview[{pv.detail}] lcd[{lv.detail}] cross[{cross}]")

    def _lcd(self, name: str, case: Case, index: int, count: int, step: Step, base_m: pngio.Metrics | None) -> ViewResult:
        last = ViewResult("fail", "no picture")
        for attempt in range(2):
            png = self.dev.shot()
            img = pngio.decode(png)
            boxes = pngio.find_cards(img, 14)
            fn = self._save(name, "lcd", png)
            if len(boxes) != count:
                last = ViewResult("fail", f"{len(boxes)} cards on the LCD, expected {count}", picture=fn)
            else:
                m = pngio.measure(img, boxes[index], LCD_SCALE)
                v, why = judge(m, step.expect, base_m, lcd=True)
                last = ViewResult(v, why, m.glyph, m.fill, m.outline, fn)
                if v != "fail":
                    return last
            time.sleep(1.5)  # the display may not have settled yet
        return last


def check(run: Run, group: str, name: str, passed: bool, detail: str = "") -> None:
    run.checks.append((group, name, passed, detail))
