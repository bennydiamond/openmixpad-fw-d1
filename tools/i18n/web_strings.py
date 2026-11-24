#!/usr/bin/env python3
"""The English texts of the web console, by their own words (gettext style): what src/i18n/web.<language>.json translates.

  web_strings.py list      print them
  web_strings.py check     fail when a language file lacks one (or holds a stale one), or changes a {0} placeholder

The page (src/go/mixpad/internal/webd/static/index.html) keeps its English at its source and static/i18n.js swaps the text at load
and as the page changes, so a text is found here the way the browser will see it: a text node, an attribute a person reads (title,
placeholder, aria-label, alt), the text inside the HTML the script builds, and a plain message the script shows. A value written into
a text (`${n} components installed`) is a placeholder: `{0} components installed`, numbered in order. The scan is a heuristic; the
browser test (tests/e2e_i18n) lists any English still showing in another language, which is how a miss is found.
See docs/architecture/localisation_design.md.
"""

from __future__ import annotations

import html
import json
import re
import sys
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PAGE = ROOT / "src" / "go" / "mixpad" / "internal" / "webd" / "static" / "index.html"
I18N = ROOT / "src" / "i18n"
EXTRA = Path(__file__).with_name("web_extra.txt")  # texts the scan cannot see (a lone word in capitals, a word with a hyphen)
IDENTICAL = Path(__file__).with_name("web_identical.txt")  # texts that are the same in every language (brands, units, protocols)
ATTRS = {"title", "placeholder", "aria-label", "alt"}
WORDS = re.compile(r"[A-Za-z]{2,}")


def norm(text: str) -> str:
    """The text as the translator sees it: entities decoded, runs of white space made one space, trimmed."""
    return " ".join(html.unescape(text).split())


VOID = {"br", "img", "input", "hr", "meta", "link", "area", "base", "col", "embed", "source", "track", "wbr"}
# an element that ends when the next of the same kind starts (HTML's implied end tags, the ones this page relies on)
IMPLIED = {"option": {"option"}, "li": {"li"}, "p": {"p"}, "tr": {"tr"}, "td": {"td", "th"}, "th": {"td", "th"}, "dt": {"dt", "dd"}, "dd": {"dt", "dd"}}
INLINE = {"b", "strong", "i", "em", "code", "kbd", "small", "sup", "sub", "u", "br", "span", "a"}
SKIP = {"script", "style", "textarea"}


class El:
    def __init__(self, tag: str, attrs: dict[str, str]) -> None:
        self.tag, self.attrs, self.children = tag, attrs, []  # children: El or str


class Tree(HTMLParser):
    """A small DOM from HTML or a fragment of it, good enough for this page; comments are dropped."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.root = El("#root", {})
        self.stack = [self.root]

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        top = self.stack[-1]
        if tag in IMPLIED.get(top.tag, ()) and len(self.stack) > 1:
            self.stack.pop()
        el = El(tag, {k: (v or "") for k, v in attrs})
        self.stack[-1].children.append(el)
        if tag not in VOID:
            self.stack.append(el)

    def handle_startendtag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        el = El(tag, {k: (v or "") for k, v in attrs})
        self.stack[-1].children.append(el)

    def handle_endtag(self, tag: str) -> None:
        for i in range(len(self.stack) - 1, 0, -1):
            if self.stack[i].tag == tag:
                del self.stack[i:]
                return

    def handle_data(self, data: str) -> None:
        self.stack[-1].children.append(data)


def tree(markup: str) -> El:
    t = Tree()
    try:
        t.feed(markup)
        t.close()
    except Exception:  # noqa: BLE001 - a fragment that is not HTML: what was read is enough
        pass
    return t.root


def simple_inline(el: El) -> bool:
    """An inline element the translator rebuilds around: no id, no handler, text only inside (static/i18n.js, simpleInline)."""
    return (
        el.tag in INLINE
        and "id" not in el.attrs
        and not any(k.startswith("on") for k in el.attrs)
        and all(isinstance(c, str) for c in el.children)
    )


def unit_of(el: El) -> str | None:
    """The text of an element that mixes text with inline markup, the inline elements as <b>..</b>; else None."""
    has_inline = False
    has_text = False
    out = ""
    for c in el.children:
        if isinstance(c, str):
            out += c
            has_text = has_text or bool(c.strip())
        elif simple_inline(c):
            has_inline = True
            out += "<br>" if c.tag == "br" else f"<{c.tag}>{''.join(c.children)}</{c.tag}>"  # type: ignore[arg-type]
        else:
            return None
    return norm(out) if has_inline and has_text else None


def readable(text: str) -> bool:
    """Words a person reads: what is left of the text without its tags and placeholders has letters in it."""
    bare = re.sub(r"<[^>]+>|\{\d+\}", "", text)
    return bool(WORDS.search(bare)) and not re.fullmatch(r"[\W\d_]*", bare)


def collect(el: El, out: set[str]) -> None:
    if el.tag in SKIP:
        return
    for key, value in el.attrs.items():
        if key in ATTRS and value and readable(norm(value)):
            out.add(norm(value))
    unit = unit_of(el)
    if unit is not None:
        if readable(unit):
            out.add(unit)
        return
    for c in el.children:
        if isinstance(c, str):
            text = norm(c)
            if readable(text):
                out.add(text)
        else:
            collect(c, out)


def from_markup(markup: str, out: set[str]) -> None:
    """The units of a document or of a fragment of HTML. A fragment's own root is not an element of the page (its parent is
    whatever the script puts it in), so the root's text and children are taken one by one, never as a unit."""
    root = tree(markup)
    for c in root.children:
        if isinstance(c, str):
            text = norm(c)
            if readable(text):
                out.add(text)
        else:
            collect(c, out)


def js_literals(js: str) -> list[str]:
    """Every string and template literal of the script, with each `${expression}` of a template written as {0}, {1}...; the
    literals inside an expression are returned too. A small tokenizer: it knows comments, regular expressions, quotes and nested
    templates, which is all this hand-written script uses."""
    out: list[str] = []
    n = len(js)
    prev = ""  # the last significant character, to tell a division from a regular expression

    def regex_allowed() -> bool:
        return prev == "" or prev in "(,=:[!&|?{};+-*%<>~^" or prev == "\n"

    def skip_regex(i: int) -> int:
        """From the opening `/` of a regular expression literal to just after its flags."""
        i += 1
        in_class = False
        while i < n and (js[i] != "/" or in_class):
            if js[i] == "\\":
                i += 1
            elif js[i] == "[":
                in_class = True
            elif js[i] == "]":
                in_class = False
            i += 1
        i += 1
        while i < n and js[i].isalpha():
            i += 1
        return i

    def scan_expr(i: int) -> int:
        """From just after `${` to just after the matching `}`."""
        depth = 1
        last = "("
        while i < n and depth:
            c = js[i]
            if c == "{":
                depth += 1
            elif c == "}":
                depth -= 1
                if depth == 0:
                    return i + 1
            elif c in "'\"":
                i = scan_string(i)
                last = c
                continue
            elif c == "`":
                i = scan_template(i)
                last = c
                continue
            elif c == "/" and last in "(,=:[!&|?{};+-*%<>~^" and not js.startswith(("//", "/*"), i):
                i = skip_regex(i)
                last = "/"
                continue
            if not c.isspace():
                last = c
            i += 1
        return i

    def scan_string(i: int) -> int:
        nonlocal prev
        quote = js[i]
        j = i + 1
        buf: list[str] = []
        while j < n and js[j] != quote:
            if js[j] == "\\" and j + 1 < n:
                buf.append(js[j : j + 2])
                j += 2
            else:
                buf.append(js[j])
                j += 1
        out.append("".join(buf))
        prev = quote
        return j + 1

    def scan_template(i: int) -> int:
        nonlocal prev
        j = i + 1
        buf: list[str] = []
        count = 0
        while j < n and js[j] != "`":
            if js[j] == "\\" and j + 1 < n:
                buf.append(js[j : j + 2])
                j += 2
            elif js[j] == "$" and j + 1 < n and js[j + 1] == "{":
                buf.append("{%d}" % count)
                count += 1
                j = scan_expr(j + 2)
            else:
                buf.append(js[j])
                j += 1
        out.append("".join(buf))
        prev = "`"
        return j + 1

    i = 0
    while i < n:
        c = js[i]
        if c == "/" and i + 1 < n and js[i + 1] == "/":
            while i < n and js[i] != "\n":
                i += 1
            continue
        if c == "/" and i + 1 < n and js[i + 1] == "*":
            i = js.find("*/", i + 2)
            i = n if i < 0 else i + 2
            continue
        if c == "/" and regex_allowed():
            i = skip_regex(i)
            prev = "/"
            continue
        if c in "'\"":
            i = scan_string(i)
            continue
        if c == "`":
            i = scan_template(i)
            continue
        if not c.isspace():
            prev = c
        i += 1
    return out


def unescape_js(text: str) -> str:
    """The value of a JavaScript string literal's source text: \\uXXXX, \\xXX, \\n and the escaped quotes."""
    simple = {"n": "\n", "t": "\t", "r": "\r", "'": "'", '"': '"', "`": "`", "\\": "\\", "$": "$", "/": "/", "b": "", "f": ""}

    def one(m: re.Match[str]) -> str:
        g = m.group(1)
        if g[0] == "u":
            return chr(int(g[1:5], 16)) if len(g) >= 5 else g
        if g[0] == "x":
            return chr(int(g[1:3], 16))
        return simple.get(g[0], g)

    return re.sub(r"\\(u[0-9a-fA-F]{4}|x[0-9a-fA-F]{2}|.)", one, text, flags=re.S)


def script_texts(js: str) -> set[str]:
    out: set[str] = set()
    for text in js_literals(js):
        text = unescape_js(text)
        if "<" in text and ">" in text:
            from_markup(text, out)
            continue
        flat = norm(text)
        words = re.sub(r"\{\d+\}", "", flat).strip()
        if (
            re.search(r"[A-Za-z]{3,}\s+[A-Za-z]{2,}", words) or re.match(r"^[A-Z][a-z]{2,}|^[A-Z][a-z]+-[A-Z][a-z]+", words)
        ) and not re.fullmatch(r"[a-z0-9_\-./:#\[\]=,\s]+", flat):
            if not re.search(r"[;{}]\s|=>|function|\bvar\b|\bconst\b|rgba?\(|\d+px\b|^#|^\.|\bfont-|\bdisplay:|\bcolor:|^https?:|^/", words):
                out.add(flat)
    return out


def msgids() -> list[str]:
    page = PAGE.read_text()
    out: set[str] = set()
    body = re.sub(r"<script[^>]*>.*?</script>", "", page, flags=re.S)
    from_markup(body, out)
    for script in re.findall(r"<script[^>]*>(.*?)</script>", page, re.S):
        out |= script_texts(script)
    if EXTRA.exists():
        out |= {line.strip() for line in EXTRA.read_text().splitlines() if line.strip() and not line.startswith("#")}
    return sorted(out)


def main() -> int:
    cmd = sys.argv[1] if len(sys.argv) > 1 else "list"
    ids = msgids()
    if cmd == "list":
        print("\n".join(ids))
        return 0
    identical = {line.rstrip("\n") for line in IDENTICAL.read_text().splitlines() if line and not line.startswith("#")} if IDENTICAL.exists() else set()
    problems: list[str] = []
    for path in sorted(I18N.glob("web.*.json")):
        table: dict[str, str] = json.loads(path.read_text())
        lang = path.stem.split(".", 1)[1]
        for text in ids:
            if text not in table and text not in identical:
                problems.append(f"{path.name}: no translation of {text!r}")
        for key, value in table.items():
            if key not in ids:
                problems.append(f"{path.name}: {key!r} is no longer in the page")
            if sorted(re.findall(r"\{\d+\}", key)) != sorted(re.findall(r"\{\d+\}", value)):
                problems.append(f"{path.name}: the placeholders of {key!r} are not those of {value!r}")
            if not value.strip():
                problems.append(f"{path.name}: {key!r} is translated to nothing")
        print(f"{lang}: {len(table)} translations of {len(ids)} texts", file=sys.stderr)
    if problems:
        print("\n".join(problems[:60]), file=sys.stderr)
        if len(problems) > 60:
            print(f"... and {len(problems) - 60} more", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
