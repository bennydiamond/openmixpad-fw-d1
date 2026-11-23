"""Writes the report of a run: one HTML file that refers to every picture in png/, and a self-contained copy when it fits."""

from __future__ import annotations

import base64
import html
import statistics
from collections import defaultdict
from pathlib import Path
from typing import Any

from engine import Run, StepResult, ViewResult

CSS = """
body{font:14px/1.45 system-ui,sans-serif;background:#0f1522;color:#e5e7eb;margin:0;padding:24px 20px;max-width:1500px;margin:auto}
h1{font-size:22px}h2{font-size:17px;margin:28px 0 8px;border-bottom:1px solid #26334d;padding-bottom:4px}
table{border-collapse:collapse}td,th{padding:3px 10px;border-bottom:1px solid #1d2a44;text-align:left}
.pass{color:#34d399}.fail{color:#fb7185;font-weight:700}.review{color:#fbbf24;font-weight:700}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(360px,1fr));gap:10px}
.card{background:#141c2e;border:1px solid #26334d;border-radius:8px;padding:8px}
.card.fail{border-color:#fb7185}.card.review{border-color:#fbbf24}
.pics{display:flex;gap:8px;align-items:flex-start}.pics figure{margin:0;font-size:11px;color:#9ca3af}
.pics img{display:block;background:#000;border-radius:6px}
.pv img{width:120px}.lcd img{width:85px;image-rendering:pixelated}
.k{color:#9ca3af;font-size:12px}code{font-size:11px;word-break:break-all}
.sw{display:inline-block;width:11px;height:11px;border-radius:3px;vertical-align:-1px;border:1px solid #0006}
"""


def _sw(c: Any) -> str:
    return f'<span class="sw" style="background:rgb{tuple(c)}"></span>{tuple(c)}' if c else "-"


def _view(label: str, v: ViewResult, cls: str) -> str:
    pic = f'<img src="png/{html.escape(v.picture)}" alt="{label}">' if v.picture else "<i>no picture</i>"
    return f'<figure class="{cls}">{pic}<figcaption>{label}: <span class="{v.verdict}">{v.verdict}</span></figcaption></figure>'


def _card(r: StepResult) -> str:
    import json

    detail = []
    for label, v in (("preview", r.preview), ("LCD", r.lcd)):
        detail.append(
            f'<div class="k">{label}: glyph {_sw(v.glyph)} fill {_sw(v.fill)} outline {_sw(v.outline)}'
            + (f'<br><span class="fail">{html.escape(v.detail)}</span>' if v.detail else "")
            + "</div>"
        )
    cross = f' &middot; views agree: <span class="{r.cross}">{r.cross}</span>' if r.cross else ""
    return (
        f'<div class="card {r.verdict}"><b>{html.escape(r.case)}</b><br>step <b>{html.escape(r.step)}</b>, state '
        f"<code>{html.escape(r.state)}</code> &middot; <span class=\"{r.verdict}\">{r.verdict}</span>{cross}"
        f'<div class="pics"><div class="pv">{_view("preview", r.preview, "pv")}</div><div class="lcd">{_view("LCD", r.lcd, "lcd")}</div></div>'
        f'<div class="k">expect: <code>{html.escape(json.dumps(r.expect))}</code></div>{"".join(detail)}'
        f'<details><summary class="k">widget</summary><code>{html.escape(json.dumps(r.slot))}</code></details></div>'
    )


def write(out: Path, run: Run, meta: dict[str, Any]) -> None:
    res = run.results
    count = lambda rows, v: sum(r.verdict == v for r in rows)  # noqa: E731
    groups: dict[str, list[StepResult]] = defaultdict(list)
    for r in res:
        groups[r.group].append(r)
    parts = [f"<!doctype html><meta charset=utf-8><title>Colour end-to-end, phase {meta['phase']}</title><style>{CSS}</style>"]
    parts.append(f"<h1>Colour end-to-end tests, phase {meta['phase']} ({html.escape(meta['tier'])} tier)</h1>")
    parts.append(
        "<table>"
        + "".join(f"<tr><th>{html.escape(k)}</th><td>{html.escape(str(v))}</td></tr>" for k, v in meta.items())
        + "</table>"
    )
    rm = run.render_ms
    parts.append("<h2>Summary</h2><table><tr><th>Group</th><th>Steps</th><th>Pass</th><th>Fail</th><th>Review</th></tr>")
    for g, rows in groups.items():
        parts.append(
            f"<tr><td>{html.escape(g)}</td><td>{len(rows)}</td><td class=pass>{count(rows, 'pass')}</td>"
            f"<td class=fail>{count(rows, 'fail')}</td><td class=review>{count(rows, 'review')}</td></tr>"
        )
    parts.append(
        f"<tr><th>Total</th><th>{len(res)}</th><th class=pass>{count(res, 'pass')}</th><th class=fail>{count(res, 'fail')}</th>"
        f"<th class=review>{count(res, 'review')}</th></tr></table>"
    )
    cost = f"{len(rm)} previews, median {statistics.median(rm):.0f} ms, slowest {max(rm):.0f} ms" if rm else "no previews"
    parts.append(f"<p class=k>Page saves on the device: {run.page_saves}. Render + transfer time: {cost}.</p>")
    for n in run.notes:
        parts.append(f"<p class=review>{html.escape(n)}</p>")
    if run.memory_kb:
        parts.append("<p class=k>Memory of the UI process (resident, kB): " + ", ".join(f"{html.escape(a)} {b}" for a, b in run.memory_kb) + ".</p>")
    if run.checks:
        parts.append(f"<h2>Checks that are not one widget ({sum(1 for c in run.checks if not c[2])} failed of {len(run.checks)})</h2><table>")
        parts.append("<tr><th>Group</th><th>Check</th><th>Result</th><th>Detail</th></tr>")
        for g, n, ok, d in run.checks:
            parts.append(f"<tr><td>{html.escape(g)}</td><td>{html.escape(n)}</td><td class={'pass' if ok else 'fail'}>{'pass' if ok else 'FAIL'}</td><td class=k>{html.escape(d)}</td></tr>")
        parts.append("</table>")
    bad = [r for r in res if r.verdict != "pass"]
    parts.append(f"<h2>Failures and reviews ({len(bad)})</h2>")
    parts.append('<div class="grid">' + "".join(_card(r) for r in bad) + "</div>" if bad else "<p class=pass>None.</p>")
    parts.append("<h2>Every scenario</h2>")
    for g, rows in groups.items():
        parts.append(f"<h2>{html.escape(g)} ({len(rows)})</h2><div class=\"grid\">" + "".join(_card(r) for r in rows) + "</div>")
    parts.append(
        "<h2>Reading notes</h2><p class=k>Both views of every scenario must be right: the dialog's preview (340x640, drawn offscreen) "
        "and the real LCD (170x320, captured from the panel); they must also agree with each other. "
        "Not covered: animation, scrolling text, touch behaviour, translations.</p>"
    )
    text = "\n".join(parts)
    (out / "report.html").write_text(text)
    pngs = list((out / "png").glob("*.png"))
    if sum(p.stat().st_size for p in pngs) < 11 * 1024 * 1024:
        emb = text
        for p in pngs:
            emb = emb.replace(f'src="png/{html.escape(p.name)}"', "src=\"data:image/png;base64," + base64.b64encode(p.read_bytes()).decode() + '"')
        (out / "report_single_file.html").write_text(emb)
