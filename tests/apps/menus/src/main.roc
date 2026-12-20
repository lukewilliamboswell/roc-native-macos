app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

grants = Grants.none

store = Engine.store(
	MenuText,
	{
		title: Engine.cell("Try the Edit menu"),
		notes: Engine.cell("Select some text and edit it."),
	}.Engine.Cells,
)

cells = store.cells()

## Native controls for checking the app's standard editing commands.
main : Engine.Program(_)
main = Engine.program_store(
	{},
	|_boot| store,
	|_boot| Ui.vstack(
		{ spacing: 12, padding: All(16), width: AtLeast(360) },
		[
			Ui.text_field(
				cells.title.signal(),
				{
					label: "Document title",
					on_input: Engine.handle(|title| [cells.title.set(title)]),
					width: Fill,
					bezel: Rounded,
				},
			),
			Ui.text_area(
				cells.notes.signal(),
				{
					label: "Document notes",
					on_input: Engine.handle(|notes| [cells.notes.set(notes)]),
					height: AtLeast(120),
				},
			),
		],
	),
)
