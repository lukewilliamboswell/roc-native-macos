---
title: Keep a SQLite database open between jobs
area: network
kind: feature
size: M
depends_on: ["Query SQLite databases from a worker job with `Sqlite`", "Move a handle between the page and a job", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [platform/Sqlite.roc, host/effects/Sqlite.swift, host/workers/Workers.swift, host/tests/, models/sqlite_db.qnt, tests/star/sqlite/, cli/Spec.roc, scripts/src/Spec.roc, examples/contacts, tests/apps/sqlite, docs/connections.adoc, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc]
---

A job can answer with the `Db` it opened, the page can keep it in a cell, and a later job can take it and run the next statement on the same connection. An app that searches its database as a person types then opens it once, and a temporary table or a prepared cache made by one job is there for the next. After "Query SQLite databases from a worker job with `Sqlite`" a `Db` lives in one job: the handles issue it builds on refuses a handle that moves in a job's answer with a contract fault, so every search reopens the database.

Contacts has a second cost that this change removes. Its import answers with the whole book, so the page takes all 10,000 contacts in one turn, which is a freeze. The spec `import` accepts it with a limit that names this plan.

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
page : Worker.Task({ db : Sqlite.Db, start : I64 }, { db : Sqlite.Db, rows : List(Sqlite.Row) }, Sqlite.QueryError)
page = Worker.task({
	name: "example.org/orders/page",
	run!: |{ db, start }| {
		found = db.query!({
			sql: "SELECT id, total FROM shown JOIN orders USING (id) WHERE place BETWEEN ?1 AND ?1 + 99 ORDER BY place",
			params: [Int(start)],
		})?
		Ok({ db, rows: found.rows })
	},
})
```

`shown` is the temporary table that an earlier job filled with the order of the current question, so any page costs one page.

Sending a `Db` moves it (`Sending.moves` on `HandleKind` `84`). The sender's copy answers `Closed` from then on, and one job at a time holds a connection. Nothing differs from Windows.

## Host work

The move itself, the ledger of who holds a handle and what happens to a handle in a request that is cancelled while queued, belong to "Move a handle between the page and a job". This issue is what a database adds.

- A connection moves only when it is idle. A statement outlives a hosted call when the job still reads a stream of its rows (`SqliteDatabase.streams`). A stream stays in its job, so before the `Db` moves the host ends the streams that are open on it, as `close!` does, and their next item answers `Closed`. A host test sends a `Db` with a half-read stream. The one thing to refuse is a transaction: a `Db` sent while `sqlite3_get_autocommit` answers 0 is a contract fault (`Lost(Contract)`) of the job that sent it. `transaction!` is a scope, so only a job that streams the `Db` out from inside `run!` can do this. **The hook for this does not exist, and this change adds it:** `HandleTable.send` moves any resource that is open and idle. Give `HostResource` (`host/core/HandleTable.swift`) a question that says whether it may move now. Ask it in `WorkerThread`, where the answer's tokens are checked before `table.send`, so that the refusal moves nothing and gives `contractLost`. The page needs no such check, because a transaction cannot start there.
- Moving a `Db` between jobs is safe with `sqlite3_progress_handler` because `network/04` installs the handler with `nil` `userData` (never a pointer to the opening job's context) and reads `zl_current()` directly inside the C callback to check the currently running job's stop flag. After a move, there is no dangling pointer even after the opening job has ended and been freed, and a stop of the old holder never affects the new holder.
- While the page holds a database, nothing runs on it: the page's entry points are pure (`platform/main.roc`), and calling `query!`, `execute!`, `transaction!`, or `close!` on the page answers `WrongContext` (`254`). When the page drops it, or a request or an answer that has it ends undelivered, `close()` runs on the host's closing queue (`HandleClosing`), so `sqlite3_close_v2` never runs on the main thread and needs no queue of its own.
- A database that arrives in a job counts toward that job's cap of 4 (`TooManyDatabases({ limit: 4 })` for one opened there, and `NotSent(TooManyHandles)` if a request transfers more than 4 open databases to one job, and the page keeps all of them) and stays inside the app's 16.
- A job stopped while it holds a database closes it, wherever it was opened. The page's cell then holds a dead handle, the next job answers `Closed`, and the app opens a fresh one. Cancelling a slow query works this way on Windows too.

The connection is opened with `SQLITE_OPEN_FULLMUTEX`, and SQLite allows a connection to be used from different threads at different times, which one job already does when it changes executors. A database with a call in flight is pinned and cannot be sent; a job cannot be inside a call and answer at once, so Roc never meets that refusal. No symbol joins the catalog.

## Modelling

Quint. `models/sqlite_db.qnt` gains a third holder, `Page`, and the moves. New actions: `sendToJob` (in a request), `startJob`, `answerToPage`, `cancelQueued`, `pageDrop` and `stopHolder`. It checks, beside the invariants it has:

- `invOneHolder`: a database is held by the page, one queued request or one job, and by no two;
- `invMovedCopyIsDead`: a call through the sender's copy answers `Closed` and reaches no SQLite function;
- `invNoTransactionCrossesMove`: a database in a transaction never changes holder;
- `invStopHitsCurrentHolder`: a stop set on a job ends only statements that job is running;
- `invCancelledRequestCloses`: a database in a request cancelled while queued is closed once.

Witness runs to keep: `stopOldHolderAfterMoveTest`, `cancelWhileQueuedClosesTest`, `answerThenReuseTest`, `useAfterSendAnswersClosedTest`, `stopNewHolderClosesTest`. `host/tests/SqliteDbModelTests.swift` gains the same actions and the five witness runs as cases of the same names. The general rules of a moved handle are modelled once, in `models/handle_table.qnt`, by "Move a handle between the page and a job"; the precedent is `roc-native-windows/models/host_handles.qnt` (`invNoUseAfterMove`, `invExclusiveOneHolder`).

Validated from captures, as the model already is. Under `ROC_HOST_OBSERVE=lossless`, `sendToJob`, `cancelQueued` and `pageDrop` are recorded on the main thread and `startJob` on the executor running the job that takes the request. An answer that carries a database is a split crossing: that executor records `answerPosted` before it hops, and the main thread records `answerToPage` when the hop runs, so a stop that lands between them is a trace the model allows. `stopHolder` is the main thread's `stopRequest` with the holder it found. `restore` and `matches` gain each database's holder. Captures come from Contacts' specs, where every question sends the database and gets it back, and from `tests/apps/sqlite`, where Cancel stops the job that holds it.

roc-star. `tests/star/sqlite/correctness.roc` gains one property: a generated record that holds a `Db` among other fields encodes to one attachment and decodes to a record whose `Db` is equal by `is_eq`, whatever the fields around it, and rejects mismatched handle kinds (`WrongKind`). `tests/star/sqlite/perf.roc` gains one `Bench.workload`, encoding an answer that carries a `Db` beside n rows, `max_growth: Linear` over 64 to 65,536.

## Tests

Specs run the system's SQLite, as before.

- `(expect-databases :open 1)` is a new expectation that reads how many databases the host holds open. Contacts' `search-select` spec types three searches and expects one open throughout.
- In the fixture `tests/apps/sqlite`, a spec cancels the slow query and expects no open database, then runs another query and expects one.
- The same fixture sends a `Db` and then uses its own copy, and shows `Closed`, and tests that dropping a `Db` on the page closes it (`(expect-databases :open 0)`).
- `host/tests/SqliteTests.swift` tests that moving a `Db` to a second job after the opening job has ended (and its context has been freed), then stopping the second job mid-query, interrupts cleanly via `sqlite3_progress_handler` with zero use-after-free under plain, ASan, and TSan builds; that attempting to stream/return a `Db` mid-transaction fails with `Lost(Contract)` without moving the handle; and that sending >4 `Db` handles in one request fails cleanly with zero leaked handles.

## Documentation

- `docs/services.adoc`, "SQLite" (reference): a `Db` can be answered and sent, sending moves it, what `Closed` means after a move or a stop, and that a transaction cannot cross a job.
- `docs/connections.adoc`, "Keep an app's data in SQLite" (how-to), gains a step: open once, keep the `Db` in a cell, send it with each job and take it back from the answer, and reopen on `Closed`. It also says how an app keeps two or three: one for writing and the others for reading, each in a cell of its own, so that a read goes on while a write runs. A job can hold 4 and the app 16. A temporary table is only on the connection that made it, so the questions that use it go to that one.
- `docs/specs.adoc`, "Expectations" (reference): `expect-databases`.
- `docs/architecture-services.adoc`, "SQLite" (explanation): the idle rule, why `sqlite3_progress_handler` with `nil` `userData` and `zl_current()` stays safe across moves after the opening job ends, and who closes a database in each case; the state diagram gains the holder.
- Release notes: "A `Sqlite.Db` can travel in a job's request and answer, so an app keeps one connection across jobs."

## Examples

Contacts (`examples/contacts`) is the home, and this change moves its book into the app's own SQLite database. `logic/Book.roc` stays the one module that knows where the book is kept.

- The first job opens the database with `Sqlite.open_app_db!({ name: "book" })`, creates its table and its indexes when `PRAGMA user_version` says so, and answers with the `Db` and the first page. The page keeps the `Db` in a cell.
- A new search or sort fills the temporary table `shown` with the order of its rows, and answers with their number and the page in sight. Scrolling asks for another page of `shown` by place. The list is a paged list, so the page holds only the rows near those in sight.
- An edit is one upsert, `INSERT INTO people (id, …) VALUES (…) ON CONFLICT (id) DO UPDATE …`, and the page makes the id of a new person before it asks. So an edit that is written twice leaves what one write leaves. That matters because a job can be lost after its commit and before its answer. The page keeps an edit until its answer comes, and sends it again on the next connection. Delete is by id, and is harmless twice as well.
- An edit renews `shown` with one pass over the matches of the current question.
- An import runs in its own job on its own connection, in one transaction with `execute_each!`. The kept `Db` stays with the page, so searching and scrolling go on over the book as it was. Edits wait until the import ends, in order, because SQLite has one writer, and the window says so. Then `shown` is renewed once.

One job has the `Db` at a time. A key typed while a job runs changes only the wanted question, and that job's answer asks the newest one. So nothing is cancelled as a person types, and the connection and `shown` last for the session. Cancelling an import stops its job, which rolls back and closes only the import's connection.

What a reader learns from the new code: the shape of a task that takes a `Db` and answers with it, where the page keeps it, how the newest question follows the running one, why an edit can be sent twice, and what to do when a job comes back `Closed`. The comments say what to change for another table, and the one beside the search says that full-text search is the next step for a larger body of text and must be tried on the oldest macOS the app supports. The how-to includes this code in place of the fixture's.

`examples/contacts/tests/star/correctness.roc` gains three properties: a contact written as a row of cells and read back is the same contact, for names with quotes, NULs and line breaks; any edits, with some written twice and in the order made, leave the book that a plain fold of them gives; and in a search term's `LIKE` pattern `%`, `_` and the escape character match only themselves. `perf.roc` gains rows to contacts over 250 to 16,000 rows, `max_growth: Linear`. Its specs keep what they assert and run over a fresh database. New ones search during an import, edit during one and see the edit after it, open a damaged book (the window says so and offers a new one, and the damaged file is kept beside it), and edit with a full disk (the window says so, keeps the edit, and writes it when there is room).

The README's "What the app may do" names the database. A stopped slow query and a use after a send are specs of the fixture `tests/apps/sqlite`.

## Decisions

- Require `Db` to be idle (autocommit on, no statement in flight) across job boundaries, rejecting a `Db` sent mid-transaction with `Lost(Contract)` rather than carrying open transaction state between jobs. This keeps `transaction!` strictly scoped to a single job execution.
- Keep a single `sqlite3_progress_handler` registration with `nil` `userData` (reading `zl_current()` directly for the active job's stop flag) rather than re-registering per move, eliminating any dangling pointer to the opening job after it ends.

- The app keeps its connections itself, and the platform has no pool. A temporary table is only on the connection that made it, so a pool that gave a job any free connection would lose `shown`. And SQLite has one writer, so more connections do not write faster. A possible next step, and no part of this plan, is a small pool of read-only connections on the same handles. Its condition is a capture of Contacts or of a bench that shows reads which wait for each other on one connection.
- The host cannot know that wait. A `Db` that another job holds is not on the page, so the app does not ask the next job until the answer brings the `Db` back. The app's own state is the only place that says so. Contacts shows a waiting question in its state, and its spec asserts how many questions one answer releases. What the host can record is the wait for a busy file, which "Query SQLite databases from a worker job with `Sqlite`" does.

## Performance

- **What can grow:** people in the book, questions typed one after another, open databases (to 16) and rows answered with the `Db`. Moving a `Db` must cost the same whatever the database's size, and must open nothing.
- **Record:** Contacts' `search-select`, `import`, `add-edit-delete` and `saved` specs, and the cancel spec in `tests/apps/sqlite`. Add a scenario in `bench/app` that runs 1, 10 and 100 searches on one kept `Db`, and one that scrolls to the middle of 1,000, 10,000 and 100,000 rows.
- **Expected cost:** one open for the session, checked with `(expect-databases :open 1)`. Each question is one job and one answer turn, with one handle moved and allocations the same for the tenth as for the first. A scroll is one page of `database-step` at every size. No close or checkpoint on the main thread.
- **The cost that stays:** each edit renews `shown`, which is one pass over the matches of the current question, in the worker. It is linear in the matches, up to the whole book with no search. The page's part is the edit and the rows in sight at every size. The scenario records it as `database-step` for one edit at 1,000, 10,000 and 100,000 people.
- **Look for:** a job for each key while one is still running, `shown` filled again for a scroll, the answered `Db` kept beside the old cell value, and rows copied again to travel with the handle.
- **Queries:** `workers` and `effects` with their counts, `turns`, `syncs` and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Sqlite.Db` exposes derived `is_eq : _`, `encoder_for`, and `parser_for` matching `HandleWire` for handle kind `84` (`Sending.moves`).
- [ ] `host/effects/Sqlite.swift` and `host/workers/Workers.swift` reject moving a `Db` with an active transaction (`sqlite3_get_autocommit == 0`) with `Lost(Contract)`, enforce the 4-per-job / 16-per-app caps on move, rely on `sqlite3_progress_handler` with `nil` `userData` reading `zl_current()` so moved handles hold no dangling pointer to the opening job, return `Closed` on use-after-move and `WrongContext` (`254`) on page calls, and close on page drop through `HandleClosing`.
- [ ] `models/sqlite_db.qnt` passes `quint test` and `quint run --mbt` (all 5 new invariants and 5 witnesses); `host/tests/SqliteDbModelTests.swift` and `host/tests/SqliteTests.swift` (including stopping a moved `Db` mid-query after the opening job has ended) pass under plain/ASan/TSan; capture validation passes on `examples/contacts` and `tests/apps/sqlite`.
- [ ] Contacts keeps its book in SQLite, with one connection for the session and a paged list over `shown`. Its `import` spec has no limit.
- [ ] `tests/star/sqlite/{correctness,perf}.roc` (`max_growth: Linear`), `cli/Spec.roc` / `scripts/src/Spec.roc` (`expect-databases`), `examples/contacts`, and `tests/apps/sqlite` specs pass; `docs/services.adoc`, `docs/connections.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, and release notes are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Sqlite.roc` (`encoder_for`, `parser_for`), `platform/HandleWire.roc`, `examples/database-browser/README.md` ("The browser moves a connection between jobs"), `roc-native-windows/models/host_handles.qnt`, all in roc-native-windows.
- https://sqlite.org/threadsafe.html
- https://sqlite.org/c3ref/get_autocommit.html
