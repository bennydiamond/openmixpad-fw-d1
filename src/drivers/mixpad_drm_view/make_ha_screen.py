#!/usr/bin/env python3
"""
make_ha_screen.py - Generates the 170x320 Home Assistant Startup/Idle Screen
Outputs:
  - home_assistant_screen.png (visual preview)
  - home_assistant_screen.raw (32bpp BGRA raw bytes for DRM/FB)
"""

import os
from PIL import Image, ImageDraw, ImageFont

W, H = 170, 320

def create_ha_screen(icon_path="assets/screens/ha_icon.png", out_png="assets/screens/home_assistant_screen.png", out_raw="assets/screens/home_assistant_screen.raw"):
    img = Image.new('RGB', (W, H), color=(14, 17, 23))
    draw = ImageDraw.Draw(img)

    # Load and scale HA icon
    if os.path.exists(icon_path):
        icon = Image.open(icon_path).convert("RGBA")
        target_size = 96
        icon = icon.resize((target_size, target_size), Image.Resampling.LANCZOS)
        
        # Center horizontally and vertically (slightly higher to accommodate text)
        icon_x = (W - target_size) // 2
        icon_y = (H - target_size) // 2 - 20
        img.paste(icon, (icon_x, icon_y), icon)

    # Fonts
    font_bold = "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf"
    font_regular = "/usr/share/fonts/TTF/DejaVuSans.ttf"

    f_title = ImageFont.truetype(font_bold, 12)
    f_sub = ImageFont.truetype(font_regular, 9)

    # Text below logo
    text_title = "Home Assistant"
    bbox_t = draw.textbbox((0, 0), text_title, font=f_title)
    w_t = bbox_t[2] - bbox_t[0]
    draw.text(((W - w_t) // 2, icon_y + target_size + 16), text_title, fill=(255, 255, 255), font=f_title)

    text_sub = "MixPad D1"
    bbox_s = draw.textbbox((0, 0), text_sub, font=f_sub)
    w_s = bbox_s[2] - bbox_s[0]
    draw.text(((W - w_s) // 2, icon_y + target_size + 34), text_sub, fill=(100, 150, 200), font=f_sub)

    # Subtle bottom hint
    text_hint = "Standby"
    bbox_h = draw.textbbox((0, 0), text_hint, font=f_sub)
    w_h = bbox_h[2] - bbox_h[0]
    draw.text(((W - w_h) // 2, H - 24), text_hint, fill=(70, 80, 95), font=f_sub)

    # Save PNG
    img.save(out_png)

    # Convert to 32-bit BGRA (B, G, R, 0)
    raw_bytes = bytearray()
    for y in range(H):
        for x in range(W):
            r, g, b = img.getpixel((x, y))
            raw_bytes.extend([b, g, r, 0])

    with open(out_raw, "wb") as f:
        f.write(raw_bytes)

    print(f"Generated {out_png} ({os.path.getsize(out_png)} bytes) and {out_raw} ({len(raw_bytes)} bytes)")

if __name__ == "__main__":
    create_ha_screen()

