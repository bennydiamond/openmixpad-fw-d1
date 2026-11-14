#!/usr/bin/env bash
# Prepares this machine to build: builds the build image and fetches what the build needs from the
# network (flutter-elinux SDK, Flutter engine artifacts and packages, Go modules).
#
# Needs only Docker with the Compose plugin, on a Unix-like system. Safe to run again.
#
#   scripts/init.sh                      set up (or check) everything
#   scripts/init.sh --rebuild            rebuild the images from scratch first (no cache)
#   scripts/init.sh --sysroot-from [HOST]  copy the device's full set of libraries (optional, see
#                                        below) from HOST (root@IP) or from scripts/local.env
#
# The open-source device libraries the C programs link against are in the repository (sysroot/),
# so a clean checkout builds everything that goes into an update package. Two extras need a full
# copy of the device's libraries (ALSA, ffmpeg, the Mali GPU stack: about 80 MB of Orvibo firmware,
# not redistributable here): the native Flutter runner and two bench drivers. --sysroot-from reads
# them from a device (read-only) into mixpad_d1_backup/rootfs_tree.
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
		-h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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

if [ "$fetch_sysroot" = 1 ]; then
	require_device
	info "Copying the device's libraries from $MIXPAD_DEVICE (read-only) into mixpad_d1_backup/rootfs_tree"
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
if [ ! -e "$SYSROOT/rom/usr/lib/libmali.so.1" ]; then
	cat >&2 <<MSG
Note: there is no full copy of the device's libraries, so the native Flutter runner (not deployed)
and the bench drivers mixpad_mic_stream and mixpad_drm_view are not built. Everything that goes into
an update package builds without it. To build them too:
    scripts/init.sh --sysroot-from root@DEVICE_IP
MSG
fi
[ -n "${SSH_IDENTITY_FILE:-}" ] || warn "no ssh identity found; scripts/deploy.sh needs one (mixpad_d1_ecdsa in the repo root, or SSH_IDENTITY_FILE in scripts/local.env)"
info "Ready. Next: scripts/build.sh"
