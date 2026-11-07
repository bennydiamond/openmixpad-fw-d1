#!/usr/bin/env python3
"""
make_test_image.py - Generates 170x320 Orientation and Color Calibration Images for MixPad D1
Outputs both PNG (preview) and raw 32-bit BGRA bytes for direct piping to /dev/fb0.
"""

import sys
from PIL import Image, ImageDraw, ImageFont

W, H = 170, 320

def create_orientation_pattern(out_png="orientation_test.png", out_raw="orientation_test.raw"):
    img = Image.new('RGB', (W, H), color=(20, 24, 32))
    draw = ImageDraw.Draw(img)

    # Outer 2px border
    draw.rectangle([(0, 0), (W-1, H-1)], outline=(255, 255, 255), width=2)

    # 4 Corner color patches (34x34)
    # Top-Left: RED (0,0)
    draw.rectangle([(2, 2), (35, 35)], fill=(230, 40, 40))
    # Top-Right: GREEN (169, 0)
    draw.rectangle([(W-36, 2), (W-3, 35)], fill=(40, 220, 40))
    # Bottom-Left: BLUE (0, 319)
    draw.rectangle([(2, H-36), (35, H-3)], fill=(40, 80, 240))
    # Bottom-Right: YELLOW (169, 319)
    draw.rectangle([(W-36, H-36), (W-3, H-3)], fill=(240, 220, 40))

    try:
        font = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 16)
        font_sm = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 11)
    except Exception:
        font = ImageFont.load_default()
        font_sm = font

    # Corner Labels
    draw.text((8, 10), "TL", fill=(255, 255, 255), font=font)
    draw.text((W-30, 10), "TR", fill=(0, 0, 0), font=font)
    draw.text((8, H-28), "BL", fill=(255, 255, 255), font=font)
    draw.text((W-30, H-28), "BR", fill=(0, 0, 0), font=font)

    # TOP Label
    draw.text((55, 12), "▲ TOP ▲", fill=(255, 255, 255), font=font_sm)
    draw.text((60, 26), "Y = 0", fill=(180, 180, 180), font=font_sm)

    # Large Arrow pointing UP
    arrow_pts = [
        (W//2, 55),          # Peak
        (W//2 - 35, 95),     # Left wing
        (W//2 - 15, 95),     # Left inner
        (W//2 - 15, 140),    # Left stem
        (W//2 + 15, 140),    # Right stem
        (W//2 + 15, 95),     # Right inner
        (W//2 + 35, 95),     # Right wing
    ]
    draw.polygon(arrow_pts, fill=(0, 200, 255), outline=(255, 255, 255))
    draw.text((65, 100), "UP", fill=(0, 0, 0), font=font)

    # Center Crosshair & Coordinates
    cx, cy = W // 2, H // 2
    draw.line([(cx - 25, cy), (cx + 25, cy)], fill=(255, 255, 0), width=2)
    draw.line([(cx, cy - 25), (cx, cy + 25)], fill=(255, 255, 0), width=2)
    draw.ellipse([(cx-6, cy-6), (cx+6, cy+6)], outline=(255, 255, 0), width=2)
    draw.text((cx - 35, cy + 10), f"({cx},{cy})", fill=(255, 255, 0), font=font_sm)

    # Left / Right side text
    draw.text((8, cy - 10), "◄ L", fill=(255, 160, 0), font=font_sm)
    draw.text((W - 28, cy - 10), "R ►", fill=(255, 160, 0), font=font_sm)

    # Color bars
    bar_y = 210
    bar_h = 16
    colors = [
        ("RED", (255, 0, 0)),
        ("GRN", (0, 255, 0)),
        ("BLU", (0, 0, 255)),
        ("WHT", (255, 255, 255)),
    ]
    for i, (name, col) in enumerate(colors):
        bx = 15 + i * 36
        draw.rectangle([(bx, bar_y), (bx + 32, bar_y + bar_h)], fill=col)
        draw.text((bx + 4, bar_y + 20), name, fill=(200, 200, 200), font=font_sm)

    # BOTTOM Label
    draw.text((45, H - 36), "▼ BOTTOM ▼", fill=(255, 255, 255), font=font_sm)
    draw.text((55, H - 22), "Y = 319", fill=(180, 180, 180), font=font_sm)

    img.save(out_png)

    # Convert to 32-bit BGRA (B, G, R, 0)
    raw_bytes = bytearray()
    for y in range(H):
        for x in range(W):
            r, g, b = img.getpixel((x, y))
            raw_bytes.extend([b, g, r, 0])

    with open(out_raw, "wb") as f:
        f.write(raw_bytes)

    print(f"Saved: {out_png} and {out_raw} ({len(raw_bytes)} bytes)")

if __name__ == '__main__':
    create_orientation_pattern()

