---
title: Deliver worker answers in batches and find a pool slot in constant time
area: workers
kind: refactor
size: M
depends_on: ["Model the worker pool's placement, cancel and timeout in Quint", "Let a worker job wait without holding a pool slot", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [host/workers/WorkPool.swift, host/workers/WorkerThread.swift, host/effects/WorkService.swift, host/app/Host.swift, host/core/TurnQueue.swift, host/core/Requests.swift, host/window/WindowHost.swift, models/worker_pool.qnt, host/tests/WorkerPoolModelTests.swift, bench/answers/ (new), tests/apps/workers/, examples/mandelbrot/, docs/architecture-services.adoc, docs/services.adoc, docs/checking.adoc, docs/conventions.adoc]
---

Once this lands, ten thousand answers arriving together cost the page a
few milliseconds at a time. In the spike they stalled the main thread for
7.4 to 8.7 s, and 3,000 stalled it for 1.7 s; sending 10,000 jobs stalled
it for 1.15 s. The pool (`host/workers/WorkPool.swift`) was written for
eight workers: `freeSlot` scans every slot, `holder` scans them,
`workerReplied` scans them to find the worker's slot, each reply schedules
its own main-actor task, and each answer runs an engine turn with its own
layout pass (`host/app/Host.swift`, `host/core/TurnQueue.swift`,
`host/window/WindowHost.swift`). With as many instances as answers that is
work growing quadratically in the number of jobs.

This issue has no author-facing API.

## Host work

Slots found in constant time. `WorkPool` (`host/workers/WorkPool.swift`)
keeps, beside `slots`:

- each instance's own slot index carried directly in its reply, so
  `workerReplied` does zero scanning;
- free slots that hold no prepared state, in a stack array `freeSlots`
  for `O(1)` pop/push;
- `holders: [PrepKey: Int]` mapping each `PrepKey` to its slot index in
  `O(1)`;
- idle holders in an intrusive doubly-linked list (prev/next indices inside
  `slots`) ordered by last use, so LRU touch, removal, and eviction are
  strictly `O(1)` (never `Array.remove(at:)`);
- a live running counter `runningCount`, replacing `summary`'s slot scan;
- each queued job's queue index or intrusive queue link (or generation-tagged
  tombstone), so `cancel` and `timedOut` remove queued jobs in `O(1)`
  instead of `Array.firstIndex`.

The linear scans stay in `host/tests/WorkerPoolModelTests.swift` as the
test oracle the `O(1)` indexes are checked against.

Answers in batches. An executor appends its reply to a shared `ReplyQueue`
in `host/workers/WorkPool.swift` (outside `WorkerThread.swift` so
`WorkerThread.o` stays free of `_os_unfair_lock_lock` and mutex
acquisition symbols under Rule 13 / `Build.park_check`), synchronizing
its state with `Synchronization.Mutex<State>` (rather than a raw inline
`os_unfair_lock`, avoiding Swift value-type copy and exclusivity
undefined behaviour) held for the append alone, and schedules one
`@MainActor` drain task (`Task { @MainActor in ... }`) only when the
queue transitions from empty to non-empty.

The `@MainActor` drain swaps/pops answers in arrival order, bounded per
pass by at most `8 ms` (`HostClock.now()`) OR `256` answers (processing at
least `1` answer even if that single turn takes `> 8 ms`), then yields
and schedules the next drain task if replies remain so input, timers, and
drawing run between passes. A pass runs `WorkPool` bookkeeping first,
sends each live answer through `TurnQueue` (`Host.send` / `Requests`
generation check, in post order), and triggers one `WindowHost` layout
pass (`sync`) after the batch. An answer carrying handles (`nhandles > 0`)
goes through `engine.handles` (`roc_engine_handles`) in post order. An
answer whose job was cancelled while waiting in `ReplyQueue` has its
uncommitted handles closed/discarded on `@MainActor` and never enters
Roc.

What is the host's and what is the engine's. The engine's entry takes one
event a call (`platform/main.roc`; roc-signals `EngineHost`), so `n`
answers are `n` runs of the app's handler and `n` command batches whatever
the host does. The host owns the rest: the hop to `@MainActor`, the
pool's bookkeeping, the layout coalescing, and the `8 ms` / `256` pass
cap. Folding several answers into one engine turn would need a batched
event entry in roc-signals; `bench/answers` reports per-answer engine
time separately so any future engine batching decision rests on real
numbers.

Sending. `startWork` already coalesces `pump`. With `O(1)` indexes,
placing a job is constant work, and starting an instance is a call into
the `zio` runtime (873,000 jobs/s warm in the spike).

No symbol joins `host/interfaces.json`.

## Modelling

Quint, validated from captures. `models/worker_pool.qnt` gains the answer
queue and, as derived state, the `O(1)` indexes.

Actions: `postAnswer(j)` on the executor now appends to one queue, and
`deliverAnswer(j)` becomes `deliverBatch(n)` on `@MainActor`, taking up
to `n` answers from the queue in order (`n <= BATCH`). `cancel`,
`timedOut` and `teardown` may now find an answer queued in `ReplyQueue`.

Invariants:

- `invAnswersInPostOrder`: the engine receives answers in the order they
  were posted;
- `invNoAnswerAfterCancel`, restated across `ReplyQueue`: an answer posted
  before its job's cancel and drained after it never enters Roc;
- `invOneOutcome`, unchanged;
- `invBatchBounded`: a pass delivers at most `BATCH` answers (unless a
  single turn exceeded `8 ms`, which delivers `1`);
- `invQueueDrains`: at quiescence the reply queue is empty;
- `invIndexesAgree`: `freeSlots`, `holders`, the LRU doubly-linked list,
  and per-instance slots match a full scan of `slots`.

Witness runs: `cancelWhileAnswerQueuedTest`,
`timeoutWhileAnswerQueuedTest`, `teardownWithAnswersQueuedTest`,
`batchSplitsAtBoundTest`, and `lruHolderEvictedTest` from the pool's
model, now through the intrusive LRU order.

What the host records, through `Observe.transition("worker_pool", ...)`:
`postAnswer` on the executor that posts it and `deliverBatch` on
`@MainActor`. An executor never waits for the main thread: it appends
and goes on. `Observe.snapshot` + `scripts/src/Trace.roc`
(`ROC_HOST_OBSERVE=lossless`) validate captures from the specs of
`tests/apps/workers/` and from `bench/answers/` at 200 jobs.

Host test. `host/tests/WorkerPoolModelTests.swift` gains the witness runs
and a property check that the `O(1)` indexes (`freeSlot`, `holder`, LRU
evict, queued cancel) return the exact results of the oracle scan over
random pools up to 1,000 slots in plain, ASan, and TSan builds.

roc-star: none. This issue has no Roc.

## Tests

The specs of `tests/apps/workers/` pass unchanged; their answers arrive
in the order they did.

`bench/answers/` is a bench harness beside `bench/grid/` and
`bench/rows/`: a page that posts `N` jobs answering together and exports
`grants = Grants.use([Grants.workers])`. It implements the spike's stubbed
bench 11, measuring `@MainActor` worst gap while answers arrive (lateness
of a 16 ms timer), worst gap while `N` jobs are sent, total delivery
time, and per-answer engine time for payloads from 1 KiB to 16 MiB.

- In `blueprint run check -- bench`, at 1,000 jobs, by count: every answer
  delivered in post order, and no pass over `256` answers.
- Reported in `build/bench/answers/` and `nightly.yml`, at 10,000 jobs:
  target worst gap under `50 ms` while answers arrive (down from `7.4 s`
  in the spike) and under `50 ms` while jobs are sent (down from `1.15 s`),
  plus per-answer engine time separated from host bookkeeping.

## Documentation

- `docs/architecture-services.adoc`, "Workers" > "The pool" (explanation):
  the `O(1)` indexes, `ReplyQueue`, the `8 ms` / `256` cap, what stays
  the engine's, and a Mermaid sequence diagram from an executor's reply to
  `WindowHost` layout.
- `docs/services.adoc`, "Workers" (reference): answers that arrive
  together are delivered in order, at most 256 per batch between two
  chances for input.
- `docs/checking.adoc`, "Run the worker benches" (how-to) and
  `docs/conventions.adoc` (reference): `bench/answers/` and its targets.
- Release notes: "Thousands of worker answers arriving together no longer
  stall the window."

## Examples

Mandelbrot (`examples/mandelbrot/`): a zoom at the finest tile size
answers with thousands of tiles in a burst, and the view keeps following
the pointer while they land. No code is added to Mandelbrot for this
issue. One Mandelbrot spec zooms at the finest tile size, and
`tests/apps/workers/` and `bench/answers/` hold the measurement.

## Decisions

- **Synchronize `ReplyQueue` with `Synchronization.Mutex<State>`**: Guard
  `ReplyQueue` state with `Synchronization.Mutex<State>` instead of a raw
  inline `os_unfair_lock`, avoiding Swift value-type copy and exclusivity
  undefined behaviour.
- **Use `8 ms` and `256` answers as the drain pass cap**: Bound each
  drain pass to `8 ms` (half a 60 Hz frame) or `256` answers, tuning
  from `bench/answers/` only if real hardware measurements require it.
- **Keep one-event-per-turn in roc-signals unless `bench/answers` proves it dominates**:
  Do not add a batched multi-event engine entry point in roc-signals now;
  measure engine turn time separately in `bench/answers/` first.

## Acceptance Criteria

- [ ] `WorkPool` (`host/workers/WorkPool.swift`) replaces all linear slot/holder/LRU/queue scans with `O(1)` structures (direct slot index, free-slot stack, `PrepKey` dictionary, intrusive LRU list, indexed queue removal) verified against the scan oracle in `WorkerPoolModelTests.swift`.
- [ ] `ReplyQueue` batches replies under `Synchronization.Mutex<State>` outside `WorkerThread.swift` (keeping `WorkerThread.o` clean under `Build.park_check`), drains at most `8 ms` or `256` answers per `@MainActor` pass, preserves `Requests` generation checks, handles uncommitted handle cleanup on cancel, and runs one `WindowHost` layout pass per batch.
- [ ] `models/worker_pool.qnt` (with `ReplyQueue`, `deliverBatch`, all 6 invariants, and 5 witnesses) passes `quint test` and `quint run --mbt`, `host/tests/WorkerPoolModelTests.swift` passes in plain/ASan/TSan builds, and `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures from `tests/apps/workers/` and `bench/answers/`.
- [ ] `bench/answers/` (`blueprint run check -- bench`, 1,000-job count check, and 10,000-job reporting), `examples/mandelbrot/` zoom spec, `docs/`, `blueprint run check`, and `blueprint run docs` pass.

## References

- The spike: `plans/spike/worker-coroutines.md`,
  stage C's table and "The pool is not built for thousands"; bench 11.
- roc-signals `engine/EngineHost.roc:170`, the engine's `event` entry.
