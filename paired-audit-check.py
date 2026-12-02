"""Exercise the capture audit with host replays and controlled decision timestamps."""
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import sys

from assess import MS, assess, audit_capture
from supervisor import SENSORS, decide


def decision_log(raw, delays=None):
    delays = delays or {}
    captures = []
    for sensor, rows in raw.items():
        for row in rows:
            observed, seq, event, *_ = row.split(',')
            observed = int(observed)
            captured = delays.get((sensor, int(seq), event), observed + 2 * MS)
            captures.append((captured, sensor, row))
    health = dict.fromkeys(SENSORS, 'unknown')
    return [f'{captured} {decide(health, f"{sensor},{row}")}'
            for captured, sensor, row in sorted(captures, key=lambda item: item[0])]


def write_rows(path, rows):
    path.write_text(''.join(f'{row}\n' for row in rows))


def reject(audit, root, message):
    try:
        with redirect_stdout(StringIO()):
            audit(root)
    except ValueError as exc:
        assert message in str(exc), exc
    else:
        raise AssertionError(f'audit accepted fixture expected to fail: {message}')


def main(replays):
    root = replays / 'host-paired-audit'
    root.mkdir()
    (root / 'target.txt').write_text('Darwin host replay\n')
    (root / 'verdict').write_text('CAPTURE COMPLETE\n')
    virtual_traces = {name: (replays / f'{name}.csv').read_text().splitlines()
                     for name in ('mixed', 'stall', 'steady')}
    for n in range(1, 4):
        traces = {}
        for pid, (name, rows) in enumerate(virtual_traces.items(), start=100):
            loc = root / f'{name}-{n}'
            loc.mkdir()
            # Separate monitor starts and unequal capture times exercise the guest clock comparisons.
            start = (n * 3000 + (15 if name == 'steady' else 0)) * MS
            traces[name] = [f'{int(at) + start},{seq},{event},{health},{int(sent) + start if sent else ""}'
                            for at, seq, event, health, sent in (row.split(',') for row in rows)]
            write_rows(loc / 'events.csv', traces[name])
            (loc / 'endpoint').write_text(f'{pid} 0 {start}\n')
            (loc / 'status').write_text(f'monitor_pid={pid}\nsender_exit=0\nmonitor_exit=0\n'
                                        'shell_exit=0\nwatchdog_exit=0\n')
        raw = {'range': traces['stall'], 'odometry': traces['steady']}
        pair = root / f'pair-{n}'
        pair.mkdir()
        (pair / 'status').write_text('watchdog_exit=0\n')
        valid = decision_log(raw)
        write_rows(pair / 'decisions.log', valid)

    reject(assess, root, 'QNX OS 8.x guest identity required')
    audit_capture(root)
    print('PASS full three-trial audit on host-generated profile and decision fixtures')

    log = pair / 'decisions.log'
    required_range = [(5, 'on_time'), (6, 'on_time'), (7, 'on_time'),
                      (7, 'recovered'), (8, 'on_time')]
    for seq, event in required_range:
        index = next(i for i, line in enumerate(valid) if f' range#{seq} {event} ' in line)
        write_rows(log, valid[:index] + valid[index + 1:])
        reject(audit_capture, root, 'live decision')
        wrong = 'IGNORE' if valid[index].endswith('USE') else 'USE'
        write_rows(log, valid[:index] + [valid[index].rsplit('=', 1)[0] + f'={wrong}'] + valid[index + 1:])
        reject(audit_capture, root, 'live decision')

    def observed(seq, event, sensor='range'):
        return next(int(at) for at, row_seq, kind, *_ in (row.split(',') for row in raw[sensor])
                    if (int(row_seq), kind) == (seq, event))

    write_rows(log, decision_log(raw, {('range', 2, 'deadline_missed'): observed(2, 'deadline_missed') - 1}))
    reject(audit_capture, root, 'invalid decision timestamp')

    for phase, odometry_sequences, cutoff in (
        ('stall', (3, 4), observed(4, 'missing')),
        ('recovery', (5, 6), observed(7, 'recovered')),
    ):
        delays = {('odometry', seq, 'on_time'): cutoff for seq in odometry_sequences}
        write_rows(log, decision_log(raw, delays))
        reject(audit_capture, root, f'no healthy odometry decision during observed range {phase}')

    for seq, event in [*required_range, (2, 'deadline_missed')]:
        for elapsed in (25 * MS, 25 * MS + 1):
            # Preserve the on_time row's arrival ahead of its same-observation recovery marker.
            delays = {('range', seq, event): observed(seq, event) + elapsed}
            if (seq, event) == (7, 'on_time'):
                delays[('range', 7, 'recovered')] = observed(7, 'recovered') + elapsed
            write_rows(log, decision_log(raw, delays))
            if elapsed == 25 * MS:
                with redirect_stdout(StringIO()):
                    audit_capture(root)
            else:
                reject(audit_capture, root, f'range decision timing budget exceeded for range#{seq} {event}')

    for phase, odometry_sequences in (('stall', (3, 4)), ('recovery', (5, 6))):
        for elapsed in (25 * MS, 25 * MS + 1):
            delays = {('odometry', seq, 'on_time'): observed(seq, 'on_time', 'odometry') + elapsed
                      for seq in odometry_sequences}
            write_rows(log, decision_log(raw, delays))
            if elapsed == 25 * MS:
                with redirect_stdout(StringIO()) as output:
                    audit_capture(root)
                assert f'odometry_uses_during_{phase}=2' in output.getvalue().splitlines()[-1]
            else:
                reject(audit_capture, root, f'no healthy odometry decision during observed range {phase}')
        print(f'PASS {phase} odometry continuity accepts 25 ms and rejects 25 ms + 1 ns')

    write_rows(log, valid)
    write_rows(root / 'stall-3' / 'events.csv', raw['range'][:8])
    write_rows(root / 'steady-3' / 'events.csv', raw['odometry'][:5])
    write_rows(log, decision_log({'range': raw['range'][:8], 'odometry': raw['odometry'][:5]}))
    reject(audit_capture, root, 'event mismatch')
    print('PASS audit rejects truncated capture, 5 missing and 5 incorrect range decisions,')
    print('     1 early decision and 2 phase-late odometry fixtures')
    print('PASS initial alarm and 5 recovery decisions accept 25 ms and reject 25 ms + 1 ns')


if __name__ == '__main__':
    main(Path(sys.argv[1]))
