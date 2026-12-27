app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Cmd
import pf.Engine
import pf.Grants
import pf.System
import pf.Ui
import pf.Worker

# tag::grant[]
grants = Grants.use([Grants.workers, Grants.files, Grants.cmd({ programs: ["/bin/cat", "/bin/echo", "/bin/sh", "/bin/sleep"] })])

# end::grant[]

## Jobs that run programs which every Mac has.
main : Engine.Program(_)
main =
	Engine.program_store({}, |_boot| store, |_boot| view())
		.with_workers([
			say.registration(),
			show.registration(),
			ends.registration(),
			listing.registration(),
			talking.registration(),
			killed.registration(),
			refused.registration(),
			held.registration(),
			endless.registration(),
			said_first.registration(),
			prepared.registration([ask_prepared.registration()]),
		])

# tag::say[]
## The program gets the text as it is, because no shell reads it.
say : Worker.Task(Str, List(Str), Problem)
say = Worker.task({
	name: "roc-native-macos.fixture/cmd/say",
	run!: |text| {
		done = Cmd.new("/bin/echo").args([text]).output!() ? |problem| Start(problem)
		Ok([Str.from_utf8_lossy(done.stdout).trim()])
	},
})

# end::say[]

## A file that a person dropped, by its path.
show : Worker.Task(Engine.File, List(Str), Problem)
show = Worker.task({
	name: "roc-native-macos.fixture/cmd/show",
	run!: |file| {
		done = Cmd.new("/bin/cat").args(["--"]).arg_file(file).output!() ? |problem| Start(problem)
		Ok([Str.inspect(done.exit), Str.from_utf8_lossy(done.stdout).trim()])
	},
})

## A status and a signal are both answers, and each setting reaches the program.
ends : Worker.Task({}, List(Str), Problem)
ends = Worker.task({
	name: "roc-native-macos.fixture/cmd/ends",
	run!: |_| {
		script = |text| Cmd.new("/bin/sh").args(["-c", text])
		failed = script("echo out; echo err >&2; exit 3").output!() ? |problem| Start(problem)
		merged = script("echo out; echo err >&2").stderr(MergeStdout).output!() ? |problem| Start(problem)
		signalled = script("kill -KILL $$").output!() ? |problem| Start(problem)
		set = script("echo \"$NAME\"; pwd").env({ name: "NAME", value: "a b" }).cwd("/usr").output!() ? |problem| Start(problem)
		Ok([failed, merged, signalled, set].map(|{ exit, stdout, stderr }| "${Str.inspect(exit)} ${Str.inspect(Str.from_utf8_lossy(stdout))} ${Str.inspect(Str.from_utf8_lossy(stderr))}"))
	},
})

## Take each line as the program writes it, and then ask how it ended.
listing : Worker.Task(Str, List(Str), Problem)
listing = Worker.task({
	name: "roc-native-macos.fixture/cmd/listing",
	run!: |script| {
		program = Cmd.new("/bin/sh").args(["-c", script]).spawn!() ? |problem| Start(problem)
		var $lines = []
		for! line in program.stdout_lines() {
			$lines = $lines.append(line ? |problem| Line(problem))
		}
		exit = program.wait!() ? |problem| Talk(problem)
		Ok($lines.append(Str.inspect(exit)))
	},
})

# tag::talk[]
## Write a line, take the answer, and in the end close the input. `cat` ends then.
talking : Worker.Task(List(Str), List(Str), Problem)
talking = Worker.task({
	name: "roc-native-macos.fixture/cmd/talking",
	run!: |questions| {
		program = Cmd.new("/bin/cat").spawn!() ? |problem| Start(problem)
		var $answers = []
		for question in questions {
			program.write!("${question}\n".to_utf8()) ? |problem| Write(problem)
			for! line in program.stdout_lines() {
				$answers = $answers.append(line ? |problem| Line(problem))
				break
			}
		}
		_ = program.close_input!()
		exit = program.wait!() ? |problem| Talk(problem)
		Ok($answers.append(Str.inspect(exit)))
	},
})

# end::talk[]

## What it wrote before the kill can still be read.
killed : Worker.Task({}, List(Str), Problem)
killed = Worker.task({
	name: "roc-native-macos.fixture/cmd/killed",
	run!: |_| {
		program = Cmd.new("/bin/sh").args(["-c", "echo err >&2; echo out; sleep 600"]).stderr(Pipe).spawn!() ? |problem| Start(problem)
		var $errors = []
		for! chunk in program.stderr() {
			$errors = $errors.concat(chunk ? |problem| Talk(problem))
			if $errors.contains('\n') {
				break
			}
		}
		for! line in program.stdout_lines() {
			_ = line ? |problem| Line(problem)
			break
		}
		_ = program.kill!()
		exit = program.wait!() ? |problem| Talk(problem)
		closed = program.write!(['a'])
		Ok([Str.from_utf8_lossy($errors).trim(), Str.inspect(exit), Str.inspect(closed)])
	},
})

## Commands that the host turns down before it starts anything, and one that a spec
## without programs turns down.
refused : Worker.Task({}, List(Str), Problem)
refused = Worker.task({
	name: "roc-native-macos.fixture/cmd/refused",
	run!: |_| {
		asked = [
			Cmd.new("/bin/ls").output!(),
			Cmd.new("echo").output!(),
			Cmd.new("/bin/../bin/echo").output!(),
			Cmd.new("/bin/echo").args(["a", "b\u(0)c"]).output!(),
			Cmd.new("/bin/echo").cwd("bin").output!(),
			Cmd.new("/bin/echo").env({ name: "DYLD_INSERT_LIBRARIES", value: "/a" }).output!(),
			Cmd.new("/bin/echo").output!(),
		]
		Ok(asked.map(|result| Str.inspect(result.map_ok(|_| "Ran"))))
	},
})

## It runs until the job is stopped.
held : Worker.Task({}, List(Str), Problem)
held = Worker.task({
	name: "roc-native-macos.fixture/cmd/held",
	run!: |_| {
		done = Cmd.new("/bin/sleep").args(["600"]).output!() ? |problem| Start(problem)
		Ok([Str.inspect(done.exit)])
	},
})

## It computes until it is stopped.
endless : Worker.Task({}, List(Str), Problem)
endless = Worker.task({
	name: "roc-native-macos.fixture/cmd/endless",
	run!: |_| Ok(never_ends(2)),
})

## It runs a program, waits, which a spec can see, and computes until it is stopped.
said_first : Worker.Task({}, List(Str), Problem)
said_first = Worker.task({
	name: "roc-native-macos.fixture/cmd/said-first",
	run!: |_| {
		done = Cmd.new("/bin/echo").args(["first"]).output!() ? |problem| Start(problem)
		_ = System.sleep!(10)
		Ok(never_ends(done.stdout.len()))
	},
})

never_ends : U64 -> List(Str)
never_ends = |start| {
	var $n = start + 2
	while $n != 1 {
		$n = if ($n > 1_000) 2 else $n + 1
	}
	[]
}

## A preparation starts no program.
prepared : Worker.Preparation({}, Str, Problem)
prepared = Worker.preparation({
	name: "roc-native-macos.fixture/cmd/prepared",
	prepare!: |_| Ok(Str.inspect(Cmd.new("/bin/echo").output!().map_ok(|_| "Ran"))),
})

ask_prepared = prepared.task({ name: "roc-native-macos.fixture/cmd/prepared/ask", run!: |ran, _| Ok([ran]) })

# ------------------------------------------------------------------ the page

Problem : [Start(Cmd.RunError), Talk(Cmd.IoError), Write(Cmd.WriteError), Line(Cmd.LineError)]

Scene : [Nothing, Saying, Showing(Engine.File), Ending, Listing(Str), Talking, Killing, Refused, Held, Computing, Preparing]

store = Engine.store(
	Programs,
	{
		scene: Engine.cell(Nothing),
		beside: Engine.cell(Bool.False),
		told: Engine.cell([]),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	scene : Engine.Cell(_, Scene),
	beside : Engine.Cell(_, Bool),
	told : Engine.Cell(_, List(Str)),
}
cells = store.cells()

view : () -> Engine.Elem(Engine.StoreRoot(_))
view = || Ui.vstack(
	{ padding: All(16), align: Fill },
	[
		Ui.button("Say", { on_press: ask_for(Saying) }),
		Ui.file_button(
			"Show",
			{
				on_files: Engine.handle(
					|{ files, .. }| match files {
						[file, ..] => [cells.scene.set(Showing(file)), cells.told.set([])]
						[] => []
					},
				),
			},
		),
		Ui.button("Ends", { on_press: ask_for(Ending) }),
		Ui.button("Lines", { on_press: ask_for(Listing("printf 'one\\n\\nlast'")) }),
		Ui.button("Not text", { on_press: ask_for(Listing("printf 'one\\n\\377\\n'")) }),
		Ui.button("Talk", { on_press: ask_for(Talking) }),
		Ui.button("Kill", { on_press: ask_for(Killing) }),
		Ui.button("Refused", { on_press: ask_for(Refused) }),
		Ui.button("Hold", { on_press: ask_for(Held) }),
		Ui.button("Say first, behind an endless job", { on_press: ask_for(Computing) }),
		Ui.button("Say beside them", { on_press: Engine.handle(|_| [cells.beside.set(Bool.True)]) }),
		Ui.button("In a preparation", { on_press: ask_for(Preparing) }),
		Ui.button("Cancel", { on_press: ask_for(Nothing) }),
		Ui.text(cells.told.signal().map(|lines| Str.join_with(lines, "\n")), {}),
		Engine.watch_latest(cells.scene.signal(), plan, Engine.react(received)),
		Engine.watch_latest(cells.beside.signal(), |beside| if (beside) [say.ask("In between")] else [], Engine.react(received)),
	],
)

ask_for = |scene| Engine.handle(|_| [cells.scene.set(scene), cells.told.set([])])

plan : Scene -> List(Engine.Ask(List(Str), Worker.Error(Problem)))
plan = |scene| match scene {
	Nothing => []
	Saying => [say.ask("$HOME; \"it's\" *")]
	Showing(file) => [show.ask(file)]
	Ending => [ends.ask({})]
	Listing(script) => [listing.ask(script)]
	Talking => [talking.ask(["a", "b"])]
	Killing => [killed.ask({})]
	Refused => [refused.ask({})]
	Held => [held.ask({})]
	Computing => [endless.ask({}), said_first.ask({})]
	Preparing => [ask_prepared.ask({ init: Value({}), input: {} })]
}

received : _, Try(List(Str), Worker.Error(Problem)) -> List(Engine.Write(_))
received = |_, result| [
	cells.told.set(
		match result {
			Ok(lines) => lines
			Err(problem) => [Str.inspect(problem)]
		},
	),
]
