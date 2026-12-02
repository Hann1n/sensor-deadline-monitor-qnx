#!/bin/sh
set -eu
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined replay.c -o "$d/replay"
"$d/replay" > "$d/events" <<'DATA'
0
100000000 200000000 300000000 400000000 500000000 600000000 700000000
50000000 1 50000000 1
150000000 2 150000000 1
320000000 3 320000000 1
460000000 4 460000000 1
470000000 5 470000000 1
550000000 6 550000000 1
650000000 7 650000000 1
DATA
cut -d, -f2-4 "$d/events" | diff expected.csv -
echo 'PASS: 11 host classifier events'
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined profile-replay.c -o "$d/profile-replay"
for profile in mixed stall steady; do
    "$d/profile-replay" "profiles/$profile" > "$d/$profile.csv"
    expected="profiles/$profile.expected"
    [ "$profile" != mixed ] || expected=expected.csv
    cut -d, -f2-4 "$d/$profile.csv" | diff "$expected" -
    echo "PASS $profile ($(wc -l < "$d/$profile.csv" | tr -d ' ') events)"
done
python3 compare.py "$d/profile-replay"
# Judge consumer must distinguish monitor recovery from a fresh range sample.
if ! python3 judge-demo.py > "$d/judge-demo"; then
    echo 'FAIL judge journey command must emit the downstream timeline' >&2
    exit 1
fi
awk '{$1=$1; print}' "$d/judge-demo" > "$d/judge-normalized"
grep -Fx '150 ms range#2 on_time healthy USE sample#2 1 1' "$d/judge-normalized"
grep -Fx '300 ms range#3 deadline_missed degraded IGNORE unavailable 3 3' "$d/judge-normalized"
grep -Fx '360 ms odometry#4 on_time degraded USE unavailable 4 3' "$d/judge-normalized"
grep -Fx '750 ms range#8 on_time degraded IGNORE unavailable 7 3' "$d/judge-normalized"
grep -Fx '750 ms range#8 recovered healthy IGNORE unavailable 7 3' "$d/judge-normalized"
grep -Fx '760 ms odometry#8 on_time healthy USE unavailable 8 4' "$d/judge-normalized"
grep -Fx '850 ms range#9 on_time healthy USE sample#9 8 4' "$d/judge-normalized"
grep -Fx '960 ms odometry#10 on_time healthy USE sample#10 10 6' "$d/judge-normalized"
diff -u evidence/judge-demo.txt "$d/judge-demo"
echo 'PASS judge journey preserves odometry and waits for a fresh range sample'
python3 transition-check.py "$d/profile-replay"
python3 supervisor.py "$d/stall.csv" "$d/steady.csv" > "$d/supervisor"
grep -Fx '200000000 range#2 deadline_missed range=degraded odometry=healthy decision=IGNORE' "$d/supervisor"
grep -Fx '250000000 odometry#3 on_time range=degraded odometry=healthy decision=USE' "$d/supervisor"
grep -Fx '450000000 range#5 on_time range=degraded odometry=healthy decision=IGNORE' "$d/supervisor"
grep -Fx '550000000 range#6 on_time range=degraded odometry=healthy decision=IGNORE' "$d/supervisor"
grep -Fx '650000000 range#7 on_time range=degraded odometry=healthy decision=IGNORE' "$d/supervisor"
grep -Fx '650000000 range#7 recovered range=healthy odometry=healthy decision=IGNORE' "$d/supervisor"
grep -Fx '750000000 range#8 on_time range=healthy odometry=healthy decision=USE' "$d/supervisor"
python3 - "$d/replay" <<'PY'
from contextlib import ExitStack
import select
import subprocess
import sys

with ExitStack() as stack:
    def launch(args):
        proc = stack.enter_context(subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE))
        stack.callback(lambda: proc.kill() if proc.poll() is None else None)
        return proc

    supervisor = launch([sys.executable, 'supervisor.py'])
    range_monitor = launch([sys.argv[1]])
    odometry_monitor = launch([sys.argv[1]])
    cases = (
        (range_monitor, b'range,', b'0\n200000000\n200000000 1 200000000 1\n',
         b'deadline_missed range=degraded odometry=unknown decision=IGNORE'),
        (odometry_monitor, b'odometry,', b'0\n300000000\n250000000 1 250000000 1\n',
         b'range=degraded odometry=healthy decision=USE'),
    )
    for monitor, tag, packet, expected in cases:
        monitor.stdin.write(packet)
        monitor.stdin.flush()
        assert select.select([monitor.stdout], [], [], 2)[0], 'monitor buffered live event'
        supervisor.stdin.write(tag + monitor.stdout.readline())
        supervisor.stdin.flush()
        assert select.select([supervisor.stdout], [], [], 2)[0], 'supervisor buffered live decision'
        assert expected in supervisor.stdout.readline()
        assert supervisor.poll() is None and monitor.poll() is None
    for proc in (range_monitor, odometry_monitor, supervisor):
        proc.stdin.close()
        proc.stdout.read()
        assert proc.wait(timeout=2) == 0
print('PASS live supervisor uses healthy odometry during range degradation')
PY
printf '2\n60 2\n10 1\n' > "$d/invalid"
status=0
"$d/profile-replay" "$d/invalid" >/dev/null 2>&1 || status=$?
[ "$status" = 2 ]
echo 'PASS rejects backward schedule'
"$d/replay" > "$d/edge" <<'DATA'
0
100000000 200000000
100000000 1 100000000 1
110000000 1 110000000 1
120000000 2 120000000 0
250000000 2 250000000 1
DATA
cut -d, -f3 "$d/edge" > "$d/kinds"
printf '%s\n' deadline_missed late duplicate malformed deadline_missed missing stale > "$d/wanted"
diff "$d/wanted" "$d/kinds"
echo 'PASS deadline and grace equality, duplicate, invalid payload'
# Sequence order differs from arrival order, and the second and third misses
# each interrupt recovery. The packet rows carry their original sender stamps.
"$d/replay" > "$d/disorder.csv" <<'DATA'
0
100000000 200000000 300000000 400000000 500000000 600000000 700000000 800000000 900000000 1000000000 1100000000
50000000 1 49000000 1
200000000 3 190000000 1
200000001 3 190000000 1
249999999 2 150000000 1
399999999 5 390000000 1
450000000 4 375000000 1
450000001 4 375000000 1
550000000 5 390000000 1
599999999 8 590000000 1
600000000 6 575000000 1
600000001 6 575000000 1
660000000 9 650000000 1
699999999 7 675000000 1
700000000 8 590000000 1
750000000 10 740000000 1
900000000 11 890000000 1
DATA
diff -u - "$d/disorder.csv" <<'EXPECTED'
50000000,1,on_time,healthy,49000000
200000000,2,deadline_missed,degraded,
200000000,3,on_time,degraded,190000000
200000001,3,duplicate,degraded,190000000
249999999,2,late,degraded,150000000
399999999,5,on_time,degraded,390000000
400000000,4,deadline_missed,degraded,
450000000,4,missing,degraded,
450000000,4,stale,degraded,375000000
450000001,4,stale,degraded,375000000
550000000,5,duplicate,degraded,390000000
599999999,8,on_time,degraded,590000000
600000000,6,deadline_missed,degraded,
600000000,6,late,degraded,575000000
600000001,6,duplicate,degraded,575000000
660000000,9,on_time,degraded,650000000
699999999,7,on_time,degraded,675000000
700000000,8,duplicate,degraded,590000000
750000000,10,on_time,degraded,740000000
750000000,10,recovered,healthy,740000000
900000000,11,on_time,healthy,890000000
EXPECTED
echo 'PASS mixed protocol disorder (21 ordered events, one recovery after latest miss)'
python3 - "$d/replay" <<'PY'
import select
import subprocess
import sys

with subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
    try:
        process.stdin.write(b'0\n100000000 200000000\n100000000 1 100000000 1\n')
        process.stdin.flush()
        assert select.select([process.stdout], [], [], 2)[0], 'alarm buffered until replay exit'
        assert process.stdout.readline() == b'100000000,1,deadline_missed,degraded,\n'
        assert process.poll() is None
        process.stdin.close()
        process.stdout.read()
        assert process.wait(timeout=2) == 0
    finally:
        if process.poll() is None:
            process.kill()
print('PASS alarm is readable from a pipe while classifier is running')
PY
{
    echo 64
    seq=1
    while [ "$seq" -le 64 ]; do
        offset=$((seq * 100 - 50))
        printf '%s %s\n%s %s\n' "$offset" "$seq" "$offset" "$seq"
        seq=$((seq + 1))
    done
} > "$d/maximum"
"$d/profile-replay" "$d/maximum" > "$d/maximum.csv"
awk -F, 'NF != 5 || $2 != int((NR + 1) / 2) || $4 != "healthy" ||
    $3 != (NR % 2 ? "on_time" : "duplicate") { exit 1 }
    END { if (NR != 128) exit 1 }' "$d/maximum.csv"
printf '6450 64\n' >> "$d/maximum"
status=0
"$d/profile-replay" "$d/maximum" >/dev/null 2>&1 || status=$?
[ "$status" = 2 ]
echo 'PASS 64 sequences and 128 sends, rejects send 129'
echo 64 > "$d/silence"
"$d/profile-replay" "$d/silence" > "$d/silence.csv"
awk -F, 'NF != 5 || $2 != int((NR + 1) / 2) || $4 != "degraded" || $5 != "" ||
    $3 != (NR % 2 ? "deadline_missed" : "missing") ||
    $1 != ($2 * 100 + (NR % 2 ? 0 : 50)) * 1000000 { exit 1 }
    END { if (NR != 128) exit 1 }' "$d/silence.csv"
echo 'PASS complete silence emits 128 timer events at their boundaries'
cc -std=c11 -Wall -Wextra -Werror watchdog.c -o "$d/watchdog"
"$d/watchdog" 1 sh -c 'exit 0'
status=0
"$d/watchdog" 1 sh -c 'sleep 30 & wait' || status=$?
[ "$status" = 124 ]
echo 'PASS process-group watchdog expires'

python3 - "$d/watchdog" <<'PYTEST'
import os
import select
import signal
import subprocess
import sys

for tail, status in (('wait', 128 + signal.SIGTERM), ('exit 7', 7)):
    with subprocess.Popen([sys.argv[1], '20', 'sh', '-c', 'sleep 30 & echo "$$"; ' + tail],
                          stdout=subprocess.PIPE) as watchdog:
        assert select.select([watchdog.stdout], [], [], 2)[0], 'watchdog child never started'
        group = int(watchdog.stdout.readline())
        try:
            if tail == 'wait':
                watchdog.terminate()
            assert watchdog.wait(timeout=2) == status, 'watchdog dropped failure status'
            assert select.select([watchdog.stdout], [], [], 2)[0], 'process group retained pipe'
            assert watchdog.stdout.read() == b''
        except BaseException:
            try:
                os.killpg(group, signal.SIGKILL)
            except ProcessLookupError:
                pass
            raise
print('PASS watchdog cancellation and early failure close the entire process group')
PYTEST

PYTHONDONTWRITEBYTECODE=1 python3 - "$d" <<'PYTEST'
from pathlib import Path
import select
import subprocess
import sys

root = Path(sys.argv[1])
worker = """
from pathlib import Path
import sys
import time

root, sensor = Path(sys.argv[1]), sys.argv[2]
go = root / 'continue-live-test'
if sensor == 'range':
    print('200000000,2,deadline_missed,degraded,', flush=True)
else:
    while not (root / 'enable-odometry').exists():
        time.sleep(0.005)
    print('250000000,3,on_', end='', flush=True)
    raw = root / 'odometry.csv'
    while raw.read_bytes() != b'250000000,3,on_':
        time.sleep(0.005)
    print('time,healthy,250000000', flush=True)
while not go.exists():
    time.sleep(0.005)
if sensor == 'range':
    print('450000000,4,missing,degraded,', flush=True)
else:
    sys.exit(7)
"""
driver = """
from pathlib import Path
import sys
from supervisor import capture
root = Path(sys.argv[1])
sys.exit(capture([(sensor, [sys.executable, '-c', sys.argv[2], root, sensor],
                   root / (sensor + '.csv')) for sensor in ('range', 'odometry')]))
"""
# Run the production capture mechanism under the same group watchdog as the guest.
with subprocess.Popen([str(root / 'watchdog'), '5', sys.executable, '-c', driver,
                       root, worker], stdout=subprocess.PIPE) as proc:
    try:
        def decision(expected):
            assert select.select([proc.stdout], [], [], 2)[0], 'live decision was not flushed'
            assert proc.stdout.readline().rstrip().endswith(expected), 'unexpected live decision'

        decision(b'200000000 range#2 deadline_missed range=degraded odometry=unknown decision=IGNORE')
        (root / 'enable-odometry').touch()
        decision(b'250000000 odometry#3 on_time range=degraded odometry=healthy decision=USE')
        assert proc.poll() is None
        assert (root / 'range.csv').read_text() == '200000000,2,deadline_missed,degraded,\n'
        assert (root / 'odometry.csv').read_text() == '250000000,3,on_time,healthy,250000000\n'
    finally:
        (root / 'continue-live-test').touch()
    assert b'450000000 range#4 missing' in proc.stdout.read()
    assert proc.wait(timeout=2) == 7, 'monitor pipeline failure was lost'
print('PASS host paired capture emits and preserves live decisions, and propagates producer failure')
PYTEST
PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
from pathlib import Path
from assess import timing, overlaps
data = {}
for name in ('steady', 'stall', 'mixed'):
    trace = Path(f'evidence/{name}.csv').read_text().splitlines()
    data[name], _ = timing(trace, 0, Path('profiles') / name)
assert overlaps(data['steady'], data['stall'])
assert not overlaps({k:v+1000000000 for k,v in data['steady'].items()}, data['stall'])
trace[0] = trace[0].replace('50000000', '49999999')
try:
    timing(trace, 0, Path('profiles/mixed'))
except ValueError:
    pass
else:
    raise AssertionError('accepted send before scheduled offset')
print('PASS host fixture audit rejects nonoverlap and early send')
trace = Path('evidence/stall.csv').read_text().splitlines()
trace[1] = trace[1].replace('200000000', '225000000')
timing(trace, 0, Path('profiles/stall'))
traces = (
    [line.replace('225000000', '225000001') for line in trace],
    [line.replace('50000000,1,on_time', '75000001,1,on_time') for line in trace],
)
for bad in traces:
    try:
        timing(bad, 0, Path('profiles/stall'))
    except ValueError as exc:
        assert 'timing budget' in str(exc), exc
    else:
        raise AssertionError('accepted delay beyond demo timing budget')
print('PASS accepts 25 ms, rejects excess IPC delay and timer overshoot')

PY
PYTHONDONTWRITEBYTECODE=1 python3 paired-audit-check.py "$d"
sh native-self-build-check.sh
# Invalid destinations must fail before a compiler or network connection is needed.
if sh guest-run.sh -invalid "$d/guest-results" 2>"$d/guest-error"; then exit 1; fi
grep -qx 'use a hostname or SSH config alias' "$d/guest-error"
test ! -e "$d/guest-results"
echo 'PASS guest runner rejects option-like SSH destinations before staging'

# Exercise the host runner with local compiler and transport doubles only.
mkdir "$d/guest-bin"
cat > "$d/guest-bin/qcc" <<'SH'
#!/bin/sh
while [ "$1" != -o ]; do shift; done
: > "$2"
SH
cat > "$d/guest-bin/ssh" <<'SH'
#!/bin/sh
set -eu
printf '%s\n' "$@" >> "$TRANSPORT_ARGS"
for target do :; done
case "${0##*/}:$target" in
    ssh:*'uname -sr'*) step=stage; code=255;;
    ssh:*'sh native-check.sh trial-results') step=runner; code=255;;
    scp:*:/tmp/sensor-deadline-*/) step=upload; code=1;;
    scp:*)
        step=download
        code=1
        mkdir "$target/trial-results"
        echo partial > "$target/trial-results/partial.log"
        ;;
esac
echo "$step" >> "$TRANSPORT_TRACE"
if [ "${TRANSPORT_STALL:-}" = "$step" ]; then
    (
        trap '' TERM
        tick=0
        while [ "$tick" -lt 15 ]; do
            echo "transport double: $step still responsive" >&2
            sleep 0.2
            tick=$((tick + 1))
        done
    ) &
    wait "$!"
fi
if [ "$step" = "$TRANSPORT_FAIL" ] || { [ "$TRANSPORT_FAIL" = runner ] && [ "$step" = download ]; }; then
    echo "transport double: $step exit $code" >&2
    exit "$code"
fi
SH
chmod +x "$d/guest-bin/qcc" "$d/guest-bin/ssh"
ln "$d/guest-bin/ssh" "$d/guest-bin/scp"
transport_case() {
    failure=$1
    expected_status=$2
    shift 2
    out="$d/guest-$failure"
    status=0
    PATH="$d/guest-bin:$PATH" TRANSPORT_FAIL="$failure" TRANSPORT_TRACE="$out.trace" \
        TRANSPORT_ARGS="$out.args" sh guest-run.sh test-guest "$out" \
        > "$out.stdout" 2> "$out.stderr" || status=$?
    [ "$status" -eq "$expected_status" ]
    printf '%s\n' "$@" | diff - "$out.trace"
    for step do
        test -f "$out/$step-exit.txt" || {
            echo "missing $step exit evidence" >&2
            return 1
        }
        test -f "$out/$step.log"
    done
    grep -qx "$expected_status" "$out/$failure-exit.txt"
    grep -qx "transport double: $failure exit $expected_status" "$out/$failure.log"
    grep -Fq "guest $failure failed (exit $expected_status)" "$out.stderr"
    test ! -e "$out/audit-exit.txt"
    for option in BatchMode=yes StrictHostKeyChecking=yes ConnectionAttempts=1 \
        ConnectTimeout=10 ServerAliveInterval=5 ServerAliveCountMax=3; do
        [ "$(grep -Fxc "$option" "$out.args")" -eq "$#" ]
    done
    if [ "$failure" = runner ] || [ "$failure" = download ]; then
        grep -qx 1 "$out/download-exit.txt"
        grep -qx partial "$out/trial-results/partial.log"
    fi
    echo "PASS guest transport $failure failure preserves evidence and stage order"
}
transport_case stage 255 stage
transport_case upload 1 stage upload
transport_case runner 255 stage upload runner download
transport_case download 1 stage upload runner download

# Even zero transport exits cannot turn an incomplete bundle into a native pass.
out="$d/guest-audit"
guest_exit=0
PATH="$d/guest-bin:$PATH" TRANSPORT_FAIL=audit TRANSPORT_TRACE="$out.trace" \
    TRANSPORT_ARGS="$out.args" sh guest-run.sh test-guest "$out" > "$out.stdout" 2> "$out.stderr" || guest_exit=$?
[ "$guest_exit" -eq 1 ]
printf '%s\n' stage upload runner download | diff - "$out.trace"
for step in stage upload runner download; do grep -qx 0 "$out/$step-exit.txt"; done
grep -qx 1 "$out/audit-exit.txt"
grep -q '^FAIL: FileNotFoundError' "$out/audit.txt"
diff "$out/audit.txt" "$out.stderr"
echo 'PASS guest audit rejects incomplete evidence after all four transport stages report zero'

python3 - "$d" <<'PY'
import os
from pathlib import Path
import subprocess
import sys
from time import monotonic, sleep

root = Path(sys.argv[1])
failures = []
for stalled, attempted in (
    ('stage', ['stage']),
    ('upload', ['stage', 'upload']),
    ('runner', ['stage', 'upload', 'runner', 'download']),
    ('download', ['stage', 'upload', 'runner', 'download']),
):
    out = root / f'guest stalled {stalled}'
    trace = Path(f'{out}.trace')
    env = dict(os.environ, PATH=f'{root / "guest-bin"}:{os.environ["PATH"]}',
               TRANSPORT_FAIL=stalled, TRANSPORT_STALL=stalled,
               TRANSPORT_TRACE=str(trace), TRANSPORT_ARGS=f'{out}.args',
               QNX_TRANSPORT_TIMEOUT_SECONDS='1')
    start = monotonic()
    run = subprocess.run(['sh', 'guest-run.sh', 'test-guest', out], env=env,
                         capture_output=True, text=True, timeout=7)
    elapsed = monotonic() - start
    if run.returncode != 124 or elapsed >= 2.5:
        failures.append(f'{stalled}: expected exit 124 before 2.5s, got {run.returncode} in {elapsed:.2f}s')
        continue
    assert trace.read_text().splitlines() == attempted
    assert (out / f'{stalled}-exit.txt').read_text() == '124\n'
    log = (out / f'{stalled}.log').read_text()
    assert log.count(f'transport double: {stalled} still responsive\n') >= 2
    assert 'host elapsed timeout after 1s' in log
    assert f'guest {stalled} failed (exit 124)' in run.stderr
    assert not (out / 'audit-exit.txt').exists()
    if stalled in ('runner', 'download'):
        assert (out / 'trial-results' / 'partial.log').read_text() == 'partial\n'
    if stalled == 'runner':
        assert (out / 'download-exit.txt').read_text() == '1\n'
    sleep(0.4)
    assert (out / f'{stalled}.log').read_text() == log, 'local transport descendant still writing'
    print(f'PASS responsive guest {stalled} terminates with host timeout, exit 124 ({elapsed:.2f}s)')
if failures:
    raise SystemExit('\n'.join(failures))
PY
