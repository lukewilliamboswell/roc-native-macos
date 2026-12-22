---
title: Move a handle between the page and a job
area: workers
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Give a job's handles kinds, caps and a close when the job ends", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Worker.roc, platform/WorkerRuntime.roc, host/core/HandleTable.swift, host/workers/WorkPool.swift, host/workers/WorkerThread.swift, host/app/Host.swift, models/handle_table.qnt, host/tests/HandleTableModelTests.swift, tests/star/services/, AGENTS.md, docs/services.adoc, docs/architecture-services.adoc]
---

Once this lands a task can answer with something open, the page can keep it
in state, and a later task can be sent it to carry on. That is what a
database, a connection, a running program and a device have in common, and
each of their plans adds only its own part. Today only files cross. A job's
order carries `[FileEntry]` (`host/workers/WorkerThread.swift`), its answer
names finished files, and "Give a job's handles kinds, caps and a close when
the job ends" refuses any other kind in an answer.

The first kind to move is a SQLite database, in "Keep a SQLite database open
between jobs", which lands next. A `Process` moves from the start in "Run
other programs from a worker task with `Cmd`". `Tcp`, `Pty`, serial ports and
HID devices follow with their plans.

## Proposed API

A handle type of a moving kind becomes sendable on the worker wire with two
functions, as on Windows (`platform/Cmd.roc`). This change makes them work
for any kind. For a database they are:

```roc
Db :: { handle : EngineHost.HostHandle }.{
	encoder_for : encoding -> (Db, state -> Try(state, err))
	parser_for : encoding -> (state -> Try({ value : Db, rest : state }, err))
}
```

The rules, which are Windows' (`docs/architecture.adoc`, "A handle sent
between page and job moves"):

- A process or connection moves when a request or an answer carries it.
  The receiver holds it and the sender's copy answers `Closed` from then
  on. Two holders never use one at once.
- A kind that never changes copies access when it is sent, as a file does today.
  The host carries it by the same path. A drawing from a job is the next such
  kind.
- One message carries at most 64 handles (`TooManyHandles` / contract
  refusal beyond 64).
- A moving handle cannot be sent to a preparation, whose state outlives
  the request; the request answers `Lost(ExclusiveInPreparation)`.
- A request that names a handle already moved or closed answers
  `Lost(HandleUnavailable)`.
- On the page a moving handle can be kept, sent and dropped. Every effect on
  it there answers `WrongContext`.

## Host work

Roc side. `platform/HandleWire.roc` arrives with the engine upgrade, which
ports it for files; it attaches a handle of any kind to a request or an
answer, and the engine never reads the kind. This issue adds the two refusals
(`ExclusiveInPreparation`, `HandleUnavailable`) to `WorkerRuntime`.

Host side. `Host.pageHandles` (`host/core/HandleTable.swift`) and each
instance's `HandleTable` are both touched in one place at a time. A move
takes the resource out of one and puts it in the other without ever
double-closing or reusing a stale token:

- Request. On `@MainActor`, `startWork` (`host/workers/WorkPool.swift`)
  resolves each handle the request names. For a `moves` kind it extracts
  the `HostResource` from `Host.pageHandles`, marks the sender slot
  retired-moved, so a call with the page's old token answers `Closed` and a
  later drop never triggers `close()`. This needs a state of the slot, for
  as long as Roc holds the old box: today a token that finds no resource is a
  contract fault, because only a mistake in a module can cause that. The resource rides in `JobOrder`; the worker instance
  mints a fresh slot/generation for it under the job's `perJob` cap when
  it takes the order.
- Answer. The worker extracts the `HostResource` from its table (bumping
  generation and retiring the sender slot without calling `close()`)
  before the call's drain and puts it in `JobOutcome`. `deliverWork`
  (`host/workers/WorkPool.swift`) mints it into `Host.pageHandles` via
  `engine.handles` (`roc_engine_handles`).
- A request cancelled or timed out before a worker took its order closes
  the resources in `JobOrder` once on `@MainActor`. A job stopped after
  it took them closes them once in its table's `discard()`. Either way
  the page's copy is already dead, and the page sees `Timeout` or `Lost`.
- A handle pinned by an in-flight operation (`inFlight > 0`) cannot be
  moved in a request or answer and is refused cleanly before mutating
  either table.
- On the page, dropping the last box calls `close()` via `pageHandles`
  drain on `@MainActor`, which must not wait (for a process, `killpg` +
  Cancel Dispatch sources + deferred reap).

A resource is only ever touched by the instance whose table holds it, or
by `@MainActor` for `pageHandles`, and it changes tables inside a
message, so it needs no lock of its own. The `perApp` count does not
change on a move; the `perJob` count decrements on send out of a job and
increments on receive into a job.

This updates the standing rule in `AGENTS.md` ("Roc runs on the main
thread, or in a worker instance that is in one place at a time") and
`docs/architecture-services.adoc` ("Workers") to state: "Only bytes,
`FileEntry` values, unchanging resources that are shared, and moved resources
cross between instances." A
moved resource is safe because its ownership is exclusive and the
sender's slot is retired before the message is posted; nothing Roc owns
crosses.

No symbol joins `host/interfaces.json`.

## Modelling

Quint, validated from captures. `models/handle_table.qnt` gains the page's
table, a second job, and
the slot state `Moved`. New actions: `sendInRequest`, `takeOrder`,
`answerWith`, `deliverAnswer`, `cancelQueued`, `stopHolder`, `pageDrop`,
and `submitRefused` (a duplicate, a dead handle, or a preparation).

New invariants, after `roc-native-windows/models/host_handles.qnt`:

- `invExclusiveOneHolder`: a moving resource is in exactly one table or
  one message;
- `invNoUseAfterMove`: the sender's token resolves to nil after the send;
- `invMovedHoldsNoResource`;
- `invRefusedMovesNothing`: a refused request leaves every handle where it
  was;
- `invClosedOnce` and `invNoLeakAtQuiescence` restated across both tables
  and messages in flight.

Witness runs, named as on Windows: `sentHandleDeadOnPageAnswerIsNewTest`,
`duplicateOrRefusedMovesNothingTest`, `cancelledWhileQueuedDestroysTest`,
and two new ones, `stopAfterTakeClosesOnceTest` and
`pageDropWhileRequestInFlightTest`.

What the host records, through `Observe.transition("handle_table", ...)`:
`sendInRequest`, `deliverAnswer`, `cancelQueued`, `pageDrop` and
`submitRefused` on `@MainActor`, and `takeOrder`, `answerWith` and
`stopHolder` on the executor running the job. A move is the crossing
that is split: `sendInRequest` posts it and `takeOrder` delivers it, and
`answerWith` and `deliverAnswer` are the same the other way.
`Observe.snapshot` + `scripts/src/Trace.roc` (`ROC_HOST_OBSERVE=lossless`)
validate captures. The first ones come with "Keep a SQLite database open
between jobs", from `tests/apps/sqlite` and Contacts.

Host test. `host/tests/HandleTableModelTests.swift` adds a second table
and a message type, replays generated ITF traces, restates the five
witnesses as cases, and extends its seeded walk in plain, ASan, and TSan
builds.

roc-star. `tests/star/services/correctness.roc` gains: for any payload with
any mix of files and moving handles up to 64, encoding then parsing gives the
same handles in the same order with each one's kind; a parser asked for one
kind and handed another refuses; 65 handles are refused before the request
is sent. `tests/star/services/perf.roc` gains: encoding a request with `n`
handles, `n` from 1 to 64, `max_growth: Linear`.

## Tests

The host test drives the real tables and `WorkPool` with the counting test
resource of "Give a job's handles kinds, caps and a close when the job ends":

- a job answers a resource, the page keeps it, a second job is sent it and
  hands it back, three times over, with one resource open throughout;
- the page's own copy is dead after sending;
- sending it to a preparation answers `ExclusiveInPreparation`;
- the page drops it, or a request that carries it is cancelled while queued,
  and it closes once;
- a resource of a second kind that copies access is sent and answered, both
  sides use it at once, and it closes with the last of them.

The plan of each kind adds the same cases as specs of its own fixture.

## Documentation

- `docs/services.adoc`, "Workers" (reference): "Handles in a request or an
  answer": the move rule, the 64-handle limit, `ExclusiveInPreparation`,
  `HandleUnavailable`, and what the page may do with a handle.
- `docs/architecture-services.adoc`, "What a job opens belongs to the host"
  (explanation): the move, `Host.pageHandles` and instance tables,
  in-flight pin refusal, and what happens to a handle in a cancelled
  request. "Workers" and `AGENTS.md`: the crossing rule as restated above.
- Release notes: nothing until the first kind moves.

## Examples

None of its own. Contacts keeps its database open with it in the next plan.

## Performance

- **What can grow:** Handles in a message (up to 64) and how often one has moved. A move must cost the same whatever the resource holds and how often it moved.
- **Record:** The roc-star suite `tests/star/services/perf.roc`, and a scenario in `bench/app` that sends 1, 8 and 64 files in one request, and the database round trips of the next plan.
- **Expected cost:** A move is constant work for each handle: no new descriptor or buffer. The request's command bytes grow with the handle count only, and are a bound in a spec. The tenth round trip allocates what the first did.
- **Look for:** A scan of the page's table for each token. Buffered output copied when its owner changes. A table slot that stays behind on every trip.
- **Queries:** `growth`, `turns`, `effects`, `workers`, `allocations` and `resources` (open handles by kind, which each round trip leaves as it was).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `WorkerRuntime` carries a handle of any kind through `HandleWire`, enforces the 64-handle message cap and rejects moved handles in `prepare!` (`Lost(ExclusiveInPreparation)`) and stale/moved tokens (`Lost(HandleUnavailable)`).
- [ ] `host/core/HandleTable.swift` and `host/workers/WorkPool.swift` transfer exclusive ownership cleanly between `Host.pageHandles` and instance tables without double-closing, stale token reuse, or moving pinned (`inFlight > 0`) handles, closing moved handles once on queued cancel, stop, or page drop.
- [ ] `AGENTS.md` and `docs/architecture-services.adoc` update the crossing rule to include moved exclusive resources.
- [ ] `models/handle_table.qnt` (with `Moved`, all 6 invariants, and 5 witnesses) passes `quint test` and `quint run --mbt`; `host/tests/HandleTableModelTests.swift` passes in plain/ASan/TSan builds.
- [ ] `tests/star/services/{correctness,perf}.roc` (`max_growth: Linear`), the round-trip, closed, preparation, drop and cancel cases of the host test, `docs/`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows `platform/HandleWire.roc`, `platform/Cmd.roc`
  (`encoder_for`, `parser_for`), `host/crates/host-handles/src/slot.rs`
  (`Sharing`), `models/host_handles.qnt`; `docs/architecture.adoc`, "A
  handle sent between page and job moves"; `docs/apps.adoc`, "Reuse a
  connection".
