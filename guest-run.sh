#!/bin/sh
# Run from an initialized x86-64 QNX SDP 8 host shell.
set -eu
if [ "$#" != 2 ]; then
    echo 'usage: sh guest-run.sh SSH_HOST NEW_RESULTS_DIR' >&2
    exit 2
fi
guest=$1
case "$guest" in ''|-*|*[!A-Za-z0-9@._-]*) echo 'use a hostname or SSH config alias' >&2; exit 2;; esac
transport_limit=${QNX_TRANSPORT_TIMEOUT_SECONDS:-}
case "$transport_limit" in
    ''|[1-9]|[1-9][0-9]|[1-9][0-9][0-9]) ;;
    *) echo 'QNX_TRANSPORT_TIMEOUT_SECONDS must be an integer from 1 to 999' >&2; exit 2;;
esac
case "$2" in /*) out=$2;; *) out=$PWD/$2;; esac
cd "$(dirname "$0")"
for tool in qcc ssh scp python3; do
    command -v "$tool" >/dev/null || { echo "missing required tool: $tool" >&2; exit 2; }
done
mkdir "$out"
mkdir "$out/build"
exec 3>"$out/build/compiler.log"
for program in monitor sender watchdog; do
    qcc -Vgcc_ntox86_64 -v -std=gnu11 -Wall -Wextra -Werror "$program.c" -o "$out/build/$program" >&3 2>&1 || {
        echo "build failed; see $out/build/compiler.log" >&2; exit 1;
    }
done
exec 3>&-
remote=/tmp/sensor-deadline-$(python3 -c 'import uuid; print(uuid.uuid4().hex)')
echo "$remote" > "$out/guest-directory.txt"
run_guest_step() (
    step=$1
    limit=${transport_limit:-$2}
    client=$3
    shift 3
    status=0
    python3 transport-timeout.py "$limit" "$client" -o BatchMode=yes -o StrictHostKeyChecking=yes \
        -o ConnectionAttempts=1 -o ConnectTimeout=10 \
        -o ServerAliveInterval=5 -o ServerAliveCountMax=3 "$@" \
        > "$out/$step.log" 2>&1 || status=$?
    printf '%s\n' "$status" > "$out/$step-exit.txt" || exit "$?"
    if [ "$status" != 0 ]; then
        printf 'guest %s failed (exit %s); see %s\n' "$step" "$status" "$out/$step.log" >&2
    fi
    exit "$status"
)
run_guest_step stage 30 ssh "$guest" "case \$(uname -sr) in 'QNX 8.'*) ;; *) echo 'QNX 8 guest required' >&2; exit 2;; esac; umask 077; mkdir '$remote'"
run_guest_step upload 30 scp -r "$out/build/monitor" "$out/build/sender" "$out/build/watchdog" native-check.sh supervisor.py profiles expected.csv "$guest:$remote/"
result=0
run_guest_step runner 90 ssh "$guest" "cd '$remote' && sh native-check.sh trial-results" || result=$?
download=0
run_guest_step download 30 scp -r "$guest:$remote/trial-results" "$out/" || download=$?
[ "$result" = 0 ] || exit "$result"
[ "$download" = 0 ] || exit "$download"
audit=0
PYTHONDONTWRITEBYTECODE=1 python3 assess.py "$out/trial-results" > "$out/audit.txt" 2>&1 || audit=$?
echo "$audit" > "$out/audit-exit.txt"
if [ "$audit" != 0 ]; then
    cat "$out/audit.txt" >&2
    exit "$audit"
fi
cat "$out/audit.txt"
