#!/bin/sh
set -eu

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 DEVICE PACKAGE.tar.gz" >&2
    exit 2
fi

device=$1
package=$2
remote_package="/tmp/mixpad-update-$$.tar.gz"
remote_updater="/tmp/mixpad-update-runner-$$"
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
    "set +e; src_updater=/orb_data/recovery/mixpad_updater; if [ ! -x \"\$src_updater\" ]; then src_updater=/oem/mixpad_update; fi; cp \"\$src_updater\" '$remote_updater'; status=\$?; if [ \$status -eq 0 ]; then chmod 700 '$remote_updater'; status=\$?; fi; if [ \$status -eq 0 ]; then '$remote_updater' apply --package '$remote_package'; status=\$?; fi; rm -f '$remote_package' '$remote_updater'; exit \$status"
