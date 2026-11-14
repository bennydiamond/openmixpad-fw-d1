#!/usr/bin/env bash
# Runs the MixPad build inside one container, so nothing depends on the host's compiler, libc,
# Go or Flutter installation. The image (docker/Dockerfile) holds the Go toolchain, the aarch64 C
# toolchain and the Flutter build dependencies.
#
#   build.sh make [make args]    `make -C src ...` with the cross toolchain, e.g.
#                                  build.sh make update-package UPDATE_VERSION=2026.11.14
#                                  build.sh make go recovery
#   build.sh app-so              Full Flutter arm64 release build in place: refreshes libapp.so
#                                (what `make flutter` runs).
#   build.sh full                The same build from a copy; keeps the bundle in build/full.
#   build.sh preview [opts]      Build the UI for this machine (x64, debug) and open it in a
#                                170x320 window through the host's Wayland compositor.
#                                  --no-run   build only
#                                  --size WxH window size (default 170x320, the LCD)
#   build.sh shell [cmd...]      Shell (or one command) in the build environment.
#   build.sh image               (Re)build the image; the other commands do it on demand.
#
# The repository is mounted at its own absolute path: the Makefile and elinux/CMakeLists.txt refer
# to the device sysroot (mixpad_d1_backup/rootfs_tree) through the repo location, and git, Go and
# Flutter record absolute paths. The same script runs on both sides: on the host it starts the
# container, inside it (MIXPAD_IN_CONTAINER=1) it does the work.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HERE="$ROOT/docker"
APP_DIR="$ROOT/src/ui/mixpad_flutter_gui"
FLUTTER="$ROOT/tools/flutter-elinux/bin/flutter-elinux"

die() { echo "build.sh: $*" >&2; exit 1; }

# ---------------------------------------------------------------------------------------------
# Inside the container
# ---------------------------------------------------------------------------------------------

# Cross toolchain and host-side headers for the Makefile (read through `?=`).
toolchain_env() {
	export CC=aarch64-linux-gnu-gcc CXX=aarch64-linux-gnu-g++
	# The device rootfs ships no development files: the static startup helpers (__libc_csu_init,
	# atexit, ...) come from the toolchain's libc_nonshared.a.
	export LIBC_NONSHARED=/usr/aarch64-linux-gnu/lib/libc_nonshared.a
	# Architecture-independent headers of the dev packages (libdrm, glib, alsa, ffmpeg) are taken
	# from the container's /usr/include, after the cross libc headers.
	export HOST_INC_FLAG=-idirafter
	export GLIB_ARCH_INC=/usr/lib/x86_64-linux-gnu/glib-2.0/include
	export HOST_INC_ARCH=/usr/include/x86_64-linux-gnu
	# The device sysroot is used by the flutter-elinux CMake files (see elinux/CMakeLists.txt).
	export MIXPAD_DEVICE_SYSROOT="$ROOT/mixpad_d1_backup/rootfs_tree"
	export MIXPAD_LIBC_NONSHARED="$LIBC_NONSHARED"
}

# Arguments of the arm64 release build. With the device sysroot, clang no longer finds the aarch64
# C++ target headers (bits/c++config.h) or the libc headers (features.h) by itself.
arm64_args() {
	local cxx=/usr/aarch64-linux-gnu/include/c++/9
	arm64_args=(build elinux --target-arch=arm64 --release
		"--system-include-directories=$cxx;$cxx/aarch64-linux-gnu;$cxx/backward;/usr/aarch64-linux-gnu/include")
}

# In place: refreshes elinux/flutter/ephemeral/libapp.so and leaves the bundle in the app's build/.
in_app_so() {
	toolchain_env; arm64_args
	cd "$APP_DIR"
	"$FLUTTER" "${arm64_args[@]}"
}

# Copies the app (without build outputs) to an in-memory directory, so the device libapp.so in
# elinux/flutter/ephemeral is not touched, and cds there.
enter_app_copy() {
	tar -C "$APP_DIR" --exclude=./build --exclude=./.dart_tool \
		--exclude=./elinux/flutter/ephemeral -cf - . | tar -C /preview -xf -
	cd /preview
}

in_full() {
	toolchain_env; arm64_args
	local out="$ROOT/build/full"
	rm -rf "$out"; mkdir -p "$out"
	enter_app_copy
	"$FLUTTER" "${arm64_args[@]}"
	cp -a build/elinux/arm64/release/bundle "$out/"
	echo "Bundle: build/full/bundle"
}

in_preview() {
	local run=1 size=170x320
	while [ $# -gt 0 ]; do
		case "$1" in
			--no-run) run=0 ;;
			--size) size="$2"; shift ;;
			*) die "unknown preview option: $1" ;;
		esac
		shift
	done
	enter_app_copy
	"$FLUTTER" build elinux --target-arch=x64 --debug --target-backend-type=wayland
	[ "$run" = 1 ] || return 0
	local bundle="$PWD/build/elinux/x64/debug/bundle"
	exec "$bundle/mixpad_flutter_gui" --bundle="$bundle" --width="${size%x*}" --height="${size#*x}"
}

in_make() {
	toolchain_env
	exec make -C "$ROOT/src" "$@"
}

inside() {
	local cmd="${1:-}"; [ $# -gt 0 ] && shift
	case "$cmd" in
		make) in_make "$@" ;;
		app-so) in_app_so ;;
		full) in_full ;;
		preview) in_preview "$@" ;;
		shell) if [ $# -gt 0 ]; then exec "$@"; else exec bash; fi ;;
		*) usage ;;
	esac
}

usage() { sed -n '2,19p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 2; }

if [ -n "${MIXPAD_IN_CONTAINER:-}" ]; then
	inside "$@"
	exit
fi

# ---------------------------------------------------------------------------------------------
# On the host
# ---------------------------------------------------------------------------------------------

command -v docker >/dev/null || die "docker is not installed"
IMAGE="mixpad-build:$(sha256sum "$HERE/Dockerfile" | cut -c1-12)"
HOME_VOLUME="mixpad-build-home"
# The pub and Go module caches are shared with the host at the same path: .dart_tool/package_config.json
# records absolute paths into the pub cache, and the Makefile builds Go with GOPROXY=off.
PUB_CACHE_DIR="${PUB_CACHE:-$HOME/.pub-cache}"
GOMOD_DIR="${GOMODCACHE:-$HOME/go/pkg/mod}"

ensure_image() {
	docker image inspect "$IMAGE" >/dev/null 2>&1 && return 0
	echo "Building $IMAGE ..." >&2
	docker build -t "$IMAGE" "$HERE" >&2
}

case "${1:-}" in
	image) docker build -t "$IMAGE" "$HERE"; exit ;;
	make|app-so|full|preview|shell) ;;
	*) usage ;;
esac
cmd="$1"

extra=()
case "$cmd" in
	full|preview)
		[ -x "$FLUTTER" ] || die "flutter-elinux SDK not found at $FLUTTER"
		# An in-memory copy of the app is built; it vanishes with the container.
		extra+=(--tmpfs "/preview:rw,exec,uid=$(id -u),gid=$(id -g),mode=755") ;;
	app-so)
		[ -x "$FLUTTER" ] || die "flutter-elinux SDK not found at $FLUTTER" ;;
esac

if [ "$cmd" = preview ] && [[ " $* " != *" --no-run "* ]]; then
	[ -n "${WAYLAND_DISPLAY:-}" ] || die "WAYLAND_DISPLAY is not set; use --no-run"
	sock="$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
	[ -S "$sock" ] || die "Wayland socket $sock not found"
	extra+=(--network host
		-v "$sock:/tmp/xdg/$WAYLAND_DISPLAY"
		-e XDG_RUNTIME_DIR=/tmp/xdg -e WAYLAND_DISPLAY="$WAYLAND_DISPLAY"
		--device /dev/dri)
	for g in video render; do
		getent group "$g" >/dev/null && extra+=(--group-add "$(getent group "$g" | cut -d: -f3)")
	done
fi

tty=()
[ -t 0 ] && [ -t 1 ] && tty=(-it)

mkdir -p "$PUB_CACHE_DIR" "$GOMOD_DIR"
ensure_image
exec docker run --rm "${tty[@]}" \
	--user "$(id -u):$(id -g)" \
	-v "$ROOT:$ROOT" -w "$ROOT" \
	-v "$HOME_VOLUME:/home/dev" \
	-v "$PUB_CACHE_DIR:$PUB_CACHE_DIR" -e PUB_CACHE="$PUB_CACHE_DIR" \
	-v "$GOMOD_DIR:$GOMOD_DIR" -e GOMODCACHE="$GOMOD_DIR" \
	"${extra[@]}" \
	"$IMAGE" "$ROOT/docker/build.sh" "$@"
