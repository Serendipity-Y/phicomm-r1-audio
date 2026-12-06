#!/system/bin/sh

lights=/system/bin/lights_test
state=/data/local/tmp/r1-color-breathe

lock_is_free() {
    busybox flock -n "$state.lock" /system/bin/sh -c ':'
}

run_breathing() {
    rm -f "$state.stop" "$state.active" || exit 1
    trap '"$lights" close 203; rm -f "$state.stop" "$state.active"' EXIT
    trap 'exit 0' INT TERM
    "$lights" close 203 || exit 1

    while [ ! -f "$state.stop" ]; do
        # Each preset fades in and out once before the next color starts.
        for effect in 515 510 511 514; do
            [ ! -f "$state.stop" ] || exit 0
            "$lights" show "$effect" || exit 1
            if [ ! -f "$state.active" ]; then
                echo "$$" > "$state.active" || exit 1
            fi
            busybox usleep 3350000 || exit 1
        done
    done
}

case "$1" in
    start)
        if lock_is_free; then
            busybox nohup busybox setsid busybox flock -n "$state.lock" /system/bin/sh "$0" run \
                </dev/null >"$state-startup.log" 2>&1 &
            # Let the worker acquire the lock before status checks probe it.
            busybox usleep 150000
        fi
        retries=25
        while [ "$retries" -gt 0 ]; do
            if ! lock_is_free && [ -s "$state.active" ]; then
                echo "Color breathing is running."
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
    status)
        if ! lock_is_free && [ -s "$state.active" ]; then
            read worker < "$state.active"
            echo "Color breathing is running (PID $worker)."
        else
            echo "Color breathing is stopped."
        fi
        ;;
    run) run_breathing ;;
    *) exit 2 ;;
esac
