#!/usr/bin/env bash
# Deploys what scripts/build.sh already built to the device. Runs ssh from the build container.
#
#   scripts/deploy.sh                 dev deploy: copy every built binary, script, the recovery
#                                     suite and the Flutter libapp.so straight onto the device and
#                                     restart what changed
#   scripts/deploy.sh COMPONENT...    dev deploy of just these (mixpad_webd, go, ui, recovery, ...)
#   scripts/deploy.sh full            install build/update/full as an update package
#   scripts/deploy.sh ui              install build/update/ui as an update package
#   scripts/deploy.sh bootstrap       one-time provisioning of a device (installs the recovery
#                                     suite in /orb_data/recovery)
#
#   --device USER@HOST    the device (default: MIXPAD_DEVICE in scripts/local.env)
#   --identity FILE       the ssh key (default: SSH_IDENTITY_FILE in scripts/local.env)
#   --dry-run             say what would be done, touch nothing
#
# A dev deploy leaves the device's installed-state record untouched, so the web UI shows the files as
# modified until a package is installed. Packages go through the real update path (verify, health
# gate, recovery fallback) and are checked afterwards.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

args=() dry=0
while [ $# -gt 0 ]; do
	if device_option "$@"; then shift "$DEVICE_OPT_SHIFT"; continue; fi
	case "$1" in
		--dry-run) dry=1 ;;
		-h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		-*) die "unknown option: $1 (see --help)" ;;
		*) args+=("$1") ;;
	esac
	shift
done
prepare
require_device
device="$MIXPAD_DEVICE"

# With --dry-run the commands are shown instead of run.
in_build() { if [ "$dry" = 1 ]; then echo "would run in the build container: $*"; else run_in build "$@"; fi; }
app_so="$MIXPAD_ROOT/src/ui/mixpad_flutter_gui/elinux/flutter/ephemeral/libapp.so"

case "${args[0]:-}" in
	bootstrap)
		[ ${#args[@]} -eq 1 ] || die "bootstrap takes no other argument"
		info "Provisioning $device"
		in_build "$MIXPAD_ROOT/deploy/bootstrap.sh" "$device"
		;;
	full|ui)
		[ ${#args[@]} -eq 1 ] || die "${args[0]} takes no other argument"
		profile="${args[0]}"
		package="$MIXPAD_ROOT/build/update/$profile/mixpad-update.tar.gz"
		[ -f "$package" ] || die "$package does not exist: run scripts/build.sh $profile first"
		info "Installing the $profile package on $device"
		in_build "$MIXPAD_ROOT/deploy/push.sh" "$device" "$package"
		if [ "$profile" = full ]; then
			# A full update ends with a reboot of the device (docs: software_updates.md). Wait for it to go down and
			# come back before checking anything, or the check would run against a device that is shutting down.
			info "Waiting for the device to restart (a full update reboots it)"
			if [ "$dry" = 1 ]; then
				echo "would wait for $device to go down and come back"
			else
				went_down=0
				for _ in $(seq 1 30); do
					if ! in_build ssh -o ForwardX11=no -o BatchMode=yes -o ConnectTimeout=8 -i "$SSH_IDENTITY_FILE" "$device" true >/dev/null 2>&1; then went_down=1; break; fi
					sleep 2
				done
				[ "$went_down" = 1 ] || warn "the device did not go down within a minute; checking it as it is"
				up=0
				for _ in $(seq 1 90); do
					if in_build ssh -o ForwardX11=no -o BatchMode=yes -o ConnectTimeout=8 -i "$SSH_IDENTITY_FILE" "$device" true >/dev/null 2>&1; then up=1; break; fi
					sleep 2
				done
				[ "$up" = 1 ] || die "the device did not come back within three minutes: check the screen (it may be in Recovery Mode)"
				sleep 5
			fi
		fi
		info "Verifying the installed files"
		in_build ssh -o ForwardX11=no -i "$SSH_IDENTITY_FILE" "$device" \
			"/orb_data/recovery/mixpad_updater verify-installed"
		;;
	*)
		components=(${args[@]+"${args[@]}"})
		if [ ${#components[@]} -eq 0 ]; then
			# Everything that was built, recovery suite included.
			[ -f "$MIXPAD_ROOT/build/arm64/mixpad_webd" ] || die "nothing built yet: run scripts/build.sh first"
			components=(go mixpad_portal mixpad_ble_improv mixpad_btn_daemon failover_display system_init user_services wifi_failover recovery)
			[ -f "$app_so" ] && components+=(flutter)
		fi
		# "recovery" is shorthand for the permanent recovery suite.
		expanded=()
		for c in "${components[@]}"; do
			if [ "$c" = recovery ]; then expanded+=(mixpad_updater mixpad_recovery_web mixpad_recovery_lcd)
			else expanded+=("$c"); fi
		done
		info "Dev deploy to $device: ${expanded[*]}"
		in_build env FLUTTER_APP_SO="$([ -f "$app_so" ] && echo "$app_so")" \
			"$MIXPAD_ROOT/deploy/dev-push.sh" "$device" "${expanded[@]}"
		;;
esac
