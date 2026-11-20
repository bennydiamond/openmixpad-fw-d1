#!/usr/bin/env python3
"""Generate the 170x320 Web UI Password Recovery screen (32bpp BGRA raw bytes)."""

import os
from PIL import Image, ImageDraw, ImageFont

W, H = 170, 320


def create_pw_recovery_image(
    out_png="docs/hardware/images/pw_recovery_screen.png",
    out_raw="assets/screens/pw_recovery_screen.raw",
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
    f_card_label = ImageFont.truetype(font_bold, 9)
    f_highlight = ImageFont.truetype(font_bold, 11)
    f_sub = ImageFont.truetype(font_regular, 9)

    # Header
    draw.rectangle([(0, 0), (W - 1, 38)], fill=(20, 26, 38))
    draw.line([(0, 38), (W - 1, 38)], fill=(45, 55, 75), width=1)
    draw.rounded_rectangle([(10, 5), (92, 19)], radius=3, fill=(230, 130, 20))
    draw.text((14, 7), "PW RECOVERY", fill=(10, 12, 16), font=f_badge)
    draw.rounded_rectangle([(98, 5), (W - 10, 19)], radius=3, fill=(40, 50, 70))
    draw.text((104, 7), "3 MIN", fill=(200, 220, 245), font=f_badge)
    draw.text((10, 22), "Web UI Unlocked", fill=(255, 255, 255), font=f_title)

    # Card 1: Instructions
    draw.rounded_rectangle([(8, 46), (W - 9, 172)], radius=5, fill=(22, 28, 40), outline=(48, 60, 82), width=1)
    draw.text((16, 54), "AUTH DISABLED (3 MIN):", fill=(140, 160, 190), font=f_card_label)
    draw.rounded_rectangle([(14, 70), (W - 15, 92)], radius=4, fill=(32, 42, 60))
    draw.text((22, 75), "https://<device-ip>", fill=(80, 210, 255), font=f_highlight)
    draw.text((16, 102), "Open Web UI without a", fill=(210, 220, 235), font=f_sub)
    draw.text((16, 116), "password, then set a new", fill=(210, 220, 235), font=f_sub)
    draw.text((16, 130), "password in System & Time.", fill=(210, 220, 235), font=f_sub)

    # Card 2: Auto-lock behavior
    draw.rounded_rectangle([(8, 182), (W - 9, 308)], radius=5, fill=(36, 24, 20), outline=(140, 70, 40), width=1)
    draw.text((16, 192), "AUTO-LOCK & RESUME:", fill=(255, 160, 90), font=f_card_label)
    draw.line([(16, 206), (W - 17, 206)], fill=(80, 45, 30), width=1)
    draw.text((16, 216), "• Re-locks in 3 minutes", fill=(255, 220, 170), font=f_sub)
    draw.text((16, 234), "• Saving a new password", fill=(230, 220, 220), font=f_sub)
    draw.text((24, 248), "immediately re-locks", fill=(230, 220, 220), font=f_sub)
    draw.text((24, 262), "and resumes normal LCD.", fill=(230, 220, 220), font=f_sub)

    os.makedirs(os.path.dirname(out_png), exist_ok=True)
    os.makedirs(os.path.dirname(out_raw), exist_ok=True)
    img.save(out_png)

    raw_bytes = bytearray()
    for y in range(H):
        for x in range(W):
            r, g, b = img.getpixel((x, y))
            raw_bytes.extend([b, g, r, 0])

    with open(out_raw, "wb") as f:
        f.write(raw_bytes)
    print(f"Generated {out_png} ({os.path.getsize(out_png)} bytes) and {out_raw} ({len(raw_bytes)} bytes)")


if __name__ == "__main__":
    create_pw_recovery_image()

