#!/usr/bin/env bash
# Builds and previews the MixPad Flutter UI inside a container, so the result does not depend on
# the host's compiler, libc or installed libraries.
#
#   flutter-docker.sh app-so            Full arm64 release build in place: refreshes libapp.so
#                                       (what `make flutter` runs).
#   flutter-docker.sh full [outdir]     Full arm64 release build with the native runner (build/full).
#   flutter-docker.sh preview [opts]    Build the UI for this machine (x64, debug) and open it in a
#                                       170x320 window through the host's Wayland compositor.
#                                         --no-run   build only
#                                         --size WxH window size (default 170x320, the LCD)
#   flutter-docker.sh shell [cmd...]    Shell (or one command) in the build environment.
#   flutter-docker.sh image             (Re)build the image; the other commands do it on demand.
#
# The repository is mounted at its own absolute path, because elinux/CMakeLists.txt refers to the
# device sysroot (mixpad_d1_backup/rootfs_tree) through the repo location.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HERE="$ROOT/docker/flutter"
APP_DIR="$ROOT/src/ui/mixpad_flutter_gui"
SDK="$ROOT/tools/flutter-elinux"
FLUTTER="$SDK/bin/flutter-elinux"
IMAGE="mixpad-flutter-build:$(sha256sum "$HERE/Dockerfile" | cut -c1-12)"
HOME_VOLUME="mixpad-flutter-home"
# The pub cache is shared with the host at the same path: .dart_tool/package_config.json records
# absolute paths into it, so a host build and a container build then read the same configuration.
PUB_CACHE_DIR="${PUB_CACHE:-$HOME/.pub-cache}"

die() { echo "flutter-docker: $*" >&2; exit 1; }

[ -x "$FLUTTER" ] || die "flutter-elinux SDK not found at $SDK"
command -v docker >/dev/null || die "docker is not installed"

ensure_image() {
	docker image inspect "$IMAGE" >/dev/null 2>&1 && return 0
	echo "Building $IMAGE ..." >&2
	docker build -t "$IMAGE" "$HERE" >&2
}

# run_container <extra docker args...> -- <command...>
run_container() {
	local extra=()
	while [ "$1" != "--" ]; do extra+=("$1"); shift; done
	shift
	local tty=()
	mkdir -p "$PUB_CACHE_DIR"
	[ -t 0 ] && [ -t 1 ] && tty=(-it)
	docker run --rm "${tty[@]}" \
		--user "$(id -u):$(id -g)" \
		-v "$ROOT:$ROOT" -w "$APP_DIR" \
		-v "$HOME_VOLUME:/home/dev" \
		-v "$PUB_CACHE_DIR:$PUB_CACHE_DIR" -e PUB_CACHE="$PUB_CACHE_DIR" \
		"${extra[@]}" \
		"$IMAGE" "$@"
}

# Environment and arguments of the arm64 release build. The container's toolchain links the native
# runner against the device sysroot, so the whole flutter-elinux build runs, runner included.
arm64_env=(
	-e MIXPAD_DEVICE_SYSROOT="$ROOT/mixpad_d1_backup/rootfs_tree"
	-e MIXPAD_LIBC_NONSHARED=/usr/aarch64-linux-gnu/lib/libc_nonshared.a
)
# With the device sysroot, clang no longer finds the aarch64 C++ target headers (bits/c++config.h)
# or the libc headers (features.h) from the cross packages.
cxx=/usr/aarch64-linux-gnu/include/c++/9
arm64_args=(build elinux --target-arch=arm64 --release
	"--system-include-directories=$cxx;$cxx/aarch64-linux-gnu;$cxx/backward;/usr/aarch64-linux-gnu/include")

# In place: refreshes elinux/flutter/ephemeral/libapp.so and leaves the bundle in the app's build/.
cmd_app_so() {
	ensure_image
	run_container "${arm64_env[@]}" -- "$FLUTTER" "${arm64_args[@]}"
}

# Full arm64 release build, native runner included, from an in-memory copy of the app (the device
# libapp.so in elinux/flutter/ephemeral is not touched). Output: <out>/bundle (default: build/full).
cmd_full() {
	ensure_image
	local out="${1:-$ROOT/build/full}"
	rm -rf "$out"; mkdir -p "$out"
	run_container "${arm64_env[@]}" -v "$out:/out" \
		--tmpfs "/preview:rw,exec,uid=$(id -u),gid=$(id -g),mode=755" \
		-e FLUTTER="$FLUTTER" -e APP_DIR="$APP_DIR" -- bash -c '
		set -e
		tar -C "$APP_DIR" --exclude=./build --exclude=./.dart_tool \
			--exclude=./elinux/flutter/ephemeral -cf - . | tar -C /preview -xf -
		cd /preview
		"$FLUTTER" "$@"
		cp -a build/elinux/arm64/release/bundle /out/' bash "${arm64_args[@]}"
}

cmd_preview() {
	local run=1 size=170x320
	while [ $# -gt 0 ]; do
		case "$1" in
			--no-run) run=0 ;;
			--size) size="$2"; shift ;;
			*) die "unknown preview option: $1" ;;
		esac
		shift
	done
	local width="${size%x*}" height="${size#*x}"
	[ "$run" = 0 ] || [ -n "${WAYLAND_DISPLAY:-}" ] || die "WAYLAND_DISPLAY is not set; use --no-run"
	ensure_image

	# The preview must not touch the device build: ephemeral/ holds the arm64 libapp.so that
	# `make flutter` and the deploy scripts pick up. It therefore builds from a copy of the app in
	# an in-memory directory that vanishes with the container; each run copies the current sources.
	local shadow=(--tmpfs "/preview:rw,exec,uid=$(id -u),gid=$(id -g),mode=755")

	# Values reach the in-container script as environment variables, not through quoting.
	local script='
		set -e
		tar -C "$APP_DIR" --exclude=./build --exclude=./.dart_tool \
			--exclude=./elinux/flutter/ephemeral -cf - . | tar -C /preview -xf -
		cd /preview
		"$FLUTTER" build elinux --target-arch=x64 --debug --target-backend-type=wayland
		[ "$RUN" = 1 ] || exit 0
		bundle="$PWD/build/elinux/x64/debug/bundle"
		exec "$bundle/mixpad_flutter_gui" --bundle="$bundle" --width="$WIDTH" --height="$HEIGHT"
	'
	local gui=()
	if [ "$run" = 1 ]; then
		local sock="$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
		[ -S "$sock" ] || die "Wayland socket $sock not found"
		gui=(--network host
			-v "$sock:/tmp/xdg/$WAYLAND_DISPLAY"
			-e XDG_RUNTIME_DIR=/tmp/xdg -e WAYLAND_DISPLAY="$WAYLAND_DISPLAY"
			--device /dev/dri)
		local g
		for g in video render; do
			getent group "$g" >/dev/null && gui+=(--group-add "$(getent group "$g" | cut -d: -f3)")
		done
	fi
	run_container "${shadow[@]}" "${gui[@]}" \
		-e FLUTTER="$FLUTTER" -e APP_DIR="$APP_DIR" -e RUN="$run" -e WIDTH="$width" -e HEIGHT="$height" -- \
		bash -c "$script"
}

cmd_shell() {
	ensure_image
	if [ $# -gt 0 ]; then run_container -- "$@"; else run_container -- bash; fi
}

case "${1:-}" in
	app-so) cmd_app_so ;;
	full) shift; cmd_full "$@" ;;
	preview) shift; cmd_preview "$@" ;;
	shell) shift; cmd_shell "$@" ;;
	image) docker build -t "$IMAGE" "$HERE" ;;
	*) sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
