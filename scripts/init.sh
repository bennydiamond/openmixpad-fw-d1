#!/usr/bin/env bash
# Prepares this machine to build: builds the build image and fetches what the build needs from the
# network (flutter-elinux SDK, Flutter engine artifacts and packages, Go modules).
#
# Needs only Docker with the Compose plugin, on a Unix-like system. Safe to run again.
#
#   scripts/init.sh                      set up (or check) everything
#   scripts/init.sh --rebuild            rebuild the images from scratch first (no cache)
#   scripts/init.sh --sysroot-from [HOST]  (re)copy the device's system libraries into
#                                        mixpad_d1_backup/rootfs_tree, from HOST (root@IP) or from
#                                        the device in scripts/local.env
#
# The C programs and the Flutter runner are linked against the system libraries of the device
# itself (/lib and /rom/usr/lib, about 80 MB: its libc, ALSA, libdrm, GLib, ffmpeg, ...), because
# that is what they run against. They come from the device's own firmware, so they are not in this
# repository: init.sh reads them from your device (read-only) the first time. Once
# scripts/local.env names the device it does this by itself; otherwise it tells you what to do.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

rebuild=0 fetch_sysroot=0
while [ $# -gt 0 ]; do
	if [ "$1" = --device ] || [ "$1" = --identity ]; then device_option "$@"; shift "$DEVICE_OPT_SHIFT"; continue; fi
	case "$1" in
		--rebuild) rebuild=1 ;;
		--sysroot-from)
			fetch_sysroot=1
			if [ $# -ge 2 ] && [[ "$2" != -* ]]; then MIXPAD_DEVICE="$2"; shift; fi ;;
		-h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) die "unknown option: $1 (see --help)" ;;
	esac
	shift
done

case "$(uname -s)" in
	Linux|Darwin|*BSD) ;;
	*) die "unsupported system: $(uname -s) (Unix-like only)" ;;
esac

need_docker
export_compose_env
load_config

SYSROOT="$MIXPAD_ROOT/mixpad_d1_backup/rootfs_tree"

info "Build images (build, and the UI simulator)"
if [ "$rebuild" = 1 ]; then dc build --no-cache build simulator >&2; else ensure_image build; ensure_image simulator; fi

sysroot_ok() { [ -e "$SYSROOT/lib/libc.so.6" ] && [ -d "$SYSROOT/rom/usr/lib" ]; }
if [ "$fetch_sysroot" = 1 ] || { ! sysroot_ok && [ -n "${MIXPAD_DEVICE:-}" ]; }; then
	require_device
	info "Copying the device's system libraries from $MIXPAD_DEVICE (read-only) into mixpad_d1_backup/rootfs_tree"
	mkdir -p "$SYSROOT"
	device_ssh "cd / && tar -cf - lib rom/usr/lib" | tar -C "$SYSROOT" -xf -
fi

info "Fetching the Flutter SDK, engine artifacts, packages and Go modules (first run downloads ~1 GB)"
in_container setup

[ -f "$MIXPAD_ROOT/scripts/local.env" ] || {
	cp "$MIXPAD_ROOT/scripts/local.env.example" "$MIXPAD_ROOT/scripts/local.env"
	info "Created scripts/local.env: set MIXPAD_DEVICE and SSH_IDENTITY_FILE in it (see the README)"
}

echo >&2
missing=0
if ! sysroot_ok; then
	missing=1
	cat >&2 <<MSG
NOT READY: the device's system libraries are not in $SYSROOT.
The C programs and the Flutter runner are linked against them. Set MIXPAD_DEVICE (and the ssh key)
in scripts/local.env, then run scripts/init.sh again: it copies them from the device. Or give the
device now:
    scripts/init.sh --sysroot-from root@DEVICE_IP
MSG
fi
[ -n "${SSH_IDENTITY_FILE:-}" ] || warn "no ssh identity found; scripts/deploy.sh needs one (mixpad_d1_ecdsa in the repo root, or SSH_IDENTITY_FILE in scripts/local.env)"
[ "$missing" = 0 ] && info "Ready. Next: scripts/build.sh"
exit "$missing"
