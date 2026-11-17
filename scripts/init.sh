#!/usr/bin/env bash
# Prepares this machine to build: builds the build image and fetches what the build needs from the
# network (flutter-elinux SDK, Flutter engine artifacts and packages, Go modules).
#
# Needs only Docker with the Compose plugin, on a Unix-like system. Safe to run again.
#
#   scripts/init.sh                      set up (or check) everything
#   scripts/init.sh --rebuild            build the images from scratch locally (no cache, no pulling)
#   scripts/init.sh --no-pull            build the images locally instead of pulling published ones
#   scripts/init.sh --sysroot-from [HOST]  maintainers: copy a device's libraries (see below) from
#                                        HOST (root@IP) or from scripts/local.env
#
# The images are published to ghcr.io (see .github/workflows/build-images.yml). On an x86_64 host
# init.sh pulls the one built from your checkout's docker/ files; when the registry cannot be
# reached, the image is not published, or the host is another architecture, it builds locally.
#
# The libraries the programs link against (the device's own) are in the repository, in sysroot/, so
# a clean checkout needs no device to build. --sysroot-from is for maintainers: it reads a device's
# full set of libraries (read-only) into mixpad_d1_backup/rootfs_tree, from which
# sysroot/refresh.py regenerates sysroot/ after a firmware change.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

rebuild=0 fetch_sysroot=0
while [ $# -gt 0 ]; do
	if [ "$1" = --device ] || [ "$1" = --identity ]; then device_option "$@"; shift "$DEVICE_OPT_SHIFT"; continue; fi
	case "$1" in
		--rebuild) rebuild=1 ;;
		--no-pull) export MIXPAD_PULL=0 ;;
		--sysroot-from)
			fetch_sysroot=1
			if [ $# -ge 2 ] && [[ "$2" != -* ]]; then MIXPAD_DEVICE="$2"; shift; fi ;;
		-h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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

# A clone made without --recurse-submodules has an empty integrations/home_assistant. Only fetched when
# missing, so a checkout you are working in is left alone.
if [ -e "$MIXPAD_ROOT/.git" ] && ! (need_ha_integration) 2>/dev/null; then
	info "Git submodule: the Home Assistant integration ($HA_INTEGRATION)"
	git -C "$MIXPAD_ROOT" submodule update --init -- "$HA_INTEGRATION"
fi

info "Build images (build, the UI simulator, and the Home Assistant integration)"
if [ "$rebuild" = 1 ]; then dc build --no-cache build simulator ha >&2; else ensure_image build; ensure_image simulator; ensure_image ha; fi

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
[ -n "${SSH_IDENTITY_FILE:-}" ] || warn "no ssh identity found; scripts/deploy.sh needs one (mixpad_d1_ecdsa in the repo root, or SSH_IDENTITY_FILE in scripts/local.env)"
info "Ready. Next: scripts/build.sh"
