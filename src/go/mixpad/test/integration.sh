#!/bin/sh
# End-to-end test on a private session bus: fake chip dimmerd + coordinator + buttond fed by a
# FIFO of synthetic evdev records. Verifies the coordinator handles actions and mirrors dimmer state.
# Usage: dbus-run-session -- sh src/go/mixpad/test/integration.sh   (from repo root)
set -e
export GOFLAGS=-mod=mod GOPROXY=off GOSUMDB=off
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT
go build -o "$T/configd" ./cmd/mixpad_configd
go build -o "$T/dimmerd" ./cmd/mixpad_dimmerd
go build -o "$T/coordinator" ./cmd/mixpad_dimmer_coordinator
go build -o "$T/buttond" ./cmd/mixpad_buttond
go build -o "$T/webd" ./cmd/mixpad_webd
mkfifo "$T/ev"

fail() { echo "FAIL: $*"; echo "--- configd"; cat "$T/cfg.log"; echo "--- dimmerd"; cat "$T/d.log"; echo "--- coordinator"; cat "$T/c.log"; echo "--- buttond"; cat "$T/b.log"; exit 1; }
"$T/configd" -bus session -stderr -dir "$T/cfg" -lock "$T/cfgl" 2>"$T/cfg.log" &
"$T/coordinator" -bus session -stderr -lock "$T/cl" 2>"$T/c.log" &
attempt=0
ready=0
while [ "$attempt" -lt 25 ]; do
    if gdbus call --session --dest org.mixpad.DimmerCoordinator \
        --object-path /org/mixpad/DimmerCoordinator \
        --method org.freedesktop.DBus.Properties.GetAll \
        org.mixpad.DimmerCoordinator >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 0.2
    attempt=$((attempt + 1))
done
[ "$ready" -eq 1 ] || fail "coordinator failed to start before its sources"

"$T/dimmerd" -fake -bus session -stderr -marker "$T/m" -lock "$T/dl" 2>"$T/d.log" &
"$T/buttond" -bus session -stderr -key "$T/ev" -lock "$T/bl" 2>"$T/b.log" &
"$T/webd" -bus session -stderr -addr 127.0.0.1:18981 -port80=false 2>"$T/w.log" &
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
expect() { echo "$2" | grep -q "$3" || fail "$1: got '$2' want /$3/"; echo "ok  $1"; }

$D --method org.mixpad.DimmerCoordinator.Configure "{'Mode': <'dimmer'>, 'FadeMs': <uint32 0>, 'Brightness': <uint32 50>}" >/dev/null
expect "initially off" "$(prop State)" "false"
expect "dimmer connected" "$(prop DimmerAvailable)" "true"
expect "button connected" "$(prop ButtonAvailable)" "true"
if ERROR=$($D --method org.mixpad.DimmerCoordinator.SetBrightness 101 2>&1); then
    fail "coordinator accepted out-of-range brightness"
fi
echo "$ERROR" | grep -q "InvalidArgument" || fail "remote InvalidArgument was not preserved: $ERROR"
expect "invalid brightness leaves state unchanged" "$(prop Brightness)" "uint32 50"

click;               expect "single click -> on"  "$(prop State)" "true"
click;               expect "single click -> off" "$(prop State)" "false"
click; key 1; sleep 0.05; key 0; sleep 0.05; key 1; sleep 0.05; key 0; sleep 0.6
expect "double click -> 100%" "$(prop Brightness)" "uint32 100"

# hold from 100% must go DOWN
key 1; sleep 1.0; key 0; sleep 0.3
B=$(prop Brightness | sed 's/.*uint32 \([0-9]*\).*/\1/')
[ "$B" -lt 100 ] || fail "hold at 100% should dim down, brightness=$B"
echo "ok  hold at 100% dims down (now $B%)"

# Bug 1 check: holding while ramping UP through 90% must NOT reverse direction mid-hold; it must reach 100%
$D --method org.mixpad.DimmerCoordinator.SetBrightness 85 >/dev/null
# Next hold after dimming down will ramp up (85% -> 90% -> 95% -> 100%)
key 1; sleep 1.1; key 0; sleep 0.3
B=$(prop Brightness | sed 's/.*uint32 \([0-9]*\).*/\1/')
[ "$B" -eq 100 ] || fail "hold ramping up from 85% reversed mid-hold instead of reaching 100%: got $B%"
echo "ok  hold ramping up through 90% reaches 100% without mid-hold reversal"

# Bug 2 check: when light is OFF (even with stored Brightness=100%), holding must override to 1%, pause 500ms, then ramp UP
$D --method org.mixpad.DimmerCoordinator.TurnOff >/dev/null
expect "off with stored 100%" "$(prop State)" "false"
key 1; sleep 0.65; key 0; sleep 0.3
expect "hold from OFF turns light ON" "$(prop State)" "true"
expect "hold from OFF starts at 1% during 500ms energize pause" "$(prop Brightness)" "uint32 1"
echo "ok  hold from OFF with stored 100% overrides to 1% with 500ms energize pause"

# Bug 3 check: while button is held, external control commands are rejected (org.mixpad.Error.Busy) and not queued
key 1; sleep 0.5
if BUSY_ERR=$($D --method org.mixpad.DimmerCoordinator.TurnOff 2>&1); then
    key 0; sleep 0.3
    fail "TurnOff during active button hold should have been rejected"
fi
echo "$BUSY_ERR" | grep -q "org.mixpad.Error.Busy" || { key 0; fail "expected org.mixpad.Error.Busy during hold, got: $BUSY_ERR"; }
key 0; sleep 0.3
expect "light stays ON after release (rejected command was not queued)" "$(prop State)" "true"
echo "ok  external control rejected with Busy during button hold (not queued)"

# listeners decide: disabling dimmerd's button listener makes the button inert for the light
$D --method org.freedesktop.DBus.Properties.Set org.mixpad.DimmerCoordinator ListenButton "<false>" >/dev/null
BEFORE=$(prop State); click
[ "$(prop State)" = "$BEFORE" ] || fail "ListenButton=false must ignore the button"
echo "ok  ListenButton=false -> light ignores button"

# buttond still publishes regardless
gdbus call --session --dest org.mixpad.Button --object-path /org/mixpad/Button \
  --method org.freedesktop.DBus.Properties.Get org.mixpad.Button LastGesture | grep -q single_click \
  || fail "buttond must still report gestures"
echo "ok  buttond still publishes events"

# configd check: setting a parameter in org.mixpad.Config pushes live to stateless dimmerd and writes versioned JSON + .bak
gdbus call --session --dest org.mixpad.Config --object-path /org/mixpad/Config \
  --method org.mixpad.Config.Set dimmer "{'curve': 'linear'}" >/dev/null || fail "initial configd Set failed"
gdbus call --session --dest org.mixpad.Config --object-path /org/mixpad/Config \
  --method org.mixpad.Config.Set dimmer "{'curve': 'scurve', 'min_on': '15'}" >/dev/null || fail "configd Set failed"
sleep 0.3
expect "configd pushed curve=scurve to dimmerd" "$(prop Curve)" "'scurve'"
expect "configd pushed min_on=15 to dimmerd" "$(prop MinOnBrightness)" "uint32 15"
grep -q '"schema_version": 1' "$T/cfg/dimmer.json" || fail "dimmer.json missing schema version"
grep -q '"owner": "mixpad_configd"' "$T/cfg/dimmer.json" || fail "dimmer.json missing owner"
[ -f "$T/cfg/dimmer.json.bak" ] || fail "dimmer.json.bak backup was not created"
echo "ok  configd distributes settings to stateless daemons and writes versioned JSON + .bak files"

# webd check: verify HTTP /api/state, /api/dimmer/action, and /api/config/dimmer
curl -fsS http://127.0.0.1:18981/api/state | grep -q '"scurve"' || fail "webd /api/state missing scurve"
curl -fsS -X POST http://127.0.0.1:18981/api/dimmer/action -d '{"action":"brightness","value":42}' >/dev/null || fail "webd /api/dimmer/action failed"
sleep 0.2
expect "webd set brightness to 42%" "$(prop Brightness)" "uint32 42"
curl -fsS -X POST http://127.0.0.1:18981/api/config/dimmer -d '{"curve":"linear","min_on":"20"}' >/dev/null || fail "webd /api/config/dimmer failed"
sleep 0.2
expect "webd updated dimmer curve to linear" "$(prop Curve)" "'linear'"
expect "webd updated min_on to 20" "$(prop MinOnBrightness)" "uint32 20"
echo "ok  webd HTTP API controls dimmer and updates configd live"
echo "ALL INTEGRATION CHECKS PASSED"
