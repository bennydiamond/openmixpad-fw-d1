#!/usr/bin/env bash
# A shell inside the build container, in the repository root (mounted at its host path), with the
# cross toolchain, Go and the Flutter SDK. Files you write there belong to you on the host.
#
#   scripts/shell.sh              interactive shell
#   scripts/shell.sh COMMAND...   run one command and exit
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

case "${1:-}" in -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
prepare
if [ $# -gt 0 ]; then in_container shell "$@"; else in_container shell; fi
