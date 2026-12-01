# Orvibo MixPad D1 Hardware Analysis: Display Subsystem (DRM/KMS)

## 1. Executive Summary

The Orvibo MixPad D1 (Model `2400000005`, PCB `V70X`) features a portrait **$170 \times 320$ pixel LCD display** driven via the Rockchip DRM/KMS subsystem (`/dev/dri/card0`).

Unlike continuous video-mode displays (DSI/RGB), the panel operates as an **MCU-interface display** (`rockchip,cmd-type = "mcu"` in the device tree), utilizing an 8080 parallel bus interface connected to Rockchip VOP (Video Output Processor) over the `DPI-1` connector. The panel includes its own internal **GRAM (Graphics RAM)**, meaning frames committed to the panel remain persistently displayed on the glass without requiring continuous host CPU/GPU refresh cycles.

---

## 2. DRM / KMS Subsystem Architecture (`/dev/dri/card0`)

Inspecting the DRM topology via `modetest -M rockchip` reveals:

```
Encoders:
  ID 65: DPI (CRTC: 60)

Connectors:
  ID 66: DPI-1 (Status: Connected, Physical Size: 23x43 mm, Modes: 170x320)
    - Mode: 170x320 @ 2453 (Flags: nhsync, nvsync; preferred)
    - DPMS: On (0)

CRTCs:
  ID 60: Active (170x320)

Planes:
  ID 58: Primary (CRTC: 60, Formats: XR24 AR24 XB24 AB24 RG24 BG24 RG16 BG16)
```

### Key Differences: DRM Dumb Buffer vs. Legacy `/dev/fb0`
* **`/dev/fb0` (fbdev emulation)**: The legacy Linux fbdev emulation buffer is not automatically bound to the active scanout plane by the Rockchip 4.4 BSP kernel, causing raw writes to `/dev/fb0` to remain unrendered.
* **DRM Dumb Buffer (`/dev/dri/card0`)**: Allocating a 32 bpp dumb buffer (`drmIoctl(DRM_IOCTL_MODE_CREATE_DUMB)`), adding a framebuffer (`drmModeAddFB`), and committing via `drmModeSetCrtc` transfers the frame directly into the panel's internal GRAM.
* **MCU Panel GRAM Persistence**: Because the panel has internal memory, continuous vsync page-flipping at 60 Hz causes bus timing collision and tearing; instead, static single-buffer commits display perfectly stable and flicker-free images with zero CPU overhead.
* **Recovery screen, page flips at 12 fps (2026-11-30)**: `mixpad_recovery_lcd` draws into a hidden second dumb buffer and swaps it in with `drmModePageFlip` (event waited for, `SetCrtc` as the fallback). Page flips and their vblank events work on this panel, no error was logged, and animated screens (update progress, spinner) show no tearing, unlike drawing into the buffer being scanned out. The 60 Hz warning above is about flipping continuously; at 12 fps the panel is stable.
* **Measured frame timing with the Flutter UI (2026-11-09)**: the mode's nominal `2453 Hz` refresh (165 MHz pixel clock over a 195×345 total) is not the real frame rate. While the Flutter UI animates, the VOP delivers vblank events every 16.6 ms, i.e. frames are presented at **60 Hz**, and the UI's raster thread blocks about 11 ms per frame waiting for that flip. When nothing changes on screen no frames are produced at all (zero VOP and GPU interrupts over 10 s idle). The tearing statement above refers to dumb-buffer `drmModeSetCrtc` flipping from `mixpad_drm_view`; tearing under the Flutter GBM/EGL path was not assessed.

---

## 3. Physical Orientation & 1:1 Touch Coordinate Alignment

Verification with the orientation calibration pattern confirmed that the display orientation is **$100\%$ 1:1 aligned** with the FocalTech FT6336 capacitive touch digitizer:

```
                  (0, 0)                  (169, 0)
                   +------------------------+
                   | [TL: RED]    [TR: GRN] |  <--- TOP (Y = 0)
                   |                        |
                   |           ▲            |
                   |          / \           |
                   |         /   \          |
                   |        /  UP \         |
                   |        -------         |
                   |           |            |
                   |       (85, 160)        |
                   |   ◄ L   CENTER   R ►   |  <--- MIDDLE (Y = 160)
                   |                        |
                   |  [R]  [G]  [B]  [W]    |  <--- RGB Color Bars
                   |                        |
                   | [BL: BLU]    [BR: YEL] |  <--- BOTTOM (Y = 319)
                   +------------------------+
                  (0, 319)                (169, 319)
```

### Coordinate & Corner Verification

| Feature / Corner | Framebuffer Pixel $(X, Y)$ | Display Color | Touch Digitizer Point $(X, Y)$ |
| :---: | :---: | :---: | :---: |
| **Top-Left (TL)** | `(0, 0)` | **RED** | `(8, 14)` |
| **Top-Right (TR)** | `(169, 0)` | **GREEN** | `(147, 9)` |
| **Bottom-Left (BL)** | `(0, 319)` | **BLUE** | `(17, 294)` |
| **Bottom-Right (BR)** | `(169, 319)` | **YELLOW** | `(159, 299)` |
| **Center Crosshair** | `(85, 160)` | **YELLOW** | `(85, 160)` |
| **Directional Arrow** | Points **UP** towards physical top | **CYAN** | Matches swipe up vector |

---

## 4. Standalone Display Tooling

### `mixpad_drm_view`
Located in [`reconstructed_programs/mixpad_fb/mixpad_drm_view.c`](../../src/drivers/mixpad_drm_view/mixpad_drm_view.c), deployed to `/oem/mixpad_drm_view`:

```bash
# Display orientation calibration image
/oem/mixpad_drm_view show /oem/recovery_screen.raw

# Clear screen to solid black (0x000000)
/oem/mixpad_drm_view clear 0x000000

# Clear screen to solid color
/oem/mixpad_drm_view clear 0x0000FF   # Pure Blue
/oem/mixpad_drm_view clear 0x00FF00   # Pure Green
/oem/mixpad_drm_view clear 0xFF0000   # Pure Red
```


## Framebuffer pitch

The DRM dumb buffer's row stride is 64-byte aligned: **704 bytes per row** (`pitch = 704`), while the
pixel data is 170 × 4 = **680 bytes** per row, so each row ends with 24 bytes of padding. Reading a raw
frame without applying the pitch shears the image by 24 px per line. The raw frames in `assets/screens/`
(`*.raw`, 217,600 bytes, 32-bit BGRA) are stored in the 680-byte-row form that `mixpad_drm_view` copies
into the padded buffer.

## Screen orchestrator

Which screen shows when (standby, dimmer, video, recovery), their priorities and timeouts, and the
`mixpad_drm_view` socket commands are described at the top of
[`mixpad_drm_view.c`](../../src/drivers/mixpad_drm_view/mixpad_drm_view.c), which is the source of
truth for them.
