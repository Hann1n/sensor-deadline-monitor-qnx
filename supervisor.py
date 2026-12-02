"""Demonstrate which monitor observations a consumer can use, without controlling a robot."""

from contextlib import ExitStack
from heapq import merge
import os
from pathlib import Path
import subprocess
import sys


SENSORS = ('range', 'odometry')


def tagged(source, stream):
    for line in stream:
        yield f'{source},{line}'


def decide(health, line):
    source, observed, sequence, event, state, _ = line.rstrip('\n').split(',')
    if source not in health or state not in ('healthy', 'degraded'):
        raise ValueError('invalid monitor name or health')
    if int(observed) < 0 or int(sequence) < 0:
        raise ValueError('invalid observation timestamp or sequence')
    health[source] = state
    use = event == 'on_time' and state == 'healthy'
    return (f'{observed} {source}#{sequence} {event} '
            f'range={health["range"]} odometry={health["odometry"]} '
            f'decision={"USE" if use else "IGNORE"}')


def supervise(lines):
    health = dict.fromkeys(SENSORS, 'unknown')
    for line in lines:
        print(decide(health, line), flush=True)


def capture(sensors):
    from selectors import EVENT_READ, PollSelector
    from time import CLOCK_MONOTONIC, clock_gettime_ns

    # The outer watchdog owns the whole group, including each shell's descendants.
    health = dict.fromkeys(SENSORS, 'unknown')
    with ExitStack() as stack:
        ready = stack.enter_context(PollSelector())
        children = []
        pending = {}
        result = 0
        for source, command, path in sensors:
            raw = stack.enter_context(path.open('wb'))
            process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
            stack.enter_context(process.stdout)
            children.append((source, process))
            ready.register(process.stdout, EVENT_READ, (source, raw))
            pending[source] = b''
        while ready.get_map():
            for key, _ in ready.select():
                source, raw = key.data
                chunk = os.read(key.fd, 4096)
                if not chunk:
                    ready.unregister(key.fileobj)
                    if pending[source]:
                        print(f'{source}: unterminated monitor row', file=sys.stderr)
                        result = 1
                    continue
                raw.write(chunk)
                raw.flush()
                *lines, pending[source] = (pending[source] + chunk).split(b'\n')
                for line in lines:
                    try:
                        decision = decide(health, f'{source},{line.decode("ascii")}')
                    except ValueError as exc:
                        print(f'{source}: invalid monitor row: {exc}', file=sys.stderr)
                        result = 1
                        continue
                    print(f'{clock_gettime_ns(CLOCK_MONOTONIC)} {decision}', flush=True)
        for source, process in children:
            code = process.wait()
            if code:
                print(f'{source}: sensor pipeline exit={code}', file=sys.stderr)
                result = result or (code if code > 0 else 128 - code)
        return result


def main():
    if len(sys.argv) == 1:
        supervise(sys.stdin)
    elif len(sys.argv) == 4 and sys.argv[1] == '--live':
        return capture([
            (source, ['sh', 'native-check.sh', '--sensor', profile, loc], Path(loc) / 'events.csv')
            for source, profile, loc in zip(SENSORS, ('stall', 'steady'), sys.argv[2:])
        ])
    elif len(sys.argv) == 3:
        with ExitStack() as stack:
            inputs = [tagged(name, stack.enter_context(open(path, encoding='ascii')))
                      for name, path in zip(SENSORS, sys.argv[1:])]
            supervise(merge(*inputs, key=lambda line: int(line.split(',', 2)[1])))
    else:
        sys.exit('usage: supervisor.py [RANGE_CSV ODOMETRY_CSV | --live STALL_DIR STEADY_DIR]')


if __name__ == '__main__':
    sys.exit(main())
