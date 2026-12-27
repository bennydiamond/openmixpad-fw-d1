#!/usr/bin/env bash
# Static checks, in the build container.
#
#   scripts/lint.sh          report problems (exit 1 if there are any)
#   scripts/lint.sh --fix    first format the Go code with gofmt
#
#   Go     gofmt + go vet
#   Dart   flutter analyze (formatting is not enforced for Dart)
#   Shell  shellcheck: our scripts at warning level; the device boot scripts (services/) only for
#          real errors, because they run under BusyBox ash, where several POSIX-sh warnings are wrong
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

case "${1:-}" in
	-h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	--fix|"") ;;
	*) die "unknown option: $1 (see --help)" ;;
esac
prepare
rc=0
in_container lint "$@" || rc=1
exit "$rc"
