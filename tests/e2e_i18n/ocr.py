"""Reads the words off a picture of a card with tesseract (English data only on this host): the picture is upscaled and made
black on white, and the match is made on text with accents and case folded, so a French word is found by its unaccented
spelling. A match is a proof that the word is on the picture; a miss is for a person to look at (the picture is in the report)."""

from __future__ import annotations

import difflib
import io
import re
import subprocess
import tempfile
import unicodedata

from PIL import Image, ImageOps


def fold(text: str) -> str:
    text = unicodedata.normalize("NFKD", text)
    text = "".join(c for c in text if not unicodedata.combining(c))
    return re.sub(r"[^a-z0-9 ]+", " ", text.lower()).strip()


def read(png: bytes) -> str:
    """The text of the picture: the card is dark and its words are lighter, so the luminance is cut at a few levels, made black
    on white, and every cut is read."""
    im = Image.open(io.BytesIO(png)).convert("RGB")
    grey = im.resize((im.width * 3, im.height * 3), Image.LANCZOS).convert("L")
    text = []
    for level in (70, 90, 110):
        pic = ImageOps.expand(ImageOps.invert(grey.point(lambda v, t=level: 255 if v > t else 0)).convert("L"), border=30, fill=255)
        with tempfile.NamedTemporaryFile(suffix=".png") as f:
            pic.save(f.name)
            text.append(subprocess.run(["tesseract", f.name, "stdout", "--psm", "6"], capture_output=True, text=True, timeout=60).stdout)
    return "\n".join(text)


def contains(text: str, word: str, ratio: float = 0.8) -> bool:
    """Whether `word` is among the words of `text` (accents and case folded; a close spelling counts, for tesseract's slips)."""
    want = fold(word)
    have = fold(text)
    if not want:
        return True
    if want in have:
        return True
    n = len(want.split())
    tokens = have.split()
    for i in range(len(tokens)):
        chunk = " ".join(tokens[i : i + n])
        if difflib.SequenceMatcher(None, want, chunk).ratio() >= ratio:
            return True
    return False
