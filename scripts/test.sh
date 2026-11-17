#!/usr/bin/env bash
# Runs the unit tests in the build container (and, for `ha`, in the Home Assistant container).
#
#   scripts/test.sh            all suites
#   scripts/test.sh go         Go unit tests (src/go/mixpad)
#   scripts/test.sh dart       Flutter widget tests (src/ui/mixpad_flutter_gui/test)
#   scripts/test.sh shell      syntax check of the shell scripts
#   scripts/test.sh ha         Home Assistant integration tests (the integrations/home_assistant submodule)
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

case "${1:-all}" in
	-h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	all|go|dart|shell|ha) ;;
	*) die "unknown test suite: $1 (go|dart|shell|ha|all)" ;;
esac
what="${1:-all}" rc=0
prepare
if [ "$what" != ha ]; then in_container test "$what" || rc=1; fi
if [ "$what" = all ] || [ "$what" = ha ]; then
	need_ha_integration
	ensure_image ha
	echo "== Home Assistant integration tests =="
	run_in ha sh -c "cd $HA_INTEGRATION && pytest -q" || rc=1
fi
exit "$rc"
