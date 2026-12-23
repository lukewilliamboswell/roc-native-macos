app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.workers])

## A search in a job for each text that a person types. The answer to an early text can
## come after that to a later one. One line shows whatever came last, which is the
## fault that a spec has to find. The other shows only the answer to the text in the
## field.
main : Engine.Program(_)
main =
	Engine.program_store({}, |_boot| store, |_boot| view())
		.with_workers([search.registration()])

search : Worker.Task(Str, Str, Worker.Never)
search = Worker.task({
	name: "roc-native-macos.fixture/overtaken/search",
	run!: |text| if text == "bad" {
		crash "this search always fails"
	} else Ok("Results for ${text}"),
})

store = Engine.store(
	Overtaken,
	{
		text: Engine.cell(""),
		last: Engine.cell("Nothing yet"),
		right: Engine.cell("Nothing yet"),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	text : Engine.Cell(_, Str),
	last : Engine.Cell(_, Str),
	right : Engine.Cell(_, Str),
}
cells = store.cells()

view : () -> Engine.Elem(Engine.StoreRoot(_))
view = || Ui.vstack(
	{ padding: All(16), align: Fill },
	[
		Ui.text_field(cells.text.signal(), { label: "Search", on_input: Engine.handle(|text| [cells.text.set(text)]) }),
		Ui.text(cells.last.signal().map(|shown| "Came last: ${shown}"), {}),
		Ui.text(cells.right.signal().map(|shown| "For this text: ${shown}"), {}),
		# `watch` keeps every request, and `watch_latest` would hide the fault.
		Engine.watch(
			cells.text.signal(),
			|text| if (text.is_empty()) [] else [search.ask(text)],
			Engine.react_by(cells.text.signal(), found),
		),
	],
)

found : Str, Str, Try(Str, Worker.Error(Worker.Never)) -> List(Engine.Write(_))
found = |now, asked, answer| {
	results = answer ?? "No results"
	if (now == asked) [cells.last.set(results), cells.right.set(results)] else [cells.last.set(results)]
}
