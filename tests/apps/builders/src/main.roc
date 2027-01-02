app [grants, main] { pf: platform "../../../../platform/main.roc", time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst" }

import pf.Signals exposing [Elem, OrderedTable, Signal, Table]
import pf.Grants
import pf.SystemFacts
import pf.SignalsUi as Ui
import pf.App
import pf.Clock
import time.ClockTime
import time.GregorianDate
import "../config/selected/build.txt" as caption : Str

grants = Grants.use([Grants.files])

gallery_page : App.Boot -> Str
gallery_page = |boot| App.boot_storage(boot, "gallery-page") ?? (App.boot_env(boot, "MACOS_GALLERY_PAGE") ?? "")

## The store that a page starts with.
start : App.Boot -> Signals.Store(_, _)
start = |boot| match gallery_page(boot) {
	"list-sections" => store.with_initial(cells.sample_rows.rows, long_section({})).after([cells.sample_rows.selection.select([1])])
	"table-tiles" | "list-lines" => store.with_initial(cells.sample_rows.rows, long_section({}))
	"quick-rows" => store.with_initial(cells.sample_rows.rows, long_section({})).with_initial(cells.chosen, [1]).after([cells.sample_rows.selection.select([1])])
	"empty-tiles" | "list-empty" => store.with_initial(cells.sample_rows.rows, Table.empty({}))
	"list-many" => store.with_initial(cells.sample_rows.rows, numbered_rows(5))
	"list-long" | "list-tall" => store.with_initial(cells.sample_rows.rows, numbered_rows(1_000))
	"sorted-edit" | "lost-edit" => store.with_initial(cells.sample_rows.rows, Table.from_list([{ key: 1, row: "Ash" }, { key: 2, row: "Birch" }, { key: 3, row: "Cedar" }, { key: 4, row: "Elm" }, { key: 5, row: "Fir" }].concat((6.U64).until(201).map(|key| { key, row: "Sycamore ${key.to_str()}" }).collect())) ?? Table.empty({}))
	_ => store
}

## Explore native controls, text styles, semantic colours and layout. Hover over a swatch to see its colour name, or try Command-N and
## Command-K from any tab.
main : App.Program(_)
main = Signals.program_store(
	{ media: declared_media, storage_keys: ["gallery-page"], env_vars: ["MACOS_GALLERY_PAGE"] },
	|boot| start(boot).sending([focus_sender]),
	|boot| match gallery_page(boot) {
		"system-facts" => facts_gallery(boot)
		"editing" => editing_gallery()
		"key-order" => key_order_gallery()
		"menu-button" => menu_button_gallery()
		"required-labels" => required_labels()
		"visible-labels" => visible_labels()
		"fixed-children" => fixed_children()
		"flow" => flow_gallery()
		"fill-at-most" => fill_at_most()
		"usual-props" => usual_props()
		"designs" => designs()
		"fonts" => fonts()
		"unlike-rows" => unlike_rows()
		"panels" => panels()
		"announcements" => announcements()
		"color-wells" => color_wells()
		"number-controls" => number_controls()
		"slider-marks" => slider_marks()
		"tints" => tints()
		"kept-text" => kept_text()
		"choice-looks" => choice_looks()
		"field-looks" => field_looks()
		"text-area-sizes" => text_area_sizes()
		"live-choices" => live_choices()
		"pickers" => pickers()
		"toggles" => toggles()
		"list-selection" => list_selection(Bool.False)
		"list-selection-conflict" => list_selection(Bool.True)
		"list-sections" => sections()
		"tiles" => tiles_gallery()
		"table-tiles" | "empty-tiles" => table_tiles_gallery()
		"list-many" | "list-empty" | "list-long" => many_selection()
		"list-tall" => tall_list()
		"quick-rows" => quick_rows()
		"quick-list" => quick_list()
		"ordered-list" => ordered_list()
		"board" => board()
		"list-columns" => list_columns()
		"frameless" => frameless()
		"list-lines" => list_lines()
		"selection-shapes" => selection_shapes()
		"popover-background" => popover_background()
		"list-fill" => list_fill()
		"list-edit" => list_edit()
		"inline-validation" => inline_validation(Standalone)
		"inline-validation-list" => inline_validation(InList)
		"inline-validation-sheet" => inline_validation(InSheet)
		"sorted-edit" => sorted_edit()
		"lost-edit" => lost_edit()
		"outline" => outline_gallery(Bool.False)
		"outline-columns" => outline_gallery(Bool.True)
		"tokens" => token_fields()
		"list-sort-ignored" => list_sort(Bool.True)
		"list-sort-refused" => list_sort(Bool.False)
		_ => view(boot)
	},
)

store = Signals.store(
	Gallery,
	{
		tab: Signals.cell("Controls"),
		sample: Signals.cell(0.U64),
		listening: Signals.cell(Bool.False),
		announcement_seq: Signals.cell(0.U64),
		snapshot: Signals.cell("Not sampled"),
		pane: Signals.cell(Expanded),
		show_details: Signals.cell(Bool.True),
		wifi: Signals.cell(Bool.False),
		method: Signals.cell("get"),
		delivery: Signals.cell("missing"),
		fruit: Signals.cell("Apple"),
		level: Signals.cell(40.I64),
		stopping: Signals.cell(2.I64),
		wrapping: Signals.cell(9223372036854775806.I64),
		rating: Signals.cell(3.I64),
		large_slider: Signals.cell(9007199254740993.I64),
		refused_slider: Signals.cell(3.I64),
		gain: Signals.cell(-6.I64),
		zoom: Signals.cell(200.I64),
		busy: Signals.cell(Bool.False),
		well_color: Signals.cell(0xff34c759.U32),
		picked_date: Signals.cell(sample_date("2028-02-29")),
		picked_time: Signals.cell(sample_time("09:15:47.123456")),
		date_enabled: Signals.cell(Bool.True),
		expanded_well: Signals.cell(Bool.False),
		notes: Signals.cell(""),
		password: Signals.cell(""),
		query: Signals.cell(""),
		city: Signals.cell(""),
		edits: Signals.cell(0.U64),
		submits: Signals.cell(0.U64),
		entry_enabled: Signals.cell(Bool.True),
		presses: Signals.cell(0.I64),
		pointed: Signals.cell(""),
		second_fruit: Signals.cell("Apple"),
		details_open: Signals.cell(Bool.False),
		focus_enabled: Signals.cell(Bool.True),
		focus_visible: Signals.cell(Bool.True),
		focus_more: Signals.cell(Bool.False),
		focus_reverse: Signals.cell(Bool.False),
		focus_row_order: Signals.cell(Bool.False),
		focus_draft: Signals.cell(Bool.False),
		focus_requests: Signals.outbox_cell({}),
		grid_optional: Signals.cell(Bool.False),
		grid_name: Signals.cell(""),
		grid_company: Signals.cell(""),
		grid_phone: Signals.cell(""),
		file_target: Signals.cell("No files yet"),
		tile_choice: Signals.cell(Nobody),
		sample_rows: Signals.selectable_table({ rows: Table.from_list([{ key: 1.U64, row: "First sample" }, { key: 2.U64, row: "Second sample" }]) ?? Table.empty({}), selectable: |_, text| text != "Long section" }),
		cards: Signals.selectable_ordered_table({ rows: OrderedTable.from_list([{ key: 1.U64, row: { title: "Ash", done: Bool.False } }, { key: 2.U64, row: { title: "Birch", done: Bool.False } }, { key: 3.U64, row: { title: "Cedar", done: Bool.False } }, { key: 4.U64, row: { title: "Elm", done: Bool.True } }, { key: 5.U64, row: { title: "Fir", done: Bool.True } }]) ?? OrderedTable.empty({}), selectable: |_, _| Bool.True }),
		steps: Signals.selectable_ordered_table({ rows: OrderedTable.from_list([{ key: 1.U64, row: "Ash" }, { key: 2.U64, row: "Birch" }, { key: 3.U64, row: "Cedar" }, { key: 4.U64, row: "Elm" }, { key: 5.U64, row: "Fir" }]) ?? OrderedTable.empty({}), selectable: |_, _| Bool.True }),
		opened_row: Signals.cell("Nothing opened"),
		chosen: Signals.cell([]),
		deleted: Signals.cell("Nothing deleted"),
	}.Signals.Cells,
)

# TODO(open-top-level)
cells : {
	tab : Signals.Cell(_, Str),
	sample : Signals.Cell(_, U64),
	listening : Signals.Cell(_, Bool),
	announcement_seq : Signals.Cell(_, U64),
	snapshot : Signals.Cell(_, Str),
	pane : Signals.Cell(_, Ui.SplitCollapse),
	show_details : Signals.Cell(_, Bool),
	wifi : Signals.Cell(_, Bool),
	method : Signals.Cell(_, Str),
	delivery : Signals.Cell(_, Str),
	fruit : Signals.Cell(_, Str),
	level : Signals.Cell(_, I64),
	stopping : Signals.Cell(_, I64),
	wrapping : Signals.Cell(_, I64),
	rating : Signals.Cell(_, I64),
	large_slider : Signals.Cell(_, I64),
	refused_slider : Signals.Cell(_, I64),
	gain : Signals.Cell(_, I64),
	zoom : Signals.Cell(_, I64),
	busy : Signals.Cell(_, Bool),
	well_color : Signals.Cell(_, U32),
	picked_date : Signals.Cell(_, GregorianDate),
	picked_time : Signals.Cell(_, ClockTime),
	date_enabled : Signals.Cell(_, Bool),
	expanded_well : Signals.Cell(_, Bool),
	notes : Signals.Cell(_, Str),
	password : Signals.Cell(_, Str),
	query : Signals.Cell(_, Str),
	city : Signals.Cell(_, Str),
	edits : Signals.Cell(_, U64),
	submits : Signals.Cell(_, U64),
	entry_enabled : Signals.Cell(_, Bool),
	presses : Signals.Cell(_, I64),
	pointed : Signals.Cell(_, Str),
	second_fruit : Signals.Cell(_, Str),
	details_open : Signals.Cell(_, Bool),
	focus_enabled : Signals.Cell(_, Bool),
	focus_visible : Signals.Cell(_, Bool),
	focus_more : Signals.Cell(_, Bool),
	focus_reverse : Signals.Cell(_, Bool),
	focus_row_order : Signals.Cell(_, Bool),
	focus_draft : Signals.Cell(_, Bool),
	focus_requests : Signals.OutboxCell(_, Signals.Command),
	grid_optional : Signals.Cell(_, Bool),
	grid_name : Signals.Cell(_, Str),
	grid_company : Signals.Cell(_, Str),
	grid_phone : Signals.Cell(_, Str),
	file_target : Signals.Cell(_, Str),
	tile_choice : Signals.Cell(_, [Nobody, Picked(U64)]),
	sample_rows : Signals.SelectableTable(_, U64, Str),
	cards : Signals.SelectableOrderedTable(_, U64, Card),
	steps : Signals.SelectableOrderedTable(_, U64, Str),
	opened_row : Signals.Cell(_, Str),
	chosen : Signals.Cell(_, List(U64)),
	deleted : Signals.Cell(_, Str),
}
cells = store.cells()

## What moves the focus, for as long as the app runs.
focus_sender : Signals.StoreSender(_)
focus_sender = cells.focus_requests.sent_by(Signals.on_post(|request| [Signals.command(request)], Signals.ignore({})))

toggles : () -> Elem(Signals.StoreRoot(_))
toggles = || {
	wifi = cells.wifi.signal()
	Ui.vstack(
		{ padding: All(12), align: Leading },
		[
			Ui.hstack(
				{},
				[
					Ui.text("Wi-Fi", {}),
					Ui.toggle_switch("Wi-Fi", { checked: wifi, on_change: Signals.handle(|on| [cells.wifi.set(on)]) }),
				],
			),
			Ui.toggle_switch("Locked switch", { checked: Signals.const(Bool.True), enabled: Signals.const(Bool.False), on_change: Signals.handle(|_| []) }),
			Ui.radio_group(
				cells.method.signal(),
				{
					label: "Method",
					choices: Signals.const([{ key: "get", label: "GET" }, { key: "head", label: "HEAD" }]),
					on_change: Signals.handle(|key| [cells.method.set(key)]),
				},
			),
			Ui.radio_group(
				cells.delivery.signal(),
				{
					label: "Delivery",
					choices: Signals.const(Ui.choices(["Local", "Remote"])),
					direction: Horizontal,
					size: Small,
					enabled: wifi,
					on_change: Signals.handle(|key| [cells.delivery.set(key)]),
				},
			),
			Ui.radio_group("", { label: "Empty", choices: Signals.const([]), on_change: Signals.handle(|_| []) }),
			Ui.shortcut([Ui.plain_key(" "), Ui.plain_key("ArrowDown")], { on_key: Signals.handle(|_| [cells.wifi.set(Bool.False)]) }),
			Ui.aggregate_checkbox(
				"All settings",
				{
					state: wifi.map2(cells.method.signal(), |on, key| Ui.check_state([on, key == "head"])),
					on_change: Signals.handle(|on| [cells.wifi.set(on), cells.method.set(if (on) "head" else "get")]),
				},
			),
		],
	)
}

number_controls : () -> Elem(Signals.StoreRoot(_))
number_controls = ||
	Ui.vstack(
		{ padding: All(12), align: Leading },
		[
			Ui.stepper(
				cells.stopping.signal(),
				{
					label: "Stopping",
					range: Signals.const({ min: 1, max: 4 }),
					step: Signals.const(2),
					on_change: Signals.handle(|n| [cells.stopping.set(n)]),
				},
			),
			Ui.stepper(
				cells.wrapping.signal(),
				{
					label: "Wrapping",
					range: Signals.const({ min: -9223372036854775808, max: 9223372036854775807 }),
					ends: Wraps,
					on_change: Signals.handle(|n| [cells.wrapping.set(n)]),
				},
			),
			Ui.level_indicator(
				cells.rating.signal(),
				{
					label: "Rating",
					range: Signals.const({ min: 0, max: 5 }),
					style: Rating,
					on_change: Handled(Signals.handle(|n| if (n == 2) [] else [cells.rating.set(n)])),
				},
			),
			Ui.level_indicator(
				Signals.const(8),
				{
					label: "Capacity",
					range: Signals.const({ min: 0, max: 10 }),
					warning: Signals.const(From(7)),
					critical: Signals.const(From(10)),
					width: Fixed(100),
				},
			),
			Ui.level_indicator(
				Signals.const(5),
				{
					label: "Slots",
					range: Signals.const({ min: 0, max: 5 }),
					style: DiscreteCapacity,
					width: Fixed(100),
				},
			),
			Ui.level_indicator(
				Signals.const(40),
				{
					label: "Relevance",
					range: Signals.const({ min: 0, max: 100 }),
					style: Relevancy,
					enabled: Signals.const(Bool.False),
					width: Fixed(100),
				},
			),
			Ui.slider(
				cells.large_slider.signal(),
				{
					label: "Large numbers",
					range: Signals.const({ min: 9007199254740990, max: 9007199254741000 }),
					on_input: Signals.handle(|n| if (n == 9007199254740996) [] else [cells.large_slider.set(n)]),
				},
			),
			Ui.group_box(
				{ title: "Refused input" },
				Ui.slider(
					cells.refused_slider.signal(),
					{
						label: "Drag value",
						range: Signals.const({ min: 0, max: 10 }),
						on_input: Signals.handle(|n| if ([7, 9, 10].contains(n)) [] else [cells.refused_slider.set(n)]),
					},
				),
			),
		],
	)

## Every view that macOS can change typed text in. One area has code, one takes the person's
## settings although it has, and the others keep the text because the app says so.
kept_text : () -> Elem(Signals.StoreRoot(_))
kept_text = || {
	text = cells.fruit.signal()
	typed = Signals.handle(|written| [cells.fruit.set(written)])
	field = { start: 0, end: 0 }
	Ui.vstack(
		{ padding: All(12) },
		[
			Ui.text_area(text, { label: "Source", design: Monospaced, on_input: typed }),
			Ui.text_area(text, { label: "Letter", design: Monospaced, substitutions: System, on_input: typed }),
			Ui.text_area(text, { label: "Notes", substitutions: Off, on_input: typed }),
			Ui.text_field(text, { label: "Command", substitutions: Off, on_input: typed }),
			Ui.caret_field(text.map(|now| { text: now, selection: field }), { label: "Code", substitutions: Off, on_edit: Signals.handle(|edit| [cells.fruit.set(edit.text)]), on_select: Signals.handle(|_| []) }),
			Ui.search_field(text, { label: "Query", substitutions: Off, on_input: typed }),
			Ui.combo_box(text, { label: "Branch", substitutions: Off, suggestions: Signals.const(["main"]), on_input: typed }),
			Ui.token_field(Signals.const(["one"]), { label: "Labels", substitutions: Off, on_change: Signals.handle(|_| []) }),
			Ui.editable_text(text, { substitutions: Off, on_commit: typed }),
		],
	)
}

## Each control that AppKit can tint, in a colour of the app's own. The first group
## has the usual one, and the last is disabled.
tints : () -> Elem(Signals.StoreRoot(_))
tints = || {
	level = cells.level.signal()
	tinted = |title, tint, enabled| {
		named = |name| Signals.const("${title} ${name}")
		choices = Signals.const(Ui.choices(["Day", "Week"]))
		pressed = Signals.handle(|_| [])
		typed = Signals.handle(|text| [cells.fruit.set(text)])
		Ui.group_box(
			{ title: Signals.const(title) },
			Ui.vstack(
				{},
				[
					Ui.hstack(
						{},
						[
							Ui.button(named("button"), { tint, enabled, on_press: pressed }),
							Ui.button(named("delete"), { tint, enabled, role: Destructive, on_press: pressed }),
							Ui.button(named("plain"), { tint, enabled, bezel: Borderless, icon: Symbol("star.fill"), on_press: pressed }),
							Ui.menu_button(named("menu"), { tint, enabled, bezel: Borderless, items: [] }),
							Ui.link(named("link"), { tint, enabled, on_press: pressed }),
						],
					),
					Ui.hstack(
						{},
						[
							Ui.segmented("Week", { label: named("span"), tint, enabled, choices, on_change: Signals.handle(|_| []) }),
							Ui.slider(level, { label: named("slider"), tint, enabled, range: Signals.const({ min: 0, max: 100 }), width: Fixed(120), on_input: Signals.handle(|value| [cells.level.set(value)]) }),
							Ui.level_indicator(level, { label: named("level"), tint, enabled, range: Signals.const({ min: 0, max: 100 }), warning: Signals.const(From(90)), width: Fixed(80) }),
							Ui.progress_bar(Signals.const(Determinate({ completed: 2, total: 5 })), { label: named("done"), tint, width: Fixed(80) }),
							Ui.checkbox(named("check"), { tint, enabled, checked: Signals.const(Bool.True), on_change: Signals.handle(|_| []) }),
							Ui.aggregate_checkbox(named("some"), { tint, enabled, state: Signals.const(Mixed), on_change: Signals.handle(|_| []) }),
							Ui.radio_group("Week", { label: named("days"), tint, enabled, choices, direction: Horizontal, on_change: Signals.handle(|_| []) }),
							Ui.disclosure({ title: named("more"), tint, enabled, expanded: cells.details_open.signal(), on_toggle: Signals.handle(|open| [cells.details_open.set(open)]) }, || Ui.empty()),
						],
					),
					Ui.hstack(
						{},
						[
							Ui.text_field(cells.fruit.signal(), { label: named("text"), tint, enabled, width: Fixed(90), on_input: typed }),
							Ui.secure_field(cells.fruit.signal(), { label: named("secret"), tint, enabled, width: Fixed(90), on_input: typed }),
							Ui.search_field(cells.fruit.signal(), { label: named("search"), tint, enabled, width: Fixed(90), on_input: typed }),
							Ui.combo_box(cells.fruit.signal(), { label: named("combo"), tint, enabled, width: Fixed(90), suggestions: Signals.const(["Apple"]), on_input: typed }),
							Ui.token_field(Signals.const(["One"]), { label: named("tags"), tint, enabled, width: Fixed(90), on_change: Signals.handle(|_| []) }),
							Ui.text_area(cells.fruit.signal(), { label: named("notes"), tint, enabled, width: Fixed(90), height: Fixed(30), on_input: typed }),
							Ui.editable_text(named("name"), { tint, width: Fixed(100), on_commit: Signals.handle(|_| []) }),
						],
					),
				],
			),
		)
	}
	Ui.vstack(
		{ padding: All(12) },
		[
			tinted("Standard", Standard, Signals.const(Bool.True)),
			tinted("Purple", Tinted(Purple), Signals.const(Bool.True)),
			tinted("Yellow", Tinted(Yellow), Signals.const(Bool.True)),
			tinted("Own", Tinted(Adaptive({ light: 0x1a3359, dark: 0xbfd9ff })), Signals.const(Bool.True)),
			tinted("Off", Tinted(Purple), Signals.const(Bool.False)),
			Ui.form({ on_submit: Signals.does([]) }, [Ui.submit_button("Submit", { tint: Tinted(Teal) })]),
			Ui.tabs("One", { label: "Pages", tint: Tinted(Teal), choices: Ui.choices(["One", "Two"]), on_change: Signals.does([]), page: |page| Ui.text(Signals.const(page), {}) }),
		],
	)
}

## Each bezel of a dropdown and each style of tokens, enabled and disabled.
choice_looks : () -> Elem(Signals.StoreRoot(_))
choice_looks = || {
	on = Signals.const(Bool.True)
	off = Signals.const(Bool.False)
	choices = Signals.const(Ui.choices(["Apple", "Pear"]))
	dropdown = |name, bezel, tint, enabled| Ui.dropdown(cells.fruit.signal(), { label: Signals.const(name), choices, bezel, tint, enabled, on_change: Signals.handle(|key| [cells.fruit.set(key)]) })
	pair = |name, bezel, tint| Ui.form_row([
		Ui.text(Signals.const(name), {}),
		Ui.hstack({}, [dropdown(name, bezel, tint, on), dropdown("${name} off", bezel, tint, off)]),
	])
	tokens = |name, style| Ui.form_row([
		Ui.text(Signals.const(name), {}),
		Ui.token_field(Signals.const(["Ash", "Elm tree"]), { label: Signals.const(name), style, on_change: Signals.handle(|_| []), width: Fixed(220) }),
	])
	Ui.vstack(
		{ padding: All(12) },
		[
			Ui.form_grid(
				{},
				[
					pair("Push", Push, Standard),
					pair("Flexible push", FlexiblePush, Standard),
					pair("Toolbar", Toolbar, Standard),
					pair("Accessory bar", AccessoryBar, Standard),
					pair("Badge", Badge, Standard),
					pair("Small square", SmallSquare, Standard),
					pair("Borderless", Borderless, Standard),
					pair("Borderless purple", Borderless, Tinted(Purple)),
					tokens("Standard tokens", Standard),
					tokens("Squared tokens", Squared),
					tokens("Plain tokens", PlainSquared),
				],
			),
		],
	)
}

## Every field with its bezel, without one, and in colours of the app's own: with a
## text, with its placeholder, and disabled.
field_looks : () -> Elem(Signals.StoreRoot(_))
field_looks = || {
	on = Signals.const(Bool.True)
	off = Signals.const(Bool.False)
	typed = cells.fruit.signal()
	write = Signals.handle(|text| [cells.fruit.set(text)])
	prompt = Signals.const("Prompt")
	width = Fixed(110)
	fields = |name, border| {
		named = |kind| Signals.const("${name} ${kind}")
		day = |kind, style, enabled| Ui.date_picker(cells.picked_date.signal(), { label: named(kind), style, border, enabled, on_change: Signals.handle(|date| [cells.picked_date.set(date)]) })
		Ui.group_box(
			{ title: Signals.const(name) },
			Ui.vstack(
				{},
				[
					Ui.hstack(
						{},
						[
							Ui.text_field(typed, { label: named("text"), border, placeholder: prompt, enabled: on, width, on_input: write }),
							Ui.text_field("", { label: named("empty"), border, placeholder: prompt, enabled: on, width, on_input: Signals.does([]) }),
							Ui.text_field(typed, { label: named("off"), border, placeholder: prompt, enabled: off, width, on_input: write }),
							Ui.secure_field(typed, { label: named("secret"), border, placeholder: prompt, enabled: on, width, on_input: write }),
							Ui.token_field(Signals.const(["Ash", "Elm"]), { label: named("tokens"), border, style: PlainSquared, placeholder: prompt, enabled: on, width, on_change: Signals.handle(|_| []) }),
						],
					),
					Ui.hstack(
						{},
						[
							Ui.search_field(typed, { label: named("search"), border, placeholder: prompt, enabled: on, width, on_input: write }),
							Ui.combo_box(typed, { label: named("combo"), border, suggestions: Signals.const(["Apple", "Pear"]), placeholder: prompt, enabled: on, width, on_input: write }),
							Ui.combo_box("", { label: named("empty combo"), border, suggestions: Signals.const(["Apple", "Pear"]), placeholder: prompt, enabled: on, width, on_input: Signals.does([]) }),
							day("day", FieldAndStepper, on),
							day("day off", Field, off),
							Ui.time_picker(cells.picked_time.signal(), { label: named("time"), style: Field, border, enabled: on, on_change: Signals.handle(|time| [cells.picked_time.set(time)]) }),
						],
					),
				],
			),
		)
	}
	Ui.vstack(
		{ padding: All(12) },
		[
			fields("Bezel", Bezel),
			fields("Bare", NoBorder({})),
			fields("Own", NoBorder({ color: Adaptive({ light: 0x1a3359, dark: 0xffe8b0 }), background: Adaptive({ light: 0xd6e6ff, dark: 0x1a3359 }) })),
		],
	)
}

## A text area in each size, beside a text field of the same size.
text_area_sizes : () -> Elem(Signals.StoreRoot(_))
text_area_sizes = || Ui.vstack(
	{ padding: All(12), align: Fill },
	[("Mini", Mini), ("Small", Small), ("Regular", Regular), ("Large", Large)].map(
		|(name, size)| Ui.hstack(
			{ align: Top },
			[
				Ui.text_field(cells.notes.signal(), { label: Signals.const("${name} field"), size, width: Fixed(160), on_input: Signals.handle(|typed| [cells.notes.set(typed)]) }),
				Ui.text_area(cells.notes.signal(), { label: Signals.const("${name} notes"), size, width: Fixed(200), height: Fixed(56), on_input: Signals.handle(|typed| [cells.notes.set(typed)]) }),
			],
		),
	),
)

## One slider stops at its marks, and the other only shows them.
slider_marks : () -> Elem(Signals.StoreRoot(_))
slider_marks = || {
	marked = |label, cell, ticks| Ui.hstack(
		{},
		[
			Ui.slider(cell.signal(), { label: Signals.const(label), range: Signals.const({ min: 0, max: 400 }), ticks, on_input: Signals.handle(|n| [cell.set(n)]) }),
			Ui.text(cell.signal().map(|n| "${label}: ${n.to_str()}"), {}),
		],
	)
	Ui.vstack({ padding: All(12) }, [marked("Zoom", cells.zoom, StopAtTicks(5)), marked("Drag value", cells.refused_slider, Ticks(5))])
}

color_wells : () -> Elem(Signals.StoreRoot(_))
color_wells = || {
	rgb = cells.well_color.signal()
	on_change = Signals.handle(|picked| [cells.well_color.set(picked)])
	Ui.vstack(
		{ padding: All(12) },
		[
			Ui.wrap(
				{ spacing_x: 8 },
				[
					Ui.color_well(rgb, { label: "Standard ink", on_change }),
					Ui.color_well(rgb, { label: "Minimal ink", style: Minimal, size: Small, on_change }),
				],
			),
			Ui.color_well(rgb, { label: "Disabled ink", enabled: Signals.const(Bool.False), on_change }),
			Ui.checkbox("Show expanded well", { checked: cells.expanded_well.signal(), on_change: Signals.handle(|shown| [cells.expanded_well.set(shown)]) }),
			Signals.when(cells.expanded_well.signal(), || Ui.color_well(rgb, { label: "Expanded ink", style: Expanded, on_change }), || Ui.empty()),
			Ui.text(rgb.map(|value| "RGB: ${value.to_str()}"), {}),
			Ui.shortcut([Ui.plain_key(" ")], { on_key: Signals.handle(|_| [cells.well_color.set(0)]) }),
		],
	)
}

## Separate the text signal from its event sequence so a change in either
## field can be driven independently.
announcements : () -> Elem(Signals.StoreRoot(_))
announcements = || {
	text = cells.sample.signal().map(|n| "Sample ${n.to_str()}")
	event = { seq: cells.announcement_seq.signal(), text }.Signal.map(|e| { seq: e.seq, text: e.text, politeness: Assertive })
	Ui.vstack(
		{},
		[
			Ui.status_text(text, { announcement: Quiet }),
			Ui.announce(event),
			Ui.button("Change text", { on_press: Signals.handle(|_| [cells.sample.update(|n| n + 1)]) }),
			Ui.button("Speak again", { on_press: Signals.handle(|_| [cells.announcement_seq.update(|n| n + 1)]) }),
		],
	)
}

pickers : () -> Elem(Signals.StoreRoot(_))
pickers = || {
	date = cells.picked_date.signal()
	time = cells.picked_time.signal()
	accept_date = Signals.handle(|picked| [cells.picked_date.set(picked)])
	accept_time = Signals.handle(|picked| [cells.picked_time.set(picked)])
	limit = Signals.const(Limit(sample_date("2028-02-28")))
	Ui.hstack(
		{ spacing: 16, padding: All(16) },
		[
			Ui.vstack(
				{ spacing: 8, align: Leading },
				[
					Ui.date_picker(date, { label: "Due date", min: limit, enabled: cells.date_enabled.signal(), on_change: accept_date }),
					Ui.date_picker(date, { label: "Bare date", style: Field, on_change: Signals.handle(|_| []) }),
					Ui.date_picker(date, { label: "Month calendar", style: Calendar, on_change: accept_date }),
					Ui.date_picker(Signals.const(sample_date("1200-01-01")), { label: "Early date", enabled: Signals.const(Bool.False), on_change: accept_date }),
					Ui.date_picker(date, { label: "Conflicting limits", min: limit, max: Signals.const(Limit(sample_date("2027-12-31"))), on_change: accept_date }),
				],
			),
			Ui.vstack(
				{ spacing: 8, align: Leading },
				[
					Ui.time_picker(time, { label: "Minute stepper", on_change: accept_time }),
					Ui.time_picker(time, { label: "Seconds field", style: Field, precision: Seconds, on_change: accept_time }),
					Ui.time_picker(time, { label: "Clock face", style: Clock, on_change: accept_time }),
					Ui.checkbox("Date enabled", { checked: cells.date_enabled.signal(), on_change: Signals.handle(|value| [cells.date_enabled.set(value)]) }),
				],
			),
		],
	)
}

sample_date : Str -> GregorianDate
sample_date = |text| GregorianDate.parse(text) ?? crash "Invalid gallery date"

sample_time : Str -> ClockTime
sample_time = |text| ClockTime.parse(text) ?? crash "Invalid gallery time"

## The looks the gallery shares.
Theme : {
	section : Ui.BoxProps,
	heading : Ui.TextProps,
	caption : Ui.TextProps,
}

theme : Theme
theme = {
	section: { fill: TextBackground, padding: All(14), border: Line({ color: Separator, width: 1 }), radius: 12, width: Fill },
	heading: { style: Subheadline, weight: Semibold, color: SecondaryLabel },
	caption: { style: Caption1, color: SecondaryLabel },
}

view : App.Boot -> Elem(Signals.StoreRoot(_))
view = |boot|
	Ui.vstack(
		{ spacing: 16, align: Fill, padding: All(6), width: AtLeast(520) },
		[
			Ui.hstack(
				{ spacing: 10 },
				[
					Ui.image("square.grid.2x2.fill", { style: Title1, color: Accent }),
					Ui.vstack(
						{ spacing: 2 },
						[
							Ui.text("Gallery", { style: Title2, weight: Semibold }),
							Ui.text(Signals.const(caption.trim()), theme.caption),
						],
					),
				],
			),
			Ui.tabs(
				cells.tab.signal(),
				{
					label: "Gallery section",
					choices: Ui.choices(["Controls", "Text", "Styles", "Shortcuts", "Locators"]).append({ key: "panes", label: "Panes" }).append({ key: "Focus", label: "Focus" }).append({ key: "Media", label: "Media" }).append({ key: "Forms", label: "Forms" }).append({ key: "Scroll", label: "Scroll" }),
					on_change: Signals.handle(|key| [cells.tab.set(key)]),
					page: |name| page(name, boot),
				},
			),
			Ui.shortcut([Ui.command_key("n")], { on_key: Signals.handle(|_key| [cells.presses.update(|n| n + 1)]) }),
			Ui.shortcut([Ui.command_key("k")], { on_key: Signals.handle(|_key| [cells.presses.set(0)]) }),
		],
	)

page : Str, App.Boot -> Elem(Signals.StoreRoot(_))
page = |name, boot|
	match name {
		"Controls" => controls()
		"Text" => text_page()
		"Styles" => styles()
		"Locators" => locators()
		"panes" => panes()
		"Focus" => focus_gallery()
		"Media" => media(boot)
		"Forms" => forms()
		"Scroll" => scroll_gallery()
		_ => shortcuts()
	}

declared_media : List(Str)
declared_media = queries.append("(prefers-differentiate-without-color: differentiate)")

queries : List(Str)
queries = [
	"(prefers-color-scheme: dark)",
	"(prefers-color-scheme: light)",
	"(prefers-contrast: more)",
	"(prefers-contrast: no-preference)",
	"(prefers-reduced-motion: reduce)",
	"(prefers-reduced-motion: no-preference)",
	"(prefers-reduced-transparency: reduce)",
	"(prefers-reduced-transparency: no-preference)",
	"(inverted-colors: inverted)",
	"(inverted-colors: none)",
]

## Leave a gap between sampling at boot and subscribing. A preference
## changed in that gap must arrive alongside the next live changes.
facts_gallery : App.Boot -> Elem(Signals.StoreRoot(_))
facts_gallery = |boot|
	Signals.state(
		SystemFacts.at_boot(boot) ?? SystemFacts.usual,
		|facts| Ui.vstack(
			{ align: Leading },
			[
				Ui.text(facts.signal().map(facts_summary), {}),
				Ui.button("Follow changes", { on_press: Signals.handle(|_| [cells.listening.set(Bool.True)]) }),
				Signals.watch(
					cells.listening.signal(),
					|listening| if (listening) SystemFacts.changes() else [],
					facts.on_result(
						|old, _, result| match result {
							Ok(change) => old.apply(change)
							Err(Refused) => old
						},
					),
				),
			],
		),
	)

facts_summary : SystemFacts -> Str
facts_summary = |f| Str.join_with([Str.inspect(f.scheme), Str.inspect(f.contrast), Str.inspect(f.motion), Str.inspect(f.transparency), Str.inspect(f.colors), Str.inspect(f.differentiate)], " / ")

media : App.Boot -> Elem(Signals.StoreRoot(_))
media = |boot| {
	rows = queries.map(
		|query| {
			initial = App.boot_media(boot, query) ?? Bool.False
			Signals.state(
				initial,
				|matched| Ui.vstack(
					{},
					[
						Ui.text(matched.signal().map(|value| if (value) "${query} yes" else "${query} no"), {}),
						Signals.watch(
							Signals.const({}),
							|_| [App.media_changes(query)],
							matched.on_result(|old, _, result| result ?? old),
						),
					],
				),
			)
		},
	)
	Ui.vstack(
		{ spacing: 6, align: Leading },
		rows.concat([
			Ui.button("Sample again", { on_press: Signals.handle(|_| [cells.sample.update(|n| n + 1)]) }),
			Ui.text(cells.snapshot.signal(), {}),
			Signals.watch_changes(
				cells.sample.signal(),
				|_| [App.environment({})],
				Signals.react(
					|_, result| match result {
						Ok(fresh) => {
							bits = queries.map(|query| if (App.boot_media(fresh, query) ?? Bool.False) "1" else "0")
							[cells.snapshot.set("Sample: ${Str.join_with(bits, "")}")]
						}
						Err(_) => [cells.snapshot.set("Unavailable")]
					},
				),
			),
		]),
	)
}

## A titled group of controls.
section : Str, Elem(ctx) -> Elem(ctx)
section = |title, content|
	Ui.vstack(
		{ spacing: 8, align: Fill },
		[
			Ui.text(Signals.const(title), theme.heading),
			Ui.box(theme.section, content),
		],
	)

## A labelled slider over `range` following `cell`, and its value.
ranged = |label, cell, range|
	Ui.hstack(
		{},
		[
			Ui.text(Signals.const(label), { width: Fixed(40) }),
			Ui.slider(cell.signal(), { label: Signals.const(label), range: Signals.const(range), on_input: Signals.handle(|value| [cell.set(value)]), width: Fill }),
			Ui.text(cell.signal().map(|n| n.to_str()), { digits: Monospaced, align: Trailing, width: Fixed(40) }),
		],
	)

controls : () -> Elem(Signals.StoreRoot(_))
controls = ||
	Ui.vstack(
		{ spacing: 14, align: Fill },
		[
			section(
				"CHOICE",
				Ui.vstack(
					{ spacing: 8 },
					[
						Ui.hstack(
							{},
							[
								Ui.image("leaf.fill", { color: Green }),
								Ui.text("Fruit", {}),
								Ui.dropdown(cells.fruit.signal(), { label: "Fruit", choices: Signals.const(Ui.choices(["Apple", "Banana", "Cherry"])), on_change: Signals.handle(|chosen| [cells.fruit.set(chosen)]) }),
							],
						),
						Ui.text("You picked ${cells.fruit.signal()}", { color: Accent }),
					],
				),
			),
			section(
				"LEVEL",
				Ui.vstack(
					{ spacing: 8, align: Fill },
					[
						Ui.hstack(
							{},
							[
								Ui.image("speaker.wave.2.fill", { color: SecondaryLabel }),
								Ui.slider(cells.level.signal(), { label: "Level", range: Signals.const({ min: 0, max: 100 }), on_input: Signals.handle(|value| [cells.level.set(value)]), width: Fill }),
								Ui.text("${cells.level.signal()}", { digits: Monospaced, align: Trailing, width: Fixed(32) }),
							],
						),
						Ui.progress_bar(cells.level.signal().map(|n| Determinate({ completed: n.to_u64_wrap(), total: 100 })), { label: "Level progress" }),
					],
				),
			),
			section(
				"RANGES",
				Ui.vstack(
					{ spacing: 8, align: Fill },
					[
						ranged("Gain", cells.gain, { min: -12, max: 12 }),
						ranged("Zoom", cells.zoom, { min: 0, max: 1000 }),
					],
				),
			),
			section(
				"ACTIVITY",
				Ui.hstack(
					{ spacing: 12, width: Fill },
					[
						Ui.checkbox("Working", { checked: cells.busy.signal(), on_change: Signals.handle(|on| [cells.busy.set(on)]) }),
						Ui.progress_spinner(cells.busy.signal().map(|on| if (on) Indeterminate else Idle), { label: "Working activity", size: Small }),
					],
				),
			),
		],
	)

text_page : () -> Elem(Signals.StoreRoot(_))
text_page = ||
	section(
		"NOTES",
		Ui.vstack(
			{ spacing: 6, align: Fill },
			[
				Ui.text_area(cells.notes.signal(), { label: "Notes", on_input: Signals.handle(|typed| [cells.notes.set(typed)]), enabled: cells.entry_enabled.signal(), height: AtLeast(140) }),
				Ui.text(cells.notes.signal().map(summary), theme.caption),
				entries(),
			],
		),
	)

## The counters make duplicate action and delegate callbacks visible.
entries : () -> Elem(Signals.StoreRoot(_))
entries = || {
	enabled = cells.entry_enabled.signal()
	edited = |cell| Signals.handle(|value| [cell.set(value), cells.edits.update(|n| n + 1)])
	cities = cells.query.signal().map(|query| if (query == "north") ["", "North\nSydney", "Perth"] else ["Paris", "Lisbon"])
	Ui.form(
		{ align: Fill, on_submit: Signals.handle(|_| [cells.submits.update(|n| n + 1)]) },
		[
			Ui.checkbox("Enable fields", { checked: enabled, on_change: Signals.handle(|on| [cells.entry_enabled.set(on)]) }),
			Ui.secure_field(cells.password.signal(), { label: "Password", placeholder: "Password", on_input: edited(cells.password), enabled, width: Fill }),
			Ui.search_field(cells.query.signal(), { label: "Find cities", placeholder: "Find cities", on_input: edited(cells.query), enabled, width: Fill }),
			Ui.combo_box(cells.city.signal(), { label: "City", placeholder: "City", suggestions: cities, on_input: edited(cells.city), enabled, width: Fill }),
			Ui.text("City: ${cells.city.signal()}", {}),
			Ui.text("Edits: ${cells.edits.signal()} · Submissions: ${cells.submits.signal()}", theme.caption),
		],
	)
}

## Text styles and semantic colours, each named in its own look.
styles : () -> Elem(Signals.StoreRoot(_))
styles = ||
	Ui.vstack(
		{ spacing: 14, align: Fill },
		[
			section(
				"TEXT STYLES",
				Ui.vstack(
					{ spacing: 4 },
					[
						Ui.text("Large Title", { style: LargeTitle }),
						Ui.text("Title 1", { style: Title1 }),
						Ui.text("Headline", { style: Headline }),
						Ui.text("Body, the default", {}),
						Ui.text("Caption, in the secondary label colour", { style: Caption1, color: SecondaryLabel }),
						Ui.text("Monospaced 0123456789", { design: Monospaced }),
					],
				),
			),
			section(
				"COLOURS",
				Ui.vstack(
					{ spacing: 8 },
					[
						Ui.hstack(
							{ spacing: 10 },
							[("Red", Red), ("Orange", Orange), ("Yellow", Yellow), ("Green", Green), ("Teal", Teal), ("Blue", Blue), ("Indigo", Indigo), ("Purple", Purple), ("Pink", Pink), ("Slate", Adaptive({ light: 0x24404b, dark: 0x9fc3cf }))].map(swatch),
						),
						Ui.text(cells.pointed.signal().map(|name| if (name.is_empty()) "Point at a colour to name it" else name), theme.caption),
					],
				),
			),
		],
	)

## A small rounded square of one colour, which names itself while the
## pointer is over it.
swatch : (Str, Ui.Color) -> Elem(Signals.StoreRoot(_))
swatch = |(name, color)|
	Ui.hover(
		{ on_hover: Signals.handle(|inside| [cells.pointed.update(|shown| if (inside) name else if (shown == name) "" else shown)]) },
		Ui.box({ fill: Solid(color), radius: 6, padding: Zero, width: Fixed(26), height: Fixed(26) }, Ui.spacer()),
	)

## The shortcut count also changes the look of the enclosing native views.
shortcuts : () -> Elem(Signals.StoreRoot(_))
shortcuts = || {
	presses = cells.presses.signal()
	section(
		"SHORTCUTS",
		Ui.vstack_s(
			presses.map(|n| { spacing: if (n == 0) 8 else 20, align: Center, width: Fill }),
			[
				Ui.text("${presses}", { size: Fixed(48), weight: Light, digits: Monospaced }),
				Ui.hstack_s(
					presses.map(|n| { spacing: if (n == 0) 6 else 18 }),
					[
						Ui.image_s(
							"command",
							presses.map(
								|n| {
									color: if (n == 0) SecondaryLabel else Accent,
									description: Described(if (n == 0) "Command key" else if (n == 1) "" else "Repeated shortcut"),
								},
							),
						),
						Ui.text("Command-N counts a press, Command-K resets it.", theme.caption),
					],
				),
				Ui.list(
					{ label: "Keyboard shortcuts", opening_height: 80, height: Fixed(80) },
					# The two action labels are distinct.
					Signals.each(
						Signals.const(Signals.Rows.distinct(["Count a press", "Reset the count"], |label| label)),
						|row|
							Ui.row(
								{ selected: Signals.const(Unselected), on_select: Signals.handle_by(row.item(), |label, _| if (label == "Count a press") [cells.presses.update(|n| n + 1)] else [cells.presses.set(0)]) },
								[Ui.text(row.item(), {})],
							),
					),
				),
				reset_confirmation(),
				accessibility_sample(),
			],
		),
	)
}

## Each anchor exercises one edge and can independently refuse a request.
popovers : () -> Elem(Signals.StoreRoot(_))
popovers = || Ui.hstack(
	{ spacing: 12 },
	[
		popover_sample("Above", Above),
		popover_sample("Below", Below),
		popover_sample("Leading", Leading),
		popover_sample("Trailing", Trailing),
	],
)

## A popover of AppKit's own look, and one in a colour that is in its arrow too.
popover_background : () -> Elem(Signals.StoreRoot(_))
popover_background = || {
	sample = |label, edge, background| Signals.state(
		Bool.False,
		|open| Ui.popover(
			{
				label: Signals.const(label),
				edge,
				background,
				presentation: open.signal().map(|is_open| if (is_open) Presented else Dismissed),
				on_dismiss: open.update(|_| Bool.False),
				content: || Ui.vstack({ padding: All(12) }, [Ui.text(Signals.const("The ${label} popover"), {}), Ui.text("Oval leaves", { color: SecondaryLabel }), Ui.button(Signals.const("Close ${label}"), { on_press: open.update(|_| Bool.False) })]),
			},
			Ui.button(Signals.const("Open ${label}"), { on_press: open.update(|_| Bool.True) }),
		),
	)
	Ui.vstack(
		{ width: Fixed(420), height: Fixed(260), padding: All(20), align: Leading },
		[sample("usual", Trailing, Standard), Ui.spacer(), sample("green", Trailing, Solid(Adaptive({ light: 0xdcebd2, dark: 0x24351f })))],
	)
}

popover_sample : Str, Ui.PopoverEdge -> Elem(ctx)
popover_sample = |label, edge| Signals.state(
	{ open: Bool.False, held: Bool.False },
	|state| {
		Ui.popover(
			{
				label: Signals.const(label),
				edge,
				presentation: state.signal().map(|at| if (at.open) Presented else Dismissed),
				on_dismiss: state.update(|at| if (at.held) at else { ..at, open: Bool.False }),
				content: || Ui.tooltip(
					"Popover contents",
					Ui.vstack(
						{ padding: All(12) },
						[
							Ui.checkbox(
								"Keep open",
								{
									checked: state.signal().map(|at| at.held),
									on_change: state.set_value(|at, held| { ..at, held }),
								},
							),
							Ui.button("Close", { on_press: state.update(|_| { open: Bool.False, held: Bool.False }) }),
						],
					),
				),
			},
			Ui.button(Signals.const(label), { on_press: state.update(|at| { ..at, open: Bool.True }) }),
		)
	},
)

## Keep the count unchanged until the person answers the alert.
reset_confirmation : () -> Elem(Signals.StoreRoot(_))
reset_confirmation = || Signals.state(
	Bool.False,
	|asking|
		Ui.vstack(
			{ spacing: 0 },
			[
				Ui.button("Reset Count…", { on_press: asking.update(|_| Bool.True) }),
				Ui.alert(
					"Reset the count?",
					{
						presentation: asking.signal().map(|open| if (open) Presented else Dismissed),
						detail: "This sets the shortcut count to zero.",
						style: Warning,
						buttons: [
							{ title: "Keep Counting", role: Cancel, on_press: asking.update(|_| Bool.False) },
							{ title: "Reset", role: Destructive, on_press: Signals.handle(|_| [cells.presses.set(0)]).also(asking.update(|_| Bool.False)) },
						],
					},
				),
			],
		),
)

# TODO(omitted-signals)
## The gallery also exposes the contents of custom drawing and layout builders.
accessibility_sample : () -> Elem(Signals.StoreRoot(_))
accessibility_sample = || {
	submitted = Signals.handle(|_| [cells.presses.update(|n| n + 1)])
	section(
		"ACCESSIBLE CONTENT",
		Ui.scroll(
			{ opening_height: 204, height: Fixed(204) },
			Ui.vstack(
				{ spacing: 8, align: Fill },
				[
					Ui.hstack(
						{ spacing: 12 },
						[
							Ui.asset_image("mark.png", { description: Described("Sample artwork"), width: Fixed(48), height: Fixed(48) }),
							Ui.overlay(
								{},
								Ui.surface(Signals.const([]), { description: Described({ label: Signals.const("Sample drawing") }), background: Signals.const(UnderPageBackground), height: Fixed(48) }),
								Ui.text("Drawing caption", {}),
							),
						],
					),
					Ui.divider(),
					Ui.form(
						{ on_submit: submitted },
						[Ui.submit_button("Count from form", { enabled: Signals.const(Bool.True) })],
					),
					Ui.table_list(
						{ label: "Sample items", opening_height: 64, height: Fixed(64) },
						Rows(cells.sample_rows.rows),
						{ query: Signals.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key } },
						|_key, label| Ui.table_row({}, [Ui.text(label.signal(), {})]),
					),
					Ui.empty(),
				],
			),
		),
	)
}

summary : Str -> Str
summary = |notes| {
	lines = notes.split_on("\n").len()
	chars = notes.count_utf8_bytes()
	"${lines.to_str()} lines, ${chars.to_str()} bytes"
}

## A platform program can check its default page without a running host.
expect App.mounts(Signals.program(|| Signals.text("mount probe"))) > 0

## Count lines and UTF-8 bytes in the text area.
expect summary("a\nb") == "2 lines, 3 bytes"

## Pairs share a window so the spec has to address the intended control.
locators : () -> Elem(Signals.StoreRoot(_))
locators = || {
	off = Signals.const(Bool.False)
	range = Signals.const({ min: 0, max: 100 })
	Ui.vstack(
		{ align: Fill },
		[
			Ui.hstack(
				{},
				[
					Ui.dropdown(cells.fruit.signal(), { label: "Locked fruit", choices: Signals.const(Ui.choices(["Apple", "Banana"])), enabled: off, on_change: Signals.handle(|fruit| [cells.fruit.set(fruit)]) }),
					Ui.dropdown(cells.second_fruit.signal(), { label: "Second fruit", choices: Signals.const(Ui.choices(["Apple", "Banana"])), on_change: Signals.handle(|fruit| [cells.second_fruit.set(fruit)]) }),
					Ui.segmented("Locked", { label: "Locked mode", choices: Signals.const(Ui.choices(["Locked"])), enabled: off, on_change: Signals.handle(|_| []) }),
					Ui.image("leaf.fill", { color: Green }),
				],
			),
			Ui.hstack(
				{},
				[
					Ui.button("Locked button", { enabled: off, on_press: Signals.handle(|_| []) }),
					Ui.checkbox("Locked check", { enabled: off, checked: off, on_change: Signals.handle(|_| []) }),
					Ui.text_field("", { label: "Locked input", enabled: off, on_input: Signals.handle(|_| []) }),
				],
			),
			Ui.hstack(
				{},
				List.repeat(Ui.slider(Signals.const(0), { label: "Locked level", range, width: Fixed(52), enabled: off, on_input: Signals.handle(|_| []) }), 5).append(
					Ui.slider(cells.level.signal(), { label: "Locator level", range, width: Fixed(52), on_input: Signals.handle(|value| [cells.level.set(value)]) }),
				),
			),
			Ui.hstack(
				{},
				[
					Ui.progress_bar(cells.level.signal().map(|n| Determinate({ completed: n.to_u64_wrap(), total: 100 })), { label: "Locator progress" }),
					Ui.progress_bar(Signals.const(Determinate({ completed: 18446744073709551614, total: 18446744073709551615 })), { label: "Large integer progress" }),
					Ui.progress_spinner(Signals.const(Determinate({ completed: 3, total: 8 })), { label: "Loaded items", size: Small }),
				],
			),
			Ui.hstack(
				{},
				[
					Ui.file_button("Open first", { on_files: Signals.handle(|_| [cells.file_target.set("First file button")]) }),
					Ui.file_button("Open\ńSecond\t́", { on_files: Signals.handle(|_| [cells.file_target.set("Second file button")]) }),
					Ui.drop_zone({ on_drop: Signals.handle(|_| [cells.file_target.set("First drop zone")]) }, Ui.text("Drop first", {})),
					Ui.drop_zone({ on_drop: Signals.handle(|_| [cells.file_target.set("Second drop zone")]) }, Ui.text("Drop second", {})),
				],
			),
			Ui.hstack(
				{},
				[
					Ui.link("Licence", { on_press: Signals.handle(|_| [cells.file_target.set("Licence opened")]) }),
					Ui.link("Unavailable", { enabled: off, on_press: Signals.handle(|_| [cells.file_target.set("Disabled link activated")]) }),
					Ui.button("Help", { bezel: Help, on_press: Signals.handle(|_| [cells.file_target.set("Help opened")]) }),
				],
			),
			Ui.hstack(
				{},
				[
					Ui.disclosure(
						{ title: "Details", expanded: cells.details_open.signal(), on_toggle: Signals.handle(|open| [cells.details_open.set(open)]), width: Fixed(300) },
						|| Ui.vstack(
							{ align: Fill, width: Fixed(80) },
							[
								Ui.asset_image("mark.png", { description: Described("Disclosure artwork"), width: Fill, height: Fixed(20) }),
								Signals.state(
									"third",
									|choice| Ui.vstack(
										{ align: Fill },
										[
											Ui.dropdown(
												choice.signal(),
												{
													label: "Beverage",
													choices: Signals.const([{ key: "first", label: "Tea" }, { key: "second", label: "Tea" }, { key: "third", label: "Juice" }]),
													on_change: choice.set_value(|_, key| key),
												},
											),
											Ui.text("Key ${choice.signal()}", {}),
										],
									),
								),
								Signals.state(
									Bool.False,
									|checked| Ui.checkbox("Local check", { checked: checked.signal(), on_change: checked.set_value(|_, value| value) }),
								),
							],
						),
					),
					Ui.disclosure({ title: "Locked details", expanded: off, enabled: off, on_toggle: Signals.handle(|_| []) }, || Ui.empty()),
					Ui.group_box(
						{ title: "", padding: Each({ top: 3, leading: 7, bottom: 5, trailing: 11 }) },
						Signals.when(cells.details_open.signal(), || Ui.text("Inside the box", {}), || Ui.empty()),
					),
				],
			),
			Ui.text(cells.file_target.signal(), {}),
			Ui.hstack({}, [locator_list("First"), locator_list("Second")]),
			popovers(),
		],
	)
}

locator_list : Str -> Elem(Signals.StoreRoot(_))
locator_list = |title| {
	items = List.repeat({}, 24).map_with_index(|_, i| "${title} row ${i.to_str()}")
	Ui.list(
		{ label: Signals.const("${title} rows"), opening_height: 72, height: Fixed(72), width: Fixed(240) },
		Signals.each(
			Signals.const(Signals.Rows.by_position(items)),
			|row| Ui.row({ selected: Signals.const(Unselected), on_select: Signals.does([]) }, [Ui.text(row.item(), {})]),
		),
	)
}

## Try an independent divider, a controlled split and a split narrower
## than the requested minimums. The first two can be embedded in other panes.
panes : () -> Elem(Signals.StoreRoot(_))
panes = ||
	Ui.vstack(
		{ spacing: 10 },
		[
			# tag::split-divider[]
			Ui.split(
				{ opening_primary: 220, min_primary: 100, min_secondary: 120, remember: Remember("library"), height: Fixed(90) },
				{
					primary: Ui.vstack(
						{},
						[
							Ui.text("Library", {}),
							Ui.checkbox("Details", { checked: cells.show_details.signal(), on_change: Signals.handle(|on| [cells.show_details.set(on)]) }),
						],
					),
					secondary: Ui.box({ width: Fill, height: Fill }, Signals.when(cells.show_details.signal(), || Ui.text("Details", {}), || Ui.empty())),
				},
			),
			# end::split-divider[]
			# tag::controlled-split[]
			Ui.split(
				{
					axis: Stacked,
					divider: Thick,
					height: Fixed(180),
					opening_primary: 90,
					min_primary: 60,
					min_secondary: 60,
					collapsed: cells.pane.signal(),
					on_collapse: Handled(Signals.handle(|state| [cells.pane.set(state)])),
				},
				{
					primary: Ui.box({ width: Fill, height: Fill }, Ui.button("Preview", { focus_name: Named("preview"), on_press: Signals.handle(|_| [cells.pane.set(SecondCollapsed)]) })),
					secondary: Ui.box({ width: Fill, height: Fill }, Ui.text_field(cells.notes.signal(), { label: "Notes", placeholder: "Notes", on_input: Signals.handle(|value| [cells.notes.set(value)]) })),
				},
			),
			# end::controlled-split[]
			Ui.shortcut([Ui.command_key("p")], { on_key: Signals.handle(|_| [cells.focus_requests.post(Focus("preview"))]) }),
			Ui.hstack(
				{ spacing: 10 },
				[
					Ui.button("Hide preview", { on_press: Signals.handle(|_| [cells.pane.set(FirstCollapsed)]) }),
					Ui.button("Hide notes", { on_press: Signals.handle(|_| [cells.pane.set(SecondCollapsed)]) }),
					Ui.button("Show both", { on_press: Signals.handle(|_| [cells.pane.set(Expanded)]) }),
				],
			),
			Ui.split(
				{ divider: PaneSplitter, divider_tint: Signals.const(Tinted(Teal)), width: Fixed(180), height: Fixed(56) },
				{ primary: Ui.text("A", {}), secondary: Ui.text("B", {}) },
			),
		],
	)

## Native responders and their recovery across layout and list changes.
focus_gallery : () -> Elem(Signals.StoreRoot(_))
focus_gallery = || Signals.when(cells.focus_row_order.signal(), || framed_focus_row(), || focus_behaviour())

focus_behaviour : () -> Elem(Signals.StoreRoot(_))
focus_behaviour = || {
	items = List.repeat({}, 24).map_with_index(|_, i| "Focus row ${(i + 1).to_str()}")
	Ui.vstack(
		{ align: Fill },
		[
			Ui.button("Show more rows", { on_press: Signals.handle(|_| [cells.focus_more.set(Bool.True)]) }),
			Ui.button("Disable next", { on_press: Signals.handle(|_| [cells.focus_enabled.set(Bool.False)]) }),
			Ui.button("Can disable", { focus_name: Named("can-disable"), enabled: cells.focus_enabled.signal(), on_press: Signals.handle(|_| []) }),
			Ui.button("Hide next", { on_press: Signals.handle(|_| [cells.focus_visible.set(Bool.False)]) }),
			Signals.when(cells.focus_visible.signal(), || Ui.button("Can hide", { focus_name: Named("can-hide"), on_press: Signals.handle(|_| []) }), || Ui.empty()),
			Ui.scroll(
				{ height: Fixed(128) },
				Ui.vstack(
					{ align: Fill },
					[
						Ui.box({ height: Fixed(154) }, Ui.empty()),
						Ui.text_area(cells.notes.signal(), { label: "Focus notes", on_input: Signals.handle(|typed| [cells.notes.set(typed)]), height: Fixed(80), focus_name: Named("notes") }),
					],
				),
			),
			Ui.list(
				{ label: "Focusable rows", height: Fixed(100), focus_name: Named("focus-list") },
				Signals.each(
					cells.focus_more.signal().map(|more| Signals.Rows.by_position(if (more) items else items.take_first(2))),
					|row| Ui.row({ selected: Signals.const(Unselected), on_select: Signals.does([]) }, [Ui.button(row.item(), { focus_name: Named(row.item()), on_press: Signals.handle(|_| []) })]),
				),
			),
			Ui.button("After list", { focus_name: Named("after-list"), on_press: Signals.handle(|_| []) }),
			Ui.button("Check row order", { on_press: Signals.handle(|_| [cells.focus_row_order.set(Bool.True)]) }),
			Signals.when(
				cells.focus_draft.signal(),
				|| Ui.text_field("", { label: "Mounted this turn", placeholder: "Mounted this turn", on_input: Signals.handle(|_| []), focus_name: Named("new-draft") }),
				|| Ui.empty(),
			),
			Ui.shortcut([Ui.command_key("j")], { on_key: Signals.handle(|_| [cells.focus_draft.set(Bool.True), cells.focus_requests.post(Focus("new-draft"))]) }),
			Ui.shortcut([Ui.command_key("e")], { on_key: Signals.handle(|_| [cells.focus_requests.post(Focus("notes"))]) }),
			Ui.shortcut([Ui.command_key("d")], { on_key: Signals.handle(|_| [cells.focus_requests.post(Focus("can-disable"))]) }),
			Ui.shortcut([Ui.command_key("u")], { on_key: Signals.handle(|_| [cells.focus_visible.set(Bool.False), cells.focus_requests.post(Focus("can-hide"))]) }),
			Ui.shortcut([Ui.command_key("l")], { on_key: Signals.handle(|_| [cells.focus_requests.post(SelectText("after-list"))]) }),
			Ui.shortcut([Ui.command_key("b")], { on_key: Signals.handle(|_| [cells.focus_requests.post(Blur("notes"))]) }),
			Ui.shortcut([Ui.command_key("1")], { on_key: Signals.handle(|_| [cells.focus_requests.post(Focus("Focus row 1"))]) }),
			Ui.shortcut([Ui.command_key("2")], { on_key: Signals.handle(|_| [cells.focus_requests.post(Focus("focus-list"))]) }),
		],
	)
}

## Keep the row's two native controls while swapping their layout positions.
framed_focus_row : () -> Elem(Signals.StoreRoot(_))
framed_focus_row = || {
	actions = cells.focus_reverse.signal().map(|reverse| Signals.Rows.distinct(if (reverse) ["Second", "First"] else ["First", "Second"], |action| action))
	Ui.vstack(
		{ align: Fill },
		[
			Ui.button("Swap row controls", { on_press: Signals.handle(|_| [cells.focus_reverse.set(Bool.True)]) }),
			Ui.list(
				{ label: "Row actions", height: Fixed(80) },
				Ui.row(
					{ selected: Signals.const(Unselected), on_select: Signals.does([]) },
					[
						Signals.each(actions, |action|
							Ui.button(action.item(), { width: Fixed(135), height: Fixed(28), on_press: Signals.handle(|_| []) })),
					],
				),
			),
		],
	)
}

forms : () -> Elem(Signals.StoreRoot(_))
forms = || {
	toggle = Signals.handle(|_| [cells.grid_optional.update(|show| !show)])
	Ui.vstack(
		{ align: Fill },
		[
			Ui.form_grid(
				{ columns: [Trailing, Fill], width: Fill },
				[
					Ui.form_row([
						Ui.text("Name", {}),
						Ui.text_field(cells.grid_name.signal(), { label: "Name", placeholder: "Name", on_input: Signals.handle(|name| [cells.grid_name.set(name)]) }),
					]),
					Signals.when(
						cells.grid_optional.signal(),
						|| Ui.form_row([
							Ui.text("Company", {}),
							Ui.text_field(cells.grid_company.signal(), { label: "Company", placeholder: "Company", on_input: Signals.handle(|company| [cells.grid_company.set(company)]) }),
						]),
						|| Ui.empty(),
					),
					Ui.form_row([
						Ui.text("Phone number", {}),
						Ui.text_field(cells.grid_phone.signal(), { label: "Phone number", placeholder: "Phone number", on_input: Signals.handle(|phone| [cells.grid_phone.set(phone)]) }),
					]),
					Signals.when(
						cells.grid_optional.signal(),
						|| Ui.form_row([Ui.divider()]),
						|| Ui.empty(),
					),
					Ui.form_row([]),
				],
			),
			Ui.button("Toggle company", { on_press: toggle }),
			Ui.form_grid(
				{ columns: [Leading, Center, Trailing], baseline: Unaligned, row_spacing: 4, column_spacing: 12 },
				[Ui.form_row([Ui.text("Home", {}), Ui.text("Work", {}), Ui.text("Other", {})])],
			),
			Ui.form_grid({}, []),
		],
	)
}

## A child without a fixed size comes and goes beside children that have one,
## and the only child leaves a stack that is inside another.
fixed_children : () -> Elem(Signals.StoreRoot(_))
fixed_children = || {
	fixed = || Ui.box({ fill: Accent, width: Fixed(40), height: Fixed(20) }, Ui.empty())
	Ui.vstack(
		{},
		[
			Ui.checkbox("Note", { checked: cells.grid_optional.signal(), on_change: Signals.handle(|on| [cells.grid_optional.set(on)]) }),
			Ui.vstack({}, [fixed(), fixed(), Signals.when(cells.grid_optional.signal(), || Ui.text("Beside the boxes", {}), || Ui.empty())]),
			Ui.checkbox("Last box", { checked: cells.show_details.signal(), on_change: Signals.handle(|on| [cells.show_details.set(on)]) }),
			Ui.vstack({}, [Ui.vstack({}, [Signals.when(cells.show_details.signal(), || fixed(), || Ui.empty())])]),
		],
	)
}

## Boxes that take the room up to a limit, across and down, in stacks of each alignment,
## beside others that fill, and in a scroll area.
fill_at_most : () -> Elem(Signals.StoreRoot(_))
fill_at_most = || {
	bar = |fill, width, height| Ui.box({ fill, width, height, padding: Zero, radius: 4 }, Ui.empty())
	limited = || bar(Accent, FillAtMost(280), Fixed(20))
	Ui.vstack(
		{ width: Fill, height: Fill, align: Fill, padding: All(12) },
		[
			Ui.vstack({ align: Leading, width: Fill }, [limited()]),
			Ui.vstack({ align: Center, width: Fill }, [limited()]),
			Ui.vstack({ align: Trailing, width: Fill }, [limited()]),
			Ui.hstack({ width: Fill }, [bar(Green, Fill, Fixed(20)), limited(), bar(Green, Fill, Fixed(20))]),
			Ui.vstack({ align: Center, width: Fill }, [Ui.scroll({ width: FillAtMost(400), height: Fixed(60) }, Ui.vstack({ align: Center, width: Fill }, [limited()]))]),
			Ui.hstack({ width: Fill, height: Fill, align: Center }, [bar(Purple, Fixed(60), FillAtMost(120)), bar(Purple, Fixed(60), Fill)]),
		],
	)
}

## The designs of the system font in everything that takes one, a symbol in several
## colours and weights, and a zone that shows no outline.
designs : () -> Elem(Signals.StoreRoot(_))
designs = || {
	is_strong = cells.grid_optional.signal()
	faces = [("Proportional", Proportional), ("Rounded", Rounded), ("Serif", Serif), ("Monospaced", Monospaced)]
	Ui.vstack(
		{},
		[
			Ui.checkbox("Strong", { checked: is_strong, on_change: Signals.handle(|on| [cells.grid_optional.set(on)]) }),
			Ui.hstack({}, faces.map(|(name, design)| Ui.text(Signals.const(name), { design, style: Title2, weight: Semibold }))),
			Ui.hstack({}, faces.map(|(name, design)| Ui.text(Signals.const("${name} 1:11"), { design, digits: Monospaced }))),
			Ui.text_s("Follows the switch", is_strong.map(|on| if (on) { design: Rounded, digits: Monospaced } else {})),
			Ui.status_text("Saved 11 times", { text: { design: Rounded, digits: Monospaced } }),
			Ui.editable_text("Serif name", { design: Serif, on_commit: Signals.handle(|_| []) }),
			Ui.text_area(cells.notes.signal(), { label: "Rounded notes", design: Rounded, on_input: Signals.handle(|typed| [cells.notes.set(typed)]), height: Fixed(48) }),
			Ui.surface(Signals.const([Text({ text: "11:11", at: { x: 60, y: 20 }, size: 24, design: Rounded, digits: Monospaced })]), { description: Decorative, width: Fixed(120), height: Fixed(40) }),
			Ui.hstack(
				{},
				[
					Ui.image("person.crop.circle.badge.plus", { color: Accent, style: Title1 }),
					Ui.image("person.crop.circle.badge.plus", { color: Accent, rendering: Hierarchical, style: Title1 }),
					Ui.image("person.crop.circle.badge.plus", { color: Green, rendering: TwoColors(SecondaryLabel), style: Title1 }),
					Ui.image("cloud.sun.rain.fill", { color: Gray, rendering: ThreeColors(Yellow, Blue), style: Title1 }),
					Ui.image("exclamationmark.triangle.fill", { rendering: Multicolor, style: Title1, description: Described("Warning") }),
					Ui.image("star", { weight: Heavy, style: Title1 }),
					Ui.image_s("star.square.fill", is_strong.map(|on| if (on) { color: Red, rendering: Hierarchical, weight: Bold, description: Described("Follows the switch") } else { description: Described("Follows the switch") })),
				],
			),
			Ui.drop_zone({ on_drop: Signals.handle(|_| [cells.file_target.set("Quiet drop zone")]), outline: WhileDragging, radius: 4 }, Ui.text(cells.file_target.signal(), {})),
		],
	)
}

## A design for all that is in a part of the page, with a part in it that has its own.
fonts : () -> Elem(Signals.StoreRoot(_))
fonts = || {
	is_serif = cells.grid_optional.signal()
	nothing = Signals.handle(|_| [])
	Ui.vstack(
		{},
		[
			Ui.checkbox("Serif", { checked: is_serif, on_change: Signals.handle(|on| [cells.grid_optional.set(on)]) }),
			Ui.font(
				{ design: is_serif.map(|on| if (on) Serif else Monospaced) },
				Ui.vstack(
					{},
					[
						Ui.wrap({ width: Fixed(400) }, [Ui.button("Export", { on_press: nothing }), Ui.text("Pages", {})]),
						Ui.wrap(
							{ width: Fixed(400) },
							[
								Ui.text("Page 11", { digits: Monospaced }),
								Ui.text("Usual", { design: Proportional }),
								Ui.font({ design: Signals.const(Rounded) }, Ui.button("Round", { on_press: nothing })),
							],
						),
						Ui.list(
							{ label: "Rows", height: Fixed(80) },
							Signals.each(
								Signals.const(Signals.Rows.distinct(List.repeat({}, 60).map_with_index(|_, at| at.to_str()), |at| at)),
								|line| Ui.row({ selected: Signals.const(Unselected), on_select: Signals.handle(|_| []) }, [Ui.text(line.item().map(|at| "Row ${at}"), { style: Title1 })]),
							),
						),
					],
				),
			),
		],
	)
}

## The same views twice: with their usual props, which a builder doesn't send, and
## with signals that vary and give the same props, which are always sent.
usual_props : () -> Elem(Signals.StoreRoot(_))
usual_props = || {
	varying = cells.grid_optional.signal()
	Ui.vstack(
		{},
		[
			Ui.checkbox("Send every prop", { checked: varying, on_change: Signals.handle(|on| [cells.grid_optional.set(on)]) }),
			Ui.text_s("Large when sent", varying.map(|on| if (on) { size: Fixed(24) } else {})),
			Signals.when(varying, || usual_samples(Bool.True), || usual_samples(Bool.False)),
		],
	)
}

given : Bool, a -> Signal(Signals.StoreRoot(_), a)
given = |varying, value| if (varying) cells.presses.signal().map(|_| value) else Signals.const(value)

usual_samples : Bool -> Elem(Signals.StoreRoot(_))
usual_samples = |varying| {
	enabled = given(varying, Bool.True)
	Ui.group_box(
		{ title: "Samples" },
		Ui.vstack_s(
			given(varying, {}),
			[
				Ui.text_s("Plain text", given(varying, {})),
				Ui.hstack_s(
					given(varying, {}),
					[
						Ui.image_s("star.fill", given(varying, {})),
						Ui.asset_image_s("mark.png", given(varying, { description: Decorative, width: Fixed(40), height: Fixed(40) })),
						Ui.box_s(given(varying, {}), Ui.text("In a box", {})),
					],
				),
				Ui.button("Press", { enabled, on_press: Signals.handle(|_| []) }),
				Ui.link("Follow", { enabled, on_press: Signals.handle(|_| []) }),
				Ui.checkbox("Check", { enabled, checked: Signals.const(Bool.False), on_change: Signals.handle(|_| []) }),
				Ui.toggle_switch("Switch", { enabled, checked: Signals.const(Bool.False), on_change: Signals.handle(|_| []) }),
				Ui.text_field("", { enabled, label: "Field", on_input: Signals.handle(|_| []) }),
				Ui.search_field("", { enabled, label: "Search", on_input: Signals.handle(|_| []) }),
				Ui.dropdown("One", { enabled, label: "Choice", choices: Signals.const(Ui.choices(["One", "Two"])), on_change: Signals.handle(|_| []) }),
				Ui.slider(Signals.const(3), { enabled, label: "Slider", range: Signals.const({ min: 0, max: 10 }), on_input: Signals.handle(|_| []) }),
				Ui.stepper(Signals.const(3), { enabled, label: "Stepper", range: Signals.const({ min: 0, max: 10 }), on_change: Signals.handle(|_| []) }),
				Ui.date_picker(cells.picked_date.signal(), { enabled, label: "Date", min: given(varying, NoLimit), max: given(varying, NoLimit), on_change: Signals.handle(|_| []) }),
			],
		),
	)
}

## Boxes with a material, a gradient, a shadow, lines on single sides and an opacity.
## The first one gets and loses them all, and the last one can't be seen.
panels : () -> Elem(Signals.StoreRoot(_))
panels = || {
	styled = cells.grid_optional.signal()
	name = |title| Ui.text(Signals.const(title), {})
	Ui.vstack(
		{ spacing: 24, padding: All(24), align: Leading },
		[
			Ui.checkbox("Styled", { checked: styled, on_change: Signals.handle(|on| [cells.grid_optional.set(on)]) }),
			Ui.box_s(
				styled.map(
					|on| if on {
						{ fill: Gradient({ colors: [Blue, Purple], direction: ToTrailing }), shadow: DropShadow({ blur: 12, down: 4 }), border: Sides({ colors: All(Orange), widths: { leading: 4 } }), opacity: 0.8 }
					} else {
						{}
					},
				),
				name("Changing"),
			),
			Ui.box({ fill: Material(Popover), border: Line({ color: Separator, width: 1 }), shadow: DropShadow({}) }, name("Material")),
			Ui.box({ fill: MaterialBehindWindow(Sidebar), radius: 0 }, name("Sidebar material")),
			Ui.box({ fill: Gradient({ colors: [Red, Yellow, Green] }), border: Dashed({ color: Label, width: 2 }) }, name("Three colours")),
			Ui.box({ fill: Clear, radius: 0, border: Sides({ colors: All(Separator), widths: { top: 1, bottom: 1 } }) }, name("Ruled")),
			Ui.box({ radius: 0, border: Sides({ colors: Each({ top: Blue, leading: Green, bottom: Red, trailing: Orange }), widths: { top: 2, leading: 2, bottom: 2, trailing: 2 } }) }, name("Raised")),
			Ui.box({ opacity: 0 }, Ui.button("Unseen", { on_press: Signals.handle(|_| [cells.presses.update(|n| n + 1)]) })),
			Ui.button("Faced", { bezel: Face({ fill: Solid(Purple), radius: 99, color: Adaptive({ light: 0xFFFFFF, dark: 0xFFFFFF }) }), icon: Symbol("plus"), on_press: Signals.handle(|_| [cells.presses.update(|n| n + 1)]) }),
			Ui.menu_button("Faced menu", { bezel: Face({ border: Line({ color: Purple, width: 1 }), radius: 0, pressed: Look({ fill: Solid(Yellow), border: NoBorder, color: Label }) }), items: [Ui.menu_action({ title: "Press", on_run: Signals.handle(|_| [cells.presses.update(|n| n + 1)]) })] }),
			Ui.text("Pressed ${cells.presses.signal()}", {}),
		],
	)
}

## Every second row has a large text and a wide box. A row that scrolls into sight
## is mounted then, while a row of the other kind leaves, and shows its own props.
unlike_rows : () -> Elem(Signals.StoreRoot(_))
unlike_rows = ||
	Ui.list(
		{ label: "Unlike rows", height: Fixed(176) },
		Signals.each(
			Signals.const(Signals.Rows.distinct((0.U64).until(200).collect(), |id| id.to_str())),
			|row| {
				name = row.item().map(|id| "Row ${id.to_str()}")
				Ui.row(
					{ selected: Signals.const(Unselected), on_select: Signals.handle(|_| []) },
					[
						Signals.when(
							row.item().map(|id| id % 2 == 0),
							|| Ui.box({ padding: Zero, radius: 0, fill: Clear }, Ui.text(name, { size: Fixed(24), width: Fixed(200) })),
							|| Ui.box({}, Ui.text(name, {})),
						),
					],
				)
			},
		),
	)

## Resizable flows keep their native controls and expose them in reading order.
flow_gallery : () -> Elem(Signals.StoreRoot(_))
flow_gallery = ||
	Ui.vstack(
		{ width: Fill },
		[
			# tag::flow-wrap[]
			Ui.wrap(
				{ spacing_x: 8, align: Center },
				[
					Ui.text_field(cells.query.signal(), { label: "Tag name", placeholder: "Tag name", width: Fixed(205), on_input: Signals.handle(|value| [cells.query.set(value)]) }),
					Ui.button("Apply tag", { width: Fixed(205), on_press: Signals.handle(|_| [cells.presses.update(|n| n + 1)]) }),
					Ui.text(cells.presses.signal().map(|n| n.to_str()), { width: Fixed(205) }),
					Ui.shortcut([Ui.command_key("n")], { on_key: Signals.handle(|_| [cells.presses.update(|n| n + 1)]) }),
				],
			),
			# end::flow-wrap[]
			# tag::flow-grid[]
			Ui.grid(
				{ columns: AutoFill({ min_width: 195 }) },
				[
					Ui.button("First card", { on_press: Signals.handle(|_| [cells.presses.update(|n| n + 1)]) }),
					Ui.shortcut([Ui.command_key("k")], { on_key: Signals.handle(|_| [cells.presses.set(0)]) }),
					Ui.text("Grid card", {}),
					Ui.text("Another card", {}),
				],
			),
			# end::flow-grid[]
			Ui.wrap(
				{ width: Fixed(250), align: Center, padding: All(6) },
				[
					Ui.box({ width: Fixed(300), height: Fixed(15) }, Ui.empty()),
					Ui.box({ width: Fixed(80), height: Fixed(12) }, Ui.empty()),
				],
			),
			Ui.wrap(
				{ line_align: Center },
				[
					Ui.box({ width: Fixed(80), height: Fixed(30) }, Ui.empty()),
					Ui.box({ width: Fixed(80), height: Fixed(12) }, Ui.empty()),
				],
			),
			Ui.wrap({ padding: All(6) }, []),
			Ui.grid({ columns: FixedColumns(4), padding: All(6) }, []),
			Ui.wrap(
				{},
				[
					Ui.text("This heading uses all the available width. Its text takes several lines in a narrow window.", { overflow: Wrap, width: Fill }),
					Ui.grid(
						{ width: Auto, columns: AutoFill({ min_width: 220 }) },
						[Ui.text("Nested card", {}), Ui.text("Second nested card", {})],
					),
				],
			),
		],
	)

## Short native scroll areas whose content extends beyond the viewport.
scroll_gallery : () -> Elem(Signals.StoreRoot(_))
scroll_gallery = || {
	cards = ["First card", "Second card", "Third card", "Last card"]
	padding = Ui.box({ height: Fixed(132), padding: Zero }, Ui.empty())
	Ui.vstack(
		{ spacing: 12, align: Fill },
		[
			Ui.scroll(
				{ axis: Horizontal, opening_width: 820, height: Fixed(64), spacing: 8 },
				Signals.each(
					Signals.const(Signals.Rows.distinct(cards, |title| title)),
					|row| Ui.box(
						{ width: Fixed(224), height: Fixed(44), padding: All(6) },
						Ui.button(row.item(), { on_press: Signals.handle(|_| []), enabled: Signals.const(Bool.True) }),
					),
				),
			),
			Ui.scroll(
				{ axis: Both, opening_width: 0, height: Fixed(90) },
				Ui.vstack(
					{},
					[
						Ui.text("Preview start", {}),
						padding,
						Ui.hstack(
							{},
							[
								Ui.text(
									"012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789",
									{ design: Monospaced, overflow: Clip },
								),
								Ui.text("Far corner", {}),
							],
						),
					],
				),
			),
			Ui.scroll(
				{ opening_width: 4000, height: Fixed(80) },
				Ui.vstack({}, [Ui.text("Vertical start", {}), padding, Ui.text("Vertical end", {})]),
			),
			Ui.scroll({ axis: Both, opening_width: 0, height: Fixed(40) }, Ui.empty()),
			Ui.scroll(
				{ axis: Horizontal, opening_width: 0, height: Fixed(40) },
				Ui.hstack(
					{},
					[
						Ui.text(
							"01234567890123456789012345678901234567890123456789012345678901234567890123456789",
							{ design: Monospaced, overflow: Clip },
						),
						Ui.text("Resize end", {}),
					],
				),
			),
		],
	)
}

## The section is longer than the table's held window. Scrolling to
## row 300 evicts the only header even under the Floating policy.
long_section : {} -> Table(U64, Str)
long_section = |_| {
	rows = (0.U64).until(401).map(|key| { key, row: if (key == 0) "Long section" else "Item ${key.to_str()}" }).collect()
	Table.from_list(rows) ?? crash "Section keys must be unique."
}

sections : () -> Elem(Signals.StoreRoot(_))
sections = ||
	Ui.table_list(
		{ label: "Sectioned rows", section_headers: Floating, height: Fixed(176), sort: Signals.const(Unsorted) },
		SelectOne({ table: cells.sample_rows }),
		{ query: Signals.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key } },
		|key, label| Ui.table_row({ kind: key.map(|k| if (k == 0) SectionHeader else Item) }, [Ui.text(label.signal(), {})]),
	)

## Header and first item have different keys in the same flat table.
expect {
	rows = long_section({})
	rows.len() == 401 and rows.get(0) == Ok("Long section") and rows.get(1) == Ok("Item 1")
}

numbered_rows : U64 -> Table(U64, Str)
numbered_rows = |count| Table.from_list((0.U64).until(count).map(|key| { key: key + 1, row: "Row ${(key + 1).to_str()}" }).collect()) ?? crash "Row keys must be unique."

# tag::select-many[]
## The user selects any rows but the fourth, which the app refuses.
many_selection : () -> Elem(Signals.StoreRoot(_))
many_selection = || {
	rows = cells.sample_rows
	Ui.vstack(
		{ align: Fill },
		[
			Ui.table_list(
				{ label: "Several rows", sort: Signals.const(Unsorted), height: Fixed(176) },
				SelectMany({
					table: rows,
					on_change: Handled(Signals.handle(|_| [rows.selection.remove([4])])),
					on_activate: Handled(Signals.handle(|key| [cells.opened_row.set("Opened ${key.to_str()}")])),
				}),
				{ query: Signals.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key } },
				|_, label| Ui.table_row({}, [Ui.text(label.signal(), {})]),
			),
			Ui.text(rows.selection.len_with_hidden().map(|count| "${count.to_str()} selected"), {}),
			Ui.text(cells.opened_row.signal(), {}),
		],
	)
}

# end::select-many[]

## A list that shows more rows than it gets at first.
tall_list : () -> Elem(Signals.StoreRoot(_))
tall_list = || {
	{ query, plan } = all_samples()
	Ui.table_list({ label: "Tall rows", height: AtLeast(120) }, Rows(cells.sample_rows.rows), { query, plan }, |_, name| Ui.table_row({}, [Ui.text(name.signal(), {})]))
}

# tag::delete-shown[]
## A person acts on rows that the list doesn't hold yet, faster than they
## load. The keys are the positions, and Delete names the rows it would remove.
quick_rows : () -> Elem(Signals.StoreRoot(_))
quick_rows = || {
	rows = cells.sample_rows
	{ query, plan } = all_samples()
	quick_page(
		Ui.table_list(
			{ label: "Samples", height: Fixed(176) },
			SelectMany({ table: rows, on_change: Handled(Signals.handle_shown(rows, all_samples(), |keys, _| [cells.chosen.set(keys.collect())])) }),
			{ query, plan },
			|_, name| Ui.table_row({}, [Ui.text(name.signal(), {})]),
		),
		Signals.handle_shown(rows, all_samples(), |keys, _| [cells.deleted.set("Deleted ${shown_ids(keys.collect())}")]),
	)
}

# end::delete-shown[]

# tag::move-selected[]
## Rows in the user's order. The query names a row that the list hides.
ordered_list : () -> Elem(Signals.StoreRoot(_))
ordered_list = || {
	steps = cells.steps
	hidden = || cells.query.signal()
	Ui.vstack(
		{ spacing: 8, align: Fill },
		[
			Ui.ordered_list({ label: "Steps", height: Fixed(176) }, SelectMany({ table: steps, on_move: Handled(Signals.handle(|{ keys, place }| [steps.rows.update(|table| table.apply(keys.map(|key| Move(key, place))))])), menu: |keys| [Ui.menu_action({ title: keys.map(|chosen| "Remove ${chosen.len().to_str()}"), on_run: Signals.handle_by(keys, |chosen, _| [steps.rows.update(|table| chosen.fold(table, |left, key| left.remove(key)))]) })] }), { query: hidden(), keep: is_shown }, |_, name| Ui.table_row({}, [Ui.text(name.signal(), {})])),
			Ui.button("Hide Cedar", { on_press: Signals.does([cells.query.set("Cedar")]) }),
			Ui.button("Show All", { on_press: Signals.does([cells.query.set("")]) }),
			Ui.button(
				"Move Down",
				{
					on_press: Signals.handle_shown_ordered(steps, { query: hidden(), keep: is_shown }, |keys, name| [steps.rows.update(|table| moved_down(table, name, keys.collect()))]).from_payload_by(hidden(), |name, _| name),
				},
			),
		],
	)
}

is_shown : Str -> (U64, Str -> Bool)
is_shown = |hidden| |_, name| name != hidden

## Move the rows past the next one that the list shows. Rows that follow each
## other move together: the row after them goes before the first. Those at the end stay.
moved_down : OrderedTable(U64, Str), Str, List(U64) -> OrderedTable(U64, Str)
moved_down = |table, hidden, keys| {
	chosen = Set.from_list(keys)
	var $table = table
	var $first = NoRow
	for key in keys {
		first = match $first {
			NoRow => key
			Row(held) => held
		}
		match next_shown($table, hidden, key) {
			Ok(next) if chosen.contains(next) => {
				$first = Row(first)
			}
			Ok(next) => {
				$table = $table.move(next, Before(first))
				$first = NoRow
			}
			Err(Nowhere) => {}
		}
	}
	$table
}

next_shown : OrderedTable(U64, Str), Str, U64 -> Try(U64, [Nowhere])
next_shown = |table, hidden, key| {
	next = (table.neighbours(key) ? |_| Nowhere).after ? |_| Nowhere
	if (table.get(next) == Ok(hidden)) next_shown(table, hidden, next) else Ok(next)
}

# end::move-selected[]

# tag::board[]
## Two lists of one table. A row that is dropped goes to the list's column, and
## its field for the column decides which list shows it.
board : () -> Elem(Signals.StoreRoot(_))
board = || {
	cards = cells.cards
	column = |label, done|
		Ui.ordered_list(
			{ label, height: Fixed(176) },
			SelectMany({
				table: cards,
				on_move: Handled(Signals.handle(|{ keys, place }| [cards.rows.update(|table| dropped(table, keys, done, place))])),
			}),
			{ query: Signals.const(done), keep: |wanted| |_, card| card.done == wanted },
			|_, card| Ui.table_row({}, [Ui.text(card.signal().map(|c| c.title), {})]),
		)
	Ui.hstack({ spacing: 8 }, [column("To do", Bool.False), column("Done", Bool.True)])
}

Card : { title : Str, done : Bool }

dropped : OrderedTable(U64, Card), List(U64), Bool, Signals.Place(U64) -> OrderedTable(U64, Card)
dropped = |table, keys, done, place| keys.fold(table, |cards, key| cards.update(key, |card| { ..card, done })).apply(keys.map(|key| Move(key, place)))

# end::board[]

all_samples : () -> { query : Signal(ctx, {}), plan : ({} -> Signals.QueryPlan(U64, Str, U64)) }
	where [ctx.store : () -> Signals.Reach(ctx, _)]
all_samples = || { query: Signals.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key } }

## The same page over a list that holds every row, one of them selected. A key
## press reaches the row it leaves and the row it selects, and no other.
quick_list : () -> Elem(Signals.StoreRoot(_))
quick_list = || {
	choice = Signals.keyed_maybe(
		cells.chosen.signal().map(
			|ids| match ids {
				[id] => Selected(id.to_str())
				_ => Unselected
			},
		),
		Selected,
		Unselected,
	)
	quick_page(
		Ui.list(
			{ label: "Samples", height: Fixed(176) },
			Signals.each(
				Signals.const(Signals.Rows.distinct((0.U64).until(401).collect(), |id| id.to_str())),
				|row| Ui.row(
					{
						selected: choice.select(),
						on_select: Signals.handle_by(row.item(), |id, _| [cells.chosen.set([id])]),
					},
					[Ui.text(row.item().map(|id| "Item ${id.to_str()}"), {})],
				),
			),
		),
		Signals.handle_by(cells.chosen.signal(), |ids, _| [cells.deleted.set("Deleted ${shown_ids(ids)}")]),
	)
}

quick_page : Elem(Signals.StoreRoot(_)), Signals.HandlerOf(Signals.StoreRoot(_), Signals.Key) -> Elem(Signals.StoreRoot(_))
quick_page = |rows, on_delete|
	Ui.vstack(
		{},
		[
			rows,
			Ui.text(cells.chosen.signal().map(|ids| "Selected ${shown_ids(ids)}"), {}),
			Ui.text(cells.deleted.signal(), {}),
			Ui.shortcut([Ui.plain_key("Backspace")], { on_key: on_delete }),
		],
	)

shown_ids : List(U64) -> Str
shown_ids = |ids| Str.join_with(ids.map(|id| id.to_str()), ", ")

## A fixed-width grid keeps three tiles on each line. The final tile
## declines selection to show that the app owns the highlight.
tiles_gallery : () -> Elem(ctx)
	where [ctx.outside_rows : () -> Signals.OutsideRows(ctx)]
tiles_gallery = ||
	Signals.state(
		{ chosen: "Oak", notice: "Ready" },
		|state| Ui.vstack(
			{},
			[
				Ui.tiles(
					{
						label: "Trees",
						tile_size: { width: 92, height: 54 },
						width: Fixed(316),
						height: Fixed(150),
						padding: All(4),
						on_deselect: Handled(state.update(|_| { chosen: "", notice: "Cleared" })),
					},
					Signals.each(
						Signals.const(Signals.Rows.distinct(["Oak", "Elm", "Ash", "Fir", "Yew", "Pine"], |name| name)),
						|row| Ui.tile(
							{
								selected: state.lift_row().signal().map2(row.item(), |value, name| if (name == value.chosen) Selected else Unselected),
								on_select: state.lift_row().update_by(row.item(), |before, name| if (name == "Pine") { ..before, notice: "Refused" } else { chosen: name, notice: "Selected ${name}" }),
								on_activate: Handled(state.lift_row().update_by(row.item(), |before, name| { ..before, notice: "Opened ${name}" })),
							},
							[Ui.text(row.item(), {})],
						),
					),
				),
				Ui.text(state.signal().map(|value| value.notice), {}),
				Ui.edit_command(Delete, { on_run: state.update(|now| { ..now, notice: "Delete ${now.chosen}" }) }),
			],
		),
	)

## Keep the selection by key as the tile window moves.
# tag::tile-gallery[]
table_tiles_gallery : () -> Elem(Signals.StoreRoot(_))
table_tiles_gallery = || {
	choice = Signals.keyed_maybe(
		cells.tile_choice.signal().map(
			|picked| match picked {
				Nobody => Unselected
				Picked(id) => Selected(id)
			},
		),
		Selected,
		Unselected,
	)
	Ui.table_tiles(
		{
			label: "Samples",
			tile_size: { width: 96, height: 72 },
			height: Fixed(240),
			on_deselect: Handled(Signals.does([cells.tile_choice.set(Nobody)])),
		},
		{
			table: cells.sample_rows.rows,
			view: { query: Signals.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key } },
			tile: |key, name| Ui.tile(
				{
					selected: choice.lift().select(),
					on_select: Signals.handle_by(key, |id, _| [cells.tile_choice.set(Picked(id))]),
				},
				[Ui.text(name.signal(), {})],
			),
		},
	)
}

# end::tile-gallery[]

## One controlled row and a second row whose selection request is refused.
list_selection : Bool -> Elem(ctx)
list_selection = |conflict|
	Signals.state(
		{ chosen: Bool.True, status: "Ready" },
		|state| Ui.vstack(
			{},
			[
				Ui.list(
					{ label: "Selection rows", focus_name: Named("selection-rows"), on_deselect: Handled(state.update(|prior| { ..prior, chosen: Bool.False, status: "Deselected" })) },
					Signals.each(
						Signals.const(Signals.Rows.distinct(["Controlled row", "Refusing row"], |name| name)),
						|row| Ui.row(
							{
								selected: state.lift_row().signal().map2(row.item(), |value, name| if (name == "Controlled row") (if (value.chosen) Selected else Unselected) else if (conflict) Selected else Unselected),
								on_select: state.lift_row().update_by(row.item(), |prior, name| if (name == "Controlled row") { ..prior, chosen: Bool.True } else { ..prior, status: "Selection refused" }),
								on_activate: Handled(state.lift_row().update_by(row.item(), |prior, name| { ..prior, status: "Activated ${name}" })),
							},
							[Ui.text(row.item(), {})],
						),
					),
				),
				Ui.text(state.signal().map(|value| value.status), {}),
			],
		),
	)

## The app can leave the sort handler out or hear a request and refuse
## it. The displayed order stays ascending in both cases.
list_sort : Bool -> Elem(Signals.StoreRoot(_))
list_sort = |ignore|
	Signals.state(
		"No request",
		|last| Ui.vstack(
			{},
			[
				Ui.list(
					{
						label: "Requests",
						columns: Columns([
							{ key: "full name", heading: "Name", sort: Sortable },
							{ key: "note", heading: "Note" },
						]),
						sort: Signals.const(Ascending("full name")),
						on_sort: if ignore {
							Ignored
						} else {
							Handled(
								last.set_value(
									|_, asked| match asked {
										Descending(key) => "Declined descending ${key}"
										_ => "Unexpected direction"
									},
								),
							)
						},
					},
					Ui.row({ selected: Signals.const(Unselected), on_select: Signals.does([]) }, [Ui.text("Ada", {}), Ui.text("First", {})]),
				),
				Ui.text(last.signal(), {}),
			],
		),
	)

## Each token field draws what its handler accepts. Restore a removed
## item in the first and reorder a new item in the second.
token_fields : () -> Elem(Signals.StoreRoot(_))
token_fields = ||
	Signals.state(
		"Ready",
		|notice| Ui.form(
			{ on_submit: notice.update(|_| "Submitted"), align: Fill },
			[
				Signals.state(
					["Keep"],
					|tags| Ui.token_field(
						tags.signal(),
						{
							label: "Required",
							label_placement: Above,
							on_change: tags.set_value(|prior, asked| if (asked.len() < prior.len()) prior else asked),
						},
					),
				),
				Signals.state(
					["three"],
					|tags| Ui.token_field(
						tags.signal(),
						{
							label: "By length",
							label_placement: Leading,
							on_change: tags.set_value(|_, asked| asked.sort_by(|token| token.to_utf8().len())),
						},
					),
				),
				Ui.token_field(Signals.const(["Locked"]), { label: "Read only", enabled: Signals.const(Bool.False), on_change: Signals.handle(|_| []) }),
				Ui.text(notice.signal(), {}),
			],
		),
	)

## A pending draft must stay with the name when the columns move.
## Command-L removes the row while the editor still has focus.
list_edit : () -> Elem(Signals.StoreRoot(_))
list_edit = ||
	Signals.state(
		{ name: "Ada", note: "Outside", commits: 0.U64, present: Bool.True },
		|state| Ui.vstack(
			{ spacing: 8 },
			[
				Ui.list(
					{
						label: "People",
						sort: Signals.const(Unsorted),
						columns: Columns([{ key: "name", heading: "Name", width: Points(140) }, { key: "role", heading: "Role", width: Points(140) }]),
						column_order: Reorderable,
						width: Fixed(340),
						height: Fixed(120),
					},
					Signals.when(
						state.signal().map(|s| s.present),
						|| Ui.row(
							{ selected: Signals.const(Selected), on_select: Signals.does([]) },
							[
								Ui.editable_text(state.signal().map(|s| s.name), { on_commit: state.set_value(|s, name| { ..s, name, commits: s.commits + 1 }) }),
								Ui.editable_text("Writer", { editing: Signals.const(Locked), on_commit: state.set_value(|s, _| { ..s, commits: s.commits + 1 }) }),
							],
						),
						|| Ui.empty(),
					),
				),
				Ui.editable_text(state.signal().map(|s| s.note), { on_commit: state.set_value(|s, note| { ..s, note, commits: s.commits + 1 }) }),
				Ui.text(state.signal().map(|s| "Commits: ${s.commits.to_str()}"), {}),
				Ui.text(state.signal().map(|s| if (s.present) s.name else "Row removed"), {}),
				Ui.shortcut([Ui.command_key("l")], { on_key: state.update(|s| { ..s, present: Bool.False }) }),
			],
		),
	)

## Rename in place. A refused draft is visible but is not the saved name.
inline_validation : [Standalone, InList, InSheet] -> Elem(Signals.StoreRoot(_))
inline_validation = |placement|
	Signals.state(
		{ saved: "Ada", shown: "Ada", problem: "", returns: 0.U64, departures: 0.U64, cancels: 0.U64, present: Bool.True, locked: Bool.False, sheet_open: Bool.True },
		|state| {
			apply = |s, draft| {
				if draft.trim().is_empty() or draft.starts_with("/") {
					{ ..s, shown: draft, problem: "Enter a name that does not start with a slash." }
				} else {
					{ ..s, saved: draft, shown: draft, problem: "", present: draft != "Archive" }
				}
			}
			name = Ui.editable_text(
				state.signal().map(|s| s.shown),
				{
					label: "Name",
					substitutions: Off,
					editing: state.signal().map(|s| if (s.locked) Locked else Editable),
					on_commit: state.set_value(
						|s, draft| {
							next = { ..s, returns: s.returns + 1 }
							# Exercise a refused Return whose handler locks the label without retaining the draft.
							if draft == "/lock" {
								{ ..next, locked: Bool.True, problem: "This name was locked." }
							} else {
								apply(next, draft)
							}
						},
					),
					validation: Validate({
						invalid: state.signal().map(|s| !s.problem.is_empty()),
						on_exit: state.set_value(
							|s, exit| match exit {
								Departed(draft) => apply({ ..s, departures: s.departures + 1 }, draft)
								Cancelled => { ..s, shown: s.saved, problem: "", cancels: s.cancels + 1 }
							},
						),
					}),
				},
			)
			content = if placement == InList {
				Ui.list(
					{
						label: "Names",
						columns: Columns([{ key: "name", heading: "Name", width: Points(140) }, { key: "role", heading: "Role", width: Points(140) }]),
						width: Fixed(340),
						height: Fixed(120),
					},
					Signals.when(
						state.signal().map(|s| s.present),
						|| Ui.row(
							{ selected: Signals.const(Selected), on_select: Signals.does([]) },
							[name, Ui.editable_text("Writer", { on_commit: Signals.handle(|_| []) })],
						),
						|| Ui.empty(),
					),
				)
			} else {
				name
			}
			rename = Ui.vstack(
				{ spacing: 8, padding: All(20), width: AtLeast(360) },
				[
					Ui.text_field("", { label: "Before", on_input: Signals.does([]) }),
					content,
					Ui.status_text(state.signal().map(|s| s.problem), { text: { style: Caption1 } }),
					Ui.text(state.signal().map(|s| "Saved: ${s.saved}"), {}),
					Ui.text(state.signal().map(|s| "Return ${s.returns.to_str()} · Departure ${s.departures.to_str()} · Cancel ${s.cancels.to_str()}"), {}),
					Ui.text_field("", { label: "After", on_input: Signals.does([]) }),
					Ui.button("Save", { role: Default, on_press: state.update(|s| { ..s, saved: "Window saved" }) }),
					Ui.button("Close", { role: Cancel, on_press: state.update(|s| { ..s, saved: "Window cancelled" }) }),
				],
			)
			if placement == InSheet {
				Ui.window(
					{},
					Ui.vstack(
						{},
						[
							Ui.text("Names", {}),
							Ui.sheet(
								{
									label: "Rename",
									presentation: state.signal().map(|s| if (s.sheet_open) Presented else Dismissed),
									on_cancel: state.set_value(|s, _| { ..s, sheet_open: Bool.False }),
								},
								rename,
							),
						],
					),
				)
			} else {
				rename
			}
		},
	)

## The table is sorted by the length of the text that its cells edit, so a
## longer text moves its row. A click that ends the edit must still name the row that was clicked.
sorted_edit : () -> Elem(Signals.StoreRoot(_))
sorted_edit = || {
	rows = cells.sample_rows
	Ui.vstack(
		{},
		[
			Ui.table_list(
				{ label: "Trees", height: Fixed(140) },
				SelectMany({ table: rows }),
				{ query: Signals.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |_, label| label.count_utf8_bytes() } },
				|_, label| Ui.table_row({}, [Ui.editable_text(label.signal(), { on_commit: label.set_value(|_, text| text) })]),
			),
			Ui.text(rows.selection.len_with_hidden().map(|count| "${count.to_str()} selected"), {}),
		],
	)
}

## The same table, from which the app itself takes "Birch" after a second, as a
## job could that finds the row deleted elsewhere. The page goes on after that.
lost_edit : () -> Elem(Signals.StoreRoot(_))
lost_edit = || Ui.window(
	{ title: Signals.const(Title("Trees")) },
	Ui.vstack(
		{ padding: All(20) },
		[
			sorted_edit(),
			Ui.text(cells.sample.signal().map(|count| "${count.to_str()} seconds"), {}),
			Signals.watch_latest(
				Signals.const({}),
				|_| [Clock.interval(1000)],
				Signals.react(|_, _| [cells.sample_rows.rows.update(|table| table.remove(2)), cells.sample.update(|count| count + 1)]),
			),
		],
	),
)

## Mount all native table styles with a viewport narrower than the columns.
list_columns : () -> Elem(Signals.StoreRoot(_))
list_columns = || {
	table_styles = [Automatic, Inset, FullWidth, Plain, SourceList]
	columns = Columns([
		{ key: "item", heading: "Item", width: Points(175), resize: Locked, align: Leading },
		{ key: "value", heading: "Value", width: Points(170), resize: Resizable, align: Trailing },
	])
	Ui.vstack(
		{ spacing: 4 },
		table_styles.map(
			|style| Ui.list(
				{ label: Signals.const("${Str.inspect(style)} columns"), columns, style, stripes: Striped, width: Fixed(240), height: Fixed(90) },
				Ui.row({ selected: Signals.const(Unselected), on_select: Signals.does([]) }, [Ui.text("Locked column", {}), Ui.text("Value column", {})]),
			),
		),
	)
}

## A table, an outline, tiles and a text area without AppKit's frame, each in a coloured
## box whose rounded corners it reaches.
frameless : () -> Elem(Signals.StoreRoot(_))
frameless = || {
	fill = Adaptive({ light: 0xDCEBFA, dark: 0x1D3A57 })
	framed = |content| Ui.box({ fill: Solid(fill), radius: 12, padding: Zero, border: Line({ color: Separator, width: 1 }) }, content)
	Signals.state(
		{ chosen: "Oak", note: "Oaks grow slowly." },
		|state| {
			rows = |items, name_of, row_of| Signals.each(
				Signals.const(Signals.Rows.distinct(items, name_of)),
				|row| {
					name = row.item().map(name_of)
					near = state.lift_row()
					selected = near.signal().map2(name, |{ chosen, .. }, own| if (chosen == own) Selected else Unselected)
					row_of(row.item(), { selected, on_select: near.update_by(name, |before, own| { ..before, chosen: own }) })
				},
			)
			Ui.grid(
				{ columns: FixedColumns(2), spacing_x: 12, spacing_y: 12, padding: All(12), width: Fixed(560) },
				[
					framed(
						Ui.list(
							{ label: "Trees", columns: Columns([{ key: "tree", heading: "Tree", width: Points(120) }, { key: "leaves", heading: "Leaves", width: Points(100) }]), style: FullWidth, border: NoBorder, background: fill, width: Fill, height: Fixed(150) },
							rows(
								[("Oak", "Lobed"), ("Elm", "Oval"), ("Ash", "Feathered")],
								|(name, _)| name,
								|item, { selected, on_select }| Ui.row({ selected, on_select }, [Ui.text(item.map(|(name, _)| name), {}), Ui.text(item.map(|(_, leaves)| leaves), { color: Accent })]),
							),
						),
					),
					framed(
						Ui.outline(
							{ label: "Woods", style: FullWidth, border: NoBorder, background: Clear, width: Fill, height: Fixed(150) },
							rows(
								["North wood", "Oak", "Elm"],
								|name| name,
								|name, { selected, on_select }| Ui.outline_row(
									{ depth: name.map(|own| if (own == "North wood") 0 else 1), disclosure: name.map(|own| if (own == "North wood") Expanded else Leaf), selected, on_select, on_disclose: Signals.does([]) },
									[Ui.text(name, {})],
								),
							),
						),
					),
					framed(
						Ui.tiles(
							{ label: "Leaves", tile_size: { width: 70, height: 40 }, padding: All(12), border: NoBorder, background: Clear, tint: Tinted(Purple), width: Fill, height: Fixed(150) },
							rows(["Oak", "Elm", "Ash"], |name| name, |name, { selected, on_select }| Ui.tile({ selected, on_select }, [Ui.text(name, {})])),
						),
					),
					framed(
						Ui.text_area(state.signal().map(|{ note, .. }| note), { label: "Note", on_input: state.set_value(|before, note| { ..before, note }), color: Brown, border: NoBorder, background: Clear, width: Fill, height: Fixed(150) }),
					),
				],
			)
		},
	)
}

## Columns that take the room that is left, in a table and in an outline whose row
## wraps in it.
list_fill : () -> Elem(Signals.StoreRoot(_))
list_fill = || Ui.vstack(
	{ width: Fill, height: Fill, padding: All(12), align: Fill },
	[
		Ui.table_list(
			{
				label: "Trees",
				columns: Columns([
					{ key: "tree", heading: "Tree", width: Fill, min_width: 120 },
					{ key: "height", heading: "Height", width: Points(60), align: Trailing },
					{ key: "note", heading: "Note", width: Fill, min_width: 100 },
				]),
				remember: Remember("list-fill"),
				width: Fill,
				height: Fixed(140),
			},
			SelectOne({ table: cells.sample_rows }),
			{ query: Signals.const({}), plan: |_| { keep: |key, _| key > 0 and key < 4, sort: |key, _| key } },
			|key, label| Ui.table_row({}, [Ui.text(label.signal(), {}), Ui.text(key.map(|k| "${k.to_str()} m"), {}), Ui.text("Seen beside the path to the lake", { overflow: TruncateTail })]),
		),
		Ui.outline(
			{ label: "Woods", columns: Columns([{ key: "wood", heading: "Wood", width: Fill }, { key: "age", heading: "Age", width: Points(80), align: Trailing }]), style: FullWidth, width: Fill, height: Fixed(140) },
			Signals.each(
				Signals.const(Signals.Rows.distinct(["The wood behind the old mill, where the oaks are", "Elms"], |name| name)),
				|row| Ui.outline_row(
					{ depth: Signals.const(0), disclosure: Signals.const(Leaf), selected: Signals.const(Unselected), on_select: Signals.does([]), on_disclose: Signals.does([]) },
					[Ui.text(row.item(), {}), Ui.text("90", {})],
				),
			),
		),
	],
)

## Rows of 40 points with lines between them, in a table and in an outline, whose last
## row needs more than that.
list_lines : () -> Elem(Signals.StoreRoot(_))
list_lines = || {
	columns = Columns([{ key: "tree", heading: "Tree", width: Points(130), align: Leading }, { key: "height", heading: "Height", width: Points(90), align: Trailing }])
	Ui.vstack(
		{ width: Fixed(320), padding: All(12), align: Fill },
		[
			Ui.table_list(
				{ label: "Heights", columns, style: FullWidth, grid: { rows: Solid, columns: Solid }, min_row_height: 40, tint: Tinted(Purple), selection_shape: Pill, width: Fill, height: Fixed(190) },
				SelectOne({ table: cells.sample_rows }),
				{ query: Signals.const({}), plan: |_| { keep: |key, _| key > 0 and key < 4, sort: |key, _| key } },
				|key, label| Ui.table_row({}, [Ui.text(label.signal(), {}), Ui.text(key.map(|k| "${k.to_str()} m"), {})]),
			),
			Ui.outline(
				{ label: "Trees", columns, style: Plain, stripes: Striped, grid: { rows: Dashed }, min_row_height: 40, tint: Tinted(Purple), selection_shape: Pill, width: Fill, height: Fixed(190) },
				Signals.each(
					Signals.const(Signals.Rows.distinct([("Oak", 24), ("Elm", 24), ("Ash", 60)], |(name, _)| name)),
					|row| Ui.outline_row(
						{ depth: Signals.const(0), disclosure: Signals.const(Leaf), selected: Signals.const(Unselected), on_select: Signals.does([]), on_disclose: Signals.does([]) },
						[Ui.text(row.item().map(|(name, _)| name), {}), Ui.box_s(row.item().map(|(_, height)| { fill: Teal, width: Fixed(40), height: Fixed(height), padding: Zero }), Ui.empty())],
					),
				),
			),
		],
	)
}

## The shape behind the selected row and the selected tile, in each of its forms. The app
## selects the second of each.
selection_shapes : () -> Elem(Signals.StoreRoot(_))
selection_shapes = || {
	names = Signals.const(Signals.Rows.distinct(["Oak", "Elm", "Ash"], |name| name))
	selected = |row| row.item().map(|name| if (name == "Elm") Selected else Unselected)
	in_shape = |name, selection_shape| Ui.vstack(
		{ width: Fixed(150), align: Fill },
		[
			Ui.list(
				{ label: Signals.const("${name} rows"), selection_shape, min_row_height: 28, tint: Tinted(Purple), width: Fill, height: Fixed(110) },
				Signals.each(names, |row| Ui.row({ selected: selected(row), on_select: Signals.does([]) }, [Ui.text(row.item(), {})])),
			),
			Ui.tiles(
				{ label: Signals.const("${name} tiles"), selection_shape, tile_size: { width: 96, height: 30 }, padding: All(8), tint: Tinted(Purple), width: Fill, height: Fixed(130) },
				Signals.each(names, |row| Ui.tile({ selected: selected(row), on_select: Signals.does([]) }, [Ui.text(row.item(), {})])),
			),
		],
	)
	Ui.hstack(
		{ padding: All(12) },
		[in_shape("Usual", Automatic), in_shape("Square", Square), in_shape("Pill", Pill), in_shape("Rounded", Rounded(5))],
	)
}

## A fixed tree with a nested selection, a refusing folder and an open empty folder.
outline_gallery : Bool -> Elem(ctx)
	where [ctx.outside_rows : () -> Signals.OutsideRows(ctx)]
outline_gallery = |with_columns|
	Signals.state(
		{ open: Bool.False, picked: "", notice: "Ready", selects: 0.U32, deselects: 0.U32 },
		|state| {
			label = if (with_columns) "File details" else "Files"
			columns = if (with_columns) Columns([{ key: "name", heading: "Name" }, { key: "kind", heading: "Kind" }]) else OneColumn
			rows = state.signal().map(
				|value| {
					project = { name: "Project", depth: 0.U32, disclosure: if (value.open) Expanded else Collapsed, kind: "Folder" }
					children = if (value.open) [
						{ name: "Notes", depth: 1.U32, disclosure: Expanded, kind: "Folder" },
						{ name: "Read me", depth: 2.U32, disclosure: Leaf, kind: "Text document" },
					] else []
					items = [project].concat(children).concat([
						{ name: "Restricted", depth: 0.U32, disclosure: Collapsed, kind: "Folder" },
						{ name: "Empty", depth: 0.U32, disclosure: Expanded, kind: "Folder" },
					])
					Signals.Rows.distinct(items, |item| item.name)
				},
			)
			Ui.vstack(
				{},
				[
					Ui.outline(
						{
							label,
							columns,
							height: Fixed(160),
							on_deselect: Handled(state.update(|prior| { ..prior, picked: "", deselects: prior.deselects + 1 })),
						},
						Signals.each(
							rows,
							|row| {
								item = row.item()
								local = state.lift_row()
								name = Ui.text(item.map(|r| r.name), {})
								children = if (with_columns) [name, Ui.text(item.map(|r| r.kind), {})] else [name]
								Ui.outline_row(
									{
										depth: item.map(|r| r.depth),
										disclosure: item.map(|r| r.disclosure),
										on_disclose: local.set_value_by(
											item,
											|prior, r, asked|
												if r.name == "Project" {
													match asked {
														Expand => { ..prior, open: Bool.True, notice: "Project expanded" }
														Collapse => { ..prior, open: Bool.False, picked: "", notice: "Project collapsed" }
													}
												} else {
													{ ..prior, notice: "${r.name} refused" }
												},
										),
										selected: local.signal().map2(item, |value, r| if (value.picked == r.name) Selected else Unselected),
										on_select: local.update_by(item, |prior, r| { ..prior, picked: r.name, selects: prior.selects + 1 }),
									},
									children,
								)
							},
						),
					),
					Ui.text(state.signal().map(|value| value.notice), {}),
					Ui.text(state.signal().map(|value| "Selects ${value.selects.to_str()}, deselects ${value.deselects.to_str()}"), {}),
					Ui.edit_command(Delete, { on_run: state.update(|now| { ..now, notice: "Delete ${now.picked}" }) }),
				],
			)
		},
	)

## The labels in the account fixture exercise both forms of the native name.
expect {
	padded = "  Display name  "
	Ui.accessible_label("\u(200E)") == Unnamed and Ui.label_attr_word("\u(200E)") == ""
		and Ui.accessible_label(padded) == Named(padded) and Ui.label_attr_word(padded) == padded
}

## Exercise names in materialized rows and a label that clears while its field stays mounted.
required_labels : () -> Elem(Signals.StoreRoot(_))
required_labels = || Signals.state(
	{ display: "Display name", password: "Password" },
	|names| Ui.vstack(
		{ spacing: 8 },
		[
			Ui.group_box({ title: "Account" }, Ui.text_field("Ada", { label: names.signal().map(|value| value.display), placeholder: "For example, Ada", on_input: Signals.does([]) })),
			Ui.secure_field("", { label: names.signal().map(|value| value.password), on_input: Signals.does([]) }),
			Ui.button("Clear name", { on_press: names.update(|_| { display: "", password: "" }) }),
			Ui.button("Blank name", { on_press: names.update(|_| { display: " \t ", password: " \t " }) }),
			Ui.button("Restore name", { on_press: names.update(|_| { display: "  Display name  ", password: "  Password  " }) }),
			Ui.button("Direction marks", { on_press: names.update(|_| { display: "\u(200E)", password: "\u(200F)" }) }),
			Ui.button("Zero-width space", { on_press: names.update(|_| { display: "\u(200B)", password: "\u(200B)" }) }),
			Ui.table_list(
				{ label: "Sample people", opening_height: 120 },
				Rows(cells.sample_rows.rows),
				{ query: Signals.const({}), plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key } },
				|_, person| Ui.table_row(
					{},
					[Ui.text_field(person.signal(), { label: person.signal().map(|value| "Edit ${value}"), on_input: person.set_value(|_, value| value) })],
				),
			),
		],
	),
)

editing_gallery : () -> Elem(Signals.StoreRoot(_))
editing_gallery = || {
	Ui.vstack(
		{ align: Fill, width: Fixed(340) },
		[
			phone_field(),
			Ui.text_field(
				cells.query.signal(),
				{ label: "Digits", placeholder: "Digits", on_input: Signals.handle(|typed| [cells.query.set(only_digits(typed))]) },
			),
			Ui.text_field(
				cells.city.signal(),
				{ label: "Uppercase", placeholder: "Uppercase", on_input: Signals.handle(|typed| [cells.city.set(uppercase(typed))]) },
			),
			composing_field(),
		],
	)
}

# tag::caret-phone[]
phone_field : () -> Elem(Signals.StoreRoot(_))
phone_field = ||
	Signals.state(
		Ui.TextState.{ text: "", selection: Ui.caret_at(0) },
		|phone| Ui.caret_field(
			phone.signal(),
			{
				label: "Phone",
				on_edit: phone.set_value(|_, typed| regroup(typed)),
				on_select: phone.set_value(|shown, range| { ..shown, selection: range }),
			},
		),
	)

## Keep ASCII digits and insert a space before each new group of four.
## Count the digits that came before the caret in the unformatted input.
regroup : Ui.TextState -> Ui.TextState
regroup = |typed| {
	var $seen = 0.U64
	var $digits = 0.U64
	var $output = []
	var $offset = 0.U64
	for byte in typed.text.to_utf8() {
		if byte < 128 or byte >= 192 {
			$seen = $seen + 1
		}
		if byte >= '0' and byte <= '9' {
			if $digits > 0 and $digits % 4 == 0 {
				$output = $output.append(' ')
			}
			$output = $output.append(byte)
			$digits = $digits + 1
			if $seen <= typed.selection.end {
				$offset = $output.len()
			}
		}
	}
	Ui.TextState.{ text: Str.from_utf8($output) ?? "", selection: Ui.caret_at($offset) }
}

# end::caret-phone[]

only_digits : Str -> Str
only_digits = |input| Str.from_utf8(input.to_utf8().keep_if(|b| b >= '0' and b <= '9')) ?? ""

uppercase : Str -> Str
uppercase = |input| Str.from_utf8(input.to_utf8().map(|b| if (b >= 'a' and b <= 'z') b - 32 else b)) ?? input

composing_field : () -> Elem(Signals.StoreRoot(_))
composing_field = ||
	Signals.state(
		"abc",
		|draft| Ui.vstack(
			{ align: Fill },
			[
				Ui.text_field(draft.signal(), { label: "Compose", placeholder: "Compose", on_input: draft.set_value(|_, input| input) }),
				Ui.text(draft.signal().map(|input| "Committed <${input}>"), {}),
				Ui.button("Clear from app", { on_press: draft.update(|_| "") }),
			],
		),
	)

## Ignore a non-digit even when its UTF-8 bytes straddle the scalar offset.
expect regroup(Ui.TextState.{ text: "12🍵934 5", selection: Ui.caret_at(4) })
	== Ui.TextState.{ text: "1293 45", selection: Ui.caret_at(3) }

## Reformatting after a paste keeps the caret beside the last digit typed.
expect regroup(Ui.TextState.{ text: "12345", selection: Ui.caret_at(5) })
	== Ui.TextState.{ text: "1234 5", selection: Ui.caret_at(6) }

Album : { id : Str, title : Str, seconds : I64 }

## Controls whose choices, ranges and hints follow what the app has loaded.
live_choices : () -> Elem(Signals.StoreRoot(_))
live_choices = ||
	Signals.state(
		{ albums: [], album: "blue", place: 120.I64, picks: 0.U64 },
		|state| {
			albums = state.signal().map(|s| s.albums)
			album = state.signal().map(|s| s.album)
			place = state.signal().map(|s| s.place)
			length = state.signal().map(|s| (s.albums.find_first(|a| a.id == s.album) ?? { id: "", title: "", seconds: 60 }).seconds)
			range = length.map(|seconds| { min: 0, max: seconds })
			pick = state.set_value(|s, id| { ..s, album: id, picks: s.picks + 1 })
			moved = state.set_value(|s, seconds| { ..s, place: seconds, picks: s.picks + 1 })
			choices = albums.map(|list| list.map(|item| { key: item.id, label: item.title }))
			loading = |title, list| Ui.button(title, { on_press: state.update(|s| { ..s, albums: list }) })
			Ui.vstack(
				{ padding: All(12), align: Leading },
				[
					# tag::live-choices[]
					Ui.dropdown(
						album,
						{
							label: "Album",
							choices: albums.map(|list| list.map(|item| { key: item.id, label: item.title })),
							on_change: pick,
						},
					),
					# end::live-choices[]
					Ui.segmented(album, { label: "Album segments", choices, on_change: pick }),
					Ui.radio_group(album, { label: "Album buttons", choices, on_change: pick }),
					Ui.slider(place, { label: "Place", range, value_of: album, on_input: moved }),
					Ui.stepper(place, { label: "Step", range, step: length.map(|seconds| seconds // 10), on_change: moved }),
					Ui.level_indicator(place, { label: "Played", range, warning: length.map(|seconds| From(seconds // 2)), critical: length.map(|seconds| From(seconds)), width: Fixed(120) }),
					Ui.text_field("", { label: "Search", placeholder: albums.map(|list| "Search ${list.len().to_str()} albums"), on_input: Signals.does([]) }),
					Ui.hstack(
						{},
						[
							loading("Load", [blue, green, red]),
							loading("Rename", [blue, { ..green, title: "Forest" }, red]),
							loading("Shorten", [{ ..blue, seconds: 90 }, green, red]),
							loading("Without Blue", [red, green]),
							loading("Two alike", [red, { ..blue, id: "red" }]),
						],
					),
					Ui.text(state.signal().map(|s| "${s.album} at ${s.place.to_str()}, ${s.picks.to_str()} sent"), {}),
				],
			)
		},
	)

blue : Album
blue = { id: "blue", title: "Blue", seconds: 200 }

green : Album
green = { id: "green", title: "Green", seconds: 100 }

red : Album
red = { id: "red", title: "Red", seconds: 60 }

## Give the same chords to a shortcut, text editors and native controls.
key_order_gallery : () -> Elem(Signals.StoreRoot(_))
key_order_gallery = ||
	Signals.state(
		{ draft: "abcd", secret: "", count: 0.U64, mode: "First", fruit: "Apple", cancel: Bool.False },
		|state| Ui.vstack(
			{},
			[
				Ui.text_field(state.signal().map(|s| s.draft), { label: "Draft", on_input: state.set_value(|s, draft| { ..s, draft }) }),
				Ui.secure_field(state.signal().map(|s| s.secret), { label: "Secret", on_input: state.set_value(|s, secret| { ..s, secret }) }),
				Ui.segmented(state.signal().map(|s| s.mode), { label: "Mode", choices: Signals.const(Ui.choices(["First", "Second"])), on_change: state.set_value(|s, mode| { ..s, mode }) }),
				Ui.dropdown(state.signal().map(|s| s.fruit), { label: "Fruit", choices: Signals.const(Ui.choices(["Apple", "Banana"])), on_change: state.set_value(|s, fruit| { ..s, fruit }) }),
				list_selection(Bool.False),
				Ui.button("Show Cancel", { on_press: state.update(|s| { ..s, cancel: Bool.True }) }),
				Signals.when(
					state.signal().map(|s| s.cancel),
					|| Ui.button("Cancel", { role: Cancel, on_press: state.update(|s| { ..s, cancel: Bool.False }) }),
					|| Ui.empty(),
				),
				Ui.text(state.signal().map(|s| "Shortcuts: ${s.count.to_str()}"), {}),
				Ui.shortcut(
					[
						Ui.plain_key("ArrowRight"),
						Ui.plain_key("ArrowDown"),
						Ui.plain_key(" "),
						Ui.plain_key("Escape"),
						Ui.control("a"),
						Ui.control("e"),
						Ui.control("k"),
						Ui.control(" "),
						Ui.command_key("l"),
						Ui.with_shift(Ui.plain_key("b")),
						Ui.with_alt(Ui.plain_key("b")),
					],
					{ on_key: state.update(|s| { ..s, count: s.count + 1 }) },
				),
			],
		),
	)

## A contextual command has a keyboard-accessible button, and the icon-only
## pull-down keeps its name and focus when the title changes.
menu_button_gallery : () -> Elem(Signals.StoreRoot(_))
menu_button_gallery = ||
	Signals.state(
		{ draft: "Example", reviewed: Bool.False },
		|state| {
			clear : Ui.Command(_)
			clear = {
				title: "Clear Draft",
				on_run: state.update(|s| { ..s, draft: "" }),
			}
			Ui.vstack(
				{ spacing: 10, padding: All(16) },
				[
					Ui.context_menu(
						[Ui.menu_action(clear)],
						Ui.text_field(state.signal().map(|s| s.draft), { label: "Draft", on_input: state.set_value(|s, draft| { ..s, draft }) }),
					),
					Ui.menu_button(
						state.signal().map(|s| if (s.reviewed) "Draft Options (Reviewed)" else "Draft Options"),
						{
							items: [Ui.menu_action({ title: "Mark Reviewed", on_run: state.update(|s| { ..s, reviewed: Bool.True }) })],
							enabled: state.signal().map(|s| s.draft != ""),
							icon: Symbol("ellipsis.circle"),
							title_display: Hidden,
						},
					),
					Ui.button("Clear Draft", { on_press: clear.on_run.from_payload_by(Signals.const({}), |_, _| "") }),
				],
			)
		},
	)

## Show both visible placements alongside a field that keeps its label hidden.
visible_labels : () -> Elem(Signals.StoreRoot(_))
visible_labels = || Signals.state(
	{ name: "Name", help: "Extra help" },
	|field| Ui.vstack(
		{ spacing: 8 },
		[
			Ui.text_field("hidden", { label: "Internal", on_input: Signals.does([]) }),
			Ui.tooltip(
				field.signal().map(|value| value.help),
				Ui.text_field("Ada", { label: field.signal().map(|value| value.name), label_placement: Leading, width: Fixed(280), on_input: Signals.does([]) }),
			),
			Ui.tooltip(
				"Notes help",
				Ui.text_area("Draft", { label: "Notes", label_placement: Above, width: Fixed(280), height: Fixed(100), on_input: Signals.does([]), focus_name: Named("visible-notes") }),
			),
			Ui.secure_field("fixture secret", { label: "Password", label_placement: Above, on_input: Signals.does([]) }),
			Ui.progress_bar(Signals.const(Determinate({ completed: 2, total: 3 })), { label: "Export", label_placement: Leading }),
			Ui.slider(Signals.const(4), { label: "Volume", label_placement: Above, range: Signals.const({ min: 0, max: 10 }), on_input: Signals.does([]) }),
			Ui.button("Rename", { on_press: field.update(|_| { name: "  Display name  ", help: "Updated help" }) }),
			Ui.button("Blank", { on_press: field.update(|_| { name: " \t \u(200E)", help: "" }) }),
			Ui.shortcut([Ui.command_key("e")], { on_key: Signals.handle(|_| [cells.focus_requests.post(Focus("visible-notes"))]) }),
		],
	),
)
