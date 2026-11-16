#!/bin/sh
# Prints the content hash of an image's sources: `image-hash.sh build`, `simulator` or `ha`.
# scripts/lib.sh uses it to tell whether the local image is current, and the image workflow tags
# the published image `dockerfile-<hash>` with it, so a checkout finds exactly the image it needs.
set -eu
dir="$(cd "$(dirname "$0")" && pwd)"
case "${1:-}" in
	build) files="$dir/Dockerfile $dir/entrypoint.sh" ;;
	simulator) files="$dir/Dockerfile.simulator" ;;
	ha) files="$dir/Dockerfile.ha" ;;
	*) echo "usage: image-hash.sh build|simulator|ha" >&2; exit 2 ;;
esac
# shellcheck disable=SC2086
if command -v sha256sum >/dev/null 2>&1; then cat $files | sha256sum; else cat $files | shasum -a 256; fi | cut -c1-16
