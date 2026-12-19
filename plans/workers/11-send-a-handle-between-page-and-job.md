---
title: Send a process or connection between the page and a job
area: workers
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Give a job's handles kinds, caps and a close when the job ends", "Run other programs from a worker task with `Cmd`", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Cmd.roc, platform/Worker.roc, platform/WorkerRuntime.roc, host/Files.swift, host/Workers.swift, models/handle_table.qnt, host/tests/HandleTableModelTests.swift, tests/star/services, AGENTS.md, tests/apps/cmd, examples/contacts, docs/ui.adoc, docs/background.adoc, docs/architecture-services.adoc]
---

Once this lands a task can answer with a running `Process`, the page can
keep it in state, and a later task can be sent it to carry on: write a
line, read the reply, hand it back. The same rule serves a `Tcp`
connection kept between requests and a `Pty` session's control. Today only
files cross. A job's order carries `[FileEntry]`
(`host/Workers.swift:394`), its answer names finished files
(`host/Workers.swift:557` to `:565`), and "Give a job's handles kinds, caps
and a close when the job ends" refuses any other kind in an answer.

## Proposed API

A handle type of a moving kind becomes sendable on the worker wire. For
`Process` that is two functions, as on Windows (`platform/Cmd.roc`):

```roc
Process :: { handle : EngineHost.HostHandle }.{
	encoder_for : encoding -> (Process, state -> Try(state, err))
	parser_for : encoding -> (state -> Try({ value : Process, rest : state }, err))
}

## One step of a conversation with a program the page keeps.
ask_line : Worker.Task({ repl : Cmd.Process, line : Str }, { repl : Cmd.Process, reply : Str }, Cmd.LineError)
ask_line = Worker.task({
	name: "example.org/repl/ask",
	run!: |{ repl, line }| {
		repl.write!(line.to_utf8().append('\n')) ? |_| Closed
		reply = first_line!(repl)?
		Ok({ repl, reply })
	},
})
```

The rules, which are Windows' (`docs/architecture.adoc`, "A handle sent
between page and job moves"):

- A process or connection moves when a request or an answer carries it.
  The receiver holds it and the sender's copy answers `Closed` from then
  on. Two holders never use one at once.
- A file is different: sending it copies access, as today.
- One message carries at most 64 handles.
- A moving handle cannot be sent to a preparation, whose state outlives
  the request; the request answers `Lost(ExclusiveInPreparation)`.
- A request that names a handle already moved or closed answers
  `Lost(HandleUnavailable)`.
- On the page a `Process` can be kept, sent and dropped. Every effect on
  it there answers `WrongContext`.

## Host work

Roc side. `platform/HandleWire.roc` arrives with the engine upgrade, which
ports it for files; it attaches a handle of any kind to a request or an
answer, and the engine never reads the kind. This issue adds the two
functions to `Process` and the two refusals to `WorkerRuntime`.

Host side. The page's table (`fileHandles`, `host/Files.swift:175`) and
each instance's table are both `HandleTable`s, each used in one place at a
time. A
move takes the resource out of one and puts it in the other:

- Request. On the main thread, `startWork` resolves each handle the request
  names (`host/Workers.swift:871`). For a `moves` kind it takes the
  `HostResource` out of the page's slot, which stays allocated and resolves
  to nil, so a later use answers `Closed`. The resource rides in the
  `JobOrder`. The instance mints a slot for it under the job's caps when it
  takes the order.
- Answer. The worker takes the resource out of its table before the call's
  drain and puts it in the `JobOutcome`. `deliverWork`
  (`host/Workers.swift:1051`) mints it in the page's table, where today it
  mints files.
- A request cancelled or timed out before a worker took its order closes
  the resources in the order, on the main thread. A job stopped after it
  took them closes them with its table. Either way the page's copy is
  already dead, and the page sees `Timeout` or `Lost` for the request.
- On the page, dropping the handle calls `close()` on the main thread,
  which must not wait: for a process that is `killpg` and a later reap.

A resource is only ever touched by the instance whose table holds it, or
by the main thread for the page's, and it changes tables inside a message,
so it needs no lock of its own. A resource with an operation in flight is
pinned and cannot be sent: the request is refused, since the job that
holds it is the one in the operation. The
app-wide counts do not change on a move; the per-job count moves with it.

This changes a standing rule. `AGENTS.md` says "only bytes and `FileEntry`
values cross between instances", and "Give the host's handle table a kind
for each resource" asks any issue that moves another kind to argue for it.
The argument: a `FileEntry` may cross because it is an immutable value two
instances can hold at once. A process or a socket may cross because
exactly one instance holds it at a time, and the sender's slot is emptied
by the sender before the message is posted. Nothing Roc owns
crosses in either case. The last sentence of the invariant "Roc runs on the main
thread, or in a worker instance that is in one place at a time", in
`AGENTS.md` and in `docs/architecture-services.adoc`, "Workers", becomes "Only
bytes, `FileEntry` values and moved resources cross between instances".

No symbol joins the catalog.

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

What the host records: `sendInRequest`, `deliverAnswer`, `cancelQueued`,
`pageDrop` and `submitRefused` on the main thread, and `takeOrder`,
`answerWith` and `stopHolder` on the executor running the job. A move is
the crossing that is split: `sendInRequest` posts it and `takeOrder`
delivers it, and `answerWith` and `deliverAnswer` are the same the other
way. Captures come from the specs below and from Contacts' specs once its
database is kept between jobs.

Host test. `host/tests/HandleTableModelTests.swift` adds a second table and a
message type, replays traces the model generates, restates the five runs
as cases, and extends its random walk.

roc-star. `tests/star/services/correctness.roc` gains: for any payload with
any mix of files and processes up to 64, encoding then parsing gives the
same handles in the same order with each one's kind; a parser asked for one
kind and handed another refuses; 65 handles are refused before the request
is sent. `tests/star/services/perf.roc` gains: encoding a request with `n`
handles, `n` from 1 to 64, `max_growth: Linear`.

## Tests

Specs in `tests/apps/cmd`, on a process fixture that echoes lines:

- a task answers a `Process`, the page keeps it, a second task is sent it,
  writes a line and reads the echo, and hands it back, three times over;
- the page uses its own copy after sending: the effect shows `Closed`;
- sending it to a preparation shows `Lost(ExclusiveInPreparation)`;
- the page drops it: `(expect-processes 0)`;
- a request carrying it is cancelled while queued: `(expect-processes 0)`.

## Documentation

- `docs/ui.adoc`, "Workers" (reference): "Handles in a request or an answer": the move
  rule, the 64-handle limit, the preparation rule, and what the page may do
  with a handle.
- `docs/background.adoc`, "Run other programs" (how-to): "Keep a program between
  requests", with the task above.
- `docs/architecture-services.adoc`, "What a job opens belongs to the host"
  (explanation): the
  move, the two tables, and what happens to a handle in a cancelled
  request. "Workers" and `AGENTS.md`: the crossing rule as restated above.
- Release notes: "A `Process` can be returned from a task, kept by the
  page and sent to another task."

## Examples

Contacts (`examples/contacts`): the page keeps the open database and sends
it to each job that reads or writes, so the file is opened once. The
database's kind arrives with "Keep a SQLite database open between jobs",
which uses the move this issue adds; this issue ships with `Process` and
the specs of `tests/apps/cmd`.

## References

- roc-native-windows `platform/HandleWire.roc`, `platform/Cmd.roc`
  (`encoder_for`, `parser_for`), `host/crates/host-handles/src/slot.rs`
  (`Sharing`), `models/host_handles.qnt`; `docs/architecture.adoc`, "A
  handle sent between page and job moves"; `docs/apps.adoc`, "Reuse a
  connection".
