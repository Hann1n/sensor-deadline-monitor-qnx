"""Apply a host elapsed-time limit to one SSH or SCP process group."""

import errno
import os
import signal
import subprocess
import sys


def interrupted(signum, _frame):
    raise SystemExit(128 + signum)


def run(seconds, command):
    try:
        client = subprocess.Popen(command, start_new_session=True)
    except OSError as exc:
        print(exc, file=sys.stderr)
        return 127 if exc.errno == errno.ENOENT else 126

    try:
        for signum in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
            signal.signal(signum, interrupted)
        status = client.wait(timeout=seconds)
    except subprocess.TimeoutExpired:
        print(f'host elapsed timeout after {seconds}s', file=sys.stderr)
        return 124
    finally:
        if client.returncode is None:
            # A transport can have local helpers, such as a ProxyCommand.
            try:
                os.killpg(client.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            client.wait()
    return status if status >= 0 else 128 - status


if __name__ == '__main__':
    sys.exit(run(int(sys.argv[1]), sys.argv[2:]))
