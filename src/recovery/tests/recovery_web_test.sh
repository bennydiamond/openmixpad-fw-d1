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
# Settings to back up, and the board's serial (a backup says which device it comes from).
echo 'storagemedia=nand androidboot.serialno=c3d9b8674f4b94f6 rootwait' > "$root/proc/cmdline"
mkdir -p "$root/userdata/cfg" "$root/userdata/lib/bluetooth"
echo '{"pages":"original"}' > "$root/userdata/cfg/ui.json"
echo 'network={ssid="home"}' > "$root/userdata/cfg/wpa_supplicant.conf"
echo '{"device_name":"Cuisine"}' > "$root/userdata/cfg/system.json"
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

status=$(get "$base/api/update/status")
check "the status says whether an updater runs" 'echo "$status" | grep -q "\"updater_alive\": false," && echo "$status" | grep -q "\"updater_activity\": 0,"'

# A process named mixpad_updater is reported as the updater, and its work as activity.
cp "$(command -v sleep)" "$root/mixpad_updater"
"$root/mixpad_updater" 30 &
fake=$!
sleep 0.3
status=$(get "$base/api/update/status")
check "a running updater is reported alive" 'echo "$status" | grep -q "\"updater_alive\": true,"'
kill "$fake" 2>/dev/null
wait "$fake" 2>/dev/null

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

# ---- Settings backup and restore (docs/architecture/settings_backup_and_restore.md) ----
rm -f "$root/orb_data/.factory_reset"
json() { curl -s -X POST -H "Content-Type: application/json" -d "$2" "$base$1"; }

items=$(get "$base/api/backup/items")
check "the backup items" 'echo "$items" | grep -q "{\"id\":\"ui\",\"files\":1," && echo "$items" | grep -q "{\"id\":\"mqtt\",\"files\":0,"'
check "a backup needs JSON" '[ "$(code -X POST -d "{\"items\":[\"ui\"]}" "$base/api/backup")" = 415 ]'
check "a backup needs items" '[ "$(code -X POST -H "Content-Type: application/json" -d "{\"items\":[]}" "$base/api/backup")" = 400 ]'
made=$(json /api/backup '{"items":["ui","wifi","system"]}')
dl=$(echo "$made" | sed -n 's/.*"download":"\([^"]*\)".*/\1/p')
check "a backup is made" 'echo "$dl" | grep -q "^/api/backup/mixpad-backup-Cuisine-"'
headers=$(curl -s -D - -o "$root/backup.tar.gz" "$base$dl")
check "and downloads as an attachment" 'echo "$headers" | grep -qi "content-disposition: attachment; filename=\"mixpad-backup-Cuisine-"'
check "gzip'd" '[ "$(head -c 2 "$root/backup.tar.gz" | od -An -tx1 | tr -d " ")" = 1f8b ]'
check "once" '[ "$(code "$base$dl")" = 404 ] && [ ! -e "$root/tmp/mixpad-backup/backup.tar.gz" ]'

echo '{"pages":"changed"}' > "$root/userdata/cfg/ui.json"
echo 'network={ssid="other"}' > "$root/userdata/cfg/wpa_supplicant.conf"
check "a restore needs an upload first" \
    '[ "$(code -X POST -H "Content-Type: application/json" -d "{\"items\":[\"ui\"]}" "$base/api/restore")" = 409 ]'
check "garbage is not a backup" '[ "$(code -X POST --data-binary "not a backup" "$base/api/restore/inspect")" = 400 ]'
seen=$(curl -s -X POST -H "Content-Type: application/gzip" --data-binary @"$root/backup.tar.gz" "$base/api/restore/inspect")
check "inspect: from this device" 'echo "$seen" | grep -q "\"same_device\":true" && echo "$seen" | grep -q "\"device_name\":\"Cuisine\""'
check "inspect: its items" 'echo "$seen" | grep -q "{\"id\":\"ui\",\"known\":true" && ! echo "$seen" | grep -q "\"id\":\"mqtt\""'
check "a restore needs JSON" '[ "$(code -X POST -d "{\"items\":[\"ui\"]}" "$base/api/restore")" = 415 ]'
check "a restore of ui" '[ "$(code -X POST -H "Content-Type: application/json" -d "{\"items\":[\"ui\"]}" "$base/api/restore")" = 202 ]'
check "staged for the next boot" \
    'grep -q "^items=ui$" "$root/orb_data/.restore" && grep -q "^source=recovery$" "$root/orb_data/.restore" &&
     [ -f "$root/userdata/.restore/backup.tar.gz" ] && [ ! -e "$root/tmp/mixpad-restore/upload.tar.gz" ]'
"$bin/mixpad_updater" restore --run --root "$root" >/dev/null 2>&1
check "applied at boot: ui back, Wi-Fi not chosen" \
    'grep -q original "$root/userdata/cfg/ui.json" && grep -q other "$root/userdata/cfg/wpa_supplicant.conf"'

# A backup from another unit: the page is told, to untick the identity items.
echo 'androidboot.serialno=ffff000011112222' > "$root/proc/cmdline"
seen=$(curl -s -X POST -H "Content-Type: application/gzip" --data-binary @"$root/backup.tar.gz" "$base/api/restore/inspect")
check "inspect: from another device" 'echo "$seen" | grep -q "\"same_device\":false"'
check "erase first, all items" \
    '[ "$(code -X POST -H "Content-Type: application/json" -d "{\"items\":[\"ui\",\"wifi\",\"system\"],\"reset_first\":true}" "$base/api/restore")" = 202 ]'
check "the factory reset is requested too" 'grep -q "^source=recovery$" "$root/orb_data/.factory_reset"'

page=$(get "$base/")
check "the page has the new cards" \
    'echo "$page" | grep -q "Crash reports" && echo "$page" | grep -q "Try a normal start" && echo "$page" | grep -q "Erase this MixPad?" &&
     echo "$page" | grep -q "Backup and restore"'

echo "recovery web: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
