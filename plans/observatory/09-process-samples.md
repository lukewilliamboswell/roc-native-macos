---
title: Sample memory, queue depths and thread CPU time during a capture
area: observatory
kind: feature
size: M
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [models/observe_threads.qnt (new), host/tests/ObserveThreadsModelTests.swift (new), host/ObserveSampler.swift (new), host/Observe.swift, host/ObserveWriter.swift, host/ObserveSummary.swift, host/Workers.swift, host/Effects.swift, host/interfaces.json, observatory/queries/resources.sql, docs/observatory.adoc, docs/captures.adoc]
---

An author can see a leak or a stuck worker in a capture: the process's
memory every 100 ms, split into the Roc heap, the recorder's own buffers and
the rest, how many effects and jobs were waiting, and how much CPU each
thread used. Today the only memory figures are the resident size in the
`ROC_BENCH` panel and the peak a spec's `(stats)` step prints
(`host/Bench.swift:194-201`, `:225-229`), and a worker job that never
returns shows up only as a spec's 30 second timeout
(`host/Spec.swift:142-144`).

## Host work

A thread named `roc-observe-sampler` takes one sample every 100 ms and
queues it for the writer. It never waits, in either mode: a sample that
finds its queue full is dropped and counted, because a sampler that waited
would stop sampling exactly when the writer is behind. The writer inserts
queued samples at the start of its next transaction with the time each was
taken. Sampling has its own thread
so that a writer busy with a backlog leaves no hole in `samples`. It runs at
user-initiated quality of service, reads counters and takes no lock a
producer holds.

A `samples` row, at every detail level:

| Column | Source on macOS |
|---|---|
| `working_set` | resident size, from `task_info` with `MACH_TASK_BASIC_INFO`, the call `Bench.residentMB` makes |
| `private_bytes` | physical footprint, from `task_info` with `TASK_VM_INFO` |
| `roc_live_bytes`, `roc_peak_bytes` | the live Roc heap, once "Record Roc allocations per turn and worker job in a capture" lands; 0 before |
| `recorder_bytes`, `recorder_backlog_bytes` | the recorder's buffers and what waits in them |
| `effects_queued` | timers, HTTP transfers, file jobs and port calls in flight |
| `workers_running` | worker slots with a job |
| `threads_live` | threads that recorded and have not exited |
| `gdi_handles`, `user_handles`, `raster_backlog`, `storage_queued` | 0: Windows concepts |

The queue depths are main-thread state (`Host.timers`, `Host.flights`,
`Files.jobs`, `WorkPool.slots`). The main thread copies each into a plain
integer in raw memory when it changes, and the sampler reads those without
a lock. A stale read is off by one change.

A `thread_samples` row per sample and thread holds the thread's user and
system CPU time. Each thread that registers a `threads` row stores its Mach
thread port (`pthread_mach_thread_np(pthread_self())`), and the sampler
calls `thread_info` with `THREAD_BASIC_INFO` on it. A thread takes itself
out of the registry, under the registry's lock, before it exits, which sets
its `threads.exited_ns`. The sampler therefore never asks about a port
whose thread has gone. That needs three symbols in `libSystem` that the catalog lacks:
`_pthread_self`, `_pthread_mach_thread_np` and `_thread_info`, each declared
in apple-oss-distributions (libpthread's `pthread.h`, xnu's
`osfmk/mach/thread_act.defs`).

The exit summary gains its `memory` line: peak resident size, peak
footprint and peak Roc heap. `observatory/queries/resources.sql` is written
for these columns: the trend of each over the session, and how the
footprint splits between the Roc heap, the recorder and the rest.
`workers.sql` reads `thread_samples` and the queue depths as it is.

## Modelling

Quint: `models/observe_threads.qnt` models the thread registry against the
sampler. Its state is each thread's place (unregistered, live, exited), the
set the sampler may read, and the rows written. The actions carry the
host's names: `registerThread`, `threadExit`, `sample`, `queueSample`,
`writeSamples` and `stop`. The invariants: the sampler never reads a thread
that has left the registry; a thread gets `exited_ns` exactly once and no
`thread_samples` row after it; samples reach the capture in the order they
were taken, each with its own time; and `sample` never waits on a producer.
The witness `workerExitsDuringSampleTest` interleaves an exit with a sample
in flight. Its `step` calls each action directly inside `any { … }`. The
host test, `host/tests/ObserveThreadsModelTests.swift`, drives the real
registry through the same actions with `thread_info` behind a function
the test replaces.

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
- Release notes: "A capture samples memory, queue depths and each
  thread's CPU time."

## Examples

Mandelbrot (`examples/mandelbrot`), the fractal explorer that replaces
`examples/workers`, is the subject of the how-to. No app's code changes,
and nothing is added to a README. If "Replace workers with Mandelbrot, a
fractal explorer" has not landed, this issue ships the reference, and the
how-to is written when both have.

## Open questions

- Sample other threads with `thread_info`, or have each thread report its
  own CPU time with `clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)` at its
  record points? Self-reporting needs no new symbol, and a worker stuck in a
  loop then reports nothing, which is the case this table is for.
  Recommendation: `thread_info`.

## References

- Windows precedent: `host/src/observe/sampler.rs`;
  `host/src/observe/buffer.rs` (`Sample`, `ThreadEntry`, the sample queue);
  `host/src/observe/mod.rs` (`GAUGES`); `observatory/queries/resources.sql`,
  `workers.sql`.
- This repository: `host/interfaces.json` (the evidence recorded for
  `_task_info`).
- https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/thread_act.defs
- https://github.com/apple-oss-distributions/libpthread/blob/main/include/pthread/pthread.h
