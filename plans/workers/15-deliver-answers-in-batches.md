---
title: Deliver worker answers in batches
area: workers
kind: refactor
size: M
depends_on: ["Model the worker pool's placement, cancel and timeout in Quint", "Let a worker job wait without holding a pool slot", "Stream updates from a worker task to the page", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [host/workers/WorkPool.swift, host/workers/WorkerThread.swift, host/effects/WorkService.swift, host/effects/FileService.swift, host/effects/TimerService.swift, host/app/Host.swift, host/core/TurnQueue.swift, host/core/Requests.swift, host/window/WindowHost.swift, models/worker_pool.qnt, host/core/StreamPacer.swift, host/tests/WorkerPoolModelTests.swift, bench/app/, tests/apps/workers/, examples/mandelbrot/, examples/checksum/, docs/architecture-services.adoc, docs/services.adoc, docs/checking.adoc, docs/conventions.adoc]
---

Once this lands, thousands of answers that arrive together never hold up a
click. In the spike 3,000 of them froze the page, and so did sending them.
The spike's pool looked through every worker for each reply.
`WorkerSchedule` (`host/core/WorkerSchedule.swift`) no longer does, so the
cost of a job there stays the same as others wait. What remains is each reply
scheduling its own main-actor task, and each answer running an engine turn
with its own layout pass (`host/app/Host.swift`, `host/core/TurnQueue.swift`,
`host/window/WindowHost.swift`).

"Stream updates from a worker task to the page" already gives the page one
pass that takes what waits and lays out once. Answers join that pass. There is
one queue to the page and one place that bounds it.

A file's digest or text freezes the page in the same way. Each request's
main-actor task in `host/core/Requests.swift` answers the page on its own.
With 4,096 small files dropped on Checksum at once, the page can take all the
answers before it looks at input, far past the freeze time. No spec does that
today, because it would be the slowest of all. Most of a turn lays out one
changed row, and the rest runs the app's handler. File answers join the same
queue, so they have the same bound. One request can have several results
waiting, as [a digest of many files](../files/17-take-a-large-drop-cheaply.md)
will. The pass then takes as many results of that request as fit in one frame,
which is at most one turn, and leaves the rest for a later pass.

A due timer is an answer like any other. Each timer in
`host/effects/TimerService.swift` answers the page from a main-actor task of its
own, so intervals that are due together run a turn each, with its own layout,
before the page looks at input. The scenario `timers` in `bench/app` shows it.
Timers join the same queue and the same bound.

`findings` already reports this wait as an `input wait`: the time from one look
at input to the next, with the kind of turn that filled it.

This issue has no author-facing API.

## Host work

Answers in batches. An executor appends its reply to a shared `ReplyQueue`
in `host/workers/WorkPool.swift` (outside `WorkerThread.swift` so
`WorkerThread.o` stays free of `_os_unfair_lock_lock` and mutex
acquisition symbols under Rule 13 / `Build.park_check`), synchronizing
its state with `Synchronization.Mutex<State>` (rather than a raw inline
`os_unfair_lock`, avoiding Swift value-type copy and exclusivity
undefined behaviour) held for the append alone, and asks for a pass only when the queue was empty.

An answer does not wait for a frame as an update does, since a person may be
waiting for it. The pass takes answers in arrival order, bounded per
pass by at most `8 ms` (`HostClock.now()`) OR `256` answers (processing at
least `1` answer even if that single turn takes `> 8 ms`), then returns, and the next pass follows if replies remain, so input and drawing run between passes. A due timer waits in the queue in the order it came due. Updates of streams take what is left of the pass. A pass runs `WorkPool` bookkeeping first,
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
event entry in roc-signals. The captures show what each answer's turn costs, so they decide whether that is worth doing.

This plan owns the cost of an answer's turn. In `bench/waits` it is the largest cost of a job: 77 allocations for an answer that adds one to a cell which one text shows, against 12 in the job itself, and about 80 with the request. Start by giving each of the 77 to its cause with the allocation capture: decoding the answer, the reaction, the refresh or the commands. Fix what does not follow from the write in roc-signals, whether or not answers share a turn.

Sending. `startWork` already runs one `pump` for a batch, and placing a job
is constant work. Starting an instance is a call into the `zio` runtime.

No symbol joins `host/interfaces.json`.

## Modelling

Quint, validated from captures. `models/worker_pool.qnt` gains the answer
queue.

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
- `invQueueDrains`: at quiescence the reply queue is empty.

Witness runs: `cancelWhileAnswerQueuedTest`,
`timeoutWhileAnswerQueuedTest`, `teardownWithAnswersQueuedTest` and
`batchSplitsAtBoundTest`.

What the host records, through `Observe.transition("worker_pool", ...)`:
`postAnswer` on the executor that posts it and `deliverBatch` on
`@MainActor`. An executor never waits for the main thread: it appends
and goes on. `Observe.snapshot` + `scripts/src/Trace.roc`
(`ROC_HOST_OBSERVE=lossless`) validate captures from the specs of `tests/apps/workers/`.

Host test. `host/tests/WorkerPoolModelTests.swift` gains the witness runs, and
its canary counts the main-actor tasks and layout passes of 1,000 and 8,000
answers.

roc-star: none. This issue has no Roc.

## Tests

The specs of `tests/apps/workers/` pass unchanged; their answers arrive
in the order they did.

**The bench.** The scenario `jobs` in `bench/app` gains a second spec at 64,
512 and 4,096 jobs that answer together. Sending and answering are `linear`.
The page is not laid out for each answer, so the count of layout passes stays
under the number of answers divided by eight. "Gather answers in proportion to
their number" makes the question over them linear first.

**Below AppKit.** The host test of the model counts the tasks and passes of
1,000 and 8,000 answers, and cancels some while they are queued. It needs
exact interleavings and the sanitizers. No bench of its own is needed.

**Timers.** The scenario `timers` in `bench/app` fires all its intervals but one
together, at three sizes. The page is laid out once for each pass, and input
never waits longer than the bound and one turn.

## Documentation

- `docs/architecture-services.adoc`, "Workers" > "The pool" (explanation):
  `ReplyQueue`, the `8 ms` / `256` cap, what stays
  the engine's, and a Mermaid sequence diagram from an executor's reply to
  `WindowHost` layout.
- `docs/services.adoc`, "Workers" (reference): answers that arrive
  together are delivered in order, at most 256 per batch between two
  chances for input.

- Release notes: "Thousands of worker answers arriving together no longer
  stall the window."

## Examples

Mandelbrot (`examples/mandelbrot/`): a zoom at the finest tile size
answers with thousands of tiles in a burst, and the view keeps following
the pointer while they land. No code is added to Mandelbrot for this
issue. One Mandelbrot spec zooms at the finest tile size and bounds the layout passes.

## Decisions

- **Synchronize `ReplyQueue` with `Synchronization.Mutex<State>`**: Guard
  `ReplyQueue` state with `Synchronization.Mutex<State>` instead of a raw
  inline `os_unfair_lock`, avoiding Swift value-type copy and exclusivity
  undefined behaviour.
- **Use `8 ms` and `256` answers as the drain pass cap**: Bound each
  drain pass to `8 ms` (half a 60 Hz frame) or `256` answers, and change it only when a capture shows a reason.
- **Keep one event a turn in roc-signals unless its turns dominate**: Read the
  turns of the `jobs` captures first.

## Performance

- **What can grow:** Answers arriving together, those of due timers among them, their size and the handles they carry. The work for one answer must not grow with the answers still queued.
- **Record:** The specs of `tests/apps/workers`, Mandelbrot's zoom spec, Checksum's `files-1000`, the scenario `jobs` in `bench/app` with 64, 512 and 4,096 answers, and its scenario `timers`.
- **Expected cost:** One main-actor task when the queue stops being empty, not one a reply. One layout pass a batch of at most 256 answers or 8 ms. One turn and one command batch an answer, as the engine takes one event. The bench bounds layout passes and the largest batch by count.
- **Bound:** `bench/waits` compares the page's allocations for each job at three sizes. Lower the count for each answer, and hold the lower one.
- **Look for:** Removing from the front of the queue by moving the rest. A sync inside each turn of a batch. A drain task scheduled for every append.
- **Queries:** `growth`, `findings` (`input wait`), `turns`, `syncs`, `effects` (delivery), `slow_ticks` and `transitions` (`postAnswer`, `deliverBatch`).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `ReplyQueue` batches replies under `Synchronization.Mutex<State>` outside `WorkerThread.swift` (keeping `WorkerThread.o` clean under `Build.park_check`), drains at most `8 ms` or `256` answers per `@MainActor` pass, preserves `Requests` generation checks, handles uncommitted handle cleanup on cancel, and runs one `WindowHost` layout pass per batch.
- [ ] `models/worker_pool.qnt` (with `ReplyQueue`, `deliverBatch`, all 6 invariants, and 5 witnesses) passes `quint test` and `quint run --mbt`, `host/tests/WorkerPoolModelTests.swift` passes in plain/ASan/TSan builds, and `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures from `tests/apps/workers/`.
- [ ] The `jobs` scenario of `bench/app` at 4,096 answers with no freeze in any step, `examples/mandelbrot/` zoom spec, `docs/`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] `request_work` shows at most one `main-wake` for a file's read or digest. It shows two today, because `Requests.start` makes a main-actor task only to add the job to its queue. Add the job in the turn that asks for it.
- [ ] When the intervals of `timers` in `bench/app` fire together, no `input wait` is longer than the `8 ms` bound and one turn at any size, the layout passes at the largest size stay under the number of answers divided by eight.
- [ ] The `jobs` scenario shows at 4,096 answers what the large drop showed: no pass keeps input waiting longer than `8 ms` and one turn, and the layout passes stay under the number of answers divided by eight.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- The spike: `plans/spike/worker-coroutines.md`,
  stage C and "The pool is not built for thousands".
- roc-signals `engine/EngineHost.roc:170`, the engine's `event` entry.
