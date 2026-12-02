# Sensor Deadline Monitor for QNX
A robot can keep publishing wheel odometry while a range sensor falls silent. Which input can its supervisor still trust? This prototype gives each sensor its own monitor process, channel, sequence deadlines and health state. The sender supplies synthetic heartbeats. The receiver timestamps observations on the same monotonic clock and wakes on a kernel receive timeout even during silence. A supervisor shows which synthetic observations a downstream consumer can use, either by replaying host fixtures or by receiving events directly on a QNX guest. The demo has no actuator connection.

## Judge walkthrough

Run `python3 judge-demo.py` from this directory with Python 3 and a C11 compiler (`cc`). It builds the host classifier replay in a temporary directory, replays the existing sustained-dropout comparison, then consumes the resulting supervisor decisions. [Expected synthetic walkthrough](evidence/judge-demo.txt)

- At **300 ms**, the first range deadline miss makes the range sample unavailable. Between the miss and recovery, isolated odometry adds **four ticks** while the fail-together baseline holds at three.
- At **750 ms**, the third qualifying range heartbeat and the recovery marker both receive `IGNORE`. Range remains unavailable at **760 ms** as the next odometry heartbeat advances both counters.
- At **850 ms**, the first subsequent range `USE` makes `sample#9` available. At the end, isolated odometry has **10 ticks** and fail-together has **6**, from the same supervisor records.

A tick counts one accepted synthetic odometry heartbeat. Range samples are identified by sequence number. The walkthrough uses virtual host time and reports no physical distance or pose. See [QNX target acceptance](#qnx-target-acceptance) for guest IPC and timing checks.

### Additional host checks

1. Run `sh check.sh` on a host with a C11 compiler, Python 3 and the address and undefined-behavior sanitizers.
2. Read [the mixed trace](evidence/mixed.csv). Sequence 3 arrives after its deadline, sequence 4 arrives after its grace window, and the third subsequent on-time heartbeat restores healthy status.
3. Run `python3 supervisor.py evidence/stall.csv evidence/steady.csv`. At 200 ms it ignores the range deadline miss. At 250 ms it still uses healthy odometry. Range sequences 5–7 remain ineligible at 450, 550 and 650 ms. The 650 ms recovery marker also gets `IGNORE`. The supervisor uses range again at 750 ms, when sequence 8 arrives healthy. To stream into the supervisor, run `python3 supervisor.py` and prefix each monitor CSV row with `range,` or `odometry,` before writing it to standard input. `sh check.sh` verifies that both decisions appear while the input pipe is still open. The host suite also exercises the paired capture used by the guest runner. Two controlled host processes stay open until the test sees their live decisions. The test checks both raw traces and the propagated producer exit status.

## Host policy comparison

Run `sh check.sh` to reproduce the JSON comparison results. The comparison sends ten scheduled heartbeats per sensor through the compiled replay and feeds the resulting traces to the production supervisor. The fail-together baseline applies the same supervisor decisions, then suppresses any remaining `USE` while either stream has a degraded health state. Both policies treat startup with an unknown peer the same way.

| Range input | Odometry used, isolated / fail-together | Range observations used by either policy | Range recovers / next usable heartbeat (virtual ms) |
| --- | --- | --- | --- |
| All heartbeats present | 10 / 10 | 10 of 10 received | — |
| Drop sequence 3 | 10 / 8 | 6 of 9 received | 550 / 650 |
| Drop sequences 3 through 5 | 10 / 6 | 4 of 7 received | 750 / 850 |

During range degradation, isolation preserves two healthy odometry observations in the short dropout and four in the sustained dropout. Both policies ignore all three on-time range observations that qualify the stream for recovery. These counts show differences in supervisor policy under deterministic virtual time. QNX scheduling, IPC latency and physical sensor behavior require target evidence.

## Host transition audit

`sh check.sh` also runs the C profile replay against every on-time/drop pattern in a ten-heartbeat window. The test derives the expected events from consecutive runs of received or dropped heartbeats and compares every ordered CSV field, including nanosecond timestamps and sender-field presence. After a loss, all three qualifying observations remain ineligible, and a new deadline miss resets the recovery count.

A paired trace drops range sequences 3–4 and odometry sequences 5–6. The production supervisor uses either sensor while that sensor is healthy, ignores the qualifying observations and recovery markers, and resumes use on each sensor's next healthy observation. The host suite reports the number of tested patterns and events. Each replay exercises the shared C classifier with virtual time.

The nanosecond replay in `check.sh` also matches all five CSV fields across a 21-event trace with valid heartbeats arriving out of sequence. A packet at the deadline is late. A packet one nanosecond before grace expires is late, while packets at and one nanosecond after expiry are stale. The trace checks timer-before-packet ordering at equality, retains sender timestamps through duplicates, and requires three distinct on-time arrivals after the latest miss. The third arrives at 750 ms and emits the recovery marker. This test uses host virtual time.

## Reproduce the Linux x86-64 host check

Run from this directory with Docker. The pinned GCC image includes Python 3. The run mounts the candidate read-only, disables container networking and uses temporary files inside the container.

```sh
docker run --rm --init --network none --platform linux/amd64 \
  --mount "type=bind,src=$PWD,dst=/candidate,readonly" --workdir /candidate \
  docker.io/library/gcc@sha256:a689e29bc3adf4663ef9a141d23081252764d1319c63f591a027bd6fd676f4c1 \
  sh -ec '
    uname -a
    test "$(uname -s) $(uname -m)" = "Linux x86_64"
    cat /etc/os-release
    readlink -f /bin/sh
    cc --version
    python3 --version
    for script in check.sh guest-run.sh native-check.sh native-self-build-check.sh; do sh -n "$script"; done
    status=0
    error=$(sh native-check.sh 2>&1) || status=$?
    test "$status" -eq 2
    test "$error" = "QNX OS 8.x target required"
    echo "PASS native runner requires QNX 8.x"
    sh check.sh
  '
```

The host checks use deterministic fixtures, including the eight-sequence paired profiles and the full capture audit. QNX native evidence requires the target procedure below.

## Profiles and clock rules
The first line of each profile gives the number of expected sequences (1–64). Each subsequent line gives a nondecreasing send offset in milliseconds and a sequence number. Omit a row to simulate silence, repeat a sequence for duplicates or delay its offset for lateness. Up to 128 sends are supported through the last grace boundary. Sequence N has deadline N × 100 ms from a common per-monitor start. Equality with the deadline counts as late; equality with deadline + 50 ms counts as missing. Three on-time observations after the latest deadline miss restore healthy status. An empty send schedule exercises complete silence.

CSV fields are observation time (ns), sequence, event, health, sender time (ns). Receiver-driven timer events have an empty sender time. The monitor flushes each row so a consumer can read a deadline alarm while the sensor is still stalled. Host traces use virtual time from zero. Guest traces use observed CLOCK_MONOTONIC values. Real scheduling delay can change classifications. Separate processes isolate health state, while CPU starvation can still affect both.

## QNX target acceptance
Build from an initialized QNX SDP 8.0 shell for an x86-64 QEMU guest. Save the build transcript and compiler version alongside the target evidence.

```sh
qcc -Vgcc_ntox86_64 -std=gnu11 -Wall -Wextra -Werror monitor.c -o monitor
qcc -Vgcc_ntox86_64 -std=gnu11 -Wall -Wextra -Werror sender.c -o sender
qcc -Vgcc_ntox86_64 -std=gnu11 -Wall -Wextra -Werror watchdog.c -o watchdog
```

Copy all three binaries, native-check.sh, supervisor.py, profiles/ and expected.csv into the same directory on a QNX OS 8.x guest. The guest needs the [QNX SDP 8.0 target Python 3 utility](https://qnx.com/developers/docs/relnotes8.0/com.qnx.doc.release_notes/topic/8.0.3_prod_release_notes/8.0.3_target_side_utilities.html) `com.qnx.qnx800.target.utils.python3` on its path with POSIX pipes available. The guest policy must permit creation of a public channel and a local side-channel connection. From that directory run:

```sh
sh native-check.sh trial-results
```

The runner requires a new output directory. In each of three trials it runs the mixed case, then opens two monitor pipes for the concurrent range stall and steady odometry cases. Both profiles run through sequence 8. Range drops sequences 2–4, returns with three on-time recovery observations at sequences 5–7, and emits its first usable post-recovery observation at sequence 8. The supervisor consumes complete rows as the pipes become readable, records each decision with its guest monotonic timestamp, and preserves the original monitor bytes in the sensor's `events.csv`. The pair directory holds `decisions.log`, `supervisor.stderr` and the watchdog exit status. Each sensor directory holds the channel endpoint, sender output and errors, process statuses, and classification comparison. A successful guest capture requires zero process exits and all nine ordered traces to match the expected event classifications. The host suite exercises the paired capture with controlled producers. It runs the full capture audit on host-generated replays with separate monitor starts and controlled decision timestamps. QNX guest compilation, native IPC, and target timing remain unverified.

[Official hackathon rules](https://qnx.devpost.com/rules) · [QNX TimerTimeout](https://www.qnx.com/developers/docs/8.0/com.qnx.doc.neutrino.lib_ref/topic/t/timertimeout.html) · [MsgReceive](https://www.qnx.com/developers/docs/8.0/com.qnx.doc.neutrino.lib_ref/topic/m/msgreceive.html)

### Bounded capture and timestamp audit
Each profile line, including the last, ends with a newline. The watchdog gives each mixed run and each paired run 12 seconds of CLOCK_MONOTONIC time. It terminates the process group on failure, timeout, or handled cancellation. Exit 124 identifies a timeout. The verdict records failed capture or `CAPTURE COMPLETE`. If a run is interrupted, the bundle retains the bytes captured up to that point.

Copy trial-results back to this project and run `python3 assess.py trial-results`. Preserve its output and exit code. The audit verifies all raw classifications, send schedules, IPC delays, and deadline and grace boundaries using integer nanoseconds. The maximum IPC delay and the maximum boundary overshoot must each stay within 25 ms per run. The audit reproduces decisions in their logged arrival order and checks that there is exactly one decision per raw row. Each pair must capture the range sequence-2 alarm within 25 ms of its observation and before the observed sequence-4 missing event. The two inclusive 25 ms limits on deadline-to-observation and observation-to-decision capture bound the initial deadline-to-consumer withdrawal at 50 ms in accepted captures. The audit requires at least one healthy odometry `USE` decision with range degraded. The odometry observation must follow the raw range alarm observation, and its `USE` decision must be captured after the supervisor processes the alarm. Both must occur before the observed sequence-4 missing event.

The audit also requires the three on-time range observations at sequences 5–7 and the sequence-7 recovery marker to receive `IGNORE`. The first healthy range observation after the marker, sequence 8, must receive `USE`. Each of those five range decisions has a 25 ms observation-to-capture budget. At least one healthy odometry `USE` with range degraded must be observed at or after the first qualifying range observation and captured after its `IGNORE` decision, before the observed recovery marker. The marker and third qualifying observation can share an observation timestamp. Both monitors and the supervisor use the same guest CLOCK_MONOTONIC clock. In both phases, the audit counts only odometry decisions captured within 25,000,000 ns of observation, inclusive. The audit prints the alarm delay and odometry counts for both phases before issuing the final result. The host suite checks each phase at 25,000,000 ns and 25,000,001 ns using replay fixtures. QNX 8 timing remains unverified.

### One-command guest run
On a QNX SDP 8 build host with POSIX process groups and Python 3, initialize the x86-64 environment. Prepare a running QNX 8 x86-64 guest with the QNX target Python utility, native-check.sh utilities, a writable executable /tmp, and SSH/SFTP enabled. Set up a known-host entry and working noninteractive SSH authentication. A host alias can specify a forwarded SSH port. From the host run `sh guest-run.sh GUEST_ALIAS NEW_RESULTS_DIRECTORY`. The command compiles the three native programs, stages a private directory on the guest, runs the nine checks and audits the downloaded traces.

The new local directory holds the verbose compiler log, binaries, and a log and exit status for each attempted transport stage: `stage`, `upload`, `runner`, and `download`. A staging or upload failure stops the run. After a runner failure the download still collects any available traces, and the runner status takes precedence. The audit runs only after successful capture and download. A successful audit ends with `PASS: all native timing and overlap criteria`. If the guest directory was created, its path in `guest-directory.txt` is available for inspection.

SSH and SCP use one connection attempt with a 10-second connection timeout and five-second server-alive probes, disconnecting after three unanswered probes. A host elapsed-time limit also covers stalls on responsive connections. It gives staging, upload and download 30 seconds each and the native runner 90 seconds. Set `QNX_TRANSPORT_TIMEOUT_SECONDS` to an integer from 1 to 999 to use that limit for each transport stage. The runner keeps its 12-second guest watchdog per capture. A host timeout stops the local transport process group and records exit 124 with a `host elapsed timeout` message in the stage log. Work already running on the guest can continue after the host disconnects. After a runner timeout, the bounded download still attempts to recover traces. The host suite exercises all four stalled transport stages with local command doubles.

### One-command Developer Desktop run

From the candidate source directory on a licensed, running QNX OS 8 Developer Desktop, use the bundled `clang` and a target `python3` with POSIX pipes and monotonic clock support. The target needs the same channel permissions as the prebuilt runner and a writable, executable filesystem for the results. The Desktop supplies an on-target compiler. The `qcc` cross-compiler belongs to the separate SDP build-host workflow. [QNX Developer Desktop toolchains](https://www.qnx.com/developers/docs/qnxeverywhere/com.qnx.doc.qdd/topic/dev_env.html)

```sh
sh native-check.sh --self-build NEW_RESULTS_DIRECTORY
```

The command requires a fresh directory with an existing parent. It checks for QNX 8 before writing and reserves the directory with private permissions. It stages the source, profiles and scripts under `build/`, compiles `monitor`, `sender` and `watchdog` there with `-std=gnu11 -D_QNX_SOURCE -Wall -Wextra -Werror`, and runs the same capture and timestamp audit locally. The command uses the local terminal and filesystem throughout.

Keep `target.txt`, `build/`, `trial-results/`, and the available `stage`, `compiler`, `capture`, and `audit` logs and exit files. Each attempted step writes `STEP.log` and `STEP-exit.txt`. The compiler log includes `clang --version` and verbose builds. A failed step returns its exit status and leaves partial output in place. A successful capture writes `CAPTURE COMPLETE` to `trial-results/verdict`. A successful audit ends with `PASS: all native timing and overlap criteria` in `audit.log` and on standard output.

The host suite verifies rejection on a non-QNX host and exercises the workflow with local command doubles. Actual Developer Desktop compilation, QNX IPC and target timing remain pending.
