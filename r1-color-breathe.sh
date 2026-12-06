#!/system/bin/sh

lights=/system/bin/lights_test
state=/data/local/tmp/r1-color-breathe
default_idle_timeout=600
default_threshold_kbps=12

lock_is_free() {
    busybox flock -n "$state.lock" /system/bin/sh -c ':'
}

read_rx_bytes() {
    busybox awk '/wlan0:/ { sub(/.*:/, ""); print $1; exit }' /proc/net/dev 2>/dev/null
}

read_uptime_sec() {
    busybox awk '{ print int($1); exit }' /proc/uptime 2>/dev/null
}

calc_kbps() {
    # 64-bit float math in busybox awk avoids 32-bit signed shell overflow and handles 4 GiB wrap.
    busybox awk -v a="$1" -v b="$2" -v dt="$3" 'BEGIN {
        if (dt <= 0) dt = 1;
        d = b - a;
        if (d < 0) d += 4294967296;
        if (d < 0 || d > 2147483648) d = 0;
        printf "%d\n", int(d / (dt * 1024));
    }'
}

turn_lights_off() {
    "$lights" close 203 >/dev/null 2>&1
    "$lights" set 7fff 000000 >/dev/null 2>&1
}

write_state() {
    # format: mode|idle_sec|timeout_sec|rate_kbps
    echo "$1|$2|$3|$4" > "$state.state"
}

run_breathing() {
    idle_timeout="${1:-$default_idle_timeout}"
    threshold_kbps="${2:-$default_threshold_kbps}"

    case "$idle_timeout" in
        ''|*[!0-9]*) idle_timeout="$default_idle_timeout" ;;
    esac
    case "$threshold_kbps" in
        ''|*[!0-9]*) threshold_kbps="$default_threshold_kbps" ;;
    esac

    rm -f "$state.stop" "$state.active" "$state.state" "$state.manual_off" || exit 1
    trap 'turn_lights_off; rm -f "$state.stop" "$state.active" "$state.state"' EXIT
    trap 'exit 0' INT TERM

    turn_lights_off
    echo "$$" > "$state.active" || exit 1

    prev_rx=$(read_rx_bytes)
    prev_up=$(read_uptime_sec)
    [ -n "$prev_rx" ] || prev_rx=0
    [ -n "$prev_up" ] || prev_up=0
    last_active="$prev_up"
    lit=1
    wake_hits=0
    write_state "lit" "0" "$idle_timeout" "0"

    while [ ! -f "$state.stop" ]; do
        if [ "$lit" -eq 1 ]; then
            # Each preset fades in and out once before the next color starts.
            for effect in 515 510 511 514; do
                [ ! -f "$state.stop" ] || exit 0
                "$lights" show "$effect" || exit 1
                busybox usleep 3350000 || exit 1
                [ ! -f "$state.stop" ] || exit 0

                now_rx=$(read_rx_bytes)
                now_up=$(read_uptime_sec)
                [ -n "$now_rx" ] || now_rx="$prev_rx"
                [ -n "$now_up" ] || now_up=$((prev_up + 3))
                dt=$((now_up - prev_up))
                [ "$dt" -gt 0 ] || dt=1
                kbps=$(calc_kbps "$prev_rx" "$now_rx" "$dt")
                [ -n "$kbps" ] || kbps=0
                prev_rx="$now_rx"
                prev_up="$now_up"

                if [ "$idle_timeout" -gt 0 ]; then
                    if [ "$kbps" -ge "$threshold_kbps" ]; then
                        last_active="$now_up"
                        idle=0
                    else
                        idle=$((now_up - last_active))
                        [ "$idle" -ge 0 ] || idle=0
                    fi

                    if [ "$idle" -ge "$idle_timeout" ]; then
                        turn_lights_off
                        lit=0
                        wake_hits=0
                        write_state "sleeping" "$idle" "$idle_timeout" "$kbps"
                        break
                    else
                        write_state "lit" "$idle" "$idle_timeout" "$kbps"
                    fi
                else
                    write_state "lit" "0" "0" "$kbps"
                fi
            done
        else
            # Low-overhead idle standby: poll wlan0 RX every 3s and wake automatically on playback.
            busybox usleep 3000000 || exit 1
            [ ! -f "$state.stop" ] || exit 0

            now_rx=$(read_rx_bytes)
            now_up=$(read_uptime_sec)
            [ -n "$now_rx" ] || now_rx="$prev_rx"
            [ -n "$now_up" ] || now_up=$((prev_up + 3))
            dt=$((now_up - prev_up))
            [ "$dt" -gt 0 ] || dt=1
            kbps=$(calc_kbps "$prev_rx" "$now_rx" "$dt")
            [ -n "$kbps" ] || kbps=0
            prev_rx="$now_rx"
            prev_up="$now_up"
            idle=$((now_up - last_active))
            [ "$idle" -ge 0 ] || idle=0

            if [ "$kbps" -ge "$threshold_kbps" ]; then
                wake_hits=$((wake_hits + 1))
                # Immediate wake on clear audio stream (>=25 KB/s), or after 2 consecutive active polls.
                if [ "$kbps" -ge 25 ] || [ "$wake_hits" -ge 2 ]; then
                    lit=1
                    last_active="$now_up"
                    wake_hits=0
                    write_state "lit" "0" "$idle_timeout" "$kbps"
                else
                    write_state "sleeping" "$idle" "$idle_timeout" "$kbps"
                fi
            else
                wake_hits=0
                write_state "sleeping" "$idle" "$idle_timeout" "$kbps"
            fi
        fi
    done
}

case "$1" in
    start)
        idle_timeout="${2:-$default_idle_timeout}"
        threshold_kbps="${3:-$default_threshold_kbps}"
        rm -f "$state.manual_off"
        if lock_is_free; then
            busybox nohup busybox setsid busybox flock -n "$state.lock" /system/bin/sh "$0" run "$idle_timeout" "$threshold_kbps" \
                </dev/null >"$state-startup.log" 2>&1 &
            # Let the worker acquire the lock before status checks probe it.
            busybox usleep 150000
        fi
        retries=25
        while [ "$retries" -gt 0 ]; do
            if ! lock_is_free && [ -s "$state.active" ]; then
                echo "Color breathing is running (idle_timeout=${idle_timeout}s, threshold=${threshold_kbps}KB/s)."
                exit 0
            fi
            busybox usleep 100000
            retries=$((retries - 1))
        done
        echo "Color breathing did not start." >&2
        if [ -s "$state-startup.log" ]; then
            busybox tail -n 5 "$state-startup.log" >&2
        fi
        exit 1
        ;;
    stop)
        if ! lock_is_free; then
            touch "$state.stop" || exit 1
            retries=50
            while ! lock_is_free; do
                [ "$retries" -gt 0 ] || exit 1
                busybox usleep 100000
                retries=$((retries - 1))
            done
        fi
        ;;
    manual-off)
        touch "$state.manual_off" || exit 1
        /system/bin/sh "$0" stop || exit 1
        turn_lights_off
        echo "Color breathing is stopped (manual-off)."
        ;;
    status)
        if ! lock_is_free && [ -s "$state.active" ]; then
            read worker < "$state.active"
            mode="lit"; idle="0"; timeout="$default_idle_timeout"; kbps="0"
            if [ -s "$state.state" ]; then
                IFS='|' read mode idle timeout kbps < "$state.state"
            fi
            if [ "$mode" = "sleeping" ]; then
                echo "Color breathing is sleeping (PID $worker, state=idle-off, idle=${idle}s/${timeout}s, rate=${kbps}KB/s)."
            else
                echo "Color breathing is running (PID $worker, state=lit, idle=${idle}s/${timeout}s, rate=${kbps}KB/s)."
            fi
        elif [ -f "$state.manual_off" ]; then
            echo "Color breathing is stopped (manual-off)."
        else
            echo "Color breathing is stopped."
        fi
        ;;
    run) run_breathing "$2" "$3" ;;
    *) exit 2 ;;
esac
