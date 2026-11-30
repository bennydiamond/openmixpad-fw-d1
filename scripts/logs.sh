#!/usr/bin/env bash
# Shows a device's logs over ssh. The device keeps them itself (BusyBox syslog in RAM, plus a few
# files in /tmp), so nothing else is needed: no log server, no collector. They are lost at reboot.
#
#   scripts/logs.sh [options] [SOURCE | PROGRAM]
#
#   SOURCE   system    syslog: every daemon, plus the kernel (/var/log/messages). The default.
#            gui       the Flutter UI (syslog lines tagged mixpad_gui)
#            recovery  the recovery web server and LCD (/tmp/mixpad_recovery_*.log)
#            updater   the updater (/tmp/mixpad_updater.log) and the last update error
#            crash     the newest crash report (a kernel panic or a watchdog reset), whole unless -n is given;
#                      kept in /orb_data/crash, so it survives reboots. The web console lists the others
#   PROGRAM  only the system log lines of that program, e.g. mixpad_webd or dropbear
#
#   -n LINES        how many lines to show (default 100)
#   -f              keep following new lines (Ctrl-C to stop)
#   -g TEXT         only lines containing TEXT
#   --device USER@HOST, --identity FILE    as for scripts/status.sh
#
# The logs go to stdout and everything else to stderr, so `scripts/logs.sh -n 2000 > device.log`
# saves them for a bug report.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

lines=100 lines_given=0 follow=0 grep_text="" source=""
while [ $# -gt 0 ]; do
	if device_option "$@"; then shift "$DEVICE_OPT_SHIFT"; continue; fi
	case "$1" in
		-n) lines="${2:?-n needs a number}"; lines_given=1; shift ;;
		-f) follow=1 ;;
		-g) grep_text="${2:?-g needs a text}"; shift ;;
		-h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		-*) die "unknown option: $1 (see --help)" ;;
		*) [ -z "$source" ] || die "one source or program at a time"; source="$1" ;;
	esac
	shift
done
case "$lines" in ''|*[!0-9]*) die "-n needs a number" ;; esac
source="${source:-system}"

# A string as one shell word, for the remote shell.
quote() { printf "'%s'" "$(printf %s "$1" | sed "s/'/'\\\\''/g")"; }

# The newest crash report, from the boot guard of the recovery suite
# (docs/architecture/boot_loop_recovery_and_factory_reset.md).
if [ "$source" = crash ]; then
	[ "$follow" = 0 ] || die "-f does not apply to a crash report"
	filter=cat limit=cat
	[ -n "$grep_text" ] &&
		filter="while IFS= read -r l; do case \"\$l\" in *$(quote "$grep_text")*) printf '%s\\n' \"\$l\" ;; esac; done"
	[ "$lines_given" = 1 ] && limit="tail -n $lines"
	cmd="r=/orb_data/recovery/mixpad_updater
if [ -x \"\$r\" ] && list=\$(\"\$r\" crash list 2>/dev/null); then :; else
	echo 'this device has no boot guard: its recovery suite predates it' >&2; exit 0; fi
id=\$(printf '%s\\n' \"\$list\" | head -n 1 | cut -f 1)
[ -n \"\$id\" ] || { echo 'no crash report on this device' >&2; exit 0; }
echo \"crash report \$id, the newest of \$(printf '%s\\n' \"\$list\" | grep -c .)\" >&2
gzip -dc \"/orb_data/crash/\$id.txt.gz\" | $filter | $limit"
	prepare
	require_device
	info "newest crash report of $MIXPAD_DEVICE" >&2
	device_ssh "$cmd" || die "could not read the crash report from $MIXPAD_DEVICE (is it reachable?)"
	exit 0
fi

files="" program=""
case "$source" in
	system) files=/var/log/messages ;;
	gui) files=/var/log/messages; program=mixpad_gui ;;
	recovery) files="/tmp/mixpad_recovery_web.log /tmp/mixpad_recovery_lcd.log" ;;
	updater) files="/tmp/mixpad_updater.log /orb_data/last_update_error.log" ;;
	*[!A-Za-z0-9_.-]*) die "not a source or program name: $source" ;;
	*) files=/var/log/messages; program="$source" ;;
esac

# What the device runs. $@ becomes the log files that exist (some only appear after something went
# wrong). The filters are plain substrings, not patterns, and apply before the line count.
test_expr=""
if [ -n "$program" ]; then
	# syslog lines read "<time> <host> <facility.level> <program>[pid]: <message>"
	test_expr="case \"\$l\" in *\" ${program}[\"*|*\" $program:\"*) ;; *) continue ;; esac;"
fi
[ -n "$grep_text" ] && test_expr="$test_expr case \"\$l\" in *$(quote "$grep_text")*) ;; *) continue ;; esac;"

cmd="set --; for f in $files; do [ -e \"\$f\" ] && set -- \"\$@\" \"\$f\"; done
[ \$# -gt 0 ] || { echo 'no log yet: $files' >&2; exit 0; };"
loop="while IFS= read -r l; do $test_expr printf '%s\\n' \"\$l\"; done"
if [ -z "$test_expr" ]; then
	if [ "$follow" = 1 ]; then cmd="$cmd tail -n $lines -f \"\$@\""; else cmd="$cmd tail -n $lines \"\$@\""; fi
else
	# The last matching lines first, then (with -f) whatever arrives afterwards. A shell loop
	# instead of grep: it passes each line on as soon as it arrives.
	cmd="$cmd cat \"\$@\" | $loop | tail -n $lines"
	[ "$follow" = 1 ] && cmd="$cmd; tail -n 0 -f \"\$@\" | $loop"
fi

prepare
require_device
info "$source logs of $MIXPAD_DEVICE" >&2
device_ssh "$cmd" || die "could not read the logs from $MIXPAD_DEVICE (is it reachable?)"
