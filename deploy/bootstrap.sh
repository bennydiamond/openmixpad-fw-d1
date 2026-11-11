#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
    echo "Usage: $0 DEVICE" >&2
    exit 2
fi

device=$1
updater=build/arm64/mixpad_update
recovery_updater=src/recovery/mixpad_updater
recovery_web=src/recovery/mixpad_recovery_web
recovery_lcd=src/recovery/mixpad_recovery_lcd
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

if [ ! -x "$recovery_updater" ] || [ ! -x "$recovery_web" ] || [ ! -x "$recovery_lcd" ]; then
    echo "Build the C recovery binaries first: make -C src recovery CC=aarch64-linux-gnu-gcc" >&2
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
        ;;
    *,rw,*) ;;
    *)
        echo "Unrecognized /oem mount options on $device: $mount_options" >&2
        exit 1
        ;;
esac

ssh_target "$device" 'rm -f /oem/update-ed25519.pub'

if [ -x "$updater" ] && ! ssh_target "$device" 'test -x /oem/mixpad_update'; then
    ssh_target "$device" 'cat > /oem/mixpad_update.new && chmod 0755 /oem/mixpad_update.new && mv /oem/mixpad_update.new /oem/mixpad_update' < "$updater"
fi

ssh_target "$device" '
if awk '\''$2 == "/orb_data" { found = 1 } END { exit !found }'\'' /proc/mounts; then
    for entry in /orb_data/* /orb_data/.*; do
        base=${entry##*/}
        case "$base" in
            .|..|lost+found|.update_in_progress|recovery|recovery.*|"*"|".*")
                continue
                ;;
        esac
        rm -rf "$entry"
    done
    mkdir -p /orb_data/recovery
fi
'

for bin_path in "$recovery_updater" "$recovery_web" "$recovery_lcd"; do
    bin_name=$(basename "$bin_path")
    ssh_target "$device" "cat > '/orb_data/recovery/$bin_name.new' && chmod 0755 '/orb_data/recovery/$bin_name.new' && mv '/orb_data/recovery/$bin_name.new' '/orb_data/recovery/$bin_name'" < "$bin_path"
done

echo "Updater and /orb_data/recovery binaries provisioned on $device."
