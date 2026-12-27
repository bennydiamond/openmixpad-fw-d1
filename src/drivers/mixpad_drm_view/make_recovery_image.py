#!/usr/bin/env python3
"""
make_recovery_image.py - Generates the 170x320 Recovery Screen for Orvibo MixPad D1
Outputs:
  - assets/screens/recovery_screen.raw (32bpp BGRA, built into mixpad_drm_view), with an empty box for the hotspot's
    name: every device has its own, and hotspot_label.c writes it when the image is shown
  - assets/screens/recovery_screen.png (what the screen looks like, with an example name)
"""

import os
import re
from PIL import Image, ImageDraw, ImageFont

W, H = 170, 320
SSID_BOX = (14, 57, W - 15, 78)  # hotspot_label.c writes the name in it
EXAMPLE_SSID = "OpenMixPad-123456-Recovery"
FONT_HEADER = "src/recovery/font5x7.h"


def draw_example_ssid(img):
    """The example name as hotspot_label.c draws it: two lines, broken after the last hyphen that fits."""
    glyphs = [[int(v, 16) for v in m] for m in
              re.findall(r"\{" + ", ".join([r"(0x\w\w)"] * 5) + r"\}", open(FONT_HEADER).read())]
    cut = EXAMPLE_SSID.rindex("-", 0, 23) + 1
    for text, y in ((EXAMPLE_SSID[:cut], 59), (EXAMPLE_SSID[cut:], 69)):
        for i, char in enumerate(text):
            for col, bits in enumerate(glyphs[ord(char) - 0x20]):
                for row in range(7):
                    if bits & (1 << row):
                        img.putpixel((16 + i * 6 + col, y + row), (255, 204, 0))


def create_recovery_image(out_png="assets/screens/recovery_screen.png", out_raw="assets/screens/recovery_screen.raw"):
    img = Image.new('RGB', (W, H), color=(14, 17, 24))
    draw = ImageDraw.Draw(img)

    # 1px border around whole display
    draw.rectangle([(0, 0), (W-1, H-1)], outline=(40, 48, 64), width=1)

    # Fonts
    font_dir = next(d for d in ("/usr/share/fonts/TTF", "/usr/share/fonts/truetype/dejavu") if os.path.isdir(d))
    font_bold = os.path.join(font_dir, "DejaVuSans-Bold.ttf")
    font_regular = os.path.join(font_dir, "DejaVuSans.ttf")

    f_title = ImageFont.truetype(font_bold, 13)
    f_badge = ImageFont.truetype(font_bold, 9)
    f_card_label = ImageFont.truetype(font_bold, 9)
    f_highlight = ImageFont.truetype(font_bold, 11)
    f_sub = ImageFont.truetype(font_regular, 9)
    f_warn_title = ImageFont.truetype(font_bold, 10)
    f_warn_text = ImageFont.truetype(font_regular, 9)

    # Top Header
    draw.rectangle([(0, 0), (W-1, 38)], fill=(20, 26, 38))
    draw.line([(0, 38), (W-1, 38)], fill=(45, 55, 75), width=1)

    # Recovery Badge
    draw.rounded_rectangle([(10, 5), (78, 19)], radius=3, fill=(230, 130, 20))
    draw.text((15, 7), "RECOVERY", fill=(10, 12, 16), font=f_badge)

    # 3-Minute Auto-Timeout Badge
    draw.rounded_rectangle([(84, 5), (W-10, 19)], radius=3, fill=(40, 50, 70))
    draw.text((88, 7), "3 MIN IDLE", fill=(200, 220, 245), font=f_badge)

    # Header Title
    draw.text((10, 22), "Wi-Fi Failover Active", fill=(255, 255, 255), font=f_title)

    # Card 1: Wi-Fi Hotspot & Portal (y: 42 .. 128)
    draw.rounded_rectangle([(8, 42), (W-9, 128)], radius=5, fill=(22, 28, 40), outline=(48, 60, 82), width=1)
    draw.text((16, 46), "CONNECT TO WI-FI AP:", fill=(140, 160, 190), font=f_card_label)
    
    # SSID Pill
    draw.rounded_rectangle(SSID_BOX, radius=4, fill=(32, 42, 60))

    draw.text((16, 80), "WEB PORTAL / SSH:", fill=(140, 160, 190), font=f_card_label)
    # URL Pill
    draw.rounded_rectangle([(14, 92), (W-15, 110)], radius=4, fill=(32, 42, 60))
    draw.text((22, 96), "10.201.126.1", fill=(80, 210, 255), font=f_highlight)
    draw.text((16, 113), "Captive portal auto-opens", fill=(110, 125, 145), font=f_sub)

    # Card 2: BLE Improv (y: 133 .. 203)
    draw.rounded_rectangle([(8, 133), (W-9, 203)], radius=5, fill=(22, 28, 40), outline=(48, 60, 82), width=1)
    draw.text((16, 137), "OR USE BLE IMPROV:", fill=(140, 160, 190), font=f_card_label)
    
    # BLE Pill
    draw.rounded_rectangle([(14, 149), (W-15, 167)], radius=4, fill=(32, 42, 60))
    draw.text((22, 153), "MixPad-D1-Improv", fill=(100, 180, 255), font=f_highlight)

    draw.text((16, 172), "Home Assistant / Chrome", fill=(180, 195, 215), font=f_sub)
    draw.text((16, 185), "WebBluetooth setup ready", fill=(110, 125, 145), font=f_sub)

    # Card 3: 30-Second Hard Reset & Timeout Instructions (y: 208 .. 314)
    draw.rounded_rectangle([(8, 208), (W-9, 314)], radius=5, fill=(36, 20, 20), outline=(140, 50, 40), width=1)
    
    # Warning Header
    draw.text((16, 212), "! TIMEOUT & REBOOT", fill=(255, 100, 80), font=f_warn_title)
    draw.line([(16, 226), (W-17, 226)], fill=(80, 30, 25), width=1)

    draw.text((16, 230), "• Reverts to Wi-Fi if idle 3m", fill=(255, 210, 140), font=f_warn_text)
    draw.text((16, 245), "• Press & HOLD button for", fill=(230, 210, 210), font=f_warn_text)
    draw.text((16, 260), "   30 SECONDS to force", fill=(255, 255, 255), font=f_card_label)
    draw.text((16, 276), "   emergency system reboot.", fill=(255, 200, 80), font=f_card_label)
    draw.text((16, 296), "State reverts cleanly on setup.", fill=(160, 150, 150), font=f_sub)

    # Convert to 32-bit BGRA (B, G, R, 0)
    raw_bytes = bytearray()
    for y in range(H):
        for x in range(W):
            r, g, b = img.getpixel((x, y))
            raw_bytes.extend([b, g, r, 0])

    with open(out_raw, "wb") as f:
        f.write(raw_bytes)

    draw_example_ssid(img)
    img.save(out_png)

    print(f"Generated {out_png} ({os.path.getsize(out_png)} bytes) and {out_raw} ({len(raw_bytes)} bytes)")

if __name__ == "__main__":
    create_recovery_image()

