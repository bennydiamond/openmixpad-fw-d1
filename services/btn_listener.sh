#!/bin/sh
# /oem/btn_listener.sh - Concurrent non-exclusive reader for /dev/input/event3 (KEY_F2)

killall -9 evtest 2>/dev/null
exec evtest /dev/input/event3 2>/dev/null | while read -r line; do
    case "$line" in
        *"code 60 (KEY_F2), value 1"*)
            /etc/power-key.sh press
            ;;
        *"code 60 (KEY_F2), value 0"*)
            /etc/power-key.sh release
            ;;
    esac
done

