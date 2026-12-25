#!/bin/sh
# /etc/power-key.sh (Overlaid via /overlay/upper/etc/power-key.sh)
# Shell event handler for physical button (KEY_F2 through btn_listener.sh, or input-event-daemon)
# Action: 7-9 rapid presses (<= 2s gap, 2s settle) -> Emergency Wi-Fi AP | 10+ rapid presses -> 3-min Web UI Password Recovery | 30s continuous hold -> Reboot

ACTION=$1
STATE_FILE="/tmp/.btn_press_state"
HOLD_PID_FILE="/tmp/.btn_hold.pid"
RAPID_PID_FILE="/tmp/.btn_rapid.pid"

case "$ACTION" in
    press)
        # 1. Start 30-Second Continuous Hold Reboot Timer
        kill -9 $(cat "$HOLD_PID_FILE" 2>/dev/null) 2>/dev/null
        # The timer is forked now, while the system still works, and does as little as possible when it fires: no
        # logger and no sync in the way (either can stall on a wedged system). sync runs in the background and gets
        # three seconds, then the reboot happens whatever state it is in. The watchdog is the backstop if even this
        # cannot run.
        (
            sleep 30
            echo "mixpad_power_key: 30s continuous hold reached! Rebooting..." > /dev/kmsg 2>/dev/null
            sync &
            sleep 3
            exec reboot -f
        ) &
        echo $! > "$HOLD_PID_FILE"

        # 2. Check Rapid Press Sequence (7-9 clicks -> Wi-Fi AP after 2s settle; 10+ clicks -> Password Recovery)
        if [ -f "$RAPID_PID_FILE" ]; then
            kill -9 $(cat "$RAPID_PID_FILE" 2>/dev/null) 2>/dev/null
            rm -f "$RAPID_PID_FILE"
        fi

        NOW=$(date +%s)
        CNT=1
        if [ -f "$STATE_FILE" ]; then
            PREV_TIME=$(head -n 1 "$STATE_FILE" 2>/dev/null)
            PREV_CNT=$(tail -n 1 "$STATE_FILE" 2>/dev/null)
            DIFF=$((NOW - PREV_TIME))
            if [ "$DIFF" -le 2 ]; then
                CNT=$((PREV_CNT + 1))
            fi
        fi

        echo "$NOW" > "$STATE_FILE"
        echo "$CNT" >> "$STATE_FILE"
        if [ "$CNT" -ge 2 ]; then
            logger -t mixpad_power_key -p daemon.debug "Button rapid press count: $CNT" 2>/dev/null
        fi

        if [ "$CNT" -ge 10 ]; then
            logger -t mixpad_power_key -p daemon.warning "10 rapid presses detected! Triggering 3-minute Web UI password recovery..." 2>/dev/null
            rm -f "$STATE_FILE"
            if [ -x /oem/pw_recovery.sh ]; then
                /oem/pw_recovery.sh start &
            fi
        elif [ "$CNT" -ge 7 ]; then
            (
                sleep 2
                CUR_CNT=$(tail -n 1 "$STATE_FILE" 2>/dev/null)
                if [ -n "$CUR_CNT" ] && [ "$CUR_CNT" -ge 7 ] && [ "$CUR_CNT" -lt 10 ]; then
                    logger -t mixpad_power_key -p daemon.warning "7 rapid presses settled ($CUR_CNT)! Triggering Wi-Fi Failsafe Hotspot..." 2>/dev/null
                    rm -f "$STATE_FILE" "$RAPID_PID_FILE"
                    touch /tmp/wifi_force_ap
                    if [ -x /oem/wifi_failover.sh ]; then
                        /oem/wifi_failover.sh ap &
                    fi
                fi
            ) &
            echo $! > "$RAPID_PID_FILE"
        fi
        ;;

    release)
        # Cancel long-press reboot timer on button release
        if [ -f "$HOLD_PID_FILE" ]; then
            kill -9 $(cat "$HOLD_PID_FILE" 2>/dev/null) 2>/dev/null
            rm -f "$HOLD_PID_FILE"
        fi
        ;;
esac

