#!/usr/bin/env bash
# Prints the update packages a release should publish: "full ui" when everything that changed since
# the previous release is in the "ui" package (the Flutter UI and mixpad_webd), else "full".
# Anything not known to be harmless counts as needing "full".
#
#   deploy/release-profiles.sh [PREVIOUS_REF]    without a previous release: "full"
set -euo pipefail

prev="${1:-}"
[ -n "$prev" ] || { echo full; exit 0; }

# The part of deploy/package.json that only the full package installs.
full_only() { git show "$1:deploy/package.json" | jq -S '[.files[] | select(.profiles | index("ui") | not)]'; }

ui=0
# Assigned first, so that a failing git stops the script instead of looking like "nothing changed".
changed="$(git diff --no-renames --name-only "$prev" HEAD)"
while IFS= read -r path; do
	case "$path" in
		src/ui/mixpad_flutter_gui/* | src/go/mixpad/cmd/mixpad_webd/* | src/go/mixpad/internal/webd/*) ui=1 ;;
		deploy/package.json)
			before="$(full_only "$prev")"
			after="$(full_only HEAD)"
			[ "$before" = "$after" ] || { echo full; exit 0; } ;;
		# Not installed on the device.
		'' | *.md | docs/* | tests/* | tools/* | skills/* | scripts/* | .github/* | integrations/*) ;;
		*) echo full; exit 0 ;;
	esac
done <<<"$changed"

if [ "$ui" = 1 ]; then echo full ui; else echo full; fi
