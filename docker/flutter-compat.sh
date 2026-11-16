#!/usr/bin/env bash
# Checks whether a Flutter version's engine can run on this device, before trying to build with it.
# Runs in the build container (it needs the network, curl, unzip and readelf):
#
#   scripts/shell.sh docker/flutter-compat.sh 3.27.1 [3.24.5 ...]
#
# The arguments are flutter-elinux tags (github.com/sony/flutter-elinux). For each, it downloads the release engine
# and the host tool `gen_snapshot` that Sony publishes for that engine revision, and reports:
#
#   - the newest glibc, libstdc++ and C++ ABI symbol versions the engine needs, against the device's limits;
#   - the libraries it links (NEEDED) that are not in sysroot/, which have to exist on the device;
#   - the newest glibc `gen_snapshot` needs, against the build container's.
#
# It cannot tell whether the engine works with the device's Mali driver, kernel or memory. Only running it does that
# (docs/architecture/flutter_upgrade_plan.md has the procedure and what we found for 3.27.1).
set -euo pipefail

# The device (docs: README, docker/README.md): glibc 2.29, libstdc++ 6.0.28 (GLIBCXX 3.4.28, CXXABI 1.3.12 from GCC 9).
DEVICE_GLIBC=2.29
DEVICE_GLIBCXX=3.4.28
DEVICE_CXXABI=1.3.12
# The build container (Ubuntu 20.04) runs gen_snapshot and the Dart SDK.
CONTAINER_GLIBC=2.31

[ $# -gt 0 ] || { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

# max_version FILE PREFIX: the highest PREFIX_x.y.z symbol version in FILE's dynamic symbols.
max_version() {
	# grep finds nothing when the library needs no such version (the engine links libstdc++ statically): that is not an error.
	{ readelf --dyn-syms -W "$1" | grep -o "$2_[0-9.]*" || true; } | sed "s/^$2_//" | sort -uV | tail -1
}
# within_limit VERSION LIMIT: true when VERSION is empty or not newer than LIMIT.
within_limit() {
	[ -z "$1" ] || [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$2" ]
}
verdict() { if within_limit "$1" "$2"; then echo "ok"; else echo "TOO NEW (limit $2)"; fi; }

status=0
for tag in "$@"; do
	echo "== flutter-elinux $tag"
	engine="$(curl -fsSL "https://raw.githubusercontent.com/sony/flutter-elinux/$tag/bin/internal/engine.version" | tr -d '[:space:]')" \
		|| { echo "   no such tag"; status=1; continue; }
	short="${engine:0:10}"
	dir="$work/$tag"; mkdir -p "$dir"
	if ! curl -fsSL -o "$dir/engine.zip" "https://github.com/sony/flutter-embedded-linux/releases/download/$short/elinux-arm64-release.zip"; then
		echo "   engine $short: no elinux-arm64-release.zip published"; status=1; continue
	fi
	unzip -oq "$dir/engine.zip" -d "$dir"
	lib="$dir/libflutter_engine.so"
	glibc="$(max_version "$lib" GLIBC)"; glibcxx="$(max_version "$lib" GLIBCXX)"; cxxabi="$(max_version "$lib" CXXABI)"
	echo "   engine revision $short"
	echo "   engine glibc    ${glibc:-none}   $(verdict "$glibc" "$DEVICE_GLIBC")"
	echo "   engine GLIBCXX  ${glibcxx:-none (linked in)}   $(verdict "$glibcxx" "$DEVICE_GLIBCXX")"
	echo "   engine CXXABI   ${cxxabi:-none}   $(verdict "$cxxabi" "$DEVICE_CXXABI")"
	for v in "$(verdict "$glibc" "$DEVICE_GLIBC")" "$(verdict "$glibcxx" "$DEVICE_GLIBCXX")" "$(verdict "$cxxabi" "$DEVICE_CXXABI")"; do
		[ "$v" = ok ] || status=1
	done
	extra=""
	while read -r need; do
		case "$need" in libc.so*|libm.so*|libdl.so*|libpthread.so*|ld-linux*) continue ;; esac
		if [ ! -e "$ROOT/sysroot/lib/$need" ] && [ ! -e "$ROOT/sysroot/rom/usr/lib/$need" ]; then extra="$extra $need"; fi
	done < <(readelf -d "$lib" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
	echo "   engine links, not in sysroot/:${extra:- nothing}   (each must exist on the device: check /usr/lib there)"
	gs="$dir/linux-x64/gen_snapshot"
	if [ -f "$gs" ]; then
		g="$(max_version "$gs" GLIBC)"
		echo "   gen_snapshot glibc ${g:-none}   $(verdict "$g" "$CONTAINER_GLIBC") (build container)"
		[ "$(verdict "$g" "$CONTAINER_GLIBC")" = ok ] || status=1
	else
		echo "   gen_snapshot: not in the archive"
	fi
done
exit "$status"
