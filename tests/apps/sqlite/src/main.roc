app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Sqlite
import pf.System
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.workers, Grants.sqlite])

## Databases in worker jobs: the app's own, one in memory and a file that a
## person opened.
main : Engine.Program(_)
main =
	Engine.program_store({}, |_boot| store, |_boot| view())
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
read_file : Worker.Task(Engine.File, List(Str), Problem)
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

# ------------------------------------------------------------------ the page

Scene : [Nothing, Visiting, Reading(Engine.File), Cells, Refusals, Limits, Endless, Preparing]

## A job that writes beside one that keeps the database busy. The first look
## finds the busy one, the second answers while the other waits, and then the
## busy one is stopped.
Beside : [Nobody, FirstLook, SecondLook]

store = Engine.store(
	Databases,
	{
		scene: Engine.cell(Nothing),
		asked: Engine.cell(0.U64),
		told: Engine.cell([]),
		beside: Engine.cell(Nobody),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	scene : Engine.Cell(_, Scene),
	asked : Engine.Cell(_, U64),
	told : Engine.Cell(_, List(Str)),
	beside : Engine.Cell(_, Beside),
}
cells = store.cells()

view : () -> Engine.Elem(Engine.StoreRoot(_))
view = ||
	Ui.vstack(
		{ padding: All(16), align: Fill },
		[
			Ui.button("Visit", { on_press: ask_for(Visiting) }),
			Ui.button("Cells", { on_press: ask_for(Cells) }),
			Ui.button("Refusals", { on_press: ask_for(Refusals) }),
			Ui.button("Limits", { on_press: ask_for(Limits) }),
			Ui.button("In a preparation", { on_press: ask_for(Preparing) }),
			Ui.button("Endless query", { on_press: ask_for(Endless) }),
			Ui.button("Cancel", { on_press: ask_for(Nothing) }),
			Ui.file_button(
				"Open a database",
				{
					on_files: Engine.handle(
						|{ files, .. }| match files.first() {
							Ok(file) => asking(Reading(file))
							Err(_) => []
						},
					),
				},
			),
			Ui.button("Write beside a writer", { on_press: Engine.handle(|_| [cells.beside.set(FirstLook)]) }),
			Ui.text(cells.told.signal().map(|lines| Str.join_with(lines, "\n")), { overflow: Wrap }),
			Engine.watch_latest(cells.scene.signal().map2(cells.asked.signal(), |scene, asked| { scene, asked }), |{ scene, .. }| plan(scene), Engine.react(answered)),
			Engine.watch_latest(cells.beside.signal().map(|beside| beside != Nobody), |holds| if (holds) [hold.ask({})] else [], Engine.react(answered)),
			Engine.watch_latest(cells.beside.signal(), |beside| if (beside == Nobody) [] else [look.ask({}).map_ok(|_| beside)], Engine.react(looked)),
		],
	)

ask_for = |scene| Engine.handle(|_| asking(scene))

asking = |scene| [cells.scene.set(scene), cells.asked.update(|n| n + 1), cells.told.set([])]

plan : Scene -> List(Engine.Ask(List(Str), Worker.Error(Problem)))
plan = |scene| match scene {
	Nothing => []
	Visiting => [visit.ask({}).map_ok(|rows| rows.to_list().map(|row| Str.inspect(row)))]
	Reading(file) => [read_file.ask(file)]
	Cells => [cells_kept.ask({})]
	Refusals => [refusals.ask({})]
	Limits => [limits.ask({})]
	Endless => [endless.ask({})]
	Preparing => [ask_prepared.ask({ init: {}, input: {} })]
}

answered : _, Try(List(Str), Worker.Error(Problem)) -> List(Engine.Write(_))
answered = |_, result| [
	cells.told.set(
		match result {
			Ok(lines) => lines
			Err(problem) => [Str.inspect(problem)]
		},
	),
]

looked : _, Try(Beside, Worker.Error(Problem)) -> List(Engine.Write(_))
looked = |_, result| match result {
	Ok(FirstLook) => asking(Visiting).append(cells.beside.set(SecondLook))
	Ok(_) => [cells.beside.set(Nobody)]
	Err(problem) => [cells.told.set([Str.inspect(problem)])]
}
