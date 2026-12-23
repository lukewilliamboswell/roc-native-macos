app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Cmd
import pf.Engine
import pf.Grants
import pf.Ui
import pf.Worker

# tag::grant[]
grants = Grants.use([Grants.workers, Grants.cmd({ programs: ["/bin/cat", "/bin/echo", "/bin/sh", "/bin/sleep"] })])

# end::grant[]

## Jobs that run programs which every Mac has.
main : Engine.Program(_)
main =
	Engine.program_store({}, |_boot| store, |_boot| view())
		.with_workers([
			say.registration(),
			show.registration(),
			ends.registration(),
			refused.registration(),
			held.registration(),
			prepared.registration([ask_prepared.registration()]),
		])

# tag::say[]
## The program gets the text as it is, because no shell reads it.
say : Worker.Task(Str, List(Str), Cmd.RunError)
say = Worker.task({
	name: "roc-native-macos.fixture/cmd/say",
	run!: |text| {
		done = Cmd.new("/bin/echo").args([text]).output!()?
		Ok([Str.from_utf8_lossy(done.stdout).trim()])
	},
})

# end::say[]

## A file that a person dropped, by its path.
show : Worker.Task(Engine.File, List(Str), Cmd.RunError)
show = Worker.task({
	name: "roc-native-macos.fixture/cmd/show",
	run!: |file| {
		done = Cmd.new("/bin/cat").args(["--"]).arg_file(file).output!()?
		Ok([Str.inspect(done.exit), Str.from_utf8_lossy(done.stdout).trim()])
	},
})

## A status and a signal are both answers, and each setting reaches the program.
ends : Worker.Task({}, List(Str), Cmd.RunError)
ends = Worker.task({
	name: "roc-native-macos.fixture/cmd/ends",
	run!: |_| {
		script = |text| Cmd.new("/bin/sh").args(["-c", text])
		failed = script("echo out; echo err >&2; exit 3").output!()?
		merged = script("echo out; echo err >&2").stderr(MergeStdout).output!()?
		killed = script("kill -KILL $$").output!()?
		set = script("echo \"$NAME\"; pwd").env({ name: "NAME", value: "a b" }).cwd("/usr").output!()?
		Ok([failed, merged, killed, set].map(|{ exit, stdout, stderr }| "${Str.inspect(exit)} ${Str.inspect(Str.from_utf8_lossy(stdout))} ${Str.inspect(Str.from_utf8_lossy(stderr))}"))
	},
})

## Commands that the host turns down before it starts anything, and one that a spec
## without programs turns down.
refused : Worker.Task({}, List(Str), Cmd.RunError)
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
held : Worker.Task({}, List(Str), Cmd.RunError)
held = Worker.task({
	name: "roc-native-macos.fixture/cmd/held",
	run!: |_| {
		done = Cmd.new("/bin/sleep").args(["600"]).output!()?
		Ok([Str.inspect(done.exit)])
	},
})

## A preparation starts no program.
prepared : Worker.Preparation({}, Str, Cmd.RunError)
prepared = Worker.preparation({
	name: "roc-native-macos.fixture/cmd/prepared",
	prepare!: |_| Ok(Str.inspect(Cmd.new("/bin/echo").output!().map_ok(|_| "Ran"))),
})

ask_prepared = prepared.task({ name: "roc-native-macos.fixture/cmd/prepared/ask", run!: |ran, _| Ok([ran]) })

# ------------------------------------------------------------------ the page

Scene : [Nothing, Saying, Showing(Engine.File), Ending, Refused, Held, Preparing]

store = Engine.store(
	Programs,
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
		Ui.button("Refused", { on_press: ask_for(Refused) }),
		Ui.button("Hold", { on_press: ask_for(Held) }),
		Ui.button("In a preparation", { on_press: ask_for(Preparing) }),
		Ui.button("Cancel", { on_press: ask_for(Nothing) }),
		Ui.text(cells.told.signal().map(|lines| Str.join_with(lines, "\n")), {}),
		Engine.watch_latest(cells.scene.signal(), plan, Engine.react(received)),
	],
)

ask_for = |scene| Engine.handle(|_| [cells.scene.set(scene), cells.told.set([])])

plan : Scene -> List(Engine.Ask(List(Str), Worker.Error(Cmd.RunError)))
plan = |scene| match scene {
	Nothing => []
	Saying => [say.ask("$HOME; \"it's\" *")]
	Showing(file) => [show.ask(file)]
	Ending => [ends.ask({})]
	Refused => [refused.ask({})]
	Held => [held.ask({})]
	Preparing => [ask_prepared.ask({ init: Value({}), input: {} })]
}

received : Scene, Try(List(Str), Worker.Error(Cmd.RunError)) -> List(Engine.Write(_))
received = |_, result| [
	cells.told.set(
		match result {
			Ok(lines) => lines
			Err(problem) => [Str.inspect(problem)]
		},
	),
]
