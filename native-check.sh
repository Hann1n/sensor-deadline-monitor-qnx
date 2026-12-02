#!/bin/sh
set -eu
case $(uname -sr) in
    'QNX 8.'*) ;;
    *) echo 'QNX OS 8.x target required' >&2; exit 2 ;;
esac
if [ "${1:-}" = --self-build ]; then
    if [ "$#" != 2 ] || [ -z "$2" ]; then
        echo 'usage: sh native-check.sh --self-build NEW_RESULTS_DIRECTORY' >&2
        exit 2
    fi
    case "$2" in /*) out=$2;; *) out=$PWD/$2;; esac
    source_dir=$(CDPATH= cd "$(dirname "$0")" && pwd -P)
    umask 077
    mkdir "$out"
    uname -a > "$out/target.txt"
    mkdir "$out/build"
    record_step() (
        step=$1
        shift
        status=0
        "$@" > "$out/$step.log" 2>&1 || status=$?
        printf '%s\n' "$status" > "$out/$step-exit.txt" || exit "$?"
        if [ "$status" != 0 ]; then
            printf 'self-build %s failed (exit %s). See %s\n' "$step" "$status" "$out/$step.log" >&2
        fi
        exit "$status"
    )
    record_step stage cp -R "$source_dir/monitor.c" "$source_dir/sender.c" "$source_dir/watchdog.c" \
        "$source_dir/classifier.h" "$source_dir/demo.h" "$source_dir/profile.h" \
        "$source_dir/native-check.sh" "$source_dir/supervisor.py" "$source_dir/assess.py" \
        "$source_dir/expected.csv" "$source_dir/profiles" "$out/build/"
    cd "$out/build"
    compile() {
        clang --version || return "$?"
        # Match qcc's gnu11 exposure of the QNX-specific declarations.
        for program in monitor sender watchdog; do
            clang -v -std=gnu11 -D_QNX_SOURCE -Wall -Wextra -Werror "$program.c" -o "$program" || return "$?"
        done
    }
    record_step compiler compile
    record_step capture sh native-check.sh "$out/trial-results"
    export PYTHONDONTWRITEBYTECODE=1
    record_step audit python3 assess.py "$out/trial-results"
    cat "$out/audit.log"
    exit
fi
run_sensor() (
    profile=$1
    location=$2
    echo "starting" > "$location/status"
    trap 'rc=$?; echo "shell_exit=$rc" >> "$location/status"' 0
    ./monitor "profiles/$profile" 2> "$location/endpoint" &
    mp=$!
    echo "monitor_pid=$mp" >> "$location/status"
    tries=0
    until [ -s "$location/endpoint" ] && read -r pid chid start < "$location/endpoint"; do
        kill -0 "$mp" && [ "$tries" -lt 10 ] || exit 1
        sleep 0.1
        tries=$((tries + 1))
    done
    [ "$pid" = "$mp" ] || exit 1
    sender_status=0
    ./sender "$pid" "$chid" "$start" "profiles/$profile" > "$location/sender.stdout" 2> "$location/sender.stderr" &
    sp=$!
    wait "$sp" || sender_status=$?
    echo "sender_exit=$sender_status" >> "$location/status"
    monitor_status=0
    wait "$mp" || monitor_status=$?
    echo "monitor_exit=$monitor_status" >> "$location/status"
    [ "$sender_status $monitor_status" = '0 0' ] || exit 1
)
if [ "${1:-}" = --sensor ]; then
    run_sensor "$2" "$3"
    exit
fi
out=${1:?supply a new results directory}
mkdir "$out"
echo 'RUNNING' > "$out/verdict"
trap 'rc=$?; if [ "$rc" -ne 0 ]; then echo "FAIL exit=$rc" > "$out/verdict"; fi' 0
uname -a > "$out/target.txt"
python3 -c 'from selectors import PollSelector; from time import CLOCK_MONOTONIC, clock_gettime_ns' || {
    echo 'guest requires QNX target Python 3 with POSIX pipe and clock support' >&2
    exit 2
}
classify() (
    loc=$1
    expected=$2
    cut -d, -f2-4 "$loc/events.csv" > "$loc/classified"
    diff "$expected" "$loc/classified" > "$loc/classification.diff"
)
bounded_sensor() (
    loc=$2
    mkdir "$loc"
    echo pending > "$loc/status"
    result=0
    ./watchdog 12 sh native-check.sh --sensor "$1" "$loc" > "$loc/events.csv" || result=$?
    echo "watchdog_exit=$result" >> "$loc/status"
    exit "$result"
)
for trial in 1 2 3; do
    bounded_sensor mixed "$out/mixed-$trial"
    classify "$out/mixed-$trial" expected.csv
    mkdir "$out/pair-$trial" "$out/stall-$trial" "$out/steady-$trial"
    echo pending > "$out/pair-$trial/status"
    echo pending > "$out/stall-$trial/status"
    echo pending > "$out/steady-$trial/status"
    result=0
    ./watchdog 12 python3 supervisor.py --live "$out/stall-$trial" "$out/steady-$trial" \
        > "$out/pair-$trial/decisions.log" 2> "$out/pair-$trial/supervisor.stderr" || result=$?
    echo "watchdog_exit=$result" >> "$out/pair-$trial/status"
    [ "$result" = 0 ] || exit "$result"
    classify "$out/stall-$trial" profiles/stall.expected
    classify "$out/steady-$trial" profiles/steady.expected
done
echo 'CAPTURE COMPLETE' > "$out/verdict"
