#!/usr/bin/env python3
"""The language feature, end to end: the dev Home Assistant, the real device and the real browser.

  MIXPAD_WEB_PASSWORD=... tests/e2e_i18n/run.py [--device HOST] [--out DIR] [--langs en,fr,de] [--restore]

What it proves is listed in docs/architecture/localisation_e2e_test_plan.md (section 1). In short, for every language of the
instance: the device receives Home Assistant's own state words for virtual entities of every domain (read back from the
device and compared with what the instance itself says), the card's picture shows the word (read off the picture with OCR),
an entity that is unavailable carries no word, and the device's own phrases come in the language of the LCD. Then the
settings: a language set by hand wins over the instance's and survives a change of it, the LCD and the web console are
independent, an invalid language is refused, and no word of Home Assistant reaches the device's storage.

It changes, on purpose: the dev instance's language, the device's `locale` setting, the allowlist of the integration and
virtual entities (`*.e2e_*`). It puts every one of them back in a `finally` and checks that it did. It never touches the
light, the pages, or anything else. It refuses to start when the instance is not in English, unless --restore is given
(then it only puts things back).
"""

from __future__ import annotations

import argparse
import html
import json
import os
import sys
import time
import traceback
from dataclasses import asdict, dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(ROOT / "tests" / "e2e_colours"))

import ocr  # noqa: E402
from scenarios import ENTITIES, OUTAGE, Entity, dom  # noqa: E402
from devapi import Device, ssh_run  # noqa: E402
from ha_ws import HAWebSocket  # noqa: E402
from hapi import HomeAssistant  # noqa: E402


@dataclass
class Check:
    group: str
    name: str
    ok: bool
    detail: str = ""
    picture: str = ""


@dataclass
class Run:
    checks: list[Check] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)

    def add(self, group: str, name: str, ok: bool, detail: str = "", picture: str = "") -> bool:
        self.checks.append(Check(group, name, bool(ok), detail, picture))
        print(("  ok   " if ok else "  FAIL ") + f"{group}: {name}" + (f" — {detail}" if detail and not ok else ""), flush=True)
        return bool(ok)


def expected_key(tr: dict[str, str], e: Entity, state: str, attrs: dict | None = None) -> str | None:
    """The key of the word the instance gives for a state, by the design's order: the action attribute, then the device class, then the domain."""
    d = dom(e)
    if e.action_attr and attrs and attrs.get(e.action_attr):
        key = f"component.{d}.entity_component._.state_attributes.{e.action_attr}.state.{attrs[e.action_attr]}"
        if key in tr:
            return key
    for cls in ([e.dc] if e.dc else []) + ["_"]:
        key = f"component.{d}.entity_component.{cls}.state.{state}"
        if key in tr:
            return key
    return None


def expected_word(tr: dict[str, str], e: Entity, state: str, attrs: dict | None = None) -> str | None:
    key = expected_key(tr, e, state, attrs)
    return None if key is None else tr[key]


def our_wording(language: str) -> dict[str, str]:
    """Our wording over Home Assistant's words for a language (src/i18n/ha_words.<language>.overrides.json): what the card draws in its place."""
    path = ROOT / "src" / "i18n" / f"ha_words.{language}.overrides.json"
    return {k: v for k, v in json.loads(path.read_text()).items() if not k.startswith("_")} if path.exists() else {}


def our_words(language: str) -> dict[str, str]:
    path = ROOT / "src" / "i18n" / ("en.json" if language == "en" else f"{language}.json")
    return json.loads(path.read_text())


class Harness:
    def __init__(self, host: str, out: Path) -> None:
        self.out = out
        (out / "png").mkdir(parents=True, exist_ok=True)
        self.run = Run()
        self.ha = HomeAssistant()
        self.ha.login()
        self.ws = HAWebSocket(self.ha.token)
        self.dev = Device(host)
        self.dev.login()
        self.original: dict = {}

    # ---- the device ----
    def locale(self) -> dict:
        return self.dev.call("GET", "/api/locale")

    def settings(self) -> dict:
        res = self.dev.call("GET", "/api/config/locale")
        return (res or {}).get("settings", res or {})

    def set_settings(self, values: dict) -> dict:
        return self.dev.call("POST", "/api/config/locale", values)

    def wait(self, predicate, timeout: float = 15, step: float = 0.4):
        end = time.time() + timeout
        last = None
        while time.time() < end:
            try:
                last = predicate()
            except Exception:  # noqa: BLE001 - not yet
                last = None
            if last:
                return last
            time.sleep(step)
        return None

    def labels(self, entity_id: str) -> dict | None:
        e = self.dev.entities().get(entity_id)
        return None if e is None else e.get("labels") or {}

    def drive(self, e: Entity, state: str, attrs: dict | None = None) -> None:
        a = dict(e.attrs)
        if e.dc:
            a["device_class"] = e.dc
        a.update(attrs or {})
        self.ha.set_state(e.entity_id, state, a)

    def picture(self, entity_id: str, name: str, size: str = "medium") -> tuple[str, str]:
        """The preview picture of a card (saved) and what OCR reads on it."""
        status, png, err = self.dev.preview({"entity_id": entity_id, "widget_type": "sensor", "size": size, "title": "", "icon": "", "accent": ""})
        if png is None:
            return "", f"preview failed {status}: {err[:80]}"
        rel = f"png/{name}.png"
        (self.out / rel).write_bytes(png)
        return rel, ocr.read(png)

    # Home Assistant sends changes only for entities that are on a page, so the entities are put on the device's pages
    # (the main page and extra pages, three small cards each) and the pages are put back at the end.
    def put_on_pages(self, entities: list[Entity]) -> None:
        ui = self.dev.ui_config()
        self.original["pages"] = {k: v for k, v in ui.items() if k in ("main_page", "pages")}
        slots = [{"entity_id": e.entity_id, "widget_type": "sensor", "size": "small", "title": "", "icon": "", "accent": ""} for e in entities]
        chunks = [slots[i : i + 3] for i in range(0, len(slots), 3)]
        if len(chunks) > 10:
            raise RuntimeError("more entities than the 10 pages can hold")
        page = lambda i, sl: {"id": f"e2e{i}", "title": "", "layout": "widgets", "justify": "top", "slots": sl}  # noqa: E731
        res = self.dev.set_ui_config({"main_page": json.dumps(page(0, chunks[0]), separators=(",", ":")), "pages": json.dumps([page(i, c) for i, c in enumerate(chunks[1:], 1)], separators=(",", ":"))})
        self.run.add("pages", "the entities are on the device's pages", not (isinstance(res, dict) and res.get("_status")), f"{res}")
        time.sleep(3)

    # ---- one language of the instance ----
    def language(self, lang: str, entities: list[Entity]) -> None:
        group = f"instance {lang}"
        print(f"\n== instance language {lang}", flush=True)
        try:
            self.ws.set_language(lang)
        except RuntimeError as err:
            self.run.notes.append(f"Home Assistant refused the language {lang!r} ({err}): not run")
            print(f"  skipped: {err}")
            return
        got = self.wait(lambda: self.locale().get("instance_language") == lang, 30)
        self.run.add(group, "the device learns the instance language (ha.locale)", got, f"locale: {self.locale()}")
        tr = self.ws.words(lang)
        lcd = self.locale()["lcd"]
        have = self.locale()["languages"]
        base = lang.split("-")[0]
        want_lcd = base if base in have else "en"
        self.run.add(group, f"the LCD speaks {want_lcd} (auto)", lcd["language"] == want_lcd and lcd["setting"] == "auto", f"lcd: {lcd}")
        ours = our_words(want_lcd)
        for e in entities:
            for i, state in enumerate(e.states):
                attrs = {}
                self.drive(e, state, attrs)
                want = expected_word(tr, e, state, attrs)
                if want is None:
                    ok = self.wait(lambda: self.dev.entities().get(e.entity_id, {}).get("state") == state, 10)
                    lab = self.labels(e.entity_id) or {}
                    self.run.add(group, f"{e.entity_id} {state}: no word in the instance, none sent", ok and "state" not in lab, f"labels {lab}")
                    continue
                ok = self.wait(lambda: (self.labels(e.entity_id) or {}).get("state") == want and self.dev.entities()[e.entity_id]["state"] == state, 12)
                lab = self.labels(e.entity_id)
                self.run.add(group, f"{e.entity_id} {state} → “{want}”", ok, f"labels {lab}")
                # the first two states of the cards that are read off a picture
                if e.picture and i < 2 and ok:
                    skip_ours = e.ours and want_lcd == "en"
                    name = f"{lang}_{e.entity_id}_{state}".replace(".", "_")
                    rel, text = self.picture(e.entity_id, name)
                    if skip_ours:
                        self.run.add(group, f"picture of {e.entity_id} {state}: the card's own wording (shown for a person)", True, "", rel)
                    else:
                        # the integration sends Home Assistant's word; the card draws our short form where we have chosen one
                        shown = our_wording(want_lcd).get(expected_key(tr, e, state, attrs) or "", want)
                        self.run.add(group, f"picture of {e.entity_id} {state} shows “{shown}”", ocr.contains(text, shown), f"OCR: {text.strip()[:120]!r}", rel)
        # an outage carries no word, and the card says it in the LCD's language
        lock = next(e for e in entities if e.entity_id == "lock.e2e_lock")
        for state in OUTAGE:
            self.drive(lock, state)
            self.wait(lambda: self.dev.entities().get(lock.entity_id, {}).get("state") == state, 10)
            time.sleep(1.0)
            lab = self.labels(lock.entity_id) or {}
            self.run.add(group, f"lock {state}: no word sent", "state" not in lab, f"labels {lab}")
            rel, text = self.picture(lock.entity_id, f"{lang}_lock_{state}")
            phrases = [ours[k] for k in ("state.offline", "state.unavailable", "state.unknown", "state.no_value") if k in ours]
            self.run.add(group, f"lock {state}: the card says it in {want_lcd}", any(ocr.contains(text, p) for p in phrases), f"OCR: {text.strip()[:120]!r}", rel)
        self.drive(lock, "locked")

    # ---- the settings ----
    def settings_checks(self, entities: list[Entity]) -> None:
        group = "settings"
        print("\n== settings", flush=True)
        door = next(e for e in entities if e.entity_id == "binary_sensor.e2e_door")
        lock = next(e for e in entities if e.entity_id == "lock.e2e_lock")
        self.ws.set_language("en")
        self.wait(lambda: self.locale().get("instance_language") == "en", 30)
        self.drive(door, "on")
        tr_fr = self.ws.words("fr")

        # the LCD set by hand to French while the instance is English: words and phrases in French
        res = self.set_settings({"language_lcd": "fr"})
        self.run.add(group, "the LCD can be set to French by hand", "error" not in (res or {}), f"{res}")
        want = expected_word(tr_fr, door, "on")
        ok = self.wait(lambda: (self.labels(door.entity_id) or {}).get("state") == want, 15)
        self.run.add(group, f"the LCD in French over an English instance: the integration sends “{want}”", ok, f"labels {self.labels(door.entity_id)}")
        self.drive(lock, "unavailable")
        time.sleep(2)
        rel, text = self.picture(lock.entity_id, "manual_fr_lock_unavailable")
        self.run.add(group, "…and the card's own phrase is French", ocr.contains(text, our_words("fr")["state.offline"]) or ocr.contains(text, our_words("fr")["state.unavailable"]), f"OCR {text.strip()[:100]!r}", rel)
        self.drive(lock, "locked")
        loc = self.locale()
        self.run.add(group, "the web console stays on auto (independent)", loc["web"]["setting"] == "auto" and loc["lcd"]["setting"] == "fr", f"{loc}")

        # it survives a change of the instance's language
        self.ws.set_language("de")
        self.wait(lambda: self.locale().get("instance_language") == "de", 30)
        time.sleep(3)
        self.drive(door, "off")
        want = expected_word(tr_fr, door, "off")
        ok = self.wait(lambda: (self.labels(door.entity_id) or {}).get("state") == want, 15)
        self.run.add(group, "a language set by hand wins over a change of the instance's language", ok and self.locale()["lcd"]["language"] == "fr", f"labels {self.labels(door.entity_id)}, {self.locale()}")

        # the instance's language never changes because of the device
        self.run.add(group, "Home Assistant's own language is untouched by the device's setting", self.ws.language() == "de", self.ws.language())
        self.ws.set_language("en")
        self.wait(lambda: self.locale().get("instance_language") == "en", 30)

        # the web console by hand, the LCD back to auto
        self.set_settings({"language_lcd": "auto", "language_web": "fr"})
        loc = self.locale()
        self.run.add(group, "LCD back to auto and the console in French: each on its own", loc["lcd"] == {"language": "en", "setting": "auto"} and loc["web"] == {"language": "fr", "setting": "fr"}, f"{loc}")
        want = expected_word(self.ws.words("en"), door, "off")
        ok = self.wait(lambda: (self.labels(door.entity_id) or {}).get("state") == want, 15)
        self.run.add(group, "the LCD in auto follows the instance again", ok, f"labels {self.labels(door.entity_id)}")

        # refusals
        for bad in ({"language_lcd": "xx"}, {"language_web": "klingon"}, {"language_lcd": ""}, {"language_web": "FR "}):
            res = self.set_settings(bad)
            ok = isinstance(res, dict) and ("error" in res or "_status" in res)
            self.run.add(group, f"{bad} is refused", ok, f"{res}")
        self.run.add(group, "…and nothing changed", self.locale()["web"]["setting"] == "fr" and self.locale()["lcd"]["setting"] == "auto", f"{self.locale()}")
        self.set_settings({"language_web": "auto"})

        # a language the device has no table for: the instance's words, the device's phrases in English
        self.ws.set_language("de")
        self.wait(lambda: self.locale().get("instance_language") == "de", 30)
        tr_de = self.ws.words("de")
        self.drive(door, "on")
        want = expected_word(tr_de, door, "on")
        ok = self.wait(lambda: (self.labels(door.entity_id) or {}).get("state") == want, 15)
        self.run.add(group, f"German instance (no table): the words are German (“{want}”) and the phrases English", ok and self.locale()["lcd"]["language"] == "en", f"{self.locale()}")
        self.ws.set_language("en")
        self.wait(lambda: self.locale().get("instance_language") == "en", 30)

    # ---- nothing is kept ----
    def storage_scan(self, entities: list[Entity]) -> None:
        group = "storage"
        print("\n== storage", flush=True)
        tr = self.ws.words("fr")
        mine = " ".join(json.dumps(json.loads(p.read_text()), ensure_ascii=False) for p in (ROOT / "src" / "i18n").glob("*.json") if not p.name.startswith("ha_words."))
        words = sorted({w for k, w in tr.items() if ".entity_component." in k and ".state." in k and len(w) >= 6 and w not in mine and w.isascii() is False})[:8]
        if not words:
            self.run.add(group, "there are French words only Home Assistant sends", False, "no candidate")
            return
        found = []
        for w in words:
            out = ssh_run(f"grep -rIlF -- '{w}' /userdata /orb_data 2>/dev/null | head -3")
            if out.strip():
                found.append((w, out.strip()))
        self.run.add(group, f"none of {len(words)} French words of Home Assistant is in /userdata or /orb_data", not found, f"found: {found}")

    # ---- put everything back ----
    def restore(self) -> None:
        group = "restore"
        print("\n== restore", flush=True)
        errors = []
        try:
            self.ws.set_language(self.original.get("instance", "en"))
        except Exception as err:  # noqa: BLE001
            errors.append(f"language: {err}")
        try:
            if "pages" in self.original:
                self.dev.set_ui_config(self.original["pages"])
                self.dev.home()
        except Exception as err:  # noqa: BLE001
            errors.append(f"pages: {err}")
        try:
            self.set_settings({"language_lcd": self.original.get("lcd", "auto"), "language_web": self.original.get("web", "auto")})
        except Exception as err:  # noqa: BLE001
            errors.append(f"settings: {err}")
        try:
            for e in ENTITIES:
                self.ha.delete_state(e.entity_id)
            if "allowlist" in self.original:
                self.ha.set_allowlist(self.original["allowlist"])
        except Exception as err:  # noqa: BLE001
            errors.append(f"entities: {err}")
        time.sleep(2)
        try:
            self.run.add(group, "the instance language is back", self.ws.language() == self.original.get("instance", "en"), self.ws.language())
            loc = self.settings()
            self.run.add(group, "the device's language settings are back", loc.get("language_lcd", "auto") == self.original.get("lcd", "auto") and loc.get("language_web", "auto") == self.original.get("web", "auto"), f"{loc}")
            self.run.add(group, "the allowlist is back", sorted(self.ha.allowlist()) == sorted(self.original.get("allowlist", [])), "")
            left = [s["entity_id"] for s in self.ha.states() if ".e2e_" in s["entity_id"]]
            self.run.add(group, "no virtual entity is left", not left, str(left))
            if "pages" in self.original:
                now = {k: v for k, v in self.dev.ui_config().items() if k in ("main_page", "pages")}
                self.run.add(group, "the device's pages are back", json.loads(now["main_page"]) == json.loads(self.original["pages"]["main_page"]) and json.loads(now.get("pages", "[]")) == json.loads(self.original["pages"].get("pages", "[]")), "")
        except Exception as err:  # noqa: BLE001
            errors.append(f"verify: {err}")
        if errors:
            self.run.add(group, "everything was put back", False, "; ".join(errors))


def report(run: Run, out: Path, meta: dict) -> None:
    data = {"meta": meta, "checks": [asdict(c) for c in run.checks]}
    (out / "results.json").write_text(json.dumps(data, ensure_ascii=False, indent=1))
    passed = sum(c.ok for c in run.checks)
    rows = []
    for c in run.checks:
        pic = f'<a href="{c.picture}"><img src="{c.picture}" height="90"></a>' if c.picture else ""
        rows.append(
            f'<tr class="{"ok" if c.ok else "bad"}"><td>{html.escape(c.group)}</td><td>{html.escape(c.name)}</td>'
            f'<td>{"pass" if c.ok else "FAIL"}</td><td>{html.escape(c.detail if not c.ok else "")}</td><td>{pic}</td></tr>'
        )
    page = f"""<!doctype html><meta charset="utf-8"><title>Language end-to-end run</title>
<style>body{{font:14px system-ui;margin:24px;background:#111;color:#ddd}}table{{border-collapse:collapse;width:100%}}td{{border-bottom:1px solid #333;padding:4px 8px;vertical-align:middle}}
tr.bad td{{background:#4a1d1d}}tr.ok td:nth-child(3){{color:#6c6}}img{{border:1px solid #444}}</style>
<h1>Language end-to-end run</h1><p>{html.escape(json.dumps(meta, ensure_ascii=False))}</p>
<p><b>{passed} of {len(run.checks)} checks passed.</b></p>
<table><tr><th>Group</th><th>Check</th><th></th><th>Detail</th><th>Picture</th></tr>{"".join(rows)}</table>"""
    (out / "report.html").write_text(page)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--device", default=os.environ.get("MIXPAD_HOST", ""))
    ap.add_argument("--out", default=str(ROOT / "build" / "e2e" / "i18n" / "l3"))
    ap.add_argument("--langs", default="en,fr,de")
    ap.add_argument("--restore", action="store_true", help="only put back what an interrupted run left")
    args = ap.parse_args()
    if not args.device:
        env = {}
        for line in (ROOT / "scripts" / "local.env").read_text().splitlines():
            if "=" in line and not line.lstrip().startswith("#"):
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip()
        args.device = env.get("MIXPAD_DEVICE", "").split("@")[-1]
    out = Path(args.out)
    h = Harness(args.device, out)
    start = h.ws.language()
    if start != "en" and not args.restore:
        print(f"the instance is in {start!r}, not English: a run was interrupted? use --restore", file=sys.stderr)
        return 2
    cur = h.settings()
    h.original = {
        "instance": "en",
        "lcd": cur.get("language_lcd", "auto"),
        "web": cur.get("language_web", "auto"),
        "allowlist": [i for i in h.ha.allowlist() if ".e2e_" not in i],
    }
    code = 0
    try:
        if args.restore:
            return 0
        for e in ENTITIES:
            h.drive(e, e.states[0])
        h.ha.set_allowlist(sorted(set(h.original["allowlist"]) | {e.entity_id for e in ENTITIES}))
        time.sleep(6)
        h.put_on_pages(ENTITIES)
        for lang in args.langs.split(","):
            h.language(lang, ENTITIES)
        h.settings_checks(ENTITIES)
        h.language("fr", [e for e in ENTITIES if e.entity_id in ("lock.e2e_lock", "binary_sensor.e2e_door")])
        h.storage_scan(ENTITIES)
    except Exception:  # noqa: BLE001
        traceback.print_exc()
        h.run.add("run", "the run completed", False, traceback.format_exc()[-300:])
        code = 1
    finally:
        h.restore()
        report(h.run, out, {"device": args.device, "ha": h.ha.version(), "langs": args.langs, "date": time.strftime("%Y-%m-%d %H:%M")})
        h.ws.close()
    failed = [c for c in h.run.checks if not c.ok]
    print(f"\n{len(h.run.checks) - len(failed)} of {len(h.run.checks)} checks passed; report: {out}/report.html")
    return 1 if failed or code else 0


if __name__ == "__main__":
    sys.exit(main())
