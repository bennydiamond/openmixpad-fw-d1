# Device libraries for linking

The C programs (the updater, the recovery web server and LCD, the captive portal, the button daemon,
the BLE provisioning daemon) run on the device against the device's own libraries (glibc 2.29, ...),
so they are linked against copies of exactly those files. This directory holds the ones those
programs need, and nothing else: 14 libraries, all free software. `src/Makefile` uses it as `ROOTFS`.
It lets a clean checkout build everything that goes into an update package, with no device at hand.

Linking against this subset gives byte-identical binaries to linking against the device's full set.

| Library | Version | License |
| :--- | :--- | :--- |
| `ld`, `libc`, `libm`, `libpthread`, `libdl`, `libresolv` (GNU C Library) | 2.29 | LGPL-2.1-or-later |
| `libglib-2.0`, `libgobject-2.0`, `libgio-2.0`, `libgmodule-2.0` (GLib) | 2.64.4 | LGPL-2.1-or-later |
| `libz` (zlib) | 1.2.11 | zlib license |
| `libdrm` | 2.4 | MIT |
| `libffi` | 3.2 (soname 6) | MIT |
| `libpcre` (PCRE) | 8.x | BSD-3-Clause |

They are the unmodified files from the device's firmware (a Buildroot system). The corresponding
sources are the upstream releases of those versions (for example <https://ftp.gnu.org/gnu/glibc/>,
<https://download.gnome.org/sources/glib/2.64/>, <https://zlib.net/>,
<https://dri.freedesktop.org/libdrm/>, <https://github.com/libffi/libffi>,
<https://www.pcre.org/>); the programs only link to them dynamically, and the device keeps its own
copies. This is a description of where the files come from, not legal advice.

## What is deliberately not here

Everything else on the device's `/lib` and `/rom/usr/lib`, in particular the Mali GPU driver
(`libmali`, ARM's proprietary userspace driver), Rockchip's vendor libraries, and the multimedia
stack (ALSA, ffmpeg). They are only needed by the native Flutter runner (which is not deployed) and
two bench drivers (`mixpad_mic_stream`, `mixpad_drm_view`). To build those too, copy the device's full
set with `scripts/init.sh --sysroot-from root@DEVICE_IP`; it lands in the git-ignored
`mixpad_d1_backup/rootfs_tree`, and the build uses it automatically when it is there.

## Updating this directory

When a program starts linking another library, or after a firmware change, regenerate it from a full
copy of the device's libraries:

```sh
scripts/init.sh --sysroot-from root@DEVICE_IP
scripts/shell.sh python3 sysroot/refresh.py
```

`refresh.py` follows the shared-library dependencies of the libraries listed at its top. Check the
license of anything it adds before committing it.
