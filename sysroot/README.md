# Device libraries for linking

The programs in this repository run on the device against the device's own libraries (glibc 2.29,
...), so they are linked against copies of exactly those files. This directory holds all of them that
the build needs, so a fresh clone builds the whole project (Go daemons, C programs, the Flutter UI
including its native runner, and both update packages) with nothing else to fetch: no device, no
firmware backup. `src/Makefile` uses it as `ROOTFS`, and the Flutter runner's CMake files as the
sysroot.

They are unmodified files from the device's firmware (a Buildroot system), and only the ones the
build links against, plus the libraries those depend on: 43 libraries, about 28 MB.

| Library | Version | License |
| :--- | :--- | :--- |
| `ld`, `libc`, `libm`, `libpthread`, `libdl`, `libresolv`, `librt` (GNU C Library) | 2.29 | LGPL-2.1-or-later |
| `libgcc_s`, `libstdc++` (GCC runtime) | GCC 9 (libstdc++ 6.0.28) | GPL-3.0-or-later with the GCC Runtime Library Exception |
| `libglib-2.0`, `libgobject-2.0`, `libgio-2.0`, `libgmodule-2.0` (GLib) | 2.64.4 | LGPL-2.1-or-later |
| `libasound` (ALSA) | 1.2 | LGPL-2.1-or-later |
| `libavcodec`, `libavformat`, `libavutil`, `libswscale`, `libswresample` (FFmpeg) | 4.1 | LGPL-3.0-or-later (each library reports "LGPL version 3 or later") |
| `libssl`, `libcrypto` (OpenSSL, a dependency of FFmpeg) | 1.0.x | OpenSSL license / SSLeay license |
| `libz` (zlib) | 1.2.11 | zlib license |
| `libdrm` | 2.4 | MIT |
| `libffi` | 3.2 (soname 6) | MIT |
| `libpcre` (PCRE) | 8.x | BSD-3-Clause |
| `libwayland-client`, `libwayland-cursor`, `libwayland-server`, `libxkbcommon` | 1.x / 0.x | MIT |
| `libinput` (with `libevdev`, `libmtdev`) | 1.13 (soname 10) / 1.x / 1.x | MIT |
| `libudev`, `libsystemd` (systemd) | 2xx | LGPL-2.1-or-later |
| `libgcrypt`, `libgpg-error` (needed by `libsystemd`) | 1.8 / 1.3x | LGPL-2.1-or-later |
| `liblz4`, `liblzma` (needed by `libsystemd`) | 1.8 / 5.2 | BSD-2-Clause (the library) / public domain (xz) |
| `libGLESv2.so.2` | | Wrapper library from the Rockchip Mali packaging, like `libEGL` above |
| `librga` (Rockchip RGA), `librockchip_mpp` (Rockchip MPP) | 2.1 / 1.x | Apache-2.0 (upstream: rockchip-linux/linux-rga, rockchip-linux/mpp); not verified in the binaries |
| `libEGL.so.1`, `libgbm.so.1`, `libwayland-egl.so.1` | | 5 KB wrapper libraries from the Rockchip Mali packaging. They contain no driver code, only symbol stubs that name `libmali`; their license is **not confirmed** |

Sources are the upstream releases of those versions (for example <https://ftp.gnu.org/gnu/glibc/>,
<https://download.gnome.org/sources/glib/2.64/>, <https://ffmpeg.org/releases/>,
<https://zlib.net/>, <https://dri.freedesktop.org/libdrm/>, <https://github.com/libffi/libffi>,
<https://www.pcre.org/>). The programs only link to these libraries dynamically; the device keeps
its own copies. This is a description of where the files come from, not legal advice, and the two
"not verified / not confirmed" rows are exactly that: check them if you redistribute this repository.

The last five rows are what the Flutter display backend (`libflutter_elinux_gbm.so`, built from source by
`docker/run.sh backend`) links against. `libsystemd` and the four libraries it needs are in the device's
`/rom/usr/share/libflutter/`, not in the normal library directories, so they sit in
`sysroot/rom/usr/share/libflutter/`. Versions in the table are those reported by the file names; licences are
those of the upstream projects, not verified in the binaries.

## What is deliberately not here

`libmali.so.1` (the Mali GPU driver, ARM's proprietary userspace driver, 18.7 MB). The three EGL/GBM
wrappers above name it as a dependency, but linking against them does not require it: the Flutter
runner is linked with `--allow-shlib-undefined` (see `src/ui/mixpad_flutter_gui/elinux/CMakeLists.txt`),
and the device provides `libmali` at run time. Nothing else from the device is needed to build.

## Updating this directory

After a firmware change, or when a program starts linking another library, regenerate it from a copy
of the device's libraries:

```sh
scripts/init.sh --sysroot-from root@DEVICE_IP     # reads the device (read-only) into mixpad_d1_backup/
scripts/shell.sh python3 sysroot/refresh.py       # picks what the build needs, keeps the symlinks
```

`refresh.py` lists the libraries the build links at its top and follows their dependencies. Check the
license of anything it adds before committing it.
