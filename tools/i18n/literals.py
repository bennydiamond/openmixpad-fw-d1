#!/usr/bin/env python3
"""Lists the English phrases still written as literals in the UI's code, and checks that no new one has appeared.

  literals.py check    fail if a phrase is neither in tools/i18n/literals_ignored.txt (not text a person reads: keys, units, developer
                       output, the product name) nor in tools/i18n/literals_deferred.txt (not yet moved to src/i18n/en.json)
  literals.py update   rewrite the deferred file from the code (do it on purpose: a phrase is being deferred, or one was moved)
  literals.py list     print them all

A phrase moves to the table by being replaced with t('key') in the code and added to src/i18n/en.json, which removes it from this
list. See docs/architecture/localisation_design.md (layer 2). The scan is a heuristic (a quoted string with words in it that is not
an id, a key, a path or a format); a string it misses is a string it cannot protect.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
UI = ROOT / "src" / "ui" / "mixpad_flutter_gui" / "lib"
DEFERRED = Path(__file__).with_name("literals_deferred.txt")
IGNORED = Path(__file__).with_name("literals_ignored.txt")
SKIP_FILES = {"strings_en.g.dart", "ha_words_en.g.dart", "ha_words_overrides.g.dart"}
LITERAL = re.compile(r"(?<![A-Za-z0-9_$.\]])'((?:[^'\\]|\\.)*)'")


def phrases() -> set[str]:
    out: set[str] = set()
    files = sorted((UI / "widgets").glob("*.dart")) + [UI / "main.dart"]
    for path in files:
        if path.name in SKIP_FILES:
            continue
        for line in path.read_text().splitlines():
            stripped = line.strip()
            if stripped.startswith(("//", "///", "import ", "part ")):
                continue
            for m in LITERAL.finditer(line):
                text = m.group(1)
                words = re.sub(r"\$\{[^}]*\}|\$\w+", "", text)  # what is left when the interpolations are taken out
                if not re.search(r"[A-Za-z]{3,}", words):
                    continue
                if re.fullmatch(r"[a-z0-9_.\-/:]*", re.sub(r"\$\{.*$", "", words)):
                    continue  # a key built from variables (widget test keys, icon ids): the fixed part is key-like, no words to read
                if re.fullmatch(r"[a-z0-9_.\-/:]+", text) or re.fullmatch(r"[a-z]+[A-Z]\w*", text):
                    continue  # an id, a key, a path, a method name
                if re.match(r"^(0x|#|dart:|package:|assets)", text):
                    continue
                out.add(f"{path.name}\t{text}")
    return out


def key_problems() -> list[str]:
    """Keys the code uses that the table lacks (a typo would show the key on the LCD), and table keys nothing uses."""
    import json

    table = set(json.loads((ROOT / "src" / "i18n" / "en.json").read_text()))
    used: set[str] = set()
    everywhere: set[str] = set()
    for path in sorted(UI.rglob("*.dart")):
        if path.name in SKIP_FILES:
            continue
        text = path.read_text()
        used |= set(re.findall(r"\bt\('([a-z][a-z0-9_.]*)'", text))
        everywhere |= set(re.findall(r"'([a-z][a-z0-9_]*\.[a-z0-9_.]+)'", text))  # a key held in a map and passed to t(label)
    problems = [f"the code uses t('{k}') but src/i18n/en.json has no such key" for k in sorted(used - table)]
    problems += [f"src/i18n/en.json has '{k}' and nothing in the UI uses it" for k in sorted(table - used - everywhere)]
    return problems


def main() -> int:
    cmd = sys.argv[1] if len(sys.argv) > 1 else "check"
    ignored = {line for line in IGNORED.read_text().splitlines() if line and not line.startswith("#")} if IGNORED.exists() else set()
    everything = phrases()
    found = everything - ignored
    if cmd == "list":
        print("\n".join(sorted(everything)))
        return 0
    if cmd == "update":
        DEFERRED.write_text("".join(f"{line}\n" for line in sorted(found)))
        print(f"{len(found)} deferred phrases written to {DEFERRED}")
        return 0
    deferred = {line for line in DEFERRED.read_text().splitlines() if line} if DEFERRED.exists() else set()
    problems = key_problems()
    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 1
    new = sorted(found - deferred)
    gone = sorted(deferred - found)
    stale = sorted(ignored - everything)
    if new:
        print("English phrases in the UI that are neither in src/i18n/en.json, nor ignored, nor deferred:", file=sys.stderr)
        for line in new:
            print("  " + line.replace("\t", ": "), file=sys.stderr)
        print("Put the phrase in the table and use t('key'), or defer it on purpose: tools/i18n/literals.py update", file=sys.stderr)
        return 1
    if gone or stale:
        print(f"{len(gone)} deferred and {len(stale)} ignored phrases are no longer in the code: run tools/i18n/literals.py update "
              "and remove the stale lines of literals_ignored.txt", file=sys.stderr)
        return 1
    print(f"no new English literal in the UI ({len(deferred)} deferred, {len(ignored)} not text)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
