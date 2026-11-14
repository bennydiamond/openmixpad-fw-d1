#!/usr/bin/env bash
# Compiles the Flutter UI for this PC and opens it in a window, 170x320 like the device's LCD, to try
# out layouts and widgets before flashing them.
#
#   scripts/simulator.sh                  dimmer mode
#   scripts/simulator.sh --mode switch    switch mode (one big on/off button)
#   scripts/simulator.sh --size 340x640   a bigger window
#   scripts/simulator.sh --no-run         only check that it compiles
#   scripts/simulator.sh --no-mock        do not start the stand-in for mixpad_uid
#
# Needs a Wayland session (the window is shown through your compositor's socket). Every run rebuilds
# from the current sources (about 15 s); there is no hot reload. The device's libapp.so is never
# touched. While it runs, type into this terminal to drive the UI like the device's mixpad_uid would:
#   switch | dimmer     change the mode        name Kitchen     change the entity name
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

run=1
for a in "$@"; do
	case "$a" in
		-h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		--no-run) run=0 ;;
	esac
done
prepare simulator

if [ "$run" = 0 ]; then
	run_in simulator "$MIXPAD_ROOT/docker/run.sh" simulator "$@"
	exit
fi

[ -n "${WAYLAND_DISPLAY:-}" ] && [ -n "${XDG_RUNTIME_DIR:-}" ] \
	|| die "no Wayland session (WAYLAND_DISPLAY / XDG_RUNTIME_DIR are not set); use --no-run to only compile"
[ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ] || die "Wayland socket not found: $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
[ -d /dev/dri ] || die "/dev/dri not found: the simulator needs GPU access"
export MIXPAD_WAYLAND_SOCKET="$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
# The window needs access to the GPU: pass the groups that own the device nodes.
gid_of() { getent group "$1" 2>/dev/null | cut -d: -f3; }
MIXPAD_GID_VIDEO="$(gid_of video)"; MIXPAD_GID_RENDER="$(gid_of render)"
export MIXPAD_GID_VIDEO="${MIXPAD_GID_VIDEO:-44}" MIXPAD_GID_RENDER="${MIXPAD_GID_RENDER:-105}"

run_in simulator "$MIXPAD_ROOT/docker/run.sh" simulator "$@"
