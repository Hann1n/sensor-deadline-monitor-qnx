"""Compare supervisor policies on identical host replay traces."""

from collections import Counter
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory


ODOMETRY_OFFSET_MS = 40
SUSTAINED_DROPOUT = (3, 4, 5)


def replay(binary, work, sensor, offset, dropped=()):
    profile = work / sensor
    profile.write_text('10\n' + ''.join(
        f'{seq * 100 - offset} {seq}\n' for seq in range(1, 11)
        if seq not in dropped
    ), encoding='ascii')
    trace = profile.with_suffix('.csv')
    with trace.open('wb') as output:
        subprocess.run([binary, profile], stdout=output, check=True)
    return trace


def paired_decisions(binary, work, odometry, dropped):
    range_trace = replay(binary, work, 'range', 50, dropped)
    return subprocess.check_output(
        [sys.executable, Path(__file__).with_name('supervisor.py'), range_trace, odometry],
        text=True,
    ).splitlines()


def fail_together_allows(range_health, odometry_health):
    return range_health != 'range=degraded' and odometry_health != 'odometry=degraded'


def compare(binary, work, odometry, dropped):
    received = Counter()
    isolated = Counter()
    fail_together = Counter()
    odometry_during_degradation = Counter()
    range_missing = 0
    recovered_ns = None
    first_range_use_after_recovery_ns = None
    for line in paired_decisions(binary, work, odometry, dropped):
        observed, source, event, range_health, odometry_health, decision = line.split()
        sensor = source.split('#')[0]
        if event == 'on_time':
            received[sensor] += 1
        if sensor == 'range':
            range_missing += event == 'missing'
            if event == 'recovered':
                recovered_ns = int(observed)
        if decision == 'decision=USE':
            isolated[sensor] += 1
            during_range_degradation = sensor == 'odometry' and range_health == 'range=degraded'
            odometry_during_degradation['isolated'] += during_range_degradation
            if fail_together_allows(range_health, odometry_health):
                fail_together[sensor] += 1
                odometry_during_degradation['fail_together'] += during_range_degradation
            if sensor == 'range' and recovered_ns is not None and first_range_use_after_recovery_ns is None:
                first_range_use_after_recovery_ns = int(observed)
    return {
        'on_time': dict(received),
        'isolated_use': dict(isolated),
        'fail_together_use': dict(fail_together),
        'odometry_use_during_range_degradation': {
            'isolated': odometry_during_degradation['isolated'],
            'fail_together': odometry_during_degradation['fail_together'],
        },
        'range_missing': range_missing,
        'range_recovered_virtual_ns': recovered_ns,
        'first_range_use_after_recovery_virtual_ns': first_range_use_after_recovery_ns,
    }


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('usage: compare.py PROFILE_REPLAY_BINARY')
    binary = Path(sys.argv[1]).resolve()
    with TemporaryDirectory() as directory:
        work = Path(directory)
        # Offset odometry by 10 ms so decisions do not depend on timestamp tie order.
        odometry = replay(binary, work, 'odometry', ODOMETRY_OFFSET_MS)
        for name, dropped, range_use, odo_preserved, recovered, first_use in (
            ('normal', (), 10, 0, None, None),
            ('short_dropout', (3,), 6, 2, 550000000, 650000000),
            ('sustained_dropout', SUSTAINED_DROPOUT, 4, 4, 750000000, 850000000),
        ):
            result = compare(binary, work, odometry, dropped)
            expected = {
                'on_time': {'range': 10 - len(dropped), 'odometry': 10},
                'isolated_use': {'range': range_use, 'odometry': 10},
                'fail_together_use': {'range': range_use, 'odometry': 10 - odo_preserved},
                'odometry_use_during_range_degradation': {
                    'isolated': odo_preserved, 'fail_together': 0,
                },
                'range_missing': len(dropped),
                'range_recovered_virtual_ns': recovered,
                'first_range_use_after_recovery_virtual_ns': first_use,
            }
            if result != expected:
                sys.exit(f'{name}: expected {expected}, got {result}')
            print(json.dumps({'scope': 'host_virtual_time', 'case': name, **result}, sort_keys=True))
