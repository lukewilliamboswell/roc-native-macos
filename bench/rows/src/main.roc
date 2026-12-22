app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine exposing [Elem, Signal, State, Table]
import pf.Grants
import pf.Ui

grants = Grants.none

## The rows benchmark: N generated rows in a `Ui.list` (a view-based
## NSTableView, which makes views only for the rows in sight), filtered by a
## search field through the `table_view`'s query, with a selection, and,
## while "Tick" is on, an interval that changes the value of a few rows
## every 100 ms, to check that a change costs the rows it changes.
##
## N is the local storage key `rows-n` at launch, which `run.sh` seeds, so the mount itself builds the
## table and time to first display is honest. The list is a windowed
## `Ui.table_list`, or with `rows-list` set to `every`
## a `Ui.list` of a `table_view` drawing every row, to compare the two.
main : Engine.Program(_)
main = Engine.program_store(
	{ storage_keys: ["rows-n", "rows-build", "rows-list"] },
	|boot| {
		count = count_of(Engine.boot_storage(boot, "rows-n") ?? "10000")
		# A paged list never builds the table.
		held = if (Engine.boot_storage(boot, "rows-list") == Ok("paged")) 0 else count
		store.with_initial(cells.rows, built(Engine.boot_storage(boot, "rows-build"), held))
	},
	|boot| match Engine.boot_storage(boot, "rows-list") {
		Ok("budget") => budget_rows()
		Ok("many") => many_rows()
		Ok("outline") => outline_rows()
		Ok("tiles") => tile_rows()
		Ok("paged") => paged_rows(count_of(Engine.boot_storage(boot, "rows-n") ?? "10000"))
		mode => view(mode == Ok("every"), mode == Ok("columns"))
	},
)

# TODO(omitted-signals)
## Exercise a real but deliberately wasteful update. Each of the sixteen
## visible labels has twenty bindings that paint it the same colour.
## None changes its layout. The sentry should name only attr-apply.
budget_rows : () -> Elem(Engine.StoreRoot(_))
budget_rows = || {
	color = cells.ticking.signal().map(|on| if (on) "accent" else "label")
	label = Engine.element("ui-text", List.repeat(Engine.attr_s("color", color), 20), [Engine.text("Row")])
	rewrite = Ui.button("Rewrite rows", { enabled: Engine.const(Bool.True), on_press: Engine.does([cells.ticking.set(Bool.True)]) })
	Ui.vstack({ spacing: 2 }, [rewrite].concat(List.repeat(label, 16)))
}

## The rows, built as `rows-build` says: `insert` inserts them one at a
## time (`inserted`), as `examples/contacts` does; anything else keys a
## list once (`generated`).
built : Try(Str, [Missing]), U64 -> Table(U64, Item)
built = |how, count| if (how == Ok("insert")) inserted(count) else generated(count)

## How many rows the ticker changes on each tick: the first few, so they
## are on screen.
ticked_rows : U64
ticked_rows = 3

## The filter reads the same name the row shows.
Item : { name : Str, value : U64 }

store = Engine.store(
	Rows,
	{
		rows: Engine.table(Table.empty({})),
		search: Engine.cell(""),
		order: Engine.cell(Unsorted),
		selected: Engine.cell(Nobody),
		chosen: Engine.table(Table.empty({})),
		ticking: Engine.cell(Bool.False),
		wanted: Engine.cell({ start: 0, count: 100 }),
		asked: Engine.cell(0.U64),
		spans: Engine.cell(no_spans),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	rows : Engine.Cell(_, Table(U64, Item)),
	search : Engine.Cell(_, Str),
	order : Engine.Cell(_, Ui.ColumnSort),
	selected : Engine.Cell(_, [Nobody, Picked(U64)]),
	chosen : Engine.Cell(_, Table(U64, {})),
	ticking : Engine.Cell(_, Bool),
	wanted : Engine.Cell(_, Engine.Window),
	asked : Engine.Cell(_, U64),
	spans : Engine.Cell(_, List(Engine.Window)),
}
cells = store.cells()

count_of : Str -> U64
count_of = |text| U64.from_str(text) ?? 10000

view : Bool, Bool -> Elem(Engine.StoreRoot(_))
view = |every, with_columns| {
	shown = cells.rows.signal().map2(cells.selected.signal(), picked)
	ticking = cells.ticking.signal()
	selected = Engine.keyed_maybe(
		cells.selected.signal().map(
			|choice| match choice {
				Nobody => Unselected
				Picked(id) => Selected(id)
			},
		),
		Selected,
		Unselected,
	)
	# Every tick applies the same update to the current table.
	tick = [cells.rows.update(bump)]
	Ui.vstack(
		{ spacing: 12, align: Fill, width: AtLeast(520) },
		[
			Ui.hstack(
				{ spacing: 8 },
				[
					Ui.image("magnifyingglass", { color: SecondaryLabel }),
					Ui.text_field(cells.search.signal(), { label: "Filter rows", enabled: Engine.const(Bool.True), placeholder: "Filter rows", on_input: Engine.handle(|typed| [cells.search.set(typed)]), bezel: Rounded, width: Fill }),
					Ui.checkbox("Tick", { enabled: Engine.const(Bool.True), checked: ticking, on_change: Engine.handle(|on| [cells.ticking.set(on)]) }),
				],
			),
			if every {
				Ui.list(
					{ label: "Benchmark rows", opening_height: 420, sort: Engine.const(Unsorted) },
					Engine.table_view(
						cells.rows,
						{ query: cells.search.signal(), plan, window: Engine.const(Engine.every_row) },
						|key, item| row(selected.select(), key, item),
					),
				)
			} else if with_columns {
				order = cells.order.signal()
				query = order.map2(cells.search.signal(), |asked, search| { asked, search })
				Ui.table_list(
					{
						label: "Benchmark rows",
						opening_height: 420,
						columns: Columns([
							{ key: "name", heading: "Name", width: 225, align: Leading },
							{ key: "key", heading: "Key", width: 130, align: Trailing, sort: Sortable },
							{ key: "value", heading: "Value", width: 130, align: Trailing },
						]),
						sort: order,
						on_sort: Handled(Engine.handle(|asked| [cells.order.set(asked)])),
					},
					cells.rows,
					{ query: query.lift(), plan: by_key },
					|key, item| row_cells(selected.lift().select(), key, item, Bool.True),
				)
			} else {
				Ui.table_list({ label: "Benchmark rows", opening_height: 420, sort: Engine.const(Unsorted) }, cells.rows, { query: cells.search.signal(), plan }, |key, item| row(selected.lift().select(), key, item))
			},
			Ui.text(shown.map(describe), { style: Caption1, color: SecondaryLabel, design: MonospacedDigits }),
			# While ticking, an interval changes the first rows' values.
			Engine.watch_latest(
				ticking,
				|on| if (on) [Engine.interval(100)] else [],
				Engine.react(|_, result| if (result.is_ok()) tick else []),
			),
		],
	)
}

## The first row is an open folder. Keep every child in the tree so the
## spec can distinguish the cost of a node from the cost of a native view.
outline_rows : () -> Elem(Engine.StoreRoot(_))
outline_rows = ||
	Ui.outline(
		{ label: "Benchmark outline", opening_height: 420, height: Fixed(420) },
		Engine.table_view(
			cells.rows,
			{ query: Engine.const(""), plan, window: Engine.const(Engine.every_row) },
			|key, item| Ui.outline_row(
				{
					depth: key.map(|k| if (k == 0) 0 else 1),
					disclosure: key.map(|k| if (k == 0) Expanded else Leaf),
					on_disclose: Engine.does([]),
					selected: Engine.const(Unselected),
					on_select: Engine.does([]),
				},
				[Ui.text(item.signal().map(|r| r.name), {})],
			),
		),
	)

## Keep the geometry fixed while the viewport changes width.
tile_rows : () -> Elem(Engine.StoreRoot(_))
tile_rows = || {
	picked_key = Engine.keyed_maybe(
		cells.selected.signal().map(
			|choice| match choice {
				Nobody => Unselected
				Picked(id) => Selected(id)
			},
		),
		Selected,
		Unselected,
	)
	Ui.table_tiles(
		{
			label: "Benchmark tiles",
			tile_size: { width: 96, height: 72 },
			height: Fixed(360),
			on_deselect: Handled(Engine.does([cells.selected.set(Nobody)])),
		},
		{
			table: cells.rows,
			view: { query: Engine.const(""), plan },
			tile: |key, item| Ui.tile(
				{
					selected: picked_key.lift().select(),
					on_select: Engine.handle_by(key, |id, _| [cells.selected.set(Picked(id))]),
				},
				[Ui.text(item.signal().map(|r| r.name), {})],
			),
		},
	)
}

## The rows of a collection the page never holds. Each request makes its page
## from the positions asked for, as a worker would read them from a database.
paged_rows : U64 -> Elem(Engine.StoreRoot(_))
paged_rows = |total| {
	wanted = cells.wanted.signal()
	span_count = cells.spans.signal().map(|spans| spans.fold(0, |sum, { count, .. }| sum + count))
	Ui.vstack(
		{ spacing: 12, align: Fill, width: AtLeast(520) },
		[
			Ui.paged_list(
				{
					label: "Benchmark rows",
					opening_height: 420,
					sort: Engine.const(Unsorted),
					selection: Many({ count: span_count, on_select_range: Engine.handle(|{ change, .. }| [cells.spans.update(|spans| with_rows(spans, change))]) }),
				},
				{
					page: wanted.map(|window| { question: {}, version: 0, total, start: window.start, rows: page_of(window, total) }),
					on_window: Engine.handle(|window| [cells.wanted.set(window), cells.asked.update(|count| count + 1)]),
				},
				page_row,
			),
			Ui.text(span_count.map(|count| "${count.to_str()} selected"), {}),
			Ui.text(cells.asked.signal().map(|count| "${count.to_str()} windows asked"), {}),
		],
	)
}

page_row : Engine.RowRef(Engine.StoreRoot(_), PageItem) -> Elem(Engine.Row(Engine.StoreRoot(_), PageItem))
page_row = |entry| {
	item = entry.item()
	Ui.row(
		{
			selected: item.map2(cells.spans.signal().lift_row(), |{ id, .. }, spans| if (in_spans(spans, id)) Selected else Unselected),
			on_select: Engine.handle_by(
				item,
				|{ id, .. }, change| match change {
					Replaced => [cells.spans.set([{ start: id, count: 1 }])]
					Added => [cells.spans.update(|spans| with_span(spans, { start: id, count: 1 }))]
					Removed => [cells.spans.update(|spans| without(spans, { start: id, count: 1 }))]
				},
			),
		},
		[Ui.text(item.map(|{ name, .. }| name), {})],
	)
}

## The positions chosen, as runs, so a selection of any size stays small.
no_spans : List(Engine.Window)
no_spans = []

in_spans : List(Engine.Window), U64 -> Bool
in_spans = |spans, id| spans.any(|{ start, count }| id >= start and id < start + count)

## A range can cover rows already chosen that have left the page, so take
## them out before adding it.
with_span : List(Engine.Window), Engine.Window -> List(Engine.Window)
with_span = |spans, span| without(spans, span).append(span)

with_rows : List(Engine.Window), Ui.RangeChange(List(Engine.Window)) -> List(Engine.Window)
with_rows = |spans, change| match change {
	Replaced(rows) => rows
	Changed({ added, removed }) => added.fold(removed.fold(spans, without), with_span)
}

without : List(Engine.Window), Engine.Window -> List(Engine.Window)
without = |spans, cut| {
	cut_end = cut.start + cut.count
	spans.fold(
		[],
		|kept, { start, count }| {
			end = start + count
			if end <= cut.start or start >= cut_end {
				kept.append({ start, count })
			} else {
				before = if (start < cut.start) kept.append({ start, count: cut.start - start }) else kept
				if (end > cut_end) before.append({ start: cut_end, count: end - cut_end }) else before
			}
		},
	)
}

expect without([{ start: 2, count: 3 }], { start: 3, count: 1 }) == [{ start: 2, count: 1 }, { start: 4, count: 1 }]
expect with_span([{ start: 1, count: 1 }, { start: 8, count: 4 }], { start: 1, count: 9 }) == [{ start: 10, count: 2 }, { start: 1, count: 9 }]

PageItem : { id : U64, name : Str }

page_of : Engine.Window, U64 -> Engine.Rows(PageItem)
page_of = |{ start, count }, total| {
	var $items = List.with_capacity(count)
	for id in U64.min(start, total)..<U64.min(start + count, total) {
		$items = $items.append({ id, name: item_of(id).name })
	}
	Engine.Rows.distinct($items, |{ id, .. }| id.to_str())
}

## Keep only selected keys. Each row reads its own entry and the footer
## reads the size of the table, so neither needs a scan on a range edit.
many_rows : () -> Elem(Engine.StoreRoot(_))
many_rows = || {
	chosen = Engine.keyed_table(cells.chosen, |held| if (held.is_ok()) Selected else Unselected)
	Ui.vstack(
		{ spacing: 12, align: Fill, width: AtLeast(520) },
		[
			Ui.table_list(
				{
					label: "Benchmark rows",
					opening_height: 420,
					selection: Many({
						count: cells.chosen.signal().map(|keys| keys.len()),
						on_select_range: Engine.handle(|change| [cells.chosen.update(|keys| with_range(keys, change))]),
						on_select_all: Handled(Engine.handle_by(cells.rows.signal(), |rows, _| [cells.chosen.set(every_key(rows))])),
					}),
					sort: Engine.const(Unsorted),
					on_deselect: Handled(Engine.does([cells.chosen.set(Table.empty({}))])),
				},
				cells.rows,
				{ query: Engine.const(""), plan },
				|key, item| Ui.row(
					{
						kind: Engine.const(Item),
						selected: chosen.lift().select(),
						on_select: Engine.handle_by(
							key,
							|id, change|
								match change {
									Replaced => [cells.chosen.set(Table.empty({}).insert(id, {}))]
									Added => [cells.chosen.update(|keys| keys.insert(id, {}))]
									Removed => [cells.chosen.update(|keys| keys.remove(id))]
								},
						),
					},
					[Ui.text(item.signal().map(|i| i.name), {})],
				),
			),
			Ui.text(cells.chosen.signal().map(|keys| "${keys.len().to_str()} selected"), { style: Caption1 }),
		],
	)
}

## One row: its name, and its value at the trailing edge.
row : Signal(r, Ui.RowSelection), Signal(r, U64), State(r, Item) -> Elem(r)
	where [r.store : () -> Engine.Reach(r, _)]
row = |selected, key, item| row_cells(selected, key, item, Bool.False)

row_cells : Signal(r, Ui.RowSelection), Signal(r, U64), State(r, Item), Bool -> Elem(r)
	where [r.store : () -> Engine.Reach(r, _)]
row_cells = |selected, key, item, with_columns| {
	middle = if (with_columns) Ui.text(key.map(|id| id.to_str()), { design: MonospacedDigits }) else Ui.spacer()
	Ui.row(
		{ kind: Engine.const(Item), selected, on_select: cells.selected.state().update_by(key, |_, id| Picked(id)), spacing: 8, padding: Axes({ horizontal: 4, vertical: 2 }) },
		[
			Ui.text(item.signal().map(|i| i.name), {}),
			middle,
			Ui.text(item.signal().map(|i| i.value.to_str()), { color: SecondaryLabel, design: MonospacedDigits }),
		],
	)
}

## The selected row, while it is in the table.
Shown : [Nobody, Shown(Item)]

picked : Table(U64, Item), [Nobody, Picked(U64)] -> Shown
picked = |table, selected|
	match selected {
		Nobody => Nobody
		Picked(id) =>
			match table.get(id) {
				Ok(item) => Shown(item)
				Err(_) => Nobody
			}
	}

describe : Shown -> Str
describe = |shown|
	match shown {
		Nobody => "No row selected"
		Shown(item) => "Selected ${item.name}, value ${item.value.to_str()}"
	}

## The rows whose name contains the filter text, in key order.
plan : Str -> Engine.QueryPlan(U64, Item, U64)
plan = |query| {
	needle = query.trim()
	{ keep: |_, item| item.name.contains(needle), sort: |key, _| key }
}

## The Key column is sortable. Reverse its numeric rank in the query so a
## request changes the whole order while only the visible rows are realised.
by_key : { asked : Ui.ColumnSort, search : Str } -> Engine.QueryPlan(U64, Item, U64)
by_key = |{ asked, search }| {
	forward = plan(search)
	match asked {
		Descending("key") => { keep: forward.keep, sort: |key, _| 18446744073709551615.U64 - key }
		_ => forward
	}
}

## One tick: the first `ticked_rows` rows' values go up by one.
bump : Table(U64, Item) -> Table(U64, Item)
bump = |table| {
	var $t = table
	for id in 0..<ticked_rows {
		$t = $t.update(id, |item| { ..item, value: item.value + 1 })
	}
	$t
}

words : List(Str)
words = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliett", "kilo", "lima", "mike", "november", "oscar", "papa", "quebec", "romeo", "sierra", "tango", "uniform", "victor", "whiskey", "xray", "yankee", "zulu"]

## `count` rows, a pure function of their keys, built as a list and keyed
## once (`Table.from_list`), as rows loaded from a file would be.
generated : U64 -> Table(U64, Item)
generated = |count| {
	var $entries = List.with_capacity(count)
	for id in 0..<count {
		$entries = $entries.append({ key: id, row: item_of(id) })
	}
	Table.from_list($entries) ?? Table.empty({})
}

## The same rows inserted one at a time. `run.sh --smoke` checks that this
## costs time linear in the rows (it was quadratic before engine patch 0004).
inserted : U64 -> Table(U64, Item)
inserted = |count| {
	var $table = Table.empty({})
	for id in 0..<count {
		$table = $table.insert(id, item_of(id))
	}
	$table
}

item_of : U64 -> Item
item_of = |id| {
	pick = |n| words.get(n % words.len()) ?? ""
	name = "${pick(id)} ${pick(id // words.len())} ${id.to_str()}"
	{ name, value: id % 1000 }
}

expect item_of(27).name == "bravo bravo 27"
expect describe(picked(generated(30), Picked(2))) == "Selected charlie alpha 2, value 2"
expect bump(generated(5)).get(1) == Ok({ name: "bravo alpha 1", value: 2 })
expect built(Ok("insert"), 30).len() == 30 and inserted(30).get(29) == generated(30).get(29)

## Apply a gesture over several rows.
with_range : Table(U64, {}), Ui.KeyRanges(U64) -> Table(U64, {})
with_range = |chosen, change| match change {
	Replaced(keys) => key_set(keys)
	Changed({ added, removed }) => {
		new = added.drop_if(|id| chosen.contains(id))
		# A few keys are written one by one. From about a quarter of the
		# selection it costs less to build the table again in one pass.
		if (new.len() + removed.len()) * 4 < chosen.len() {
			new.fold(removed.fold(chosen, |kept, id| kept.remove(id)), |kept, id| kept.insert(id, {}))
		} else {
			gone = key_set(removed)
			held = chosen.to_list().map(|{ key, .. }| key)
			key_set((if (removed.is_empty()) held else held.drop_if(|id| gone.contains(id))).concat(new))
		}
	}
}

key_set : List(U64) -> Table(U64, {})
key_set = |keys| Table.from_list(keys.map(|key| { key, row: {} })) ?? crash "Selected keys repeat."

expect {
	ids = |keys| keys.to_list().map(|{ key, .. }| key).sort_by(|key| key)
	five = key_set([1, 2, 3, 4, 5])
	ids(with_range(five, Changed({ added: [5, 6], removed: [] }))) == [1, 2, 3, 4, 5, 6]
		and ids(with_range(key_set([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]), Changed({ added: [11], removed: [1] }))) == [2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
		and ids(with_range(five, Changed({ added: [6, 7, 8, 9], removed: [1, 2, 12] }))) == [3, 4, 5, 6, 7, 8, 9]
		and ids(with_range(five, Replaced([9]))) == [9]
}

## Every key as a selection, built in one pass.
every_key : Table(U64, Item) -> Table(U64, {})
every_key = |rows| Table.from_list(rows.fold(List.with_capacity(rows.len()), |keys, id, _| keys.append({ key: id, row: {} }))) ?? Table.empty({})
