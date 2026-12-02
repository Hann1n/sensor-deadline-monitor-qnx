"""Check compiled host replay events against the documented loss-run contract."""

from itertools import groupby, product, zip_longest
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory


WINDOW = 10
MS = 1_000_000


def contract(losses, lead):
    runs = groupby(enumerate(losses, 1), key=lambda slot: slot[1])
    for run_number, (lost, run) in enumerate(runs):
        for index, (seq, _) in enumerate(run, 1):
            deadline = seq * 100 * MS
            if lost:
                yield f'{deadline},{seq},deadline_missed,degraded,'
                yield f'{deadline + 50 * MS},{seq},missing,degraded,'
                continue

            # Only slots 1–3 of a present run following a loss are ineligible.
            seen = deadline - lead * MS
            qualifying = run_number > 0 and index <= 3
            health = 'degraded' if qualifying else 'healthy'
            yield f'{seen},{seq},on_time,{health},{seen}'
            if qualifying and index == 3:
                yield f'{seen},{seq},recovered,healthy,{seen}'


def check_trace(binary, profile, losses, lead):
    profile.write_text(f'{len(losses)}\n' + ''.join(
        f'{seq * 100 - lead} {seq}\n' for seq, lost in enumerate(losses, 1) if not lost
    ), encoding='ascii')
    actual = subprocess.check_output([binary, profile], text=True, timeout=5).splitlines()
    ordered = sorted(contract(losses, lead), key=lambda row: int(row.split(',', 1)[0]))
    for row, (expected, got) in enumerate(zip_longest(ordered, actual), 1):
        if got != expected:
            pattern = ''.join('X' if lost else '.' for lost in losses)
            sys.exit(f'loss pattern {pattern}, row {row}: expected {expected!r}, got {got!r}')
    return actual


def check_staggered(binary, work):
    traces = []
    for lead, dropped in ((55, (3, 4)), (45, (5, 6))):
        losses = tuple(seq in dropped for seq in range(1, WINDOW + 1))
        rows = check_trace(binary, work / 'schedule', losses, lead)
        trace = work / f'{lead}.csv'
        trace.write_text('\n'.join(rows) + '\n', encoding='ascii')
        traces.append(trace)

    supervisor = Path(__file__).with_name('supervisor.py')
    decisions = subprocess.check_output(
        [sys.executable, supervisor, *traces], text=True, timeout=5,
    ).splitlines()
    uses = [line.split()[1] for line in decisions if line.endswith(' decision=USE')]
    expected = [
        'range#1', 'odometry#1', 'range#2', 'odometry#2', 'odometry#3',
        'odometry#4', 'range#8', 'range#9', 'range#10', 'odometry#10',
    ]
    milestones = [
        '355000000 odometry#4 on_time range=degraded odometry=healthy decision=USE',
        '645000000 range#7 on_time range=degraded odometry=degraded decision=IGNORE',
        '645000000 range#7 recovered range=healthy odometry=degraded decision=IGNORE',
        '745000000 range#8 on_time range=healthy odometry=degraded decision=USE',
        '855000000 odometry#9 on_time range=healthy odometry=degraded decision=IGNORE',
        '855000000 odometry#9 recovered range=healthy odometry=healthy decision=IGNORE',
    ]
    observed = [row for row in decisions if row in milestones]
    if uses != expected or len(decisions) != 26 or observed != milestones:
        sys.exit('staggered burst: unexpected supervisor decisions\n' + '\n'.join(decisions))
    print(f'PASS staggered dual-sensor bursts ({len(decisions)} decisions, {len(uses)} USE)')


def main(binary):
    events = recoveries = 0
    with TemporaryDirectory() as directory:
        work = Path(directory)
        for losses in product((False, True), repeat=WINDOW):
            rows = check_trace(binary, work / 'schedule', losses, 55)
            events += len(rows)
            recoveries += sum(',recovered,' in row for row in rows)
        print(f'PASS transition oracle ({2 ** WINDOW} loss patterns, '
              f'{events} events, {recoveries} recoveries)')
        check_staggered(binary, work)


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('usage: transition-check.py PROFILE_REPLAY_BINARY')
    main(Path(sys.argv[1]).resolve())
