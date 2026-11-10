#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
    echo "Usage: $0 DEVICE" >&2
    exit 2
fi

device=$1
public_key=${UPDATE_PUBLIC_KEY-}
updater=build/arm64/mixpad_update
ssh_target() {
    if [ -n "${SSH_IDENTITY_FILE:-}" ]; then
        ssh -o ForwardX11=no -i "$SSH_IDENTITY_FILE" "$@"
    else
        ssh -o ForwardX11=no "$@"
    fi
}
oem_was_readonly=0
restore_oem_mount() {
    if [ "$oem_was_readonly" -eq 1 ]; then
        if ! ssh_target "$device" 'mount -o remount,ro /oem'; then
            echo "Failed to restore /oem to read-only on $device." >&2
            return 1
        fi
        oem_was_readonly=0
    fi
}
on_exit() {
    status=$?
    trap - EXIT
    if ! restore_oem_mount; then
        status=1
    fi
    exit "$status"
}
trap on_exit EXIT

if [ ! -x "$updater" ]; then
    echo "Build the device updater first: make -C src go" >&2
    exit 1
fi
if [ -n "$public_key" ] && [ ! -f "$public_key" ]; then
    echo "Trusted public key not found: $public_key" >&2
    exit 1
fi

mount_options=$(ssh_target "$device" 'awk '\''$2 == "/oem" { print $4 }'\'' /proc/mounts')
if [ -z "$mount_options" ]; then
    echo "Could not find the /oem mount on $device." >&2
    exit 1
fi
case ",$mount_options," in
    *,ro,*)
        if ! ssh_target "$device" 'mount -o remount,rw /oem'; then
            echo "Could not remount /oem read-write on $device." >&2
            exit 1
        fi
        oem_was_readonly=1
        if ! ssh_target "$device" 'awk '\''$2 == "/oem" { print $4 }'\'' /proc/mounts | grep -qE "(^|,)rw(,|$)"'; then
            echo "/oem did not become read-write on $device." >&2
            exit 1
        fi
        ;;
    *,rw,*) ;;
    *)
        echo "Unrecognized /oem mount options on $device: $mount_options" >&2
        exit 1
        ;;
esac

if ssh_target "$device" 'test -f /oem/update-ed25519.pub'; then
    if [ -n "$public_key" ] && ! ssh_target "$device" 'cmp -s /oem/update-ed25519.pub -' < "$public_key"; then
        echo "Device update key differs from $public_key; refusing to replace its trust key." >&2
        exit 1
    fi
elif [ -n "$public_key" ]; then
    ssh_target "$device" 'cat > /oem/update-ed25519.pub.new && chmod 0644 /oem/update-ed25519.pub.new && mv /oem/update-ed25519.pub.new /oem/update-ed25519.pub' < "$public_key"
fi

if ! ssh_target "$device" 'test -x /oem/mixpad_update'; then
    ssh_target "$device" 'cat > /oem/mixpad_update.new && chmod 0755 /oem/mixpad_update.new && mv /oem/mixpad_update.new /oem/mixpad_update' < "$updater"
fi

echo "Updater is ready on $device."
