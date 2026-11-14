#!/usr/bin/env bash
# Deploys what scripts/build.sh already built to the device. Runs ssh from the build container.
#
#   scripts/deploy.sh                 dev deploy: copy every built binary, script and the Flutter
#                                     libapp.so straight onto the device and restart what changed
#                                     (the permanent recovery suite is left alone)
#   scripts/deploy.sh COMPONENT...    dev deploy of just these (mixpad_webd, go, ui, recovery, ...)
#   scripts/deploy.sh full            install build/update/full as an update package
#   scripts/deploy.sh ui              install build/update/ui as an update package
#   scripts/deploy.sh bootstrap       one-time provisioning of a device (installs the recovery
#                                     suite in /orb_data/recovery)
#
#   --device USER@HOST    the device (default: MIXPAD_DEVICE in scripts/local.env)
#
# A dev deploy leaves the device's installed-state record untouched, so the web UI shows the files as
# modified until a package is installed. Packages go through the real update path (verify, health
# gate, recovery fallback) and are checked afterwards.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

device="" args=()
while [ $# -gt 0 ]; do
	case "$1" in
		--device) device="${2:?--device needs a value}"; shift ;;
		-h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		-*) die "unknown option: $1 (see --help)" ;;
		*) args+=("$1") ;;
	esac
	shift
done
prepare
[ -n "$device" ] || device="${MIXPAD_DEVICE:-}"
[ -n "$device" ] || die "no device: pass --device root@IP or set MIXPAD_DEVICE in scripts/local.env"
[ -n "${SSH_IDENTITY_FILE:-}" ] || die "no ssh identity: put mixpad_d1_ecdsa in the repo root or set SSH_IDENTITY_FILE in scripts/local.env"
[ -r "$SSH_IDENTITY_FILE" ] || die "ssh identity is not readable: $SSH_IDENTITY_FILE"

on_device() { run_in build "$@"; }
app_so="$MIXPAD_ROOT/src/ui/mixpad_flutter_gui/elinux/flutter/ephemeral/libapp.so"

case "${args[0]:-}" in
	bootstrap)
		[ ${#args[@]} -eq 1 ] || die "bootstrap takes no other argument"
		info "Provisioning $device"
		on_device "$MIXPAD_ROOT/deploy/bootstrap.sh" "$device"
		;;
	full|ui)
		[ ${#args[@]} -eq 1 ] || die "${args[0]} takes no other argument"
		profile="${args[0]}"
		package="$MIXPAD_ROOT/build/update/$profile/mixpad-update.tar.gz"
		[ -f "$package" ] || die "$package does not exist: run scripts/build.sh $profile first"
		info "Installing the $profile package on $device"
		on_device "$MIXPAD_ROOT/deploy/push.sh" "$device" "$package"
		info "Verifying the installed files"
		on_device ssh -o ForwardX11=no -i "$SSH_IDENTITY_FILE" "$device" \
			"/orb_data/recovery/mixpad_updater verify-installed"
		;;
	*)
		components=(${args[@]+"${args[@]}"})
		if [ ${#components[@]} -eq 0 ]; then
			# Everything that was built, except the permanent recovery suite.
			[ -f "$MIXPAD_ROOT/build/arm64/mixpad_webd" ] || die "nothing built yet: run scripts/build.sh first"
			components=(go mixpad_portal mixpad_ble_improv mixpad_btn_daemon system_init user_services wifi_failover)
			[ -f "$app_so" ] && components+=(mixpad_flutter_gui)
		fi
		# "recovery" is shorthand for the permanent recovery suite.
		expanded=()
		for c in "${components[@]}"; do
			if [ "$c" = recovery ]; then expanded+=(mixpad_updater mixpad_recovery_web mixpad_recovery_lcd)
			else expanded+=("$c"); fi
		done
		info "Dev deploy to $device: ${expanded[*]}"
		on_device env FLUTTER_APP_SO="$([ -f "$app_so" ] && echo "$app_so")" \
			"$MIXPAD_ROOT/deploy/dev-push.sh" "$device" "${expanded[@]}"
		;;
esac
