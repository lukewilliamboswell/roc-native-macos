app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Effect
import pf.Files
import pf.Grants
import pf.Sqlite
import pf.System
import pf.Tea
import pf.TeaUi as Ui
import pf.Worker

grants = Grants.use([Grants.workers, Grants.sqlite, Grants.files])

## Databases in worker jobs: the app's own, one in memory and a file that a
## person opened.
main : Tea.Program(Model, Msg)
main =
	Tea.program({ init, update, view })
		.with_workers([
			visit.registration(),
			read_file.registration(),
			cells_kept.registration(),
			refusals.registration(),
			limits.registration(),
			endless.registration(),
			prepared.registration([ask_prepared.registration()]),
			hold.registration(),
			look.registration(),
			held.registration(),
			copied.registration(),
			passing.registration(),
			read_while_written.registration(),
			transactions.registration(),
			computed.registration(),
			spin.registration(),
			filled.registration(),
			write_large.registration(),
			keep.registration(),
			keep_file.registration(),
			keep_four.registration(),
			ask_kept.registration(),
			endless_kept.registration(),
		])

Problem : [Open(Sqlite.OpenError), Query(Sqlite.QueryError)]

# tag::visit[]
## Count the launches of the app in a database of its own.
visit : Worker.Task({}, Sqlite.Rows, Problem)
visit = Worker.task({
	name: "roc-native-macos.fixture/sqlite/visit",
	run!: |_| {
		db = Sqlite.open_app_db!({ name: "visits" }) ? |problem| Open(problem)
		create_schema!(db) ? |problem| Query(problem)
		_ = db.execute!({ sql: "INSERT INTO visits (note) VALUES (?1)", params: [Text("A visit")] }) ? |problem| Query(problem)
		found = db.query!({ sql: "SELECT id, note FROM visits ORDER BY id DESC", max_rows: 10 }) ? |problem| Query(problem)
		Ok(found.rows)
	},
})

## `user_version` is the app's own number, and 0 in a new database. So a later
## version of the app knows which tables it finds.
create_schema! : Sqlite.Db => Try({}, Sqlite.QueryError)
create_schema! = |db| {
	version = db.query!({ sql: "PRAGMA user_version" })?
	if version.rows.to_list() == [[Int(0)]] {
		_ = db.execute!({ sql: "CREATE TABLE IF NOT EXISTS visits (id INTEGER PRIMARY KEY, note TEXT NOT NULL)" })?
		_ = db.execute!({ sql: "PRAGMA user_version = 1" })?
	}
	Ok({})
}

# end::visit[]

## Read a file that a person opened, and try to change it.
read_file : Worker.Task(Files.File, List(Str), Problem)
read_file = Worker.task({
	name: "roc-native-macos.fixture/sqlite/read-file",
	run!: |file| {
		db = Sqlite.open_readonly_file!(file) ? |problem| Open(problem)
		found = db.query!({ sql: "SELECT * FROM requests ORDER BY id", max_rows: 2 }) ? |problem| Query(problem)
		dropped = match db.execute!({ sql: "DROP TABLE requests" }) {
			Err(Sql({ code: 8, .. })) => "Read-only"
			other => Str.inspect(other)
		}
		Ok(["Columns: ${Str.join_with(found.columns, ", ")}", Str.inspect(found.rows), Str.inspect(found.completeness), dropped])
	},
})

## Every storage class comes back as it went, bound and never written into SQL.
cells_kept : Worker.Task({}, List(Str), Problem)
cells_kept = Worker.task({
	name: "roc-native-macos.fixture/sqlite/cells",
	run!: |_| {
		db = Sqlite.open_memory!() ? |problem| Open(problem)
		row = [Null, Int(-9_223_372_036_854_775_808), Real(0.25), Text("Événement'); DROP TABLE t; --"), Blob([0, 255]), Blob([]), Text("")]
		found = db.query!({ sql: "SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7", params: row }) ? |problem| Query(problem)
		Ok([if (found.rows.to_list() == [row]) "Every cell came back" else Str.inspect(found.rows)])
	},
})

## What the host will not run.
refusals : Worker.Task({}, List(Str), Problem)
refusals = Worker.task({
	name: "roc-native-macos.fixture/sqlite/refusals",
	run!: |_| {
		db = Sqlite.open_memory!() ? |problem| Open(problem)
		asked = [
			db.query!({ sql: "SELECT ?1, ?2", params: [Int(1)] }).map_ok(|_| {}),
			db.query!({ sql: "SELECT 1; SELECT 2" }).map_ok(|_| {}),
			db.query!({ sql: "SELECT CAST(x'ff' AS TEXT)" }).map_ok(|_| {}),
			db.execute!({ sql: "SELECT 1" }).map_ok(|_| {}),
			db.execute!({ sql: "ATTACH ':memory:' AS other" }).map_ok(|_| {}),
			db.execute!({ sql: "BEGIN" }).map_ok(|_| {}),
		]
		missing = match db.query!({ sql: "SELECT no_such_function(1)" }) {
			Err(NotPrepared({ error, .. })) => "Not prepared: ${error.message}"
			other => Str.inspect(other)
		}
		_ = db.close!()
		closed = db.query!({ sql: "SELECT 1" }).map_ok(|_| {})
		Ok(asked.append(closed).map(Str.inspect).append(missing))
	},
})

## A job has at most four databases open, and one that it closed makes room.
limits : Worker.Task({}, List(Str), Problem)
limits = Worker.task({
	name: "roc-native-macos.fixture/sqlite/limits",
	run!: |_| {
		var $open = []
		for _ in (0.U64).until(4) {
			$open = $open.append(Sqlite.open_memory!() ? |problem| Open(problem))
		}
		path = Sqlite.app_db_path!({ name: "visits" }) ? |problem| Open(problem)
		again_path = Sqlite.app_db_path!({ name: "visits" }) ? |problem| Open(problem)
		other_path = Sqlite.app_db_path!({ name: "other" }) ? |problem| Open(problem)
		if path == "" or path != again_path or path == other_path {
			crash "SQLite app database paths are not stable and distinct"
		}
		fifth = Sqlite.open_memory!().map_ok(|_| {})
		for db in $open.take_first(1) {
			_ = db.close!()
		}
		again = Sqlite.open_memory!().map_ok(|_| {})
		var $alive = 0.U64
		for db in $open {
			$alive = $alive + (if (db.query!({ sql: "SELECT 1" }).is_ok()) 1 else 0)
		}
		Ok([Str.inspect(fifth), Str.inspect(again), "${$alive.to_str()} still open"])
	},
})

## A query that gives no row and never ends, so only a stop ends it.
endless : Worker.Task({}, List(Str), Problem)
endless = Worker.task({
	name: "roc-native-macos.fixture/sqlite/endless",
	run!: |_| {
		db = Sqlite.open_memory!() ? |problem| Open(problem)
		found = db.query!({ sql: "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT count(*) FROM n" }) ? |problem| Query(problem)
		Ok([Str.inspect(found.rows)])
	},
})

## Leave a note, then write to the same database until a stop. The statement
## adds no row, and no other connection can write meanwhile.
hold : Worker.Task({}, List(Str), Problem)
hold = Worker.task({
	name: "roc-native-macos.fixture/sqlite/hold",
	run!: |_| {
		db = Sqlite.open_app_db!({ name: "visits" }) ? |problem| Open(problem)
		create_schema!(db) ? |problem| Query(problem)
		_ = db.execute!({ sql: "INSERT INTO visits (note) VALUES ('Holding')" }) ? |problem| Query(problem)
		_ = db.execute!({ sql: "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) INSERT INTO visits (note) SELECT count(*) FROM n" }) ? |problem| Query(problem)
		Ok([])
	},
})

## Hold the database in a transaction for an hour.
held : Worker.Task({}, List(Str), Problem)
held = Worker.task({
	name: "roc-native-macos.fixture/sqlite/held",
	run!: |_| {
		db = Sqlite.open_app_db!({ name: "visits" }) ? |problem| Open(problem)
		db.transaction!(
			|open| {
				create_schema!(open) ? |problem| Query(problem)
				_ = open.execute!({ sql: "INSERT INTO visits (note) VALUES ('Never kept')" }) ? |problem| Query(problem)
				_ = System.sleep!(3_600_000)
				Ok([])
			},
		).map_err(
			|problem| match problem {
				Db(error) => Query(error)
				User(error) => error
			},
		)
	},
})

## Compute for an hour in a transaction, and then without end. It reads the clock and
## then waits, so a spec that sees the wait knows when the hour began.
computed : Worker.Task({}, List(Str), Problem)
computed = Worker.task({
	name: "roc-native-macos.fixture/sqlite/computed",
	run!: |_| {
		db = Sqlite.open_app_db!({ name: "visits" }) ? |problem| Open(problem)
		create_schema!(db) ? |problem| Query(problem)
		turns = db.transaction!(
			|open| {
				_ = open.execute!({ sql: "INSERT INTO visits (note) VALUES ('Computed')" }) ? |problem| Query(problem)
				start = now_ms!()
				_ = System.sleep!(10)
				var $turns = 0.U64
				while now_ms!() < start + 3_600_000 {
					$turns = $turns + 1
				}
				Ok($turns)
			},
		) ? |problem| match problem {
			Db(error) => Query(error)
			User(error) => error
		}
		Ok(never_ends(turns))
	},
})

now_ms! : () => I64
now_ms! = || System.read_wall_clock!() ?? 0

## Neither allocates nor calls the host, so only a stop ends it.
spin : Worker.Task(U64, List(Str), Problem)
spin = Worker.task({
	name: "roc-native-macos.fixture/sqlite/spin",
	run!: |start| Ok(never_ends(start)),
})

never_ends : U64 -> List(Str)
never_ends = |start| {
	var $n = start + 2
	while $n != 1 {
		$n = if ($n > 1_000) 2 else $n + 1
	}
	[]
}

## With a transaction and a stream open, take this many MiB, and then an hour.
filled : Worker.Task(U64, List(Str), Problem)
filled = Worker.task({
	name: "roc-native-macos.fixture/sqlite/filled",
	memory_limit: Mib(8),
	run!: |mib| {
		db = Sqlite.open_app_db!({ name: "visits" }) ? |problem| Open(problem)
		create_schema!(db) ? |problem| Query(problem)
		db.transaction!(
			|open| {
				_ = open.execute!({ sql: "INSERT INTO visits (note) VALUES ('Never kept')" }) ? |problem| Query(problem)
				numbers = open.rows({ sql: "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 600) SELECT i FROM n" })
				var $read = 0.U64
				for! _ in numbers {
					if $read == 0 {
						bytes = List.repeat(1.U8, mib * 1_048_576)
						_ = System.sleep!(3_600_000)
						$read = bytes.len()
					}
				}
				Ok([$read.to_str()])
			},
		).map_err(
			|problem| match problem {
				Db(error) => Query(error)
				User(error) => error
			},
		)
	},
})

## Read one table to its end and write each row to another one.
copied : Worker.Task({}, List(Str), Problem)
copied = Worker.task({
	name: "roc-native-macos.fixture/sqlite/copied",
	run!: |_| {
		db = Sqlite.open_app_db!({ name: "copies" }) ? |problem| Open(problem)
		_ = db.execute!({ sql: "CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT)" }) ? |problem| Query(problem)
		_ = db.execute!({ sql: "CREATE TABLE copies (id INTEGER PRIMARY KEY, name TEXT)" }) ? |problem| Query(problem)
		people = (1.U64).to(1000).map(|n| [Int(n.to_i64_wrap()), Text("Person ${n.to_str()}")])
		added = db.execute_each!({ sql: "INSERT INTO people VALUES (?1, ?2)", rows: people }) ? |problem| Query(problem)
		var $read = 0.U64
		for! item in db.rows({ sql: "SELECT id, name FROM people ORDER BY id" }) {
			row = item ? |problem| Query(problem)
			$read = $read + 1
			# The first write keeps the rest of the rows, and this one is in another table.
			if $read % 500 == 0 {
				_ = db.execute!({ sql: "INSERT INTO copies VALUES (?1, ?2)", params: row }) ? |problem| Query(problem)
			}
		}
		found = db.query!({ sql: "SELECT * FROM copies" }) ? |problem| Query(problem)
		Ok(["${added.rows_affected.to_str()} added, ${$read.to_str()} read", Str.inspect(found.rows)])
	},
})

## Count the visits of this run in a database that two connections have open.
passing : Worker.Task({}, List(Str), Problem)
passing = Worker.task({
	name: "roc-native-macos.fixture/sqlite/passing",
	run!: |_| {
		one = Sqlite.open_temporary_db!({ name: "visits" }) ? |problem| Open(problem)
		other = Sqlite.open_temporary_db!({ name: "visits" }) ? |problem| Open(problem)
		_ = one.execute!({ sql: "CREATE TABLE IF NOT EXISTS visits (id INTEGER PRIMARY KEY)" }) ? |problem| Query(problem)
		_ = one.execute!({ sql: "INSERT INTO visits DEFAULT VALUES" }) ? |problem| Query(problem)
		found = other.query!({ sql: "SELECT count(*) FROM visits" }) ? |problem| Query(problem)
		Ok(["This run: ${Str.inspect(found.rows)}"])
	},
})

## Streams that meet a write, another stream, a close and their own limit.
read_while_written : Worker.Task({}, List(Str), Problem)
read_while_written = Worker.task({
	name: "roc-native-macos.fixture/sqlite/read-while-written",
	run!: |_| {
		db = Sqlite.open_memory!() ? |problem| Open(problem)
		_ = db.execute!({ sql: "CREATE TABLE n (i INTEGER PRIMARY KEY)" }) ? |problem| Query(problem)
		_ = db.execute_each!({ sql: "INSERT INTO n VALUES (?1)", rows: (1.U64).to(600).map(|i| [Int(i.to_i64_wrap())]) }) ? |problem| Query(problem)
		all = db.rows({ sql: "SELECT i FROM n ORDER BY i" })

		var $kept = 0.U64
		for! item in all {
			_ = item ? |problem| Query(problem)
			if $kept == 0 {
				_ = db.execute!({ sql: "DELETE FROM n WHERE i > 300" }) ? |problem| Query(problem)
			}
			$kept = $kept + 1
		}

		# Each reads the statement again.
		var $pairs = 0.U64
		for! _ in all {
			for! _ in all.take_first(2) {
				$pairs = $pairs + 1
			}
		}

		var $pieces = []
		for! piece in db.pieces({ sql: "SELECT i FROM n" }) {
			found = piece ? |problem| Query(problem)
			$pieces = $pieces.append(found.len())
		}

		var $open = []
		var $most = "no limit"
		while $most == "no limit" {
			match Stream.next!(all) {
				One({ item: Ok(_), rest }) => {
					$open = $open.append(rest)
				}
				One({ item: Err(problem), .. }) => {
					$most = Str.inspect(problem)
				}
				_ => {
					$most = "no row"
				}
			}
		}

		_ = db.close!()
		last = $open.last() ? |_| Query(Closed)
		end = last.fold!(Str.inspect("no item"), |_, item| Str.inspect(item.map_ok(|_| {})))
		Ok(["${$kept.to_str()} rows beside a write", "${$pairs.to_str()} rows of inner streams", "${$open.len().to_str()} open: ${$most}", "Pieces of ${Str.inspect($pieces)}", "After the close: ${end}"])
	},
})

## What a transaction keeps.
transactions : Worker.Task({}, List(Str), Problem)
transactions = Worker.task({
	name: "roc-native-macos.fixture/sqlite/transactions",
	run!: |_| {
		db = Sqlite.open_memory!() ? |problem| Open(problem)
		_ = db.execute!({ sql: "CREATE TABLE n (i INTEGER PRIMARY KEY)" }) ? |problem| Query(problem)
		add! = |open, i| open.execute!({ sql: "INSERT INTO n VALUES (?1)", params: [Int(i)] })
		kept = db.transaction!(|open| add!(open, 1))
		left = db.transaction!(
			|open| {
				_ = add!(open, 2)?
				add!(open, 1)
			},
		)
		nested = db.transaction!(|open| Ok(open.transaction!(|_| Ok({})).map_err(|_| "Refused")))
		half = db.execute_each!({ sql: "INSERT INTO n VALUES (?1)", rows: [3, 4, 1].iter().map(|i| [Int(i)]) })
		found = db.query!({ sql: "SELECT i FROM n" }) ? |problem| Query(problem)
		Ok([Str.inspect(kept.map_ok(|_| {})), Str.inspect(left.map_ok(|_| {})), Str.inspect(nested), Str.inspect(half.map_ok(|_| {})), Str.inspect(found.rows)])
	},
})

## Write more than a small disk holds, in one transaction, and go on after it failed.
write_large : Worker.Task({}, List(Str), Problem)
write_large = Worker.task({
	name: "roc-native-macos.fixture/sqlite/write-large",
	run!: |_| {
		db = Sqlite.open_app_db!({ name: "visits" }) ? |problem| Open(problem)
		create_schema!(db) ? |problem| Query(problem)
		write! = |open, note| open.execute!({ sql: "INSERT INTO visits (note) VALUES (?1)", params: [Text(note)] }).map_ok(|_| {})
		kept = db.transaction!(
			|open| {
				first = write!(open, Str.repeat("A long note. ", 10_000))
				next = write!(open, "A visit")
				match first {
					Ok(_) => Ok({})
					Err(_) => Err("${Str.inspect(first)} and then ${Str.inspect(next)}")
				}
			},
		)
		found = db.query!({ sql: "SELECT count(*) FROM visits" }) ? |problem| Query(problem)
		Ok([Str.inspect(kept), Str.inspect(found.rows)])
	},
})

## Wait until the database has a note.
look : Worker.Task({}, {}, Problem)
look = Worker.task({
	name: "roc-native-macos.fixture/sqlite/look",
	run!: |_| {
		db = Sqlite.open_app_db!({ name: "visits" }) ? |problem| Open(problem)
		var $found = False
		while !$found {
			_ = System.sleep!(1)
			match db.query!({ sql: "SELECT 1 FROM visits LIMIT 1" }) {
				Ok(result) => {
					$found = result.rows.len() == 1
				}
				Err(NotPrepared(_)) => {}
				Err(problem) => return Err(Query(problem))
			}
		}
		Ok({})
	},
})

## A preparation keeps its state for later jobs, so it opens no database.
prepared : Worker.Preparation({}, Str, Problem)
prepared = Worker.preparation({
	name: "roc-native-macos.fixture/sqlite/prepared",
	prepare!: |_| Ok(Str.inspect(Sqlite.open_memory!().map_ok(|_| {}))),
})

ask_prepared = prepared.task({ name: "roc-native-macos.fixture/sqlite/prepared/ask", run!: |opened, _| Ok([opened]) })

## What a job answers with when the page keeps its database.
Kept : { db : Sqlite.Db, lines : List(Str) }

## Open a database for the jobs to come, and leave a stream halfway.
keep : Worker.Task({}, Kept, Problem)
keep = Worker.task({
	name: "roc-native-macos.fixture/sqlite/keep",
	run!: |_| {
		db = Sqlite.open_memory!() ? |problem| Open(problem)
		kept_halfway!(db, "SELECT i FROM n")
	},
})

## The same with a database that a person dropped. Its rows keep others from writing.
keep_file : Worker.Task(Files.File, Kept, Problem)
keep_file = Worker.task({
	name: "roc-native-macos.fixture/sqlite/keep-file",
	run!: |file| {
		db = Sqlite.open_readonly_file!(file) ? |problem| Open(problem)
		kept_halfway!(db, "SELECT requests.id FROM n, requests")
	},
})

kept_halfway! : Sqlite.Db, Str => Try(Kept, Problem)
kept_halfway! = |db, select| {
	_ = db.execute!({ sql: "CREATE TEMP TABLE asked (note TEXT)" }) ? |problem| Query(problem)
	numbers = db.rows({ sql: "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 600) ${select}" })
	first = match Stream.next!(numbers) {
		One({ item: Ok(row), .. }) => Str.inspect(row)
		_ => "No row"
	}
	Ok({ db, lines: ["Kept after ${first}"] })
}

## As many databases as one job can open, for the page to keep.
keep_four : Worker.Task({}, List(Sqlite.Db), Problem)
keep_four = Worker.task({
	name: "roc-native-macos.fixture/sqlite/keep-four",
	run!: |_| {
		var $open = []
		for _ in (0.U64).until(4) {
			$open = $open.append(Sqlite.open_memory!() ? |problem| Open(problem))
		}
		Ok($open)
	},
})

## The temporary table is on this connection alone, so its rows show that each
## job has the same one.
ask_kept : Worker.Task(Sqlite.Db, Kept, Problem)
ask_kept = Worker.task({
	name: "roc-native-macos.fixture/sqlite/ask-kept",
	run!: |db| {
		_ = db.execute!({ sql: "INSERT INTO asked VALUES ('A question')" }) ? |problem| Query(problem)
		found = db.query!({ sql: "SELECT count(*) FROM asked" }) ? |problem| Query(problem)
		Ok({ db, lines: ["Asked ${Str.inspect(found.rows)}"] })
	},
})

endless_kept : Worker.Task(Sqlite.Db, Kept, Problem)
endless_kept = Worker.task({
	name: "roc-native-macos.fixture/sqlite/endless-kept",
	run!: |db| {
		found = db.query!({ sql: "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT count(*) FROM n" }) ? |problem| Query(problem)
		Ok({ db, lines: [Str.inspect(found.rows)] })
	},
})

# ------------------------------------------------------------------ the page

Scene : [Nothing, Visiting, Reading(Files.File), Cells, Refusals, Limits, Endless, Preparing, Copying, Passing, Streaming, Transacting, Filling(U64), Writing, Computing]

## A job that writes beside one that keeps the database busy. The first look
## finds the busy one, the second answers while the other waits, and then the
## busy one is stopped. A visitor writes beside whatever computes.
Beside : [Nobody, FirstLook, SecondLook, Transaction, Visitor]

Place : [Nowhere, Here(Sqlite.Db)]

Model : {
	scene : Scene,
	scene_slots : U64,
	told : List(Str),
	beside : Beside,
	db : Place,
	sent : Place,
	hoard : List(Sqlite.Db),
}

Msg : [
	Ask(Scene),
	OpenDatabase(Files.Received),
	Cancel,
	SetBeside(Beside),
	KeepDb,
	DropKeep(Files.Received),
	AskIt,
	AskEndlessly,
	AskSent,
	LetGo,
	KeepFour,
	LetAllGo,
	Answered(Try(List(Str), Worker.Error(Problem))),
	GivenBack(Try(Kept, Worker.Error(Problem))),
	Hoarded(Try(List(Sqlite.Db), Worker.Error(Problem))),
	Looked(Try(Beside, Worker.Error(Problem))),
]

init : () -> (Model, Tea.Cmd(Msg))
init = || ({ scene: Nothing, scene_slots: 0, told: [], beside: Nobody, db: Nowhere, sent: Nowhere, hoard: [] }, Tea.none())

start_scene : Model, Scene -> (Model, Tea.Cmd(Msg))
start_scene = |model, scene| {
	asks = plan(scene)
	var $cmds = []
	for slot in (asks.len()).until(model.scene_slots) {
		$cmds = $cmds.append(Tea.cancel("scene-${slot.to_str()}"))
	}
	starts = asks.map_with_index(|ask, slot| Tea.latest("scene-${slot.to_str()}", ask, |result| Answered(result)))
	({ ..model, scene, scene_slots: asks.len(), told: [] }, Tea.batch($cmds.concat(starts)))
}

beside_cmds : Beside, Beside -> List(Tea.Cmd(Msg))
beside_cmds = |old, new| {
	holder_cmds = if holder(old) != holder(new) {
		match holding(holder(new)) {
			[] => [Tea.cancel("holder")]
			[ask] => [Tea.latest("holder", ask, |result| Answered(result))]
			_ => [Tea.cancel("holder")]
		}
	} else {
		[]
	}
	look_cmds = if old != new {
		if (new == Nobody or new == Transaction or new == Visitor) [Tea.cancel("look")] else [Tea.latest("look", look.ask({}).map_ok(|_| new), |result| Looked(result))]
	} else {
		[]
	}
	holder_cmds.concat(look_cmds)
}

update : Model, Msg -> (Model, Tea.Cmd(Msg))
update = |model, msg| match msg {
	Ask(scene) => start_scene(model, scene)
	OpenDatabase({ files, .. }) => match files.first() {
		Ok(file) => start_scene(model, Reading(file))
		Err(_) => (model, Tea.none())
	}
	Cancel => {
		(cleared, scene_cmd) = start_scene(model, Nothing)
		extra = beside_cmds(cleared.beside, Nobody).append(Tea.cancel("keeping"))
		({ ..cleared, beside: Nobody }, Tea.batch([scene_cmd].concat(extra)))
	}
	SetBeside(next_beside) => ({ ..model, beside: next_beside }, Tea.batch(beside_cmds(model.beside, next_beside)))
	KeepDb => (model, Tea.latest("keeping", keep.ask({}), |result| GivenBack(result)))
	DropKeep({ files, .. }) => match files.first() {
		Ok(file) => (model, Tea.latest("keeping", keep_file.ask(file), |result| GivenBack(result)))
		Err(_) => (model, Tea.none())
	}
	AskIt => match model.db {
		Nowhere => (model, Tea.none())
		Here(db) => ({ ..model, sent: Here(db) }, Tea.latest("keeping", ask_kept.ask(db), |result| GivenBack(result)))
	}
	AskEndlessly => match model.db {
		Nowhere => (model, Tea.none())
		Here(db) => ({ ..model, sent: Here(db) }, Tea.latest("keeping", endless_kept.ask(db), |result| GivenBack(result)))
	}
	AskSent => match model.sent {
		Nowhere => (model, Tea.none())
		Here(db) => (model, Tea.latest("keeping", ask_kept.ask(db), |result| GivenBack(result)))
	}
	LetGo => ({ ..model, db: Nowhere, sent: Nowhere }, Tea.cancel("keeping"))
	KeepFour => (model, Tea.latest("hoard", keep_four.ask({}), |result| Hoarded(result)))
	LetAllGo => ({ ..model, hoard: [] }, Tea.cancel("hoard"))
	Answered(result) => (
		{
			..model,
			told: match result {
				Ok(lines) => lines
				Err(Failed(Query(StillBusy({ waited_ms })))) => ["Busy for ${(waited_ms // 1000).to_str()} seconds"]
				Err(problem) => [Str.inspect(problem)]
			},
		},
		Tea.none(),
	)
	GivenBack(Ok({ db, lines })) => ({ ..model, db: Here(db), told: lines }, Tea.none())
	GivenBack(Err(problem)) => ({ ..model, told: [Str.inspect(problem)] }, Tea.none())
	Hoarded(Ok(dbs)) => ({ ..model, hoard: model.hoard.concat(dbs), told: ["Four more"] }, Tea.none())
	Hoarded(Err(problem)) => ({ ..model, told: [Str.inspect(problem)] }, Tea.none())
	Looked(Ok(FirstLook)) => {
		(started, scene_cmd) = start_scene(model, Visiting)
		b_cmds = beside_cmds(started.beside, SecondLook)
		({ ..started, beside: SecondLook }, Tea.batch([scene_cmd].concat(b_cmds)))
	}
	Looked(Ok(_)) => ({ ..model, beside: Nobody }, Tea.batch(beside_cmds(model.beside, Nobody)))
	Looked(Err(problem)) => ({ ..model, told: [Str.inspect(problem)] }, Tea.none())
}

view : Model -> Tea.View(Msg)
view = |model|
	Ui.vstack(
		{ padding: All(16), align: Fill },
		[
			Ui.button("Visit", { on_press: Ask(Visiting) }),
			Ui.button("Cells", { on_press: Ask(Cells) }),
			Ui.button("Refusals", { on_press: Ask(Refusals) }),
			Ui.button("Limits", { on_press: Ask(Limits) }),
			Ui.button("In a preparation", { on_press: Ask(Preparing) }),
			Ui.button("Endless query", { on_press: Ask(Endless) }),
			Ui.button("Cancel", { on_press: Cancel }),
			Ui.file_button("Open a database", { on_files: |received| OpenDatabase(received) }),
			Ui.button("Copy", { on_press: Ask(Copying) }),
			Ui.button("Visit for this run", { on_press: Ask(Passing) }),
			Ui.button("Streams", { on_press: Ask(Streaming) }),
			Ui.button("Transactions", { on_press: Ask(Transacting) }),
			Ui.button("Fill 1 MiB", { on_press: Ask(Filling(1)) }),
			Ui.button("Fill 16 MiB", { on_press: Ask(Filling(16)) }),
			Ui.button("Write a large note", { on_press: Ask(Writing) }),
			Ui.button("Compute in a transaction", { on_press: Ask(Computing) }),
			Ui.button("Visit beside them", { on_press: SetBeside(Visitor) }),
			Ui.button("Hold a transaction", { on_press: SetBeside(Transaction) }),
			Ui.button("Write beside a writer", { on_press: SetBeside(FirstLook) }),
			Ui.button("Keep a database", { on_press: KeepDb }),
			Ui.drop_zone({ on_drop: |received| DropKeep(received) }, Ui.text("Drop a database here to keep it", {})),
			Ui.button("Ask it", { on_press: AskIt }),
			Ui.button("Ask it without end", { on_press: AskEndlessly }),
			Ui.button("Ask the copy that was sent", { on_press: AskSent }),
			Ui.button("Let it go", { on_press: LetGo }),
			Ui.button("Keep four more", { on_press: KeepFour }),
			Ui.button("Let them all go", { on_press: LetAllGo }),
			Ui.text(Str.join_with(model.told, "\n"), { overflow: Wrap }),
		],
	)

visiting : () -> List(Effect.Ask(List(Str), Worker.Error(Problem)))
visiting = || [visit.ask({}).map_ok(|rows| rows.to_list().map(|row| Str.inspect(row)))]

plan : Scene -> List(Effect.Ask(List(Str), Worker.Error(Problem)))
plan = |scene| match scene {
	Nothing => []
	Visiting => visiting()
	Reading(file) => [read_file.ask(file)]
	Cells => [cells_kept.ask({})]
	Refusals => [refusals.ask({})]
	Limits => [limits.ask({})]
	Endless => [endless.ask({})]
	Copying => [copied.ask({})]
	Passing => [passing.ask({})]
	Streaming => [read_while_written.ask({})]
	Transacting => [transactions.ask({})]
	Filling(mib) => [filled.ask(mib)]
	Writing => [write_large.ask({})]
	# An older job never ends, and a younger one writes.
	Computing => [spin.ask(2), computed.ask({})]
	Preparing => [ask_prepared.ask({ init: Value({}), input: {} })]
}

holder : Beside -> [None, Writer, Sleeper, Caller]
holder = |beside| match beside {
	Nobody => None
	Transaction => Sleeper
	Visitor => Caller
	_ => Writer
}

holding : [None, Writer, Sleeper, Caller] -> List(Effect.Ask(List(Str), Worker.Error(Problem)))
holding = |holds| match holds {
	None => []
	Writer => [hold.ask({})]
	Sleeper => [held.ask({})]
	Caller => visiting()
}
