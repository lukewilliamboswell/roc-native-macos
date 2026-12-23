## To-Do keeps a short checklist in local storage. This module connects
## the store, views and effects. Task decisions and the format live in
## `logic/Todos.roc`. See the manual's "Keep a list and save it between launches".
app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst",
}

import logic.Todos
import pf.Engine exposing [Elem, Signal, State, Table]
import pf.Grants
import pf.Ui
import time.ClockTime
import time.GregorianDate

## Saving to local storage needs no service grants.
grants = Grants.none

## The boot facts supply the saved value under this key.
main : Engine.Program(_)
main = Engine.program_store({ storage_keys: ["todos"] }, start, |_boot| view())

# TODO(open-top-level)
# tag::store-table[]
## A store table is a cell with keyed rows. A row write tells the engine
## which task changed, so the view can keep every other row as it was.
## The draft and the next fresh key are ordinary cells in the same store.
store = Engine.store(
	ToDoStore,
	{
		todos: Engine.table(Table.empty({})),
		next: Engine.cell(0.U64),
		draft: Engine.cell(""),
		calendar_clock: Engine.cell(calendar_reading({})),
	}.Engine.Cells,
)

## The cells give handlers and views access to the shared data.
## Give every cell its type here. An empty list, outbox or tag leaves the
## type open, and Roc then builds the whole store again at each reference
## to `cells` instead of once at compile time.
cells : {
	todos : Engine.Cell(_, Table(U64, Todos.Todo)),
	next : Engine.Cell(_, U64),
	draft : Engine.Cell(_, Str),
	calendar_clock : Engine.Cell(_, CalendarClock),
}
cells = store.cells()

# end::store-table[]

# tag::load-todos[]
## Bring back the saved tasks in order. Use their positions as table
## keys. Even if saved ids repeat, the position of each row is unique.
start : Engine.Boot -> Engine.Store(_, _)
start = |boot| {
	saved = Todos.decode(Engine.boot_storage(boot, "todos") ?? "")
	match Table.from_list(saved.map_with_index(|todo, key| { key, row: todo })) {
		Ok(todos) =>
			store
				.with_initial(cells.todos, todos)
				.with_initial(cells.next, saved.len())
				.with_initial(cells.calendar_clock, calendar_reading(boot))
		Err(DuplicateKey(key)) => crash "To-Do: the table key ${key.to_str()} repeats"
	}
}

# end::load-todos[]

CalendarClock : { today : GregorianDate, next : [Wait(U32), Sample] }

calendar_reading : Engine.Boot -> CalendarClock
calendar_reading = |boot| {
	offset = boot.zone.offset_at(boot.now_ms) ?? 0
	{
		today: Todos.calendar_today(boot.now_ms, offset),
		next: Wait(Todos.calendar_delay(boot.now_ms, |at| boot.zone.offset_at(at) ?? offset)),
	}
}

CalendarAnswer : [Wake, Sampled(CalendarClock)]

## Keep the boot date live with one timer at a time. Each wake samples
## the wall clock and zone again, including after sleep or an offset change.
calendar_refresh : () -> Elem(Engine.StoreRoot(_))
calendar_refresh = || Engine.watch(
	cells.calendar_clock.signal(),
	|clock| match clock.next {
		Wait(delay) => [Engine.timer(delay).map_ok(|_| Wake).map_err(|_| SampleFailed)]
		Sample => [Engine.environment({}).map_ok(|boot| Sampled(calendar_reading(boot))).map_err(|_| SampleFailed)]
	},
	Engine.react(calendar_answer),
)

calendar_answer : CalendarClock, Try(CalendarAnswer, [SampleFailed]) -> List(Engine.Write(_))
calendar_answer = |clock, answer| {
	next = match answer {
		Ok(Wake) => { ..clock, next: Sample }
		Ok(Sampled(reading)) => reading
		Err(SampleFailed) => match clock.next {
			Wait(_) => { ..clock, next: Sample }
			Sample => { ..clock, next: Wait(60_000) }
		}
	}
	[cells.calendar_clock.set(next)]
}

## Page spacing and native appearance colors shared by the view.
Theme : { page : Ui.VStackProps, count : Ui.TextProps, panel : Ui.BoxProps }

## Semantic colors follow the user's appearance. The root's minimum width
## leaves space for the draft, filter labels and footer at its smallest.
theme : Theme
theme = {
	page: { spacing: 16, align: Fill, width: AtLeast(440), padding: All(20) },
	count: { style: Subheadline, color: SecondaryLabel, design: MonospacedDigits },
	panel: { fill: TextBackground, padding: All(8), border: Line({ color: Separator, width: 1 }), radius: 12, height: Fill },
}

# TODO(omitted-signals)
## The form edits the draft. The footer counts and clears tasks across
## the whole list, including any the current filter hides.
view : () -> Elem(Engine.StoreRoot(_))
view = || {
	todos = cells.todos.signal()
	count = todos.map(|table| Todos.remaining(task_values(table)))
	draft = adding()
	Ui.window(
		# tag::todo-window[]
		{
			# Keep the app name in the title. A document app can use Title(name).
			title: Engine.const(AppTitle),
			# The number is status for the list, so it belongs in the subtitle.
			subtitle: count.map(|{ open, .. }| if (open == 1) "1 item left" else "${open.to_str()} items left"),
			startup: { size: Size({ width: 520, height: 640 }) },
			# The name keys the saved position and size. Give each open window its own name.
			frame: Remember("main"),
			# Keep the Add field and the filters visible while resizing.
			min_size: Engine.const(Constrained({ width: Points(480), height: Points(500) })),
		},
		# end::todo-window[]
		Ui.vstack(
			theme.page,
			[
				Ui.text("To-Do", { style: LargeTitle, weight: Bold }),
				saving(),
				calendar_refresh(),
				# tag::dock-badge[]
				# Clear the badge when all tasks are complete.
				Ui.dock_tile({ badge: count.map(|remaining| Todos.remaining_badge(remaining.open)) }),
				# end::dock-badge[]
				# Only a successful add advances the next key.
				Engine.watch_changes(cells.next.signal(), |_| [Engine.command(Focus("draft"))], Engine.ignore({})),
				# tag::add-form[]
				Ui.form(
					{ on_submit: Engine.handle_by(draft, |at, _| added(at)), align: Fill },
					[
						Ui.hstack(
							{ spacing: 8 },
							[
								Ui.text_field(cells.draft.signal(), { label: "New to-do", focus_name: Named("draft"), placeholder: "What needs doing?", on_input: Engine.handle(|typed| [cells.draft.set(typed)]), bezel: Rounded, size: Large, width: Fill }),
								Ui.submit_button("Add", { icon: Symbol("plus"), size: Large }),
							],
						),
					],
				),
				# end::add-form[]
				Engine.state(All, |showing| task_list(showing)),
				Ui.hstack(
					{},
					[
						Ui.text(count.map(|{ open, total }| "${open.to_str()} of ${total.to_str()} left"), theme.count),
						Ui.spacer(),
						Ui.button(
							"Clear Completed",
							{
								enabled: count.map(|{ open, total }| open < total),
								on_press: Engine.handle(|_| [cells.todos.update(cleared)]),
							},
						),
					],
				),
				Ui.menu_bar(
					{
						file: [
							Ui.menu_action({
								title: "New To-Do",
								enabled: Engine.const(Bool.True),
								on_run: Engine.handle_by(draft, |at, _| added(at)),
								key: Key(Ui.command_key("n")),
							}),
						],
					},
					[],
				),
			],
		),
	)
}

# tag::save-todos[]
## Save after a change to the tasks. Sorting by key gives the codec the
## same order the list draws. Mount and filter selection never save.
saving : () -> Elem(Engine.StoreRoot(_))
saving = || {
	saved = cells.todos.signal().map(
		|table| {
			rows = table.fold([], |found, key, task| found.append({ key, task }))
			Todos.encode(rows.sort_by(|kept| kept.key).map(|kept| kept.task))
		},
	)
	Engine.watch_changes(
		saved,
		|text| [Engine.command(Engine.storage_set(Local, { key: "todos", value: text }))],
		Engine.ignore({}),
	)
}

# end::save-todos[]

## Keep the chosen filter in view state. Its query derives a view of the
## table without copying rows to a second store or saving the selection.
task_list : State(ctx, Todos.Filter) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
task_list = |showing| {
	query = showing.signal()
	has_rows = { filter: query, todos: cells.todos.signal() }.Signal.map(
		|{ filter, todos }| todos.fold(Bool.False, |found, _, todo| found or Todos.matches(todo, filter)),
	)
	Ui.vstack(
		{ spacing: 8, align: Fill, height: Fill },
		[
			# tag::filter-control[]
			Ui.segmented(
				query.map(Todos.filter_name),
				{
					label: "To-do filter",
					choices: [{ key: "all", label: "All" }, { key: "active", label: "Active" }, { key: "done", label: "Done" }],
					on_change: showing.set_value(|held, key| Todos.filter_from_name(key) ?? held),
					width: Fill,
				},
			),
			# end::filter-control[]
			# tag::aggregate-checkbox[]
			Ui.aggregate_checkbox(
				"Mark all as done",
				{
					state: cells.todos.signal().map(|table| Ui.check_state(task_values(table).map(|todo| Todos.matches(todo, Done)))),
					enabled: cells.todos.signal().map(|table| table.len() > 0),
					on_change: Engine.handle(|done| [cells.todos.update(|table| mark_all(table, done))]),
				},
			),
			# end::aggregate-checkbox[]
			Ui.box(
				theme.panel,
				Engine.when(
					has_rows,
					|| Ui.scroll(
						{ opening_height: 220, spacing: 2 },
						# tag::table-view[]
						Engine.table_view(
							cells.todos,
							{ query, plan, window: Engine.const(Engine.every_row) },
							|key, todo| row(key, todo),
						),
						# end::table-view[]
					),
					|| empty(query),
				),
			),
		],
	)
}

## Give each empty filter its own message. Keep the same list height as
## the populated scroll area so adding a task doesn't shift the footer.
empty : Signal(ctx, Todos.Filter) -> Elem(ctx)
empty = |filter|
	Ui.vstack(
		{ spacing: 8, align: Center, width: Fill, height: AtLeast(220), padding: All(24) },
		[
			Ui.spacer(),
			Ui.image("checkmark.circle", { style: LargeTitle, color: SecondaryLabel }),
			Ui.text(
				filter.map(
					|chosen| match chosen {
						All => "Nothing to do"
						Open => "Nothing left to do"
						Done => "Nothing done yet"
					},
				),
				{ style: Headline },
			),
			Ui.text(
				filter.map(
					|chosen| match chosen {
						All => "Add a task above to start your list."
						Open => "Add a task or switch to All to see completed tasks."
						Done => "Check off a task and it will appear here."
					},
				),
				{ style: Subheadline, color: SecondaryLabel },
			),
			Ui.spacer(),
		],
	)

## The table view builds a row for each visible key and keeps that row
## while the key remains visible. Its State can only write that task.
row : Signal(r, U64), State(r, Todos.Todo) -> Elem(r)
	where [r.store : () -> Engine.Reach(r, _)]
row = |key, todo| {
	held = todo.signal()
	title = held.map(|task| task.title)
	remove_title = title.map(|name| "Remove ${name}")
	done = held.map(|task| Todos.matches(task, Done))
	due_status = { task: held, today: cells.calendar_clock.signal().map(|clock| clock.today) }.Signal

	Ui.hstack(
		{ spacing: 8, padding: Axes({ horizontal: 8, vertical: 7 }) },
		[
			Ui.checkbox(
				title,
				{
					checked: done,
					on_change: todo.set_value(|was, checked| if (checked == Todos.matches(was, Done)) was else Todos.toggled(was)),
					# The name still identifies this checkbox to VoiceOver.
					title_display: Hidden,
				},
			),
			# The editor keeps its draft until commit. Only this row's title
			# can change, and a blank commit restores the previous title.
			# tag::rename-task[]
			Ui.editable_text(title, { on_commit: todo.set_value(Todos.retitle), squeeze: Yield }),
			# end::rename-task[]
			Engine.when(
				held.map(|task| task.due != NoDueDate),
				|| Ui.text_s(
					due_status.map(|{ task, today }| Todos.due_text(task, today)),
					due_status.map(|{ task, today }| { style: Caption1, color: if (Todos.overdue(task, today)) Red else SecondaryLabel }),
				),
				|| Ui.empty(),
			),
			Ui.tooltip(
				remove_title,
				Ui.button(
					remove_title,
					{
						on_press: Engine.handle_by(key, |row_key, _| [cells.todos.update(|table| table.remove(row_key))]),
						icon: Symbol("trash"),
						title_display: Hidden,
						bezel: Borderless,
						size: Small,
					},
				),
			),
			Engine.state(closed_draft, |draft| details(key.lift(), held.lift(), draft)),
		],
	)
}

## Draft notes belong to the row. Dropping the row drops its popover.
DetailDraft : [Closed, Opened(Str)]

closed_draft : DetailDraft
closed_draft = Closed

# tag::task-popover[]
## Use row state for presentation and protect edits until saved or discarded.
details : Signal(r, U64), Signal(r, Todos.Todo), State(r, DetailDraft) -> Elem(r)
	where [r.store : () -> Engine.Reach(r, _)]
details = |key, task, draft| {
	saved = task.map(|item| item.notes)
	text = draft.signal().map(
		|current| match current {
			Closed => ""
			Opened(value) => value
		},
	)
	changed = { text, saved }.Signal.map(|at| at.text != at.saved)
	Ui.popover(
		{
			presentation: draft.signal().map(
				|current| match current {
					Closed => Dismissed
					Opened(_) => Presented
				},
			),
			label: "Details",
			edge: Leading,
			on_dismiss: draft.set_value(|current, dirty| if (dirty) current else Closed).from_payload_by(changed, |dirty, _| dirty),
			content: || Ui.vstack(
				{ spacing: 8, padding: All(12) },
				[
					Ui.text(task.map(|item| item.title), { style: Headline }),
					schedule(key, task),
					Ui.text_area(text, { label: "Task notes", on_input: draft.set_value(|_, notes| Opened(notes)) }),
					Ui.hstack(
						{ spacing: 8 },
						[
							Ui.button("Discard", { on_press: draft.update(|_| Closed) }),
							Ui.button(
								"Save Notes",
								{
									enabled: changed,
									on_press: Engine.handle_by(
										{ key, text }.Signal.map(|at| at),
										|at, _| [
											cells.todos.update(|table| table.update(at.key, |item| { ..item, notes: at.text })),
										],
									),
								},
							),
						],
					),
				],
			),
		},
		Ui.button(
			task.map(|item| "Details for ${item.title}"),
			{
				icon: Symbol("info.circle"),
				title_display: Hidden,
				bezel: Borderless,
				size: Small,
				on_press: draft.set_value(
					|current, notes| match current {
						Closed => Opened(notes)
						Opened(_) => current
					},
				).from_payload_by(saved, |notes, _| notes),
			},
		),
	)
}

# end::task-popover[]

# tag::todo-pickers[]
## Undated tasks can take today's date with the checkbox. The native
## picker has a real value even while the optional date is disabled.
schedule : Signal(r, U64), Signal(r, Todos.Todo) -> Elem(r)
	where [r.store : () -> Engine.Reach(r, _)]
schedule = |key, task| {
	today = cells.calendar_clock.signal().map(|clock| clock.today)
	has_due = task.map(|item| item.due != NoDueDate)
	due = { due: task.map(|item| item.due), today }.Signal.map(
		|at| match at.due {
			NoDueDate => at.today
			Due(date) => date
		},
	)
	remind = task.map(|item| item.reminder != NoReminder)
	default_time = ClockTime.parse("09:00:00") ?? crash "To-Do: invalid default reminder time"
	time = task.map(
		|item| match item.reminder {
			NoReminder => default_time
			Reminder(value) => value
		},
	)
	Ui.vstack(
		{ spacing: 6 },
		[
			Ui.checkbox(
				"Has due date",
				{
					checked: has_due,
					on_change: Engine.handle_by(
						{ key, today }.Signal,
						|at, active| [
							cells.todos.update(|table| table.update(at.key, |item| { ..item, due: if (active) Due(at.today) else NoDueDate })),
						],
					),
				},
			),
			Ui.date_picker(
				due,
				{
					label: "Due date",
					min: today.map(|date| Limit(date)),
					enabled: has_due,
					on_change: Engine.handle_by(
						key,
						|id, date| [
							cells.todos.update(|table| table.update(id, |item| { ..item, due: Due(date) })),
						],
					),
				},
			),
			Ui.checkbox(
				"Remind me",
				{
					checked: remind,
					on_change: Engine.handle_by(
						key,
						|id, active| [
							cells.todos.update(|table| table.update(id, |item| { ..item, reminder: if (active) Reminder(default_time) else NoReminder })),
						],
					),
				},
			),
			Ui.time_picker(
				time,
				{
					label: "Remind at",
					enabled: remind,
					on_change: Engine.handle_by(
						key,
						|id, value| [
							cells.todos.update(|table| table.update(id, |item| { ..item, reminder: Reminder(value) })),
						],
					),
				},
			),
		],
	)
}

# end::todo-pickers[]

## Table keys are reassigned at launch. The saved ids can have gaps, so
## append above the largest saved id. If it is already at the limit, find
## the first gap instead. Repeated ids do not advance the search.
fresh_id : Table(U64, Todos.Todo) -> U64
fresh_id = |table| {
	largest = table.fold(0.U64, |n, _, todo| n.max(todo.id))
	if table.len() == 0 {
		return 0
	}
	if largest < U64.highest {
		return largest + 1
	}

	var $next = 0.U64
	for task in task_values(table).sort_by(|todo| todo.id) {
		if task.id == $next {
			$next = $next + 1
		}
	}
	$next
}

## Read the draft, table key and persistent id only at submission time.
adding : () -> Signal(ctx, { title : Str, key : U64, id : U64 })
	where [ctx.store : () -> Engine.Reach(ctx, _)]
adding = || { title: cells.draft.signal(), key: cells.next.signal(), id: cells.todos.signal().map(fresh_id) }.Signal.map(|draft| draft)

# tag::add-task[]
## A blank title leaves the draft and store alone. A valid one inserts
## its row, advances the key and empties the draft in the same turn.
added : { title : Str, key : U64, id : U64 } -> List(Engine.Write(_))
added = |{ title, key, id }|
	match Todos.new_task({ title, id }) {
		Ok(todo) => [
			cells.todos.update(|table| table.insert(key, todo)),
			cells.next.set(key + 1),
			cells.draft.set(""),
		]
		Err(BlankTitle) => []
	}

# end::add-task[]

# tag::filter-plan[]
## Filter by task state and order by due date, keeping addition order for ties.
plan : Todos.Filter -> Engine.QueryPlan(U64, Todos.Todo, Todos.SortKey)
plan = |filter| { keep: |_, todo| Todos.matches(todo, filter), sort: Todos.sort_key }

# end::filter-plan[]

## Read the tasks in any order for decisions over the whole table.
task_values : Table(U64, Todos.Todo) -> List(Todos.Todo)
task_values = |table| table.fold([], |tasks, _, task| tasks.append(task))

# tag::mark-all[]
## List the tasks that change, then write the table once. A task that is written
## under its own key keeps its place and its row.
mark_all : Table(U64, Todos.Todo), Bool -> Table(U64, Todos.Todo)
mark_all = |table, done| {
	state = if (done) Done else Open
	table.apply(table.fold([], |changes, key, task| if (task.state == state) changes else changes.append(Put(key, { ..task, state }))))
}

# end::mark-all[]

# tag::clear-completed[]
## Remove only the completed keys. The open tasks stay as they are, with
## their rows and what a row remembers, and the next key does not change.
cleared : Table(U64, Todos.Todo) -> Table(U64, Todos.Todo)
cleared = |table|
	table.apply(table.fold([], |changes, key, task| if (Todos.matches(task, Done)) changes.append(Remove(key)) else changes))

# end::clear-completed[]

## To-Do declares no grants.
expect Grants.check(grants) == Ok({})

## Submitting writes a task under the current key and advances that key.
expect {
	after = store.after(added({ title: "Buy milk", key: 0, id: 0 }))
	after.read(cells.todos).get(0) == Ok({ id: 0, title: "Buy milk", state: Open, notes: "", due: NoDueDate, reminder: NoReminder }) and after.read(cells.next) == 1
}

## Removing the middle task and restoring the other two leaves saved id
## 2 on row 1. Adding the next task must not give it that id again.
expect {
	saved = Todos.decode("todos/1\n0:-A\n2:-C")
	rows = Table.from_list(saved.map_with_index(|todo, key| { key, row: todo })) ?? Table.empty({})
	after = store.with_initial(cells.todos, rows).after(added({ title: "D", key: 2, id: fresh_id(rows) }))
	list = task_values(after.read(cells.todos)).sort_by(|todo| todo.id)
	list.map(|todo| todo.id) == [0, 2, 3] and Todos.remove(list, 2).map(|todo| todo.title) == ["A", "D"]
}

## A saved maximum id leaves lower gaps available, including after duplicates.
expect {
	saved = Todos.decode("todos/1\n0:-A\n0:+B\n2:-C\n18446744073709551615:-D")
	rows = Table.from_list(saved.map_with_index(|todo, key| { key, row: todo })) ?? Table.empty({})
	fresh_id(rows) == 1
}

## A whitespace-only draft never writes the store.
expect added({ title: " \t", key: 3, id: 5 }).is_empty()

## Clearing removes every completed row and leaves the existing keys of the
## open rows intact, even when they share a saved id with a completed task.
expect {
	task = |key| { id: 42, title: "Task ${key.to_str()}", state: if (key % 3 == 0) Open else Done, notes: "", due: NoDueDate, reminder: NoReminder }
	table = Table.from_list((0.U64).until(8).map(|key| { key, row: task(key) }).collect())?
	kept = cleared(table)
	kept.len() == 3 and [0, 3, 6].all(|key| kept.get(key) == Ok(task(key)))
}
