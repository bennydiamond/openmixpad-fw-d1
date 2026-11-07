#!/bin/sh
# /oem/btn_action.sh - Shell event handler for input-event-daemon or manual triggers
#
# Usage:
#   /oem/btn_action.sh press
#   /oem/btn_action.sh release

ACTION=$1
STATE_FILE="/tmp/.btn_press_state"
HOLD_PID_FILE="/tmp/.btn_hold.pid"

case "$ACTION" in
    press)
        # 1. Start 30-Second Hold Reboot Timer
        kill -9 $(cat $HOLD_PID_FILE 2>/dev/null) 2>/dev/null
        (
            sleep 30
            echo "btn_action: 30s continuous hold reached! Rebooting..." > /dev/kmsg 2>/dev/null
            sync
            reboot -f
        ) &
        echo $! > "$HOLD_PID_FILE"

        # 2. Check Rapid Press Sequence (7 clicks within <= 2s gap)
        NOW=$(date +%s)
        CNT=1
        if [ -f "$STATE_FILE" ]; then
            PREV_TIME=$(head -n 1 "$STATE_FILE" 2>/dev/null)
            PREV_CNT=$(tail -n 1 "$STATE_FILE" 2>/dev/null)
            DIFF=$((NOW - PREV_TIME))
            if [ $DIFF -le 2 ]; then
                CNT=$((PREV_CNT + 1))
            fi
        fi

        echo "$NOW" > "$STATE_FILE"
        echo "$CNT" >> "$STATE_FILE"

        echo "btn_action: Button press count: $CNT / 7" > /dev/kmsg 2>/dev/null

        if [ $CNT -ge 7 ]; then
            echo "btn_action: 7 rapid presses detected! Triggering Wi-Fi Failsafe Hotspot..." > /dev/kmsg 2>/dev/null
            rm -f "$STATE_FILE"
            touch /tmp/wifi_force_ap
            if [ -x /oem/wifi_failover.sh ]; then
                /oem/wifi_failover.sh ap &
            fi
        fi
        ;;

    release)
        # Cancel long-press reboot timer on button release
        if [ -f "$HOLD_PID_FILE" ]; then
            kill -9 $(cat $HOLD_PID_FILE 2>/dev/null) 2>/dev/null
            rm -f "$HOLD_PID_FILE"
        fi
        ;;
esac

