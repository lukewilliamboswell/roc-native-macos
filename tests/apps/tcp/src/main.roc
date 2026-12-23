app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Tcp
import pf.Ui
import pf.Worker

# tag::grant[]
grants = Grants.use([Grants.workers, Grants.tcp({ endpoints: [Exact("127.0.0.1", 47_017)] })])

# end::grant[]

## Jobs that talk to the server of the checks (tests/tool/tcp_server.zig). The
## first line that they send says what it does.
main : Engine.Program(_)
main =
	Engine.program_store({}, |_boot| store, |_boot| view())
		.with_workers([
			ask.registration(),
			refused.registration(),
			greeting.registration(),
			pieces.registration(),
			held.registration(),
			prepared.registration([ask_prepared.registration()]),
		])

# tag::ask[]
Problem : [Connect(Tcp.ConnectError), Talk(Tcp.IoError)]

## Send a line and read the answer to it. An answer can come in parts, so read
## until its end.
ask : Worker.Task(Str, List(Str), Problem)
ask = Worker.task({
	name: "roc-native-macos.fixture/tcp/ask",
	run!: |question| {
		connection = Tcp.connect!({ host: "127.0.0.1", port: 47_017 }) ? |problem| Connect(problem)
		connection.write!("echo\n${question}\n".to_utf8()) ? |problem| Talk(problem)
		var $answer = []
		while !$answer.contains('\n') {
			$answer = $answer.concat(connection.read!(4096) ? |problem| Talk(problem))
		}
		_ = connection.close!()
		Ok([Str.from_utf8_lossy($answer).trim()])
	},
})

# end::ask[]

## Endpoints that the host turns down before it looks for a server, and one that a
## spec without a network turns down.
refused : Worker.Task({}, List(Str), Problem)
refused = Worker.task({
	name: "roc-native-macos.fixture/tcp/refused",
	run!: |_| {
		asked = [
			Tcp.connect!({ host: "127.0.0.1", port: 47_018 }),
			Tcp.connect!({ host: "localhost", port: 47_017 }),
			Tcp.connect!({ host: "not a host", port: 47_017 }),
			Tcp.connect!({ host: "127.0.0.1", port: 0 }),
			Tcp.connect!({ host: "127.0.0.1", port: 47_017 }),
		]
		Ok(asked.map(|result| Str.inspect(result.map_ok(|_| "Open"))))
	},
})

## The server ends after its greeting, and a job can still write to it.
greeting : Worker.Task({}, List(Str), Problem)
greeting = Worker.task({
	name: "roc-native-macos.fixture/tcp/greeting",
	run!: |_| {
		connection = connected!("greet")?
		first = connection.read!(3).map_ok(Str.from_utf8_lossy)
		rest = connection.read!(4096).map_ok(Str.from_utf8_lossy)
		end = connection.read!(4096)
		large = connection.read!(1_048_577)
		_ = connection.close!()
		closed = connection.write!(['a'])
		Ok([Str.inspect(first), Str.inspect(rest), Str.inspect(end), Str.inspect(large), Str.inspect(closed)])
	},
})

# tag::pieces[]
## Count what a server sends until it ends. It waits for a byte after each piece.
pieces : Worker.Task(U64, List(Str), Problem)
pieces = Worker.task({
	name: "roc-native-macos.fixture/tcp/pieces",
	run!: |size| {
		connection = connected!("pieces ${size.to_str()} 1000")?
		var $count = 0.U64
		for! chunk in connection.chunks() {
			before = $count // 1000
			$count = $count + (chunk ? |problem| Talk(problem)).len()
			if $count // 1000 > before or $count == size {
				connection.write!(['.']) ? |problem| Talk(problem)
			}
		}
		Ok(["${$count.to_str()} bytes"])
	},
})

# end::pieces[]

## The server sends nothing, so only a stop ends the read.
held : Worker.Task({}, List(Str), Problem)
held = Worker.task({
	name: "roc-native-macos.fixture/tcp/held",
	run!: |_| {
		connection = Tcp.connect!({ host: "127.0.0.1", port: 47_017, io_timeout: Unlimited }) ? |problem| Connect(problem)
		connection.write!("hold\n".to_utf8()) ? |problem| Talk(problem)
		Ok([Str.inspect(connection.read!(1))])
	},
})

connected! : Str => Try(Tcp.Connection, Problem)
connected! = |line| {
	connection = Tcp.connect!({ host: "127.0.0.1", port: 47_017 }) ? |problem| Connect(problem)
	connection.write!("${line}\n".to_utf8()) ? |problem| Talk(problem)
	Ok(connection)
}

## A preparation keeps its state for later jobs, so it opens no connection.
prepared : Worker.Preparation({}, Str, Problem)
prepared = Worker.preparation({
	name: "roc-native-macos.fixture/tcp/prepared",
	prepare!: |_| Ok(Str.inspect(Tcp.connect!({ host: "127.0.0.1", port: 47_017 }).map_ok(|_| "Open"))),
})

ask_prepared = prepared.task({ name: "roc-native-macos.fixture/tcp/prepared/ask", run!: |opened, _| Ok([opened]) })

# ------------------------------------------------------------------ the page

Scene : [Nothing, Asking, Refused, Greeting, Pieces, Held, Preparing]

store = Engine.store(
	Connections,
	{
		scene: Engine.cell(Nothing),
		told: Engine.cell([]),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	scene : Engine.Cell(_, Scene),
	told : Engine.Cell(_, List(Str)),
}
cells = store.cells()

view : () -> Engine.Elem(Engine.StoreRoot(_))
view = || Ui.vstack(
	{ padding: All(16), align: Fill },
	[
		Ui.button("Ask", { on_press: ask_for(Asking) }),
		Ui.button("Refused", { on_press: ask_for(Refused) }),
		Ui.button("Greeting", { on_press: ask_for(Greeting) }),
		Ui.button("Pieces", { on_press: ask_for(Pieces) }),
		Ui.button("Hold", { on_press: ask_for(Held) }),
		Ui.button("In a preparation", { on_press: ask_for(Preparing) }),
		Ui.button("Cancel", { on_press: ask_for(Nothing) }),
		Ui.text(cells.told.signal().map(|lines| Str.join_with(lines, "\n")), {}),
		Engine.watch_latest(cells.scene.signal(), plan, Engine.react(received)),
	],
)

ask_for = |scene| Engine.handle(|_| [cells.scene.set(scene), cells.told.set([])])

plan : Scene -> List(Engine.Ask(List(Str), Worker.Error(Problem)))
plan = |scene| match scene {
	Nothing => []
	Asking => [ask.ask("How are you?")]
	Refused => [refused.ask({})]
	Greeting => [greeting.ask({})]
	Pieces => [pieces.ask(100_500)]
	Held => [held.ask({})]
	Preparing => [ask_prepared.ask({ init: Value({}), input: {} })]
}

received : Scene, Try(List(Str), Worker.Error(Problem)) -> List(Engine.Write(_))
received = |_, result| [
	cells.told.set(
		match result {
			Ok(lines) => lines
			Err(problem) => [Str.inspect(problem)]
		},
	),
]
