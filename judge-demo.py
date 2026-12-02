"""Show a read-only consumer's progress through the host replay range dropout."""

from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from compare import (
    ODOMETRY_OFFSET_MS, SUSTAINED_DROPOUT, fail_together_allows, paired_decisions, replay,
)


def show_journey(decisions):
    range_sample = 'unavailable'
    isolated = fail_together = 0
    print('HOST REPLAY | Virtual time, synthetic sensor heartbeats')
    print('Range samples show sequence IDs. Each used odometry heartbeat adds one tick of synthetic progress.')
    print('Range heartbeats 3 through 5 are omitted. The fail-together baseline pauses while either sensor is degraded.')
    print()
    print('                                       Monitor   Supervisor   Consumer      Odometry ticks')
    print('Time     Sensor       Event            range     decision     range sample  isolated fail-together')
    for line in decisions:
        observed, source, event, range_health, odometry_health, decision = line.split()
        sensor, sequence = source.split('#')
        health = range_health.split('=', 1)[1]
        action = decision.split('=', 1)[1]
        if health == 'degraded':
            range_sample = 'unavailable'
        if action == 'USE':
            if sensor == 'range':
                range_sample = f'sample#{sequence}'
            elif sensor == 'odometry':
                isolated += 1
                fail_together += fail_together_allows(range_health, odometry_health)
        milliseconds = int(observed) // 1_000_000
        print(f'{milliseconds:3} ms   {source:<12} {event:<16} {health:<9} {action:<12} '
              f'{range_sample:<13} {isolated:>8} {fail_together:>13}')


def main():
    source = Path(__file__).resolve().with_name('profile-replay.c')
    with TemporaryDirectory() as directory:
        work = Path(directory)
        binary = work / 'profile-replay'
        subprocess.run(['cc', '-std=c11', '-Wall', '-Wextra', '-Werror', source, '-o', binary], check=True)
        odometry = replay(binary, work, 'odometry', ODOMETRY_OFFSET_MS)
        show_journey(paired_decisions(binary, work, odometry, SUSTAINED_DROPOUT))


if __name__ == '__main__':
    main()
