app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem, File]
import pf.Files
import pf.Grants
import pf.Ui
import pf.Worker

grants = Grants.use([Grants.files, Grants.workers])

## A list of files. Space shows the selected one in Quick Look and closes it again, and
## the arrows go to the next one while it is open.
main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store, |_boot| view()).with_workers([build.registration()])

store = Engine.store(
	QuickLook,
	{
		files: Engine.cell([]),
		chosen: Engine.cell(0.U64),
		is_open: Engine.cell(Bool.False),
		other: Engine.cell(NoFile),
		built: Engine.cell(0.U64),
		has_sheet: Engine.cell(Bool.False),
		list_says: Engine.cell({ times: 0.U64, answer: "" }),
		other_says: Engine.cell({ times: 0.U64, answer: "" }),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	files : Engine.Cell(_, List(File)),
	chosen : Engine.Cell(_, U64),
	is_open : Engine.Cell(_, Bool),
	other : Engine.Cell(_, [NoFile, Shown(File)]),
	built : Engine.Cell(_, U64),
	has_sheet : Engine.Cell(_, Bool),
	list_says : Engine.Cell(_, { times : U64, answer : Str }),
	other_says : Engine.Cell(_, { times : U64, answer : Str }),
}
cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = || Ui.vstack(
	{ spacing: 10, padding: All(12), width: AtLeast(400), align: Fill },
	[
		Ui.hstack(
			{},
			[
				Ui.file_button("Choose Files…", { on_files: Engine.handle(|{ files, .. }| [cells.files.update(|held| held.concat(files))]), selection: MultipleFiles }),
				Ui.button("Add a Built File", { on_press: Engine.does([cells.built.update(|round| round + 1)]) }),
				Ui.button("Remove All", { on_press: Engine.does([cells.files.set([]), cells.is_open.set(Bool.False)]) }),
				Ui.button("Show Sheet", { on_press: Engine.does([cells.has_sheet.set(Bool.True)]) }),
				Ui.button("Preview Elsewhere", { on_press: Engine.handle_by(cells.files.signal(), |held, _| held.first().map_ok(|file| [cells.other.set(Shown(file))]) ?? []) }),
			],
		),
		file_list(),
		Ui.text(cells.list_says.signal().map(|{ times, answer }| "List ${times.to_str()}: ${answer}"), {}),
		Ui.text(cells.other_says.signal().map(|{ times, answer }| "Elsewhere ${times.to_str()}: ${answer}"), {}),
		# tag::space-previews[]
		Ui.shortcut([Ui.plain_key(" ")], { on_key: show_or_close() }),
		Engine.watch_latest(
			selected().map2(cells.is_open.signal(), |file, is_open| if (is_open) file else NoFile),
			preview,
			Engine.react(|_, answer| [cells.is_open.set(Bool.False), cells.list_says.update(|{ times, .. }| { times: times + 1, answer: Str.inspect(answer) })]),
		),
		# end::space-previews[]
		Engine.watch_latest(
			cells.other.signal(),
			preview,
			Engine.react(|_, answer| [cells.other.set(NoFile), cells.other_says.update(|{ times, .. }| { times: times + 1, answer: Str.inspect(answer) })]),
		),
		Engine.watch_changes(
			cells.built.signal(),
			|_| [build.ask({})],
			Engine.react(|_, answer| answer.map_ok(|file| [cells.files.update(|held| held.append(file))]) ?? []),
		),
		Ui.sheet(
			{
				presentation: cells.has_sheet.signal().map(|is_there| if (is_there) Presented else Dismissed),
				on_cancel: Engine.does([cells.has_sheet.set(Bool.False)]),
				label: "Sheet",
			},
			Ui.vstack(
				{ padding: All(20) },
				[
					Ui.button("Preview from the Sheet", { on_press: show_or_close() }),
					Ui.button("Done", { on_press: Engine.does([cells.has_sheet.set(Bool.False)]) }),
				],
			),
		),
	],
)

# tag::space-asks[]
selected = || cells.files.signal().map2(
	cells.chosen.signal(),
	|files, chosen| match files.get(chosen) {
		Ok(file) => Shown(file)
		Err(_) => NoFile
	},
)

## Without a selected file there is nothing to open.
show_or_close = || Engine.handle_by(
	selected().map2(cells.is_open.signal(), |file, is_open| { file, is_open }),
	|{ file, is_open }, _| match file {
		Shown(_) => [cells.is_open.set(!is_open)]
		NoFile => []
	},
)

# end::space-asks[]

preview = |what| match what {
	Shown(file) => [Files.quick_look(file)]
	NoFile => []
}

file_list : () -> Elem(Engine.StoreRoot(_))
file_list = || Ui.list(
	{ label: "Files", opening_height: 120 },
	Engine.each(
		cells.files.signal().map(|held| Engine.Rows.by_position(held.map_with_index(|file, index| { file, index }))),
		|row| {
			item = row.item()
			Ui.row(
				{
					selected: item.map2(cells.chosen.signal(), |{ index, .. }, chosen| if (index == chosen) Selected else Unselected),
					on_select: Engine.handle_by(item, |{ index, .. }, _| [cells.chosen.set(index)]),
				},
				[Ui.text(item.map(|{ file, .. }| file.name()), {})],
			)
		},
	),
)

build : Worker.Task({}, File, [Unwritable])
build = Worker.task({
	name: "roc-native-macos.fixture/quick-look/build",
	run!: |_| {
		out = Files.build!({ name: "built.txt" })
		out.append!("built".to_utf8()).map_err(|_| Unwritable)?
		Ok(out.finish!())
	},
})
