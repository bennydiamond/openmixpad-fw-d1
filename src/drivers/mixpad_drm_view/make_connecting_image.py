#!/usr/bin/env python3
"""Generate the 170x320 "Connecting to Wi-Fi" and "Connected" screens (32bpp BGRA raw bytes).

Shown by wifi_failover.sh in place of the recovery screen while the full failover mode tries the network that was just set up.
Outputs:
  - assets/screens/connecting_screen.png (preview)
  - assets/screens/connecting_screen.raw (installed as /oem/connecting_screen.raw)
  - assets/screens/connected_screen.png and .raw (installed as /oem/connected_screen.raw): shown from the moment the network
    is confirmed until the touch UI has loaded
"""

import os
from PIL import Image, ImageDraw, ImageFont

W, H = 170, 320


def _font(bold, size):
    for d in ("/usr/share/fonts/TTF", "/usr/share/fonts/truetype/dejavu"):
        f = os.path.join(d, "DejaVuSans-Bold.ttf" if bold else "DejaVuSans.ttf")
        if os.path.exists(f):
            return ImageFont.truetype(f, size)
    raise SystemExit("DejaVu Sans not found")


def _save(img, out_png, out_raw):
    os.makedirs(os.path.dirname(out_png), exist_ok=True)
    img.save(out_png)
    raw = bytearray()
    for y in range(H):
        for x in range(W):
            r, g, b = img.getpixel((x, y))
            raw.extend([b, g, r, 0])
    with open(out_raw, "wb") as f:
        f.write(raw)
    print(f"Generated {out_png} and {out_raw} ({len(raw)} bytes)")


def create_connecting_image(
    out_png="assets/screens/connecting_screen.png",
    out_raw="assets/screens/connecting_screen.raw",
):
    img = Image.new("RGB", (W, H), color=(14, 17, 24))
    draw = ImageDraw.Draw(img)
    draw.rectangle([(0, 0), (W - 1, H - 1)], outline=(40, 48, 64), width=1)

    font_dir = "/usr/share/fonts/TTF"
    font_bold = os.path.join(font_dir, "DejaVuSans-Bold.ttf")
    font_regular = os.path.join(font_dir, "DejaVuSans.ttf")
    if not os.path.exists(font_bold):
        font_dir = "/usr/share/fonts/truetype/dejavu"
        font_bold = os.path.join(font_dir, "DejaVuSans-Bold.ttf")
        font_regular = os.path.join(font_dir, "DejaVuSans.ttf")

    f_title = ImageFont.truetype(font_bold, 13)
    f_badge = ImageFont.truetype(font_bold, 9)
    f_label = ImageFont.truetype(font_bold, 9)
    f_big = ImageFont.truetype(font_bold, 12)
    f_sub = ImageFont.truetype(font_regular, 9)

    # Header
    draw.rectangle([(0, 0), (W - 1, 38)], fill=(20, 26, 38))
    draw.line([(0, 38), (W - 1, 38)], fill=(45, 55, 75), width=1)
    draw.rounded_rectangle([(10, 5), (96, 19)], radius=3, fill=(60, 140, 235))
    draw.text((14, 7), "CONNECTING", fill=(255, 255, 255), font=f_badge)
    draw.text((10, 22), "Wi-Fi Setup", fill=(255, 255, 255), font=f_title)

    # Card 1: what is happening
    draw.rounded_rectangle([(8, 46), (W - 9, 172)], radius=5, fill=(22, 28, 40), outline=(48, 60, 82), width=1)
    draw.text((16, 54), "TRYING YOUR WI-FI", fill=(140, 160, 190), font=f_label)
    draw.rounded_rectangle([(14, 70), (W - 15, 94)], radius=4, fill=(32, 42, 60))
    draw.text((22, 75), "Connecting...", fill=(80, 210, 255), font=f_big)
    draw.text((16, 106), "Checking the network and", fill=(210, 220, 235), font=f_sub)
    draw.text((16, 120), "the password you entered.", fill=(210, 220, 235), font=f_sub)
    draw.text((16, 142), "The normal screen returns", fill=(210, 220, 235), font=f_sub)
    draw.text((16, 156), "once you are connected.", fill=(210, 220, 235), font=f_sub)

    # Card 2: what happens on failure
    draw.rounded_rectangle([(8, 182), (W - 9, 308)], radius=5, fill=(36, 24, 20), outline=(140, 70, 40), width=1)
    draw.text((16, 192), "IF IT DOES NOT WORK:", fill=(255, 160, 90), font=f_label)
    draw.line([(16, 206), (W - 17, 206)], fill=(80, 45, 30), width=1)
    draw.text((16, 216), "After about 30 seconds", fill=(255, 220, 170), font=f_sub)
    draw.text((16, 230), "the setup screen comes", fill=(255, 220, 170), font=f_sub)
    draw.text((16, 244), "back. Reconnect to the", fill=(230, 220, 220), font=f_sub)
    draw.text((16, 258), "hotspot and check the", fill=(230, 220, 220), font=f_sub)
    draw.text((16, 272), "Wi-Fi password.", fill=(230, 220, 220), font=f_sub)

    os.makedirs(os.path.dirname(out_png), exist_ok=True)
    img.save(out_png)

    raw_bytes = bytearray()
    for y in range(H):
        for x in range(W):
            r, g, b = img.getpixel((x, y))
            raw_bytes.extend([b, g, r, 0])
    with open(out_raw, "wb") as f:
        f.write(raw_bytes)
    print(f"Generated {out_png} ({os.path.getsize(out_png)} bytes) and {out_raw} ({len(raw_bytes)} bytes)")


def create_connected_image(
    out_png="assets/screens/connected_screen.png",
    out_raw="assets/screens/connected_screen.raw",
):
    img = Image.new("RGB", (W, H), color=(14, 17, 24))
    draw = ImageDraw.Draw(img)
    draw.rectangle([(0, 0), (W - 1, H - 1)], outline=(40, 48, 64), width=1)
    f_title, f_badge, f_big, f_sub = (_font(True, 13), _font(True, 9), _font(True, 14), _font(False, 9))

    draw.rectangle([(0, 0), (W - 1, 38)], fill=(20, 26, 38))
    draw.line([(0, 38), (W - 1, 38)], fill=(45, 55, 75), width=1)
    draw.rounded_rectangle([(10, 5), (92, 19)], radius=3, fill=(40, 180, 100))
    draw.text((14, 7), "CONNECTED", fill=(10, 12, 16), font=f_badge)
    draw.text((10, 22), "Wi-Fi Setup", fill=(255, 255, 255), font=f_title)

    # A tick in a circle
    cx, cy, r = W // 2, 118, 42
    draw.ellipse([(cx - r, cy - r), (cx + r, cy + r)], outline=(40, 180, 100), width=4)
    draw.line([(cx - 20, cy + 2), (cx - 6, cy + 17), (cx + 22, cy - 15)], fill=(40, 180, 100), width=6, joint="curve")

    draw.text((W // 2, 190), "Wi-Fi connected", fill=(255, 255, 255), font=f_big, anchor="mm")
    draw.rounded_rectangle([(8, 216), (W - 9, 290)], radius=5, fill=(22, 28, 40), outline=(48, 60, 82), width=1)
    draw.text((W // 2, 238), "Starting the normal", fill=(210, 220, 235), font=f_sub, anchor="mm")
    draw.text((W // 2, 254), "screen. This takes", fill=(210, 220, 235), font=f_sub, anchor="mm")
    draw.text((W // 2, 270), "a few seconds.", fill=(210, 220, 235), font=f_sub, anchor="mm")

    _save(img, out_png, out_raw)


if __name__ == "__main__":
    create_connecting_image()
    create_connected_image()
