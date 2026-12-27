app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Tcp
import pf.Ui
import pf.Worker
import "../tests/fixtures/root.pem" as root : List(U8)

# tag::grant[]
grants = Grants.use([Grants.workers, Grants.tcp({ endpoints: [Exact("127.0.0.1", 47_017), Exact("localhost", 47_033), Exact("127.0.0.1", 47_033)] })])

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
			answers.registration(),
			counted.registration(),
			cut.registration(),
			held.registration(),
			encrypted.registration(),
			distrusted.registration(),
			prepared.registration([ask_prepared.registration()]),
		])

# tag::ask[]
Problem : [Connect(Tcp.ConnectError), ConnectTls(Tcp.ConnectTlsError), Talk(Tcp.IoError), Line(Tcp.LineError)]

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

# tag::lines[]
## Ask one question after another, each once the answer to the one before is there.
answers : Worker.Task(List(Str), List(Str), Problem)
answers = Worker.task({
	name: "roc-native-macos.fixture/tcp/answers",
	run!: |questions| {
		connection = Tcp.connect!({ host: "127.0.0.1", port: 47_017 }) ? |problem| Connect(problem)
		connection.write!("echo\n".to_utf8()) ? |problem| Talk(problem)
		var $answers = []
		for question in questions {
			connection.write!("${question}\r\n".to_utf8()) ? |problem| Talk(problem)
			for! line in connection.lines() {
				$answers = $answers.append(line ? |problem| Line(problem))
				break
			}
		}
		Ok($answers)
	},
})

# end::lines[]

## Count the lines and their bytes. A line can come in many parts.
counted : Worker.Task(Str, List(Str), Problem)
counted = Worker.task({
	name: "roc-native-macos.fixture/tcp/counted",
	run!: |asked| {
		connection = connected!(asked)?
		var $lines = 0.U64
		var $bytes = 0.U64
		for! line in connection.lines() {
			$bytes = $bytes + (line ? |problem| Line(problem)).count_utf8_bytes()
			$lines = $lines + 1
		}
		Ok(["${$lines.to_str()} lines of ${$bytes.to_str()} bytes"])
	},
})

## The server sends a little and resets. What it sent comes before the failure.
cut : Worker.Task({}, List(Str), Problem)
cut = Worker.task({
	name: "roc-native-macos.fixture/tcp/cut",
	run!: |_| {
		connection = connected!("reset 1000")?
		var $bytes = 0.U64
		var $end = "no failure"
		for! chunk in connection.chunks() {
			match chunk {
				Ok(bytes) => {
					$bytes = $bytes + bytes.len()
				}
				Err(problem) => {
					$end = Str.inspect(problem)
				}
			}
		}
		Ok(["${$bytes.to_str()} bytes, then ${$end}"])
	},
})

# tag::tls[]
## Talk to a server whose certificate comes from a company's own authority.
encrypted : Worker.Task(List(Str), List(Str), Problem)
encrypted = Worker.task({
	name: "roc-native-macos.fixture/tcp/encrypted",
	run!: |questions| {
		connection = Tcp.connect_tls!({ host: "localhost", port: 47_033, roots: SystemAnd(root) }) ? |problem| ConnectTls(problem)
		var $answers = []
		for question in questions {
			connection.write!("${question}\r\n".to_utf8()) ? |problem| Talk(problem)
			for! line in connection.lines() {
				$answers = $answers.append(line ? |problem| Line(problem))
				break
			}
		}
		Ok($answers)
	},
})

# end::tls[]

## Servers that TLS turns down: one that nobody vouches for, one with another name,
## and one after a mistake in the app's own authorities.
distrusted : Worker.Task({}, List(Str), Problem)
distrusted = Worker.task({
	name: "roc-native-macos.fixture/tcp/distrusted",
	run!: |_| {
		asked = [
			Tcp.connect_tls!({ host: "localhost", port: 47_033 }),
			Tcp.connect_tls!({ host: "127.0.0.1", port: 47_033, roots: SystemAnd(root) }),
			Tcp.connect_tls!({ host: "localhost", port: 47_033, roots: SystemAnd("no certificate".to_utf8()) }),
		]
		Ok(asked.map(|answer| Str.inspect(answer.map_ok(|_| "Open"))))
	},
})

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

Scene : [Nothing, Asking, Refused, Greeting, Pieces, Lines, Counted(Str), Cut, Held, Encrypted, Distrusted, Preparing]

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
		Ui.button("Lines", { on_press: ask_for(Lines) }),
		Ui.button("Many lines", { on_press: ask_for(Counted("lines 1000 40 700")) }),
		Ui.button("A long line", { on_press: ask_for(Counted("lines 1 1048576 1000")) }),
		Ui.button("A line without its end", { on_press: ask_for(Counted("unended 2 4 100")) }),
		Ui.button("Cut", { on_press: ask_for(Cut) }),
		Ui.button("Over TLS", { on_press: ask_for(Encrypted) }),
		Ui.button("Not trusted", { on_press: ask_for(Distrusted) }),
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
	Lines => [answers.ask(["one", "", "three"])]
	Counted(asked) => [counted.ask(asked)]
	Cut => [cut.ask({})]
	Held => [held.ask({})]
	Encrypted => [encrypted.ask(["one", "", "three"])]
	Distrusted => [distrusted.ask({})]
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
