================================================================================

SKILL SPECIFICATION: Rockchip Boot Splash Replacement

Target Hardware : Rockchip RK3326 / PX30 SoC

Kernel / BSP    : Rockchip BSP Linux 4.4.194 (Android-style boot container)

Target Device   : Orvibo MixPad D1 (and similar embedded Rockchip devices)

================================================================================



1. OVERVIEW & SCOPE

--------------------------------------------------------------------------------

This skill defines the end-to-end procedure to inspect, extract, modify, repack,

and flash early boot splash images (U-Boot splash 'logo.bmp' and Linux kernel

splash 'logo_kernel.bmp') on embedded Rockchip devices where:

  - There is NO standalone 'resource' or 'logo' partition in the partition table.

  - The Rockchip 'resource.img' container is embedded inside the 'boot' partition.

  - The display requires a strictly formatted 8-bit RLE-compressed bitmap.





2. SYSTEM ARCHITECTURE & OFFSET CALCULATION

--------------------------------------------------------------------------------

On RK3326 BSP 4.4, '/dev/block/by-name/boot' is formatted as an Android boot

image ('ANDROID!' header, magic: 0x41 0x4E 0x44 0x52 0x4F 0x49 0x44 0x21).



Structure of the boot image:

  - Page size: 2048 bytes (0x800)

  - Kernel payload: Occupies pages 1 through 3218 (size: ~6.5 MB)

  - Ramdisk payload: 0 bytes (disabled)

  - Second payload slot: Begins at sector/page offset 3219.

    This slot houses the Rockchip Resource Container ('RSCE' magic).

  - Maximum allocated block count: 55 blocks (55 * 2048 = 112,640 bytes).



Splash Roles:
  - 'logo.bmp': Rendered immediately by U-Boot upon power application (labeled "U-Boot").
  - 'logo_kernel.bmp': Handed off to Linux DRM/KMS during early kernel init to
    prevent display blinking/flicker (labeled "Linux Boot").
  - 'home_assistant_screen.raw': Built into mixpad_drm_view (its default image, builtin:home_assistant)
    (labeled "Standby").
  All three images share the exact same 170x320 geometry, background color (#0E1117),
  centered 80px OpenMixPad logo (`dark_icon@2x.png`), and typography so the boot sequence
  appears as a seamless transition where only the bottom status text advances.





3. REQUIRED IMAGE SPECIFICATIONS

--------------------------------------------------------------------------------

The U-Boot driver expects exact format compliance:

  - Geometry: 170 x 320 pixels (portrait mode matching physical panel)

  - Depth: 8-bit indexed palette (256 colors maximum)

  - Compression: BI_RLE8 (Windows 3.x 8-bit Run-Length Encoded, type 1)

  - Constraint: Repacked 'resource_new.img' MUST NOT exceed 112,640 bytes,

    otherwise it will corrupt adjacent partition structures.





4. EXECUTION RUNBOOK

--------------------------------------------------------------------------------



STEP 1: Validate Offsets and Extract resource.img from Device

-------------------------------------------------------------

Run on the target device shell:



  # 1. Verify the RSCE magic header at block offset 3219

  dd if=/dev/block/by-name/boot bs=2048 skip=3219 count=1 2>/dev/null | head -c 4



  Expected output: RSCE



  # 2. Dump the 55-block resource image to /userdata

  dd if=/dev/block/by-name/boot of=/userdata/resource.img bs=2048 skip=3219 count=55 conv=fsync



  # 3. Pull resource.img to the host workstation

  # (via SCP or ADB from host):

  scp root@<DEVICE_IP>:/userdata/resource.img ./resource.img





STEP 2: Unpack resource.img on Host Workstation

-------------------------------------------------------------

Compile Rockchip's resource_tool from the Rockchip U-Boot repository:



  # Clone repo if not already present

  git clone --depth 1 https://github.com/rockchip-linux/u-boot.git



  # Compile tool

  gcc u-boot/tools/rockchip/resource_tool.c -o resource_tool



  # Create unpack directory and extract

  mkdir -p unpacked_res && cd unpacked_res

  ../resource_tool --unpack --image=../resource.img



The extracted 'out/' folder contains:

  - rk-kernel.dtb     (Compiled Device Tree Blob - DO NOT LOSE)

  - logo.bmp          (U-Boot boot splash)

  - logo_kernel.bmp   (Kernel handoff splash)





STEP 3: Generate the Custom Replacement Bitmap & Repack
-------------------------------------------------------------
The generated bitmaps are committed (`assets/screens/logo.bmp`, `logo_kernel.bmp`). The generator that made them
(`build_boot_splash.py`) needs the stock device tree and is kept in the maintainer's private research repository.

This script:
  1. Renders Stage 1 "U-Boot" -> assets/screens/logo.bmp (BI_RLE8, 4994 bytes, 10 sectors)
  2. Renders Stage 2 "Linux Boot" -> assets/screens/logo_kernel.bmp (BI_RLE8, 5110 bytes, 10 sectors)
  3. Renders Stage 3 "Standby" -> assets/screens/home_assistant_screen.raw (32bpp BGRA, 217600 bytes)
  4. Packs logo.bmp, logo_kernel.bmp, and rk-kernel.dtb into build/resource_new.img (exactly 112,640 bytes).

Manual formatting reference:



Option A - Using ImageMagick:

  convert custom.png -resize 170x320! -colors 256 -compress RLE BMP3:logo.bmp



Option B - Using Python Pillow:

  python3 -c '

from PIL import Image

im = Image.open("custom.png").convert("RGB")

im = im.resize((170, 320), Image.Resampling.LANCZOS)

im_quant = im.quantize(colors=256)

im_quant.save("logo.bmp", format="BMP", rle=True)

'



Verify bitmap formatting:

  file logo.bmp



Expected output string:

  "PC bitmap, Windows 3.x format, 170 x 320 x 8, 1 compression"



Mirror the bitmap for kernel handoff:

  cp -f logo.bmp logo_kernel.bmp





STEP 4: Repack the Resource Image

-------------------------------------------------------------

Run inside the 'unpacked_res/out/' directory alongside 'rk-kernel.dtb':



  ../../resource_tool --pack --image=../../resource_new.img logo.bmp logo_kernel.bmp rk-kernel.dtb



Verify container size on host:

  ls -l ../../resource_new.img



Enforce limit:

  The size must be <= 112640 bytes. If it exceeds 112,640 bytes, reduce the

  color count or visual complexity of the image to lower RLE compression size.





STEP 5: Flash resource_new.img Back to Target Boot Partition

-------------------------------------------------------------

Transfer and write the repacked container:



  # 1. Upload to target

  scp ../../resource_new.img root@<DEVICE_IP>:/userdata/



  # 2. Flash to exact sector offset 3219 using conv=notrunc,fsync

  # CRITICAL: conv=notrunc prevents clearing remaining partition data

  ssh root@<DEVICE_IP>

  dd if=/userdata/resource_new.img of=/dev/block/by-name/boot bs=2048 seek=3219 conv=notrunc,fsync

  sync



  # 3. Reboot and verify display output

  reboot





5. SAFETY PROTOCOLS & COMMON GOTCHAS

--------------------------------------------------------------------------------

1. Mandatory conv=notrunc:

   Omitting 'conv=notrunc' in 'dd' will truncate the boot partition at the end

   of the resource image, destroying everything past sector 3274 and causing a

   kernel panic or boot hang.



2. Preserve the DTB:

   Never omit 'rk-kernel.dtb' during the pack phase. The kernel requires the

   DTB inside the resource container to enumerate memory, clocks, and display.



3. Raw 24-Bit Bitmaps Will Fail:

   Uncompressed 24-bit RGB BMPs ($170 \times 320 \times 3 \approx 163\text{ KB}$) exceed the

   55-block (112 KB) container budget and crash U-Boot's constrained parser.

   Always use 8-bit RLE8.



4. Recovery Path:

   If the boot partition is corrupted, recover using Rockchip Maskrom/Loader

   mode via USB D+/D- test points using 'rkdeveloptool' or 'upgrade_tool'.

================================================================================