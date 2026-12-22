---
title: Wake the audio analysis worker, and never wait for it on the main thread
area: media
kind: fix
size: M
depends_on: []
needs_roc_signals_release: no
touches: [host/audio/AudioAnalysis.swift, host/audio/Audio.swift, host/interfaces.json, host/tests/AudioAnalysisTests.swift, host/tests/AudioServiceTests.swift, host/observe/, observatory/queries/, tests/apps/audio/, docs/architecture-media.adoc, docs/captures.adoc]
---

Once this lands, the analysis worker sleeps until there is audio to measure, and the main thread never waits for it. An app that shows a level meter over a paused track uses no processor time for it.

## The cause

The render callback has no way to tell the worker that it copied a buffer, and the worker shares its private buffers with every later run. So each side polls:

| Where | What it does |
|---|---|
| `AudioAnalysis.work` | With no buffer waiting, sleeps 1 ms and looks again, for as long as an app reads the analysis. That is up to 1,000 wakes a second. |
| `AudioAnalysis.stop` | Sleeps on the main thread in steps of 1 ms until the worker has finished its window, because the next `start` uses the same buffers. A pause and a track change can both reach it. |
| `AudioAnalysis.stopGraph` | Sleeps on the main thread until the last render callback has left, so that the callback's context can change. |
| `Audio.awaitAnalysis` | Under a spec's manual clock, sleeps on the main thread until the worker has caught up. |

## Host work

**A wake.** `RenderState` holds one `DispatchSemaphore`. The callback signals it after it has released the ring's lock, and only when it queued a chunk. `signal` takes no lock and allocates nothing: it is one atomic add, and one kernel call when the worker is waiting. `setStalled(false)` and `stop` signal it too. The worker waits on it in place of `.idle`. A signal can arrive for a chunk the worker has already taken, so the worker looks at the ring again after each wake.

**A run of its own.** Move the buffers the worker writes (`fifo`, `fifoInput`, `scratch`, `real`, `imag`, `power`, and the counts beside them) into a `Run` object. `start` makes one and its thread owns it. `stop` marks the ring as belonging to no run, signals, and returns. The old thread sees that its run has ended, and frees its own buffers as it exits. A `start` straight after a `stop` makes a new run and shares nothing with the old one.

- The ring holds the number of the current run. The worker takes a chunk only if the number is its own.
- A window that was being measured when the run ended must not reach the history. `snapshot` checks the run's number as well as the generation, under the history's lock.
- The FFT setup and the Hann window are only read, so runs share them.

**A context that lives as long as its readers.** `RenderState` stays allocated from `init`, across graphs, and `attach` changes it only under the ring's lock. `stopGraph` then has nothing to wait for. Only the final release must follow the last callback. `deinit` hands the context to a background queue, which frees it once `callbacks` is zero.

**The manual clock.** The callback runs on the main thread there, so waiting for the worker is part of the clock's contract. The worker signals a second semaphore after each chunk, and `awaitAnalysis` waits on that with its existing limit of 60 s. No app outside a spec reaches it.

`dispatch_semaphore_create`, `dispatch_semaphore_signal` and `dispatch_semaphore_wait` join `host/interfaces.json`, with their evidence.

## Tests

- Host: with no buffer queued, the worker wakes no more than once in the test. One queued chunk makes it wake and measure.
- Host: `stop` returns while a test hook holds the worker inside a window. The held window does not appear in the history of the next run.
- Host: 100 starts and stops in a row leave one live run. Run it under the thread sanitizer.
- Host: the callback allocates nothing and takes no blocking lock, as `AudioAnalysisTests` checks now.
- Count the worker's wakes in the capture. `tests/apps/audio` has a spec that pauses with the analysis on, and bounds the wakes while it is paused at none.

## Documentation

- `docs/architecture-media.adoc`: how the worker is woken, and who owns a run's buffers.
- `docs/captures.adoc`: the new count.

## Performance

- **What can grow:** Nothing with the user's data. The wakes must follow the audio measured, and starts and stops must leave nothing behind.
- **Record:** The analysis specs of `tests/apps/audio`, with a spec that plays, pauses for a while and resumes, and 1, 10 and 100 starts and stops in a row.
- **Expected cost:** One wake for each queued chunk, and none while nothing plays. `stop` is one lock, one signal and no wait. A start allocates one set of buffers, which is freed when its thread exits.
- **Look for:** A signal for a buffer that was not queued. A run made for a source that is already running. A thread or its buffers still alive after the last stop.
- **Queries:** `turns` for the presses of Pause and Play, `allocations`, `resources` for the worker's time while paused, and the new count of wakes.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] No `Thread.sleep` is left under `host/audio/`.
- [ ] `stop` and `stopGraph` take no step whose time depends on the worker or on the callback.
- [ ] A paused player with a level meter wakes the worker no more.
- [ ] The measurements of the existing specs are unchanged.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
