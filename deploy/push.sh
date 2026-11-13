#!/bin/sh
set -eu

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 DEVICE PACKAGE.tar.gz" >&2
    exit 2
fi

device=$1
package=$2
remote_package="/tmp/mixpad-update-$$.tar.gz"
# Run the installed updater in place. Its process name must stay "mixpad_updater":
# user_services.sh/system_init.sh use `pidof mixpad_updater` to tell a live update
# from an interrupted one.
remote_updater="/orb_data/recovery/mixpad_updater"
ssh_target() {
    if [ -n "${SSH_IDENTITY_FILE:-}" ]; then
        ssh -o ForwardX11=no -i "$SSH_IDENTITY_FILE" "$@"
    else
        ssh -o ForwardX11=no "$@"
    fi
}

if [ ! -f "$package" ]; then
    echo "Package not found: $package" >&2
    exit 1
fi

ssh_target "$device" "cat > '$remote_package'" < "$package"
ssh_target "$device" \
    "set +e; if [ ! -x '$remote_updater' ]; then echo 'Missing $remote_updater on device' >&2; rm -f '$remote_package'; exit 1; fi; '$remote_updater' apply --package '$remote_package'; status=\$?; rm -f '$remote_package'; exit \$status"
