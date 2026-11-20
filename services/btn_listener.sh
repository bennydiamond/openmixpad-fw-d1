#!/bin/sh
# /oem/btn_listener.sh - Concurrent non-exclusive reader for /dev/input/event3 (KEY_F2)

# Never let the OOM killer take the emergency button path (7 clicks, 30 s hold). proc_limits.sh cannot do it: pidof does not
# match shell scripts. The score is inherited by evtest and by everything power-key.sh starts, the hold timer included.
echo -1000 > /proc/$$/oom_score_adj 2>/dev/null

KEY_HANDLER="/oem/power-key.sh"
[ -x "$KEY_HANDLER" ] || KEY_HANDLER="/etc/power-key.sh"

killall -9 evtest 2>/dev/null
exec evtest /dev/input/event3 2>/dev/null | while read -r line; do
    case "$line" in
        *"code 60 (KEY_F2), value 1"*)
            "$KEY_HANDLER" press
            ;;
        *"code 60 (KEY_F2), value 0"*)
            "$KEY_HANDLER" release
            ;;
    esac
done

