---
title: Model the worker pool's placement, cancel and timeout in Quint
area: workers
kind: tooling
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [models/worker_pool.qnt, host/Workers.swift, host/tests/WorkerPoolModelTests.swift, tests/apps/workers, docs/architecture-services.adoc, docs/conventions.adoc]
---

Once this lands, a contributor who changes how the pool places, cancels or
times out a job learns from the gate whether a job can be answered twice,
leaked or left waiting forever. Today those rules live in about 300 lines of
main-thread code (`host/Workers.swift:826` to `:1165`) and are checked only
by the seven specs of `examples/workers`, which cannot choose the order in
which a reply, a `CANCEL` and a timer arrive. Every later issue in this area
changes this state machine: jobs move to coroutines, wait, are preempted,
and answer in batches. Each of those issues grows this one model, so the
model of the pool as it is comes first.

This issue has no author-facing API and changes no behaviour.

## Host work

The pool's decisions move into a type that starts no thread, which is what
"Unit-test the Swift host in the check gate" asks of this file. `WorkPool`
(`host/Workers.swift:826`) keeps `slots`, `queue`, `jobs` and the counters,
and gains the transitions that are methods of `Host` today. Their names
are the ones the model and the recorded transitions use:

| Transition | Today | Runs on |
|---|---|---|
| `submit(j)` | `startWork`, `host/Workers.swift:871` | main thread |
| `pump` | `pumpWork` and `freeSlot`, `:933` and `:955` | main thread |
| `admit(j, t)` | the worker takes its order, `:516` | the worker |
| `finished(j, t)`, `faulted(j, t)`, `stopped(j, t)` | the end of `run`, `:516` to `:575` | the worker |
| `postAnswer(j)` | the reply closure, `:972` | the worker |
| `deliverAnswer(j)` | `workerReplied`, `:997` | main thread |
| `cancel(j)` | `cancelWork`, `:1079` | main thread |
| `timedOut(j)` | `timedOut`, `:1103` | main thread |
| `overran(j)` | `overran`, `:1116` | main thread |
| `stopRequest(j)` | `stopWorker`, `:1126` | main thread |
| `teardown` | `teardownWorkers`, `:1156` | main thread |

Each main-thread transition returns what the host must then do (post an
order to a worker, start one, send a result to the engine, set a stop
flag), and `Host` does it. The workers, the timers and the engine stay
where they are. Each transition is recorded with one call to
`Observe.transition`, which costs nothing unless a capture is being
taken. No symbol joins the catalog.

## Modelling

Quint, validated from captures: the worker's side of every job runs off
the main thread. `models/worker_pool.qnt` models `WorkPool` and the
workers it drives, with a pool limit of 2, three jobs and one preparation
key in its checked instance. Its state is the model's copy of `slots`
(each with its job, its prepared key and its count of forgets in flight),
`queue`, `jobs`, each job's phase on its worker, and the answers posted
and not yet delivered. Ghost variables record what the engine was sent
for each request id.

The job's half takes its vocabulary from the model the coroutine spike
validated against real logs (`spike/models/worker_wait.qnt` in the
spike's worktree: `submit`, `admit`, `stopRequest`, `stopped`, `faulted`,
`finished`), so that model's waiting half can be added to this one
unchanged by "Let a worker job wait without holding a pool slot".
`step` calls each action in `any { … }` and there is no `lastAction`
variable.

Invariants:

- `invOneOutcome`: the engine gets at most one result for a request id,
  whatever order `deliverAnswer`, `cancel` and `timedOut` come in;
- `invNoAnswerAfterCancel`: a cancelled request's answer never enters Roc
  (`host/Workers.swift:994` states this in a comment);
- `invSlots`: the slots in the pool never exceed `limit`;
- `invPlacesAgree`: a job is in the queue, on one slot, or gone, and a
  slot's job points back at it;
- `invStoppedSlotLeftPool`: a stopped worker's slot is out of `slots` before
  any later `pump`;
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
transition. Two crossings are split into what is posted and what is
delivered: an order is `pump` on the main thread and `admit` on the
worker, and an answer is `postAnswer` and `deliverAnswer`. A worker never
waits for the main thread: it posts and goes on. The model takes `JOBS`,
`LIMIT` and `KEYS` as constants, and defines `restore`, which builds a
state from an `Observe.snapshot`, and `matches`, which compares one. The
captures are the worker specs' runs (`tests/apps/workers`, which holds
what `examples/workers` covers today) under
`ROC_HOST_OBSERVE=lossless`.

The spike's findings on validation are constraints here. A flat chain of
`.then()` passed at 60 steps and failed at 100, so a log is checked as a
tree of 16-step runs. Checking keeps a record for every job at every
step, so a capture is cut into chunks of 100 to 2,000 steps at seam
states, each chunk starting from `restore` of a snapshot. The spike
validated its standalone runtime and never the real host's pool; this
issue is where the real pool is first checked against its logs.

From Windows, as precedent:
`roc-native-windows/models/worker_scheduler.qnt` supplies `invSlots`,
`invNoDeadlock` and `invPlacesAgree`. Its budget, eviction-for-memory and
re-run rules have no counterpart here, because this host never evicts a
running job or runs one twice. The pool's prepared-state placement
(`host/Workers.swift:928`) has no Windows model and is new.
`roc-native-windows/models/effect_pool.qnt`'s
`invNoStaleAnswerAfterCancel` and `invAtMostOneTerminalOutcome` are the
source of the first two invariants.

Host test. `host/tests/WorkerPoolModelTests.swift` drives the real
`WorkPool` type: it replays traces the model generates, restates each
witness run as a case of the same name, and runs a seeded walk of 10,000
steps that applies the model's actions and checks every invariant after
each, as `host-scheduler/src/wait_model.rs` does on Windows.

roc-star. None: this issue has no Roc.

## Tests

The worker specs pass unchanged, which shows the move of the transitions
changed nothing an app sees. The model, its host test and the validation
of the specs' captures join the gate through the three tooling issues
this depends on.

## Documentation

- `docs/architecture-services.adoc`, "Workers", "The pool" (explanation): name the
  model and the invariants beside the prose rules they check, with a
  Mermaid state diagram of a job from `submit` to its one outcome.
- `docs/conventions.adoc`, the table of models (reference): this model,
  its host test, and that it is validated from captures.
- Release notes: nothing, since no behaviour changes.

## Examples

None. The pool has no screen of its own; the captures come from
`tests/apps/workers`.

## References

- The spike's model and its validation:
  `plans/spike/worker-coroutines.md`,
  "Trace validation".
- roc-native-windows `models/worker_scheduler.qnt`,
  `models/effect_pool.qnt`, `models/README.md`;
  `host/crates/host-scheduler/src/wait_model.rs`.
- `docs/architecture.adoc`, "Workers" (this repository).
