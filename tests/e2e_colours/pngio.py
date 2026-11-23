"""Reads the pictures the tests take and measures colours in them (Python standard library only)."""

from __future__ import annotations

import struct
import zlib
from collections import Counter
from dataclasses import dataclass

Rgb = tuple[int, int, int]


class Image:
    """A decoded 8-bit PNG (RGB or RGBA); `px(x, y)` is the colour at a position."""

    def __init__(self, width: int, height: int, rows: list[bytes], channels: int) -> None:
        self.w, self.h, self.rows, self.ch = width, height, rows, channels

    def px(self, x: int, y: int) -> Rgb:
        r = self.rows[y]
        i = x * self.ch
        return r[i], r[i + 1], r[i + 2]


def decode(data: bytes) -> Image:
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos, idat, w = 8, b"", 0
    h = depth = ctype = 0
    while pos < len(data):
        (n,) = struct.unpack(">I", data[pos : pos + 4])
        kind = data[pos + 4 : pos + 8]
        body = data[pos + 8 : pos + 8 + n]
        pos += 12 + n
        if kind == b"IHDR":
            w, h, depth, ctype, _, _, interlace = struct.unpack(">IIBBBBB", body)
            if depth != 8 or ctype not in (2, 6) or interlace:
                raise ValueError(f"unsupported PNG (depth {depth}, type {ctype}, interlace {interlace})")
        elif kind == b"IDAT":
            idat += body
        elif kind == b"IEND":
            break
    ch = 3 if ctype == 2 else 4
    raw = zlib.decompress(idat)
    stride = w * ch
    rows: list[bytes] = []
    prev = bytearray(stride)
    p = 0
    for _ in range(h):
        f = raw[p]
        line = bytearray(raw[p + 1 : p + 1 + stride])
        p += 1 + stride
        if f == 1:
            for i in range(ch, stride):
                line[i] = (line[i] + line[i - ch]) & 255
        elif f == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 255
        elif f == 3:
            for i in range(stride):
                left = line[i - ch] if i >= ch else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 255
        elif f == 4:
            for i in range(stride):
                a = line[i - ch] if i >= ch else 0
                b = prev[i]
                c = prev[i - ch] if i >= ch else 0
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                pred = a if pa <= pb and pa <= pc else (b if pb <= pc else c)
                line[i] = (line[i] + pred) & 255
        rows.append(bytes(line))
        prev = line
    return Image(w, h, rows, ch)


def dist(a: Rgb, b: Rgb) -> float:
    return ((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2 + (a[2] - b[2]) ** 2) ** 0.5


def chroma(c: Rgb) -> int:
    return max(c) - min(c)


def lum(c: Rgb) -> float:
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]


def blend(c: Rgb, alpha: float, over: Rgb = (0, 0, 0)) -> Rgb:
    return tuple(round(c[i] * alpha + over[i] * (1 - alpha)) for i in range(3))  # type: ignore[return-value]


def hex_to_rgb(s: str) -> Rgb:
    s = s.lstrip("#")
    return int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16)


@dataclass
class Box:
    x0: int
    y0: int
    x1: int  # exclusive
    y1: int  # exclusive

    @property
    def w(self) -> int:
        return self.x1 - self.x0

    @property
    def h(self) -> int:
        return self.y1 - self.y0


def _lit(c: Rgb) -> bool:
    return c[0] + c[1] + c[2] > 36


def find_cards(img: Image, min_h: int) -> list[Box]:
    """The cards on a picture, top to bottom: runs of rows that are not black, split by black gaps."""
    runs: list[tuple[int, int]] = []
    start = None
    for y in range(img.h):
        row_lit = any(_lit(img.px(x, y)) for x in range(0, img.w, 2))
        if row_lit and start is None:
            start = y
        elif not row_lit and start is not None:
            runs.append((start, y))
            start = None
    if start is not None:
        runs.append((start, img.h))
    boxes = []
    for y0, y1 in runs:
        if y1 - y0 < min_h:
            continue
        xs = [x for x in range(img.w) if any(_lit(img.px(x, y)) for y in range(y0, y1, 2))]
        if xs:
            boxes.append(Box(xs[0], y0, xs[-1] + 1, y1))
    return boxes


@dataclass
class Metrics:
    fill: Rgb
    outline: Rgb
    glyph: Rgb | None  # the dominant saturated colour of the icon and value
    glyph_px: int
    # every saturated colour cluster of the card (the cores of the clusters of at least a few pixels), not only the dominant
    glyphs: tuple[Rgb, ...] = ()


def measure(img: Image, box: Box, scale: float) -> Metrics:
    """Measures one card: the flat fill, the outline, and the dominant saturated colour of the glyphs."""
    inset = max(4, round(7 * scale))
    pts = [
        img.px(x, y)
        for y in range(box.y0 + inset, box.y1 - inset)
        for x in range(box.x0 + inset, box.x1 - inset)
    ]
    ordered = sorted(pts, key=lambda c: (c[0], c[1], c[2]))
    fill = ordered[len(ordered) // 2] if ordered else (0, 0, 0)
    # The median of each channel, so a few glyph pixels cannot move it.
    fill = tuple(sorted(p[i] for p in pts)[len(pts) // 2] for i in range(3))  # type: ignore[assignment]
    cx0, cx1 = box.x0 + box.w * 3 // 10, box.x1 - box.w * 3 // 10
    edge: list[Rgb] = []
    for y in range(box.y0, box.y0 + max(2, round(3 * scale))):
        edge += [img.px(x, y) for x in range(cx0, cx1)]
    edge.sort(key=lambda c: (chroma(c), lum(c)), reverse=True)
    top = edge[: max(1, len(edge) // 3)]
    outline = tuple(sorted(p[i] for p in top)[len(top) // 2] for i in range(3))  # type: ignore[assignment]
    bins: Counter[Rgb] = Counter()
    members: dict[Rgb, list[Rgb]] = {}
    # Bright glyph colours first; a dark custom colour (such as #9F1239) is looked for only when no bright one exists,
    # so the dark tinted fill of a pill or of the card is never taken for the glyph.
    for floor in (100, 45):
        for c in pts:
            if chroma(c) >= 40 and lum(c) >= floor and dist(c, fill) > 30:
                k = (c[0] // 32, c[1] // 32, c[2] // 32)
                bins[k] += 1
                members.setdefault(k, []).append(c)
        if bins and sum(bins.values()) >= 6:
            break
        bins.clear()
        members.clear()
    glyph, n = None, 0
    if bins:
        k, n = bins.most_common(1)[0]
        mem = sorted(members[k], key=chroma, reverse=True)
        mem = mem[: max(1, len(mem) // 2)]  # the cores of the glyphs, not their blended edges
        glyph = tuple(round(sum(p[i] for p in mem) / len(mem)) for i in range(3))  # type: ignore[assignment]
    # All the clusters, dark ones too (a dark custom colour such as #FF00AA is darker than a bright built-in one).
    all_members: dict[Rgb, list[Rgb]] = {}
    for c in pts:
        if chroma(c) >= 40 and lum(c) >= 45 and dist(c, fill) > 30:
            all_members.setdefault((c[0] // 32, c[1] // 32, c[2] // 32), []).append(c)
    every: list[Rgb] = []
    for mem in all_members.values():
        if len(mem) >= max(4, round(5 * scale)):
            core = sorted(mem, key=chroma, reverse=True)
            core = core[: max(1, len(core) // 2)]
            every.append(tuple(round(sum(p[i] for p in core) / len(core)) for i in range(3)))  # type: ignore[arg-type]
    return Metrics(fill, outline, glyph, n, tuple(every))
