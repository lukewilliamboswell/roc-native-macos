---
title: Model the worker pool's placement, cancel and timeout in Quint
area: workers
kind: tooling
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [models/worker_pool.qnt, host/workers/Workers.swift, host/tests/WorkerPoolModelTests.swift, tests/apps/workers/, docs/architecture-services.adoc, docs/conventions.adoc]
---

Once this lands, a contributor who changes how the pool places, cancels or
times out a job learns from the gate whether a job can be answered twice,
leaked or left waiting forever. Today those rules live in about 300 lines of
main-thread code (`host/workers/Workers.swift`) and are checked only
by the specs of `tests/apps/workers` (and `examples/mandelbrot`), which
cannot choose the order in which a reply, a `CANCEL` and a timer arrive.
Every later issue in this area changes this state machine: jobs move to
coroutines, wait, are preempted, and answer in batches. Each of those
issues grows this one model, so the model of the pool as it is comes first.

This issue has no author-facing API and changes no behaviour.

## Host work

The pool's decisions move into a type (`WorkPool` in
`host/workers/Workers.swift`) that starts no thread and holds no AppKit
or window dependency, which is what "Unit-test the Swift host in the check
gate" asks of this file. `WorkPool` keeps `slots`, `queue`, `jobs` and
the counters, and gains the transitions that sit on `Host` /
`WorkService` today. Their names are the ones the model and the recorded
transitions use:

| Transition | Today (`host/workers/Workers.swift`) | Runs on |
|---|---|---|
| `submit(j)` | `startWork` | `@MainActor` |
| `pump` | `pumpWork` and `freeSlot` | `@MainActor` |
| `admit(j, t)` | worker takes its order | worker thread |
| `finished(j, t)`, `faulted(j, t)`, `stopped(j, t)` | end of `run` | worker thread |
| `postAnswer(j)` | reply closure | worker thread |
| `deliverAnswer(j)` | `workerReplied` (via `TurnQueue` / `Host.send`) | `@MainActor` |
| `cancel(j)` | `cancelWork` | `@MainActor` |
| `timedOut(j)` | `timedOut` | `@MainActor` |
| `overran(j)` | `overran` | `@MainActor` |
| `stopRequest(j)` | `stopWorker` | `@MainActor` |
| `teardown` | `teardownWorkers` | `@MainActor` |

Each `@MainActor` transition returns explicit commands for what the host
must do next (post an order to a worker, start a worker, send an answer
through `Host.answer`, set a stop flag), and `WorkService` / `Host`
executes them. `Host.answer` and `Requests` still enforce generation
checks so a cancelled or timed-out job cannot reach Roc; `WorkPool`
itself drops late replies for cancelled/unknown IDs cleanly, marks
`on_cancel: Finish` jobs as cancelling until completion or overrun, and
drains `teardown` without sending further answers. Each transition records
one call to `Observe.transition("worker_pool", instance, action, args)`
with integer arguments (`jobId`, `slotIndex`, `prepKeyId`, `outcomeTag`),
costing one byte load when capture is off. No symbol joins
`host/interfaces.json`.

## Modelling

Quint, validated from captures: the worker's side of every job runs off
the main thread. `models/worker_pool.qnt` defines `module worker_pool_rules`
with `const` bounds (`JOBS`, `LIMIT`, `KEYS`) and `module worker_pool`
instantiating a pool limit of 2, three jobs and one preparation key in its
checked simulation instance. Its state is the model's copy of `slots`
(each with its job, its prepared key and its count of forgets in flight),
`queue`, `jobs`, each job's phase on its worker, and the answers posted
and not yet delivered. Ghost variables record what the engine was sent
for each request id.

The job's half takes its vocabulary from the model the coroutine spike
validated against real logs (`spike/models/worker_wait.qnt` in the
spike's worktree: `submit`, `admit`, `stopRequest`, `stopped`, `faulted`,
`finished`), so that model's waiting half can be added to this one
unchanged by "Let a worker job wait without holding a pool slot".
`step` calls each action in `any { ... }` with `nondet` parameter names
matching the action signatures, and there is no `lastAction` variable
(`--mbt`).

Invariants (joined in `allInvariants`):

- `invOneOutcome`: the engine gets at most one result for a request id,
  whatever order `deliverAnswer`, `cancel` and `timedOut` come in;
- `invNoAnswerAfterCancel`: a cancelled request's answer never enters Roc;
- `invSlots`: the slots in the pool never exceed `LIMIT`;
- `invPlacesAgree`: a job is in the queue, on one slot, or gone, and a
  slot's job points back at it;
- `invStoppedSlotLeftPool`: a stopped worker's slot is out of `slots`
  before any later `pump`;
- `invNoStarvedQueue`: while a job waits and it does not need a busy
  holder's state, some slot is busy, forgetting or about to be started;
- `invNothingAfterTeardown`: no result is sent once `teardown` ran;
- `invCountersAgree`: `answered + stopped + lost + timedOut + dropped`
  equals the jobs that have left `jobs`.

Witness runs to keep: `replyRacesCancelTest`, `replyRacesTimeoutTest`,
`cancelQueuedNeverStartsTest`, `finishJobCancelledThenOverrunsTest`
(`on_cancel: Finish`), `preparedJobWaitsForBusyHolderTest`,
`lruHolderEvictedTest`, `lostWorkerIsReplacedTest`,
`stopBeforeStartThenReuseTest`.

Validation from captures. The table above says which thread records each
transition. Two crossings are split into posted and delivered halves: an
order is `pump` on `@MainActor` and `admit` on the worker, and an answer
is `postAnswer` on the worker and `deliverAnswer` on `@MainActor`. A
worker never waits for the main thread: it posts and goes on. The model
defines `restore(state)` (reading `LIMIT`, `KEYS`, `JOBS` from the head of
each `Observe.snapshot`) and `matches(state)`. Captures come from the
specs of `tests/apps/workers/` and `examples/mandelbrot/` under
`ROC_HOST_OBSERVE=lossless,to=PATH`, validated via `scripts/src/Trace.roc`
and `quint test --backend=typescript`.

The spike's findings on validation are bounds here. A flat chain of
`.then()` failed at 100 steps, so `Trace.roc` cuts captures into chunks at
snapshot seams and formats each chunk of at most 200 steps as a balanced
tree of `.then()` runs ending in `.expect(matches(...))`.

From Windows, as precedent:
`roc-native-windows/models/worker_scheduler.qnt` supplies `invSlots`,
`invNoDeadlock` and `invPlacesAgree`. Its budget, eviction-for-memory and
re-run rules have no counterpart here, because this host never evicts a
running job or runs one twice. The pool's prepared-state placement has no
Windows model and is new. `roc-native-windows/models/effect_pool.qnt`'s
`invNoStaleAnswerAfterCancel` and `invAtMostOneTerminalOutcome` are the
source of the first two invariants.

Host test. `host/tests/WorkerPoolModelTests.swift` drives the real
`WorkPool` type without a window or engine: it replays the 100 ITF traces
the model generates via `ItfTrace.swift`, restates each witness run as a
case of the same name, and runs a seeded walk of 10,000 steps that
applies enabled actions and checks every invariant after each, as
`host-scheduler/src/wait_model.rs` does on Windows. It runs in plain,
ASan, and TSan builds.

roc-star: none. This issue changes no Roc code.

## Tests

The specs of `tests/apps/workers/` and `examples/mandelbrot/` pass
unchanged, confirming the move of transitions into `WorkPool` changed
nothing an app observes. Capture validation on those specs runs in
`blueprint run check -- models` (capped at 2,000 transitions) and full
captures run in `.github/workflows/deep.yml`, on request.

## Documentation

- `docs/architecture-services.adoc`, "Workers" > "The pool" (explanation):
  name `models/worker_pool.qnt` and its invariants beside the prose rules
  they check, with a Mermaid state diagram of a job from `submit` to its
  one outcome.
- `docs/conventions.adoc`, "The models" table (reference): this model,
  its host test (`WorkerPoolModelTests`), and `validated from captures`.
- Release notes: nothing, since no behaviour changes.

## Examples

None. The pool has no screen of its own; the captures come from
`tests/apps/workers/` and `examples/mandelbrot/`.

## Acceptance Criteria

- [ ] `WorkPool` in `host/workers/Workers.swift` encapsulates `slots`, `queue`, `jobs`, counters, and all 12 pool transitions as a testable value/reference type without starting threads or importing AppKit.
- [ ] Every pool transition calls `Observe.transition("worker_pool", ...)` and periodic `Observe.snapshot` with integer/bool arguments matching `models/worker_pool.qnt` action names and `restore`/`matches` ordering.
- [ ] `models/worker_pool.qnt` defines `module worker_pool_rules` (`const` bounds) and `module worker_pool`, passes `quint test` (all 8 witnesses) and `quint run --backend=typescript --mbt` with all 8 invariants in `allInvariants`.
- [ ] `host/tests/WorkerPoolModelTests.swift` replays generated ITF traces, runs all 8 witnesses and the 10,000-step walk in plain, ASan, and TSan builds; `scripts/src/Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures from `tests/apps/workers/` and `examples/mandelbrot/`.
- [ ] `docs/architecture-services.adoc` and `docs/conventions.adoc` are updated, and `blueprint run check` (including `models`, `host-tests`, `examples`) and `blueprint run docs` pass without spec or dump regressions.

## References

- The spike's model and its validation:
  `plans/spike/worker-coroutines.md`,
  "Trace validation".
- roc-native-windows `models/worker_scheduler.qnt`,
  `models/effect_pool.qnt`, `models/README.md`;
  `host/crates/host-scheduler/src/wait_model.rs`.
- `docs/architecture-services.adoc`, "Workers" (this repository).
