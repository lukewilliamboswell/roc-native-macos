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
		shown: Engine.cell(Bool.False),
		override: Engine.cell(Bool.False),
		checked: Engine.cell(Bool.False),
		names: Engine.cell(["First", "Second"]),
		last: Engine.cell("No command"),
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
			Ui.button("Show Commands", { on_press: Engine.handle(|_| [cells.shown.set(Bool.True)]) }),
			Ui.button("Switch Menu Bar", { on_press: Engine.handle(|_| [cells.override.update(|on| !on)]) }),
			Ui.button("Reverse Items", { on_press: Engine.handle(|_| [cells.names.update(|names| if (names.first() == Ok("First")) ["Second", "First"] else ["First", "Second"])]) }),
			Ui.text(cells.last.signal(), {}),
			Engine.when(cells.shown.signal(), primary_bar, Ui.empty),
			Engine.when(cells.override.signal(), alternate_bar, Ui.empty),
			Ui.shortcut([Ui.command_key("Backspace")], { on_key: Engine.handle(|_| [cells.last.set("Shortcut")]) }),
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

primary_bar : () -> Engine.Elem(Engine.StoreRoot(_))
primary_bar = ||
	Ui.menu_bar(
		{
			application: [action("Preferences", "Preferences")],
			file: [
				Ui.menu(
					"Open Recent",
					[
						Engine.each(
							cells.names.signal().map(|names| Engine.Rows.distinct(names, |name| name)),
							|row| Ui.menu_action({
								title: row.item(),
								key: Key(Ui.command_key("1")),
								enabled: Engine.const(Bool.True),
								on_run: Engine.handle_by(row.item(), |name, _| [cells.last.set(name)]),
							}),
						),
					],
				),
			],
			edit: [
				Ui.menu_action({ title: "Backward", enabled: Engine.const(Bool.True), key: Key(Ui.command_key("Backspace")), on_run: Engine.handle(|_| [cells.last.set("Backward")]) }),
				Ui.menu_action({ title: "Forward", enabled: Engine.const(Bool.True), key: Key(Ui.command_key("Delete")), on_run: Engine.handle(|_| [cells.last.set("Forward")]) }),
			],
			view: [
				Ui.menu_toggle("Pinned", { checked: cells.checked.signal(), enabled: Engine.const(Bool.True), on_toggle: Engine.handle(|on| [cells.checked.set(on)]) }),
			],
			window: [action("Other Window", "Other Window")],
			help: [action("Guide", "Guide")],
		},
		[
			Ui.menu(
				"Tools",
				[
					Ui.menu_action({
						title: cells.checked.signal().map(|on| if (on) "Ready" else "Unavailable"),
						enabled: cells.checked.signal(),
						on_run: Engine.handle(|_| [cells.last.set("Ran")]),
					}),
					Ui.menu_separator(),
					Engine.when(cells.checked.signal(), || action("Conditional", "Condition met"), Ui.empty),
					Ui.menu("More", [Ui.menu("Deep", [action("Apply", "Applied")])]),
				],
			),
		],
	)

alternate_bar : () -> Engine.Elem(Engine.StoreRoot(_))
alternate_bar = || Ui.menu_bar({}, [Ui.menu("Alternate", [action("Choose", "Alternate")])])

action : Str, Str -> Engine.Elem(Engine.StoreRoot(_))
action = |title, result| Ui.menu_action({ title: Engine.const(title), enabled: Engine.const(Bool.True), on_run: Engine.handle(|_| [cells.last.set(result)]) })
