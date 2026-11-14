#!/usr/bin/env bash
# Removes what the build generated, so the next build starts from scratch.
#
#   scripts/clean.sh             build outputs: object files, C binaries, update packages, Flutter
#                                build directories (the next build.sh rebuilds them)
#   scripts/clean.sh --dry-run   show what would be removed, remove nothing
#   scripts/clean.sh --caches    also forget the build container's home (Go build cache, ssh
#                                known_hosts) and the simulator's
#   scripts/clean.sh --images    also remove the Docker images (scripts/init.sh rebuilds them)
#   scripts/clean.sh --all       all of the above
#
# Files tracked by git are never removed (the repository carries some built binaries), and neither
# are your own Go module and pub caches, the Flutter SDK in tools/, or the device sysroot.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

dry=0 caches=0 images=0
for a in "$@"; do
	case "$a" in
		--dry-run) dry=1 ;;
		--caches) caches=1 ;;
		--images) images=1 ;;
		--all) caches=1; images=1 ;;
		-h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) die "unknown option: $a (see --help)" ;;
	esac
done

prepare
info "Build outputs"
if [ "$dry" = 1 ]; then in_container clean --dry-run; else in_container clean; fi

remove() { # remove <kind> <name>...
	local kind="$1"; shift
	local n
	for n in "$@"; do
		if [ "$dry" = 1 ]; then echo "remove $kind: $n"
		else docker "$kind" rm "$n" >/dev/null 2>&1 && echo "removed $kind: $n" || true; fi
	done
}
if [ "$caches" = 1 ]; then info "Container caches"; remove volume mixpad-build-home mixpad-simulator-home; fi
if [ "$images" = 1 ]; then info "Images"; remove image mixpad-build:local mixpad-simulator:local; fi
