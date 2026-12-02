"""Audit exported QNX guest runs with integer nanosecond arithmetic."""
import csv
import sys
from pathlib import Path
from supervisor import SENSORS, decide

MS = 1_000_000
DEMO_TIMING_BUDGET_NS = 25 * MS


def verify(condition, message):
    if not condition:
        raise ValueError(message)


def timing(trace, start, profile):
    inputs = profile.read_text().splitlines()
    count = int(inputs[0])
    schedule = iter(tuple(map(int, line.split())) for line in inputs[1:])
    last = start
    bounds = {}
    last_packet = None
    metrics = {"max_ipc_ns": 0, "max_timer_overshoot_ns": 0}
    for at, seq, event, health, sent in csv.reader(trace):
        at, seq = int(at), int(seq)
        verify(last <= at and 1 <= seq <= count, "timestamp or sequence out of range")
        last = at
        deadline = start + seq * 100 * MS
        grace = deadline + 50 * MS
        if event in ("deadline_missed", "missing"):
            boundary = deadline if event == "deadline_missed" else grace
            verify(at >= boundary and not sent, "timer before boundary or sender present")
            metrics["max_timer_overshoot_ns"] = max(metrics["max_timer_overshoot_ns"], at - boundary)
        elif event == "recovered":
            verify(last_packet == (at, seq, int(sent)), "recovery without matching packet")
        else:
            planned, expected_seq = next(schedule)
            sent = int(sent)
            verify(seq == expected_seq and start + planned * MS <= sent <= at,
                   "sender order, schedule or observation time mismatch")
            last_packet = (at, seq, sent)
            windows = {"on_time": at < deadline, "late": deadline <= at < grace,
                       "stale": grace <= at, "duplicate": True}
            verify(windows.get(event, False), "classification outside time window")
            metrics["max_ipc_ns"] = max(metrics["max_ipc_ns"], at - sent)
        bounds[(seq, event)] = at
    verify(next(schedule, None) is None, "missing packet")
    for metric, value in metrics.items():
        verify(value <= DEMO_TIMING_BUDGET_NS,
               f"timing budget exceeded: {metric}={value} ns (max {DEMO_TIMING_BUDGET_NS} ns)")
    return bounds, metrics


def assess(root):
    target = (root / "target.txt").read_text().split()
    verify(len(target) > 2 and target[0] == "QNX" and target[2].split(".")[0] == "8",
           "QNX OS 8.x guest identity required")
    audit_capture(root)
    print("PASS: all native timing and overlap criteria")


def audit_capture(root):
    verify((root / "verdict").read_text().strip() == "CAPTURE COMPLETE", "incomplete run")
    profiles = Path(__file__).resolve().parent / "profiles"
    for n in range(1, 4):
        runs = {}
        raw = {}
        for name in ("mixed", "steady", "stall"):
            loc = root / f"{name}-{n}"
            status = (loc / "status").read_text().splitlines()
            keys = ["sender_exit", "monitor_exit", "shell_exit"]
            if name == "mixed":
                keys.append("watchdog_exit")
            for key in keys:
                verify([line for line in status if line.startswith(f"{key}=")] == [f"{key}=0"],
                       f"{loc.name}: invalid {key}")
            pid, chid, start = map(int, (loc / "endpoint").read_text().split())
            verify(f"monitor_pid={pid}" in status and chid >= 0, "endpoint mismatch")
            expected = (profiles.parent / "expected.csv" if name == "mixed" else profiles / f"{name}.expected")
            lines = (loc / "events.csv").read_text().splitlines()
            verify([",".join(row[1:4]) for row in csv.reader(lines)] == expected.read_text().splitlines(), "event mismatch")
            raw[name] = lines
            runs[name], metrics = timing(lines, start, profiles / name)
            print(n, name, *[f"{k}={v}" for k, v in metrics.items()])
        verify(overlaps(runs["steady"], runs["stall"]), "no healthy packet during observed stall")
        pair = root / f"pair-{n}"
        status = (pair / "status").read_text().splitlines()
        verify([line for line in status if line.startswith("watchdog_exit=")] == ["watchdog_exit=0"],
               f"{pair.name}: unsuccessful capture")
        alarm_delay, stall_uses, recovery_uses = paired_decisions(
            (pair / "decisions.log").read_text().splitlines(),
            {"range": raw["stall"], "odometry": raw["steady"]}, runs["stall"])
        print(n, "pair", f"live_alarm_delay_ns={alarm_delay}",
              f"odometry_uses_during_stall={stall_uses}",
              f"odometry_uses_during_recovery={recovery_uses}")


def paired_decisions(records, raw, stall):
    streams = {name: iter(rows) for name, rows in raw.items()}
    health = dict.fromkeys(SENSORS, "unknown")
    alarm = stall[2, "deadline_missed"]
    silence_end = stall[4, "missing"]
    recovery_start = stall[5, "on_time"]
    recovery_end = stall[7, "recovered"]
    required_range = {
        (5, "on_time"): "IGNORE",
        (6, "on_time"): "IGNORE",
        (7, "on_time"): "IGNORE",
        (7, "recovered"): "IGNORE",
        (8, "on_time"): "USE",
    }
    previous = 0
    alarm_delay = None
    recovery_started = False
    stall_uses = recovery_uses = 0
    for record in records:
        captured, decision = record.split(" ", 1)
        observed, label, event, _ = decision.split(" ", 3)
        captured, observed = int(captured), int(observed)
        source, seq = label.split("#", 1)
        verify(source in streams, "unknown decision stream")
        row = next(streams[source], None)
        verify(row is not None and decision == decide(health, f"{source},{row}"),
               "live decision differs from raw stream")
        verify(max(previous, observed) <= captured, "invalid decision timestamp")
        previous = captured
        action = decision.rsplit("=", 1)[1]
        if source == "range":
            key = (int(seq), event)
            if key == (2, "deadline_missed") and captured < silence_end:
                alarm_delay = captured - alarm
                verify(alarm_delay <= DEMO_TIMING_BUDGET_NS,
                       f"range decision timing budget exceeded for {label} {event}")
            expected = required_range.pop(key, None)
            if expected is not None:
                verify(action == expected, f"incorrect range decision for {label} {event}")
                verify(captured - observed <= DEMO_TIMING_BUDGET_NS,
                       f"range decision timing budget exceeded for {label} {event}")
                if key == (5, "on_time"):
                    recovery_started = True
        elif (action == "USE" and health["range"] == "degraded"
              and captured - observed <= DEMO_TIMING_BUDGET_NS):
            if alarm_delay is not None and alarm < observed <= captured < silence_end:
                stall_uses += 1
            if recovery_started and recovery_start <= observed <= captured < recovery_end:
                recovery_uses += 1
    verify(all(next(rows, None) is None for rows in streams.values()), "missing live decisions")
    verify(not required_range, "missing live range recovery decisions")
    verify(alarm_delay is not None, "range alarm not consumed before sequence-4 missing")
    verify(stall_uses > 0, "no healthy odometry decision during observed range stall")
    verify(recovery_uses > 0, "no healthy odometry decision during observed range recovery")
    return alarm_delay, stall_uses, recovery_uses


def overlaps(steady, stall):
    return any(stall[2, "deadline_missed"] < at < stall[4, "missing"]
               for (seq, kind), at in steady.items() if kind == "on_time")


if __name__ == "__main__":
    try:
        assess(Path(sys.argv[1]))
    except (IndexError, ValueError, OSError, StopIteration, KeyError) as exc:
        sys.exit(f"FAIL: {exc!r}")
