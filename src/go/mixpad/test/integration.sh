#!/bin/sh
# End-to-end test on a private session bus: fake chip dimmerd + coordinator + buttond fed by
# a FIFO of synthetic evdev records. Verifies button actions route through the coordinator.
# Usage: dbus-run-session -- sh src/go/mixpad/test/integration.sh   (from repo root)
set -e
export GOFLAGS=-mod=mod GOPROXY=off GOSUMDB=off
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT
go build -o "$T/dimmerd" ./cmd/mixpad_dimmerd
go build -o "$T/coordinator" ./cmd/mixpad_dimmer_coordinator
go build -o "$T/buttond" ./cmd/mixpad_buttond
mkfifo "$T/ev"

"$T/dimmerd" -fake -bus session -stderr -conf "$T/d.conf" -marker "$T/m" -lock "$T/dl" 2>"$T/d.log" &
"$T/coordinator" -bus session -stderr -conf "$T/c.conf" -lock "$T/cl" 2>"$T/c.log" &
"$T/buttond" -bus session -stderr -key "$T/ev" -conf "$T/b.conf" -lock "$T/bl" 2>"$T/b.log" &
exec 3>"$T/ev"   # keep FIFO open
sleep 1

D="gdbus call --session --dest org.mixpad.DimmerCoordinator --object-path /org/mixpad/DimmerCoordinator"
prop() { $D --method org.freedesktop.DBus.Properties.Get org.mixpad.DimmerCoordinator "$1"; }
key() { python3 - "$1" >&3 <<'EOF'
import struct,sys,time
sys.stdout.buffer.write(struct.pack('<qqHHi',0,0,1,60,int(sys.argv[1])))
EOF
}
click() { key 1; sleep 0.05; key 0; sleep 0.5; }
fail() { echo "FAIL: $*"; echo "--- dimmerd"; cat "$T/d.log"; echo "--- coordinator"; cat "$T/c.log"; echo "--- buttond"; cat "$T/b.log"; exit 1; }
expect() { echo "$2" | grep -q "$3" || fail "$1: got '$2' want /$3/"; echo "ok  $1"; }

$D --method org.mixpad.DimmerCoordinator.Configure "{'Mode': <'dimmer'>, 'FadeMs': <uint32 0>, 'Brightness': <uint32 50>}" >/dev/null
expect "initially off" "$(prop State)" "false"
expect "dimmer telemetry mirrored" "$(prop VoltageRms)" "uint32 120"

click;               expect "single click -> on"  "$(prop State)" "true"
click;               expect "single click -> off" "$(prop State)" "false"
click; key 1; sleep 0.05; key 0; sleep 0.05; key 1; sleep 0.05; key 0; sleep 0.6
expect "double click -> 100%" "$(prop Brightness)" "uint32 100"

# hold from 100% must go DOWN
key 1; sleep 1.0; key 0; sleep 0.3
B=$(prop Brightness | sed 's/.*uint32 \([0-9]*\).*/\1/')
[ "$B" -lt 100 ] || fail "hold at 100% should dim down, brightness=$B"
echo "ok  hold at 100% dims down (now $B%)"

# Disabling coordinator button handling makes the button inert for the light.
$D --method org.mixpad.DimmerCoordinator.Configure "{'ListenButton': <false>}" >/dev/null
BEFORE=$(prop State); click
[ "$(prop State)" = "$BEFORE" ] || fail "ListenButton=false must ignore the button"
echo "ok  ListenButton=false -> light ignores button"

# buttond still publishes regardless of coordinator policy
gdbus call --session --dest org.mixpad.Button --object-path /org/mixpad/Button \
  --method org.freedesktop.DBus.Properties.Get org.mixpad.Button LastGesture | grep -q single_click \
  || fail "buttond must still report gestures"
echo "ok  buttond still publishes events"
echo "ALL INTEGRATION CHECKS PASSED"
