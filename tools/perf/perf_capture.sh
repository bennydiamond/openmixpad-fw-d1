#!/bin/sh
# Capture and analyse one slider drag on the MixPad D1 from the development host.
#
#   perf_capture.sh [options] <label> [-- touchinject args]
#
#   -f, --finger [SECS]   record a real finger drag (default 12 s) instead of injecting one
#   -p, --page N          switch the UI to page N first (0 = isolated test slider, 1 = dimmer page)
#   -H, --host HOST       device address        (default 192.168.1.231, or $MIXPAD_HOST)
#   -k, --key FILE        SSH private key       (default <repo>/mixpad_d1_ecdsa, or $MIXPAD_KEY)
#   -o, --out DIR         where captures are kept on the host (default tools/perf/captures)
#
# Examples:
#   perf_capture.sh -p 0 baseline                         # 5 s synthetic drag on the test page
#   perf_capture.sh -p 1 dimmer -- -dur 6s -period 400ms  # dimmer page: MOVES THE REAL LAMP
#   perf_capture.sh -p 1 -f 12 myfinger                   # wait for your finger, record 12 s
#
# On the dimmer page the drag changes the lamp's brightness; the previous
# brightness is restored afterwards. The UI is left on the page you selected.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
HOST=${MIXPAD_HOST:-192.168.1.231}
KEY=${MIXPAD_KEY:-$REPO/mixpad_d1_ecdsa}
OUTROOT=$HERE/captures
MODE=inject; SECS=12; PAGE=""; LABEL=""

while [ $# -gt 0 ]; do
    case "$1" in
        -f|--finger) MODE=finger; case "$2" in ''|-*|*[!0-9]*) ;; *) SECS=$2; shift ;; esac ;;
        -p|--page) PAGE=$2; shift ;;
        -H|--host) HOST=$2; shift ;;
        -k|--key) KEY=$2; shift ;;
        -o|--out) OUTROOT=$2; shift ;;
        -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        --) shift; break ;;
        -*) echo "unknown option $1" >&2; exit 2 ;;
        *) if [ -z "$LABEL" ]; then LABEL=$1; else echo "unexpected argument $1" >&2; exit 2; fi ;;
    esac
    shift
done
[ -n "$LABEL" ] || { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
case "$LABEL" in *[!A-Za-z0-9_.-]*) echo "label may only contain letters, digits, _ . -" >&2; exit 2 ;; esac

SSH="ssh -i $KEY -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=8 -o LogLevel=ERROR -x root@$HOST"
SCP="scp -O -i $KEY -o IdentitiesOnly=yes -o LogLevel=ERROR"
COORD="--system --dest org.mixpad.DimmerCoordinator --object-path /org/mixpad/DimmerCoordinator"

[ -x "$HERE/bin/touchinject" ] && [ -x "$HERE/bin/touchrec" ] || "$HERE/build.sh"

$SSH 'mkdir -p /tmp/perf_bin'
$SCP "$HERE/bin/touchinject" "$HERE/bin/touchrec" "$HERE/device/capture.sh" "root@$HOST:/tmp/perf_bin/"
$SSH 'chmod +x /tmp/perf_bin/*'

BRIGHT=$($SSH "gdbus call $COORD --method org.freedesktop.DBus.Properties.Get org.mixpad.DimmerCoordinator Brightness" | sed 's/.*uint32 \([0-9]*\).*/\1/')
if [ -n "$PAGE" ]; then
    $SSH "gdbus call --system --dest org.mixpad.UI --object-path /org/mixpad/UI --method org.mixpad.UI.SetPage $PAGE >/dev/null; sleep 2"
fi

if [ "$MODE" = finger ]; then
    $SSH "/tmp/perf_bin/capture.sh finger $LABEL $SECS"
else
    $SSH "/tmp/perf_bin/capture.sh inject $LABEL $*"
fi

# put the lamp back where it was (the UI's trailing send can land up to ~0.3 s after release,
# and the UI ignores dimmer echoes for 2 s after a touch, so wait before restoring)
sleep 3
NOW=$($SSH "gdbus call $COORD --method org.freedesktop.DBus.Properties.Get org.mixpad.DimmerCoordinator Brightness" | sed 's/.*uint32 \([0-9]*\).*/\1/')
if [ -n "$BRIGHT" ] && [ "$NOW" != "$BRIGHT" ]; then
    $SSH "gdbus call $COORD --method org.mixpad.DimmerCoordinator.SetBrightness $BRIGHT >/dev/null"
    echo "lamp brightness restored to $BRIGHT% (drag left it at $NOW%)"
fi

mkdir -p "$OUTROOT/$LABEL"
$SCP "root@$HOST:/tmp/perf_$LABEL/*" "$OUTROOT/$LABEL/"
$SSH "rm -rf /tmp/perf_$LABEL"
echo
python3 "$HERE/analyze.py" "$OUTROOT/$LABEL"
