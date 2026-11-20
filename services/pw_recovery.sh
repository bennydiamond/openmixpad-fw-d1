#!/bin/sh
# /oem/pw_recovery.sh - 3-Minute Web UI Password Recovery (10 rapid button presses)

PID_FILE="/tmp/pw_recovery.pid"
TIMER_PID_FILE="/tmp/pw_recovery_timer.pid"
RAW_IMAGE="/oem/pw_recovery_screen.raw"

stop_recovery() {
    if [ -f "$TIMER_PID_FILE" ]; then
        tpid=$(cat "$TIMER_PID_FILE" 2>/dev/null)
        [ -n "$tpid" ] && kill -9 "$tpid" 2>/dev/null
        rm -f "$TIMER_PID_FILE"
    fi
    rm -f "$PID_FILE"
    killall -9 mixpad_drm_view 2>/dev/null
    fuser -k -9 /dev/dri/card0 /dev/fb0 2>/dev/null
    if [ -x /oem/user_services.sh ] && ! pidof mixpad_gui >/dev/null 2>&1; then
        /oem/user_services.sh start >/dev/null 2>&1 &
    fi
}

case "${1:-start}" in
    start)
        if [ -f "$TIMER_PID_FILE" ]; then
            tpid=$(cat "$TIMER_PID_FILE" 2>/dev/null)
            [ -n "$tpid" ] && kill -9 "$tpid" 2>/dev/null
            rm -f "$TIMER_PID_FILE"
        fi

        # 1. Unlock mixpad_webd for 3 minutes via loopback-only endpoint.
        if command -v curl >/dev/null 2>&1; then
            curl -sf -m 2 -X POST http://127.0.0.1:8080/api/auth/recovery >/dev/null 2>&1
        elif [ -x /rom/usr/bin/curl ]; then
            /rom/usr/bin/curl -sf -m 2 -X POST http://127.0.0.1:8080/api/auth/recovery >/dev/null 2>&1
        fi

        # 2. Take over display with static password recovery image.
        echo "$$" > "$PID_FILE"
        echo 0 > /sys/class/graphics/fb0/blank 2>/dev/null
        for b in /sys/class/backlight/*; do
            [ -d "$b" ] && echo 220 > "$b/brightness" 2>/dev/null
        done
        killall -9 mixpad_gui 2>/dev/null
        killall -9 mixpad_drm_view 2>/dev/null
        fuser -k -9 /dev/dri/card0 /dev/fb0 2>/dev/null
        sleep 1
        if [ -x /oem/mixpad_drm_view ] && [ -f "$RAW_IMAGE" ]; then
            /oem/mixpad_drm_view show "$RAW_IMAGE" >/dev/null 2>&1 &
        fi

        # 3. Auto-lock & resume normal LCD UI after 3 minutes (180s).
        (
            sleep 180
            /oem/pw_recovery.sh stop
        ) &
        echo $! > "$TIMER_PID_FILE"
        echo $! > "$PID_FILE"
        ;;
    stop)
        stop_recovery
        ;;
esac

