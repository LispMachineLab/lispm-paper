# In-process mailbox benchmark: LispM Kernel v0.10.0 versus v0.10.1

This synthetic experiment compares the same mailbox API between two exact public releases. It measures Lisp threads on one Linux host, not Emacs input latency, sidecar IPC, an agent workload, or an architectural upper bound.

| Label | Exact Git commit | Measured implementation |
| --- | --- | --- |
| v0.10.0 | f0353fc66a8683456007d51cdc112abe511dc491 | SBCL concurrency mailbox, backed by a semaphore |
| v0.10.1 | 1a4d0fa7d8286acc0c846b27f975cd452de51178 | Direct CAS FIFO plus sleeping receivers' futex latches |

The mailbox change is commit `a67bc05`. Apart from documentation, tests, and version/prebuilt pins, the only source change between releases that affects this test is in `src/csp.lisp`. The runner checks the worktrees' tag resolution, commit and tracked cleanliness before timing. On the tested SBCL build the new mailbox selected the native futex ABI; the runner stops if it does not. This is not the Darwin/Intel or other compatibility polling path.

## Reproduce

Use Linux, a threaded SBCL with the native futex symbols (the original used Debian's `SBCL 2.5.2.debian`) and Python 3.8 or later. The benchmark has no network access or private input after the public checkouts are obtained.

```sh
git clone https://github.com/LispMachineLab/lispm-kernel.git repos
git -C repos worktree add --detach old f0353fc66a8683456007d51cdc112abe511dc491
git -C repos worktree add --detach new 1a4d0fa7d8286acc0c846b27f975cd452de51178
python3 run.py --sbcl "$(command -v sbcl)" --sbcl-home /path/to/sbcl/lib/sbcl \
  --cpus 0,1,2,3,4,5 --rounds 12 --output rerun
```

Replace the SBCL home with the SBCL package's runtime directory (Debian commonly puts it at `/usr/lib/sbcl`), and change or omit `--cpus` if needed. Record any change to platform, Lisp, affinity or workload. Use a fresh named output directory. Output caches are regenerable and not part of the artifact.

## Method

- **Ping-pong:** one initiator and one responder exchange 12,000 sequential integer request/echo round trips in the same SBCL process. Both endpoints validate the exact sequence value for every item, so a wrong or missing response fails the trial. No requests are deliberately pipelined. RTT begins immediately before send and ends after the reply is received; the overall ping-pong timer also includes the loop's correctness checks. Receiver startup and thread join are outside the timed window.
- **Fan-in:** four sender threads each send 50,000 integers, for 200,000 total, to one receiving thread. Each integer reversibly encodes a producer and a sequence index. The receiver verifies all expected indices in order within each producer; it does not impose a total order between producers. The timer starts just before releasing the shared sender start gate and ends at the last validated dequeue. All sender joins and the final empty-mailbox check must pass. The raw data separately report when each producer finished sending, which can be after its final item was consumed.
- **Paired trials:** 12 rounds, each with one fresh process per version. Odd pairs run older version first; even pairs run newer first. All runs are serial. The runner first exercises each version once to populate build caches, discarding these outputs. Inside each measured process it warms up with 2,500 ping-pong exchanges and 4 × 8,000 fan-in messages, respectively, then runs a full GC before each measured workload. Ping-pong precedes fan-in in every process. Thread creation, cache compilation and app startup are not part of scenario wall times.
- **Clock:** Linux `clock_gettime(CLOCK_MONOTONIC)` via SBCL, recorded in nanosecond units; this is not a claim of nanosecond timing accuracy. An exploratory pilot used SBCL's generic wall clock, which produced zero-valued RTT samples because of coarse ticks. Its timings were excluded before repeating the full design with the native monotonic clock. CPU time and SBCL GC counter deltas are supplementary diagnostics.
- **Summary:** across-run medians/IQRs are computed across all twelve runs per version using inclusive quartiles. RTT percentiles within one run use nearest ranks (and ordinary median). The reported RTT distributions are across the per-run summary values, not independent draws from all round trips. Paired percentages are calculated within each round as (new/old − 1) × 100 and summarized across all rounds. No timed trial was dropped. No confidence or universality claim is made.

## Files

- `bench.lisp`, `run.py`: harness and orchestrator.
- `metadata.json`: environment, affinity, executable version, precise workload, and revisions.
- `trials.jsonl.xz`: all 24 process records, including every individual ping-pong RTT in order and every producer's finish time.
- `trials.csv`: one row per process, plus the corresponding latency summaries, for convenient inspection of pairing and order.
- `summary.json`: descriptive statistics (all 24 rows).

The machine was a cloud-shared AMD EPYC 9V74 x86-64 Linux host, not dedicated bare metal. CPU placement was limited to six logical CPUs; scheduler noise, power state, cache topology and other jobs were not independently controlled. A high fan-in backlog and a single parked responder stress different paths. Changes in one workload cannot be generalized to the other. This artifact includes no new GUI, TLS, or credit-sink benchmark.

For the CSV projection after a rerun, use `python3 make_csv.py rerun`.

## Result on this host

| Metric | v0.10.0 median [IQR] | v0.10.1 median [IQR] |
| --- | ---: | ---: |
| 12,000 round trips: wall time | 172.57 [167.64, 180.25] ms | 176.42 [167.54, 181.79] ms |
| Run median round-trip time | 12.81 [12.73, 12.91] μs | 13.05 [12.98, 13.09] μs |
| Run p99 round-trip time | 40.03 [36.22, 44.36] μs | 35.68 [34.96, 52.21] μs |
| 200,000 fan-in messages: wall time | 42.61 [41.61, 44.75] ms | 30.43 [28.88, 32.48] ms |
| Fan-in throughput | 4.69 [4.47, 4.81] M msg/s | 6.58 [6.16, 6.93] M msg/s |

Median paired change in wall time was +1.89% for ping-pong and −29.73% for fan-in. In one paired run fan-in regressed by 62.90%; all runs are retained. The results support lower typical elapsed time for this fan-in workload on this host. They do not establish improved sequential exchange latency or a general latency guarantee.
