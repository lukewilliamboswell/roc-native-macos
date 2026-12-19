---
title: Keep a SQLite database open between jobs
area: network
kind: feature
size: S
depends_on: ["Query SQLite databases from a worker job with `Sqlite`", "Send a process or connection between the page and a job", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [platform/Sqlite.roc, host/Sqlite.swift, host/tests/, models/sqlite_db.qnt, tests/star/sqlite/, cli/Spec.roc, scripts/src/Spec.roc, examples/contacts, tests/apps/sqlite, docs/connections.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/ui.adoc]
---

A job can answer with the `Db` it opened, the page can keep it in a cell, and a later job can take it and run the next statement on the same connection. An app that searches its database as a person types then opens it once, and a temporary table or a prepared cache made by one job is there for the next. After "Query SQLite databases from a worker job with `Sqlite`" a `Db` lives in one job: the handles issue it builds on refuses a handle that moves in a job's answer with a contract fault, so every search reopens the database.

## Proposed API

`Db` gains the three members a value needs to travel in a job's request and answer, as on Windows (`platform/Sqlite.roc`, wire kind 84):

```roc
Db :: { handle : EngineHost.HostHandle }.{
	...
	## Two values are equal when they name the same open database.
	is_eq : Db, Db -> Bool
	## How a `Db` is written to and read from a job's request or answer.
	encoder_for : encoding -> (Db, state -> Try(state, err))
	parser_for : encoding -> (state -> Try({ value : Db, rest : state }, err))
}
```

```roc
page : Worker.Task({ db : Sqlite.Db, skip : U64 }, { db : Sqlite.Db, rows : List(Sqlite.Row) }, Sqlite.QueryError)
page = Worker.task({
	name: "example.org/orders/page",
	run!: |{ db, skip }| {
		found = db.query!({ sql: "SELECT id, total FROM orders ORDER BY id", max_rows: 500, skip_rows: skip })?
		Ok({ db, rows: found.rows })
	},
})
```

Sending a `Db` moves it. The sender's copy answers `Closed` from then on, and one job at a time holds a connection. Nothing differs from Windows.

## Host work

The move itself, the ledger of who holds a handle and what happens to a handle in a request that is cancelled while queued, belong to "Send a process or connection between the page and a job". This issue is what a database adds.

- A connection moves only when it is idle. No statement outlives a hosted call, so the one thing to check is a transaction: a `Db` sent while `sqlite3_get_autocommit` answers 0 is a contract fault of the job that sent it. `transaction!` is a scope, so only a job that streams the `Db` out from inside `run!` can do this.
- The progress handler finds the stop flag through `WorkerContext.current`, which asks the runtime which instance is running, so after a move it reads the flag of the job that now holds the connection, and a stop of the job that used to hold it does nothing to it.
- While the page holds a database, nothing runs on it: the page's entry points are pure (`platform/main.roc:121-133`). When the page drops it, `close()` runs on the main thread and hands the connection to the close queue, as a job's does.
- A database that arrives in a job counts toward that job's four and stays inside the app's 16.
- A job stopped while it holds a database closes it, wherever it was opened. The page's cell then holds a dead handle, the next job answers `Closed`, and the app opens a fresh one. Cancelling a slow query works this way on Windows too.

The connection is opened with `SQLITE_OPEN_FULLMUTEX` already, and SQLite allows a connection to be used from different threads at different times, which one job already does when it changes executors. A database with a call in flight is pinned and cannot be sent; a job cannot be inside a call and answer at once, so Roc never meets that refusal. No symbol joins the catalog.

## Modelling

Quint. `models/sqlite_db.qnt` gains a third holder, `Page`, and the moves. New actions: `sendToJob` (in a request), `startJob`, `answerToPage`, `cancelQueued`, `pageDrop` and `stopHolder`. It checks, beside the invariants it has:

- `invOneHolder`: a database is held by the page, one queued request or one job, and by no two;
- `invMovedCopyIsDead`: a call through the sender's copy answers `Closed` and reaches no SQLite function;
- `invNoTransactionCrossesMove`: a database in a transaction never changes holder;
- `invStopHitsCurrentHolder`: a stop set on a job ends only statements that job is running;
- `invCancelledRequestCloses`: a database in a request cancelled while queued is closed once.

Witness runs to keep: `stopOldHolderAfterMoveTest`, `cancelWhileQueuedClosesTest`, `answerThenReuseTest`, `useAfterSendAnswersClosedTest`, `stopNewHolderClosesTest`. `host/tests/SqliteDbModelTests.swift` gains the same actions and the five witness runs as cases of the same names. The general rules of a moved handle are modelled once, in `models/handle_table.qnt`, by the issue that adds the move; the precedent is `roc-native-windows/models/host_handles.qnt` (`invNoUseAfterMove`, `invExclusiveOneHolder`).

Validated from captures, as the model already is. `sendToJob`, `cancelQueued` and `pageDrop` are recorded on the main thread and `startJob` on the executor running the job that takes the request. An answer that carries a database is a split crossing: that executor records `answerPosted` before it hops, and the main thread records `answerToPage` when the hop runs, so a stop that lands between them is a trace the model must allow. `stopHolder` is the main thread's `stopRequest` with the holder it found. `restore` and `matches` gain each database's holder. Captures come from Contacts' specs, where every search sends the database and gets it back, and from `tests/apps/sqlite`, where Cancel stops the job that holds it.

roc-star. `tests/star/sqlite/correctness.roc` gains one property: a generated record that holds a `Db` among other fields encodes to one attachment and decodes to a record whose `Db` is equal by `is_eq`, whatever the fields around it. `tests/star/sqlite/perf.roc` gains one `Bench.workload`, encoding an answer that carries a `Db` beside n rows, `max_growth: Linear`.

## Tests

Specs run the system's SQLite, as before.

- `(expect-databases :open 1)` is a new expectation that reads how many databases the host holds open. Contacts' `search-select` spec types three searches and expects one open throughout.
- In the fixture `tests/apps/sqlite`, a spec cancels the slow query and expects no open database, then runs another query and expects one.
- The same fixture sends a `Db` and then uses its own copy, and shows `Closed`.

## Documentation

- `docs/ui.adoc`, "SQLite" (reference): a `Db` can be answered and sent, sending moves it, what `Closed` means after a move or a stop, and that a transaction cannot cross a job.
- `docs/connections.adoc`, "Keep an app's data in SQLite" (how-to), gains a step: open once, keep the `Db` in a cell, send it with each job and take it back from the answer.
- `docs/specs.adoc`, "Expectations" (reference): `expect-databases`.
- `docs/architecture-services.adoc`, "SQLite" (explanation): the idle rule, the stop flag after a move, and who closes a database in each case; the state diagram gains the holder.
- Release notes: "A `Sqlite.Db` can travel in a job's request and answer, so an app keeps one connection across jobs."

## Examples

Contacts (`examples/contacts`) is the home. The book's database is opened once, by the job that loads the first page, and its `Db` is kept in a cell; each search, save and import sends it and takes it back from the answer. The open database is the handle Contacts sends to a job, by the sending that "Send a process or connection between the page and a job" adds. A search typed quickly supersedes the one before it, and a job stopped that way drops the connection, so the next one opens a fresh one.

What a reader learns from the new code: the shape of a task that takes a `Db` and answers with it, where the page keeps it between jobs, and what to do when a job comes back `Closed`. The comments say why the connection is reopened and never shared.

The README does not change. A stopped slow query and a use after a send are specs of the fixture `tests/apps/sqlite`.

## References

- Windows precedent: `platform/Sqlite.roc` (`encoder_for`, `parser_for`), `platform/HandleWire.roc`, `examples/database-browser/README.md` ("The browser moves a connection between jobs"), `roc-native-windows/models/host_handles.qnt`, all in roc-native-windows.
- https://sqlite.org/threadsafe.html
- https://sqlite.org/c3ref/get_autocommit.html
