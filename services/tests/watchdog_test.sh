#!/bin/sh
# Tests of the hardware watchdog functions of services/S50dropbear, on ordinary files instead of the devices.
# Run by scripts/test.sh shell; needs nothing but a POSIX shell.

here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
trap 'rm -rf "${T:?}"' EXIT
checks=0 failed=0

check() { # description, expected, actual
    checks=$((checks + 1))
    [ "$2" = "$3" ] && return
    failed=$((failed + 1))
    echo "FAIL: $1: expected '$2', got '$3'"
}
content() { tr '\n' ' ' < "$1"; }

HW_WATCHDOG=$T/orb-watchdog
STD_WATCHDOG=$T/watchdog
sed -n '/^wdt_arm()/,/^start_early_remote_access()/p' "$here/../S50dropbear" | sed '$d' > "$T/functions"
# shellcheck disable=SC1090,SC1091
. "$T/functions"

wdt_arm
check "no device: not armed" 1 $?
wdt_kick
wdt_disarm
check "no device: nothing is created" "functions" "$(ls "$T")"

: > "$STD_WATCHDOG"
wdt_arm
check "standard device: armed" 0 $?
wdt_kick
wdt_kick
check "standard device: fed through one open file" "k k " "$(content "$STD_WATCHDOG")"
wdt_disarm
check "standard device: magic close" "V" "$(content "$STD_WATCHDOG")"
( : >&9 ) 2>/dev/null
check "standard device: descriptor closed" 1 "$(( $? != 0 ))"

: > "$HW_WATCHDOG"
wdt_arm
check "stock device: start" "start " "$(content "$HW_WATCHDOG")"
wdt_kick
check "stock device: kick" "kick " "$(content "$HW_WATCHDOG")"
wdt_disarm
check "stock device: stop" "stop " "$(content "$HW_WATCHDOG")"
check "stock device: the standard one is left alone" "V" "$(content "$STD_WATCHDOG")"

echo "hardware watchdog: $checks checks, $failed failed"
[ "$failed" -eq 0 ]
