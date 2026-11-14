#!/usr/bin/env bash
# Prepares this machine to build: builds the build image and fetches what the build needs from the
# network (flutter-elinux SDK, Flutter engine artifacts and packages, Go modules).
#
# Needs only Docker with the Compose plugin, on a Unix-like system. Safe to run again.
#
#   scripts/init.sh                      set up (or check) everything
#   scripts/init.sh --rebuild            rebuild the image from scratch first (no cache)
#   scripts/init.sh --sysroot-from HOST  copy the device's libraries into the sysroot, from the
#                                        device itself (HOST is root@IP)
set -euo pipefail
. "$(dirname "$0")/lib.sh"

rebuild=0 sysroot_from=""
while [ $# -gt 0 ]; do
	case "$1" in
		--rebuild) rebuild=1 ;;
		--sysroot-from) sysroot_from="${2:?--sysroot-from needs a host}"; shift ;;
		-h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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

# The C programs and the Flutter runner link against the device's own libraries. They come from the
# device (or an existing backup); nothing else can provide them.
if [ -n "$sysroot_from" ]; then
	info "Copying the device libraries from $sysroot_from into $SYSROOT"
	mkdir -p "$SYSROOT"
	ssh_opts=(-o StrictHostKeyChecking=accept-new)
	[ -n "${SSH_IDENTITY_FILE:-}" ] && ssh_opts+=(-i "$SSH_IDENTITY_FILE")
	ssh "${ssh_opts[@]}" "$sysroot_from" 'cd / && tar -cf - lib rom/usr/lib' | tar -C "$SYSROOT" -xf -
fi

info "Build images (build, and the UI simulator)"
if [ "$rebuild" = 1 ]; then dc build --no-cache build simulator >&2; else ensure_image build; ensure_image simulator; fi

info "Fetching the Flutter SDK, engine artifacts, packages and Go modules (first run downloads ~1 GB)"
in_container setup

[ -f "$MIXPAD_ROOT/scripts/local.env" ] || {
	cp "$MIXPAD_ROOT/scripts/local.env.example" "$MIXPAD_ROOT/scripts/local.env"
	info "Created scripts/local.env: set MIXPAD_DEVICE in it before using scripts/deploy.sh"
}

echo >&2
missing=0
if [ ! -e "$SYSROOT/lib/libc.so.6" ] || [ ! -d "$SYSROOT/rom/usr/lib" ]; then
	missing=1
	cat >&2 <<MSG
NOT READY: the device sysroot is missing ($SYSROOT).
The C programs and the Flutter runner link against the device's libraries (/lib and /rom/usr/lib).
Fetch them from a device that is on the network:
    scripts/init.sh --sysroot-from root@DEVICE_IP
or put an existing copy of the device root filesystem there.
MSG
fi
[ -n "${SSH_IDENTITY_FILE:-}" ] || warn "no ssh identity found; scripts/deploy.sh needs one (mixpad_d1_ecdsa in the repo root, or SSH_IDENTITY_FILE in scripts/local.env)"
[ "$missing" = 0 ] && info "Ready. Next: scripts/build.sh"
exit "$missing"
