---
title: Sample memory, queue depths and thread CPU time during a capture
area: observatory
kind: feature
size: M
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [models/observe_threads.qnt (new), host/tests/ObserveThreadsModelTests.swift (new), host/observe/ObserveSampler.swift (new), host/observe/Observe.swift, host/observe/ObserveWriter.swift, host/observe/ObserveSchema.swift, host/observe/ObserveSummary.swift, host/workers/Workers.swift, host/effects/Effects.swift, host/interfaces.json, host/PROVENANCE.md, observatory/queries/resources.sql, docs/observatory.adoc, docs/captures.adoc, docs/conventions.adoc]
---

An author can see a leak or a stuck worker in a capture: the process's
memory every 100 ms, split into the Roc heap, the recorder's own buffers and
the rest, how many effects and jobs were waiting, and how much CPU each
thread used. Today the only memory figures are the resident size in the
`ROC_BENCH` panel and the peak a spec's `(stats)` step prints
(`host/driver/Bench.swift`), and a worker job that never
returns shows up only as a spec's 30 second timeout
(`host/driver/Spec.swift`).

## Host work

A thread named `roc-observe-sampler` takes one sample every 100 ms and
queues it into a bounded ring (capacity 1,024 samples, ~102 s of backlog)
for the writer. It never waits, in either mode: a sample that
finds the ring full is dropped and counted (`gaps` row, `measurement_status =
'partial'`), because a sampler that waited would stop sampling exactly when
the writer is behind. The writer inserts queued samples at the start of its
next transaction with the time each was taken. Sampling has its own thread
so that a writer busy with a backlog leaves no hole in `samples`. It runs at
user-initiated quality of service, reads synchronized counters, and takes no lock
that blocks producers.

```sql
CREATE TABLE samples (
    id INTEGER PRIMARY KEY,
    at_ns INTEGER NOT NULL,
    working_set INTEGER NOT NULL,
    private_bytes INTEGER NOT NULL,
    roc_live_bytes INTEGER NOT NULL,
    roc_peak_bytes INTEGER NOT NULL,
    recorder_bytes INTEGER NOT NULL,
    recorder_backlog_bytes INTEGER NOT NULL,
    effects_queued INTEGER NOT NULL,
    workers_running INTEGER NOT NULL,
    threads_live INTEGER NOT NULL,
    gdi_handles INTEGER NOT NULL,
    user_handles INTEGER NOT NULL,
    raster_backlog INTEGER NOT NULL,
    storage_queued INTEGER NOT NULL
);

CREATE TABLE thread_samples (
    sample_id INTEGER NOT NULL REFERENCES samples (id),
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    user_ns INTEGER NOT NULL,
    system_ns INTEGER NOT NULL,
    PRIMARY KEY (sample_id, thread_id)
) WITHOUT ROWID;
```

A `samples` row, at every detail level:

| Column | Source on macOS |
|---|---|
| `working_set` | resident size, from `task_info` with `MACH_TASK_BASIC_INFO`, the call `Bench.residentMB` makes |
| `private_bytes` | physical footprint, from `task_info` with `TASK_VM_INFO` |
| `roc_live_bytes`, `roc_peak_bytes` | the live Roc heap (`07-allocation-totals.md`); 0 before |
| `recorder_bytes`, `recorder_backlog_bytes` | the recorder's buffers and what waits in them |
| `effects_queued` | timers, HTTP transfers, file jobs and port calls in flight |
| `workers_running` | worker slots with a job |
| `threads_live` | threads that recorded and have not exited |
| `gdi_handles`, `user_handles`, `raster_backlog`, `storage_queued` | 0: Windows concepts |

The queue depths (`effects_queued`, `workers_running`, `threads_live`,
`roc_live_bytes`, `roc_peak_bytes`) are updated by the main thread (and worker
post-call accounting outside Roc frames) under a dedicated `Synchronization.Mutex<State>`
(`gauges`, held only for single-integer loads/stores, never across Roc
calls or `Observe` waits), avoiding Thread Sanitizer data races when
`roc-observe-sampler` reads them every 100 ms.

A `thread_samples` row per sample and thread holds the thread's user and
system CPU time. Each thread that registers a `threads` row stores its Mach
thread port (`pthread_mach_thread_np(pthread_self())`), and the sampler
calls `thread_info` with `THREAD_BASIC_INFO` while holding the thread
registry's `Synchronization.Mutex<State>`. A thread unregisters itself under that lock
before exiting (`threads.exited_ns` recorded), so the sampler never calls
`thread_info` on a Mach port whose thread has already exited or been recycled.
The registry lock is taken only on thread creation, thread exit, and every
100 ms by the sampler (never inside `roc_alloc` or across Roc calls).
That needs three symbols in `libSystem` that the catalog lacks:
`_pthread_self`, `_pthread_mach_thread_np` and `_thread_info`, each declared
in apple-oss-distributions (libpthread's `pthread.h`, xnu's
`osfmk/mach/thread_act.defs`), with `host/PROVENANCE.md` updated accordingly.

The exit summary gains its `memory` line: peak resident size, peak
footprint and peak Roc heap. `observatory/queries/resources.sql` is written
for these columns: the trend of each over the session, and how the
footprint splits between the Roc heap, the recorder and the rest.
`workers.sql` reads `thread_samples` and the queue depths as it is.

## Modelling

Quint: `models/observe_threads.qnt` (`module observe_threads_rules`, `const`
bounds, `step = any { nondet ... }` without `lastAction`, `allInvariants`)
models the thread registry against the sampler. Its state is each thread's
place (unregistered, live, exited), the set the sampler may read, and the
rows written. The actions carry the host's names: `registerThread`,
`threadExit`, `sample`, `queueSample`, `writeSamples` and `stop`. The
invariants: the sampler never reads a thread that has left the registry; a
thread gets `exited_ns` exactly once and no `thread_samples` row after it;
samples reach the capture in the order they were taken, each with its own
time; and `sample` never waits on a producer. The witness
`workerExitsDuringSampleTest` interleaves an exit with a sample in flight.
The host test, `host/tests/ObserveThreadsModelTests.swift`, drives the real
registry through the same actions with `thread_info` behind a test seam and
also exercises the 1,024-sample queue overflow drop counter and concurrent
thread exit under Thread Sanitizer.

Worker threads and the sampler take part, so by the rule this machine
would be validated from captures. It is replay only, for the reason the
writer's model is: the registry is part of the recorder, the sampler
never waits and so cannot keep a complete record of itself, and a capture
of the registry would need the registry. Its threaded cases run under
Thread Sanitizer once "Run the host's unit tests under Thread Sanitizer
and Address Sanitizer" lands.

roc-star: none. This issue adds no Roc.

## Tests

The check records the workers app's `draw` spec (`examples/workers` today,
`tests/apps/workers` once it moves) and asserts with `sqlite3`
that `samples` has at least two rows, that `recorder_bytes` is non-zero in
each, and that a `roc-worker-1` thread has `thread_samples` rows whose CPU
time grows. `resources.sql` and `workers.sql` run against it. The job is
real work on a real thread, and nothing outside the process is needed.

## Documentation

- `docs/captures.adoc` gains `samples` and `thread_samples` (reference):
  each column, which Windows columns are 0 here, and that samples are 100
  ms apart, so a shorter spike can be missed.
- `docs/observatory.adoc` gains "Find a leak or a stuck worker" (how-to),
  written against Mandelbrot (`examples/mandelbrot`): record a deep zoom
  and read each worker's CPU time and the queue of waiting bands with the
  `resources` query.
- `docs/conventions.adoc`, "The models" (reference): `models/observe_threads.qnt`, replay only.
- Release notes: "A capture samples memory, queue depths and each
  thread's CPU time."

## Examples

Mandelbrot (`examples/mandelbrot`), the fractal explorer that replaces
`examples/workers`, is the subject of the how-to. No app's code changes,
and nothing is added to a README. If "Replace workers with Mandelbrot, a
fractal explorer" has not landed, this issue ships the reference, and the
how-to is written when both have.

## Decisions

- **Use `thread_info` for per-thread CPU time**: Sample active registered threads from `roc-observe-sampler` via `thread_info(THREAD_BASIC_INFO)` rather than self-reporting via `CLOCK_THREAD_CPUTIME_ID` at record points, so a worker stuck in a tight loop without calling `Observe` still shows rising CPU time.
- **Guard gauges and the thread registry with `Synchronization.Mutex<State>`**: Use `Synchronization.Mutex<State>` rather than raw `os_unfair_lock` for both the sampler gauges and thread registry, matching the host-wide Swift 6 lock discipline from `host-refactor/08`.

## Acceptance Criteria

- [ ] `host/observe/ObserveSampler.swift` samples process memory (`MACH_TASK_BASIC_INFO`, `TASK_VM_INFO`), `Synchronization.Mutex<State>`-synchronized gauges, and registered live thread CPU time (`thread_info`, under the thread registry's `Synchronization.Mutex<State>`) every 100 ms into a bounded 1,024-sample queue, dropping and counting overflow without waiting even under `lossless`.
- [ ] Capture schema records `samples` and `thread_samples`, and `ObserveSummary` adds the `memory` peak summary line; `observatory/queries/resources.sql` runs cleanly under `dqs_dml off` / `dqs_ddl off`.
- [ ] `host/interfaces.json` adds `_pthread_self`, `_pthread_mach_thread_np`, and `_thread_info` with admissible `libSystem` evidence (`apple-oss-distributions` `libpthread` / `xnu`), and `blueprint run build -- host --reproduce` passes for both targets.
- [ ] `models/observe_threads.qnt` passes `quint parse`, `quint typecheck`, `quint test` (`workerExitsDuringSampleTest`), and `quint run --invariant=allInvariants --mbt`; `host/tests/ObserveThreadsModelTests.swift` passes under plain and TSan `blueprint run check -- host-tests`.
- [ ] `examples` stage records `examples/workers`'s `draw` spec and verifies `samples` has `>= 2` rows with `recorder_bytes > 0` and rising `thread_samples` CPU time for `roc-worker-1`, plus clean execution of `resources.sql` and `workers.sql`.
- [ ] `docs/captures.adoc`, `docs/observatory.adoc`, and `docs/conventions.adoc` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- Windows precedent: `host/src/observe/sampler.rs`;
  `host/src/observe/buffer.rs` (`Sample`, `ThreadEntry`, the sample queue);
  `host/src/observe/mod.rs` (`GAUGES`); `observatory/queries/resources.sql`,
  `workers.sql`.
- This repository: `host/interfaces.json` (the evidence recorded for
  `_task_info`).
- https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/thread_act.defs
- https://github.com/apple-oss-distributions/libpthread/blob/main/include/pthread/pthread.h
