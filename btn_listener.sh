#!/bin/sh
# /oem/btn_listener.sh - Concurrent reader for /dev/input/event3 (KEY_F2)

killall -9 evtest 2>/dev/null
exec evtest /dev/input/event3 2>/dev/null | while read -r line; do
    case "$line" in
        *"code 60 (KEY_F2), value 1"*)
            /oem/power-key.sh press
            ;;
        *"code 60 (KEY_F2), value 0"*)
            /oem/power-key.sh release
            ;;
    esac
done

