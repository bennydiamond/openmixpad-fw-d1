#!/usr/bin/env bash
# Static checks, in the build container.
#
#   scripts/lint.sh          report problems (exit 1 if there are any)
#   scripts/lint.sh --fix    first format the Go code with gofmt and the Python code with ruff
#
#   Go     gofmt + go vet
#   Dart   flutter analyze (formatting is not enforced for Dart)
#   Python ruff check + ruff format --check, for the Home Assistant integration (the integrations/home_assistant
#          submodule) and tests/ha_live (in its own container)
#   Shell  shellcheck: our scripts at warning level; the device boot scripts (services/) only for
#          real errors, because they run under BusyBox ash, where several POSIX-sh warnings are wrong
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

case "${1:-}" in
	-h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	--fix|"") ;;
	*) die "unknown option: $1 (see --help)" ;;
esac
prepare
rc=0
in_container lint "$@" || rc=1
need_ha_integration
ensure_image ha
# Twice: tests/ha_live with this repository's ruff.toml, then the submodule with its own.
echo "== Python: ruff =="
if [ "${1:-}" = --fix ]; then ruff='ruff check --fix . && ruff format .'
else ruff='ruff check . && ruff format --check .'; fi
run_in ha sh -c "$ruff && cd $HA_INTEGRATION && $ruff" || rc=1
exit "$rc"
