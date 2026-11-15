#!/usr/bin/env python3
"""Rebuilds this directory from a full copy of the device's libraries (a maintainer tool: a clone
already contains the result).

    scripts/shell.sh python3 sysroot/refresh.py [SOURCE]

SOURCE defaults to mixpad_d1_backup/rootfs_tree (see scripts/init.sh --sysroot-from). It copies the
libraries the C programs link against, and the libraries those need in turn, keeping the symlinks.
Review the result's licenses before committing (see README.md).
"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "mixpad_d1_backup", "rootfs_tree")
DIRS = ["lib", "rom/usr/lib", "rom/usr/share/libflutter"]

# What the whole build links: src/Makefile (the programs in the update packages, and the bench
# drivers) and the native Flutter runner (the NEEDED entries of libflutter_elinux_wayland.so, plus
# what elinux/runner/CMakeLists.txt links).
ROOTS = [
    "libc.so.6", "ld-linux-aarch64.so.1", "libm.so.6", "libpthread.so.0", "libdl.so.2",
    "libgcc_s.so.1", "libstdc++.so.6",
    "libz.so.1",                              # mixpad_updater, mixpad_recovery_web
    "libdrm.so.2",                            # mixpad_recovery_lcd, mixpad_drm_view
    "libgio-2.0.so", "libgobject-2.0.so", "libglib-2.0.so",  # mixpad_ble_improv
    "libasound.so.2",                         # mixpad_mic_stream, mixpad_drm_view
    "libavformat.so", "libavcodec.so", "libavutil.so", "libswscale.so", "libswresample.so",  # mixpad_drm_view
    "libEGL.so.1", "libwayland-client.so.0", "libwayland-cursor.so.0", "libwayland-egl.so.1",
    "libxkbcommon.so.0",                      # the Flutter runner
    "libinput.so.10", "libudev.so.1", "libsystemd.so.0", "libGLESv2.so.2",  # the Flutter display backend (built from source)
]


# Needed at run time only: the device has it. The wrappers above (libEGL, libwayland-egl) name it as a
# dependency, but linking against them does not need the library itself (the link uses
# --allow-shlib-undefined, see elinux/CMakeLists.txt), and it is ARM's proprietary Mali driver, which
# does not belong in this repository.
RUNTIME_ONLY = {"libmali.so.1"}


def find(name):
    for d in DIRS:
        p = os.path.join(SRC, d, name)
        if os.path.lexists(p):
            return p
    return None


def needed(path):
    out = subprocess.run(["aarch64-linux-gnu-objdump", "-p", os.path.realpath(path)],
                         capture_output=True, text=True, check=True).stdout
    return [line.split()[1] for line in out.splitlines() if line.strip().startswith("NEEDED")]


seen, todo = {}, list(ROOTS)
while todo:
    name = todo.pop()
    if name in seen or name in RUNTIME_ONLY:
        continue
    path = find(name)
    if path is None:
        sys.exit(f"{name} is not in {SRC}")
    seen[name] = path
    todo += needed(path)

keep = {os.path.realpath(p) for p in seen.values()}
for d in DIRS:
    target = os.path.join(HERE, d)
    shutil.rmtree(target, ignore_errors=True)
    os.makedirs(target)
    for f in sorted(os.listdir(os.path.join(SRC, d))):
        p = os.path.join(SRC, d, f)
        if (os.path.isfile(p) or os.path.islink(p)) and os.path.realpath(p) in keep:
            shutil.copy2(p, os.path.join(target, f), follow_symlinks=False)
# The device ships no development symlinks for these; the linker looks for the plain .so name.
DEV_LINKS = {"libsystemd.so.0": "libsystemd.so", "libudev.so.1": "libudev.so"}
for soname, dev in DEV_LINKS.items():
    for d in DIRS:
        if os.path.lexists(os.path.join(HERE, d, soname)):
            link = os.path.join(HERE, d, dev)
            if not os.path.lexists(link):
                os.symlink(soname, link)
            break
print(f"{len(keep)} libraries in {HERE}")
