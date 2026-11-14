#!/usr/bin/env bash
# Runs the unit tests in the build container.
#
#   scripts/test.sh            all suites
#   scripts/test.sh go         Go unit tests (src/go/mixpad)
#   scripts/test.sh dart       Flutter widget tests (src/ui/mixpad_flutter_gui/test)
#   scripts/test.sh shell      syntax check of the shell scripts
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

case "${1:-all}" in
	-h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
esac
prepare
in_container test "$@"
