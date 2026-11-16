#!/usr/bin/env bash
# Soak test: leave the UI and the daemons running under steady stimulus for hours, sample their memory every minute,
# and write a report. Everything is scripted; nothing needs watching.
#
#   tools/soak/soak.sh [--until HH:MM | --duration MINUTES] [--baseline-min N] [--no-touch] [--out DIR]
#
#   --until HH:MM       the whole run, restore and report included, is over by this local time (default 19:30; if that time
#                       has passed today it means tomorrow)
#   --duration MINUTES  alternative to --until: end that many minutes from now
#   --baseline-min N    minutes of sampling with no stimulus first (default 60)
#   --no-touch          no touch-drag bursts (they need tools/perf/bin/touchinject)
#   --out DIR           where the run is kept (default tools/soak/runs/<timestamp>)
#
# What it changes on the device, and puts back when it ends (also when it is interrupted):
#   - night mode is turned off, so the screen stays on and the schedule cannot interfere (display.night_mode_enabled)
#   - the lamp: brightness, on/off and the mode (dimmer or switch)
#   - the UI page (it goes back to home)
# It never reboots the unit and changes no other setting.
#
# Stimulus, after the baseline, all through the web API on the device except the touch bursts:
#   every 5 s     GET /api/info, /api/state, /api/sensors, /api/thermal (and /metrics every 30 s)
#   every 30 s    a UI navigation cycle: home, settings open and close, notifications open and close, next, prev, home
#   every 60 s    a random brightness (5 to 100 %)
#   every 5 min   an event-stream connection (/api/events) held for 8 s
#   every 10 min  the light toggled on and off three times
#   every 15 min  a 6 s touch drag on the dimmer page (the real slider path, the lamp moves)
#   every 20 min  switch mode for 2 minutes (the big button, toggled every 10 s), then back to dimmer mode
# Sampling, every minute over ssh: memory, threads and open files of every mixpad process, system memory, /tmp,
# the syslog size, temperature, load, whether /oem is read-only, OOM lines, pstore dumps. Every hour, where the UI's memory
# is (anonymous heap, the app, the engine, other). A failed sample is recorded as unreachable, so an outage or a reboot shows.
#
# Output (in the run directory): samples.csv, snapshots.txt, events.log, phases.txt, final/, report.md (tools/soak/analyze.py).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
HOST=${MIXPAD_HOST:-192.168.1.231}
KEY=${MIXPAD_KEY:-$REPO/mixpad_d1_ecdsa}
UNTIL=19:30
DURATION=""
BASELINE_MIN=60
TOUCH=1
OUT=""

while [ $# -gt 0 ]; do
    case "$1" in
        --until) UNTIL=$2; shift ;;
        --duration) DURATION=$2; shift ;;
        --baseline-min) BASELINE_MIN=$2; shift ;;
        --no-touch) TOUCH=0 ;;
        --out) OUT=$2; shift ;;
        -h|--help) sed -n '2,36p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option $1" >&2; exit 2 ;;
    esac
    shift
done

U=http://$HOST
START=$(date +%s)
if [ -n "$DURATION" ]; then
    END=$((START + DURATION * 60))
else
    END=$(date -d "today $UNTIL" +%s)
    [ "$END" -le "$START" ] && END=$((END + 86400))
fi
STIM_END=$((END - 8 * 60))      # stimulus stops; 5 minutes of settling are sampled
RESTORE_AT=$((END - 3 * 60))    # everything is put back; the report follows
BASE_END=$((START + BASELINE_MIN * 60))
[ "$BASE_END" -ge "$STIM_END" ] && BASE_END=$STIM_END

[ -n "$OUT" ] || OUT=$HERE/runs/$(date +%Y%m%d-%H%M%S)
mkdir -p "$OUT/final"

SSH=(ssh -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=5
     -o ServerAliveCountMax=3 -o LogLevel=ERROR -x "root@$HOST")
dev() { timeout 45 "${SSH[@]}" "$@"; }
get() { curl -s -m 6 "$U$1"; }
post() { curl -s -m 8 -X POST -H 'Content-Type: application/json' -d "$2" "$U$1"; }
log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$OUT/events.log"; }
phase() { printf '%s %s\n' "$1" "$(date +%s)" >> "$OUT/phases.txt"; log "phase: $1"; }
jget() { python3 -c "import sys,json; d=json.load(sys.stdin); v=d.get('$1'); print('' if v is None else str(v).lower() if isinstance(v,bool) else v)"; }

PROCS="mixpad_gui mixpad_webd mixpad_configd mixpad_uid mixpad_dimmerd mixpad_energyd mixpad_thermald mixpad_dimmer_coordinator mixpad_buttond mixpad_btn_daemon"

# ---- sampler: one line of comma-separated values, computed on the device
read -r -d '' SAMPLER <<EOF
procs="$PROCS"
row="\$(date +%s),\$(cut -d' ' -f1 /proc/uptime)"
for n in \$procs; do
    p=\$(pidof \$n | cut -d' ' -f1)
    if [ -n "\$p" ] && [ -r /proc/\$p/status ]; then
        set -- \$(awk '/^VmRSS/{r=\$2} /^VmHWM/{h=\$2} /^VmSize/{s=\$2} /^Threads/{t=\$2} END{print r+0,h+0,s+0,t+0}' /proc/\$p/status)
        f=\$(ls /proc/\$p/fd 2>/dev/null | wc -l)
        row="\$row,\$p,\$1,\$2,\$3,\$4,\$f"
    else
        row="\$row,0,0,0,0,0,0"
    fi
done
mem=\$(awk '/MemAvailable/{a=\$2} /MemFree/{f=\$2} /^Cached/{c=\$2} /^Slab/{s=\$2} END{print a+0","f+0","c+0","s+0}' /proc/meminfo)
tmp=\$(df -k /tmp | awk 'NR==2{print \$3}')
msg=\$(stat -c %s /tmp/messages 2>/dev/null || echo 0)
load=\$(cut -d' ' -f1 /proc/loadavg)
temp=\$(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null || echo 0)
oem=\$(grep ' /oem ' /proc/mounts | cut -d' ' -f4 | cut -d, -f1)
oom=\$(dmesg | grep -c 'Out of memory')
pst=\$(ls /sys/fs/pstore 2>/dev/null | wc -l)
echo "\$row,\$mem,\$tmp,\$msg,\$load,\$temp,\$oem,\$oom,\$pst"
EOF

# ---- where the UI's resident memory is, by kind of mapping
read -r -d '' SMAPS <<'EOF'
p=$(pidof mixpad_gui | cut -d' ' -f1)
[ -n "$p" ] && awk '
    /^[0-9a-f]+-[0-9a-f]+ / { name = $6; if (name == "") name = "[anon]"; n = split(name, a, "/"); b = a[n]; next }
    /^Rss:/ { rss[b] += $2; total += $2 }
    END { for (k in rss) if (rss[k] >= 256) printf "  %-34s %7d kB\n", k, rss[k]; printf "  %-34s %7d kB\n", "TOTAL", total }
' /proc/$p/smaps | sort -k2 -n -r
EOF

HEADER="t,uptime"
for n in $PROCS; do HEADER="$HEADER,${n}_pid,${n}_rss,${n}_hwm,${n}_vsz,${n}_thr,${n}_fds"; done
HEADER="$HEADER,memavail,memfree,cached,slab,tmp_used,messages,load,temp,oem,oom,pstore"
echo "$HEADER" > "$OUT/samples.csv"

sample() {
    local line
    line=$(dev 'sh -s' <<< "$SAMPLER" 2>/dev/null | tail -n 1)
    case "$line" in
        [0-9]*,*) echo "$line" >> "$OUT/samples.csv" ;;
        *) echo "$(date +%s),UNREACHABLE" >> "$OUT/samples.csv"; log "sample failed (device unreachable?)" ;;
    esac
}
snapshot() {
    { echo "== $(date '+%F %T') =="; dev 'sh -s' <<< "$SMAPS" 2>/dev/null; echo; } >> "$OUT/snapshots.txt"
}

# ---- what the run changes, and what it puts back
ORIG_NIGHT=""; ORIG_MODE=""; ORIG_BRI=""; ORIG_STATE=""
RESTORED=""
restore() {
    [ -n "$RESTORED" ] && return
    RESTORED=1
    [ -n "$ORIG_NIGHT" ] || return 0
    log "restoring: mode=$ORIG_MODE brightness=$ORIG_BRI state=$ORIG_STATE night_mode_enabled=$ORIG_NIGHT"
    local i
    for i in 1 2 3 4 5; do
        post /api/dimmer/action "{\"action\":\"mode\",\"mode\":\"$ORIG_MODE\"}" > /dev/null
        [ -n "$ORIG_BRI" ] && post /api/dimmer/action "{\"action\":\"brightness\",\"value\":$ORIG_BRI}" > /dev/null
        [ "$ORIG_STATE" = false ] && post /api/dimmer/action '{"action":"off"}' > /dev/null
        post /api/screen '{"command":"home"}' > /dev/null
        post /api/display "{\"night_mode_enabled\": $ORIG_NIGHT}" > /dev/null
        if [ "$(get /api/display | jget night_mode_enabled)" = "$ORIG_NIGHT" ] \
           && [ "$(get /api/dimmer | jget Mode)" = "$ORIG_MODE" ]; then
            log "restored (attempt $i)"
            return 0
        fi
        sleep 5
    done
    log "WARNING: could not confirm the restore; check night mode, the mode and the lamp by hand"
}
trap restore EXIT
trap 'log "interrupted"; exit 130' INT TERM

# ---- pre-flight
if ! dev true 2>/dev/null; then echo "cannot ssh to $HOST with $KEY" >&2; exit 1; fi
if [ -z "$(get /api/health)" ]; then echo "the web console on $HOST does not answer" >&2; exit 1; fi
if [ "$TOUCH" = 1 ]; then
    if [ -x "$REPO/tools/perf/bin/touchinject" ]; then
        dev 'mkdir -p /tmp/perf_bin' 2>/dev/null
        scp -O -q -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o LogLevel=ERROR \
            "$REPO/tools/perf/bin/touchinject" "root@$HOST:/tmp/perf_bin/" && dev 'chmod +x /tmp/perf_bin/touchinject' 2>/dev/null
    else
        TOUCH=0
        echo "tools/perf/bin/touchinject is missing (tools/perf/build.sh builds it): running without touch bursts" >&2
    fi
fi

get /api/display > "$OUT/original_display.json"
get /api/dimmer > "$OUT/original_dimmer.json"
ORIG_NIGHT=$(jget night_mode_enabled < "$OUT/original_display.json")
ORIG_MODE=$(jget Mode < "$OUT/original_dimmer.json")
ORIG_BRI=$(jget Brightness < "$OUT/original_dimmer.json")
ORIG_STATE=$(jget State < "$OUT/original_dimmer.json")
[ -n "$ORIG_NIGHT" ] && [ -n "$ORIG_MODE" ] || { echo "could not read the original display and dimmer state" >&2; ORIG_NIGHT=""; exit 1; }

{
    echo "host $HOST   start $(date -d @$START '+%F %T')   baseline until $(date -d @$BASE_END '+%T')"
    echo "stimulus until $(date -d @$STIM_END '+%T')   restore at $(date -d @$RESTORE_AT '+%T')   end by $(date -d @$END '+%F %T')"
    echo "original: night_mode_enabled=$ORIG_NIGHT mode=$ORIG_MODE brightness=$ORIG_BRI state=$ORIG_STATE   touch bursts: $TOUCH"
} | tee -a "$OUT/events.log"

post /api/display '{"night_mode_enabled": false}' > /dev/null
sleep 2
log "night mode off: $(get /api/display | jget night_mode_enabled)"
post /api/screen '{"command":"home"}' > /dev/null
dev 'sh -s' <<< "$SMAPS" > /dev/null 2>&1   # warm ssh
phase baseline_start
sample; snapshot

# ---- the loop
STIM_STARTED=""
SWITCH_UNTIL=0
NEXT_SAMPLE=$((START + 60)); NEXT_SNAP=$((START + 3600))
NEXT_NAV=0; NEXT_BRI=0; NEXT_SSE=0; NEXT_TOGGLE=0; NEXT_DRAG=0; NEXT_MODE=${SOAK_FIRST_MODE:-0}; NEXT_METRICS=0; NEXT_HOURLY=$((START + 3600))
N_PROBE=0; N_PROBE_FAIL=0; N_NAV=0; N_BRI=0

nav_cycle() {
    mkdir "$OUT/.nav" 2>/dev/null || return
    ( for c in home settings settings notifications notifications next prev home; do
          post /api/screen "{\"command\":\"$c\"}" > /dev/null; sleep 1
      done; rmdir "$OUT/.nav" ) &
}
toggles() {
    ( for _ in 1 2 3; do post /api/dimmer/action '{"action":"toggle"}' > /dev/null; sleep 4; done ) &
}
drag() {
    [ "$TOUCH" = 1 ] || return
    mkdir "$OUT/.drag" 2>/dev/null || return
    ( if dev "gdbus call --system --dest org.mixpad.UI --object-path /org/mixpad/UI --method org.mixpad.UI.SetPage 1 >/dev/null; sleep 1; /tmp/perf_bin/touchinject -dur 6s -period 400ms >/dev/null" >/dev/null 2>&1
      then log "touch drag ok"; else log "touch drag FAILED"; fi
      rmdir "$OUT/.drag" ) &
}
switch_mode_burst() {
    mkdir "$OUT/.mode" 2>/dev/null || return
    ( post /api/dimmer/action '{"action":"mode","mode":"switch"}' > /dev/null
      log "switch mode burst: mode now $(get /api/dimmer | jget Mode)"
      for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do sleep 10; post /api/dimmer/action '{"action":"toggle"}' > /dev/null; done
      post /api/dimmer/action '{"action":"mode","mode":"dimmer"}' > /dev/null
      log "switch mode burst over: mode now $(get /api/dimmer | jget Mode)"
      rmdir "$OUT/.mode" ) &
}

while :; do
    NOW=$(date +%s)
    [ "$NOW" -ge "$RESTORE_AT" ] && break

    # steady web traffic, from the start
    for ep in /api/info /api/state /api/sensors /api/thermal; do
        N_PROBE=$((N_PROBE + 1))
        [ "$(curl -s -m 5 -o /dev/null -w '%{http_code}' "$U$ep")" = 200 ] || N_PROBE_FAIL=$((N_PROBE_FAIL + 1))
    done
    if [ "$NOW" -ge "$NEXT_METRICS" ]; then curl -s -m 8 -o /dev/null "$U/metrics"; NEXT_METRICS=$((NOW + 30)); fi

    # stimulus window
    if [ "$NOW" -ge "$BASE_END" ] && [ "$NOW" -lt "$STIM_END" ]; then
        if [ -z "$STIM_STARTED" ]; then STIM_STARTED=1; phase stimulus_start; fi
        [ "$NOW" -ge "$NEXT_NAV" ] && { nav_cycle; N_NAV=$((N_NAV + 1)); NEXT_NAV=$((NOW + 30)); }
        if [ "$NOW" -ge "$NEXT_BRI" ]; then
            [ "$NOW" -ge "$SWITCH_UNTIL" ] && { post /api/dimmer/action "{\"action\":\"brightness\",\"value\":$((RANDOM % 96 + 5))}" > /dev/null; N_BRI=$((N_BRI + 1)); }
            NEXT_BRI=$((NOW + 60))
        fi
        [ "$NOW" -ge "$NEXT_SSE" ] && { curl -s -m 8 -o /dev/null "$U/api/events" & NEXT_SSE=$((NOW + 300)); }
        if [ "$NOW" -ge "$NEXT_TOGGLE" ]; then
            [ "$NOW" -ge "$SWITCH_UNTIL" ] && toggles
            NEXT_TOGGLE=$((NOW + 600))
        fi
        if [ "$NOW" -ge "$NEXT_DRAG" ]; then
            [ "$NOW" -ge "$SWITCH_UNTIL" ] && drag
            NEXT_DRAG=$((NOW + 900))
        fi
        if [ "$NOW" -ge "$NEXT_MODE" ] && [ "$NOW" -ge "$BASE_END" ]; then
            [ "$NEXT_MODE" -ne 0 ] && { switch_mode_burst; SWITCH_UNTIL=$((NOW + 130)); }
            NEXT_MODE=$((NOW + 1200))
        fi
    elif [ "$NOW" -ge "$STIM_END" ] && [ -z "${SETTLING:-}" ]; then
        SETTLING=1; phase settle_start
    fi

    if [ "$NOW" -ge "$NEXT_SAMPLE" ]; then sample; NEXT_SAMPLE=$((NEXT_SAMPLE + 60)); [ "$NEXT_SAMPLE" -le "$NOW" ] && NEXT_SAMPLE=$((NOW + 60)); fi
    if [ "$NOW" -ge "$NEXT_SNAP" ]; then snapshot; NEXT_SNAP=$((NEXT_SNAP + 3600)); fi
    if [ "$NOW" -ge "$NEXT_HOURLY" ]; then
        log "counters: probes=$N_PROBE failed=$N_PROBE_FAIL nav_cycles=$N_NAV brightness_steps=$N_BRI"
        NEXT_HOURLY=$((NEXT_HOURLY + 3600))
    fi
    sleep 5
done

phase restore_start
log "counters: probes=$N_PROBE failed=$N_PROBE_FAIL nav_cycles=$N_NAV brightness_steps=$N_BRI"
wait
restore
sample; snapshot
{
    dev 'dmesg | grep -i "out of memory\|killed process" | tail -20; echo ---; ls -la /sys/fs/pstore; echo ---; ps | head -60' > "$OUT/final/device.txt" 2>&1
    dev 'tail -150 /tmp/messages' > "$OUT/final/messages_tail.txt" 2>&1
    get /api/state > "$OUT/final/state.json"
}
phase end
python3 "$HERE/analyze.py" "$OUT" > "$OUT/report.md" 2>> "$OUT/events.log"
log "report written: $OUT/report.md"
