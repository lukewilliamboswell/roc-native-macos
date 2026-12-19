Done by a second agent inside this worktree (`spike/models/`); I read its `check.sh` and the output of its last full run, and checked the files it names. What follows is its result, with what I confirmed myself marked.

**Setup.** `npm install @informalsystems/quint@0.35.0` in `spike/models` (`quint --version` prints `0.35.0`; 42 MB of `node_modules`, ignored by a `.gitignore` there). No JVM was needed for `typecheck`, `test` or `run`; `quint verify` was not used. Quint's simulator runs a native evaluator it keeps in `~/.quint`, outside the worktree: it was already on this machine, so nothing was fetched, but on a clean machine Quint downloads it on first use.

**The trace.** With `BENCH_TRACE=<file>` the bench host records one line a transition, `seq action job cause arg thread`: `submit admit park wake resume mint use use_end refuse drop release stop_requested stopped faulted finished`. A record is one atomic add and a store into memory reserved up front, written to the file at exit, so nothing is dropped under load unless the reservation (8 million records) runs out, which it reports. The agent added three actions (`use`, `use_end`, `refuse`), the allocation count on `finished`, and wake lines in `scenarios/wake.zig`, then rebuilt `bench-ws` and `bench-pinned`; the trace points are a flag check when tracing is off. The bench table above was measured before that rebuild.

**The model.** `spike/models/worker_wait.qnt` (1,063 lines): each job's phase (idle, submitted, running, parked with its cause, ending, finished), thread, outcome and stop request; each slot free, live or dropped with its generation; which job each busy thread runs. One action a log line. Invariants, all in `allInvariants`: a parked job holds no thread (`invParkedHoldsNoThread`); a thread runs one job and a job is on one thread (`invOneThreadOneJob`); a resource is released once (`invReleasedOnce`); no use after release (`invNoUseAfterRelease`); a finished job leaves no handle and no allocation (`invEndedLeavesNothing`); no lost wake (`invNoLostWake`); one outcome a job (`invOneOutcome`).

**The check** (`spike/models/check.sh`, 12 min 11 s, `check: ok`; I read its output):

- `quint typecheck`: ok. `quint test`: 31 passing: 10 witness runs (among them wake before park, a parked job stopped, the last drop while the operation is parked), 13 runs that must be refused, 8 in which a deliberately broken action reaches a state an invariant rejects. `quint run --invariant=allInvariants --max-samples=5000 --max-steps=80`: no violation found.
- The logs, each validated twice: by the converter's own state machine (`trace_to_run.py`), and by `quint test` on the `run` the converter writes, `.then()` by `.then()`, with every invariant checked after every step.

| Log (benches 1, 2, 6, 7; 200 jobs unless said) | Lines | Converter | Quint |
|---|---:|---|---|
| crawl, coroutines / threads | 2,400 / 2,400 | accepted | whole log, 12.4 s / 12.2 s |
| crawl with sockets, coroutines / threads | 6,000 / 5,200 | accepted | whole log, 59.7 s / 54.3 s |
| wake, work stealing / pinned / threads | 1,367 each | accepted | whole log, 6.0 / 6.2 / 7.7 s |
| stop, coroutines / threads | 8,491 / 8,491 | accepted | whole log, 231 s / 219 s |
| handles, 40 jobs, 20 rounds, coroutines / threads | 4,841 / 4,761 | accepted | whole log, 24.0 s / 21.1 s |
| handles, 200 jobs, 2,000 rounds, coroutines / threads | 58,521 / 58,121 | accepted | not in this run |

  The agent reports that Quint validated the two full-size handles logs whole in an earlier manual run (46 of 46 and 45 of 45 chunks, about 320 s each); those logs were not kept and I did not see that run. `QUINT_FULL=1 check.sh` is the path for it and was not run.

- Teeth: six logs with one line changed (a wake removed, a release repeated, a step logged by another thread, a stop request removed, a use after the release, a job finishing with 3 allocations) were each rejected by the converter and by Quint at the same line.

**Rejected traces.** None of the real logs was rejected, on coroutines or on threads, so there is no case where code or model had to be judged wrong, and no rule was loosened to make a log pass (one was tightened: a job's own drop needs no operation in flight). The agent found the missing trace points by reading the code before it produced a log, so there is no before-and-after rejection for those. The hard orders do occur in the validated logs: in each stop log, 800 drops from outside the job, 200 of them with the operation in flight and released later after `use_end`; 400 stops of parked jobs; in the socket crawl, 200 parks for a close after the stop was requested; and all 5,504 `finished` lines carry zero allocations left.

**What this does not show.**

- A wake before its park never happened in any log (0 in all three wake logs); the sticky gate is exercised by the model's tests only.
- Sleep, timer, socket, close, connect and queue waits log no wake, so "no lost wake" is checked for gates, swaps and stops only.
- Allocations are a count at the end, not a trace.
- Lines are in the order the threads logged them, not a linearization. A use logged just after a racing drop from outside would be rejected though the host was right; it did not occur.
- Benches 4, 9 and 10 have wakes with no trace point (`park.zig`, `stack.zig`, `stream.zig`) and were not validated.
- The model is of the bench host. The real host's worker (`host/Workers.swift` with `host/zig/src/zl.zig`) logs nothing and was not validated; whether its existing observation path could carry these lines without dropping any under load was not looked at.

**Limits of `.then()`.** A flat chain passes at 60 steps and fails at 100 (the native evaluator's JSON reader: `recursion limit exceeded`; from about 2,000 Node's own stack). The converter writes a balanced tree of 16-step runs instead, which had no depth limit up to 32,000 steps. Memory is the real limit: one `quint test` keeps every state, about 5 KB a job or slot record a step (2,400 steps of 200 records: 2.5 GB; 2,000 steps of 1,000 records: out of memory), so a log is cut into chunks of 100 to 2,000 steps joined at seam states, and a corrupted seam is rejected at either end. Rate: about 200 steps a second with 200 jobs and no slots, about 35 with 800 slots. A Quint crash is reported as no verdict, never as a pass.

**Trace overhead on bench 1** (`BENCH=crawl BENCH_N=10000 BENCH_HOLD_MS=1000`, five runs each way, alternated, on a machine with a load average near 5): time to park all 10,000, 48.5 ms without and 48.5 ms with; all awake, 4.28 ms and 4.97 ms; cancel-all, 3.38 ms and 3.97 ms; memory a waiter, 20.69 KiB and 20.74 KiB. The trace of one run is 120,000 lines, 4.3 MB.
