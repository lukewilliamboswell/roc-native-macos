app [grants, main] { pf: platform "../../../platform/main.roc" }

import Bench exposing [Config]
import pf.App
import pf.Charts
import pf.Clipboard
import pf.Clock
import pf.Files exposing [File]
import pf.Http
import pf.Signals exposing [Elem, Signal, State]
import pf.Grants
import pf.Print
import pf.RowSet
import pf.Sqlite
import pf.System
import pf.Cmd
import pf.Tcp
import pf.SignalsUi as Ui
import pf.Worker

## One app with a scenario for each part of the platform whose cost can
## grow. Boot storage picks the scenario and its size, and every scenario
## has the same commands. Its specs make the same change at three sizes, so
## that a cost which grows faster than the size is found (README.adoc).
main : App.Program(_)
main = Signals.program_store(
	{ storage_keys: [Bench.scenario_key, Bench.size_key], max_inflight },
	|boot| {
		config = Bench.from_boot(boot)
		filled = store.sending(senders).with_initial(cells.items.rows, Bench.items(config))
			.with_initial(cells.page.shown, config.scenario != Windows)
		match config.scenario {
			LongText => filled.with_initial(cells.page.text, Bench.prose(config.size))
			MixedText => filled.with_initial(cells.page.text, Bench.mixed_prose(config.size))
			Tags => filled.with_initial(cells.tags, Bench.tags(config.size))
			_ => filled
		}
	},
	|boot| view(Bench.from_boot(boot)),
).with_workers([cache.registration([churn.registration()]), echo.registration(), endless.registration(), count_people.registration(), make_people.registration(), reduced.registration(), feed.registration(), reporter.registration(), allocate.registration(), allocate_free.registration(), build_file.registration(), store_files.registration(), read_whole.registration(), read_chunks.registration(), look_in_folder.registration(), describe_pages.registration(), make_files.registration(), build_picture.registration(), build_pictures.registration(), read_clocks.registration(), return_files.registration(), fill.registration(), ask_database.registration(), answer_rows.registration(), ask_kept.registration(), ask_book.registration(), choose_rows.registration(), named_people.registration([page_of_people.registration()]), talk.registration(), count_lines.registration()])

grants = Grants.use([Grants.workers, Grants.http({ origins: ["https://example.com"] }), Grants.files, Grants.clipboard, Grants.print, Grants.sqlite, Grants.cmd({ programs: ["/usr/bin/seq"] }), Grants.tcp({ endpoints: (0.U16).until(16).map(|server| Exact("127.0.0.1", 47_017 + server)).collect() })])

store = Signals.store(
	Stress,
	{
		items: Signals.selectable_table({ rows: Signals.Table.empty({}), selectable: |_, _| Bool.True }),
		page: {
			query: Signals.cell({ reverse: Bool.False, evens: Bool.False, search: "" }),
			selected: Signals.cell(Nobody),
			round: Signals.cell(0.U64),
			shown: Signals.cell(Bool.True),
			open: Signals.cell(Bool.False),
			dark: Signals.cell(Bool.False),
			text: Signals.cell(""),
		}.Signals.Cells,
		ticking: Signals.cell(Bool.False),
		paged: { wanted: Signals.cell({ start: 0, count: 100 }), windows: Signals.cell(0.U64) }.Signals.Cells,
		tags: Signals.cell([]),
		handles: { held: Signals.cell([]), asked: Signals.cell({ round: 0.U64, files: [] }) }.Signals.Cells,
		files: { pile: Signals.cell(no_files), reading: Signals.cell(NoFile), whole: Signals.cell(NoFile) }.Signals.Cells,
		asked_database: Signals.cell(NoStep),
		posts: Signals.outbox_cell({}),
	}.Signals.Cells,
)

## The empty tables, lists and tags of the store leave its type open, and Roc
## 0.1.0 then builds the store again at each reference to `cells`.
# TODO(open-top-level)
cells : {
	items : Signals.SelectableTable(_, U64, U64),
	page : {
		query : Signals.Cell(_, Bench.Query),
		selected : Signals.Cell(_, [Nobody, Picked(U64)]),
		round : Signals.Cell(_, U64),
		shown : Signals.Cell(_, Bool),
		open : Signals.Cell(_, Bool),
		dark : Signals.Cell(_, Bool),
		text : Signals.Cell(_, Str),
	},
	ticking : Signals.Cell(_, Bool),
	paged : { wanted : Signals.Cell(_, Signals.Window), windows : Signals.Cell(_, U64) },
	tags : Signals.Cell(_, List(Str)),
	handles : { held : Signals.Cell(_, List(File)), asked : Signals.Cell(_, { round : U64, files : List(File) }) },
	files : { pile : Signals.Cell(_, Pile), reading : Signals.Cell(_, [NoFile, ReadIt(File)]), whole : Signals.Cell(_, [NoFile, ReadIt(File)]) },
	asked_database : Signals.Cell(_, [NoStep, Filling, Asking]),
	posts : Signals.OutboxCell(_, U64),
}
cells = store.cells()

view : Config -> Elem(Signals.StoreRoot(_))
view = |config| match config.scenario {
	Windows => Ui.windows([
		bench_window(config),
		Signals.when(
			cells.page.shown.signal(),
			|| rows(
				|key, item| Ui.window(
					{
						title: key.map(|id| Title("Window ${id.to_str()}")),
						startup: { size: Size({ width: 320, height: 200 }) },
						close: Handle(Signals.handle_by(key, |id, _| [cells.items.rows.update(|table| table.remove(id))])),
					},
					Ui.text(item_label(key, item), {}),
				),
			),
			Ui.empty,
		),
	])
	Shortcuts => Ui.windows([bench_window(config), shortcut_window(1, config.size), listed_shortcut_windows(config.size)])
	_ => bench_window(config)
}

bench_window : Config -> Elem(Signals.StoreRoot(_))
bench_window = |config| Ui.window(
	{
		title: Signals.const(Title("Bench")),
		appearance: cells.page.dark.signal().map(|dark| Ui.WindowAppearance.{ scheme: if (dark) Dark else Light }),
		startup: { size: Size({ width: 900, height: 640 }) },
		visibility: if (config.scenario == HiddenWindow) cells.page.shown.signal().map(|shown| if (shown) Visible else Hidden) else Signals.const(Visible),
		close: Handle(Signals.handle_by(Signals.const({}), |_, _| [])),
	},
	match config.scenario {
		Sidebar => Ui.panes({ sidebar: Pane({}, Ui.vstack({ spacing: 2 }, [rows(|key, item| Ui.text(item_label(key, item), {}))])) }, bench_page(config))
		_ => bench_page(config)
	},
)

bench_page : Config -> Elem(Signals.StoreRoot(_))
bench_page = |config|
	Ui.vstack(
		{ spacing: 8, padding: All(12), align: Leading },
		[
			Ui.hstack(
				{ spacing: 6 },
				[
					command("Change one", [cells.items.rows.update(Bench.change_one)]),
					command("Change tenth", [cells.items.rows.update(Bench.change_tenth)]),
					command("Change all", [cells.items.rows.update(Bench.change_all), cells.page.round.update(|n| n + 1)]),
					command("Reorder", [cells.page.query.update(|query| { ..query, reverse: !query.reverse })]),
					command("Filter", [cells.page.query.update(|query| { ..query, evens: !query.evens })]),
					command("Toggle", [cells.page.shown.update(Bool.not)]),
					command("Open", [cells.page.open.update(Bool.not)]),
					command("Switch appearance", [cells.page.dark.update(Bool.not)]),
				],
			),
			scenario(config),
		],
	)

# TODO(omitted-signals)
command : Str, List(_) -> Elem(Signals.StoreRoot(_))
command = |caption, writes| Ui.button(Signals.const(caption), { enabled: Signals.const(Bool.True), on_press: Signals.does(writes), size: Small })

## Every row in the query's order, all of them mounted.
rows : _ -> Elem(Signals.StoreRoot(_))
rows = |template| Signals.table_view(
	cells.items.rows,
	{ query: cells.page.query.signal(), plan: Bench.plan, window: Signals.const(Signals.every_row) },
	template,
)

item_label : Signal(r, U64), State(r, U64) -> Signal(r, Str)
item_label = |key, item| key.map2(item.signal(), Bench.label)

scenario : Config -> Elem(Signals.StoreRoot(_))
scenario = |{ scenario: chosen, size }| match chosen {
	Rows => list_rows()
	TableRows => table_rows()
	Heights(InSight) => Ui.vstack({ spacing: 4, align: Fill, width: Fill }, [add_page(), heights_in_sight()])
	Heights(Whole) => Ui.vstack({ spacing: 4, align: Fill, width: Fill }, [add_page(), heights_whole()])
	Paged(order) => paged_rows(size, order)
	Outline => outline_rows()
	Tiles => tile_rows()
	Breadth => Ui.vstack({ spacing: 2 }, [rows(|key, item| Ui.text(item_label(key, item), {}))])
	RetainedSiblings => retained_stacks(size, 1)
	RetainedContent => retained_stacks(4, size)
	Branches => branches()
	Depth => nest(size)
	Readers => readers(size)
	Resize => Ui.vstack(
		{ spacing: 2, width: Fill },
		[
			Ui.text("One text wraps in the width that the window has, and gets another height when its lines break in another place.", { overflow: Wrap, width: Fill }),
			rows(|key, item| Ui.text(item_label(key, item), { width: Fill })),
		],
	)
	Inserts => Ui.vstack(
		{ spacing: 4 },
		[
			Ui.button("Insert all", { enabled: Signals.const(Bool.True), on_press: Signals.does([cells.items.rows.set(Bench.inserted(size))]) }),
			Ui.text(cells.items.rows.signal().map(|table| "${table.len().to_str()} rows"), {}),
		],
	)
	LongText => long_text(320, |round| Bench.prose(size + round))
	MixedText => long_text(48, |round| Bench.mixed_prose(size + round * 40))
	WrappedText => wrapped_text(size)
	Combo => combo()
	Choices => choices()
	Handles => handles(size)
	Clocks => clocks(size)
	Database(grows) => database(grows, size)
	DatabaseBook => database_book(size)
	Tcp(way) => connections(way, size)
	ProgramLines => program_lines(size)
	Tags => Ui.vstack(
		{ spacing: 4 },
		[
			Ui.token_field(cells.tags.signal(), { label: "Tags", enabled: Signals.const(Bool.True), width: Fixed(600), on_change: Signals.handle(|asked| [cells.tags.set(asked)]) }),
			Ui.text(cells.tags.signal().map(|tags| "The last is ${tags.last() ?? "missing"}"), {}),
		],
	)
	FormFields => form_fields()
	Grid => Ui.grid({ columns: FixedColumns(40), width: Fixed(480), spacing_x: 0, spacing_y: 0 }, [rows(cell)])
	Views => mixed_views(size)
	Windows => Ui.text("Every row has its own window.", {})
	Sidebar => Ui.text("Every row is in the sidebar.", {})
	Sheet => Ui.sheet(
		{ presentation: cells.page.open.signal().map(|open| if (open) Presented else Dismissed), on_cancel: Signals.does([cells.page.open.set(Bool.False)]), label: "Bench sheet" },
		Ui.vstack({ spacing: 2, padding: All(12) }, [Ui.button("Close", { enabled: Signals.const(Bool.True), on_press: Signals.does([cells.page.open.set(Bool.False)]) }), Ui.button("Change first", { enabled: Signals.const(Bool.True), on_press: Signals.does([cells.items.rows.update(Bench.change_one)]) }), rows(|key, item| Ui.text(item_label(key, item), {}))]),
	)
	Popover => Ui.popover(
		{
			presentation: cells.page.open.signal().map(|open| if (open) Presented else Dismissed),
			on_dismiss: Signals.does([cells.page.open.set(Bool.False)]),
			label: "Bench popover",
			content: || Ui.vstack({ spacing: 2, padding: All(12) }, [rows(|key, item| Ui.text(item_label(key, item), {}))]),
		},
		Ui.text("Anchor", {}),
	)
	Images => Ui.grid(
		{ columns: FixedColumns(32), width: Fixed(640) },
		[rows(|key, item| Ui.asset_image_s("tile.png", key.map2(item.signal(), |id, value| Ui.AssetImageProps.{ description: Described(Bench.label(id, value)), width: Fixed(16), height: Fixed(16), scaling: if (value % 2 == 0) Fit else Stretch })))],
	)
	FileImages => file_images(size)
	Surface => Signals.state(
		{ x: 0, y: 0 },
		|corner| Ui.surface(
			cells.items.rows.signal().map2(cells.page.shown.signal(), |table, shown| if (shown) Bench.marks(table) else Bench.captions(table)),
			{
				description: Described({ label: corner.signal().map(|{ x, y }| "Bench drawing from ${x.to_str()}, ${y.to_str()}") }),
				space: corner.signal().map(|{ x, y }| Fit({ x, y, width: 480, height: 320 })),
				on_pointer: Handled(
					corner.set_value(
						|{ x, y }, pointer| match pointer {
							Drag({ by, .. }) => { x: x - by.x, y: y - by.y }
							_ => { x, y }
						},
					),
				),
				width: Fixed(480),
				height: Fixed(320),
			},
		),
	)
	Chart => Charts.signals_view(cells.items.rows.signal().map(Bench.chart), { width: Fixed(480), height: Fixed(320) })
	ChartLines => chart_lines(size)
	Churn => Signals.when(
		cells.page.shown.signal(),
		|| Ui.vstack(
			{ spacing: 2 },
			[
				rows(
					|key, item| Ui.hstack(
						{ spacing: 4 },
						[
							Ui.text(item_label(key, item), {}),
							Ui.checkbox("Keep", { enabled: Signals.const(Bool.True), checked: item.signal().map(|value| value % 2 == 1), on_change: Signals.does([]) }),
						],
					),
				),
			],
		),
		|| Ui.text("Rows hidden", {}),
	)
	Jobs => jobs(size)
	Behind => behind(size)
	Answers => answers(size)
	Payloads => payloads(size)
	Posts => posts(size)
	Kept => kept_rows(size)
	Streams(OneLong) => streams([{ stream: 0, updates: size }])
	Streams(ManyShort) => streams((0.U64).until(size).map(|stream| { stream, updates: 100 }).collect())
	Reports(OneBusy) => reports({ count: 1, each: size })
	Reports(ManyCalm) => reports({ count: size, each: 16 })
	Memory(limit) => memory(limit, size)
	Timers => timers()
	Menus => menus(size)
	LocalMenus => local_menus(size)
	StatusItems => status_items()
	HiddenWindow => hidden_window()
	Shortcuts => Ui.vstack(
		{ spacing: 4 },
		[
			window_shortcuts(0, size),
			Signals.when(cells.page.open.signal(), few_shortcuts, Ui.empty),
			choice_text(),
			rows(|key, item| Ui.text(item_label(key, item), {})),
		],
	)
	Keymaps => keymaps(size)
	Files => held_files(size)
	StoreFile => stored_file(size)
	Copies => copied_things(size)
	StoreMany => stored_files(size)
	RememberMany => remembered_files(size)
	ReadFile => read_file(size)
	Download => download(size)
	Folder => chosen_folder(size)
	Pages => printed_pages(size)
	Wasteful => wasteful()
}

# ------------------------------------------------------------------- menus

## A list whose selected rows have a menu, and a menu button with an item for
## one row in 64.
local_menus : U64 -> Elem(Signals.StoreRoot(_))
local_menus = |size| Ui.vstack(
	{ spacing: 4, align: Fill, width: Fixed(520) },
	[
		Ui.menu_button(
			"Choose",
			{
				items: [
					Signals.table_view(
						cells.items.rows,
						{ query: cells.page.query.signal(), plan: Bench.plan, window: Signals.const({ start: 0, count: size // 64 }) },
						|key, item| Ui.menu_action({ title: item_label(key, item), on_run: Signals.handle_by(key, |id, _| [cells.page.selected.set(Picked(id))]) }),
					),
				],
			},
		),
		Ui.table_list(
			{ label: "Bench table", opening_height: 420 },
			SelectMany({
				table: cells.items,
				menu: |keys| ["Pick", "Play", "Share", "Copy"].map(
					|title| Ui.menu_action({
						title,
						on_run: Signals.handle_by(keys, |found, _| [cells.page.selected.set(found.first().map_ok(|id| Picked(id)) ?? Nobody)]),
					}),
				),
			}),
			{ query: cells.page.query.signal(), plan: Bench.plan },
			|key, item| Ui.table_row({}, [Ui.text(item_label(key, item), {})]),
		),
		choice_text(),
	],
)

## A status item whose menu has every row, and whose title shows the round.
status_items : () -> Elem(Signals.StoreRoot(_))
status_items = || Ui.vstack(
	{ spacing: 4 },
	[
		Ui.button("Tick", { on_press: Signals.handle(|_| [cells.page.round.update(|round| round + 1)]) }),
		Ui.status_item(
			"Bench item",
			{ icon: Signals.const(Symbol("stopwatch")), title: cells.page.round.signal().map(|round| round.to_str()) },
			Menu([
				rows(
					|key, item| Ui.menu_toggle(
						key.map(|id| "Item ${id.to_str()}"),
						{ checked: item.signal().map(|value| value % 2 == 1), on_toggle: Signals.handle_by(key, |id, _| [cells.page.selected.set(Picked(id))]) },
					),
				),
			]),
		),
		choice_text(),
	],
)

## A view for each row, in a window that a status item hides, shows and changes.
hidden_window : () -> Elem(Signals.StoreRoot(_))
hidden_window = || Ui.vstack(
	{ spacing: 2 },
	[
		Ui.status_item(
			"Bench item",
			{ icon: Signals.const(Symbol("eye")) },
			Menu([
				Ui.menu_action({ title: "Hide or show", on_run: Signals.does([cells.page.shown.update(Bool.not)]) }),
				Ui.menu_action({ title: "Change one", on_run: Signals.does([cells.items.rows.update(Bench.change_one)]) }),
				Ui.menu_action({ title: "Change all", on_run: Signals.does([cells.items.rows.update(Bench.change_all)]) }),
			]),
		),
		rows(|key, item| Ui.text(item_label(key, item), {})),
	],
)

## Every row is an item in a menu of the app's own and one in the standard
## File menu, and Open puts one more item in each. A menu item from a row
## cannot have a key of its own, so the commands with keys are a fixed list.
menus : U64 -> Elem(Signals.StoreRoot(_))
menus = |size| {
	keyed = (0.U64).until(size).fold(
		List.with_capacity(size),
		|all, id| all.append(
			Ui.menu_action({ title: Signals.const("Command ${id.to_str()}"), enabled: Signals.const(Bool.True), on_run: Signals.does([cells.page.selected.set(Picked(id))]), key: Bench.menu_key(id) }),
		),
	)
	pick = |key| Signals.handle_by(key, |id, _| [cells.page.selected.set(Picked(id))])
	extra = |title| Signals.when(cells.page.open.signal(), || Ui.menu_action({ title: Signals.const(title), enabled: Signals.const(Bool.True), on_run: Signals.does([cells.page.selected.set(Nobody)]) }), Ui.empty)
	bar = || Ui.menu_bar(
		{
			file: [
				extra("Open Another"),
				rows(|key, item| Ui.menu_action({ title: item_label(key, item).map(|label| "Open ${label}"), enabled: Signals.const(Bool.True), on_run: pick(key) })),
			],
		},
		[
			Ui.menu(Signals.const("Commands"), keyed),
			Ui.menu(
				Signals.const("Items"),
				[
					extra("Another"),
					rows(|key, item| Ui.menu_action({ title: item_label(key, item), enabled: Signals.const(Bool.True), on_run: pick(key) })),
				],
			),
		],
	)
	Ui.vstack(
		{ spacing: 4 },
		[
			Signals.when(cells.page.shown.signal(), bar, Ui.empty),
			choice_text(),
		],
	)
}

choice_text = || Ui.text(
	cells.page.selected.signal().map(
		|choice| match choice {
			Nobody => "None chosen"
			Picked(id) => "Chose ${id.to_str()}"
		},
	),
	{},
)

# --------------------------------------------------------------- shortcuts

## A quarter of the shortcuts. Each window has the same chords, and the item
## that a shortcut picks says which window heard it.
window_shortcuts : U64, U64 -> Elem(Signals.StoreRoot(_))
window_shortcuts = |place, size| {
	count = size // 4
	shortcuts = (0.U64).until(count).fold(
		List.with_capacity(count),
		|all, index| all.append(Ui.shortcut([Bench.shortcut_chord(index)], { on_key: Signals.does([cells.page.selected.set(Picked(place * 10000 + index))]) })),
	)
	Ui.vstack({ spacing: 0 }, shortcuts)
}

## 32 more shortcuts. The first has a chord that no other has.
few_shortcuts : () -> Elem(Signals.StoreRoot(_))
few_shortcuts = || {
	others = (1.U64).until(32).fold(
		[],
		|all, index| all.append(Ui.shortcut([Bench.shortcut_chord(index)], { on_key: Signals.does([cells.page.selected.set(Picked(90000 + index))]) })),
	)
	Ui.vstack({ spacing: 0 }, others.prepend(Ui.shortcut([Ui.control("a")], { on_key: Signals.does([cells.page.selected.set(Nobody)]) })))
}

## Every shortcut has the same chord, and Change all writes each keymap. In turn
## they prevent what the key does otherwise, or leave it. The last one hears.
keymaps : U64 -> Elem(Signals.StoreRoot(_))
keymaps = |size| {
	chords = [Ui.control("b")]
	written = cells.page.round.signal().map(|round| if (round % 2 == 0) Signals.Keymap.prevent(chords) else Signals.Keymap.keep(chords))
	shortcuts = (0.U64).until(size).fold(
		List.with_capacity(size),
		|all, index| all.append(
			Signals.element(
				"ui-shortcut",
				[
					Signals.on_document_key(
						{ keymap: written },
						Signals.does([cells.page.selected.set(Picked(size - 1 - index))]),
					),
				],
				[],
			),
		),
	)
	Ui.vstack({ spacing: 4 }, [Ui.vstack({ spacing: 0 }, shortcuts), choice_text(), rows(|key, item| Ui.text(item_label(key, item), {}))])
}

shortcut_window : U64, U64 -> Elem(Signals.StoreRoot(_))
shortcut_window = |place, size| Ui.window(
	{
		title: Signals.const(Title("Window ${place.to_str()}")),
		startup: { size: Size({ width: 320, height: 200 }) },
		close: Handle(Signals.handle_by(Signals.const({}), |_, _| [])),
	},
	window_shortcuts(place, size),
)

## Two more, made from a list, with their shortcuts among the window's commands.
## Such a window has room for a little over a hundred of them.
listed_shortcut_windows : U64 -> Elem(Signals.StoreRoot(_))
listed_shortcut_windows = |size| Signals.each(
	Signals.const(Signals.Rows.distinct([2.U64, 3], U64.to_str)),
	|row| Ui.window(
		{
			title: row.item().map(|place| Title("Window ${place.to_str()}")),
			startup: { size: Size({ width: 320, height: 200 }) },
			close: Handle(Signals.handle_by(Signals.const({}), |_, _| [])),
			commands: List.from_iter((0.U64).until(U64.min(size // 4, 64))).map(
				|index| Shortcut([Bench.shortcut_chord(index)], { on_key: Signals.handle_by(row.item(), |place, _| [cells.page.selected.set(Picked(place * 10000 + index))]) }),
			),
		},
		Ui.text("Listed", {}),
	),
)

# ------------------------------------------------------------------- lists

picked_row = || Signals.keyed_maybe(
	cells.page.selected.signal().map(
		|choice| match choice {
			Nobody => Unselected
			Picked(id) => Selected(id)
		},
	),
	Selected,
	Unselected,
)

## One selected row, and a summary that reads it. The field filters the
## rows as a person types, and Tick writes three rows at each interval.
list_rows : () -> Elem(Signals.StoreRoot(_))
list_rows = || {
	Ui.vstack(
		{ spacing: 4, align: Fill, width: Fixed(520) },
		[
			Ui.hstack(
				{ spacing: 6 },
				[
					Ui.text_field(
						cells.page.query.signal().map(|query| query.search),
						{ label: "Filter rows", enabled: Signals.const(Bool.True), on_input: Signals.handle(|typed| [cells.page.query.update(|query| { ..query, search: typed })]) },
					),
					Ui.checkbox("Tick", { enabled: Signals.const(Bool.True), checked: cells.ticking.signal(), on_change: Signals.handle(|on| [cells.ticking.set(on)]) }),
				],
			),
			Signals.watch_latest(
				cells.ticking.signal(),
				|on| if (on) [Clock.interval(100)] else [],
				Signals.react(|_, _| [cells.items.rows.update(Bench.change_three)]),
			),
			Ui.table_list(
				{ label: "Bench rows", opening_height: 420, sort: Signals.const(Unsorted) },
				SelectOne({ table: cells.items }),
				{ query: cells.page.query.signal(), plan: Bench.plan },
				|key, item| Ui.table_row(
					{},
					[Ui.text(item_label(key, item), {}), Ui.spacer(), Ui.text(item.signal().map(U64.to_str), { digits: Monospaced })],
				),
			),
			Signals.selected_in(
				cells.items,
				{ query: cells.page.query.signal(), plan: Bench.plan },
				|{ only, .. }| Ui.text(
					only.map(
						|choice| match choice {
							NotOne => "None selected"
							One(id) => "Selected ${id.to_str()}"
						},
					),
					{},
				),
			),
		],
	)
}

add_page : () -> Elem(Signals.StoreRoot(_))
add_page = || command("Add a page", [cells.items.rows.update(Bench.add_page)])

## Rows whose text wraps in the width that the list has.
heights_in_sight : () -> Elem(Signals.StoreRoot(_))
heights_in_sight = || Ui.table_list(
	{ label: "Bench heights", height: Fixed(420), sort: Signals.const(Unsorted) },
	Rows(cells.items.rows),
	{ query: cells.page.query.signal(), plan: Bench.plan },
	|key, item| Ui.table_row({}, [Ui.text(key.map2(item.signal(), Bench.lines), { overflow: Wrap, width: Fill })]),
)

## The same rows in a list that has all of them.
heights_whole : () -> Elem(Signals.StoreRoot(_))
heights_whole = || Ui.list(
	{ label: "Bench heights", height: Fixed(420) },
	rows(|key, item| Ui.row({ selected: Signals.const(Unselected), on_select: Signals.does([]) }, [Ui.text(key.map2(item.signal(), Bench.lines), { overflow: Wrap, width: Fill })])),
)

## Three columns, a sort, and a selection of many rows.
table_rows : () -> Elem(Signals.StoreRoot(_))
table_rows = || {
	chosen_count = cells.items.selection.len_with_hidden()
	Ui.vstack(
		{ spacing: 4, align: Fill, width: Fixed(520) },
		[
			Ui.table_list(
				{
					label: "Bench table",
					opening_height: 420,
					columns: Columns([
						{ key: "name", heading: "Name", width: Points(225), align: Leading },
						{ key: "key", heading: "Key", width: Points(130), align: Trailing, sort: Sortable },
						{ key: "value", heading: "Value", width: Points(130), align: Trailing },
					]),
					sort: cells.page.query.signal().map(|query| if (query.reverse) Descending("key") else Ascending("key")),
					on_sort: Handled(Signals.handle(|asked| [cells.page.query.update(|query| { ..query, reverse: asked == Descending("key") })])),
				},
				SelectMany({ table: cells.items }),
				{ query: cells.page.query.signal(), plan: Bench.plan },
				|key, item| Ui.table_row(
					{},
					[
						Ui.text(item_label(key, item), {}),
						Ui.text(key.map(U64.to_str), { digits: Monospaced }),
						Ui.text(item.signal().map(U64.to_str), { digits: Monospaced }),
					],
				),
			),
			Ui.text(chosen_count.map2(cells.items.rows.signal().map(|table| table.len()), Bench.chosen_text), {}),
		],
	)
}

## Rows of a collection the page never holds. Each request makes its page
## from the positions asked for, as a worker would read them. A job decides the
## gestures that reach further.
paged_rows : U64, [Sorted, Shuffled, Scattered] -> Elem(_)
paged_rows = |total, order| Signals.state(NoDrop, |drop| paged_list(total, order, drop))

paged_list = |total, order, drop| Signals.state(
	RowSet.none(),
	|chosen| Ui.vstack(
		{ spacing: 4, align: Fill, width: Fixed(520) },
		[
			Ui.paged_list(
				{
					label: "Bench pages",
					opening_height: 420,
					sort: Signals.const(Unsorted),
				},
				{
					page: cells.paged.wanted.signal().map(|window| { question: {}, version: 0, total, start: window.start, rows: Bench.page(window, { total, order }) }),
					key: U64.to_str,
					on_window: Signals.handle(|window| [cells.paged.wanted.set(window), cells.paged.windows.update(|count| count + 1)]),
					selection: SelectMany({
						chosen: chosen.signal(),
						line: |id| Row(id),
						on_gesture: chosen.set_value(|set, gesture| set.asked(gesture)),
						drag_out: DragOut({
							name: Signals.const("Rows.txt"),
							on_drop: drop.set_value(|_, { dragged, place }| At({ place, words: if (dragged.is_ok()) "Dropped" else "Too late" })).lift(),
						}),
					}),
				},
				|entry| Ui.table_row({}, [Ui.text(entry.item().map(|id| Bench.label(id, 0)), {})]),
			),
			Signals.watch_latest(
				chosen.signal(),
				|set| if (set.is_waiting()) [choose_rows.ask({ chosen: set, total, order })] else [],
				chosen.on_result(
					|here, _, answer| match answer {
						Ok(Applied(set)) | Ok(RowsChanged(set)) => here.answered(set)
						Err(_) => here
					},
				),
			),
			Ui.text(chosen.signal().map(|set| "${set.count().to_str()} selected"), {}),
			Ui.text(cells.paged.windows.signal().map(|count| "${count.to_str()} windows asked"), {}),
			Signals.watch_changes(
				drop.signal().lift(),
				|last| match last {
					At({ place, .. }) => [Files.finish_drop(place, Err(NoFile))]
					NoDrop => []
				},
				Signals.react(|_, _| []),
			),
			Ui.text(
				drop.signal().lift().map(
					|last| match last {
						At({ words, .. }) => words
						NoDrop => ""
					},
				),
				{},
			),
		],
	),
)

choose_rows : Worker.Task({ chosen : RowSet({}), total : U64, order : [Sorted, Shuffled, Scattered] }, RowSet.Applied({}), {})
choose_rows = Worker.task({
	name: "bench/app/choose-rows",
	run!: |{ chosen, total, order }| chosen.applied!(|{ start, count, .. }| Ok({ version: 0, total, lines: Bench.page({ start, count }, { total, order }).map(|id| Row(id)) })),
})

## One folder that holds every other row. Toggle closes and opens it.
outline_rows : () -> Elem(Signals.StoreRoot(_))
outline_rows = || {
	selected = picked_row()
	folder = cells.page.shown.signal()
	Ui.outline(
		{ label: "Bench outline", opening_height: 420, height: Fixed(420) },
		Signals.table_view(
			cells.items.rows,
			{
				query: cells.page.query.signal().map2(folder, |query, open| { query, open }),
				plan: |{ query, open }| {
					inner = Bench.plan(query)
					{ keep: |key, value| key == 0 or (open and (inner.keep)(key, value)), sort: |key, value| if (key == 0) 0 else (inner.sort)(key, value) }
				},
				window: Signals.const(Signals.every_row),
			},
			|key, item| Ui.outline_row(
				{
					depth: key.map(|id| if (id == 0) 0 else 1),
					disclosure: key.map2(cells.page.shown.signal(), |id, open| if (id != 0) Leaf else if (open) Expanded else Collapsed),
					on_disclose: Signals.does([cells.page.shown.update(Bool.not)]),
					selected: selected.select(),
					on_select: Signals.handle_by(key, |id, _| [cells.page.selected.set(Picked(id))]),
				},
				[Ui.text(item_label(key, item), {})],
			),
		),
	)
}

tile_rows : () -> Elem(Signals.StoreRoot(_))
tile_rows = || {
	selected = picked_row()
	Ui.table_tiles(
		{
			label: "Bench tiles",
			tile_size: { width: 96, height: 72 },
			height: Fixed(360),
			on_deselect: Handled(Signals.does([cells.page.selected.set(Nobody)])),
		},
		{
			table: cells.items.rows,
			view: { query: cells.page.query.signal(), plan: Bench.plan },
			tile: |key, item| Ui.tile(
				{ selected: selected.lift().select(), on_select: Signals.handle_by(key, |id, _| [cells.page.selected.set(Picked(id))]) },
				[Ui.text(item_label(key, item), {})],
			),
		},
	)
}

# ------------------------------------------------------- views and controls

## Every row shows its count only after it changed, as a badge is shown, and one
## of three words for it. Change one gives the first row another branch of each.
branches : () -> Elem(Signals.StoreRoot(_))
branches = || Ui.vstack(
	{ spacing: 2 },
	[
		rows(
			|key, item| Ui.hstack(
				{ spacing: 4 },
				[
					Ui.text(key.map(|id| "Row ${id.to_str()}"), {}),
					Signals.when(item.signal().map(|value| value > 0), || Ui.text(item_label(key, item), {}), Ui.empty),
					Signals.switch(
						item.signal().map(|value| value % 3),
						[0, 1, 2],
						|rest| Ui.text(
							match rest {
								0 => "none"
								1 => "one"
								_ => "two"
							},
							{},
						),
					),
				],
			),
		),
	],
)

retained_stacks : U64, U64 -> Elem(Signals.StoreRoot(_))
retained_stacks = |siblings, controls| {
	shown = cells.page.shown.signal()
	filter = cells.page.query.signal().map(|query| query.evens)
	groups = (0.U64).until(siblings).map(
		|group| {
			buttons = (0.U64).until(controls).map(
				|index|
					command("Group ${group.to_str()}, control ${index.to_str()}", []),
			).collect()
			if group == 0 {
				Ui.vstack({ spacing: 1 }, buttons)
			} else {
				Ui.vstack_s(
					filter.map(
						|even_only| Ui.VStackProps.{
							spacing: 1,
							visibility: if even_only and group % 2 == 1 {
								Hidden
							} else {
								Visible
							},
						},
					),
					buttons,
				)
			}
		},
	).collect()
	Ui.vstack(
		{ width: Fill, align: Fill },
		[
			Ui.vstack_s(
				shown.map(
					|visible| Ui.VStackProps.{
						visibility: if visible {
							Visible
						} else {
							Hidden
						},
						width: Fill,
						align: Fill,
					},
				),
				[
					Ui.text(cells.page.round.signal().map(|round| "Results ${round.to_str()}"), {}),
					Ui.scroll({ height: Fixed(320) }, Ui.vstack({ spacing: 1 }, groups)),
				],
			),
			Ui.hstack_s(
				shown.map(
					|visible| Ui.HStackProps.{
						visibility: if visible {
							Hidden
						} else {
							Visible
						},
					},
				),
				[Ui.text("Details", {})],
			),
		],
	)
}

## `depth` stacks, one inside the next. Change one writes the innermost
## text, and Change all also writes the text of every level.
nest : U64 -> Elem(Signals.StoreRoot(_))
nest = |depth| {
	innermost = Ui.text(cells.items.rows.signal().map(|table| Bench.label(0, table.get(0) ?? 0)), { overflow: Wrap, width: Fill })
	(0.U64).until(depth).fold(
		innermost,
		|inside, level| Ui.vstack({ spacing: 0 }, [inside, Ui.text(cells.page.round.signal().map(|round| if (round == 0) "." else "${level.to_str()}.${round.to_str()}"), {})]),
	)
}

## `count` texts in one block, of which one reads `round` and the others `text`.
## Change all writes `round`, so the engine must find its one reader among them.
readers : U64 -> Elem(Signals.StoreRoot(_))
readers = |count| Ui.vstack(
	{ spacing: 0 },
	[Ui.text(cells.page.round.signal().map(|round| "Round ${round.to_str()}"), { width: Fixed(200), height: Fixed(20) })]
		.concat(List.repeat(Ui.text(cells.page.text.signal(), { width: Fixed(20), height: Fixed(4) }), count)),
)

## The label's text is its own, so an edit costs what the editor costs. AppKit
## makes a view for each line in sight, so even the shortest text has to fill
## the editor's `height`.
long_text : U32, (U64 -> Str) -> Elem(Signals.StoreRoot(_))
long_text = |height, label| Ui.vstack(
	{ spacing: 4, width: Fixed(520) },
	[
		Ui.text(cells.page.round.signal().map(label), { width: Fixed(500), height: Fixed(40) }),
		Ui.text_area(cells.page.text.signal(), { label: "Bench text", on_input: Signals.handle(|typed| [cells.page.text.set(typed)]), width: Fixed(500), height: Fixed(height) }),
	],
)

## A label with room for its whole text, below one that changes alone.
wrapped_text : U64 -> Elem(Signals.StoreRoot(_))
wrapped_text = |size| Ui.vstack(
	{ spacing: 4 },
	[
		Ui.text(cells.items.rows.signal().map(|table| Bench.label(0, table.get(0) ?? 0)), {}),
		Ui.text(cells.page.round.signal().map(|round| Bench.prose(size + round)), { overflow: Wrap, width: Fixed(500) }),
	],
)

## Suggestions are one value, as they are when each key a person types asks
## for new ones.
combo : () -> Elem(Signals.StoreRoot(_))
combo = || Ui.combo_box(
	cells.page.text.signal(),
	{
		label: "Options",
		suggestions: cells.items.rows.signal().map(|table| table.to_list().map(|{ key, row }| Bench.label(key, row))),
		on_input: Signals.handle(|typed| [cells.page.text.set(typed)]),
	},
)

choices : () -> Elem(Signals.StoreRoot(_))
choices = || Ui.dropdown(
	cells.page.text.signal(),
	{
		label: "Options",
		choices: cells.items.rows.signal().map(|table| table.to_list().map(|{ key, row }| { key: key.to_str(), label: Bench.label(key, row) })),
		on_change: Signals.handle(|key| [cells.page.text.set(key)]),
	},
)

form_fields : () -> Elem(Signals.StoreRoot(_))
form_fields = || Ui.form(
	{ on_submit: Signals.does([]) },
	[
		Ui.form_grid(
			{},
			[
				rows(
					|key, item| Ui.form_row([
						Ui.text(key.map(|id| "Field ${id.to_str()}"), {}),
						Ui.text_field(
							item.signal().map(U64.to_str),
							{ label: key.map(|id| "Field ${id.to_str()}"), enabled: Signals.const(Bool.True), on_input: Signals.handle_by(key, |id, typed| [cells.items.rows.update(|table| table.update(id, |value| U64.from_str(typed) ?? value))]) },
						),
					]),
				),
			],
		),
	],
)

## `count` views of eight kinds, each made by its own call and not by the
## template of a row. Change one writes the text above them, and Change all a
## text, a checkbox and a slider in each group of eight. Toggle removes the
## views and makes them again.
mixed_views : U64 -> Elem(Signals.StoreRoot(_))
mixed_views = |count| {
	made = || Ui.vstack({ spacing: 2 }, (0.U64).until(count // 8).fold(List.with_capacity(count // 8), |groups, id| groups.append(view_group(id))))
	Ui.vstack(
		{ spacing: 4 },
		[
			Ui.text(cells.items.rows.signal().map(|table| Bench.label(0, table.get(0) ?? 0)), {}),
			Signals.when(cells.page.shown.signal(), made, || Ui.text("Views removed", {})),
		],
	)
}

view_group : U64 -> Elem(_)
view_group = |id| {
	name = id.to_str()
	round = cells.page.round.signal()
	Ui.hstack(
		{ spacing: 4 },
		[
			Ui.text(round.map(|n| "Group ${name}, round ${n.to_str()}"), {}),
			Ui.button(Signals.const("Press ${name}"), { on_press: Signals.does([]) }),
			Ui.checkbox(Signals.const("Keep ${name}"), { checked: round.map(|n| n % 2 == 1), on_change: Signals.does([]) }),
			Ui.text_field("", { label: Signals.const("Field ${name}"), on_input: Signals.does([]) }),
			Ui.slider(round.map(|n| (n % 10).to_i64_wrap()), { label: Signals.const("Slider ${name}"), range: Signals.const({ min: 0, max: 9 }), on_input: Signals.does([]), width: Fixed(100) }),
			Ui.image("star.fill", {}),
			Ui.box({ width: Fixed(12), height: Fixed(12) }, Ui.empty()),
		],
	)
}

## A cell turns hot under the pointer, and its own timer cools it. The
## latest entry's timer is the one that counts. A row's template must be an
## element, so the state sits inside a plain box.
cell : Signal(r, U64), State(r, U64) -> Elem(r)
cell = |_, item| {
	even = item.signal().map(|value| value % 2 == 0)
	Ui.box(
		{ fill: Clear, radius: 0, padding: Zero, width: Fixed(12), height: Fixed(12) },
		Signals.state(
			{ hot: Bool.False, entered: 0.U64 },
			|st| {
				now = st.signal()
				Ui.hover(
					{ on_hover: st.set_value(|v, inside| if (inside) { hot: Bool.True, entered: v.entered + 1 } else v) },
					Ui.box_s(
						now.map2(even.lift(), |v, plain| Ui.BoxProps.{ fill: if (v.hot) Orange else if (plain) ControlBackground else Blue, radius: 0, padding: Zero, width: Fixed(12), height: Fixed(12) }),
						Signals.watch_latest(
							now.map(|v| v.entered),
							|entered| if (entered == 0) [] else [Clock.timer(500)],
							st.on_result(|v, entered, _fired| if (v.entered == entered) { ..v, hot: Bool.False } else v),
						),
					),
				)
			},
		),
	)
}

# ---------------------------------------------------------- jobs and timers

## Open asks for one job an item. Each job reads its worker's prepared
## table and allocates scratch lists from it.
jobs : U64 -> Elem(Signals.StoreRoot(_))
jobs = |size| {
	questions = (0.U64).until(size).fold([], |all, n| all.append({ init: Value(n % 8), input: 500.U64 }))
	Worker.gather(
		churn,
		cells.page.open.signal().map(|open| if (open) questions else []),
		|gathered| Ui.text(
			gathered.map(
				|result| match result.all.answered() {
					Ok(sums) => if (sums.is_empty()) "None asked" else "All answered"
					Err(_) => "Waiting"
				},
			),
			{},
		),
	)
}

## Open asks for `size` jobs that do nothing, and each answer adds one to a
## number that one text shows. What the jobs cost beside that is their answers.
answers : U64 -> Elem(Signals.StoreRoot(_))
answers = |size| Ui.vstack(
	{ spacing: 4 },
	[
		Ui.text(cells.page.round.signal().map(|count| if (count == size) "All answered" else "Not all answered"), {}),
		Signals.watch_latest(
			cells.page.open.signal(),
			|open| if (open) List.repeat(echo.ask(1), size) else [],
			Signals.react(|_, _| [cells.page.round.update(|count| count + 1)]),
		),
	],
)

## "Draw" has a job make `size` samples and reduce them to two for each point of the chart.
## "Turn over" draws the same line upside down, which the page does alone.
chart_lines : U64 -> Elem(_)
chart_lines = |size| Signals.state(
	{ wanted: Bool.False, samples: [], sign: 1.F64 },
	|st| Ui.vstack(
		{ spacing: 4 },
		[
			Ui.button("Draw", { on_press: st.update(|now| { ..now, wanted: Bool.True }), size: Small }),
			Ui.button("Turn over", { on_press: st.update(|now| { ..now, sign: 0 - now.sign }), size: Small }),
			Signals.watch_latest(
				st.signal().map(|now| now.wanted),
				|wanted| if (wanted) [reduced.ask(size)] else [],
				st.on_result(|now, _, answer| { ..now, samples: answer ?? [] }),
			),
			Ui.text(st.signal().map(|now| if (now.samples.is_empty()) "Nothing drawn" else "Drawn"), {}),
			Charts.signals_view(
				st.signal().map(
					|{ samples, sign, .. }| Charts.lines({ label: "Bench lines", series: [{ name: "Load", samples: samples.map(|{ x, y }| { x, y: y * sign }) }] }) ?? crash "A bench line is reduced to 962 samples.",
				),
				{ width: Fixed(480), height: Fixed(320) },
			),
		],
	),
)

reduced : Worker.Task(U64, List(Charts.Sample), Worker.Never)
reduced = Worker.task({
	name: "bench/app/chart/reduce",
	run!: |count| Ok(Charts.reduce((0.U64).until(count).fold(List.with_capacity(count), |all, n| all.append({ x: n.to_f64(), y: (n * 7919 % 1009).to_f64() })), 480)),
})

Person : { id : Str, name : Str, group : Str, city : Str, note : Str }

persons : U64 -> List(Person)
persons = |count| (0.U64).until(count).fold(
	List.with_capacity(count),
	|all, n| all.append({ id: (10_000_000 + n).to_str(), name: "Person ${(n % 1000).to_str()}", group: "Friends", city: "Brisbane", note: "Met at the conference" }),
)

## "Send" gives a job a list of records, which the main thread encodes. "Fetch" has
## a job answer with one, which the main thread decodes.
payloads : U64 -> Elem(_)
payloads = |size| Signals.state(
	{ asked: Nothing, shown: "Nothing asked" },
	|st| {
		say = |count| if (count == size) "all arrived" else "not all arrived"
		Ui.vstack(
			{ spacing: 4 },
			[
				Ui.button("Send", { on_press: st.update(|now| { ..now, asked: Sending }), size: Small }),
				Ui.button("Fetch", { on_press: st.update(|now| { ..now, asked: Fetching }), size: Small }),
				Signals.watch_latest(
					st.signal().map(|now| now.asked == Sending),
					|sending| if (sending) [count_people.ask(persons(size))] else [],
					st.on_result(|now, _, answer| { ..now, shown: "Sent: ${say(answer ?? 0)}" }),
				),
				Signals.watch_latest(
					st.signal().map(|now| now.asked == Fetching),
					|fetching| if (fetching) [make_people.ask(size)] else [],
					st.on_result(|now, _, answer| { ..now, shown: "Fetched: ${say((answer ?? []).len())}" }),
				),
				Ui.text(st.signal().map(|{ shown, .. }| shown), {}),
			],
		)
	},
)

count_people : Worker.Task(List(Person), U64, Worker.Never)
count_people = Worker.task({ name: "bench/app/people/count", run!: |all| Ok(all.len()) })

make_people : Worker.Task(U64, List(Person), Worker.Never)
make_people = Worker.task({ name: "bench/app/people/make", run!: |count| Ok(persons(count)) })

max_inflight : U64
max_inflight = 4096

## All slots but one have a timer that never ends. "Post" posts `size` requests in
## one turn, so all but the first wait, and each answer frees the slot for one more.
## Each post is a number, because a copy of posts that take no memory requests none.
posts : U64 -> Elem(Signals.StoreRoot(_))
posts = |size| Ui.vstack(
	{ spacing: 4 },
	[
		Ui.button("Post", { on_press: Signals.does((0.U64).until(size).map(|n| cells.posts.post(n)).collect()), size: Small }),
		Ui.text(cells.page.round.signal().map(|count| if (count == size) "All answered" else "Not all answered"), {}),
		Signals.watch_latest(Signals.const({}), |_| List.repeat(Clock.timer(2_000_000_000), max_inflight - 1), Signals.ignore({})),
	],
)

senders : List(Signals.StoreSender(_))
senders = [
	cells.posts.sent_by(
		Signals.on_post(
			|_| [echo.ask(1)],
			Signals.react(|_, _| [cells.page.round.update(|count| count + 1)]),
		),
	),
]

## "Keep" gives the host the number of rows and a text of 4 KiB, which a question must
## not carry again, and the first question has a job make
## that many. "Ask" wants the next page of 100, whose rows look alike for any
## number of them. "Drop" lets the input and the rows go.
kept_rows : U64 -> Elem(_)
kept_rows = |size| Signals.state(
	{ kept: Dropped, page: 0.U64, shown: "Nothing kept" },
	|st| Ui.vstack(
		{ spacing: 4 },
		[
			Ui.button("Keep", { on_press: st.update(|now| { ..now, kept: Wanted }), size: Small }),
			Ui.button("Ask", { on_press: st.update(|now| { ..now, page: now.page + 1 }), size: Small }),
			Ui.button("Drop", { on_press: st.update(|_| { kept: Dropped, page: 0, shown: "Nothing kept" }), size: Small }),
			Signals.watch_latest(
				st.signal().map(|now| now.kept == Wanted),
				|wanted| if (wanted) [named_people.keep({ count: size, note: Str.repeat("Which people? ", 300) })] else [],
				st.on_result(
					|now, _, answer| match answer {
						Ok(kept) => { ..now, kept: Here(kept), shown: "Kept" }
						Err(problem) => { ..now, shown: Str.inspect(problem) }
					},
				),
			),
			Signals.watch_latest(
				st.signal().map(|{ kept, page, .. }| { kept, page }),
				|{ kept, page }| match kept {
					Here(input) if page > 0 => [page_of_people.ask({ init: Kept(input), input: page - 1 })]
					_ => []
				},
				st.on_result(
					|now, { page, .. }, answer| match answer {
						Ok(found) => { ..now, shown: "Page ${page.to_str()} has ${found.len().to_str()} rows, the first ${found.first() ?? "missing"}" }
						Err(problem) => { ..now, shown: Str.inspect(problem) }
					},
				),
			),
			Ui.text(st.signal().map(|{ shown, .. }| shown), {}),
		],
	),
)

named_people : Worker.Preparation({ count : U64, note : Str }, List(Str), Worker.Never)
named_people = Worker.preparation({
	name: "bench/app/people",
	prepare!: |{ count, .. }| Ok((0.U64).until(count).fold(List.with_capacity(count), |all, n| all.append("Person ${(n % 1000).to_str()}"))),
})

page_of_people : Worker.PreparedTask({ count : U64, note : Str }, List(Str), U64, List(Str), Worker.Never)
page_of_people = named_people.task({ name: "bench/app/people/page", run!: |all, page| Ok(all.sublist({ start: page * 100, len: 100 })) })

## Open asks for six jobs without an end and then for `size` short ones. The next
## press of it stops those that are left.
behind : U64 -> Elem(Signals.StoreRoot(_))
behind = |size| Ui.vstack(
	{ spacing: 4 },
	[
		Ui.text(cells.page.round.signal().map(|count| if (count == size) "All answered" else "Not all answered"), {}),
		Signals.watch_latest(
			cells.page.open.signal(),
			|open| if (open) List.repeat(endless.ask(2), 6).concat(List.repeat(echo.ask(1), size)) else [],
			Signals.react(|_, _| [cells.page.round.update(|count| count + 1)]),
		),
	],
)

endless : Worker.Task(U64, U64, Worker.Never)
endless = Worker.task({
	name: "bench/app/endless",
	run!: |start| {
		var $n = start
		while $n != 1 {
			$n = if ($n > 1_000) 2 else $n + 1
		}
		Ok($n)
	},
})

echo : Worker.Task(U64, U64, Worker.Never)
echo = Worker.task({ name: "bench/app/echo", run!: |n| Ok(n) })

## Open asks for these streams. Each sends its updates as fast as it can, and one
## more a minute later, and ends after another. The text shows how many updates came in all.
streams : List({ stream : U64, updates : U64 }) -> Elem(Signals.StoreRoot(_))
streams = |feeds| {
	wanted = feeds.fold(0, |sum, { updates, .. }| sum + updates)
	Ui.vstack(
		{ spacing: 4 },
		[
			Ui.text(
				cells.page.round.signal().map(
					|count| if (count < wanted) "Not all came" else if (count == wanted) "All came" else if (count == wanted + feeds.len()) "One more came of each" else "Some more came",
				),
				{},
			),
			Signals.watch_latest(
				cells.page.open.signal(),
				|open| if (open) feeds.map(|wanted_feed| feed.ask(wanted_feed)) else [],
				Signals.react(
					|_, answer| match answer {
						Ok(Updates(updates)) => [cells.page.round.update(|count| count + updates.len())]
						_ => []
					},
				),
			),
		],
	)
}

feed : Worker.StreamTask({ stream : U64, updates : U64 }, U64, Worker.Never)
feed = Worker.stream({
	name: "bench/app/feed",
	run!: |{ stream: _, updates }| Ok(
		Stream.custom(
			0.U64,
			Ok(updates + 1),
			|n| {
				_waited = if (n >= updates) System.sleep!(60_000) else Ok({})
				if (n > updates) Err(NoMore) else Ok((Ok(n), n + 1))
			},
		),
	),
})

## Open asks for these jobs. Each says `each` times how far it has come. The first text
## shows the quarter that the last report was from, and the second when all have answered.
reports : { count : U64, each : U64 } -> Elem(_)
reports = |{ count, each }| Signals.state(
	{ quarter: 0.U64, answered: 0.U64 },
	|st| Ui.vstack(
		{ spacing: 4 },
		[
			Ui.text(st.signal().map(|now| "Quarter ${now.quarter.to_str()}"), {}),
			Ui.text(st.signal().map(|now| if (now.answered == count) "All answered" else "Not all answered"), {}),
			Signals.watch_latest(
				cells.page.open.signal(),
				|open| if (open) List.repeat(reporter.ask(each), count) else [],
				st.on_result(|now, _, _| { ..now, answered: now.answered + 1 })
					.with_progress({ every_ms: 100 }, st.on_progress(|now, _, { done, .. }| { ..now, quarter: done * 4 // each })),
			),
		],
	),
)

## Makes a quarter of its reports and sleeps, three times, and ends after the last quarter.
reporter : Worker.Task(U64, {}, Worker.Never)
reporter = Worker.task({
	name: "bench/app/reporter",
	run!: |each| {
		for done in (1.U64).to(each) {
			Worker.report_progress!({ done, total: Known(each) })
			if done % (each // 4) == 0 and done < each {
				_ = System.sleep!(100)
			}
		}
		Ok({})
	},
})

cache : Worker.Preparation(U64, List(U64), Worker.Never)
cache = Worker.preparation({
	name: "bench/app/cache",
	prepare!: |shard| Ok((0.U64).until(32768).fold(List.with_capacity(32768), |table, i| table.append(i + shard))),
})

churn : Worker.PreparedTask(U64, List(U64), U64, U64, Worker.Never)
churn = cache.task({ name: "bench/app/churn", run!: |table, iterations| Ok(work(table, iterations)) })

## One job makes this many blocks and has them all live at once. Both tasks run
## the same function, one under a limit.
memory : [Limited, Free], U64 -> Elem(Signals.StoreRoot(_))
memory = |limit, size| {
	asked = match limit {
		Limited => allocate.ask(size)
		Free => allocate_free.ask(size)
	}
	Ui.vstack(
		{ spacing: 4 },
		[
			Signals.watch_latest(
				cells.page.open.signal(),
				|open| if (open) [asked] else [],
				Signals.react(|_, answer| [cells.page.text.set(if (answer == Ok(size)) "All made" else "No answer: ${Str.inspect(answer)}")]),
			),
			Ui.text(cells.page.text.signal(), {}),
		],
	)
}

allocate : Worker.Task(U64, U64, Worker.Never)
allocate = Worker.task({ name: "bench/app/allocate", run!: |count| Ok(blocks(count)), memory_limit: Mib(64) })

allocate_free : Worker.Task(U64, U64, Worker.Never)
allocate_free = Worker.task({ name: "bench/app/allocate-free", run!: |count| Ok(blocks(count)) })

blocks : U64 -> U64
blocks = |count| (0.U64).until(count).fold(List.with_capacity(count), |all, n| all.append([n])).keep_if(|block| block.len() == 1).len()

## A job reads the clock `size` times and draws `size` random bytes.
clocks : U64 -> Elem(Signals.StoreRoot(_))
clocks = |size| Ui.vstack(
	{ spacing: 4 },
	[
		command("Read", [cells.page.round.update(|round| round + 1)]),
		Signals.watch_latest(
			cells.page.round.signal(),
			|round| if (round == 0) [] else [read_clocks.ask(size)],
			Signals.react(
				|_, answer| [
					cells.page.text.set(
						match answer {
							Ok(every) => if (every) "Read every time" else "A read failed"
							Err(problem) => Str.inspect(problem)
						},
					),
				],
			),
		),
		Ui.text(cells.page.text.signal(), {}),
	],
)

read_clocks : Worker.Task(U64, Bool, Worker.Never)
read_clocks = Worker.task({
	name: "bench/app/read-clocks",
	run!: |count| {
		var $read = 0.U64
		for _ in (0.U64).until(count) {
			if System.mark_time!().is_ok() {
				$read = $read + 1
			}
		}
		drawn = System.draw_random_bytes!(count).map_ok(List.len)
		Ok($read == count and drawn == Ok(count))
	},
})

## The first press has a job build half as many files as `size`, and answer with
## each twice. The page then holds them. Each later one sends them all to a job,
## which sends them all back.
handles : U64 -> Elem(Signals.StoreRoot(_))
handles = |size| Ui.vstack(
	{ spacing: 4 },
	[
		Ui.button("Send", { enabled: Signals.const(Bool.True), on_press: Signals.handle_by(cells.handles.held.signal(), |held, _| [cells.handles.asked.update(|asked| { round: asked.round + 1, files: held })]) }),
		Signals.watch_latest(
			cells.handles.asked.signal(),
			|{ round, files }| if (round == 0) [] else if (files.is_empty()) [make_files.ask(size)] else [return_files.ask(files)],
			Signals.react(
				|_, answer| match answer {
					Ok(files) => [cells.handles.held.set(files), cells.page.round.update(|round| round + 1)]
					Err(problem) => [cells.page.text.set("No answer: ${Str.inspect(problem)}")]
				},
			),
		),
		Ui.text(cells.page.round.signal().map(|round| "Files came ${round.to_str()} times"), {}),
		Ui.text(cells.handles.held.signal().map(|held| held.first().map_ok(|file| file.name()) ?? "No files"), {}),
		Ui.text(cells.page.text.signal(), {}),
	],
)

make_files : Worker.Task(U64, List(File), [Unwritable])
make_files = Worker.task({
	name: "bench/app/make-files",
	run!: |count| {
		# A job holds 64 handles, and takes two for each file it builds.
		var $files = []
		for _ in (0.U64).until((count + 1) // 2) {
			out = Files.build!({ name: "file.txt" })
			out.append!("Bench".to_utf8()).map_err(|_| Unwritable)?
			$files = $files.append(out.finish!())
		}
		Ok($files.concat($files).take_first(count))
	},
})

return_files : Worker.Task(List(File), List(File), [Unwritable])
return_files = Worker.task({ name: "bench/app/return-files", run!: |files| Ok(files) })

# ------------------------------------------------------------- connections

## "Open" starts the jobs that talk to the server of the checks
## (tests/tool/tcp_server.zig). A wait has a job for each connection, and one that
## only computes beside them.
connections : Bench.TcpWay, U64 -> Elem(Signals.StoreRoot(_))
connections = |way, size| {
	jobs_wanted = if (way == Waiting) size else 1
	Ui.vstack(
		{ spacing: 4 },
		[
			Ui.text(cells.page.round.signal().map2(cells.page.text.signal(), |count, problem| if (!problem.is_empty()) problem else if (count == jobs_wanted) "All answered" else "Not all answered"), {}),
			Signals.watch_latest(
				cells.page.open.signal(),
				|open| if (!open) [] else (0.U64).until(jobs_wanted).map(|job| talk.ask({ way, size, job })).collect(),
				Signals.react(
					|_, answer| match answer {
						Ok(_) => [cells.page.round.update(|count| count + 1)]
						Err(problem) => [cells.page.text.set(Str.inspect(problem))]
					},
				),
			),
			Signals.watch_latest(cells.page.open.signal(), |open| if (open and way == Waiting) [echo.ask(1)] else [], Signals.react(|_, _| [])),
		],
	)
}

TcpProblem : [Connect(Tcp.ConnectError), Talk(Tcp.IoError), Line(Tcp.LineError)]

## The answer is how many bytes the job read.
talk : Worker.Task({ way : Bench.TcpWay, size : U64, job : U64 }, U64, TcpProblem)
talk = Worker.task({
	name: "bench/app/talk",
	run!: |{ way, size, job }| match way {
		Reading => {
			# A piece goes in one packet of the loopback network, so it comes in one receive.
			connection = connected!("pieces ${size.to_str()} 16000")?
			var $read = 0.U64
			for! chunk in connection.chunks() {
				$read = $read + (chunk ? |problem| Talk(problem)).len()
				if $read % 16_000 == 0 or $read == size {
					connection.write!(['.']) ? |problem| Talk(problem)
				}
			}
			Ok($read)
		}
		Writing => {
			connection = connected!("sink ${size.to_str()}")?
			connection.write!(List.repeat('.', size)) ? |problem| Talk(problem)
			Ok((connection.read!(1) ? |problem| Talk(problem)).len())
		}
		Lines({ bytes, part }) => {
			connection = connected!("lines ${size.to_str()} ${bytes.to_str()} ${part.to_str()}")?
			var $read = 0.U64
			for! line in connection.lines() {
				$read = $read + (line ? |problem| Line(problem)).count_utf8_bytes() + 1
			}
			Ok($read)
		}
		Waiting => {
			connection = connected_to!(job, "gather ${size.to_str()}")?
			Ok((connection.read!(1) ? |problem| Talk(problem)).len())
		}
		Full => {
			var $open = List.with_capacity(size)
			for _ in (0.U64).until(size) {
				connection = connected_to!($open.len(), "flood ${size.to_str()}")?
				_ = connection.read!(1) ? |problem| Talk(problem)
				$open = $open.append(connection)
			}
			# It answers when no flood can send more.
			sent = connected!("sent ${size.to_str()}")?
			_ = sent.read!(32) ? |problem| Talk(problem)
			var $read = 0.U64
			for connection in $open {
				$read = $read + (connection.read!(1) ? |problem| Talk(problem)).len()
			}
			Ok($read)
		}
	},
})

connected! : Str => Try(Tcp.Connection, TcpProblem)
connected! = |line| connected_to!(0, line)

## The server has 16 ports. macOS opens each further connection to one port more
## slowly, and one that gave up would leave the jobs that wait for it waiting.
connected_to! : U64, Str => Try(Tcp.Connection, TcpProblem)
connected_to! = |number, line| {
	port = 47_017 + (number % 16).to_u16_wrap()
	connection = Tcp.connect!({ host: "127.0.0.1", port, connect_timeout: Ms(30_000) }) ? |problem| Connect(problem)
	connection.write!("${line}\n".to_utf8()) ? |problem| Talk(problem)
	Ok(connection)
}

# --------------------------------------------------------------- programs

## "Open" starts a job that reads what a program writes as fast as it can.
program_lines : U64 -> Elem(Signals.StoreRoot(_))
program_lines = |size| Ui.vstack(
	{ spacing: 4 },
	[
		Ui.text(cells.page.text.signal(), {}),
		Signals.watch_latest(
			cells.page.open.signal(),
			|open| if (open) [count_lines.ask(size)] else [],
			Signals.react(|_, answer| [cells.page.text.set(if (answer == Ok(size)) "All read" else Str.inspect(answer))]),
		),
	],
)

count_lines : Worker.Task(U64, U64, [Start(Cmd.RunError), Line(Cmd.LineError)])
count_lines = Worker.task({
	name: "bench/app/count-lines",
	run!: |size| {
		program = Cmd.new("/usr/bin/seq").args([size.to_str()]).spawn!() ? |problem| Start(problem)
		var $count = 0.U64
		for! line in program.stdout_lines() {
			_ = line ? |problem| Line(problem)
			$count = $count + 1
		}
		Ok($count)
	},
})

# --------------------------------------------------------------- databases

## "Fill" makes the database, and "Ask" asks it, each in a job that opens it
## for itself. The page gets only a count, so what a step costs is the job's.
database : Bench.Grows, U64 -> Elem(Signals.StoreRoot(_))
database = |grows, size| Ui.vstack(
	{ spacing: 4 },
	[
		command("Fill", [cells.asked_database.set(Filling)]),
		if (grows == InTurns) kept_database(size) else command("Ask", [cells.asked_database.set(Asking)]),
		Signals.watch_latest(
			cells.asked_database.signal(),
			|step| match step {
				NoStep => []
				Filling => [fill.ask(if (grows == InTable) size else 1_000)]
				Asking => if (grows == InAnswer) [] else [ask_database.ask({ grows, size })]
			},
			Signals.react(
				|_, answer| [
					cells.page.text.set(
						match answer {
							Ok(count) => "Answered ${count.to_str()}"
							Err(problem) => Str.inspect(problem)
						},
					),
				],
			),
		),
		Signals.watch_latest(
			cells.asked_database.signal(),
			|step| if (step == Asking and grows == InAnswer) [answer_rows.ask(size)] else [],
			Signals.react(
				|_, answer| [
					cells.page.text.set(
						match answer {
							Ok(shown) => "Answered ${shown.len().to_str()} rows"
							Err(problem) => Str.inspect(problem)
						},
					),
				],
			),
		),
		Ui.text(cells.page.text.signal(), {}),
	],
)

KeptDatabase : { db : [Nowhere, Here(Sqlite.Db)], left : U64 }

## The database that the page keeps, and how many questions are left. Each answer
## brings the database back and asks the next one.
kept_database : U64 -> Elem(_)
kept_database = |size| Signals.state(
	{ kept: { db: Nowhere, left: 0.U64 }, said: "" },
	|st| Ui.vstack(
		{ spacing: 4 },
		[
			Ui.button("Ask", { on_press: st.update(|now| { ..now, kept: { db: Nowhere, left: size } }), size: Small }),
			Signals.watch_latest(
				st.signal().map(|{ kept, .. }| kept),
				|kept| if (kept.left == 0) [] else [ask_kept.ask(kept)],
				st.on_result(
					|now, _, answer| match answer {
						Ok(kept) => { kept, said: "${kept.left.to_str()} questions left" }
						Err(problem) => { ..now, said: Str.inspect(problem) }
					},
				),
			),
			Ui.text(st.signal().map(|{ said, .. }| said), {}),
		],
	),
)

ask_kept : Worker.Task(KeptDatabase, KeptDatabase, DatabaseProblem)
ask_kept = Worker.task({
	name: "bench/app/ask-kept",
	run!: |{ db: kept, left }| {
		db = match kept {
			Here(open) => open
			Nowhere => Sqlite.open_app_db!({ name: "bench" }) ? |problem| Open(problem)
		}
		_ = db.query!({ sql: "SELECT name FROM people WHERE id = ?1", params: [Int(left.to_i64_wrap())] }) ? |problem| Query(problem)
		Ok({ db: Here(db), left: left - 1 })
	},
})

## A list over rows that stay in the database, as Contacts has. A question puts
## the order of its rows in a temporary table, and a scroll asks for a page of it.
database_book : U64 -> Elem(_)
database_book = |size| Signals.state(
	{ ask: Rest, db: Nowhere, shown: { version: 0, total: 0, start: 0, rows: [], company: "", companies: [] }, said: "" },
	|st| Ui.vstack(
		{ spacing: 4 },
		[
			Ui.button("Fill", { on_press: st.update(|book| ask_for(book, Fill(size))), size: Small }),
			Ui.button("Edit", { on_press: st.update(|book| ask_for(book, Edit(size // 2))), size: Small }),
			Ui.button("Choose company", { on_press: st.update(|book| ask_for(book, Choose("Company 0000002"))), size: Small }),
			Ui.button("Change company", { on_press: st.update(|book| ask_for(book, Move(size // 2))), size: Small }),
			Ui.list(
				{ label: "Companies", width: Fixed(420), height: Fixed(100) },
				Signals.each(
					st.signal().map(|{ shown: { companies, .. }, .. }| Signals.Rows.distinct(companies, |{ name, .. }| name)),
					|line| Ui.row({ selected: Signals.const(Unselected), on_select: Signals.does([]) }, [Ui.text(line.item().map(|{ name, people }| "${name}: ${people.to_str()}"), {})]),
				),
			),
			Ui.paged_list(
				{ label: "Book", width: Fixed(420), height: Fixed(300) },
				{
					page: st.signal().map(|{ shown: { version, total, start, rows: held, .. }, .. }| { question: {}, version, total, start, rows: held }),
					key: |{ id, .. }| id.to_str(),
					on_window: st.set_value(|book, window| ask_for(book, See(window))),
				},
				|entry| Ui.table_row({}, [Ui.text(entry.item().map(|{ name, .. }| name), {})]),
			),
			Signals.watch_latest(
				st.signal().map(|{ ask, .. }| ask),
				|ask| match ask {
					Rest => []
					Ask(asked) => [ask_book.ask(asked)]
				},
				st.on_result(
					|book, _, answer| match answer {
						Ok({ db, shown }) => { ask: Rest, db: Here(db), shown, said: "Answered" }
						Err(problem) => { ..book, said: Str.inspect(problem) }
					},
				),
			),
			Ui.text(st.signal().map(|{ said, .. }| said), {}),
		],
	),
)

BookState : { ask : [Rest, Ask(BookAsk)], db : [Nowhere, Here(Sqlite.Db)], shown : BookPage, said : Str }

ask_for : BookState, BookStep -> BookState
ask_for = |book, step| { ..book, db: Nowhere, ask: Ask({ db: book.db, step, shown: { ..book.shown, rows: [] } }) }

BookStep : [Fill(U64), Edit(U64), Choose(Str), Move(U64), See(Signals.Window)]

## `company` is the chosen one, or empty for all of them.
BookPage : { version : U64, total : U64, start : U64, rows : List({ id : U64, name : Str }), company : Str, companies : List({ name : Str, people : U64 }) }

BookAsk : { db : [Nowhere, Here(Sqlite.Db)], step : BookStep, shown : BookPage }

ask_book : Worker.Task(BookAsk, { db : Sqlite.Db, shown : BookPage }, DatabaseProblem)
ask_book = Worker.task({
	name: "bench/app/ask-book",
	run!: |{ db: kept, step, shown }| {
		db = match kept {
			Here(open) => open
			Nowhere => Sqlite.open_app_db!({ name: "bench" }) ? |problem| Open(problem)
		}
		page = answer_book!(db, step, shown) ? |problem| Query(problem)
		Ok({ db, shown: page })
	},
})

answer_book! : Sqlite.Db, BookStep, BookPage => Try(BookPage, Sqlite.QueryError)
answer_book! = |db, step, shown| {
	now = match step {
		Fill(count) => {
			_ = db.execute!({ sql: "CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL, company TEXT NOT NULL)" })?
			_ = db.execute!({ sql: "CREATE INDEX people_company ON people (company)" })?
			_ = db.execute!({ sql: "CREATE INDEX people_name ON people (name)" })?
			_ = db.execute!({ sql: "CREATE TEMP TABLE shown (place INTEGER PRIMARY KEY, person INTEGER NOT NULL)" })?
			_ = db.execute!({ sql: "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1) INSERT INTO people SELECT i, printf('Person %07d', i), printf('Company %07d', (i + 2) / 3) FROM n", params: [Int(count.to_i64_wrap())] })?
			count_companies!(db, put_in_order!(db, shown)?)?
		}
		Edit(id) => {
			_ = db.execute!({ sql: "UPDATE people SET name = 'A new name' WHERE id = ?1", params: [Int(id.to_i64_wrap())] })?
			put_in_order!(db, shown)?
		}
		Choose(company) => count_companies!(db, put_in_order!(db, { ..shown, company, start: 0 })?)?
		Move(id) => {
			_ = db.execute!({ sql: "UPDATE people SET company = 'Company 0000002' WHERE id = ?1", params: [Int(id.to_i64_wrap())] })?
			count_companies!(db, put_in_order!(db, shown)?)?
		}
		See({ start, .. }) => { ..shown, start }
	}
	count = match step {
		See(window) => window.count
		_ => 100
	}
	found = db.query!({ sql: "SELECT person, name FROM shown JOIN people ON id = person WHERE place >= ?1 ORDER BY place LIMIT ?2", params: [Int(now.start.to_i64_wrap()), Int(count.to_i64_wrap())] })?
	held = found.rows.to_list().fold(
		[],
		|all, cells_of| match cells_of {
			[Int(id), Text(name)] => all.append({ id: id.to_u64_wrap(), name })
			_ => all
		},
	)
	Ok({ ..now, rows: held })
}

put_in_order! : Sqlite.Db, BookPage => Try(BookPage, Sqlite.QueryError)
put_in_order! = |db, shown| {
	_ = db.execute!({ sql: "DELETE FROM shown" })?
	made = db.execute!({ sql: "INSERT INTO shown SELECT row_number() OVER (ORDER BY name, id) - 1, id FROM people WHERE ?1 = '' OR company = ?1", params: [Text(shown.company)] })?
	Ok({ ..shown, version: shown.version + 1, total: made.rows_affected })
}

## The hundred companies with the most people, as a sidebar shows them.
count_companies! : Sqlite.Db, BookPage => Try(BookPage, Sqlite.QueryError)
count_companies! = |db, shown| {
	found = db.query!({ sql: "SELECT company, count(*) AS people FROM people GROUP BY company ORDER BY people DESC, company LIMIT 100" })?
	companies = found.rows.to_list().fold(
		[],
		|all, cells_of| match cells_of {
			[Text(name), Int(people)] => all.append({ name, people: people.to_u64_wrap() })
			_ => all
		},
	)
	Ok({ ..shown, companies })
}

DatabaseProblem : [Open(Sqlite.OpenError), Query(Sqlite.QueryError)]

fill : Worker.Task(U64, U64, DatabaseProblem)
fill = Worker.task({
	name: "bench/app/fill",
	run!: |count| {
		db = Sqlite.open_app_db!({ name: "bench" }) ? |problem| Open(problem)
		_ = db.execute!({ sql: "CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL)" }) ? |problem| Query(problem)
		made = db.execute!({ sql: "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1) INSERT INTO people SELECT i, 'Person ' || i FROM n", params: [Int(count.to_i64_wrap())] }) ? |problem| Query(problem)
		Ok(made.rows_affected)
	},
})

## The rows that a window shows go to the page.
answer_rows : Worker.Task(U64, Sqlite.Rows, DatabaseProblem)
answer_rows = Worker.task({
	name: "bench/app/answer-rows",
	run!: |count| {
		db = Sqlite.open_app_db!({ name: "bench" }) ? |problem| Open(problem)
		found = db.query!({ sql: "SELECT id, name, id / 3.0, name, id FROM people LIMIT ?1", params: [Int(count.to_i64_wrap())] }) ? |problem| Query(problem)
		Ok(found.rows)
	},
})

## The answer is how many rows, cells, bytes, statements or databases it had.
ask_database : Worker.Task({ grows : Bench.Grows, size : U64 }, U64, DatabaseProblem)
ask_database = Worker.task({
	name: "bench/app/ask-database",
	run!: |{ grows, size }| match grows {
		InJob => {
			var $open = []
			for _ in (0.U64).until(size) {
				db = Sqlite.open_memory!() ? |problem| Open(problem)
				_ = db.query!({ sql: "SELECT 1" }) ? |problem| Query(problem)
				$open = $open.append(db)
			}
			Ok($open.len())
		}
		_ => {
			db = Sqlite.open_app_db!({ name: "bench" }) ? |problem| Open(problem)
			ask_open!(db, grows, size).map_err(|problem| Query(problem))
		}
	},
})

ask_open! : Sqlite.Db, Bench.Grows, U64 => Try(U64, Sqlite.QueryError)
ask_open! = |db, grows, size| match grows {
	# Three pages of a hundred: the first, the middle one and the last.
	InTable => {
		var $rows = 0.U64
		for after in [0, size // 2, size - 100] {
			page = db.query!({ sql: "SELECT id, name FROM people WHERE id > ?1 ORDER BY id LIMIT 100", params: [Int(after.to_i64_wrap())] })?
			$rows = $rows + page.rows.len()
		}
		Ok($rows)
	}
	InResult => Ok(db.query!({ sql: "SELECT a.id, a.name FROM people AS a, people AS b LIMIT ?1", params: [Int(size.to_i64_wrap())], max_rows: 100_000 })?.rows.len())
	InRow => {
		columns = Str.join_with((1.U64).until(size + 1).fold([], |names, n| names.append("id AS c${n.to_str()}")), ", ")
		found = db.query!({ sql: "SELECT ${columns} FROM people LIMIT 100" })?
		Ok(found.rows.to_list().fold(0, |sum, row| sum + row.len()))
	}
	InCell => {
		found = db.query!({ sql: "SELECT ?1, zeroblob(?2)", params: [Text(Str.repeat("a", size)), Int(size.to_i64_wrap())] })?
		Ok(
			found.rows.to_list().fold(
				0,
				|sum, row| row.fold(
					sum,
					|bytes, value| match value {
						Text(text) => bytes + text.count_utf8_bytes()
						Blob(blob) => bytes + blob.len()
						_ => bytes
					},
				),
			),
		)
	}
	# A stream that a write meets, so half of it comes from a file.
	InStream => {
		var $rows = 0.U64
		for! item in db.rows({ sql: "SELECT a.id, a.name FROM people AS a, people AS b LIMIT ?1", params: [Int(size.to_i64_wrap())] }) {
			_ = item?
			$rows = $rows + 1
			if $rows == size // 2 {
				_ = db.execute!({ sql: "UPDATE people SET name = 'Someone' WHERE id = 1" })?
			}
		}
		Ok($rows)
	}
	InWrite => {
		people = (0.U64).until(size).map(|n| [Int((n + 1_000_000).to_i64_wrap()), Text("A new person")])
		Ok(db.execute_each!({ sql: "INSERT INTO people VALUES (?1, ?2)", rows: people })?.rows_affected)
	}
	InSession | InAnswer | InJob | InTurns => {
		for n in (0.U64).until(size) {
			_ = db.query!({ sql: "SELECT name FROM people WHERE id = ?1", params: [Int(n.to_i64_wrap())] })?
		}
		Ok(size)
	}
}

# ------------------------------------------------------------------- files

## Files that a person gives, up to the 4,096 a page can hold. The page shows
## only how many, so what a step costs is the cost of their handles.
held_files : U64 -> Elem(Signals.StoreRoot(_))
held_files = |size| Ui.vstack(
	{ spacing: 4 },
	[
		Ui.file_button("Hold files…", { on_files: Signals.handle(|given| [cells.files.pile.update(|pile| with_files(pile, given))]), selection: MultipleFiles }),
		Ui.paste_files({ on_files: Signals.handle(|given| [cells.files.pile.update(|pile| with_files(pile, given))]), pictures: Take }),
		Ui.drop_zone({ on_drop: Signals.handle(|given| [cells.files.pile.update(|pile| with_files(pile, given))]) }, Ui.text("Drop files", {})),
		Ui.button("Read one", { enabled: Signals.const(Bool.True), on_press: Signals.handle_by(cells.files.pile.signal(), |pile, _| [cells.files.reading.set(last_of(pile))]) }),
		digested_files(size),
		picked_files(size),
		command("Release one", [cells.files.pile.update(without_last)]),
		command("Release all", [cells.files.pile.set(no_files)]),
		Signals.watch_changes(
			cells.files.reading.signal(),
			|wanted| match wanted {
				ReadIt(file) => [read_whole.ask(file)]
				NoFile => []
			},
			Signals.react(
				|_, result| match result {
					Ok(bytes) => [cells.page.text.set("${bytes.to_str()} bytes")]
					Err(_) => [cells.page.text.set("Unreadable")]
				},
			),
		),
		Ui.text(cells.page.text.signal(), {}),
		Ui.text(cells.files.pile.signal().map(|pile| Bench.held_text(pile.count, size)), {}),
		Ui.text(cells.files.pile.signal().map(|pile| "${pile.refused.to_str()} refused"), {}),
	],
)

## The digests of every file that a person gives, in one request.
digested_files = |size| Signals.state(
	{ asking: [], digested: 0.U64 },
	|st| Ui.hstack(
		{},
		[
			Ui.file_button("Digest files…", { on_files: st.set_value(|now, given| { ..now, asking: given.files }), selection: MultipleFiles }),
			Signals.watch_changes(
				st.signal().map(|{ asking, .. }| asking),
				|files| [Files.sha256(files)],
				st.on_result(
					|now, _, answer| match answer {
						Ok(results) => { ..now, digested: now.digested + results.count_if(|result| result.digest.is_ok()) }
						Err(Refused) => now
					},
				),
			),
			Ui.text(st.signal().map(|{ digested, .. }| if (digested == size) "All digested" else "Not all digested"), {}),
		],
	),
)

## The files that a person chooses in the panel of a request.
picked_files = |size| Signals.state(
	{ round: 0.U64, pile: no_files },
	|st| Ui.hstack(
		{},
		[
			Ui.button("Pick files…", { on_press: st.update(|now| { ..now, round: now.round + 1 }) }),
			Signals.watch_changes(
				st.signal().map(|{ round, .. }| round),
				|_| [Files.pick_files({ selection: MultipleFiles })],
				st.on_result(
					|now, _, answer| match answer {
						Ok(PickedFiles(given)) => { ..now, pile: with_files(now.pile, given) }
						_ => now
					},
				),
			),
			Ui.text(st.signal().map(|{ pile, .. }| if (pile.count == size) "All picked" else if (pile.count > size) "One more picked" else "Not all picked"), {}),
		],
	),
)

## What a page of stored files keeps, in the scenario and not in the store. A
## cell of the store makes every write of every scenario dearer.
Stored : { round : U64, built : [NoFile, ReadIt(File)], storing : [NoFile, ReadIt(File)], leaving : [NoFile, ReadIt(File)], stored : U64, said : Str }

nothing_stored : Stored
nothing_stored = { round: 0, built: NoFile, storing: NoFile, leaving: NoFile, stored: 0, said: "" }

## The button that has a job build a file of so many blocks, and its answer.
build_button = |st, blocks_wanted| Ui.hstack(
	{},
	[
		Ui.button("Build", { on_press: st.update(|now| { ..now, round: now.round + 1 }), size: Small }),
		Signals.watch_changes(
			st.signal().map(|{ round, .. }| round),
			|_| [build_file.ask(blocks_wanted)],
			st.on_result(
				|now, _, answer| match answer {
					Ok(file) => { ..now, built: ReadIt(file), said: "Built" }
					Err(_) => { ..now, said: "Not built" }
				},
			),
		),
	],
)

## A job builds a file of `size` blocks, and the page then stores it, whole or
## without its first byte, or saves it. Only a whole file can be cloned.
stored_file : U64 -> Elem(Signals.StoreRoot(_))
stored_file = |size| Signals.state(
	nothing_stored,
	|st| Ui.vstack(
		{ spacing: 4 },
		[
			build_button(st, size),
			Ui.button("Store", { on_press: st.update(|now| { ..now, storing: now.built }) }),
			Ui.button("Store a part", { on_press: st.update(|now| { ..now, storing: rest_of(now.built), said: "Storing a part" }) }),
			Ui.button("Save", { on_press: st.update(|now| { ..now, leaving: now.built }) }),
			Signals.watch_changes(
				st.signal().map(|{ leaving, .. }| leaving),
				|wanted| match wanted {
					ReadIt(file) => [Files.save_file(file, { suggested_name: file.name() })]
					NoFile => []
				},
				st.on_result(|now, _, answer| { ..now, said: if (answer.is_ok()) "Saved" else "Not saved" }),
			),
			Signals.watch_changes(
				st.signal().map(|{ storing, .. }| storing),
				|wanted| match wanted {
					ReadIt(file) => [Files.store("built.bin", file)]
					NoFile => []
				},
				st.on_result(|now, _, answer| { ..now, said: if (answer.is_ok()) "Stored" else "Not stored" }),
			),
			Ui.text(st.signal().map(|{ said, .. }| said), {}),
		],
	),
)

Copies : { round : U64, built : [NoFile, ReadIt(File)], held : List(File), words : Str, pasted : Str, picture : [NoFile, ReadIt(File)], files : List(File), said : Str }

nothing_copied : Copies
nothing_copied = { round: 0, built: NoFile, held: [], words: "", pasted: "", picture: NoFile, files: [], said: "" }

## A text of `size` times 4 KiB, a picture of `size` times 64 KiB that a job builds, and
## `size` files that a person gives.
# TODO(two-tag-handlers)
copied_things : U64 -> Elem(Signals.StoreRoot(_))
copied_things = |size| Signals.state(
	nothing_copied,
	|st| Ui.vstack(
		{ spacing: 4 },
		[
			Ui.button("Build", { on_press: st.update(|now| { ..now, round: now.round + 1 }) }),
			Ui.file_button("Hold files…", { on_files: st.set_value(|now, given| { ..now, held: given.files, said: "Held" }), selection: MultipleFiles }),
			Ui.paste_text({ on_text: st.set_value(|now, pasted| { ..now, pasted: pasted ?? "", said: if (pasted.is_ok()) "Text pasted" else "Not pasted" }) }),
			Ui.button("Copy text", { on_press: st.update(|now| { ..now, words: Str.repeat("0123456789abcdef", size * 256) }) }),
			Ui.button("Copy picture", { on_press: st.update(|now| { ..now, picture: now.built }) }),
			Ui.button("Copy files", { on_press: st.update(|now| { ..now, files: now.held }) }),
			Signals.watch_changes(
				st.signal().map(|{ round, .. }| round),
				|_| [build_picture.ask(size)],
				st.on_result(
					|now, _, answer| match answer {
						Ok(file) => { ..now, built: ReadIt(file), said: "Built" }
						Err(_) => { ..now, said: "Not built" }
					},
				),
			),
			Signals.watch_changes(st.signal().map(|{ words, .. }| words), |text| [Clipboard.copy_text(text)], st.on_result(|now, _, answer| { ..now, said: if (answer.is_ok()) "Text copied" else "Not copied" })),
			Signals.watch_changes(
				st.signal().map(|{ picture, .. }| picture),
				|wanted| match wanted {
					ReadIt(file) => [Clipboard.copy_png(file)]
					NoFile => []
				},
				st.on_result(|now, _, answer| { ..now, said: if (answer.is_ok()) "Picture copied" else "Not copied" }),
			),
			Signals.watch_changes(st.signal().map(|{ files, .. }| files), |files| [Clipboard.copy_files(files)], st.on_result(|now, _, answer| { ..now, said: if (answer.is_ok()) "Files copied" else "Not copied" })),
			Ui.text(st.signal().map(|{ said, .. }| said), {}),
		],
	),
)

rest_of : [NoFile, ReadIt(File)] -> [NoFile, ReadIt(File)]
rest_of = |wanted| match wanted {
	ReadIt(file) => match file.slice({ start: 1, len: file.size() - 1 }) {
		Ok(rest) => ReadIt(rest)
		Err(OutsideFile) => NoFile
	}
	NoFile => NoFile
}

## `size` files stored at once by the page, and one after another by a job.
stored_files : U64 -> Elem(Signals.StoreRoot(_))
stored_files = |size| Signals.state(
	nothing_stored,
	|st| Ui.vstack(
		{ spacing: 4 },
		[
			build_button(st, 1),
			Ui.button("Store all", { on_press: st.update(|now| { ..now, storing: now.built }) }),
			Ui.button("Store in a job", { on_press: st.update(|now| { ..now, leaving: now.built }) }),
			Signals.watch_changes(
				st.signal().map(|{ storing, .. }| storing),
				|wanted| match wanted {
					ReadIt(file) => (0.U64).until(size).fold(List.with_capacity(size), |asks, n| asks.append(Files.store("page-${n.to_str()}.bin", file)))
					NoFile => []
				},
				st.on_result(|now, _, answer| if (answer.is_ok()) { ..now, stored: now.stored + 1 } else { ..now, said: "Not stored" }),
			),
			Signals.watch_changes(
				st.signal().map(|{ leaving, .. }| leaving),
				|wanted| match wanted {
					ReadIt(file) => [store_files.ask({ file, count: size })]
					NoFile => []
				},
				st.on_result(|now, _, answer| { ..now, said: if (answer.is_ok()) "Stored in a job" else "Not stored" }),
			),
			Ui.text(st.signal().map(|{ said, .. }| said), {}),
			Ui.text(st.signal().map(|{ stored, .. }| if (stored == size) "All stored" else "Not all stored"), {}),
		],
	),
)

## One file remembered under `size` keys at once, as a queue of songs is, and then opened under one.
remembered_files : U64 -> Elem(Signals.StoreRoot(_))
remembered_files = |size| Signals.state(
	nothing_stored,
	|st| Ui.vstack(
		{ spacing: 4 },
		[
			Ui.file_button(
				"Remember…",
				{
					on_files: st.set_value(
						|now, given| match given.files {
							[file, ..] => { ..now, storing: ReadIt(file) }
							_ => now
						},
					),
				},
			),
			Ui.button("Open one", { on_press: st.update(|now| { ..now, round: now.round + 1 }) }),
			Signals.watch_changes(
				st.signal().map(|{ storing, .. }| storing),
				|wanted| match wanted {
					ReadIt(file) => (0.U64).until(size).fold(List.with_capacity(size), |asks, n| asks.append(Files.remember("song-${n.to_str()}", file)))
					NoFile => []
				},
				st.on_result(|now, _, answer| if (answer.is_ok()) { ..now, stored: now.stored + 1 } else { ..now, said: "Not remembered" }),
			),
			Signals.watch_changes(
				st.signal().map(|{ round, .. }| round),
				|_| [Files.remembered("song-${(size - 1).to_str()}")],
				st.on_result(|now, _, answer| { ..now, said: if (answer.is_ok()) "Opened" else "Not opened" }),
			),
			Ui.text(st.signal().map(|{ said, .. }| said), {}),
			Ui.text(st.signal().map(|{ stored, .. }| if (stored == size) "All remembered" else "Not all remembered"), {}),
		],
	),
)

store_files : Worker.Task({ file : File, count : U64 }, {}, [NotStored])
store_files = Worker.task({
	name: "bench/app/store-files",
	run!: |{ file, count }| {
		for n in (0.U64).until(count) {
			Files.store!("job-${n.to_str()}.bin", file).map_err(|_| NotStored)?
		}
		Ok({})
	},
})

## A job reads the built file, whole or in chunks. The page gets a number and
## the first line, whatever the size of the file.
read_file : U64 -> Elem(Signals.StoreRoot(_))
read_file = |size| Ui.vstack(
	{ spacing: 4 },
	[
		command("Build", [cells.page.round.update(|round| round + 1)]),
		Ui.button("Read in chunks", { enabled: Signals.const(Bool.True), on_press: Signals.handle_by(cells.files.pile.signal(), |pile, _| [cells.files.reading.set(last_of(pile))]) }),
		Ui.button("Read whole", { enabled: Signals.const(Bool.True), on_press: Signals.handle_by(cells.files.pile.signal(), |pile, _| [cells.files.whole.set(last_of(pile))]) }),
		Signals.watch_changes(
			cells.page.round.signal(),
			|_| [build_file.ask(size)],
			Signals.react(
				|_, answer| match answer {
					Ok(file) => [cells.files.pile.set(with_files(no_files, { files: [file], folders: [], refused: 0 })), cells.page.text.set("Built")]
					Err(_) => [cells.page.text.set("Not built")]
				},
			),
		),
		Signals.watch_changes(
			cells.files.reading.signal(),
			|wanted| match wanted {
				ReadIt(file) => [read_chunks.ask(file)]
				NoFile => []
			},
			Signals.react(|_, answer| [cells.page.text.set(if (answer == Ok({ bytes: size * 65536, lines: size })) "Every chunk arrived" else "Not read")]),
		),
		Signals.watch_changes(
			cells.files.whole.signal(),
			|wanted| match wanted {
				ReadIt(file) => [read_whole.ask(file)]
				NoFile => []
			},
			Signals.react(|_, answer| [cells.page.text.set(if (answer == Ok(size * 65536)) "Whole file arrived" else "Not read")]),
		),
		Ui.text(cells.page.text.signal(), {}),
	],
)

## "Download" gets an answer of `size` KiB, and "Read" has a job read its file. They
## are two steps, so what the page pays for the answer stands alone. "Send" sends that file.
download : U64 -> Elem(Signals.StoreRoot(_))
download = |size| Ui.vstack(
	{ spacing: 4 },
	[
		command("Download", [cells.page.round.update(|round| round + 1)]),
		Ui.button("Read", { enabled: Signals.const(Bool.True), on_press: Signals.handle_by(cells.files.pile.signal(), |pile, _| [cells.files.reading.set(last_of(pile))]) }),
		Ui.button("Send", { enabled: Signals.const(Bool.True), on_press: Signals.handle_by(cells.files.pile.signal(), |pile, _| [cells.files.whole.set(last_of(pile))]) }),
		Signals.watch_changes(
			cells.files.whole.signal(),
			|wanted| match wanted {
				ReadIt(file) => [Http.upload(file, { url: "https://example.com/body" })]
				NoFile => []
			},
			Signals.react(|_, answer| [cells.page.text.set(if (answer.is_ok()) "Sent" else "Not sent")]),
		),
		Signals.watch_changes(
			cells.page.round.signal(),
			|_| [Http.http({ url: "https://example.com/body" })],
			Signals.react(
				|_, answer| match answer {
					Ok(response) => [cells.files.pile.set(with_files(no_files, { files: [response.body], folders: [], refused: 0 })), cells.page.text.set("Downloaded")]
					Err(problem) => [cells.page.text.set(Str.inspect(problem))]
				},
			),
		),
		Signals.watch_changes(
			cells.files.reading.signal(),
			|wanted| match wanted {
				ReadIt(file) => [read_chunks.ask(file)]
				NoFile => []
			},
			Signals.react(|_, answer| [cells.page.text.set(if (answer == Ok({ bytes: size * 1024, lines: size })) "Every chunk arrived" else "Not read")]),
		),
		Ui.text(cells.page.text.signal(), {}),
	],
)

read_whole : Worker.Task(File, U64, [Unreadable, TooLarge])
read_whole = Worker.task({
	name: "bench/app/read-whole",
	run!: |file| Ok(file.contents!({ max_bytes: 67_108_864 })?.len()),
})

## Count the bytes and the line ends of a file.
read_chunks : Worker.Task(File, { bytes : U64, lines : U64 }, [Unreadable])
read_chunks = Worker.task({
	name: "bench/app/read-chunks",
	run!: |file| {
		var $bytes = 0.U64
		var $lines = 0.U64
		for! chunk in file.chunks() {
			part = chunk?
			$bytes = $bytes + part.len()
			$lines = $lines + part.count_if(|byte| byte == '\n')
		}
		Ok({ bytes: $bytes, lines: $lines })
	},
})

## A folder that the person chooses, with one file or one folder for each step of the size.
chosen_folder : U64 -> Elem(Signals.StoreRoot(_))
chosen_folder = |size| Signals.state(
	{ round: 0.U64, folder: Nothing, job: Idle, words: "Nothing chosen" },
	|st| {
		ask = |job| st.update(|now| { ..now, job, round: now.round + 1 })
		asked = st.signal().map(|now| { round: now.round, folder: now.folder, job: now.job })
		Ui.vstack(
			{ spacing: 4 },
			[
				Ui.button("Choose", { on_press: ask(Idle) }),
				Ui.button("List", { on_press: ask(ListAll) }),
				Ui.button("List the first piece", { on_press: ask(ListFirst) }),
				Ui.button("List every folder", { on_press: ask(ListInside) }),
				Ui.button("Open one", { on_press: ask(OpenOne) }),
				Signals.watch_changes(
					st.signal().map(|now| { round: now.round, job: now.job }),
					|now| if (now.job == Idle) [Files.pick_folder()] else [],
					st.on_result(
						|now, _, answer| match answer {
							Ok(PickedFolder(folder)) => { ..now, folder: Held(folder), words: "Chosen" }
							_ => { ..now, words: "Not chosen" }
						},
					),
				),
				Signals.watch_changes(
					asked,
					|{ folder, job, .. }| match folder {
						Held(held) if job != Idle => [look_in_folder.ask({ folder: held, job })]
						_ => []
					},
					st.on_result(
						|now, _, answer| {
							..now,
							words: match answer {
								Ok(count) => if (count == size) "All found" else if (count > 0) "Some found" else "None found"
								Err(_) => "Not read"
							},
						},
					),
				),
				Ui.text(st.signal().map(|now| now.words), {}),
			],
		)
	},
)

## A job describes a document of about so many pages, and the page prints it.
printed_pages : U64 -> Elem(Signals.StoreRoot(_))
printed_pages = |size| Signals.state(
	{ document: Nothing, words: "Nothing printed" },
	|st| Ui.vstack(
		{ spacing: 4 },
		[
			Signals.watch_latest(
				cells.page.open.signal(),
				|open| if (open) [describe_pages.ask(size)] else [],
				st.on_result(|now, _, answer| answer.map_ok(|document| { ..now, document: Described(document) }) ?? { ..now, words: "Not described" }),
			),
			Signals.watch_changes(
				st.signal().map(|now| now.document),
				|document| match document {
					Described(pages) => [Print.show(pages, { title: "Pages", orientation: Portrait })]
					Nothing => []
				},
				st.on_result(|now, _, answer| { ..now, words: if (answer == Ok(Printed)) "Printed" else "Not printed" }),
			),
			Ui.text(st.signal().map(|now| now.words), {}),
		],
	),
)

## Append a page at a time. Every text is wider than its column.
describe_pages : Worker.Task(U64, Print.Document, [TooLarge])
describe_pages = Worker.task({
	name: "bench/app/describe-pages",
	run!: |pages| {
		columns : List(Print.Column(U64))
		columns = [
			{ heading: "Row", cell: |row| "Row ${row.to_str()} of the document" },
			{ heading: "Text", cell: |row| "${row.to_str()} ${Str.repeat("words that wrap ", 16)}", share: 4 },
		]
		out = Print.build!({})
		for page in (0.U64).until(pages) {
			out.append!([Print.rows(columns, (page * 11).until(page * 11 + 11).collect())])?
		}
		Ok(out.finish!())
	},
})

FolderJob : [Idle, ListAll, ListFirst, ListInside, OpenOne]

## Count what the job found.
look_in_folder : Worker.Task({ folder : Files.Folder, job : FolderJob }, U64, [Unlisted, Unopened])
look_in_folder = Worker.task({
	name: "bench/app/look-in-folder",
	run!: |{ folder, job }| {
		if job == OpenOne {
			_opened = folder.open_file!("1 inside/a.txt") ? |_| Unopened
			return Ok(1)
		}
		var $count = 0.U64
		for! piece in folder.entries({}) {
			{ list, .. } = piece ? |_| Unlisted
			if job == ListInside {
				for { name, .. } in list {
					inside = folder.open_folder!(name) ? |_| Unopened
					for! below in inside.entries({}) {
						$count = $count + (below ? |_| Unlisted).list.len()
					}
				}
			} else {
				$count = $count + list.len()
			}
			if job == ListFirst {
				return Ok($count)
			}
		}
		Ok($count)
	},
})

## A file of so many blocks of 64 KiB, the first of which begins as a PNG does.
build_picture : Worker.Task(U64, File, [Unwritable])
build_picture = Worker.task({
	name: "bench/app/build-picture",
	run!: |count| {
		out = Files.build!({ name: "picture.png" })
		out.append!([137, 80, 78, 71, 13, 10, 26, 10].concat(List.repeat(7.U8, 65528))).map_err(|_| Unwritable)?
		block = List.repeat(7.U8, 65536)
		var $left = count - 1
		while $left > 0 {
			out.append!(block).map_err(|_| Unwritable)?
			$left = $left - 1
		}
		Ok(out.finish!())
	},
})

## A list with a picture in each row, each from its own part of one file.
file_images : U64 -> Elem(Signals.StoreRoot(_))
file_images = |size| Ui.vstack(
	{ spacing: 4, align: Fill, width: Fixed(520) },
	[
		command("Build", [cells.page.round.update(|round| round + 1)]),
		Signals.watch_changes(
			cells.page.round.signal(),
			|_| [build_pictures.ask(size)],
			Signals.react(|_, answer| [cells.files.reading.set(answer.map_ok(|file| ReadIt(file)) ?? NoFile)]),
		),
		Ui.table_list(
			{ label: "Bench rows", opening_height: 420, sort: Signals.const(Unsorted) },
			SelectOne({ table: cells.items }),
			{ query: cells.page.query.signal(), plan: Bench.plan },
			|key, item| Ui.table_row(
				{},
				[
					Ui.file_image(
						cells.files.reading.signal().map2(
							key,
							|built, id| match built {
								ReadIt(file) => file.slice({ start: id * bitmap.len(), len: bitmap.len() }).map_ok(|part| Show(part)) ?? NoFile
								NoFile => NoFile
							},
						),
						{ description: Signals.const(Decorative), width: Fixed(16), height: Fixed(16) },
					),
					Ui.text(item_label(key, item), {}),
				],
			),
		),
	],
)

## Two by two pixels.
bitmap : List(U8)
bitmap = ['B', 'M', 70, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0, 40, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 1, 0, 24].concat(List.repeat(0, 25)).concat(List.repeat(120, 16))

build_pictures : Worker.Task(U64, File, [Unwritable])
build_pictures = Worker.task({
	name: "bench/app/build-pictures",
	run!: |count| {
		out = Files.build!({ name: "pictures.bmp" })
		out.append!((0.U64).until(count).fold(List.with_capacity(count * bitmap.len()), |bytes, _| bytes.concat(bitmap))).map_err(|_| Unwritable)?
		Ok(out.finish!())
	},
})

## A file of so many blocks of 64 KiB. Each block is one line.
build_file : Worker.Task(U64, File, [Unwritable])
build_file = Worker.task({
	name: "bench/app/build-file",
	run!: |count| {
		out = Files.build!({ name: "built.bin" })
		block = List.repeat(7.U8, 65535).append('\n')
		var $left = count
		while $left > 0 {
			out.append!(block).map_err(|_| Unwritable)?
			$left = $left - 1
		}
		Ok(out.finish!())
	},
})

## Holding or releasing one more file costs the same however many are held. A
## list would be copied, and a slice of one keeps the file that it left out.
Pile : { count : U64, refused : U64, files : Stack }

Stack := [Nothing, Last({ file : File, rest : Stack })]

no_files : Pile
no_files = { count: 0, refused: 0, files: Nothing }

last_of : Pile -> [NoFile, ReadIt(File)]
last_of = |{ files, .. }| match files {
	Last({ file, .. }) => ReadIt(file)
	Nothing => NoFile
}

without_last : Pile -> Pile
without_last = |pile| match pile.files {
	Last({ rest, .. }) => { ..pile, count: pile.count - 1, files: rest }
	Nothing => pile
}

with_files : Pile, Files.Received -> Pile
with_files = |pile, { files, refused, .. }| files.fold({ ..pile, refused }, |held, file| { ..held, count: held.count + 1, files: Last({ file, rest: held.files }) })

# -------------------------------------------------------------------- jobs

## The answer depends on the scratch storage of every iteration.
work : List(U64), U64 -> U64
work = |table, iterations| (0.U64).until(iterations).fold(
	0,
	|sum, i| {
		entry = table.get(i % table.len()) ?? 0
		width = 4 + entry % 16
		scratch = List.repeat(entry, width).append(i)
		sum + (scratch.get(entry % (width + 1)) ?? 0)
	},
)

## An interval in every row. The first row's has a period of its own, so a
## spec can tick it alone.
timers : () -> Elem(Signals.StoreRoot(_))
timers = || Signals.when(
	cells.page.shown.signal(),
	|| Ui.vstack(
		{ spacing: 2 },
		[
			rows(
				|key, item| Ui.hstack(
					{ spacing: 4 },
					[
						Ui.text(item_label(key, item), {}),
						Signals.watch(
							key,
							|id| [Clock.interval(if (id == 0) 250 else 1000)],
							Signals.react_by(key, |id, _, _| [cells.items.rows.update(|table| table.update(id, |value| value + 1))]),
						),
					],
				),
			),
		],
	),
	|| Ui.text("Stopped", {}),
)

## Sixteen labels with twenty bindings each that paint the same colour. The
## work sentry must name this waste, and nothing else in the turn.
wasteful : () -> Elem(Signals.StoreRoot(_))
wasteful = || {
	color = cells.page.shown.signal().map(|on| if (on) "label" else "accent")
	label = Signals.element("ui-text", List.repeat(Signals.attr_s("color", color), 20), [Signals.text("Row")])
	Ui.vstack({ spacing: 2 }, List.repeat(label, 16))
}
