#!/bin/sh
# End-to-end tests of the recovery page's boot guard endpoints: the real mixpad_recovery_web and
# mixpad_updater, built natively, on a fixture root, driven with curl.
# Usage: recovery_web_test.sh DIR   (DIR holds both binaries; scripts/test.sh c builds them)
# Variables set here are read inside the checks' eval.
# shellcheck disable=SC2034
set -u

bin=$1
root=$(mktemp -d)
port=$((18000 + $$ % 1000))
base="http://127.0.0.1:$port"
fails=0
checks=0
server=

cleanup() {
    [ -n "$server" ] && kill "$server" 2>/dev/null
    rm -rf "$root"
}
trap cleanup EXIT

check() {
    checks=$((checks + 1))
    if ! eval "$2"; then
        fails=$((fails + 1))
        echo "FAIL: $1 ($2)"
    fi
}

# A device whose previous boot panicked: the guard saves a report and counts one failed boot.
mkdir -p "$root/orb_data" "$root/tmp" "$root/proc/sys/kernel" "$root/sys/class/rtc/rtc0" "$root/sys/fs/pstore" \
    "$root/userdata"
echo "12.0 40.0" > "$root/proc/uptime"
echo 1796061999 > "$root/sys/class/rtc/rtc0/since_epoch"
echo 4.4.194 > "$root/proc/sys/kernel/osrelease"
printf 'Panic#1 Part1\n<4>[   21.688622] CPU: 0 PID: 2352 Comm: ffmpeg\n<0>[   21.832000] Kernel panic - not syncing: Fatal exception\n' \
    > "$root/sys/fs/pstore/dmesg-ramoops-0"
echo '{"version": "2026.11.30"}' > "$root/userdata/update-manifest.json"
echo 'Boot loop: the last 5 starts did not reach a healthy state.' > "$root/orb_data/last_update_error.log"
"$bin/mixpad_updater" boot begin --root "$root" >/dev/null 2>&1

"$bin/mixpad_recovery_web" --root "$root" --no-services --port "$port" --http-port 0 \
    --status-file "$root/tmp/status.json" >/dev/null 2>&1 &
server=$!
n=0
while [ "$n" -lt 50 ] && ! curl -s -o /dev/null "$base/api/update/status"; do
    sleep 0.1
    n=$((n + 1))
done

get() { curl -s "$@"; }
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

list=$(get "$base/api/crash-reports")
check "the list carries the streak" 'echo "$list" | grep -q "\"streak\":{\"failed\":1,"'
id=$(echo "$list" | sed -n 's/.*"reports":\[{"id":"\([^"]*\)".*/\1/p')
check "the list carries the report" '[ -n "$id" ]'

check "a report downloads" '[ "$(code "$base/api/crash-reports/$id")" = 200 ]'
headers=$(curl -s -D - -o "$root/report.gz" "$base/api/crash-reports/$id")
check "as an attachment" 'echo "$headers" | grep -qi "content-disposition: attachment; filename=\"mixpad-crash-$id.txt.gz\""'
check "gzip'd" '[ "$(head -c 2 "$root/report.gz" | od -An -tx1 | tr -d " ")" = 1f8b ]'
check "an unknown report is 404" '[ "$(code "$base/api/crash-reports/0099-nodate")" = 404 ]'
check "a path is not an id" '[ "$(code --path-as-is "$base/api/crash-reports/..%2Fboot_guard")" = 400 ]'

diag=$(get "$base/api/diagnostics")
check "diagnostics: versions" 'echo "$diag" | grep -q "^Installed release: 2026.11.30$"'
check "diagnostics: the guard" 'echo "$diag" | grep -q "^Failed boots in a row: 1"'
check "diagnostics: the last reason" 'echo "$diag" | grep -q "^Boot loop: the last 5 starts"'
check "diagnostics: the newest report, uncompressed" 'echo "$diag" | grep -q "Kernel panic - not syncing"'

check "retry needs JSON" '[ "$(code -X POST "$base/api/boot/retry")" = 415 ]'
check "retry" '[ "$(code -X POST -H "Content-Type: application/json" -d "{}" "$base/api/boot/retry")" = 200 ]'
check "retry sets the count to 4" 'grep -q "^failed=4$" "$root/orb_data/boot_guard"'

check "reset needs JSON" \
    '[ "$(code -X POST -H "Content-Type: text/plain" -d "{\"keep_wifi\":true}" "$base/api/system/factory-reset")" = 415 ]'
check "no marker from a refused request" '[ ! -f "$root/orb_data/.factory_reset" ]'
check "reset keeping Wi-Fi" \
    '[ "$(code -X POST -H "Content-Type: application/json" -d "{\"keep_wifi\": true}" "$base/api/system/factory-reset")" = 202 ]'
check "marker from the recovery page" \
    'grep -q "^keep_wifi=1$" "$root/orb_data/.factory_reset" && grep -q "^source=recovery$" "$root/orb_data/.factory_reset"'
rm -f "$root/orb_data/.factory_reset"
check "reset erasing Wi-Fi" \
    '[ "$(code -X POST -H "Content-Type: application/json" -d "{\"keep_wifi\":false}" "$base/api/system/factory-reset")" = 202 ]'
check "marker without Wi-Fi" 'grep -q "^keep_wifi=0$" "$root/orb_data/.factory_reset"'

check "delete one" '[ "$(code -X DELETE "$base/api/crash-reports/$id")" = 200 ]'
check "gone from the list" '! get "$base/api/crash-reports" | grep -q "$id"'
check "deleting it again is 404" '[ "$(code -X DELETE "$base/api/crash-reports/$id")" = 404 ]'
check "delete all" '[ "$(code -X DELETE "$base/api/crash-reports")" = 200 ]'
check "the streak is kept" 'grep -q "^failed=4$" "$root/orb_data/boot_guard"'

page=$(get "$base/")
check "the page has the new cards" \
    'echo "$page" | grep -q "Crash reports" && echo "$page" | grep -q "Try a normal start" && echo "$page" | grep -q "Erase this MixPad?"'

echo "recovery web: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
