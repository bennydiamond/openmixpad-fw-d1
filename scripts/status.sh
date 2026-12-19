#!/usr/bin/env bash
# Shows the state of a device: what is installed, whether the files are intact, whether the
# services are up, and whether an update was interrupted. Read-only; needs only ssh access.
#
#   scripts/status.sh
#   --device USER@HOST    the device (default: MIXPAD_DEVICE in scripts/local.env)
#   --identity FILE       the ssh key (default: SSH_IDENTITY_FILE in scripts/local.env)
#
# Exit status: 0 when nothing is wrong, 1 when something is (a service is down, the device is in
# Recovery Mode, an update was interrupted, the web console is not healthy, recent starts failed). Files that differ from
# the installed update are reported but are not a problem by themselves: a dev deploy
# (scripts/deploy.sh without a package) changes files on purpose.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

while [ $# -gt 0 ]; do
	if device_option "$@"; then shift "$DEVICE_OPT_SHIFT"; continue; fi
	case "$1" in
		-h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) die "unknown argument: $1 (see --help)" ;;
	esac
done
prepare
require_device

# Runs on the device (BusyBox sh). Lines starting with "!!" are problems.
remote_script='
rec=/orb_data/recovery
echo "Device"
echo "  uptime      $(uptime | sed "s/^ *//")"
echo "  kernel      $(uname -sr) ($(uname -m))"
echo "  release     $(tr "\n" " " < /oem/release_stamp 2>/dev/null || echo "unknown (no /oem/release_stamp)")"

names=$(ps | awk "NR>1{print \$4}")
running() { echo "$names" | grep -qx "$(printf %s "$1" | cut -c1-15)"; }
if running mixpad_recovery_web; then
	echo "!! the device is in RECOVERY MODE (mixpad_recovery_web is running)"
fi

echo
echo "Installed update ($(sed -n "s/^  \"type\": \"\(.*\)\",/\1/p" /userdata/update-manifest.json 2>/dev/null | head -n 1) package $(sed -n "s/^  \"version\": \"\(.*\)\",/\1/p" /userdata/update-manifest.json 2>/dev/null | head -n 1))"
if [ -r /userdata/update-manifest.json ]; then
	awk -F"\"" "/\"component\"/{c=\$4} /\"version\"/&&c{printf \"  %-28s %s\n\", c, \$4; c=\"\"}" /userdata/update-manifest.json
else
	echo "  no /userdata/update-manifest.json: no update package has been installed"
fi

echo
echo "Integrity of the installed files"
if out=$($rec/mixpad_updater verify-installed 2>&1); then
	echo "  every installed file matches the update that installed it"
else
	echo "  $out"
	echo "  (expected after a dev deploy; installing an update package makes the files match again)"
fi

echo
echo "Interrupted update"
if [ -e /orb_data/.update_in_progress ]; then
	echo "!! /orb_data/.update_in_progress exists: an update did not finish"
fi
if out=$($rec/mixpad_updater check-leftovers 2>&1); then
	echo "  none"
else
	echo "!! $out"
fi
[ -s /orb_data/last_update_error.log ] && echo "  last update error: $(head -n 1 /orb_data/last_update_error.log)"

echo
echo "Boot guard (failed starts and crash reports; scripts/logs.sh crash prints the newest report)"
if [ -x $rec/mixpad_updater ] && out=$($rec/mixpad_updater boot status 2>/dev/null); then
	printf "%s\n" "$out" | awk "/^Failed boots in a row: [1-9]/{print \"!! \" \$0; next} {print \"  \" \$0}"
else
	echo "  not installed: this recovery suite predates the boot guard"
fi

echo
echo "Services"
for n in dropbear syslogd mixpad_configd mixpad_dimmerd mixpad_dimmer_coordinator mixpad_buttond mixpad_energyd mixpad_btd mixpad_voiced mixpad_uid mixpad_gui mixpad_webd; do
	if running "$n"; then printf "  %-28s running\n" "$n"
	else printf "!! %-28s NOT RUNNING\n" "$n"; fi
done
code=$(/rom/usr/bin/curl -s -m 4 -o /dev/null -w "%{http_code}" http://127.0.0.1:8080/healthz 2>/dev/null)
if [ "$code" = 200 ]; then echo "  web console health           ok (HTTP 200)"
else echo "!! web console health           HTTP ${code:-no answer}"; fi

echo
echo "Storage"
df /oem /userdata /orb_data /tmp | awk "NR>1{printf \"  %-10s %5s%% used (%d MB free)\n\", \$6, \$5+0, \$4/1024}"
'

info "Status of $MIXPAD_DEVICE"
report="$(device_ssh "$remote_script")" \
	|| die "cannot reach $MIXPAD_DEVICE over ssh (is it on and on the network? check MIXPAD_DEVICE and the key in scripts/local.env)"
printf '%s\n' "$report"

echo
local_commit="$(in_container shell git rev-parse --short=12 HEAD 2>/dev/null | tr -d '\r' || true)"
[ -n "$local_commit" ] && echo "This checkout is at commit $local_commit."

problems="$(printf '%s\n' "$report" | grep -c '^!!' || true)"
if [ "$problems" -eq 0 ]; then
	info "OK: nothing wrong"
else
	info "$problems problem(s), marked !! above"
	exit 1
fi
