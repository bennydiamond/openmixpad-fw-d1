#!/usr/bin/env python3
"""Lists the English phrases still written as literals in the UI's code, and checks that no new one has appeared.

  literals.py check    fail if a phrase is not in tools/i18n/literals_deferred.txt (the phrases not yet moved to src/i18n/en.json)
  literals.py update   rewrite that file from the code (do it on purpose: a phrase is being deferred, or one was moved)
  literals.py list     print them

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
SKIP_FILES = {"strings_en.g.dart", "ha_words_en.g.dart"}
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
                if re.fullmatch(r"[a-z0-9_.\-/:]+", text) or re.fullmatch(r"[a-z]+[A-Z]\w*", text):
                    continue  # an id, a key, a path, a method name
                if re.match(r"^(0x|#|dart:|package:|assets)", text):
                    continue
                out.add(f"{path.name}\t{text}")
    return out


def main() -> int:
    cmd = sys.argv[1] if len(sys.argv) > 1 else "check"
    found = phrases()
    if cmd == "list":
        print("\n".join(sorted(found)))
        return 0
    if cmd == "update":
        DEFERRED.write_text("\n".join(sorted(found)) + "\n")
        print(f"{len(found)} deferred phrases written to {DEFERRED}")
        return 0
    deferred = {line for line in DEFERRED.read_text().splitlines() if line} if DEFERRED.exists() else set()
    new = sorted(found - deferred)
    gone = sorted(deferred - found)
    if new:
        print("English phrases in the UI that are neither in src/i18n/en.json nor deferred:", file=sys.stderr)
        for line in new:
            print("  " + line.replace("\t", ": "), file=sys.stderr)
        print("Put the phrase in the table and use t('key'), or defer it on purpose: tools/i18n/literals.py update", file=sys.stderr)
        return 1
    if gone:
        print(f"{len(gone)} deferred phrases are no longer in the code: run tools/i18n/literals.py update", file=sys.stderr)
        return 1
    print(f"no new English literal in the UI ({len(deferred)} deferred, to move to the table)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
