---
title: Query SQLite databases from a worker job with `Sqlite`
area: network
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Link the system's SQLite and add its functions to the linker catalog", "Give a job's handles kinds, caps and a close when the job ends", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Sqlite.roc, platform/SqliteHost.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/Sqlite.swift, host/Workers.swift, host/Grants.swift, host/roc_swift_abi.h, host/RocGlue.swift, host/interfaces.json, host/tests/, models/sqlite_db.qnt, tests/star/sqlite/, examples/contacts, tests/apps/sqlite, docs/connections.adoc, docs/grants.adoc, docs/tool.adoc, docs/architecture-services.adoc, docs/architecture-build.adoc, docs/wire-numbers.adoc, docs/conventions.adoc, docs/ui.adoc, docs/security.adoc, docs/contributing.adoc]
---

A worker job can open a SQLite database, run parameterised statements and transactions against it, and answer with typed cells. Today a job has seven effects, all on files (`platform/Hosted.roc:25-62`, bound at `platform/main.roc:39-47`), a job's handle table holds files and builders only (`host/Workers.swift:368-375`), and the host links no database library (`host/interfaces.json`). An app that wants to keep its data in a database, or read a `.db` file a person picked, has to write the storage in Roc.

## Proposed API

The module keeps the name and the shape of Windows' `platform/Sqlite.roc`.

```roc
Sqlite := [].{
	## A SQL value in its storage class. An empty blob and NULL stay apart.
	Cell : [Null, Int(I64), Real(F64), Text(Str), Blob(List(U8))]

	## One cell per column, in the statement's column order.
	Row : List(Cell)

	## `Truncated`: at least one more row exists. Use ORDER BY for pages
	## that don't shift.
	QueryResult : { columns : List(Str), rows : List(Row), completeness : [Complete, Truncated] }

	## One read-only statement. Parameters bind to ?1, ?2 and on. The
	## host skips `skip_rows` rows, then copies at most `max_rows`, and
	## stops at 100,000 rows or 16 MiB whatever `max_rows` says.
	QueryProps := { sql : Str, params : List(Cell) ?? [], max_rows : U32 ?? 10_000, skip_rows : U64 ?? 0 }

	## One statement with no result columns.
	ExecuteProps := { sql : Str, params : List(Cell) ?? [] }

	Changes : { rows_affected : U64, last_insert_rowid : I64 }

	## SQLite's own failure: its extended result code and its message.
	SqlError : { code : I32, message : Str }

	## The SQLite this Mac has. The library is macOS's own, so it
	## differs from one Mac to the next.
	Version : { major : U16, minor : U16, patch : U16 }

	## Why the host would not run a statement.
	Refusal : [
		NotOneStatement,
		## `query!` was given a statement that writes or has no columns.
		NotAQuery,
		## `execute!` was given a statement with result columns.
		ReturnsRows,
		WrongParameterCount({ expected : U64, given : U64 }),
		## ATTACH, DETACH, a transaction statement outside
		## `transaction!`, `load_extension` or a PRAGMA not on the list.
		Forbidden,
		## One row is over 16 MiB.
		RowTooLarge({ limit : U64 }),
	]

	OpenError : [NotGranted, WrongContext, InvalidName, InvalidFile, TooManyDatabases({ limit : U64 }), Sql(SqlError)]

	QueryError : [
		Closed,
		WrongContext,
		Refused(Refusal),
		## This Mac's SQLite could not compile the statement: a
		## misspelling, a table that is not there, or SQL its version
		## or build lacks.
		NotPrepared({ sqlite : Version, error : SqlError }),
		## The statement compiled and failed as it ran.
		Sql(SqlError),
	]

	## A fresh private database that goes when it is closed.
	open_memory! : () => Try(Db, OpenError)

	## The app's own database of this name, created if it is not there.
	## A name is 1 to 64 ASCII letters, digits, `-` and `_`.
	open_app_db! : { name : Str } => Try(Db, OpenError)

	## A whole file from a file button or a drop, read-only. A slice, or
	## a file a job built, is `InvalidFile`.
	open_readonly_file! : File => Try(Db, OpenError)

	## An open database. It closes at `close!`, when its last copy is
	## dropped, and when the job that opened it ends.
	Db :: { handle : EngineHost.HostHandle }.{
		query! : Db, QueryProps => Try(QueryResult, QueryError)
		execute! : Db, ExecuteProps => Try(Changes, QueryError)

		## Commit when `run!` answers `Ok`, roll back when it answers
		## `Err`. Transactions do not nest.
		transaction! : Db, (Db => Try(a, err)) => Try(a, [Db(QueryError), User(err)])

		close! : Db => {}
	}
}
```

```roc
recent : Worker.Task(File, List(Sqlite.Row), [Open(Sqlite.OpenError), Query(Sqlite.QueryError)])
recent = Worker.task({
	name: "example.org/orders/recent",
	run!: |file| {
		db = Sqlite.open_readonly_file!(file) ? |problem| Open(problem)
		found = db.query!({
			sql: "SELECT id, total FROM orders WHERE total > ?1 ORDER BY id DESC",
			params: [Int(100)],
			max_rows: 50,
		}) ? |problem| Query(problem)
		Ok(found.rows)
	},
})
```

An app that uses the module lists `Grants.sqlite` in its `grants`, a grant with no arguments as on Windows.

Four things differ from Windows:

- `Sql` carries SQLite's extended result code beside its message, and the host's own refusals are tags. Windows folds both into `Sql(Str)` and `Unavailable(Str)` (`platform/Sqlite.roc:40-42`), which an app can only read.
- `TooManyDatabases` carries its limit.
- `NotPrepared` is apart from `Sql` and carries the installed version. The library is the system's on both platforms, so a statement that compiles on the author's machine can be refused on a user's, and an app needs to tell that case from a statement that failed as it ran. The host reports which call failed and which SQLite it asked; what to do about it is the app's.
- `open_in_folder!` is left out, because this platform has no folder handle yet. "Add folder handles: choose a folder, list it and open its children" is where one would come from.

A `Db` in this issue lives in one job. "Keep a SQLite database open between jobs" lets an answer carry it.

## Host work

The library is the system's SQLite, `/usr/lib/libsqlite3.dylib`, as the Windows host links `winsqlite3.dll`. The platform bundles nothing for it. Its version and build options are the system's and vary with the user's macOS, and macOS 15 is the oldest this host runs on.

"Link the system's SQLite and add its functions to the linker catalog" creates the library's entry in `host/interfaces.json` with its install name and its evidence. This module's functions join that entry, each with its page in sqlite.org's C interface reference as evidence; whichever of the two issues lands first creates the entry. The module calls 32 functions from a new `host/Sqlite.swift`: `sqlite3_open_v2`, `sqlite3_close_v2`, `sqlite3_prepare_v2`, `sqlite3_step`, `sqlite3_finalize`, `sqlite3_bind_null`, `sqlite3_bind_int64`, `sqlite3_bind_double`, `sqlite3_bind_text64`, `sqlite3_bind_blob64`, `sqlite3_bind_parameter_count`, `sqlite3_column_count`, `sqlite3_column_name`, `sqlite3_column_type`, `sqlite3_column_int64`, `sqlite3_column_double`, `sqlite3_column_text`, `sqlite3_column_blob`, `sqlite3_column_bytes`, `sqlite3_stmt_readonly`, `sqlite3_changes`, `sqlite3_last_insert_rowid`, `sqlite3_get_autocommit`, `sqlite3_errmsg`, `sqlite3_extended_errcode`, `sqlite3_busy_timeout`, `sqlite3_limit`, `sqlite3_set_authorizer`, `sqlite3_progress_handler`, `sqlite3_exec`, `sqlite3_libversion_number` and `sqlite3_threadsafe`. None is variadic. Swift cannot call `sqlite3_config` or `sqlite3_db_config`, so every setting this module needs is made with one of the calls above or with a PRAGMA.

The host cannot choose the build, so each thing the module needs is had at run time, and checked where a build could lack it:

| Need | How it is had from the system's build | If the build lacks it |
|---|---|---|
| The authorizer and the progress handler | `sqlite3_set_authorizer` and `sqlite3_progress_handler`, called on every open | A build without them exports neither function, so the app does not start; the floor test below is what catches it first |
| A connection that different threads may use at different times | `SQLITE_OPEN_FULLMUTEX` in `sqlite3_open_v2`, which SQLite honours unless it was built with no mutexes | The first open calls `sqlite3_threadsafe()` and stops with a fatal error that says so if it answers 0 |
| Write-ahead logging for a writable database on disk | `PRAGMA journal_mode=WAL`, and the host reads the mode the pragma answers | The database stays on a rollback journal, which is correct and slower for a reader beside a writer |
| No extension loading | The authorizer refuses the `load_extension` function, and the host never calls `sqlite3_enable_load_extension`, so the C entry point stays off, which is SQLite's default | Nothing: a build with no extension loading at all refuses it earlier |
| The run-time limits | `sqlite3_limit` lowers a value to 16 MiB, a statement to 1 MiB and parameters to 32,766 | SQLite silently keeps a limit at its own maximum when that is lower, so the host reads each limit back and reports the one in force in `RowTooLarge` |

What this Mac's build has is evidence for one macOS only. On macOS 26.3.1, `/usr/bin/sqlite3` reports version 3.51.0, and its `PRAGMA compile_options` lists `THREADSAFE=2`, `OMIT_LOAD_EXTENSION`, `USE_URI`, `DQS=3`, `ENABLE_FTS5`, `ENABLE_MATH_FUNCTIONS`, `MAX_LENGTH=2147483645`, `MAX_SQL_LENGTH=1000000000` and `MAX_VARIABLE_NUMBER=500000`, and no option that omits the authorizer, the progress handler or write-ahead logging. So every row of the table is met there, and the three maximums are above the limits the host sets. No public page was found that states the same for macOS 15.

So the gate tests the floor. `host/tests/SqliteFloorTests.swift` runs in the gate, whose runner is `macos-15`, against the library the host links. It prints the version and the compile options to the gate's log, makes every check in the table, and prepares one statement for each feature the manual promises (see "Documentation"). A promise that fails there is taken out of the manual and is not worked around in the host.

Two of the system's options need a sentence each:

- `USE_URI` makes SQLite read a file name that starts with `file:` as a URI with parameters. The host only ever passes `:memory:` or an absolute path it built itself, which starts with `/`, so no name an app or a person supplies is read that way.
- Double-quoted strings stay as the system has them. With `DQS=3`, a double-quoted name that matches no column is read as a string, so a misspelt `"nmae"` selects text where a stricter build would refuse the statement. The module does not need this refused: no check here depends on it, since the authorizer sees the same tables and columns either way and every value is bound. It costs an author a late discovery, which the manual covers by telling them to write names bare and bind every value. The only way to turn it off for a connection is `sqlite3_db_config`, which is variadic, so it would take the first C source file in a host that is all Swift. Windows leaves it as the system has it too. See the open questions.

A statement that `sqlite3_prepare_v2` refuses answers `NotPrepared` with the library's version from `sqlite3_libversion_number()` and SQLite's own code and message. When `ROC_TRACE` is set the host also writes the failure as one sentence to standard error, with the message and never the statement or its parameters: `sqlite: SQLite 3.43.2 could not prepare a statement: no such function: unistr`.

Three hosted functions, as on Windows, bound in `platform/main.roc` and declared in `platform/SqliteHost.roc`, which only `Sqlite.roc` imports:

```roc
SqliteHost := [].{
	open! : List(U8) => List(U8)
	boxed! : U64 => Box(U64)
	run! : U64, List(U8) => List(U8)
}
```

Each answers a status byte and a payload, little-endian, which `Sqlite.roc` decodes at the door. They take and return shapes `glue/SwiftGlue.roc` already writes for the file effects, so the glue is regenerated and not extended.

Threads. No `Sqlite` call waits, so the hosted functions stay Swift. They run inside the job's guarded call, on the executor running the job, like `roc_task_*` (`host/Workers.swift:711-765`). A job may resume on another executor after a wait elsewhere or at the end of a slice, so one connection is used by different threads at different times and never by two at once, which is the use `SQLITE_OPEN_FULLMUTEX` is asked for. No other thread touches a connection while a job holds it. Each call pins the database's slot until it returns, under "Give a job's handles kinds, caps and a close when the job ends", because Roc has usually dropped the box by the time the call runs.

Stopping. A statement holds its executor for as long as it runs. SQLite's code is host code, so the end of a slice does not take the executor from it, and a stop reaches it only where the host looks. A stop or a timeout sets the job's stop flag and cancels its coroutine; the cancel ends a wait, and no `Sqlite` call waits. "Stop a worker job that never allocates or calls the host" interrupts Roc code and leaves a hosted call to finish, so a long scan inside `sqlite3_step` would run on. A progress handler, run every 1,000 virtual-machine steps on the executor running the job, reads the flag and returns non-zero once it is set. `sqlite3_step` then returns `SQLITE_INTERRUPT` into the hosted function, which finalizes the statement, lets its Swift values go and unwinds through `checkStop` (`host/Workers.swift:214-220`). SQLite never has a `longjmp` pass through its frames, which is the rule hosted functions already keep (`host/Workers.swift:714-719`). Windows also calls `sqlite3_interrupt` from the stopping thread. This host does not: SQLite requires that an interrupt never race the connection's close, and with the handler alone that cannot happen.

Ownership. A database is a resource of kind 84, the number Windows uses, under "Give a job's handles kinds, caps and a close when the job ends". It closes when Roc drops its last box, at `close!`, when the job's call returns, and when the job is stopped or faults. That issue requires `close()` not to wait, and the last close of a write-ahead-log database may checkpoint, so `close()` hands the connection to a serial queue, `roc-native-macos.sqlite-close`, which calls `sqlite3_close_v2`. A transaction left open is rolled back by that close.

Paths. Only the host turns a capability into a file name:

- `open_memory!` opens `:memory:`.
- `open_app_db!` opens `<name>.db` under `~/Library/Application Support/<bundle identifier>/databases/`, read-write, creating it. `Sqlite.roc` decides `InvalidName` in Roc, and the host stops on a name that breaks the rule. In a spec the directory is a fresh one under `TMPDIR`, removed at teardown, as a driven run's local storage is in memory (`host/Boot.swift:45-52`).
- `open_readonly_file!` opens the path of the file's `FileEntry` with `SQLITE_OPEN_READONLY`. The entry must be a whole file with no temporary backing (`host/Files.swift:30-41`).

SQLite opens its `-journal`, `-wal` and `-shm` files by path beside the database. That is why the only writable databases are the app's own.

Every connection is opened the same way: `SQLITE_OPEN_FULLMUTEX`; `foreign_keys=ON`, `trusted_schema=OFF`, `temp_store=MEMORY`; `query_only=ON` when read-only and `journal_mode=WAL` when writable on disk; a busy timeout of 250 ms; `sqlite3_limit` set to 16 MiB for a value, 1 MiB for a statement and 32,766 parameters, each read back. The busy timeout is SQLite's own sleep, and it blocks: for up to 250 ms a call that meets a locked database holds its executor, and neither a stop nor the end of a slice reaches it. The architecture chapter lists it, and a running statement, among the hosted calls that hold an executor, as the wait issue asks of each one. An authorizer denies ATTACH and DETACH, transaction and savepoint statements outside `transaction!`, `load_extension`, and any PRAGMA outside the list Windows allows (`host/src/observe/sqlite/worker.rs:30-74` there).

Bounds:

| Bound | Value | Past it |
|---|---|---|
| Rows in one result | 100,000, or `max_rows` if lower | `Truncated` |
| Bytes in one result | 16 MiB | `Truncated` |
| One row | 16 MiB, or the build's own maximum if lower | `Refused(RowTooLarge)` |
| Open databases, in the app | 16 | `TooManyDatabases` |
| Open databases, in one job | 4 | `TooManyDatabases` |

The app-wide bound is low because a GUI process starts with 256 file descriptors (`launchctl limit maxfiles` reports a soft limit of 256), and a write-ahead-log database holds three.

The grant comes first, by the recipe in "Add Grants and refuse services an app did not declare": `Grants.sqlite` is a builder in `platform/Grants.roc` with a feature number and an empty body, and `open!` answers `NotGranted` and opens nothing when the sealed table lacks it.

## Modelling

Quint. `models/sqlite_db.qnt` is new and models `host/Sqlite.swift`: two databases, two jobs, a cap of two. State: for each database a phase (`Closed`, `Open`, `Running`, `Closing`), whether a transaction is open and the job that holds it; for each job whether it is in a call, its stop flag and whether it has unwound. Actions, named as the host's: `open`, `prepare`, `step`, `progressTick`, `finalize`, `begin`, `commit`, `rollback`, `closeBang`, `dropBox`, `callReturns`, `stopRequest` (the main thread, as `models/worker_pool.qnt` names it), `unwind` and `closerRuns` (the close queue). Its `step` calls each action directly inside `any { … }`. It checks:

- `invOnlyHolderTouches`: every SQLite call on a database is made by the job that holds it, on whichever executor runs that job, or by the close queue after the holder let go, never both. This is what makes `sqlite3_interrupt` unnecessary;
- `invFinalizedBeforeUnwind`: a job that unwinds has no statement live;
- `invNoTransactionOutlivesItsJob`: a database whose holder's call ended is not in a transaction once `closerRuns`;
- `invClosedOnce`: `sqlite3_close_v2` runs once for each open, whichever of the four closes came first;
- `invCapHolds`: no more than the cap are open, and a refused open took no slot;
- `invStopBoundsWork`: after `stopRequest`, a running statement takes at most one more `progressTick`.

Witness runs to keep: `stopBeforeFirstStepTest`, `stopInsideTransactionRollsBackTest`, `closeBangThenQueryAnswersClosedTest`, `dropAndCallReturnCloseOnceTest`, `capThenCloseThenOpenTest`. `host/tests/SqliteDbModelTests.swift` replays traces the model generates against in-memory databases, restates the five witness runs as cases of the same names and runs a seeded walk. The test program runs against the system's SQLite of the machine it is on, which in the gate is the `macos-15` runner's.

Validated from captures. A database is used by jobs on the executors, stopped from the main thread and closed on its own queue, so real runs are checked too, through "Validate logs of real host runs against the Quint models". The executor running the job records `open`, `prepare`, `step`, `finalize`, `begin`, `commit`, `rollback`, `closeBang`, `dropBox`, `callReturns` and `unwind`. `step` is recorded once for a statement's run, with its outcome (ended, truncated or interrupted) as an integer, and `progressTick` only when it finds the stop flag set. The main thread records `stopRequest`. The close queue records `closerRuns`. Two crossings are split. A stop is `stopRequest` on the main thread, when the flag is set, and `progressTick` on the executor, when the statement sees it. A close is the letting go on the holder's thread (`closeBang`, `dropBox`, `callReturns` or `unwind`) and `closerRuns` on the queue. A record names the job and never the thread, since a job can change executors between two calls. No executor is made to wait for the recorder; its records are taken as the pool's are. The model takes the two caps and the number of jobs as constants and defines `restore` and `matches`. Captures come from Contacts' specs, which open the app's own database, search it and save in a transaction, and from the fixture `tests/apps/sqlite`, whose specs stop a slow query and reach the caps.

roc-star. `tests/star/sqlite/correctness.roc` is new. Its generators make any `Cell` (every `I64`, every `F64` bit pattern, text with NULs, empty and long blobs), any parameter list and any result of up to 64 columns. It holds four properties: a cell written by `Sqlite.roc`'s encoder and read by a reference decoder in the suite is the same cell, compared by bits for `Real`; a result written by a reference encoder decodes to the same columns, rows and completeness; the name rule accepts a name exactly when a reference written as a byte loop does; every status byte decodes to one tag and an unknown one crashes naming the function. `tests/star/sqlite/perf.roc` is a `Star.suite` of `Bench.workload`s: decoding a result of n rows of six cells, decoding one row holding an n-byte blob, and encoding n parameters, each `max_growth: Linear` over 64 to 65,536. `examples/contacts/tests/star/correctness.roc` gains the properties of the book's new store in `logic/Book.roc`: a contact written as a row of cells and read back is the same contact, for names with quotes, NULs and line breaks; and a search term becomes a `LIKE` pattern in which `%`, `_` and the escape character match only themselves. `examples/contacts/tests/star/perf.roc` gains one workload, rows to contacts over 250 to 16,000 rows, `max_growth: Linear`.

## Tests

A database is local, so specs run the system's SQLite and simulate nothing, and the gate needs no network and no service. The library is the runner's: macOS 15's in the gate, and a newer one on a contributor's newer Mac. So no spec, fixture or example may use SQL the floor lacks.

- Specs, the fixture `tests/apps/sqlite`, Contacts and `tests/fixtures/requests.db` use only tables, indexes, `LIKE`, `ORDER BY`, `LIMIT`, transactions, `PRAGMA user_version` and a recursive common table expression. None uses full-text search, JSON, the math functions, window functions, `RETURNING`, `STRICT` tables or anything SQLite added after 3.8.3, and no spec asserts a version number or the text of a SQLite message that has changed between releases.
- `host/tests/SqliteFloorTests.swift` is the floor test described under "Host work". It is where the promised features are exercised, in a host test and in no app.
- `expect`s beside `Sqlite.roc`: the cell encoding both ways, every answer code, the version's three parts from SQLite's one number, and the name rule.
- Contacts' specs keep what they assert and now run over the app's database, which a spec gets fresh under `TMPDIR`: `add-edit-delete`, `saved` (the book is there after a relaunch), `import` (10,000 cards written in one transaction) and `search-select`.
- The fixture `tests/apps/sqlite` covers what an address book never does. Its specs give a database with `(files "tests/fixtures/requests.db")` and wait with `(await-work)`: a page and the next page, each storage class as a cell, `DROP TABLE` refused on a read-only file, a wrong parameter count, an ATTACH refused, a 17th open refused, a recursive query stopped by Cancel that answers within the spec's time, and `SELECT no_such_function(1)`, which every SQLite refuses, shown as `NotPrepared`.
- `host/tests/` covers `NotGranted` (an open against a sealed table without the grant opens nothing) and the name rule's contract fault.
- `tests/fixtures/requests.db` is a few hundred kilobytes, committed, with the `.sql` that made it beside it.

## Documentation

- `docs/ui.adoc` gains "SQLite" after "Workers" (reference): the three opens and which is writable, `query!` and `execute!` with their bounds and defaults, `skip_rows` and `Truncated`, `transaction!`, and every refusal and error tag. "Workers", "What a job may do", lists the module.
- The same reference section has "The SQL an app may rely on". It opens by saying the SQLite is macOS's own, so its version and features are those of the user's Mac, and that the host runs on macOS 15 and later. Then three lists:
  - Promised on every supported Mac, and held by the floor test in the gate: the core language, window functions, UPSERT, `RETURNING`, `STRICT` tables, and the JSON functions with `->` and `->>`. Each is in SQLite by release 3.38.0, and a community table of the SQLite each macOS ships gives 3.39.5 for macOS 13.2, two major releases under the floor.
  - Promised only if the floor test holds them on the `macos-15` runner, because each is a build option and not a version: full-text search with FTS5, and the math functions. Both are on in macOS 26.3.1. If either fails on the runner it moves to the third list before this issue lands.
  - Not promised: JSONB, which arrived in 3.45.0, and anything newer; R-Tree, the session extension and every other optional module; loading an extension, which is refused on every Mac.
  The section then says how double-quoted text is read, in one line, and tells the author to write names bare and bind values.
- `docs/connections.adoc` gains "Keep an app's data in SQLite" (how-to): create the schema on first open, bind parameters, write many rows in one transaction, page through a result. Its code is Contacts' `logic/Book.roc` and its tasks, and it links to the reference.
- The how-to ends with "Use SQL that not every Mac has". It tells the author to do three things: look the feature up in the reference's lists; if it is outside the first list, run the app's specs on a Mac with the oldest macOS the app supports, since a spec uses that Mac's SQLite; and in the app, match `NotPrepared` on the statement that needs the feature and either fall back or tell the person. It gives the command that shows what a Mac has, `/usr/bin/sqlite3 :memory: 'select sqlite_version(); PRAGMA compile_options;'`, and a sentence an app can show, built in Roc from the tag: "This Mac's SQLite (3.43.2) cannot run the search: no such module: fts5."
- `docs/grants.adoc`, "Select grants" (how-to): `Grants.sqlite`.
- `docs/tool.adoc`, the reference of the host's `ROC_*` variables: the line `ROC_TRACE` writes for a statement that was not prepared.
- `docs/architecture-services.adoc` gains "SQLite" under "Workers" (explanation): that the library is the system's and why the platform bundles none, the table of what the module needs of it and how each is had, the three hosted functions, why a stop goes through the progress handler and no interrupt is sent, that a statement and the busy sleep hold an executor, the close queue, where the app's databases live, the authorizer and the bounds table. A Mermaid state diagram shows a database from open to closed, with the four ways it is let go meeting at the close queue. `docs/architecture-build.adoc`, "Linker inputs" lists `libsqlite3` among the libraries a binary loads.
- `docs/security.adoc` (explanation): what the authorizer and the path rules keep an app's SQL from doing, and that the SQLite's version depends on the installed macOS, as the Windows chapter says of Windows updates.
- `docs/wire-numbers.adoc` (reference): handle kind 84 and the status bytes.
- `docs/conventions.adoc`, "The models" (reference), and `docs/contributing.adoc` (how-to): the model, its captures, the two suites and the floor test join the lists, with the rule that a spec or an example uses no SQL outside the core.
- Release notes: "A worker job can query SQLite databases with `Sqlite`: the app's own, read-write; a file a person picked, read-only; or one in memory. Needs `Grants.sqlite`. The SQLite is macOS's own."

## Examples

Contacts (`examples/contacts`) is the home, as "Polish contacts into an address book" plans: the book is kept in the app's own SQLite database. `logic/Book.roc` is the one module that knows where the book is kept, so this issue replaces its inside. The store opens with `Sqlite.open_app_db!({ name: "book" })`, creates its table on first open, saves an edit with `execute!`, imports a vCard file in one `transaction!`, and answers a search with a `query!` that binds the term in a `LIKE` pattern and pages with `skip_rows` and `max_rows`, so a book of 10,000 people costs the page only the rows in sight. It uses no SQL outside the core, so it runs the same on every supported Mac. The network area's proposed `examples/database-browser` is folded into this app.

What a reader learns from the new code: where a schema is created and how `PRAGMA user_version` says whether to; why a term is bound and never pasted into SQL; why an import is one transaction; and how a windowed list asks for one page. The comments say what to change for another table, and the one beside the search says that full-text search is the next step for a larger body of text and that it must be tried on the oldest macOS the app supports.

The README's "What the app may do" names the database, and "How it is built" points at `logic/Book.roc`; the walkthrough is "Keep an app's data in SQLite" in the manual.

Reading a database a person picked, the refusals, a statement that is not prepared, the caps and a stopped query have no place in an address book. They ship in the fixture `tests/apps/sqlite`, a contrived screen with an Open button, a query field and a grid of cells.

## Open questions

- Should the host refuse double-quoted strings, which the system's build accepts? Recommendation: no. The module does not need it, Windows does not do it, and it would take a C source file for one variadic call, `sqlite3_db_config`, in a host that is Swift alone. If a C file enters the host for another reason, turn it off then for both `SQLITE_DBCONFIG_DQS_DML` and `SQLITE_DBCONFIG_DQS_DDL`.
- Should a long statement give up its executor at the progress handler, now that a job is preempted at the end of its slice? Recommendation: no. A park there would have SQLite's frames beneath it and, as serialized mode is defined, the connection's mutex held, and a job may resume on another thread. Land this with a statement holding its executor, as a file read does. If the workers bench shows statements starving other jobs, the change to try is to run each statement on a queue of the host's and park the job at an event until it ends, as a connection's read does. That keeps SQLite off the coroutine, frees the executor and takes the busy sleep with it, and it changes who calls SQLite, so it is its own issue after "Preempt a job that computes past its slice".
- Where does the app's database live when the program runs outside a bundle and has no bundle identifier? Recommendation: under the program's name in the same directory.

## References

- Windows precedent: `platform/Sqlite.roc`, `platform/SqliteHost.roc`, `host/src/effects/sqlite.rs`, `host/src/observe/sqlite/worker.rs`, `examples/database-browser`, `docs/architecture.adoc` ("Databases and peripherals"), `docs/releases/0.5.0.adoc` ("Query a SQLite database") in roc-native-windows.
- https://sqlite.org/c3ref/funclist.html
- https://sqlite.org/c3ref/progress_handler.html
- https://sqlite.org/c3ref/interrupt.html
- https://sqlite.org/c3ref/set_authorizer.html
- https://sqlite.org/c3ref/limit.html
- https://sqlite.org/c3ref/open.html (`SQLITE_OPEN_FULLMUTEX`), https://sqlite.org/c3ref/threadsafe.html, https://sqlite.org/c3ref/enable_load_extension.html ("Extension loading is off by default"), https://sqlite.org/c3ref/libversion.html
- https://sqlite.org/quirks.html ("Double-quoted String Literals Are Accepted"), https://sqlite.org/compile.html
- Release logs for the promised features: https://sqlite.org/releaselog/3_24_0.html (UPSERT), https://sqlite.org/releaselog/3_25_0.html (window functions), https://sqlite.org/releaselog/3_35_0.html (`RETURNING`, the math functions), https://sqlite.org/releaselog/3_37_0.html (`STRICT`), https://sqlite.org/releaselog/3_38_0.html (JSON built in), https://sqlite.org/releaselog/3_45_0.html (JSONB)
- https://github.com/yapstudios/YapDatabase/wiki/SQLite-version-(bundled-with-OS), a community table: macOS 13.2 ships SQLite 3.39.5
- Observed on this Mac, macOS 26.3.1: `/usr/bin/sqlite3 -version` and `PRAGMA compile_options`
