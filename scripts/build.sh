#!/usr/bin/env bash
# Builds the project in the build container.
#
#   scripts/build.sh                 everything: Go daemons, C programs, Flutter UI, and both update
#                                    packages (build/update/full and build/update/ui)
#   scripts/build.sh TARGET...       only what is named:
#
#   sets       all        same as no argument
#              go         every Go daemon and tool, and btproxy
#              native     every C program (daemons, drivers, recovery suite)
#              daemons    mixpad_ble_improv, mixpad_btn_daemon, mixpad_portal
#              recovery   mixpad_updater, mixpad_recovery_web, mixpad_recovery_lcd
#              flutter    the Flutter UI (libapp.so)
#              packages   both update packages (builds what they need)
#              full | ui  one update package
#   components any component of deploy/package.json, e.g. mixpad_webd, mixpad_portal,
#              mixpad_flutter_gui (system_init and user_services are scripts; wifi_failover is the script, the
#              still-image viewer and the images it shows, so it builds the viewer)
#   btproxy    the Bluetooth proxy, built by its own submodule (src/go/btproxy)
#
#   --version V            version label of the packages (default: build date and time)
#
# Packages are written to build/update/<full|ui>/mixpad-update.tar.gz.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

version="" targets=()
while [ $# -gt 0 ]; do
	case "$1" in
		--version) version="${2:?--version needs a value}"; shift ;;
		-h|--help) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		-*) die "unknown option: $1 (see --help)" ;;
		*) targets+=("$1") ;;
	esac
	shift
done
[ ${#targets[@]} -gt 0 ] || targets=(all)
[ -n "$version" ] || version="$(date -u +%Y.%m.%d-%H%M%S)"

# Make targets, in order, and the packages to assemble afterwards.
make_targets=() profiles=()
add_make() { make_targets+=("$@"); }
add_profile() {
	local p
	for p in ${profiles[@]+"${profiles[@]}"}; do [ "$p" = "$1" ] && return; done
	profiles+=("$1")
}

for t in "${targets[@]}"; do
	case "$t" in
		all) add_make all go flutter; add_profile full; add_profile ui ;;
		go) add_make go ;;
		native) add_make all ;;
		daemons) add_make daemons ;;
		recovery) add_make recovery ;;
		flutter) add_make flutter ;;
		packages) add_make flutter; add_profile full; add_profile ui ;;
		full) add_make flutter; add_profile full ;;
		ui) add_make flutter; add_profile ui ;;
		wifi_failover) add_make build-wifi_failover ;;
		system_init|user_services) info "$t is a shell script: nothing to build" ;;
		mixpad_*) add_make "build-$t" ;;
		btproxy) add_make btproxy ;;
		*) die "unknown target: $t (see --help)" ;;
	esac
done

prepare

if [ ${#make_targets[@]} -gt 0 ]; then
	info "make ${make_targets[*]}"
	in_container make "${make_targets[@]}" UPDATE_VERSION="$version"
fi
for p in ${profiles[@]+"${profiles[@]}"}; do
	info "Update package: $p ($version)"
	in_container make update-package UPDATE_PROFILE="$p" UPDATE_OUT_DIR="build/update/$p" UPDATE_VERSION="$version"
done

if [ ${#profiles[@]} -gt 0 ]; then
	echo >&2
	for p in "${profiles[@]}"; do
		ls -l "$MIXPAD_ROOT/build/update/$p/mixpad-update.tar.gz" >&2
	done
fi
