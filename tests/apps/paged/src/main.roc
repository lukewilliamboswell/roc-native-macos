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
		{ storage_keys: ["records"] },
		|_| store,
		|boot| view(U64.from_str(Engine.boot_storage(boot, "records") ?? "") ?? 1000),
	).with_workers([records.registration([find.registration(), keys_of.registration()])])

Record : { id : U64, name : Str }

# tag::records[]
## The records' owner counts up `version` at every change.
Source : { count : U64, version : U64 }

Prepared : { version : U64, all : List(Record) }

## Everything that decides which records are shown and in what order.
Question : { search : Str, order : [Oldest, Newest] }

Page : { question : Question, version : U64, total : U64, start : U64, records : List(Record) }

Failure : [DiskUnavailable, RecordsChanged]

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

## Positions mean records only under their question and version. Refuse a
## range from another version, whose positions can name other records now.
## Answer with runs of ids, so that a long range stays a short answer.
keys_of : Worker.PreparedTask(Source, Prepared, List(Ui.PageRanges(Question)), List(Runs.Change), Failure)
keys_of = records.task({
	name: "roc-native-macos.fixture/paged/keys-of",
	run!: |data, ranges|
		if ranges.any(|{ version, .. }| version != data.version) {
			Err(RecordsChanged)
		} else {
			Ok(ranges.map(|asked| keys_at(data, asked)))
		},
	on_cancel: Finish,
})

keys_at : Prepared, Ui.PageRanges(Question) -> Runs.Change
keys_at = |{ all, .. }, { question, added, removed, .. }| {
	found = matches(all, question)
	ids = |windows| Runs.of_ids(windows.map(|{ start, count }| found.sublist({ start, len: count }).map(|{ id, .. }| id)).join())
	{ added: ids(added), removed: ids(removed) }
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
expect keys_at(records_at(10), { question: everything, version: 0, total: 10, added: [{ start: 1, count: 2 }], removed: [{ start: 4, count: 1 }] }) == { added: [{ first: 1, count: 2 }], removed: [{ first: 4, count: 1 }] }
expect keys_at(records_at(10), { question: { search: "", order: Newest }, version: 0, total: 10, added: [{ start: 1, count: 2 }], removed: [] }) == { added: [{ first: 7, count: 2 }], removed: [] }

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
		ranges: Engine.cell(no_ranges),
		selected: Engine.cell(no_runs),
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
	ranges : Engine.Cell(_, List(Ui.PageRanges(Question))),
	selected : Engine.Cell(_, List(Runs.Run)),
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

no_ranges : List(Ui.PageRanges(Question))
no_ranges = []

view : U64 -> Elem(Engine.StoreRoot(_))
view = |count| Ui.vstack(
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
	],
)

# tag::paged-list[]
## Ask again when the question, the version, the window or the attempt changes. The latest
## wins. A failure keeps the last page, so the list never empties.
pages : U64 -> Elem(Engine.StoreRoot(_))
pages = |count| Engine.watch_latest(
	{ question: cells.question.signal(), version: cells.version.signal(), window: cells.wanted.signal(), attempt: cells.attempt.signal() }.Engine.Signal,
	|{ question, version, window, .. }| [find.ask({ init: { count, version }, input: { question, window } })],
	Engine.react(
		|_, answer| match answer {
			Ok(page) => [cells.page.set(page), cells.page_failed.set(Bool.False)]
			Err(_) => [cells.page_failed.set(Bool.True)]
		},
	),
)

list : () -> Elem(Engine.StoreRoot(_))
list = || {
	page = cells.page.signal()
	# Each row looks through only the runs that reach this page.
	chosen = page.map2(cells.selected.signal(), |{ records: held, .. }, runs| Runs.near(runs, held.map(|{ id, .. }| id)))
	Ui.paged_list(
		{
			label: "Records",
			# From the answer, so the list moves when the new rows arrive.
			filter: page.map(|{ question, .. }| question.search),
			selection: Many({ on_select_range: Engine.handle(|asked| [cells.ranges.update(|waiting| waiting.append(asked))]) }),
			on_deselect: Handled(Engine.does([cells.selected.set(no_runs), cells.ranges.set(no_ranges), cells.range_problem.set(NoProblem)])),
		},
		{
			page: page.map(
				|{ question, version, total, start, records: held }| {
					question,
					version,
					total,
					start,
					rows: Engine.Rows.distinct(held, |{ id, .. }| id.to_str()),
				},
			),
			on_window: Engine.handle(|asked| [cells.wanted.set(asked)]),
		},
		|record| Ui.row(
			{
				selected: record.item().map2(chosen.lift_row(), |{ id, .. }, runs| if (Runs.contains(runs, id)) Selected else Unselected),
				on_select: Engine.handle_by(
					record.item(),
					|{ id, .. }, change| match change {
						# A new selection drops the ranges still being read.
						Replaced => [cells.selected.set([{ first: id, count: 1 }]), cells.ranges.set(no_ranges), cells.range_problem.set(NoProblem)]
						Added => [cells.selected.update(|runs| Runs.apply(runs, { added: [{ first: id, count: 1 }], removed: [] }))]
						Removed => [cells.selected.update(|runs| Runs.apply(runs, { added: [], removed: [{ first: id, count: 1 }] }))]
					},
				),
			},
			[Ui.text(record.item().map(|{ name, .. }| name), {})],
		),
	)
}

## Turn each range into ids in the worker that holds the rows. The ranges
## wait until they are read, so a failure loses none of the selection.
range_keys : U64 -> Elem(Engine.StoreRoot(_))
range_keys = |count| Engine.watch_latest(
	{ ranges: cells.ranges.signal(), version: cells.version.signal(), attempt: cells.attempt.signal() }.Engine.Signal,
	|{ ranges, version, .. }| if (ranges.is_empty()) [] else [keys_of.ask({ init: { count, version }, input: ranges })],
	Engine.react(
		|_, answer| match answer {
			Ok(changes) => [
				cells.selected.update(|held| changes.fold(held, Runs.apply)),
				cells.ranges.set(no_ranges),
				cells.range_problem.set(NoProblem),
			]
			Err(Failed(RecordsChanged)) => [cells.ranges.set(no_ranges), cells.range_problem.set(Changed)]
			Err(_) => [cells.range_problem.set(Unread)]
		},
	),
)
# end::paged-list[]
