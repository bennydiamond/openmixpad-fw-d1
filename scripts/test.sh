#!/usr/bin/env bash
# Runs the unit tests in the build container (and, for `ha`, in the Home Assistant container).
#
#   scripts/test.sh            all suites
#   scripts/test.sh go         Go unit tests (src/go/mixpad, and the src/go/btproxy fork)
#   scripts/test.sh dart       Flutter widget tests (src/ui/mixpad_flutter_gui/test); `dart test/x_test.dart` runs one file
#   scripts/test.sh shell      syntax check of the shell scripts
#   scripts/test.sh c          tests of the C recovery suite (src/recovery/tests), built for the container
#   scripts/test.sh ha         Home Assistant integration tests (the integrations/home_assistant submodule), and the
#                              check that src/i18n/ha_words.en.json is Home Assistant's English (scripts/i18n.sh)
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

case "${1:-all}" in
	-h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	all|go|dart|shell|c|ha) ;;
	*) die "unknown test suite: $1 (go|dart|shell|c|ha|all)" ;;
esac
what="${1:-all}" rc=0
[ $# -eq 0 ] || shift
prepare
if [ "$what" != ha ]; then in_container test "$what" "$@" || rc=1; fi
if [ "$what" = all ] || [ "$what" = ha ]; then
	need_ha_integration
	ensure_image ha
	echo "== Home Assistant integration tests =="
	run_in ha sh -c "cd $HA_INTEGRATION && pytest -q" || rc=1
	echo "== Home Assistant's English words (the device's copy) =="
	"$(dirname "$0")/i18n.sh" check || rc=1
fi
exit "$rc"
