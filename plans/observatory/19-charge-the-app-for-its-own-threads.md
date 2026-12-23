---
title: Charge the app for the time its own threads and waits take
area: observatory
kind: fix
size: M
depends_on: []
needs_roc_signals_release: no
touches: [host/observe/ObserveSampler.swift, host/observe/MainThreadWatch.swift, host/observe/ObserveSchema.swift, observatory/queries/findings.sql, cli/Queries.roc, host/tests/MainThreadWatchTests.swift, tests/tool/observe_queries.py, bench/app, docs/captures.adoc]
---

An app that is slow because of its own workers fails its specs, and so does one that blocks its main thread again and again outside its turns. Today `findings` passes both.

## What passes today

**Its own workers take the processor.** `findings` leaves out the time in which the main thread was ready and did not run, because another program had the processor. It can't tell which program. When the app runs a worker on every core, its own page waits for a core and is forgiven.

**Waits in passes that nothing asked for.** A pass of the run loop with no input, turn or tick counts by its processor time alone, as an `unasked pass`. A pass that waits, such as for a lock, for up to the freeze time uses no processor. No finding adds such passes up, and each one alone is under the freeze time of an `input wait`. A person sees an app that stutters without end.

**Layout that never settles while a timer runs.** `findings` adds up unasked passes until the next pass that something asked for. A timer of 100 ms starts the sum again each time, so it never reaches a freeze, although the app is busy without end.

## What fails without a cause

**A nested tick or turn counts as unseen for the outer one.** The sampler follows the inner one while it runs. The outer one keeps the time in its total and not in what was seen. On a busy Mac a healthy turn can then be `unsure`, twice in a row, and its spec fails.

## The change

1. The sampler reads the processor time of the app's own threads beside the main thread's state. When the main thread is ready and not running, and the app's other threads used the cores in that time, the time is the app's. `main_thread` gains `own_threads_ns` for it, and `findings` adds it to the cost. When the app used only some of the cores, it is charged that share.
2. An unasked pass counts its waits as well as its processor time. `findings` takes them from `input_waits` and `main_thread`, so the recorder's own waits stay out.
3. Unasked passes are added up over a stretch of time in which the main thread had little rest, whatever asked for the passes between them.
4. The sampler follows an outer tick or turn while an inner one runs, and `main_thread` holds its state for that time too.
5. A finding says which it was: `mostly` names the app's own threads, or the wait.
6. `worker_jobs` gains `cpu_ns`, the processor time of the job. A job can wait and wake on another thread, so its time is added up over each stretch in which it runs. `workers` shows it beside the elapsed time, so that an author can tell a job that computes from one that waits.

The sampler already reads the time of each registered thread for `thread_samples`, ten times a second. It reads them more often only while the main thread is ready and does not run, so an idle app and a quiet Mac pay nothing for it.

## Tests

- `tests/tool/observe_queries.py`: a turn held up by the app's own threads fails, the same turn held up by another program does not, and half of each is charged half. A row of short passes that wait fails, and the same row with rest between them does not. Layout that never settles fails with a timer of 100 ms running, and a timer alone does not. A turn with a nested turn of 90 ms is judged by what both took.
- `host/tests/MainThreadWatchTests.swift`: a load on every core from the same process is told apart from a load in another one.
- `host/tests/MainThreadWatchTests.swift`: an outer turn has no unseen time while an inner one runs.
- A worker job that computes and one that waits as long have different `cpu_ns`, and a job that wakes on another thread keeps the time from before.
- A spec in `tests/apps/workers` fills every core with jobs while the page takes input. It shows that the page keeps its time, which the priorities of the worker threads should give it. If it does not, that is the fault to fix.

## Documentation

- `docs/captures.adoc`, "Time targets" and "What the main thread waited for": what is charged to the app.

## Performance

- **What can grow:** the threads that the sampler reads, and how often it reads them.
- **Record:** the specs of `tests/apps/workers`, Mandelbrot's zoom spec, and `jobs` in `bench/app` at its three sizes, before and after.
- **Expected cost:** no more wakeups than today. Reading a thread's time is one call to the kernel, made only while the main thread waits for a core.
- **Look for:** a sampler that slows the workers it measures, and rows in `main_thread` that grow with the number of threads.
- **Queries:** `findings`, `resources` and `workers`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] A main thread held up by the app's own threads is charged for it, and one held up by another program is not.
- [ ] Passes that wait again and again, with nothing asking for them, are a freeze together.
- [ ] Layout that never settles is a freeze while timers run.
- [ ] A nested tick or turn leaves no unseen time in the outer one.
- [ ] Each worker job has its own processor time, also when it changes threads.
- [ ] The recordings of the specs above have no new freeze, or its cause is fixed.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
