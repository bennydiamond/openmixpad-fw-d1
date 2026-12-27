#!/usr/bin/env bash
# The work that happens inside the build container. Do not run this on the host: use the scripts
# in scripts/ (build.sh, test.sh, simulator.sh, shell.sh, deploy.sh), which start the container
# (docker/compose.yaml) and call this.
#
#   run.sh make [make args]    `make -C src ...` with the cross toolchain
#   run.sh app-so              Full Flutter arm64 release build in place: refreshes libapp.so and stages the
#                              runner and its libraries in build/flutter_gui/
#   run.sh full                The same build from a copy; keeps the bundle in build/full
#   run.sh runner              The same with the GBM backend (the device's), for our own runner
#   run.sh backend             Builds the GBM display backend (libflutter_elinux_gbm.so) from its source, unmodified
#   run.sh test [go|dart|shell|c]  Unit tests (default: all)
#   run.sh simulator [opts]    Build the UI for x64 and open it through Wayland
#                                --no-run, --size WxH, --mode dimmer|switch, --no-mock
#   run.sh lint [--fix]        Static checks: gofmt and go vet, Dart analyze, shellcheck
#   run.sh clean [--dry-run]   Delete generated build outputs (never tracked files)
#   run.sh setup               One-time host preparation: SDK, caches (see scripts/init.sh)
#
# The repository is mounted at its own absolute path: the Makefile and elinux/CMakeLists.txt refer
# to the device sysroot (mixpad_d1_backup/rootfs_tree) through the repo location, and git, Go and
# Flutter record absolute paths.
set -euo pipefail

[ -n "${MIXPAD_IN_CONTAINER:-}" ] || { echo "run.sh runs inside the build container; use scripts/*.sh" >&2; exit 1; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT/src/ui/mixpad_flutter_gui"
FLUTTER="$ROOT/tools/flutter-elinux/bin/flutter-elinux"

die() { echo "run.sh: $*" >&2; exit 1; }

# Pinned: the flutter-elinux revision this project was developed against (it pins Flutter 3.27.1).
FLUTTER_ELINUX_COMMIT=cbc86f6e71e26f20e0f823549d81e1f3cf4a26ae
# Pinned: the revision of the display backend's source we build (tag cb4b5fff73, named after the Flutter 3.27.1
# engine it targets; see docs/architecture/own_flutter_backend_plan.md).
FLUTTER_EMBEDDED_LINUX_COMMIT=61b90d507d68b1db2ec891bf06537def68fc3ab8

# Cross toolchain and host-side headers for the Makefile (read through `?=`).
toolchain_env() {
	export CC=aarch64-linux-gnu-gcc CXX=aarch64-linux-gnu-g++
	# The device rootfs ships no development files: the static startup helpers (__libc_csu_init,
	# atexit, ...) come from the toolchain's libc_nonshared.a.
	export LIBC_NONSHARED=/usr/aarch64-linux-gnu/lib/libc_nonshared.a
	# Architecture-independent headers of the dev packages (libdrm, glib, alsa, ffmpeg) are taken
	# from the container's /usr/include, after the cross libc headers.
	export HOST_INC_FLAG=-idirafter
	# The image's own (host) architecture: x86_64-linux-gnu or aarch64-linux-gnu.
	local multiarch; multiarch="$(uname -m)-linux-gnu"
	export GLIB_ARCH_INC=/usr/lib/$multiarch/glib-2.0/include
	export HOST_INC_ARCH=/usr/include/$multiarch
	export MIXPAD_LIBC_NONSHARED="$LIBC_NONSHARED"
	flutter_sysroot
}

# The device libraries of the flutter-elinux CMake files (see elinux/CMakeLists.txt): sysroot/.
flutter_sysroot() {
	export MIXPAD_DEVICE_SYSROOT="$ROOT/sysroot"
}

# Arguments of the arm64 release build. With the device sysroot, clang no longer finds the aarch64
# C++ target headers (bits/c++config.h) or the libc headers (features.h) by itself.
arm64_args() {
	local cxx=/usr/aarch64-linux-gnu/include/c++/9
	arm64_args=(build elinux "--target-arch=arm64" --release ${MIXPAD_BACKEND:+"--target-backend-type=$MIXPAD_BACKEND"}
		"--target-compiler-triple=aarch64-linux-gnu" "--target-sysroot=$ROOT/sysroot"
		"--system-include-directories=$cxx;$cxx/aarch64-linux-gnu;$cxx/backward;/usr/aarch64-linux-gnu/include")
}

# In place: refreshes elinux/flutter/ephemeral/libapp.so and leaves the bundle in the app's build/.
# It builds the GBM backend (the device's) and stages our runner and its two libraries in build/flutter_gui/
# (the engine is the SDK's; the backend library is built from source by in_backend),
# where the update package and the dev deploy pick them up.
in_app_so() {
	toolchain_env; MIXPAD_BACKEND=gbm arm64_args
	cd "$APP_DIR"
	"$FLUTTER" "${arm64_args[@]}"
	local bundle="$APP_DIR/build/elinux/arm64/release/bundle" out="$ROOT/build/flutter_gui"
	mkdir -p "$out"
	cp -f "$bundle/mixpad_flutter_gui" "$out/mixpad_gui"
	cp -f "$bundle/lib/libflutter_engine.so" "$out/"
	# The bundle's data directory: icudtl.dat (ICU data, which must be the engine's own ICU version) and flutter_assets (the icon
	# font, trimmed to the icons the app uses, and the manifests). They change with every build and go in the packages.
	mkdir -p "$out/data"
	find "$out/data" -mindepth 1 -delete
	cp -a "$bundle/data/." "$out/data/"
	# The bundle's icudtl.dat is the full 10 MB ICU data. The engine's own is 0.8 MB, the same ICU version (74), and what Flutter's
	# own Linux builds ship. A package installs every payload file each time, so 10 MB would be rewritten to flash on every update.
	cp -f "$ROOT/tools/flutter-elinux/flutter/bin/cache/artifacts/engine/linux-x64/icudtl.dat" "$out/data/icudtl.dat"
	# The display backend is built from source (in_backend), not taken from the SDK's prebuilt one.
	in_backend
	cp -f "$ROOT/build/backend/libflutter_elinux_gbm.so" "$out/"
}

# Copies the app (without build outputs) to an in-memory directory, so the device libapp.so in
# elinux/flutter/ephemeral is not touched, and cds there.
enter_app_copy() {
	tar -C "$APP_DIR" --exclude=./build --exclude=./.dart_tool \
		--exclude=./elinux/flutter/ephemeral -cf - . | tar -C /preview -xf -
	cd /preview
	# The package list lives in .dart_tool, left out above; `flutter test` and `flutter analyze` do not make it
	# again (`flutter build` does). Offline: from the host's pub cache, as the build has no network.
	"$FLUTTER" pub get --offline >/dev/null || die "flutter pub get --offline failed in the app copy"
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

# The display backend (libflutter_elinux_gbm.so) built from source: Sony's flutter-embedded-linux at the revision
# pinned above, plus our patches (src/ui/mixpad_flutter_gui/elinux/backend/patches, see its README.md), for the
# device. The pinned revision is exported from the clone in tools/ into build/backend-src, so the clone itself
# is never modified. The device's libraries (sysroot/) are only linked against; the headers come from the image.
in_backend() {
	local upstream="$ROOT/tools/flutter-embedded-linux" src="$ROOT/build/backend-src" out="$ROOT/build/backend"
	[ -d "$upstream/.git" ] || die "$upstream is missing: run scripts/init.sh"
	rm -rf "$src" "$out"
	mkdir -p "$src"
	git -C "$upstream" archive "$FLUTTER_EMBEDDED_LINUX_COMMIT" | tar -x -C "$src"
	# The export is its own git repository, so that `git apply` works on it and not on the enclosing checkout.
	git -C "$src" init -q
	local patch
	for patch in "$APP_DIR"/elinux/backend/patches/*.patch; do
		[ -e "$patch" ] || continue
		echo "patch: ${patch#"$ROOT"/}"
		git -C "$src" apply --whitespace=nowarn "$patch" || die "patch does not apply: $patch"
	done
	local sysroot="$ROOT/sysroot" cxx=/usr/aarch64-linux-gnu/include/c++/9
	local inc="-isystem $cxx -isystem $cxx/aarch64-linux-gnu -isystem $cxx/backward -isystem /usr/aarch64-linux-gnu/include -idirafter /usr/include -idirafter /usr/include/libdrm"
	local libs="-L$sysroot/lib -L$sysroot/rom/usr/lib"
	local link="$libs -Wl,--allow-shlib-undefined -Wl,-rpath-link=$sysroot/lib -Wl,-rpath-link=$sysroot/rom/usr/lib"
	# The CMake files link against the engine at a fixed place in the source tree: the SDK's release engine.
	mkdir -p "$out" "$src/build"
	ln -sf "$ROOT/tools/flutter-elinux/flutter/bin/cache/artifacts/engine/elinux-arm64-release/libflutter_engine.so" \
		"$src/build/libflutter_engine.so"
	CC=clang CXX=clang++ cmake -S "$src" -B "$out" -DCMAKE_BUILD_TYPE=Release \
		-DBUILD_ELINUX_SO=ON -DBACKEND_TYPE=DRM-GBM -DFLUTTER_RELEASE=ON -DENABLE_ELINUX_EMBEDDER_LOG=ON \
		-DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
		-DCMAKE_C_COMPILER_TARGET=aarch64-linux-gnu -DCMAKE_CXX_COMPILER_TARGET=aarch64-linux-gnu \
		-DCMAKE_SYSROOT="$sysroot" -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
		-DCMAKE_C_FLAGS="$inc" -DCMAKE_CXX_FLAGS="$inc" \
		-DCMAKE_SHARED_LINKER_FLAGS="$link" -DCMAKE_EXE_LINKER_FLAGS="$link"
	cmake --build "$out" -- -j"$(nproc)"
	ls -la "$out"/libflutter_elinux_gbm.so
}

in_simulator() {
	local run=1 size=170x320 mode=dimmer mock=1
	while [ $# -gt 0 ]; do
		case "$1" in
			--no-run) run=0 ;;
			--no-mock) mock=0 ;;
			--size) size="$2"; shift ;;
			--mode) mode="$2"; shift ;;
			*) die "unknown simulator option: $1" ;;
		esac
		shift
	done
	enter_app_copy
	"$FLUTTER" build elinux --target-arch=x64 --debug --target-backend-type=wayland
	[ "$run" = 1 ] || return 0
	local bundle="$PWD/build/elinux/x64/debug/bundle"
	if [ "$mock" = 1 ]; then
		# Stands in for mixpad_uid; commands typed in this terminal reach the UI. It needs no cleanup:
		# the container ends when the app, which takes over this process, exits.
		python3 "$ROOT/docker/mock_uid.py" --mode "$mode" <&0 &
	fi
	# exec: the window dies with SIGPIPE when the app runs as a child of this script.
	exec "$bundle/mixpad_flutter_gui" --bundle="$bundle" --width="${size%x*}" --height="${size#*x}"
}

in_make() {
	toolchain_env
	exec make -C "$ROOT/src" "$@"
}

in_test() {
	local what="${1:-all}" rc=0
	[ $# -eq 0 ] || shift   # what is left (test files, flutter test options) goes to `flutter test`
	case "$what" in all|go|dart|shell|c) ;; *) die "unknown test suite: $what (go|dart|shell|c|all)" ;; esac
	if [ "$what" = all ] || [ "$what" = go ]; then
		echo "== Go tests =="
		( cd "$ROOT/src/go/mixpad" && GOFLAGS=-mod=mod GOPROXY=off GOSUMDB=off go test ./... ) || rc=1
		echo "== btproxy (the src/go/btproxy fork): gofmt, go vet, tests =="
		make -s -C "$ROOT/src/go/btproxy" -f Makefile.mixpad test || rc=1
	fi
	if [ "$what" = all ] || [ "$what" = dart ]; then
		echo "== Dart tests =="
		# One file at a time: several tests bind the UI IPC port (127.0.0.1:9090).
		( enter_app_copy && "$FLUTTER" test --concurrency=1 "$@" ) || rc=1
	fi
	if [ "$what" = all ] || [ "$what" = c ]; then
		echo "== C tests =="
		# Built with the container's own compiler, not the cross toolchain, so they run here. The code
		# under test reads and writes only below the temporary root each test creates.
		local out; out="$(mktemp -d)"
		( cc -Wall -Wextra -Werror -O1 -std=gnu11 -o "$out/boot_guard_test" \
			"$ROOT/src/recovery/tests/boot_guard_test.c" "$ROOT/src/recovery/boot_guard.c" \
			"$ROOT/src/recovery/sha256.c" -lz && "$out/boot_guard_test" ) || rc=1
		( cc -Wall -Wextra -Werror -O1 -std=gnu11 -o "$out/backup_test" \
			"$ROOT/src/recovery/tests/backup_test.c" "$ROOT/src/recovery/backup.c" "$ROOT/src/recovery/boot_guard.c" \
			"$ROOT/src/recovery/pkg_stream.c" "$ROOT/src/recovery/sha256.c" -lz &&
			"$out/backup_test" "$ROOT/src/go/mixpad/internal/configd/daemon.go" ) || rc=1
		( cc -Wall -Wextra -Werror -O1 -std=gnu11 -o "$out/boot_gate_test" \
			"$ROOT/src/recovery/tests/boot_gate_test.c" "$ROOT/src/recovery/boot_gate.c" &&
			"$out/boot_gate_test" ) || rc=1
		( cc -Wall -Wextra -Werror -O1 -std=gnu11 -o "$out/setup_names_test" \
			"$ROOT/src/drivers/mixpad_drm_view/tests/setup_names_test.c" \
			"$ROOT/src/drivers/mixpad_drm_view/setup_names.c" && "$out/setup_names_test" ) || rc=1
		( cc -Wall -Wextra -Werror -O1 -std=gnu11 -o "$out/wifi_credentials_test" \
			"$ROOT/src/daemons/tests/wifi_credentials_test.c" && "$out/wifi_credentials_test" ) || rc=1
		# The recovery page against the real updater, both built for the container, on a fixture root.
		local r="$ROOT/src/recovery"
		( cc -Wall -Wextra -Werror -O1 -std=gnu11 -o "$out/mixpad_updater" "$r/mixpad_updater.c" \
			"$r/boot_guard.c" "$r/backup.c" "$r/pkg_stream.c" "$r/sha256.c" -lz &&
			cc -Wall -Wextra -Werror -O1 -std=gnu11 -o "$out/mixpad_recovery_web" "$r/mixpad_recovery_web.c" \
			"$r/pkg_stream.c" "$r/sha256.c" -lz &&
			sh "$r/tests/recovery_web_test.sh" "$out" ) || rc=1
		rm -rf "$out"
	fi
	if [ "$what" = all ] || [ "$what" = shell ]; then
		echo "== Shell script syntax =="
		local f
		for f in "$ROOT"/scripts/*.sh "$ROOT"/deploy/*.sh "$ROOT"/docker/run.sh "$ROOT"/services/*.sh; do
			bash -n "$f" || rc=1
		done
		echo "== Boot script tests =="
		for f in "$ROOT"/services/tests/*.sh; do
			sh "$f" || rc=1
		done
	fi
	return $rc
}

in_lint() {
	local fix=0 rc=0
	case "${1:-}" in --fix) fix=1 ;; "") ;; *) die "unknown lint option: $1" ;; esac

	echo "== Go: gofmt, go vet =="
	(
		cd "$ROOT/src/go/mixpad"
		if [ "$fix" = 1 ]; then gofmt -w .; fi
		unformatted="$(gofmt -l .)"
		if [ -n "$unformatted" ]; then
			echo "not gofmt-formatted (scripts/lint.sh --fix formats them):"
			echo "$unformatted"
			exit 1
		fi
		GOFLAGS=-mod=mod GOPROXY=off GOSUMDB=off go vet ./...
	) || rc=1

	echo "== Dart: analyze =="
	( enter_app_copy && "$FLUTTER" analyze ) || rc=1

	echo "== Shell: shellcheck =="
	# Our own scripts: warnings and up. The device boot scripts (services/) target BusyBox ash, where
	# several POSIX-sh warnings (ulimit -c, ...) are wrong: only real errors there.
	cd "$ROOT"
	shellcheck -x -S warning scripts/*.sh docker/run.sh deploy/*.sh || rc=1
	shellcheck -S error services/*.sh || rc=1
	shellcheck -x -S warning services/tests/*.sh src/recovery/tests/*.sh || rc=1
	return $rc
}

# Deletes what the build generates. Tracked files are always kept, and nothing outside the build
# outputs is touched.
in_clean() {
	local dry=0 f
	case "${1:-}" in --dry-run) dry=1 ;; "") ;; *) die "unknown clean option: $1" ;; esac
	cd "$ROOT"
	{
		make -s -C src print-generated
		find "$ROOT/src" -path "$ROOT/src/ui" -prune -o -path "$ROOT/src/go" -prune -o \
			\( -name '*.o' -o -name '*.a' \) -print
		printf '%s\n' "$ROOT/build/update" "$ROOT/build/full" "$ROOT/build/flutter_gui" \
			"$ROOT/build/mixpad-update" "$APP_DIR/build" "$APP_DIR/.dart_tool" \
			"$APP_DIR/elinux/flutter/ephemeral"
	} | sort -u | while IFS= read -r f; do
		[ -e "$f" ] || continue
		if [ -n "$(git ls-files -- "$f")" ]; then
			echo "keep (tracked): ${f#"$ROOT"/}"
			continue
		fi
		echo "remove: ${f#"$ROOT"/}"
		[ "$dry" = 1 ] || rm -rf -- "$f"
	done
}

# One-time preparation of what the build needs from the network: the flutter-elinux SDK and its
# engine artifacts, the Flutter package cache and the Go modules. Idempotent.
in_setup() {
	local sdk="$ROOT/tools/flutter-elinux"
	if [ ! -d "$sdk/.git" ]; then
		echo "== flutter-elinux SDK =="
		mkdir -p "$ROOT/tools"
		git clone https://github.com/sony/flutter-elinux.git "$sdk"
		git -C "$sdk" checkout --quiet "$FLUTTER_ELINUX_COMMIT"
	fi
	local embedder="$ROOT/tools/flutter-embedded-linux"
	if [ ! -d "$embedder/.git" ]; then
		echo "== flutter-embedded-linux (the display backend's source) =="
		git clone https://github.com/sony/flutter-embedded-linux.git "$embedder"
		git -C "$embedder" checkout --quiet "$FLUTTER_EMBEDDED_LINUX_COMMIT"
	fi
	echo "== Flutter engine artifacts =="
	# The wrapper clones the Flutter SDK it pins on first use.
	"$FLUTTER" precache --elinux
	echo "== Flutter packages =="
	( cd "$APP_DIR" && "$FLUTTER" pub get )
	echo "== Go modules =="
	( cd "$ROOT/src/go/mixpad" && GOFLAGS=-mod=mod GOPROXY=https://proxy.golang.org,direct go mod download )
}

inside() {
	local cmd="${1:-}"; [ $# -gt 0 ] && shift
	case "$cmd" in
		make) in_make "$@" ;;
		app-so) in_app_so ;;
		full) in_full ;;
		runner) MIXPAD_BACKEND=gbm in_full ;;
		backend) toolchain_env; in_backend ;;
		test) in_test "$@" ;;
		simulator) in_simulator "$@" ;;
		lint) in_lint "$@" ;;
		clean) in_clean "$@" ;;
		setup) in_setup ;;
		shell) if [ $# -gt 0 ]; then exec "$@"; else exec bash; fi ;;
		*) sed -n '2,14p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 2 ;;
	esac
}

inside "$@"
