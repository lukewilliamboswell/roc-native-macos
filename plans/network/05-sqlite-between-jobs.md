---
title: Keep a SQLite database open between jobs
area: network
kind: feature
size: S
depends_on: ["Query SQLite databases from a worker job with `Sqlite`", "Send a process or connection between the page and a job", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [platform/Sqlite.roc, host/effects/Sqlite.swift, host/workers/Workers.swift, host/tests/, models/sqlite_db.qnt, tests/star/sqlite/, cli/Spec.roc, scripts/src/Spec.roc, examples/contacts, tests/apps/sqlite, docs/connections.adoc, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc]
---

A job can answer with the `Db` it opened, the page can keep it in a cell, and a later job can take it and run the next statement on the same connection. An app that searches its database as a person types then opens it once, and a temporary table or a prepared cache made by one job is there for the next. After "Query SQLite databases from a worker job with `Sqlite`" a `Db` lives in one job: the handles issue it builds on refuses a handle that moves in a job's answer with a contract fault, so every search reopens the database.

## Proposed API

`Db` gains the three derived/codec members a value needs to travel in a job's request and answer, matching `roc-native-windows/platform/Sqlite.roc` (handle kind `84`):

```roc
Db :: { handle : EngineHost.HostHandle }.{
	...
	## Structural equality: two values are equal when they name the same open database.
	is_eq : _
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

Sending a `Db` moves it (`Sending.moves` on `HandleKind` `84`). The sender's copy answers `Closed` from then on, and one job at a time holds a connection. Nothing differs from Windows.

## Host work

The move itself, the ledger of who holds a handle and what happens to a handle in a request that is cancelled while queued, belong to "Send a process or connection between the page and a job". This issue is what a database adds.

- A connection moves only when it is idle. No statement outlives a hosted call, so the one thing to check is a transaction: a `Db` sent while `sqlite3_get_autocommit` answers 0 is a contract fault (`Lost(Contract)`) of the job that sent it. `transaction!` is a scope, so only a job that streams the `Db` out from inside `run!` can do this.
- Moving a `Db` between jobs is safe with `sqlite3_progress_handler` because `network/04` installs the handler with `nil` `userData` (never a pointer to the opening job's context) and reads `zl_current()` directly inside the C callback to check the currently running job's stop flag. After a move, there is no dangling pointer even after the opening job has ended and been freed, and a stop of the old holder never affects the new holder.
- While the page holds a database, nothing runs on it: the page's entry points are pure (`platform/main.roc`), and calling `query!`, `execute!`, `transaction!`, or `close!` on the page answers `WrongContext` (`254`). When the page drops it, `close()` runs on the main thread and hands the connection to the serial close queue (`roc-native-macos.sqlite-close`), which calls `sqlite3_close_v2` without blocking the main thread.
- A database that arrives in a job counts toward that job's cap of 4 (`TooManyDatabases({ limit: 4 })` / `Lost(ResourceLimit)` if a request transfers more than 4 open databases to one job, closing transferred handles on refusal) and stays inside the app's 16.
- A job stopped while it holds a database closes it, wherever it was opened. The page's cell then holds a dead handle, the next job answers `Closed`, and the app opens a fresh one. Cancelling a slow query works this way on Windows too.

The connection is opened with `SQLITE_OPEN_FULLMUTEX`, and SQLite allows a connection to be used from different threads at different times, which one job already does when it changes executors. A database with a call in flight is pinned and cannot be sent; a job cannot be inside a call and answer at once, so Roc never meets that refusal. No symbol joins the catalog.

## Modelling

Quint. `models/sqlite_db.qnt` gains a third holder, `Page`, and the moves. New actions: `sendToJob` (in a request), `startJob`, `answerToPage`, `cancelQueued`, `pageDrop` and `stopHolder`. It checks, beside the invariants it has:

- `invOneHolder`: a database is held by the page, one queued request or one job, and by no two;
- `invMovedCopyIsDead`: a call through the sender's copy answers `Closed` and reaches no SQLite function;
- `invNoTransactionCrossesMove`: a database in a transaction never changes holder;
- `invStopHitsCurrentHolder`: a stop set on a job ends only statements that job is running;
- `invCancelledRequestCloses`: a database in a request cancelled while queued is closed once.

Witness runs to keep: `stopOldHolderAfterMoveTest`, `cancelWhileQueuedClosesTest`, `answerThenReuseTest`, `useAfterSendAnswersClosedTest`, `stopNewHolderClosesTest`. `host/tests/SqliteDbModelTests.swift` gains the same actions and the five witness runs as cases of the same names. The general rules of a moved handle are modelled once, in `models/handle_table.qnt`, by "Send a process or connection between the page and a job"; the precedent is `roc-native-windows/models/host_handles.qnt` (`invNoUseAfterMove`, `invExclusiveOneHolder`).

Validated from captures, as the model already is. Under `ROC_HOST_OBSERVE=lossless`, `sendToJob`, `cancelQueued` and `pageDrop` are recorded on the main thread and `startJob` on the executor running the job that takes the request. An answer that carries a database is a split crossing: that executor records `answerPosted` before it hops, and the main thread records `answerToPage` when the hop runs, so a stop that lands between them is a trace the model allows. `stopHolder` is the main thread's `stopRequest` with the holder it found. `restore` and `matches` gain each database's holder. Captures come from Contacts' specs, where every search sends the database and gets it back, and from `tests/apps/sqlite`, where Cancel stops the job that holds it.

roc-star. `tests/star/sqlite/correctness.roc` gains one property: a generated record that holds a `Db` among other fields encodes to one attachment and decodes to a record whose `Db` is equal by `is_eq`, whatever the fields around it, and rejects mismatched handle kinds (`WrongKind`). `tests/star/sqlite/perf.roc` gains one `Bench.workload`, encoding an answer that carries a `Db` beside n rows, `max_growth: Linear` over 64 to 65,536.

## Tests

Specs run the system's SQLite, as before.

- `(expect-databases :open 1)` is a new expectation that reads how many databases the host holds open. Contacts' `search-select` spec types three searches and expects one open throughout.
- In the fixture `tests/apps/sqlite`, a spec cancels the slow query and expects no open database, then runs another query and expects one.
- The same fixture sends a `Db` and then uses its own copy, and shows `Closed`, and tests that dropping a `Db` on the page closes it (`(expect-databases :open 0)`).
- `host/tests/SqliteTests.swift` tests that moving a `Db` to a second job after the opening job has ended (and its context has been freed), then stopping the second job mid-query, interrupts cleanly via `sqlite3_progress_handler` with zero use-after-free under plain, ASan, and TSan builds; that attempting to stream/return a `Db` mid-transaction fails with `Lost(Contract)` without moving the handle; and that sending >4 `Db` handles in one request fails cleanly with zero leaked handles.

## Documentation

- `docs/services.adoc`, "SQLite" (reference): a `Db` can be answered and sent, sending moves it, what `Closed` means after a move or a stop, and that a transaction cannot cross a job.
- `docs/connections.adoc`, "Keep an app's data in SQLite" (how-to), gains a step: open once, keep the `Db` in a cell, send it with each job and take it back from the answer, and reopen on `Closed`.
- `docs/specs.adoc`, "Expectations" (reference): `expect-databases`.
- `docs/architecture-services.adoc`, "SQLite" (explanation): the idle rule, why `sqlite3_progress_handler` with `nil` `userData` and `zl_current()` stays safe across moves after the opening job ends, and who closes a database in each case; the state diagram gains the holder.
- Release notes: "A `Sqlite.Db` can travel in a job's request and answer, so an app keeps one connection across jobs."

## Examples

Contacts (`examples/contacts`) is the home. The book's database is opened once, by the job that loads the first page, and its `Db` is kept in a cell; each search, save and import sends it and takes it back from the answer. The open database is the handle Contacts sends to a job, by the sending that "Send a process or connection between the page and a job" adds. A search typed quickly supersedes the one before it, and a job stopped that way drops the connection, so the next one opens a fresh one.

What a reader learns from the new code: the shape of a task that takes a `Db` and answers with it, where the page keeps it between jobs, and what to do when a job comes back `Closed`. The comments say why the connection is reopened and never shared.

The README does not change. A stopped slow query and a use after a send are specs of the fixture `tests/apps/sqlite`.

## Decisions

- Require `Db` to be idle (autocommit on, no statement in flight) across job boundaries, rejecting a `Db` sent mid-transaction with `Lost(Contract)` rather than carrying open transaction state between jobs. This keeps `transaction!` strictly scoped to a single job execution.
- Keep a single `sqlite3_progress_handler` registration with `nil` `userData` (reading `zl_current()` directly for the active job's stop flag) rather than re-registering per move, eliminating any dangling pointer to the opening job after it ends.

## Performance

- **What can grow:** searches typed one after another, open databases (to 16) and rows answered with the `Db`. Moving a `Db` must cost the same whatever the database's size, and must open nothing.
- **Record:** Contacts' `search-select` spec, which types three searches, and the cancel spec in `tests/apps/sqlite`. Add a scenario in `bench/app` that runs 1, 10 and 100 searches on one kept `Db`.
- **Expected cost:** one open for the session, checked with `(expect-databases :open 1)`. Each search is one job and one answer turn, with one handle moved and allocations the same for the tenth search as for the first. A superseded search reopens once. No close or checkpoint on the main thread.
- **Look for:** a reopen on every search because a superseded job dropped the connection, the answered `Db` kept beside the old cell value, and rows copied again to travel with the handle.
- **Queries:** `workers`, `effects`, `turns` and `allocations`. `transitions` counts `open` and `closerRuns` in a lossless capture.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Sqlite.Db` exposes derived `is_eq : _`, `encoder_for`, and `parser_for` matching `HandleWire` for handle kind `84` (`Sending.moves`).
- [ ] `host/effects/Sqlite.swift` and `host/workers/Workers.swift` reject moving a `Db` with an active transaction (`sqlite3_get_autocommit == 0`) with `Lost(Contract)`, enforce the 4-per-job / 16-per-app caps on move, rely on `sqlite3_progress_handler` with `nil` `userData` reading `zl_current()` so moved handles hold no dangling pointer to the opening job, return `Closed` on use-after-move and `WrongContext` (`254`) on page calls, and close on page drop via `roc-native-macos.sqlite-close`.
- [ ] `models/sqlite_db.qnt` passes `quint test` and `quint run --mbt` (all 5 new invariants and 5 witnesses); `host/tests/SqliteDbModelTests.swift` and `host/tests/SqliteTests.swift` (including stopping a moved `Db` mid-query after the opening job has ended) pass under plain/ASan/TSan; capture validation passes on `examples/contacts` and `tests/apps/sqlite`.
- [ ] `tests/star/sqlite/{correctness,perf}.roc` (`max_growth: Linear`), `cli/Spec.roc` / `scripts/src/Spec.roc` (`expect-databases`), `examples/contacts`, and `tests/apps/sqlite` specs pass; `docs/services.adoc`, `docs/connections.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, and release notes are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Sqlite.roc` (`encoder_for`, `parser_for`), `platform/HandleWire.roc`, `examples/database-browser/README.md` ("The browser moves a connection between jobs"), `roc-native-windows/models/host_handles.qnt`, all in roc-native-windows.
- https://sqlite.org/threadsafe.html
- https://sqlite.org/c3ref/get_autocommit.html
