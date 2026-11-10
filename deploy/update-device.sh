#!/bin/sh
set -eu

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    echo "Usage: $0 DEVICE [COMPONENT[,COMPONENT...]]" >&2
    exit 2
fi

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd)
device=$1
components=${2:-mixpad_webd,mixpad_uid}
if [ "${UPDATE_SIGNING_KEY+x}" = x ]; then
    signing_key=$UPDATE_SIGNING_KEY
else
    signing_key=
fi
public_key=${UPDATE_PUBLIC_KEY:-$repo_root/update-ed25519.pub}
ssh_identity=${SSH_IDENTITY_FILE:-}

if [ -z "$ssh_identity" ] && [ -f "$repo_root/mixpad_d1_ecdsa" ]; then
    ssh_identity=$repo_root/mixpad_d1_ecdsa
elif [ -z "$ssh_identity" ] && [ -f "$repo_root/mixpad_d1_id_ed25519" ]; then
    ssh_identity=$repo_root/mixpad_d1_id_ed25519
fi
export SSH_IDENTITY_FILE=$ssh_identity

umask 077
if [ -n "$signing_key" ]; then
    if [ -f "$signing_key" ] && [ -f "$public_key" ]; then
        :
    elif [ ! -e "$signing_key" ] && [ ! -e "$public_key" ]; then
        make -C "$repo_root/src" update-tool
        "$repo_root/build/mixpad-update" keygen --private "$signing_key" --public "$public_key"
    else
        echo "Update signing keypair is incomplete; refusing to generate over existing files." >&2
        exit 1
    fi
else
    public_key=${UPDATE_PUBLIC_KEY-}
fi

if [ ! -r "$ssh_identity" ]; then
    echo "SSH identity is not readable: ${ssh_identity:-unset SSH_IDENTITY_FILE}" >&2
    exit 1
fi

version=${UPDATE_VERSION:-$(date -u +%Y.%m.%d-%H%M%S)}
make -C "$repo_root/src" update-package \
    UPDATE_SIGNING_KEY="$signing_key" \
    UPDATE_VERSION="$version" \
    UPDATE_COMPONENTS="$components"

UPDATE_PUBLIC_KEY=$public_key "$script_dir/bootstrap.sh" "$device"
"$script_dir/push.sh" "$device" "$repo_root/build/update/mixpad-update.tar.gz"

ssh -o ForwardX11=no -i "$ssh_identity" "$device" \
    "/oem/mixpad_update verify --components '$components'"

echo "Update of [$components] on $device completed and verified."
