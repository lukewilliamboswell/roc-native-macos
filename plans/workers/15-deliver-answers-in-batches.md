---
title: Deliver worker answers in batches and find a pool slot in constant time
area: workers
kind: refactor
size: M
depends_on: ["Model the worker pool's placement, cancel and timeout in Quint", "Let a worker job wait without holding a pool slot", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [host/Workers.swift, host/Host.swift, models/worker_pool.qnt, host/tests/WorkerPoolModelTests.swift, bench/answers, tests/apps/workers, examples/mandelbrot, docs/architecture-services.adoc, docs/ui.adoc, docs/contributing.adoc]
---

Once this lands, ten thousand answers arriving together cost the page a
few milliseconds at a time. In the spike they stalled the main thread for
7.4 to 8.7 s, and 3,000 stalled it for 1.7 s; sending 10,000 jobs stalled
it for 1.15 s. The pool was written for eight workers. `freeSlot` scans
every slot (`host/Workers.swift:955`), `holder` scans them
(`host/Workers.swift:859`), `workerReplied` scans them to find the
worker's slot (`host/Workers.swift:998`), each reply is a main-queue block
of its own (`host/Workers.swift:972`), and each answer is an engine turn
with its own layout pass (`host/Workers.swift:1055`,
`host/Host.swift:154`). With as many instances as answers that is work
that grows with the square of the number of jobs.

This issue has no author-facing API.

## Host work

Slots found in constant time. `WorkPool` (`host/Workers.swift:826`) keeps,
beside `slots`:

- each instance's own slot, carried in its reply, so `workerReplied` looks
  nothing up;
- the idle slots that hold no state, as a list `freeSlot` pops;
- the slot that holds each `PrepKey`, in a dictionary, for `holder`;
- the idle holders in order of last use, so the least recently used is
  the first;
- a count of running jobs, which `summary` computes by a scan today
  (`host/Workers.swift:855`);
- each queued job's place, so `cancelWork` and `timedOut` remove it
  without `firstIndex` (`host/Workers.swift:1083`, `:1108`).

The scans stay in the test file as the oracle the indexes are checked
against.

Answers in batches. An executor appends its reply to one queue, under an
`os_unfair_lock` held for the append and nothing else, and schedules a
main-queue block only when the queue was empty. The block drains the
queue for at most 8 ms or 256 answers, then schedules itself again if any
remain, so input, timers and drawing run between passes. A pass does the
pool's bookkeeping for its answers first, then sends them to the engine
through the batched `send` that exists for pointer events
(`host/Host.swift:165`): one engine turn each, in the order the executors
posted them, and one layout pass after the last. An answer that carries
files still goes through `engine.files` on its own
(`host/Workers.swift:1069`). An answer whose job was cancelled while it
sat in the queue is dropped at the drain, on the main thread, where the
cancel was recorded.

What is the host's and what is the engine's. The engine's entry takes one
event a call (`platform/main.roc:129`; roc-signals
`engine/EngineHost.roc:170`), so n answers are n runs of the app's handler
and n command batches whatever the host does. The host owns the rest: the
hop to the main thread, the pool's bookkeeping and the layout pass, and
the bound on how long one pass holds the main thread. That bound is what
removes the stall. Folding several answers into one engine turn would
raise how many answers a second the page takes in; it needs an entry in
roc-signals that takes several events, and it is not proposed here. The
bench below reports the engine's time for each answer, which is the number
that would justify asking for it.

Sending. `startWork` (`host/Workers.swift:871`) already coalesces its
pump (`:918`). With the indexes, placing a job is constant work, and
starting an instance is a call into the runtime, which started 873,000
jobs a second in the spike.

No symbol joins the catalog.

## Modelling

Quint, validated from captures. `models/worker_pool.qnt` gains the answer
queue and, as derived state, the indexes.

Actions: `postAnswer(j)` on the executor now appends to one queue, and
`deliverAnswer(j)` becomes `deliverBatch(n)` on the main thread, which
takes up to `n` answers from the queue in order. `cancel`, `timedOut` and `teardown` may now find an
answer queued.

Invariants:

- `invAnswersInPostOrder`: the engine receives answers in the order they
  were posted;
- `invNoAnswerAfterCancel`, restated across the queue: an answer posted
  before its job's cancel and drained after it never enters Roc;
- `invOneOutcome`, unchanged;
- `invBatchBounded`: a pass delivers at most `BATCH` answers;
- `invQueueDrains`: at rest the queue is empty;
- `invIndexesAgree`: the free list, the holder dictionary, the use order
  and each instance's slot say what a scan of `slots` says.

Witness runs: `cancelWhileAnswerQueuedTest`,
`timeoutWhileAnswerQueuedTest`, `teardownWithAnswersQueuedTest`,
`batchSplitsAtBoundTest`, and `lruHolderEvictedTest` from the pool's
model, now through the use order.

What the host records: `postAnswer` on the executor that posts it and
`deliverBatch` on the main thread. An executor never waits for the main
thread: it appends and goes on. Captures come from the specs of
`tests/apps/workers` and from `bench/answers` at 200 jobs.

Host test. `host/tests/WorkerPoolModelTests.swift` gains the witness runs,
and a property check that the indexed `freeSlot` and `holder` return what
the scanning ones return over random pools of up to 1,000 slots.

roc-star. None: this issue has no Roc.

## Tests

The specs of `tests/apps/workers` pass unchanged; their answers arrive in
the order they did.

`bench/answers` is a bench harness beside `bench/grid` and `bench/rows`: a
page that posts N jobs which all answer at once, and counts. It is the
spike's bench 11, which was a stub because it needs the page. It
measures the main thread's worst gap while the answers arrive (the
lateness of a 16 ms timer), the same while N jobs are sent, the time to
deliver them all, and the engine's time for each answer, for answers of
1 KiB to 16 MiB.

- In the gate, at 1,000 jobs, by count: every answer delivered, in order,
  and no pass over 256 answers.
- Reported, at 10,000 jobs. The targets are a worst gap under 50 ms while
  the answers arrive (7.4 s in the spike) and under 50 ms while the jobs
  are sent (1.15 s).

Unknown, and what settles it: how much of the 7.4 s was the scans and how
much the 10,000 turns. The spike did not separate them. The bench's
per-answer engine time does.

## Documentation

- `docs/architecture-services.adoc`, "Workers", "The pool" (explanation): the
  indexes, the answer queue and its bound, what stays the engine's, and a
  Mermaid sequence diagram from an executor's reply to the layout pass.
- `docs/ui.adoc`, "Workers" (reference): answers that arrive together
  are delivered in order, at most 256 between two chances for input.
- `docs/contributing.adoc`, "Run the worker benches" (how-to):
  `bench/answers` and its two targets.
- Release notes: "Thousands of worker answers arriving together no longer
  stall the window."

## Examples

Mandelbrot (`examples/mandelbrot`): a zoom at the finest tile size
answers with thousands of tiles in a burst, and the view keeps following
the pointer while they land. No code is added to Mandelbrot for this
issue. One Mandelbrot spec zooms at the finest tile size, and
`tests/apps/workers` and `bench/answers` hold the measurement.

## Open questions

- 8 ms and 256. Half a 60 Hz frame, and Windows has no number to borrow
  that I found. Recommendation: land them and tune from the bench.
- Ask roc-signals for an entry that takes several events in one turn?
  Recommendation: only if the bench shows the engine's time for an answer
  dominating once the stall is gone.

## References

- The spike: `plans/spike/worker-coroutines.md`,
  stage C's table and "The pool is not built for thousands"; bench 11.
- roc-signals `engine/EngineHost.roc:170`, the engine's `event` entry.
