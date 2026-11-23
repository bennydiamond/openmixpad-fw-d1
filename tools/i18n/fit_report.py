#!/usr/bin/env python3
"""Builds the report of French (or another language's) words that a card clips or scrolls where the English word fits.

Input: <dir>/results.json and the pictures, written by test/l10n_fit_report_test.dart (scripts/i18n.sh fit runs both).
Output: <dir>/report.html, and for each divergence one picture with the English card on the left and the other language's on
the right (<dir>/pairs/).
"""

from __future__ import annotations

import html
import json
import struct
import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tests" / "e2e_colours"))
import pngio  # noqa: E402

KIND_TEXT = {
    "fit": "fits",
    "wrap": "wraps onto another line",
    "shrink": "is drawn smaller to fit",
    "scroll": "scrolls (the marquee runs)",
    "ellipsis": "is cut with an ellipsis",
    "overflow": "overflows its row (clipped)",
    "none": "not shown",
}


def write_png(path: Path, width: int, height: int, pixels: bytearray) -> None:
    raw = b"".join(b"\x00" + bytes(pixels[y * width * 3 : (y + 1) * width * 3]) for y in range(height))

    def chunk(tag: bytes, data: bytes) -> bytes:
        body = tag + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    path.write_bytes(
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(bytes(raw), 6))
        + chunk(b"IEND", b"")
    )


def pair(directory: Path, stem: str) -> str:
    """One picture: the English card, a gap, the other language's card (cropped to the card)."""
    images = [pngio.decode((directory / f"{stem}.{lang}.png").read_bytes()) for lang in ("en", "fr")]
    boxes = [pngio.find_cards(img, 40) for img in images]
    crops = []
    for img, found in zip(images, boxes, strict=True):
        box = found[0] if found else pngio.Box(0, 0, img.w, img.h)  # type: ignore[call-arg]
        crops.append((img, box))
    gap = 24
    height = max(b.h for _, b in crops) + 16
    width = sum(b.w for _, b in crops) + gap + 16
    pixels = bytearray(width * height * 3)
    x0 = 8
    for img, b in crops:
        for y in range(b.h):
            for x in range(b.w):
                r, g, bl = img.px(b.x0 + x, b.y0 + y)
                o = ((8 + y) * width + x0 + x) * 3
                pixels[o : o + 3] = bytes((r, g, bl))
        x0 += b.w + gap
    (directory / "pairs").mkdir(exist_ok=True)
    write_png(directory / "pairs" / f"{stem}.png", width, height, pixels)
    return f"pairs/{stem}.png"


def main() -> int:
    directory = Path(sys.argv[1])
    lang = sys.argv[2] if len(sys.argv) > 2 else "fr"
    results = json.loads((directory / "results.json").read_text())
    shown = [r for r in results if r.get("shown")]
    diverge = [r for r in shown if r.get("divergent")]
    both = [r for r in shown if not r.get("divergent") and r["en"]["kind"] not in ("fit", "none") and r["fr"]["kind"] not in ("fit", "none")]
    by_size: dict[str, int] = {}
    for r in diverge:
        by_size[r["size"]] = by_size.get(r["size"], 0) + 1
    words = sorted({(r["domain"], r["device_class"], r["attribute"], r["value"]) for r in diverge})

    p = [
        "<!doctype html><meta charset=utf-8><title>Words that do not fit</title>",
        "<style>body{font:14px system-ui;background:#111;color:#ddd;margin:24px;max-width:1200px}h1,h2{color:#fff}"
        "table{border-collapse:collapse;width:100%}td,th{border:1px solid #333;padding:6px 8px;text-align:left;vertical-align:top}"
        "th{background:#1b1b1b}img{image-rendering:auto;border:1px solid #333;margin:4px 0}.bad{color:#fb7185}.ok{color:#34d399}"
        ".dim{color:#889}code{background:#1b1b1b;padding:1px 4px;border-radius:3px}</style>",
        f"<h1>{html.escape(lang)} words that a card clips or scrolls where the English one fits</h1>",
        "<p class=dim>Every state word Home Assistant has for the domains the device draws, in English and in "
        f"<b>{html.escape(lang)}</b>, drawn by the real cards with the device's own font (PingFang, checked against the real LCD: "
        "&ldquo;Unlocked&rdquo; at 20 px is 84 px wide on both), at 1u, 2u and 3u, on a card named &ldquo;Living room&rdquo;. "
        "&ldquo;Scrolls&rdquo; is the marquee that runs when a line is wider than its box; &ldquo;cut&rdquo; is an ellipsis; "
        "&ldquo;smaller&rdquo; is a chip that scales its text down to fit; &ldquo;overflows&rdquo; is a row that does not fit and is clipped. Green: fits. Red: the {lang} word is worse than the English one. Grey: cut or scrolled in English too (no divergence). The pictures show the first frame of a scrolling line.</p>",
        f"<h2>Summary</h2><p><b>{len(diverge)}</b> (word, size) cases diverge, out of {len(shown)} where the word is shown at all "
        f"({len(results) - len(shown)} are not shown by the card at that size). "
        f"By size: {', '.join(f'{k} {v}' for k, v in sorted(by_size.items())) or 'none'}. "
        f"<b>{len(words)}</b> distinct words are concerned. "
        f"Of the {len(diverge)}: <b class=bad>{sum(1 for r in diverge if r['fr']['kind'] in ('ellipsis', 'overflow'))}</b> are cut "
        "(the word can <i>never</i> be read in full: an ellipsis does not move), "
        f"<b class=bad>{sum(1 for r in diverge if r['fr']['kind'] == 'scroll')}</b> scroll (readable by waiting a few seconds, "
        "but the card is no longer still) and "
        f"<b class=bad>{sum(1 for r in diverge if r['fr']['kind'] == 'shrink')}</b> are drawn smaller (a chip shrinks its text to fit). "
        f"<span class=dim>{len(both)} more are cut or scrolled in <i>both</i> languages (no divergence, not listed).</span></p>",
    ]
    p.append("<h2>The words</h2><table><tr><th>Domain / device class</th><th>State</th><th>English</th>"
             f"<th>{html.escape(lang)}</th><th>1u</th><th>2u</th><th>3u</th></tr>")
    index = {(r["domain"], r["device_class"], r["attribute"], r["value"], r["size"]): r for r in shown}
    for domain, dc, attr, value in words:
        any_row = next(r for r in diverge if (r["domain"], r["device_class"], r["attribute"], r["value"]) == (domain, dc, attr, value))
        cells = []
        for size in ("small", "medium", "large"):
            r = index.get((domain, dc, attr, value, size))
            if not r:
                cells.append("<td class=dim>not shown</td>")
            elif r["divergent"]:
                cells.append(f"<td class=bad>{KIND_TEXT[r['fr']['kind']]}<br><span class=dim>en: {KIND_TEXT[r['en']['kind']]}</span></td>")
            elif r["fr"]["kind"] == "fit":
                cells.append("<td class=ok>fits</td>")
            else:
                cells.append(f"<td class=dim>{KIND_TEXT.get(r['fr']['kind'], r['fr']['kind'])}<br>(in English too)</td>")
        label = f"{domain}" + (f" / {dc}" if dc else "") + (f" ({attr})" if attr != "state" else "")
        p.append(f"<tr><td>{html.escape(label)}</td><td><code>{html.escape(value)}</code></td><td>{html.escape(any_row['en']['word'])}</td>"
                 f"<td><b>{html.escape(any_row['fr']['word'])}</b></td>{''.join(cells)}</tr>")
    p.append("</table><h2>The pictures</h2><p class=dim>English card on the left, "
             f"{html.escape(lang)} on the right, as the LCD draws them (2x).</p>")
    for r in sorted(diverge, key=lambda r: (r["domain"], r["device_class"], r["value"], r["size"])):
        picture = pair(directory, r["png"])
        label = f"{r['domain']}" + (f" / {r['device_class']}" if r["device_class"] else "") + f" · {r['value']} · {r['size']}"
        texts = "; ".join(
            html.escape(n["text"]) + (f" (needs {n['natural']} px, scaled to {int(n['scale'] * 100)} %)" if n["kind"] == "shrink" else f" (needs {n['natural']} px, has {n['box']} px)")
            for n in r["fr"]["nodes"]
        )
        p.append(f"<div style='display:inline-block;vertical-align:top;margin:0 16px 16px 0'><b>{html.escape(label)}</b><br>"
                 f"<img src='{picture}'><br><span class=dim>{html.escape(r['en']['word'])} {KIND_TEXT[r['en']['kind']]}"
                 f" &rarr; <b>{html.escape(r['fr']['word'])}</b> <span class=bad>{KIND_TEXT[r['fr']['kind']]}</span><br>{texts}</span></div>")
    (directory / "report.html").write_text("\n".join(p))
    print(f"{len(diverge)} divergent cases, {len(words)} words; {directory / 'report.html'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
