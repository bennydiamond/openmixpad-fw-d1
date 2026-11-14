#!/usr/bin/env python3
"""Rebuilds this directory from a full copy of the device's libraries.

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
DIRS = ["lib", "rom/usr/lib"]

# What src/Makefile links for the programs that go into an update package.
ROOTS = [
    "libc.so.6", "ld-linux-aarch64.so.1",   # every program
    "libz.so.1",                              # mixpad_updater, mixpad_recovery_web
    "libdrm.so.2",                            # mixpad_recovery_lcd
    "libgio-2.0.so", "libgobject-2.0.so", "libglib-2.0.so",  # mixpad_ble_improv
]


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
    if name in seen:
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
print(f"{len(keep)} libraries in {HERE}")
