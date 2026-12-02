#!/bin/sh
# Host-only doubles for the Developer Desktop shell workflow.
set -eu
d=$(mktemp -d)
trap 'rm -rf "$d"' 0
mkdir "$d/source" "$d/tools"
cp -R native-check.sh monitor.c sender.c watchdog.c classifier.h demo.h profile.h \
    assess.py supervisor.py expected.csv profiles "$d/source/"
cd "$d"
PATH="$d/tools:$PATH"
export PATH
REAL_PYTHON=$(command -v python3)
export REAL_PYTHON

cat > tools/clang <<'DOUBLE'
#!/bin/sh
set -eu
printf '%s\n' "$*" >> "$CLANG_CALLS"
if [ "$1" = --version ]; then
    echo 'synthetic clang version'
    exit
fi
[ "$#" -eq 9 ]
[ "$1 $2 $3 $4 $5 $6 $8" = '-v -std=gnu11 -D_QNX_SOURCE -Wall -Wextra -Werror -o' ]
[ "$7" = "$9.c" ]
test -f "$7"
if [ "$MODE:$9" = compiler:sender ]; then
    echo 'synthetic sender compiler error' >&2
    exit 17
fi
cp "$WATCHDOG_DOUBLE" "$9"
chmod +x "$9"
DOUBLE
chmod +x tools/clang
CLANG_CALLS="$d/clang.calls"
WATCHDOG_DOUBLE="$d/watchdog-double"
export CLANG_CALLS WATCHDOG_DOUBLE

run() {
    out=$1 expected=$2 MODE=$3 status=0
    export MODE
    sh "$d/source/native-check.sh" --self-build "$out" > stdout 2> stderr || status=$?
    if [ "$status" != "$expected" ]; then
        printf 'FAIL self-build %s: expected exit %s, got %s\n' "$out" "$expected" "$status" >&2
        cat stderr >&2
        exit 1
    fi
}
if [ "$(uname -s)" != QNX ]; then
    run 'real host' 2 guard
    grep -qx 'QNX OS 8.x target required' stderr
    test ! -e 'real host'
    test ! -e "$CLANG_CALLS"
    echo 'PASS self-build rejects the real non-QNX host before output or compiler'
fi

cat > tools/uname <<'DOUBLE'
#!/bin/sh
case "$1" in
    -sr) echo "QNX ${QNX_TEST_RELEASE:-8.0.0}" ;;
    -a) echo 'QNX synthetic 8.0.0 shell-double x86_64' ;;
    *) exit 1 ;;
esac
DOUBLE
cat > "$WATCHDOG_DOUBLE" <<'DOUBLE'
#!/bin/sh
set -eu
[ "$1" = 12 ]
case "$2:$3" in
    sh:native-check.sh)
        [ "$4 $5" = '--sensor mixed' ]
        echo 'partial synthetic capture' > "$6/sender.stderr"
        if [ "$MODE" = capture ]; then exit 124; fi
        sed 's/^/0,/; s/$/,/' expected.csv
        ;;
    python3:supervisor.py)
        [ "$4" = --live ]
        sed 's/^/0,/; s/$/,/' profiles/stall.expected > "$5/events.csv"
        sed 's/^/0,/; s/$/,/' profiles/steady.expected > "$6/events.csv"
        echo 'synthetic decisions'
        ;;
    *) exit 1 ;;
esac
DOUBLE
cat > tools/python3 <<'DOUBLE'
#!/bin/sh
set -eu
if [ "$MODE:$1" = success:assess.py ]; then
    test -f assess.py
    grep -qx 'CAPTURE COMPLETE' "$2/verdict"
    test -s "$2/pair-3/decisions.log"
    echo 'synthetic audit success'
    exit
fi
exec "$REAL_PYTHON" "$@"
DOUBLE
chmod +x tools/uname tools/python3

export QNX_TEST_RELEASE=7.1.0
run 'QNX 7' 2 guard
unset QNX_TEST_RELEASE
grep -qx 'QNX OS 8.x target required' stderr
test ! -e 'QNX 7'
test ! -e "$CLANG_CALLS"
echo 'PASS self-build rejects synthetic QNX 7 before output or compiler'
mkdir 'already exists'
printf 'keep\n' > 'already exists/sentinel'
run 'already exists' 1 guard
grep -qx keep 'already exists/sentinel'
test ! -e 'already exists/build'
test ! -e "$CLANG_CALLS"
echo 'PASS self-build rejects an existing directory without overwriting it'

mv source/assess.py source/assess.saved
run 'staging failure' 1 stage
mv source/assess.saved source/assess.py
if [ ! -f "$out/stage-exit.txt" ]; then
    echo 'FAIL self-build must retain a failed staging status' >&2
    cat stderr >&2
    exit 1
fi
grep -qx 1 "$out/stage-exit.txt"
grep -q 'assess.py' "$out/stage.log"
test ! -e "$CLANG_CALLS"
echo 'PASS self-build preserves a staging error before compiler invocation'

run 'compiler failure' 17 compiler
grep -qx 17 "$out/compiler-exit.txt"
grep -qx 'synthetic clang version' "$out/compiler.log"
grep -qx 'synthetic sender compiler error' "$out/compiler.log"
test -x "$out/build/monitor"
test ! -e "$out/capture.log"
echo 'PASS self-build retains compiler version, errors, and staged binary'

run 'capture failure' 124 capture
grep -qx 124 "$out/capture-exit.txt"
grep -qx 'FAIL exit=124' "$out/trial-results/verdict"
grep -qx 'partial synthetic capture' "$out/trial-results/mixed-1/sender.stderr"
test ! -e "$out/audit.log"
echo 'PASS self-build preserves partial capture and exit 124'

run 'audit failure' 1 audit
grep -qx 0 "$out/capture-exit.txt"
grep -qx 1 "$out/audit-exit.txt"
grep -Fq 'mixed-1: invalid sender_exit' "$out/audit.log"
echo 'PASS real assessor rejects fabricated incomplete capture after zero capture exit'

: > "$CLANG_CALLS"
run 'successful workflow' 0 success
printf '%s\n' --version \
    '-v -std=gnu11 -D_QNX_SOURCE -Wall -Wextra -Werror monitor.c -o monitor' \
    '-v -std=gnu11 -D_QNX_SOURCE -Wall -Wextra -Werror sender.c -o sender' \
    '-v -std=gnu11 -D_QNX_SOURCE -Wall -Wextra -Werror watchdog.c -o watchdog' | diff - "$CLANG_CALLS"
for step in stage compiler capture audit; do grep -qx 0 "$out/$step-exit.txt"; done
grep -qx 'synthetic audit success' "$out/audit.log"
diff "$out/audit.log" stdout
grep -qx 'CAPTURE COMPLETE' "$out/trial-results/verdict"
for trial in 1 2 3; do
    for profile in mixed stall steady; do
        test -s "$out/trial-results/$profile-$trial/events.csv"
    done
done
for program in monitor sender watchdog; do test ! -e "source/$program"; done
echo 'PASS synthetic self-build flow stages three binaries, captures nine traces, and calls the audit'
