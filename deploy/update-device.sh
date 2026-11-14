#!/bin/sh
# shellcheck disable=SC1007  # `CDPATH= cd` is the intended idiom
set -eu

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    echo "Usage: $0 DEVICE [COMPONENT[,COMPONENT...]]" >&2
    exit 2
fi

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd)
device=$1
profile=${UPDATE_PROFILE:-full}
components=${2:-}
ssh_identity=${SSH_IDENTITY_FILE:-}

if [ -z "$ssh_identity" ] && [ -f "$repo_root/mixpad_d1_ecdsa" ]; then
    ssh_identity=$repo_root/mixpad_d1_ecdsa
elif [ -z "$ssh_identity" ] && [ -f "$repo_root/mixpad_d1_id_ed25519" ]; then
    ssh_identity=$repo_root/mixpad_d1_id_ed25519
fi
export SSH_IDENTITY_FILE=$ssh_identity

if [ ! -r "$ssh_identity" ]; then
    echo "SSH identity is not readable: ${ssh_identity:-unset SSH_IDENTITY_FILE}" >&2
    exit 1
fi

version=${UPDATE_VERSION:-$(date -u +%Y.%m.%d-%H%M%S)}
# The build runs in the build container (scripts/shell.sh) unless BUILD_IN_DOCKER=0.
package_dir=build/update/$profile
if [ -n "${MIXPAD_IN_CONTAINER:-}" ]; then
    "$repo_root/docker/run.sh" make update-package UPDATE_PROFILE="$profile" \
        UPDATE_OUT_DIR="$package_dir" UPDATE_VERSION="$version" UPDATE_COMPONENTS="$components"
elif [ "${BUILD_IN_DOCKER:-1}" = 1 ]; then
    "$repo_root/scripts/shell.sh" "$repo_root/docker/run.sh" make update-package UPDATE_PROFILE="$profile" \
        UPDATE_OUT_DIR="$package_dir" UPDATE_VERSION="$version" UPDATE_COMPONENTS="$components"
else
    cc_bin=${CC:-aarch64-linux-gnu-gcc}
    make -C "$repo_root/src" update-package \
        CC="$cc_bin" \
        UPDATE_PROFILE="$profile" \
        UPDATE_OUT_DIR="$package_dir" \
        UPDATE_VERSION="$version" \
        UPDATE_COMPONENTS="$components"
fi

"$script_dir/bootstrap.sh" "$device"
"$script_dir/push.sh" "$device" "$repo_root/$package_dir/mixpad-update.tar.gz"

if [ -n "$components" ]; then
    ssh -o ForwardX11=no -i "$ssh_identity" "$device" \
        "/orb_data/recovery/mixpad_updater verify-installed --components '$components'"
    echo "Update ($profile) of [$components] on $device completed and verified."
else
    ssh -o ForwardX11=no -i "$ssh_identity" "$device" \
        "/orb_data/recovery/mixpad_updater verify-installed"
    echo "Update ($profile) on $device completed and verified."
fi
