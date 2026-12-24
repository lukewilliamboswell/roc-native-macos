app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Clipboard
import pf.Engine exposing [Elem, File]
import pf.Files
import pf.Grants
import pf.Print
import pf.Ui
import pf.Worker
import pf.Workspace

## A job builds a file here, but the app may not ask where to save it, copy, print, or open anything.
grants = Grants.use([Grants.workers])

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([build.registration()])

expect Grants.check(grants) == Ok({})

store = Engine.store(Probe, { wanted: Engine.cell(0.U64), copying: Engine.cell(0.U64), printing: Engine.cell(0.U64), opening: Engine.cell(0.U64), answer: Engine.cell("Nothing asked"), built: Engine.cell(NoFile) }.Engine.Cells)

# TODO(open-top-level)
cells : {
	wanted : Engine.Cell(_, U64),
	copying : Engine.Cell(_, U64),
	printing : Engine.Cell(_, U64),
	opening : Engine.Cell(_, U64),
	answer : Engine.Cell(_, Str),
	built : Engine.Cell(_, [NoFile, Built(File)]),
}
cells = store.cells()

build : Worker.Task(U64, File, [Full])
build = Worker.task({ name: "roc-native-macos.tests/grants/build", run!: build! })

build! : U64 => Try(File, [Full])
build! = |n| {
	out = Files.build!({ name: "report.txt", mime: Mime("text/plain") })
	out.append!(n.to_str().to_utf8()) ? |_| Full
	Ok(out.finish!())
}

view : () -> Elem(Engine.StoreRoot(_))
view = || Ui.vstack(
	{},
	[
		Ui.text("Grant probe", {}),
		Ui.button("Save", { on_press: Engine.does([cells.wanted.set(1)]) }),
		Ui.button("Copy", { on_press: Engine.does([cells.copying.set(1)]) }),
		Ui.button("Print", { on_press: Engine.does([cells.printing.set(1)]) }),
		Ui.button("Open", { on_press: Engine.does([cells.opening.set(1)]) }),
		Ui.text(cells.answer.signal(), {}),
		Engine.watch_changes(
			cells.opening.signal(),
			|_| [Workspace.open_url("https://example.com/")],
			Engine.react(|_, answer| [cells.answer.set("Open: ${Str.inspect(answer)}")]),
		),
		Engine.watch_changes(
			cells.printing.signal(),
			|n| [Print.show(Print.of([Text(n.to_str())]), { title: "Probe" })],
			Engine.react(|_, answer| [cells.answer.set("Print: ${Str.inspect(answer)}")]),
		),
		Engine.watch_changes(
			cells.copying.signal(),
			|n| [Clipboard.copy_text(n.to_str())],
			Engine.react(|_, answer| [cells.answer.set("Copy: ${Str.inspect(answer)}")]),
		),
		Engine.watch_changes(
			cells.wanted.signal(),
			|n| [build.ask(n)],
			Engine.react(
				|_, answer| match answer {
					Ok(file) => [cells.built.set(Built(file))]
					Err(error) => [cells.answer.set("Not built: ${Str.inspect(error)}")]
				},
			),
		),
		Engine.watch_changes(
			cells.built.signal(),
			|built| match built {
				Built(file) => [Files.save_file(file, { suggested_name: file.name() })]
				NoFile => []
			},
			Engine.react(
				|_, answer| match answer {
					Ok(_) => [cells.answer.set("Saved or canceled")]
					Err(why) => [cells.answer.set("Not saved: ${Str.inspect(why)}")]
				},
			),
		),
	],
)
