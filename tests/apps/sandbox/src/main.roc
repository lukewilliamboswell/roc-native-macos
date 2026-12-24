app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem, File]
import pf.Files
import pf.Grants
import pf.Sqlite
import pf.Tcp
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.workers, Grants.files, Grants.sqlite, Grants.tcp({ endpoints: [Exact("127.0.0.1", 47_017)] })])

## What the platform does with files and databases, for a run in the App
## Sandbox. Each action adds what happened to one report. The same app runs
## outside the sandbox, where every line must be the same.
main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store, |_boot| view()).with_workers([own.registration(), server.registration(), given.registration(), read_back.registration()])

store = Engine.store(
	Report,
	{
		looks: Engine.cell(0.U64),
		calls: Engine.cell(0.U64),
		lines: Engine.cell([]),
		held: Engine.cell({ files: [], looks: 0.U64 }),
		save: Engine.cell(NotAsked),
		saved: Engine.cell([]),
		remembering: Engine.cell([]),
		reopens: Engine.cell(0.U64),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	looks : Engine.Cell(_, U64),
	calls : Engine.Cell(_, U64),
	lines : Engine.Cell(_, List(Str)),
	held : Engine.Cell(_, { files : List(File), looks : U64 }),
	save : Engine.Cell(_, [NotAsked, Save(File, U64)]),
	saved : Engine.Cell(_, List(File)),
	remembering : Engine.Cell(_, List(File)),
	reopens : Engine.Cell(_, U64),
}
cells = store.cells()

## The app's own places, which are in its container inside the sandbox.
own : Worker.Task({}, List(Str), Worker.Never)
own = Worker.task({
	name: "roc-native-macos.fixture/sandbox/own",
	run!: |_| Ok([
		"Own database: ${own_database!()}",
		"Large sort: ${large_sort!()}",
		"Built and stored: ${built_and_stored!()}",
	]),
})

## The server of the checks (tests/tool/tcp_server.zig), on this Mac. HTTP needs
## the same entitlement.
server : Worker.Task({}, List(Str), Worker.Never)
server = Worker.task({
	name: "roc-native-macos.fixture/sandbox/server",
	run!: |_| Ok(["Local server: ${greeted!()}"]),
})

greeted! : () => Str
greeted! = ||
	match Tcp.connect!({ host: "127.0.0.1", port: 47_017 }) {
		Err(problem) => Str.inspect(problem)
		Ok(connection) => match connection.write!("greet\n".to_utf8()) {
			Err(problem) => Str.inspect(problem)
			Ok(_) => match connection.read!(4096) {
				Ok(bytes) => Str.from_utf8_lossy(bytes).trim()
				Err(problem) => Str.inspect(problem)
			}
		}
	}

own_database! : () => Str
own_database! = || {
	db = match Sqlite.open_app_db!({ name: "own" }) {
		Ok(found) => found
		Err(problem) => return Str.inspect(problem)
	}
	made = db.execute!({ sql: "CREATE TABLE IF NOT EXISTS notes (note TEXT NOT NULL)" }).map_ok(|_| {})
	added = db.execute!({ sql: "INSERT INTO notes VALUES (?1)", params: [Text("A note")] }).map_ok(|_| {})
	if (made.is_ok() and added.is_ok()) "written" else Str.inspect((made, added))
}

## More than SQLite keeps in memory, so it needs a temporary file.
large_sort! : () => Str
large_sort! = ||
	match Sqlite.open_app_db!({ name: "own" }) {
		Err(problem) => Str.inspect(problem)
		Ok(db) => {
			match db.query!({ sql: "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 40000) SELECT count(DISTINCT printf('%0200d', i)) FROM n" }) {
				Ok(found) => Str.inspect(found.rows)
				Err(problem) => Str.inspect(problem)
			}
		}
	}

built_and_stored! : () => Str
built_and_stored! = || {
	out = Files.build!({ name: "built.txt" })
	match out.append!("built in a job\n".to_utf8()) {
		Ok(_) => {}
		Err(problem) => return Str.inspect(problem)
	}
	match Files.store!("built", out.finish!()) {
		Ok({}) => {}
		Err(problem) => return Str.inspect(problem)
	}
	match Files.stored!("built") {
		Ok(file) => contents!(file)
		Err(problem) => Str.inspect(problem)
	}
}

## What an app does with a file that a person gives it.
given : Worker.Task(List(File), List(Str), Worker.Never)
given = Worker.task({
	name: "roc-native-macos.fixture/sandbox/given",
	run!: |files| {
		var $lines = []
		for file in files {
			$lines = $lines.append("${file.name()} read: ${contents!(file)}").append("${file.name()} stored: ${stored!(file)}")
			if file.name().ends_with(".db") {
				$lines = $lines.append("${file.name()} as a database: ${database!(file)}")
			}
		}
		Ok($lines)
	},
})

stored! : File => Str
stored! = |file|
	match Files.store!("given", file) {
		Err(problem) => Str.inspect(problem)
		Ok({}) => match Files.stored!("given") {
			Ok(copy) => "${copy.size().to_str()} bytes"
			Err(problem) => Str.inspect(problem)
		}
	}

database! : File => Str
database! = |file|
	match Sqlite.open_readonly_file!(file) {
		Err(problem) => Str.inspect(problem)
		Ok(db) => match db.query!({ sql: "SELECT * FROM notes" }) {
			Ok(found) => Str.inspect(found.rows)
			Err(problem) => Str.inspect(problem)
		}
	}

read_back : Worker.Task(File, Str, Worker.Never)
read_back = Worker.task({
	name: "roc-native-macos.fixture/sandbox/read-back",
	run!: |file| Ok("Saved ${file.name()}: ${contents!(file)}"),
})

## A short text as it is, and of anything else the size.
contents! : File => Str
contents! = |file|
	match file.contents!({}) {
		Err(problem) => Str.inspect(problem)
		Ok(bytes) => match Str.from_utf8(bytes) {
			Ok(text) if text.count_utf8_bytes() < 80 => text.trim()
			_ => "${bytes.len().to_str()} bytes"
		}
	}

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	add = |result| match result {
		Ok(more) => [cells.lines.update(|lines| lines.concat(more))]
		Err(_) => [cells.lines.update(|lines| lines.append("The job was lost"))]
	}
	take = |{ files, refused, .. }| [
		cells.held.set({ files, looks: 1 }),
		cells.lines.update(|lines| lines.append("Given ${files.len().to_str()}, refused ${refused.to_str()}")),
	]
	Ui.vstack(
		{ spacing: 10, align: Fill, width: AtLeast(640) },
		[
			Ui.text("Press each button from the top. Look Again uses the files that were given last.", {}),
			Ui.button("Look at Own Places", { on_press: Engine.handle(|_| [cells.looks.update(|looks| looks + 1)]) }),
			Ui.button("Ask Local Server", { on_press: Engine.handle(|_| [cells.calls.update(|calls| calls + 1)]) }),
			Ui.file_button("Choose Files…", { selection: MultipleFiles, on_files: Engine.handle(take) }),
			Ui.drop_zone({ on_drop: Engine.handle(take) }, Ui.text("Drop files here", {})),
			Ui.button("Look Again", { on_press: Engine.handle(|_| [cells.held.update(|held| { ..held, looks: held.looks + 1 })]) }),
			Ui.button(
				"Save First File…",
				{
					on_press: Engine.handle_by(
						cells.held.signal(),
						|{ files, .. }, _| match files.first() {
							Ok(file) => [
								cells.save.update(
									|before| Save(
										file,
										match before {
											Save(_, count) => count + 1
											NotAsked => 1
										},
									),
								),
							]
							Err(_) => []
						},
					),
				},
			),
			Ui.button("Remember First File", { on_press: Engine.handle_by(cells.held.signal(), |{ files, .. }, _| [cells.remembering.set(files.take_first(1))]) }),
			Ui.button("Open Remembered File", { on_press: Engine.handle(|_| [cells.reopens.update(|count| count + 1)]) }),
			Ui.text(cells.lines.signal().map(|lines| Str.join_with(lines, "\n")), {}),
			Engine.watch_changes(cells.looks.signal(), |looks| if (looks == 0) [] else [own.ask({})], Engine.react(|_, result| add(result))),
			Engine.watch_changes(cells.calls.signal(), |calls| if (calls == 0) [] else [server.ask({})], Engine.react(|_, result| add(result))),
			Engine.watch_changes(cells.held.signal(), |{ files, .. }| if (files.is_empty()) [] else [given.ask(files)], Engine.react(|_, result| add(result))),
			Engine.watch_changes(
				cells.save.signal(),
				|save| match save {
					Save(file, _) => [Files.save_file(file, { suggested_name: "Saved ${file.name()}" })]
					NotAsked => []
				},
				Engine.react(
					|_, result| match result {
						Ok(Saved(file)) => [cells.saved.set([file])]
						Ok(Canceled) => [cells.lines.update(|lines| lines.append("Not saved"))]
						Err(problem) => [cells.lines.update(|lines| lines.append("Not saved: ${Str.inspect(problem)}"))]
					},
				),
			),
			Engine.watch_changes(
				cells.remembering.signal(),
				|files| files.map(|file| Files.remember("first", file)),
				Engine.react(|_, result| [cells.lines.update(|lines| lines.append("Remembered: ${Str.inspect(result)}"))]),
			),
			Engine.watch_changes(
				cells.reopens.signal(),
				|count| if (count == 0) [] else [Files.remembered("first")],
				Engine.react(
					|_, result| match result {
						Ok(file) => [cells.held.update(|held| { files: [file], looks: held.looks + 1 })]
						Err(problem) => [cells.lines.update(|lines| lines.append("Not opened again: ${Str.inspect(problem)}"))]
					},
				),
			),
			Engine.watch_changes(cells.saved.signal(), |files| files.map(|file| read_back.ask(file)), Engine.react(|_, result| add(result.map_ok(|line| [line])))),
		],
	)
}
