#!/usr/bin/env bash
# The device's permanent copy of Home Assistant's English words (src/i18n/ha_words.en.json).
#
#   scripts/i18n.sh sync     rewrite the copy from the English translations of the pinned Home Assistant image
#   scripts/i18n.sh check    fail when the copy differs from the pinned image (scripts/test.sh runs this)
#   scripts/i18n.sh fit [LANG]
#                            which of Home Assistant's words in LANG (default fr) a card clips or scrolls where the English
#                            word fits, drawn with the device's own font; report in build/i18n_fit/report.html
#
# The copy is generated, never typed: see docs/architecture/localisation_design.md (layer 0).
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

COPY="$MIXPAD_ROOT/src/i18n/ha_words.en.json"

case "${1:-}" in
	-h|--help|"") sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	sync|check|fit) ;;
	*) die "unknown command: $1 (sync|check|fit)" ;;
esac
what="$1"
prepare
ensure_image ha
if [ "$what" = fit ]; then
	lang="${2:-fr}"
	font="$MIXPAD_ROOT/mixpad_d1_backup/rootfs_tree/rom/usr/share/fonts/PingFang-Regular.ttf"
	[ -f "$font" ] || die "the device's font is not at $font (the local copy of the device's system is needed to measure widths)"
	out="$MIXPAD_ROOT/build/i18n_fit"
	cfg="$MIXPAD_ROOT/src/ui/mixpad_flutter_gui/test/l10n_fit_config.json"
	rm -rf "$out"; mkdir -p "$out"
	run_in ha python3 tools/i18n/ha_words.py en >"$out/words.en.json"
	run_in ha python3 tools/i18n/ha_words.py "$lang" >"$out/words.$lang.json"
	icons="$MIXPAD_ROOT/tools/flutter-elinux/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf"
	python3 -I - "$cfg" "$font" "$out" "$lang" "$icons" <<'PY'
import json, sys
cfg, font, out, lang, icons = sys.argv[1:6]
json.dump({"font": font, "out": out, "icons": icons,
           "en": json.load(open(f"{out}/words.en.json")),
           "fr": json.load(open(f"{out}/words.{lang}.json"))}, open(cfg, "w"), ensure_ascii=False)
PY
	trap 'rm -f "$cfg"' EXIT
	"$(dirname "$0")/test.sh" dart test/l10n_fit_report_test.dart
	python3 -I "$MIXPAD_ROOT/tools/i18n/fit_report.py" "$out" "$lang"
	echo "report: $out/report.html"
	exit 0
fi
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
run_in ha python3 tools/i18n/ha_words.py >"$tmp"
[ -s "$tmp" ] || die "no words were read from the Home Assistant image"
case "$what" in
	sync)
		mkdir -p "$(dirname "$COPY")"
		cp "$tmp" "$COPY"
		echo "wrote $COPY ($(grep -c '": "' "$COPY") words)"
		;;
	check)
		if ! diff -u "$COPY" "$tmp" >&2; then
			die "src/i18n/ha_words.en.json differs from the pinned Home Assistant image: run scripts/i18n.sh sync and review the change"
		fi
		echo "the copy of Home Assistant's English words is current ($(grep -c '": "' "$COPY") words)"
		;;
esac
