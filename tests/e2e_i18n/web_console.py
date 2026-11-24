#!/usr/bin/env python3
"""The web console in another language, in a real browser, against a real device.

  MIXPAD_WEB_URL=http://IP MIXPAD_WEB_PASSWORD=... tests/e2e_i18n/web_console.py [LANG] [OUTDIR]

Sets the console's language by hand, opens every tab, and reports the English that is still showing (I18N.missed) and
the texts that changed language. Saves a screenshot of each tab. The language setting is put back as it was, whatever happens.
The password comes from the environment only and is never written anywhere.
"""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from cdp import Browser  # noqa: E402

TABS = ["dimmer", "ux", "wifi", "syslog", "logs", "api", "homeassistant", "screen", "thermal", "system", "update"]


def post(b: Browser, url: str, body: dict) -> dict:
    js = f"fetch({json.dumps(url)},{{method:'POST',headers:{{'Content-Type':'application/json'}},body:JSON.stringify({json.dumps(body)})}}).then(async r=>({{status:r.status,body:await r.text()}}))"
    return b.eval(js, await_promise=True)


def main() -> int:
    lang = sys.argv[1] if len(sys.argv) > 1 else "fr"
    out = Path(sys.argv[2] if len(sys.argv) > 2 else "build/e2e/i18n/web")
    out.mkdir(parents=True, exist_ok=True)
    base = os.environ["MIXPAD_WEB_URL"].rstrip("/")
    password = os.environ.get("MIXPAD_WEB_PASSWORD", "")
    b = Browser(size=(1280, 1000))
    original = None
    try:
        b.goto(base + "/", wait=1)
        if password:
            r = post(b, "/api/auth/login", {"password": password})
            assert r["status"] == 200, f"login: {r}"
        original = json.loads(b.eval("fetch('/api/config/locale').then(r=>r.text())", await_promise=True))
        before = original.get("language_web", "auto")
        r = post(b, "/api/config/locale", {"language_web": lang})
        assert r["status"] == 200, f"set language: {r}"
        b.goto(base + "/", wait=2)
        b.eval("I18N.ready", await_promise=True)
        assert b.eval("I18N.language") == lang, "the console did not take the language"
        report: dict[str, list[str]] = {}
        for tab in TABS:
            b.eval(f"switchTab('{tab}')")
            import time

            time.sleep(1.2)
            b.screenshot(str(out / f"web_{lang}_{tab}.png"))
            report[tab] = sorted(b.eval("Array.from(I18N.missed)"))
        missed = sorted(set(sum(report.values(), [])))
        (out / f"web_{lang}_missed.json").write_text(json.dumps(missed, ensure_ascii=False, indent=1))
        # what the device shows from its own data (logs, paths, zone names, versions) is not the page's to translate: the page's
        # own texts are the ones tools/i18n/web_strings.py lists, and the browser must not have missed one of those
        sys.path.insert(0, str(Path(__file__).parents[2] / "tools" / "i18n"))
        import web_strings

        known = set(web_strings.msgids())
        identical = {x.strip() for x in web_strings.IDENTICAL.read_text().splitlines() if x.strip() and not x.startswith("#")}
        table = json.load(open(Path(__file__).parents[2] / "src" / "i18n" / f"web.{lang}.json"))
        gaps = [m for m in missed if m in known and m not in identical and m not in table]
        print(f"language {lang}: {len(missed)} texts not translated by the browser, {len(gaps)} of them texts of the page that have no translation")
        for m in gaps:
            print("  GAP", m[:140])
        print("setting before:", before)
        return 1 if gaps else 0
    finally:
        if original is not None:
            post(b, "/api/config/locale", {"language_web": original.get("language_web", "auto")})
        b.close()


if __name__ == "__main__":
    sys.exit(main())
