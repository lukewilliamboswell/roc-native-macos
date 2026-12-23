app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem]
import pf.Grants
import pf.Ui
import pf.Worker
import Runs

grants = Grants.use([Grants.workers])

## A long list whose rows stay in a worker. The page holds the rows near
## those in sight and asks the worker for others as the user scrolls. It
## selects records by id, and a worker finds the ids of a range.
## `records` in local storage sets how many rows the worker prepares.
## *Change Records* takes the first record away and adds one at the end.
main : Engine.Program(_)
main =
	Engine.program_store(
		{ storage_keys: ["records", "delete", "again", "clock"] },
		|_| store,
		|boot| view(U64.from_str(Engine.boot_storage(boot, "records") ?? "") ?? 1000, (if (Engine.boot_storage(boot, "delete").is_ok()) [deleting()] else []).concat(if (Engine.boot_storage(boot, "again").is_ok()) [reading_again()] else []).concat(if (Engine.boot_storage(boot, "clock").is_ok()) [counting()] else [])),
	).with_workers([records.registration([find.registration(), keys_of.registration()])])

Record : { id : U64, name : Str }

# tag::records[]
## The records' owner counts up `version` at every change.
Source : { count : U64, version : U64 }

Prepared : { version : U64, all : List(Record) }

## Everything that decides which records are shown and in what order.
Question : { search : Str, order : [Oldest, Newest] }

Page : { question : Question, version : U64, total : U64, start : U64, records : List(Record) }

Failure : [DiskUnavailable]

## The prepared rows never cross to the page.
records : Worker.Preparation(Source, Prepared, Failure)
records = Worker.preparation({ name: "roc-native-macos.fixture/paged/records", prepare!: |source| Ok(prepared(source)) })

## `Finish` keeps the worker, and the rows it prepared, when a newer
## question replaces this one. The answer repeats its question.
find : Worker.PreparedTask(Source, Prepared, { question : Question, window : Engine.Window }, Page, Failure)
find = records.task({
	name: "roc-native-macos.fixture/paged/find",
	run!: |data, { question, window }|
		# Stand in for a disk that cannot be read.
		if (question.search == "fail") Err(DiskUnavailable) else Ok(page_of(data, question, window)),
	on_cancel: Finish,
})

## A gesture over several rows names positions. One on a single row names a
## record.
Gesture : [Rows(Ui.PageRanges(Question)), One({ id : U64, change : Ui.SelectChange })]

## Positions mean records only under their question and version. Refuse a
## range from another version, whose positions can name other records now, and
## keep the gestures that name a record. Answer with runs of ids, so that a
## long range stays a short answer.
keys_of : Worker.PreparedTask(Source, Prepared, List(Gesture), { changes : List(Runs.Change), refused : Bool }, Failure)
keys_of = records.task({
	name: "roc-native-macos.fixture/paged/keys-of",
	run!: |data, gestures| {
		current = gestures.keep_if(
			|gesture| match gesture {
				Rows({ version, .. }) => version == data.version
				One(_) => True
			},
		)
		Ok({ changes: current.map(|gesture| ids_of(data, gesture)), refused: current.len() < gestures.len() })
	},
	on_cancel: Finish,
})

ids_of : Prepared, Gesture -> Runs.Change
ids_of = |{ all, .. }, gesture| match gesture {
	One({ id, change }) => Runs.one(id, change)
	Rows({ question, change, .. }) => {
		found = matches(all, question)
		ids = |windows| Runs.of_ids(windows.map(|{ start, count }| found.sublist({ start, len: count }).map(|{ id, .. }| id)).join())
		match change {
			Replaced(rows) => Replaced(ids(rows))
			Changed({ added, removed }) => Changed({ added: ids(added), removed: ids(removed) })
		}
	}
}

page_of : Prepared, Question, Engine.Window -> Page
page_of = |{ version, all }, question, window| {
	found = matches(all, question)
	total = found.len()
	# A window past the end of a shorter list gives its last rows.
	start = U64.min(window.start, total - U64.min(window.count, total))
	{ question, version, total, start, records: found.sublist({ start, len: window.count }) }
}

# end::records[]

matches : List(Record), Question -> List(Record)
matches = |all, { search, order }| {
	found = if (search.is_empty()) all else all.keep_if(|{ name, .. }| name.contains(search))
	match order {
		Oldest => found
		Newest => found.rev()
	}
}

prepared : Source -> Prepared
prepared = |{ count, version }| {
	var $all = List.with_capacity(count)
	for id in version..<(version + count) {
		$all = $all.append({ id, name: "Record ${id.to_str()}" })
	}
	{ version, all: $all }
}

records_at : U64 -> Prepared
records_at = |count| prepared({ count, version: 0 })

everything : Question
everything = { search: "", order: Oldest }

expect {
	page = page_of(records_at(10), everything, { start: 4, count: 3 })
	page.total == 10 and page.start == 4 and page.records.map(|{ id, .. }| id) == [4, 5, 6]
}
expect page_of(records_at(10), { search: "Record 7", order: Oldest }, { start: 4, count: 3 }).records == [{ id: 7, name: "Record 7" }]
expect page_of(records_at(2), { search: "none", order: Newest }, { start: 4, count: 3 }).total == 0
# The same positions are other records in another order.
expect ids_of(records_at(10), Rows({ question: everything, version: 0, total: 10, change: Changed({ added: [{ start: 1, count: 2 }], removed: [{ start: 4, count: 1 }] }) })) == Changed({ added: [{ first: 1, count: 2 }], removed: [{ first: 4, count: 1 }] })
expect ids_of(records_at(10), Rows({ question: { search: "", order: Newest }, version: 0, total: 10, change: Replaced([{ start: 1, count: 2 }]) })) == Replaced([{ first: 7, count: 2 }])

store = Engine.store(
	Paged,
	{
		question: Engine.cell(everything),
		wanted: Engine.cell(first_window),
		version: Engine.cell(0.U64),
		attempt: Engine.cell(0.U64),
		page: Engine.cell(no_page),
		page_failed: Engine.cell(Bool.False),
		range_problem: Engine.cell(NoProblem),
		waiting: Engine.cell(no_gestures),
		selected: Engine.cell(no_runs),
		ticks: Engine.cell(0.U64),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	question : Engine.Cell(_, Question),
	wanted : Engine.Cell(_, Engine.Window),
	version : Engine.Cell(_, U64),
	attempt : Engine.Cell(_, U64),
	page : Engine.Cell(_, Page),
	page_failed : Engine.Cell(_, Bool),
	range_problem : Engine.Cell(_, [NoProblem, Unread, Changed]),
	waiting : Engine.Cell(_, List(Gesture)),
	selected : Engine.Cell(_, List(Runs.Run)),
	ticks : Engine.Cell(_, U64),
}
cells = store.cells()

## The list asks for nothing until it holds a row, so start with a window.
## A new search sends the list to its first row, and it asks for the rows there.
first_window : Engine.Window
first_window = { start: 0, count: 64 }

no_page : Page
no_page = { question: everything, version: 0, total: 0, start: 0, records: [] }

no_runs : List(Runs.Run)
no_runs = []

no_gestures : List(Gesture)
no_gestures = []

view : U64, List(Elem(Engine.StoreRoot(_))) -> Elem(Engine.StoreRoot(_))
view = |count, more| Ui.vstack(
	{ padding: All(16), align: Fill, width: AtLeast(360) },
	[
		Ui.search_field(
			cells.question.signal().map(|{ search, .. }| search),
			{ label: "Find records", on_input: Engine.handle(|search| [cells.question.update(|question| { ..question, search })]) },
		),
		Ui.button("Reverse", { on_press: Engine.does([cells.question.update(|question| { ..question, order: if (question.order == Oldest) Newest else Oldest })]) }),
		Ui.button("Change Records", { on_press: Engine.does([cells.version.update(|version| version + 1)]) }),
		pages(count),
		range_keys(count),
		list(),
		Ui.text(cells.selected.signal().map(|runs| "${Runs.count(runs).to_str()} selected"), {}),
		Engine.when(
			cells.page_failed.signal().map2(cells.range_problem.signal(), |page, range| page or range == Unread),
			|| Ui.hstack(
				{},
				[
					Ui.text("The records could not be read.", {}),
					Ui.button("Try Again", { on_press: Engine.does([cells.attempt.update(|n| n + 1)]) }),
				],
			),
			|| Ui.empty(),
		),
		Engine.when(
			cells.range_problem.signal().map(|problem| problem == Changed),
			|| Ui.text("The records changed. Select the range again.", {}),
			|| Ui.empty(),
		),
	].concat(more),
)

## Delete says what it would remove, so that a spec can tell whether an
## earlier click came first.
deleting : () -> Elem(Engine.StoreRoot(_))
deleting = || Engine.state(
	"",
	|deleted| Ui.vstack(
		{},
		[
			Ui.text(deleted.signal(), {}),
			Ui.shortcut([Ui.plain_key("Backspace")], { on_key: deleted.update_by(cells.selected.signal(), |_, runs| "Deleted ${Runs.count(runs).to_str()}") }),
		],
	),
)

## Ask for the same rows of the same records once more.
reading_again : () -> Elem(Engine.StoreRoot(_))
reading_again = || Ui.button("Read Again", { on_press: Engine.does([cells.attempt.update(|n| n + 1)]) })

## A clock that starts its own timer again. It has nothing to do with the records.
counting : () -> Elem(Engine.StoreRoot(_))
counting = || Engine.watch_latest(
	cells.ticks.signal(),
	|_| [Engine.timer(1000)],
	Engine.react(|_, _| [cells.ticks.update(|n| n + 1)]),
)

# tag::paged-list[]
## Ask again when the question, the version, the window or the attempt changes. The latest
## wins. A failure keeps the last page, so the list never empties.
pages : U64 -> Elem(Engine.StoreRoot(_))
pages = |count| Engine.watch_latest(
	{ question: cells.question.signal(), version: cells.version.signal(), window: cells.wanted.signal(), attempt: cells.attempt.signal() }.Engine.Signal,
	|{ question, version, window, .. }| [find.ask({ init: Value({ count, version }), input: { question, window } })],
	Engine.react(
		|_, answer| match answer {
			Ok(page) => [cells.page.set(page), cells.page_failed.set(Bool.False)]
			Err(_) => [cells.page_failed.set(Bool.True)]
		},
	),
)

list : () -> Elem(Engine.StoreRoot(_))
list = || {
	chosen = { page: cells.page.signal(), runs: cells.selected.signal(), waiting: cells.waiting.signal() }.Engine.Signal.map(shown_on)
	# Derived, so that a change works the ids out once and not in every row.
	Engine.derive(
		chosen,
		|ids| Ui.paged_list(
			{
				label: "Records",
				# From the answer, so the list moves when the new rows arrive.
				filter: cells.page.signal().map(|{ question, .. }| question.search),
				on_deselect: Handled(Engine.does([cells.selected.set(no_runs), cells.waiting.set(no_gestures), cells.range_problem.set(NoProblem)])),
			},
			{
				page: cells.page.signal().map(
					|{ question, version, total, start, records: held }| {
						question,
						version,
						total,
						start,
						rows: Engine.Rows.distinct(held, |{ id, .. }| id.to_str()),
					},
				),
				on_window: Engine.handle(|asked| [cells.wanted.set(asked)]),
				selection: Many({ count: cells.selected.signal().map(Runs.count), on_select_range: Engine.handle(|asked| [cells.waiting.update(|gestures| gestures.append(Rows(asked)))]) }),
			},
			|record| Ui.row(
				{
					selected: record.item().map2(ids.lift_row(), |{ id, .. }, held| if (held.contains(id)) Selected else Unselected),
					on_select: Engine.handle_by(
						record.item().map2(cells.waiting.signal(), |{ id, .. }, gestures| (id, gestures.is_empty())),
						|(id, settled), change|
							if change == Replaced {
								# A new selection drops the gestures still being read.
								[cells.selected.set([{ first: id, count: 1 }]), cells.waiting.set(no_gestures), cells.range_problem.set(NoProblem)]
							} else if settled {
								[cells.selected.update(|runs| Runs.apply(runs, Runs.one(id, change)))]
							} else {
								# Gestures take effect in the order the user made them.
								[cells.waiting.update(|gestures| gestures.append(One({ id, change })))]
							},
					),
				},
				[Ui.text(record.item().map(|{ name, .. }| name), {})],
			),
		),
	)
}

## The ids to show as selected on this page. The gestures that wait for the
## worker count too, so the list shows what the user did at once.
shown_on : { page : Page, runs : List(Runs.Run), waiting : List(Gesture) } -> List(U64)
shown_on = |{ page: { question, version, start, records: held, .. }, runs, waiting }| {
	# Each record looks through only the runs that reach this page.
	near = Runs.near(runs, held.map(|{ id, .. }| id))
	rows = held.map_with_index(|{ id, .. }, index| { id, place: start + index, on: Runs.contains(near, id) })
	# One pass over the page for each gesture, in the order the user made them.
	waiting
		.fold(
			rows,
			|before, gesture| match gesture {
				One({ id, change }) => before.map(|row| if (row.id == id) { ..row, on: change != Removed } else row)
				Rows(range) if range.question == question and range.version == version => match range.change {
					Replaced(windows) => {
						only = places(windows)
						before.map(|row| { ..row, on: Runs.contains(only, row.place) })
					}
					Changed({ added, removed }) => {
						(more, fewer) = (places(added), places(removed))
						before.map(|row| { ..row, on: Runs.contains(more, row.place) or (row.on and !Runs.contains(fewer, row.place)) })
					}
				}
				Rows({ change: Replaced(_), .. }) => before.map(|row| { ..row, on: Bool.False })
				Rows(_) => before
			},
		)
		.keep_if(|{ on, .. }| on)
		.map(|{ id, .. }| id)
}

places : List(Engine.Window) -> List(Runs.Run)
places = |windows| windows.map(|{ start, count }| { first: start, count })

## Turn the gestures into ids in the worker that holds the rows. They wait
## until they are read, so a failure loses none of the selection.
range_keys : U64 -> Elem(Engine.StoreRoot(_))
range_keys = |count| Engine.watch_latest(
	{ waiting: cells.waiting.signal(), version: cells.version.signal(), attempt: cells.attempt.signal() }.Engine.Signal,
	|{ waiting, version, .. }| if (waiting.is_empty()) [] else [keys_of.ask({ init: Value({ count, version }), input: waiting })],
	Engine.react(
		|_, answer| match answer {
			Ok({ changes, refused }) => [
				cells.selected.update(|held| changes.fold(held, Runs.apply)),
				cells.waiting.set(no_gestures),
				cells.range_problem.set(if (refused) Changed else NoProblem),
			]
			Err(_) => [cells.range_problem.set(Unread)]
		},
	),
)
# end::paged-list[]
