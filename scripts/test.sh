#!/usr/bin/env bash
# Runs the unit tests in the build container.
#
#   scripts/test.sh            all suites
#   scripts/test.sh go         Go unit tests (src/go/mixpad, and the src/go/btproxy fork)
#   scripts/test.sh dart       Flutter widget tests (src/ui/mixpad_flutter_gui/test); `dart test/x_test.dart` runs one file
#   scripts/test.sh shell      syntax check of the shell scripts
#   scripts/test.sh c          tests of the C recovery suite (src/recovery/tests), built for the container
#   scripts/test.sh i18n       the check that src/i18n/ha_words.en.json is Home Assistant's English (scripts/i18n.sh),
#                              in the Home Assistant container
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

case "${1:-all}" in
	-h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	all|go|dart|shell|c|i18n) ;;
	*) die "unknown test suite: $1 (go|dart|shell|c|i18n|all)" ;;
esac
what="${1:-all}" rc=0
[ $# -eq 0 ] || shift
prepare
if [ "$what" != i18n ]; then in_container test "$what" "$@" || rc=1; fi
if [ "$what" = all ] || [ "$what" = i18n ]; then
	echo "== Home Assistant's English words (the device's copy) =="
	"$(dirname "$0")/i18n.sh" check || rc=1
fi
exit "$rc"
