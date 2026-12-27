#!/bin/sh
# Tests of the service supervisor in proc_limits.sh. Run by `scripts/test.sh shell`.
set -u

here=$(cd "$(dirname "$0")" && pwd)
limits=$here/../proc_limits.sh
svc=sup_test_$$
tmp=$(mktemp -d)
trap 'sh "$limits" stop "$svc" >/dev/null 2>&1; rm -rf "$tmp"' EXIT
fails=0
checks=0

check() {
    checks=$((checks + 1))
    if ! eval "$2"; then
        fails=$((fails + 1))
        echo "FAIL: $1 ($2)"
    fi
}

supervisors() { pgrep -f "^(/bin/)?sh [^ ]*proc_limits\.sh supervise $svc( |\$)" | wc -l; }
children() { pgrep -f "^(/bin/)?sh $tmp/$svc\$" | wc -l; }
start() { sh "$limits" supervise "$svc" "$tmp/$svc" >/dev/null 2>&1 & }

printf '#!/bin/sh\nwhile :; do sleep 0.1; done\n' > "$tmp/$svc"
chmod +x "$tmp/$svc"

# As user_services.sh does each time the hotspot closes: stop, and start again at once.
for _ in 1 2 3; do
    sh "$limits" stop "$svc"
    start
    sleep 1.5
done
check "restarted three times: one supervisor" '[ "$(supervisors)" -eq 1 ]'
check "and one service" '[ "$(children)" -eq 1 ]'

# Copies left by an earlier version, which no pid file knows.
start
start
sleep 0.5
sh "$limits" stop "$svc"
check "stop leaves no supervisor, whatever the pid file says" '[ "$(supervisors)" -eq 0 ]'
check "nor service" '[ "$(children)" -eq 0 ]'

# A deployment runs in a shell whose command line holds the same words.
sh -c "sleep 5; : /oem/proc_limits.sh supervise $svc /x" &
bystander=$!
sh "$limits" stop "$svc"
check "a shell that only mentions the supervisor is left alone" 'kill -0 "$bystander" 2>/dev/null'
kill "$bystander" 2>/dev/null

echo "service supervisor: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
