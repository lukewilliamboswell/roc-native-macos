---
title: Query SQLite databases from a worker job with `Sqlite`
area: network
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Link the system's SQLite and add its functions to the linker catalog", "Give a job's handles kinds, caps and a close when the job ends", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Sqlite.roc, platform/SqliteHost.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/effects/Sqlite.swift, host/workers/Workers.swift, host/app/Grants.swift, host/app/Boot.swift, host/effects/Files.swift, host/roc_swift_abi.h, host/RocGlue.swift, host/interfaces.json, host/tests/, models/sqlite_db.qnt, models/README.md, tests/star/sqlite/, tests/apps/sqlite, bench/app, cli/Spec.roc, scripts/src/Spec.roc, host/driver/Spec.swift, docs/specs.adoc, docs/connections.adoc, docs/grants.adoc, docs/tool.adoc, docs/services.adoc, docs/architecture-services.adoc, docs/architecture-build.adoc, docs/wire-numbers.adoc, docs/conventions.adoc, docs/checking.adoc, docs/security.adoc, docs/search-config.tsv]
---

A worker job can open a SQLite database, run parameterised statements and transactions against it, and answer with typed cells. Previously a job had seven effects, all on files (`platform/Hosted.roc`, bound at `platform/main.roc`), a job's handle table held files and builders only, and the host linked no database library until `observatory/01` adds `libsqlite3`. An app that wants to keep its data in a database, or read a `.db` file a person picked, needs `Sqlite`.

## What is done and what is left

The opens, `query!`, `execute!`, `close!`, the grant, handle kind 84 and the bench
scenarios are done. The manual describes them, in
[SQLite](../../docs/services.adoc#sqlite). A result's rows are `Sqlite.Rows`, which
cross to the page as one piece of bytes, because plain rows cost about 6 times as
many allocations on the page and 13 times as many in the job.

Left, in two changes:

1. `transaction!`, `execute_each!`, `rows` and `models/sqlite_db.qnt`.
2. The spec forms `database` and `database-pages`, the `database-` counts, and two
   records in the capture: how long each close took, and how often and how long a job
   waited for a busy database.

## Proposed API

The module keeps the name and the shape of `roc-native-windows/platform/Sqlite.roc`.

```roc
Sqlite := [].{
	## A SQL value in its storage class. An empty blob and NULL stay apart.
	Cell : [Null, Int(I64), Real(F64), Text(Str), Blob(List(U8))]

	## One cell per column, in the statement's column order.
	Row : List(Cell)

	## `Truncated`: at least one more row exists. Use `rows` to read all of a
	## long result.
	QueryResult : { columns : List(Str), rows : Rows, completeness : [Complete, Truncated] }

	## One read-only statement. Parameters bind to ?1, ?2 and on; never
	## interpolate values into `sql`. The host copies at most `max_rows`,
	## and stops at 100,000 rows or 16 MiB whatever `max_rows` says.
	QueryProps := { sql : Str, params : List(Cell) ?? [], max_rows : U32 ?? 500 }

	## One statement with no result columns. Parameters bind to ?1, ?2 and on.
	ExecuteProps := { sql : Str, params : List(Cell) ?? [] }

	## One statement with no result columns, run once for each item of
	## `rows`, whose cells bind to ?1, ?2 and on.
	ExecuteEachProps := { sql : Str, rows : Iter(List(Cell)) }

	Changes : { rows_affected : U64, last_insert_rowid : I64 }

	## SQLite's own failure: its extended result code and its message.
	SqlError : { code : I32, message : Str }

	## The SQLite this Mac has. The library is macOS's own, so it
	## differs from one Mac to the next.
	Version : { major : U16, minor : U16, patch : U16 }

	## A validated app database name: 1 to 64 lowercase ASCII letters,
	## digits, `-` and `_`. Validated at the door so paths stay inside the app's
	## databases directory.
	DbName :: Str.{
		from_str : Str -> Try(DbName, [InvalidName])
		from_str = ...
		from_quote : Str -> Try(DbName, [BadQuotedBytes(Str)])
		to_str : DbName -> Str
		to_inspect : DbName -> Str
		is_eq : _
		to_hash : _
	}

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
		## A TEXT column or column name contained invalid UTF-8.
		BadUtf8,
		## One row is over 16 MiB.
		RowTooLarge({ limit : U64 }),
	]

	OpenError : [NotGranted, WrongContext, InvalidFile, TooManyDatabases({ limit : U64 }), Sql(SqlError)]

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
	open_app_db! : { name : DbName } => Try(Db, OpenError)

	## A whole file from a file button or a drop, read-only. A slice, or
	## a file a job built, is `InvalidFile`.
	open_readonly_file! : File => Try(Db, OpenError)

	## An open database. It closes at `close!`, when its last copy is
	## dropped, and when the job that opened it ends.
	Db :: { handle : EngineHost.HostHandle }.{
		query! : Db, QueryProps => Try(QueryResult, QueryError)
		execute! : Db, ExecuteProps => Try(Changes, QueryError)

		## Every row of a read-only statement, a piece at a time.
		rows : Db, RowsProps -> Stream(Try(Row, QueryError))

		## Run one statement for many rows, inside a transaction of its own
		## unless one is open. The rows are taken a piece at a time.
		execute_each! : Db, ExecuteEachProps => Try(Changes, QueryError)

		## Commit when `run!` answers `Ok`, roll back when it answers
		## `Err`. Transactions do not nest.
		transaction! : Db, (Db => Try(a, err)) => Try(a, [Db(QueryError), User(err)])

		close! : Db => Try({}, [WrongContext])

		to_inspect : Db -> Str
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

An app that uses the module lists `Grants.sqlite` in its `grants`, a grant with no arguments as on Windows. `DbName.from_quote` delegates to `DbName.from_str` so valid database names can be checked at compile time as string literals; `DbName.to_inspect` and `Db.to_inspect` format concise summaries for `inspect`/`dbg` without exposing raw handle tokens. `QueryResult` stays a structural record for Windows parity, so callers transform query rows lazily without intermediate list allocations via `found.rows.iter()`.

Four things differ from Windows:

- `Sql` carries SQLite's extended result code beside its message, and the host's own refusals are tags. Windows folds both into `Sql(Str)` and `Unavailable(Str)` (`roc-native-windows/platform/Sqlite.roc:40-42`), which an app can only read.
- `TooManyDatabases` carries its limit, and `close!` returns `Try({}, [WrongContext])` so calling it from the page or `prepare!` fails explicitly rather than silently succeeding.
- `NotPrepared` is apart from `Sql` and carries the installed version. The library is the system's on both platforms, so a statement that compiles on the author's machine can be refused on a user's, and an app needs to tell that case from a statement that failed as it ran. The host reports which call failed and which SQLite it asked; what to do about it is the app's.
- `open_in_folder!` is left out, because this platform has no folder handle yet. "Add folder handles: choose a folder, list it and open its children" is where one would come from.

A `Db` here lives in one job. "Keep a SQLite database open between jobs" lets an answer carry it.

**Read a long result as a stream.** `db.rows({ sql, params })` gives every row, whatever the number. The host keeps the statement open and copies a piece of at most 256 rows or 256 KiB at a time, and the next piece only when its first row is needed. So memory follows a piece and not the result. A failure is the last item.

```roc
## Every person in name order.
people : Sqlite.Db -> Stream(Try(Sqlite.Row, Sqlite.QueryError))
people = |db| db.rows({ sql: "SELECT name, id, city FROM people ORDER BY name, id" })
```

The open statement is a handle of its own (kind 87, not sent in a message, at most 16 for a job). It ends when the stream is read to its end, when Roc drops the stream, at the database's close, and when the job's call returns. So a stream that the job keeps in a value that lives longer gives `Closed` from then on. Each piece has a number, so an old state of the stream that is asked again gives the same answer or a contract fault, and never skips rows.

- *What a write shows.* A stream gives the rows as they were when its first piece was read. SQLite leaves open what a statement sees of a write on its own connection, so the host notes which tables each open statement reads (the authorizer names them) and which tables a write changes, triggers and foreign keys included. A write to another table goes ahead, so an import can read one table and write another. Before a write to a table that a stream reads, the host reads the rest of that stream into a temporary file, a piece at a time, and the stream continues from there. The write is never refused, and memory stays at one piece.
- *A long read holds the log.* While a statement is open, the write-ahead log cannot be reset, so other jobs' writes make it grow. The bench holds a stream open beside a writer and shows the size of the log. The manual says to read a stream to its end without waits in between, and to write what is slow to a file first.
- *A stop reaches a long step.* The progress handler runs every 1,000 operations, also while a step has no row to give. So a stop ends a query that computes for minutes.

Each has a test: a write to the table that is read and to another one, a log that a held stream makes grow and that is reset after it, a stream dropped halfway, one kept for a later job, and a stop inside a step without rows.

**Any page of a list.** For a list whose scroll bar can go anywhere, number the rows of the question once, in a table `shown (place INTEGER PRIMARY KEY, id INTEGER)`, with `INSERT INTO shown (id) SELECT id FROM people WHERE … ORDER BY …`. A page is then `… JOIN people USING (id) WHERE place BETWEEN ?1 AND ?2`. That is one pass for each new question and none for each page. There is no way to skip rows, because SQLite would step over every earlier row for each page.

**What crosses to the page.** `query!` answers in the job. The job keeps, folds or writes what it read, and its own answer has the rows the window shows. The page decodes that answer on the main thread, so the manual and the examples answer with one page of a list, and give a whole result as a `File`.

## Host work

The library is the system's SQLite, `/usr/lib/libsqlite3.dylib`, as the Windows host links `winsqlite3.dll`. The platform bundles nothing for it. Its version and build options are the system's and vary with the user's macOS, and macOS 15 is the oldest this host runs on.

"Link the system's SQLite and add its functions to the linker catalog" (`observatory/01`) created the `libsqlite3` entry in `host/interfaces.json` with `/usr/lib/libsqlite3.dylib`, Apple's Mac Technology Overview evidence, and 17 recorder functions. This module calls 32 functions from `host/workers/SqliteDatabase.swift`—sharing 14 symbols with `observatory/01` (`sqlite3_open_v2`, `sqlite3_close_v2`, `sqlite3_prepare_v2`, `sqlite3_step`, `sqlite3_finalize`, `sqlite3_bind_null`, `sqlite3_bind_int64`, `sqlite3_column_type`, `sqlite3_column_int64`, `sqlite3_column_text`, `sqlite3_errmsg`, `sqlite3_extended_errcode`, `sqlite3_exec`, `sqlite3_threadsafe`) and adding 18 new symbols (`sqlite3_bind_double`, `sqlite3_bind_text64`, `sqlite3_bind_blob64`, `sqlite3_bind_parameter_count`, `sqlite3_column_count`, `sqlite3_column_name`, `sqlite3_column_double`, `sqlite3_column_blob`, `sqlite3_column_bytes`, `sqlite3_stmt_readonly`, `sqlite3_changes`, `sqlite3_total_changes`, `sqlite3_last_insert_rowid`, `sqlite3_limit`, `sqlite3_set_authorizer`, `sqlite3_progress_handler`, `sqlite3_libversion_number`, `sqlite3_stmt_status`), bringing the `libsqlite3` catalog total to 35 symbols. `transaction!` adds a 36th, `sqlite3_get_autocommit`. The wait for a busy database is the platform's own, so nothing calls `sqlite3_busy_timeout`. Each symbol's evidence is its page in sqlite.org's C interface reference (zero Apple SDK `.tbd` or header material). None is variadic. Swift cannot call `sqlite3_config` or `sqlite3_db_config`, so every setting this module needs is made with one of the calls above or with a PRAGMA.

The host cannot choose the build, so each thing the module needs is had at run time, and checked where a build could lack it:

| Need | How it is had from the system's build | If the build lacks it |
|---|---|---|
| The authorizer and the progress handler | `sqlite3_set_authorizer` and `sqlite3_progress_handler`, called on every open | A build can export both and never call the host, or export neither, so that the app does not start. The floor test below is what catches it first |
| A connection that different threads may use at different times | `SQLITE_OPEN_FULLMUTEX` in `sqlite3_open_v2`, which SQLite honours unless it was built with no mutexes | The first open calls `sqlite3_threadsafe()` and stops with a fatal error that says so if it answers 0 |
| Write-ahead logging for a writable database on disk | `PRAGMA journal_mode=WAL`, and the host reads the mode the pragma answers | The database stays on a rollback journal, which is correct and slower for a reader beside a writer, and the host says so on the console |
| No extension loading | The authorizer refuses the `load_extension` function, and the host never calls `sqlite3_enable_load_extension`, so the C entry point stays off, which is SQLite's default | Nothing: a build with no extension loading at all refuses it earlier |
| The run-time limits | `sqlite3_limit` lowers a value to 16 MiB, a statement to 1 MiB and parameters to 32,766 | SQLite silently keeps a limit at its own maximum when that is lower, so the host reads each limit back and reports the one in force in `RowTooLarge` |

What this Mac's build has is evidence for one macOS only. On macOS 26.3.1, `/usr/bin/sqlite3` reports version 3.51.0, and its `PRAGMA compile_options` lists `THREADSAFE=2`, `OMIT_LOAD_EXTENSION`, `USE_URI`, `DQS=3`, `ENABLE_FTS5`, `ENABLE_MATH_FUNCTIONS`, `MAX_LENGTH=2147483645`, `MAX_SQL_LENGTH=1000000000` and `MAX_VARIABLE_NUMBER=500000`, and no option that omits the authorizer, the progress handler or write-ahead logging. So every row of the table is met there, and the three maximums are above the limits the host sets. No public page was found that states the same for macOS 15.

So the gate tests the floor. `host/tests/SqliteFloorTests.swift` runs in the gate, whose runner is `macos-15`, against the library the host links. It prints the version and the compile options to the gate's log, runs each feature that the manual promises through `SqliteDatabase`, FTS5 with an insert and a search among them, and checks that SQLite asks the authorizer and the progress handler. A promise that fails there is taken out of the manual and is not worked around in the host.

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

Threads. No `Sqlite` call waits, so the hosted functions stay Swift. They run inside the job's guarded call, on the executor running the job, like `roc_task_*` (`host/workers/Workers.swift`). Each call first checks `WorkerContext.current` and returns `WrongContext` (`254`) on the page or inside `prepare!`. A job may resume on another executor after a wait elsewhere or at the end of a slice, so one connection is used by different threads at different times and never by two at once, which is what `SQLITE_OPEN_FULLMUTEX` provides. No other thread touches a connection while a job holds it. Each function that takes a database starts with `WorkerContext.job("Sqlite.query!", uses: token, as: .sqlite)` (`HandleKind` `84`, `Sending.moves`) and ends with `unpin`. That keeps the database open although Roc has usually dropped the box by the time the call runs. `Sqlite.roc` unboxes the token in the arguments of `SqliteHost.run!`, with no hosted call in between ("What a job opens belongs to the host" in `docs/architecture-services.adoc`). A stale token is a contract fault. So `Closed` is a state of the resource: `close!` closes the connection and leaves the slot to the box that Roc still holds, and later calls find a database without a connection. Calling through a closed or dead token answers `Closed` without touching SQLite.

Stopping. A statement holds its executor for as long as it runs. SQLite's code is host code, so the end of a slice does not take the executor from it, and a stop reaches it only where the host looks. A stop or a timeout sets the job's stop flag and cancels its coroutine; the cancel ends a wait, and no `Sqlite` call waits. "Stop a worker job that never allocates or calls the host" interrupts Roc code and leaves a hosted call to finish, so a long scan inside `sqlite3_step` would run on. A progress handler installed with `sqlite3_progress_handler(db, 1000, callback, nil)` (passing `nil` as `userData`, never a pointer to the opening job's context) runs every 1,000 virtual-machine steps on the executor running the job, reads `zl_current()` directly inside the C callback (~1.5 ns) to check the currently running job's atomic stop flag, and returns non-zero once it is set. Passing `nil` and querying `zl_current()` prevents a use-after-free when a `Db` handle is moved to another job (`network/05`) and the opening job has already ended. `sqlite3_step` then returns `SQLITE_INTERRUPT` into the hosted function, which finalizes the statement, lets its Swift values go and unwinds through `checkStop` (`host/workers/Workers.swift`). SQLite never has a `longjmp` pass through its frames, which is the rule hosted functions keep. Windows also calls `sqlite3_interrupt` from the stopping thread. This host does not: SQLite requires that an interrupt never race the connection's close, and with the handler alone that cannot happen.

Ownership. A database is a resource of kind 84 (`docs/wire-numbers.adoc`), under "Give a job's handles kinds, caps and a close when the job ends". It closes when Roc drops its last box, at `close!`, when the job's call returns, and when the job is stopped or faults. The last close of a write-ahead-log database writes its log back, which can take long. A job closes on its own coroutine and the closing queue of `HandleTable` closes the rest, so no close runs on the main thread, and a database counts for the limit until its close has ended. A transaction left open is rolled back by that close. Each close is a span of the capture, `handle-close database`, so an answer that waited for one shows it.

Paths, open flags, parameters, and encoding. Only the host turns a capability into a file name:

- `open_memory!` opens `":memory:"` with `SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX`.
- `open_app_db!` validates `DbName` at the door in `Sqlite.roc` (1 to 64 ASCII `[A-Za-z0-9_-]`, stopping on invalid names in host) and opens `<name>.db` under `~/Library/Application Support/<bundle identifier or executable name>/databases/` with `SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX`. In a spec (`Settings.current.driven`) the directory is a fresh temporary directory under `TMPDIR` removed at teardown (`host/app/Boot.swift`).
- `open_readonly_file!` opens the path of the file's `FileEntry` with `SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX` (or `InvalidFile` if the entry is a slice, a file the host made (a builder's or a response's), or its `fstat` regular-file check fails).

A file is opened read-only, which refuses every write to it. `query_only` stays off, because it would refuse a temporary table as well.

`execute_each!` takes rows from the `Iter` until it has 256 of them or 256 KiB, and sends them in one hosted call. The host prepares the statement once for that call and resets it for each row. The first call begins a transaction if none is open and the last one commits it, and a failure rolls back. Ten thousand rows are 40 calls and 40 prepares.

Counting. When a statement is finalized the host adds `sqlite3_stmt_status` for `SQLITE_STMTSTATUS_VM_STEP` to the job's `database-step`, one to `database-prepare` and its rows to `database-row`, by "Count the work of each request in the capture". A page that steps over earlier rows shows as steps, whether the SQL has an `OFFSET` or lacks an index.

SQLite opens its `-journal`, `-wal` and `-shm` files by path beside the database, which is why only app databases are writable.

Every connection sets: `foreign_keys=ON`, `trusted_schema=OFF`, `temp_store=MEMORY`; `journal_mode=WAL`, `synchronous=FULL` and `fullfsync=ON` when writable on disk; and `sqlite3_limit` lowered to 16 MiB for a value, 1 MiB for a statement and 32,766 parameters, each read back. Statements run strictly via `sqlite3_prepare_v2` (rejecting trailing non-whitespace/non-comment statements with `NotOneStatement`) and bound `params` only (`?1`, `?2`, ...): never interpolate Roc values into SQL. Binding rules: `sqlite3_bind_text64` uses `SQLITE_TRANSIENT` (`unsafeBitCast(-1, to: sqlite3_destructor_type.self)`) and `SQLITE_UTF8`; `sqlite3_bind_blob64` uses `SQLITE_TRANSIENT` and for 0-byte blobs passes the address of a real static 1-byte sentinel (neither `nil`, which binds SQL `NULL`, nor `UnsafeRawPointer(bitPattern: 1)`, which fails ASan pointer checks) so empty blobs stay `Blob([])` cleanly under ASan; `sqlite3_bind_double` follows SQLite semantics by binding `NaN` as `NULL` and preserving finite/`Inf`/`-Inf` values. Decoding rules: `sqlite3_column_type` separates `NULL` from `0` and `""`; `TEXT` and column names decode with strict UTF-8 (`Str.from_utf8`) so invalid UTF-8 in an opened `.db` returns `Refused(BadUtf8)` rather than silent replacement; `transaction!` checks `sqlite3_get_autocommit`: calling `transaction!` while already inside a transaction returns `Db(Refused(Forbidden))`. No busy timeout is set, because SQLite's own sleep would hold the executor. A call that finds the database busy did nothing, so `Sqlite.roc` waits with `WaitHost.sleep!`, which holds no worker, and asks again for up to 10 seconds. Two databases of one job on one file can wait for each other, which is why there is an end.

A commit survives a power cut. The system's build has `DEFAULT_WAL_SYNCHRONOUS=1`, with which a commit in write-ahead mode is not synced at all, so the host sets `synchronous=FULL`. `fullfsync=ON` makes every sync reach the disk and not only its cache, those of a checkpoint too. Each commit then costs milliseconds, so the manual tells an author to write many rows in one transaction.

An authorizer denies ATTACH and DETACH, transaction and savepoint statements outside `transaction!`, `load_extension`, `fts3_tokenizer` (the system's build has it, and it takes the address of code from SQL), and any PRAGMA outside the allow-list (`roc-native-windows/host/src/observe/sqlite/worker.rs:30-74`).

Bounds:

| Bound | Value | Past it |
|---|---|---|
| Rows in one result | 100,000, or `max_rows` if lower (`0` yields `rows: []`) | `Truncated` |
| Bytes in one result | 16 MiB (checked incrementally without overflow) | `Truncated` |
| One row | 16 MiB, or the build's own maximum if lower | `Refused(RowTooLarge)` |
| Open databases, in the app | 16 | `TooManyDatabases` |
| Open databases, in one job | 4 | `TooManyDatabases` |

The app-wide bound is kept at 16 because a WAL database holds three file descriptors alongside the app's files, sockets, and pipes.

The grant comes first, by the recipe in "Add Grants and refuse services an app did not declare": `Grants.sqlite` is a builder in `platform/Grants.roc` with a feature number and an empty body, and `open!` answers `NotGranted` (`253`) and opens nothing when the sealed table lacks it.

## Modelling

Quint. `models/sqlite_db.qnt` is new and models `host/workers/SqliteDatabase.swift`: two databases, two jobs, a cap of two. State: for each database a phase (`Closed`, `Open`, `Running`, `Closing`), whether a transaction is open and the job that holds it; for each job whether it is in a call, its stop flag and whether it has unwound. Actions, named as the host's: `open`, `prepare`, `step`, `progressTick`, `finalize`, `begin`, `commit`, `rollback`, `closeBang`, `dropBox`, `callReturns`, `stopRequest` (the main thread, as `models/worker_pool.qnt` names it), `unwind` and `closerRuns` (the close queue). Its `step` calls each action directly inside `any { … }` with matching `nondet` parameter names. It checks:

- `invOnlyHolderTouches`: every SQLite call on a database is made by the job that holds it, on whichever executor runs that job, or by the close queue after the holder let go, never both. This is what makes `sqlite3_interrupt` unnecessary;
- `invFinalizedBeforeUnwind`: a job that unwinds has no statement live;
- `invNoTransactionOutlivesItsJob`: a database whose holder's call ended is not in a transaction once `closerRuns`;
- `invClosedOnce`: `sqlite3_close_v2` runs once for each open, whichever of the four closes came first;
- `invCapHolds`: no more than the cap are open, and a refused open took no slot;
- `invStopBoundsWork`: after `stopRequest`, a running statement takes at most one more `progressTick`.

Witness runs to keep: `stopBeforeFirstStepTest`, `stopInsideTransactionRollsBackTest`, `closeBangThenQueryAnswersClosedTest`, `dropAndCallReturnCloseOnceTest`, `capThenCloseThenOpenTest`. `host/tests/SqliteDbModelTests.swift` replays traces the model generates against in-memory databases, restates the five witness runs as cases of the same names and runs a seeded walk. The test program runs against the system's SQLite of the machine it is on, which in the gate is the `macos-15` runner's.

Validated from captures. A database is used by jobs on the executors, stopped from the main thread and closed on its own queue, so real runs are checked too, through "Validate logs of real host runs against the Quint models". Under `ROC_HOST_OBSERVE=lossless`, the executor running the job records `open`, `prepare`, `step`, `finalize`, `begin`, `commit`, `rollback`, `closeBang`, `dropBox`, `callReturns` and `unwind`. `step` is recorded once for a statement's run, with its outcome (ended, truncated or interrupted) as an integer, and `progressTick` only when it finds the stop flag set. The main thread records `stopRequest`. The close queue records `closerRuns`. Two crossings are split. A stop is `stopRequest` on the main thread, when the flag is set, and `progressTick` on the executor, when the statement sees it. A close is the letting go on the holder's thread (`closeBang`, `dropBox`, `callReturns` or `unwind`) and `closerRuns` on the queue. A record names the job and never the thread, since a job can change executors between two calls. No executor is made to wait for the recorder; its records are taken as the pool's are. The model takes the two caps and the number of jobs as constants and defines `restore` and `matches` (with `Observe.snapshot`). Captures come from the fixture `tests/apps/sqlite`, whose specs open the app's own database, page through it, save in a transaction, stop a slow query and reach the caps.

roc-star. `tests/star/sqlite/correctness.roc` is new. Its generators make any `Cell` (every `I64`, every `F64` bit pattern including `NaN`/`Inf`/`-0.0`, text with NULs and invalid UTF-8 bytes, empty and long blobs), any parameter list and any result of up to 64 columns. It holds five properties: `rows` over a reference table gives each row once and in order, whatever the size of a page; a cell written by `Sqlite.roc`'s encoder and read by a reference decoder in the suite is the same cell, compared by bits for `Real`; a result written by a reference encoder decodes to the same columns, rows and completeness (and invalid UTF-8 answers `Refused(BadUtf8)`); `DbName.from_str` and `DbName.from_quote` accept a name iff a reference written as a byte loop does (and `DbName.to_inspect` / `Db.to_inspect` format readable summaries without exposing raw handle tokens); every status byte decodes to one tag and an unknown one crashes naming the function. `tests/star/sqlite/perf.roc` is a `Star.suite` of `Bench.workload`s: decoding a result of n rows of six cells, decoding one row holding an n-byte blob, and encoding n parameters, each `max_growth: Linear` over 64 to 65,536.

## Tests

A database is local, so specs run the system's SQLite and simulate nothing, and the gate needs no network and no service. The library is the runner's: macOS 15's in the gate, and a newer one on a contributor's newer Mac. So no spec, fixture or example may use SQL the floor lacks.

- Specs, the fixture `tests/apps/sqlite` and `tests/fixtures/requests.db` use only tables, indexes, `LIKE`, `ORDER BY`, `LIMIT`, transactions, `PRAGMA user_version` and a recursive common table expression. None uses full-text search, JSON, the math functions, window functions, `STRICT` tables or anything SQLite added after 3.8.3, and no spec asserts a version number or the text of a SQLite message that has changed between releases.
- `host/tests/SqliteFloorTests.swift` is the floor test described under "Host work". It is where the promised features are exercised, in a host test and in no app.
- `expect`s with `##` doc comments beside `Sqlite.roc`: the cell encoding both ways, every answer code, invalid UTF-8 refusal, the version's three parts from SQLite's one number, `DbName.from_str`, `DbName.from_quote`, `DbName.to_inspect`, and `Db.to_inspect`.
- A spec can give the app a database that fails, by a setup form that names one of its databases. `(database "book" "tests/fixtures/damaged.db")` puts a copy of that file where the app's own database goes, so a damaged one answers `Sql` with SQLite's own code (`SQLITE_CORRUPT` or `SQLITE_NOTADB`). `(database-pages "book" 8)` sets `max_page_count` when the app opens it, so a write that needs more answers `SQLITE_FULL`, as on a full disk, and rolls back. Both are SQLite's real failures and simulate nothing. A step of the same name changes the limit while the app runs, so a spec can fill the disk and free it.
- The fixture `tests/apps/sqlite` has a database of its own beside the file a person opens. Its specs give a database with `(files "tests/fixtures/requests.db")` and wait with `(await-work)`: a page, the next page and one from the middle, 10,000 rows written with `execute_each!`, a damaged database, a write to a full one with what was there still there, a row saved and there after a relaunch, each storage class as a cell (including `0`-byte blob vs `NULL` and invalid UTF-8 text refusal), `DROP TABLE` refused on a read-only file, a wrong parameter count, an ATTACH refused, nested `transaction!` refused, a 17th open refused, a recursive query stopped by Cancel that answers within the spec's time, and `SELECT no_such_function(1)`, which every SQLite refuses, shown as `NotPrepared`.
- `host/tests/SqliteTests.swift` covers `NotGranted` (`253`, an open against a sealed table without the grant opens nothing), `WrongContext` (`254`), `open_app_db!` path containment (`..`/`/`/NUL rejected), `DbName` contract faults, binding and reading 0-byte blobs via the static 1-byte sentinel under ASan (distinct from `NULL`), and `sqlite3_progress_handler` interruption via `zl_current()` with `nil` `userData`.
- `tests/fixtures/requests.db` is a few hundred kilobytes, committed, with the `.sql` that made it beside it.

## Documentation

- `docs/services.adoc` gains "SQLite" under/after "Workers" (reference): `DbName` (`from_str`, `from_quote`, `to_inspect`), `Db` (`to_inspect`), `QueryResult` (structural record iterated via `found.rows.iter()`), the three opens and which is writable, `query!`, `execute!` and `execute_each!` with their bounds and defaults, `Truncated`, `rows`, `transaction!`, `close!`, and every refusal and error tag. "Workers", "What a job may do", lists the module.
- The same reference section has "The SQL an app may rely on". It opens by saying the SQLite is macOS's own, so its version and features are those of the user's Mac, and that the host runs on macOS 15 and later. Then three lists:
  - Promised on every supported Mac, and held by the floor test in the gate: the core language, window functions, UPSERT, `STRICT` tables, and the JSON functions with `->` and `->>`. Each is in SQLite by release 3.38.0, and a community table of the SQLite each macOS ships gives 3.39.5 for macOS 13.2, two major releases under the floor.
  - Promised only if the floor test holds them on the `macos-15` runner, because each is a build option and not a version: full-text search with FTS5, R-trees and the math functions. All are on in macOS 26.3.1. If one fails on the runner it moves to the third list before this issue lands.
  - Not promised: JSONB, which arrived in 3.45.0, and anything newer; the session extension and every other optional module; loading an extension, which is refused on every Mac.
  The section then says how double-quoted text is read, in one line, and tells the author to write names bare and bind values.
- `docs/specs.adoc`, "Setup" and "Steps" (reference): `database` and `database-pages`.
- `docs/connections.adoc` gains "Keep an app's data in SQLite" (how-to): create the schema on first open, bind parameters, write many rows with `execute_each!`, read a long result in pages by key or by place, and answer the page with the rows it shows. Its code is included from `tests/apps/sqlite/src/` with `[specs=…]` and links to the reference.
- The how-to ends with "Use SQL that not every Mac has". It tells the author to do three things: look the feature up in the reference's lists; if it is outside the first list, run the app's specs on a Mac with the oldest macOS the app supports, since a spec uses that Mac's SQLite; and in the app, match `NotPrepared` on the statement that needs the feature and either fall back or tell the person. It gives the command that shows what a Mac has, `/usr/bin/sqlite3 :memory: 'select sqlite_version(); PRAGMA compile_options;'`, and a sentence an app can show, built in Roc from the tag: "This Mac's SQLite (3.43.2) cannot run the search: no such module: fts5."
- `docs/grants.adoc`, "Select grants" (how-to): `Grants.sqlite`.
- `docs/tool.adoc`, the reference of the host's `ROC_*` variables: the line `ROC_TRACE` writes for a statement that was not prepared.
- `docs/architecture-services.adoc` gains "SQLite" under "Workers" (explanation): that the library is the system's and why the platform bundles none, the table of what the module needs of it and how each is had, the three hosted functions, why a stop goes through `sqlite3_progress_handler` with `nil` `userData` reading `zl_current()` directly and why no interrupt is sent, the static 1-byte sentinel for 0-byte blobs, that a statement and the busy sleep hold an executor, the close queue, where the app's databases live, the authorizer and the bounds table. A Mermaid state diagram shows a database from open to closed, with the four ways it is let go meeting at the close queue. `docs/architecture-build.adoc`, "Linker inputs" lists `libsqlite3` among the libraries a binary loads.
- `docs/security.adoc` (explanation): what the authorizer and the path rules keep an app's SQL from doing, and that the SQLite's version depends on the installed macOS, as `roc-native-windows/docs/security.adoc` says of Windows updates.
- `docs/wire-numbers.adoc` (reference): handle kind 84 and the status bytes.
- `docs/conventions.adoc`, "The models" (reference), `models/README.md`, and `docs/checking.adoc` (how-to): `sqlite_db.qnt`, its captures, the two suites and the floor test join the lists, with the rule that a spec or an example uses no SQL outside the core.
- `docs/search-config.tsv`: add `term` rows for `Sqlite`, `open_memory!`, `open_app_db!`, `open_readonly_file!`, and `Grants.sqlite`.
- Release notes: "A worker job can query SQLite databases with `Sqlite`: the app's own, read-write; a file a person picked, read-only; or one in memory. Needs `Grants.sqlite`. The SQLite is macOS's own."

## Examples

This ships with the fixture `tests/apps/sqlite`: a contrived screen with an Open button, a query field, a long list of cells and an app database that it fills. The how-to includes its task code, so that code is written to be read. The comments say where a schema is created and how `PRAGMA user_version` says whether to, why a term is bound and never pasted into SQL, and which index each page needs.

Contacts moves its book into SQLite with "Keep a SQLite database open between jobs", where it can search on one open connection. Moving it here would open the database for every key typed.

## Decisions

- Leave out `skip_rows`, which Windows has. Its cost grows with the place in the result, and nothing in the call shows it. A page by key or by place costs the page.
- Keep a statement open for a stream (`rows`), and end it with the job's call. Pages by key need an index, a key without equal rows and a second form of each query.
- Pass `nil` as `userData` to `sqlite3_progress_handler` and read `zl_current()` directly inside the C progress callback (~1.5 ns) to check the currently running job's stop flag, preventing a use-after-free when a `Db` handle is moved to another job (`network/05`) and the opening job ends.
- For 0-byte blobs in `sqlite3_bind_blob64`, pass a real static 1-byte sentinel address (neither `nil`, which binds SQL `NULL`, nor `UnsafeRawPointer(bitPattern: 1)`, which fails ASan pointer checks).
- Leave double-quoted string behavior at the system default (`DQS=3`) because Swift cannot call the variadic `sqlite3_db_config` without introducing a C shim file, and `roc-native-windows` also leaves system `DQS` as-is. Document the rule to write column names bare and bind every value; if a C helper file later enters the host, disable `SQLITE_DBCONFIG_DQS_DML` and `SQLITE_DBCONFIG_DQS_DDL` there.
- Run statements synchronously on the worker executor via `sqlite3_progress_handler` (checking the stop flag every 1,000 VM steps), rather than dispatching statements onto a separate host queue and parking at `zl_event_wait`. Parking under `SQLITE_OPEN_FULLMUTEX` would hold SQLite's frames and internal connection mutex across thread migration; if captures show statements that starve later, moving statements off-coroutine is a clean follow-up.
- When `open_app_db!` runs outside an `.app` bundle with no bundle identifier, store databases under `~/Library/Application Support/<executable name>/databases/`.

## Performance

- **What can grow:** rows in a table and in a result, bytes in a cell, parameters, statements in a transaction, pages read and open databases. One page must not cost more because the table or the place in it is larger, and nothing may run on the main thread.
- **Record:** `tests/apps/sqlite`. Add a scenario in `bench/app` over 1,000, 10,000 and 100,000 rows that reads the first page, a page from the middle, the last page and one search, writes all rows, and saves one. The workloads in `tests/star/sqlite/perf.roc` check linear growth.
- **Expected cost:** one job and one answer turn for each page, search or save. `database-step`, the job's allocations and the answer's bytes for a page are equal across table sizes and places. A search that no index serves is linear in the table, once for each question. A write of n rows is n/256 prepares and one transaction. No wakeups while a database rests.
- **Look for:** a page whose `database-step` grows with its place, a sort that an index should have given, a schema checked on every search, and rows answered that no view shows.
- **Queries:** `workers` and `effects` with their counts, `turns`, `allocations` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Sqlite.roc` and `platform/SqliteHost.roc` expose `Db` (including `to_inspect`), `DbName` (including `from_quote` delegating to `from_str`, and `to_inspect`), `Cell`, `QueryResult` (kept as a structural record for Windows parity), `QueryProps`, `ExecuteProps`, `ExecuteEachProps`, `Refusal`, `OpenError`, `QueryError`, `open_memory!`, `open_app_db!`, `open_readonly_file!`, `query!`, `execute!`, `execute_each!`, `rows`, `transaction!`, and `close!`, with `Grants.sqlite` added to `platform/Grants.roc` and `platform/GrantHost.roc`.
- [ ] `host/interfaces.json` lists the `Sqlite` symbols under `libsqlite3` with `sqlite.org/c3ref/` evidence and zero Apple SDK material; `blueprint run build -- host --reproduce` passes for `arm64mac` and `x64mac`.
- [ ] `host/workers/SqliteDatabase.swift` enforces `Grants.sqlite` (`NotGranted` `253`), `WrongContext` (`254`), `HandleKind` `84` caps (4 per job, 16 per app), `SQLITE_OPEN_FULLMUTEX`, `WAL`, `foreign_keys=ON`, `trusted_schema=OFF`, no busy timeout (the job waits and asks again for up to 10 seconds), `sqlite3_limit` bounds, authorizer allow-list, bound parameters only (`SQLITE_TRANSIENT`), 0-byte blobs via a real static 1-byte sentinel (distinct from `NULL` and ASan-clean), strict UTF-8 decoding (`BadUtf8`), the three `database-` counts, 16 MiB / 100k row caps, `sqlite3_progress_handler` registered with `nil` `userData` reading `zl_current()` directly, and closes on the closing queue that every kind shares, which `await-work` waits for.
- [ ] A spec of `tests/apps/sqlite` waits for a held lock until the end of the 10 seconds and shows `StillBusy`. It moves the clock of the jobs' waits, so it takes no real time.
- [ ] `models/sqlite_db.qnt` passes `quint test` and `quint run --mbt` (all 6 invariants and 5 witnesses); `host/tests/SqliteDbModelTests.swift`, `host/tests/SqliteFloorTests.swift` (on `macos-15`), and `host/tests/SqliteTests.swift` pass under plain/ASan/TSan; capture validation passes on `tests/apps/sqlite`. The bench holds `database-step` for a page equal at its three sizes.
- [ ] `tests/star/sqlite/{correctness,perf}.roc` (`max_growth: Linear`), `tests/apps/sqlite` specs, and `docs/` (`services`, `connections`, `grants`, `tool`, `architecture-services`, `architecture-build`, `security`, `wire-numbers`, `conventions`, `checking`, `models/README.md`, `docs/search-config.tsv`) pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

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
