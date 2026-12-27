## To-Do keeps a checklist in the order that the user gives it. This module
## connects the store and the views. Task decisions are in `logic/Todos.roc`,
## the jobs that read and save the tasks in
## `Shelf.roc`, and the look of the window in `Look.roc`. See the manual's "Keep a list and save it between launches".
app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst",
}

import logic.Link
import logic.Reminders
import logic.Todos
import pf.App
import pf.Clipboard
import pf.Engine exposing [Elem, HandlerOf, OrderedTable, Signal, State]
import pf.Format
import pf.Grants
import pf.Notifications
import pf.Sqlite
import pf.Ui
import pf.Worker
import time.ClockTime
import time.GregorianDate
import Look
import Shelf

## The tasks are in a database, and worker jobs read and write it. Edit > Copy and
## Cut put a task on the clipboard, and notifications remind the user of tasks.
grants = Grants.use([Grants.workers, Grants.sqlite, Grants.clipboard, Grants.notifications])

main : Engine.Program(_)
main = Engine.program_store({}, start, |_boot| view())
	.with_workers([Shelf.load.registration(), Shelf.save.registration(), Shelf.plan.registration(), Shelf.keep.registration()])

# TODO(open-top-level)
# tag::store-table[]
## The tasks are rows of an ordered table: each has a key, and a place that the
## user gives it. The table also holds which row is selected. `open` counts the
## open tasks, so that no change has to look at all of them.
store = Engine.store(
	ToDoStore,
	{
		todos: Engine.selectable_ordered_table({ rows: OrderedTable.empty({}), selectable: |_, _| Bool.True }),
		open: Engine.cell(0.U64),
		next_number: Engine.cell(0.U64),
		draft: Engine.cell(""),
		early: Engine.cell([]),
		links: Engine.cell([]),
		notes: Engine.cell(Dict.empty()),
		filter: Engine.cell(All),
		loading: Engine.cell(Reading),
		unsaved: Engine.cell(Todos.Unsaved.none),
		history: Engine.cell(Todos.History.none),
		leaving: Engine.cell(Dismissed),
		commands: Engine.outbox_cell({}),
		copies: Engine.outbox_cell({}),
		permission_asks: Engine.outbox_cell({}),
		postponed: Engine.outbox_cell({}),
		not_postponed: Engine.cell(0.U64),
		reminders: Engine.cell(Reminders.Round.none),
		message: Engine.cell(""),
		calendar_clock: Engine.cell(calendar_reading({})),
	}.Engine.Cells,
)

## Whether the tasks are here.
Loading : [Reading, Here, Failed(Str)]

## The cells give handlers and views access to the shared data.
## Give every cell its type here. An empty list, outbox or tag leaves the
## type open, and Roc then builds the whole store again at each reference
## to `cells` instead of once at compile time.
cells : {
	todos : Engine.SelectableOrderedTable(_, U64, Todos.Todo),
	open : Engine.Cell(_, U64),
	next_number : Engine.Cell(_, U64),
	draft : Engine.Cell(_, Str),
	early : Engine.Cell(_, List(Str)),
	links : Engine.Cell(_, List(Target)),
	notes : Engine.Cell(_, Dict(U64, Str)),
	filter : Engine.Cell(_, Todos.Filter),
	loading : Engine.Cell(_, Loading),
	unsaved : Engine.Cell(_, Todos.Unsaved),
	history : Engine.Cell(_, Todos.History),
	leaving : Engine.Cell(_, Ui.AlertPresentation),
	commands : Engine.OutboxCell(_, Engine.Command),
	copies : Engine.OutboxCell(_, Copy),
	permission_asks : Engine.OutboxCell(_, {}),
	postponed : Engine.OutboxCell(_, U64),
	not_postponed : Engine.Cell(_, U64),
	reminders : Engine.Cell(_, Reminders.Round),
	message : Engine.Cell(_, Str),
	calendar_clock : Engine.Cell(_, CalendarClock),
}
cells = store.cells()

# end::store-table[]

start : Engine.Boot -> Engine.Store(_, _)
start = |boot| store.sending([
	cells.commands.sent_by(Engine.on_post(|command| [Engine.command(command)], Engine.ignore({}))),
	# tag::copy-task[]
	cells.copies.sent_by(
		Engine.on_post(
			|{ title, .. }| [Clipboard.copy_text(title)],
			Engine.react_by(cells.todos.rows.signal(), copied),
		),
	),
	# end::copy-task[]
	# tag::ask-permission[]
	cells.permission_asks.sent_by(
		Engine.on_post(
			|{}| [Notifications.ask_permission()],
			# Whatever the answer is, the next round reads what the user decided.
			Engine.react(|_, _| [check_reminders]),
		),
	),
	# end::ask-permission[]
	cells.postponed.sent_by(Engine.on_post(|_| [Engine.environment({})], Engine.react_by(cells.todos.rows.signal(), postponed))),
]).with_initial(cells.calendar_clock, calendar_reading(boot))

# tag::load-todos[]
## Ask for the tasks when the app starts, and again if the user tries again.
loader : () -> Elem(Engine.StoreRoot(_))
loader = || Engine.watch(
	cells.loading.signal(),
	|loading| match loading {
		Reading => [Shelf.load.ask({})]
		_ => []
	},
	Engine.react_by({ early: cells.early.signal(), links: cells.links.signal() }.Signal.map(|at| at), |waiting, _, answer| loaded(waiting, answer)),
)

## The tasks that the user added meanwhile go after those of the database, and the
## links that came meanwhile are followed now, one after another. With a task that
## can't be read nothing is shown, because a change could write over it.
loaded : { early : List(Str), links : List(Target) }, Try(Sqlite.Rows, Worker.Error(Str)) -> List(Engine.Write(_))
loaded = |{ early, links }, answer| match answer.map_ok(|found| Todos.all_from_cells(found.to_list())) {
	Ok(Ok(rows)) => {
		todos = OrderedTable.from_list(rows) ?? crash "To-Do: two tasks have the same number"
		first = todos.fold(0.U64, |largest, id, _| largest.max(id)) + 1
		[
			cells.todos.rows.set(todos),
			cells.open.set(todos.fold(0.U64, |count, _, task| count + Todos.open_count(task))),
			cells.next_number.set(first),
			cells.early.set([]),
			cells.links.set([]),
			cells.loading.set(Here),
			check_reminders,
		]
			.concat(early.map_with_index(|title, at| inserted(todos, first + at, title)).join())
			.concat(followed_all(todos, links))
	}
	Ok(Err(NotATask)) => [cells.loading.set(Failed("This version of To-Do can't read one of the tasks, so it changes none. Open them with the version that saved them."))]
	Err(problem) => [cells.loading.set(Failed(explain(problem)))]
}

# end::load-todos[]

# tag::follow-link[]
## What leads to a task from outside the app.
Target : [Link(Str), Notification(Str), Pressed({ tag : Str, button : Str })]

## Follow the links that macOS gives the app, and the notifications that the user
## clicks. One that started the app comes before the tasks have been read, so it waits
## for them.
link_opener : () -> Elem(Engine.StoreRoot(_))
link_opener = || Engine.watch(
	Engine.const({}),
	|_| [App.events()],
	Engine.react_by(
		{ loading: cells.loading.signal(), todos: cells.todos.rows.signal() }.Signal.map(|at| at),
		|{ loading, todos }, _, asked| match asked {
			Ok(UrlOpened(link)) => arrived(loading, todos, Link(link))
			Ok(NotificationClicked({ tag, button: Body })) => arrived(loading, todos, Notification(tag))
			Ok(NotificationClicked({ tag, button: Button(button) })) => arrived(loading, todos, Pressed({ tag, button }))
			# `macos.json` declares no kind of file, so nobody opens one with this app.
			_ => []
		},
	),
)

arrived : Loading, OrderedTable(U64, Todos.Todo), Target -> List(Engine.Write(_))
arrived = |loading, todos, target| if (loading == Here) followed(todos, target) else [cells.links.update(|links| links.append(target))]

## Show the task of a link or a notification, in the view of all tasks if the filter
## hides it. A link only shows something, because any website can send one, and a
## notification can be older than the list. The footer says when one leads nowhere.
## Several can be followed in one turn, so each write updates what the one before it
## wrote.
followed : OrderedTable(U64, Todos.Todo), Target -> List(Engine.Write(_))
followed = |todos, target| match target {
	Link(url) => task_shown(todos, Link.task(url), "The link leads to no task here.")
	Notification(tag) if tag == Reminders.missed_name or tag == Reminders.unsaved_name => [cells.message.update(|_| ""), cells.not_postponed.update(|_| 0)]
	Notification(tag) => task_shown(todos, Reminders.task(tag), task_is_gone)
	Pressed(press) => pressed(todos, press)
}

task_is_gone : Str
task_is_gone = "The task of this notification is no longer in the list."

task_shown : OrderedTable(U64, Todos.Todo), Try(U64, [NotATask]), Str -> List(Engine.Write(_))
task_shown = |todos, task_id, nowhere| {
	found = task_id.map_ok(|id| (id, todos.get(id)))
	match found {
		Ok((id, Ok(task))) => [
			cells.filter.update(|filter| if (Todos.matches(task, filter)) filter else All),
			cells.todos.selection.select([id]),
			cells.todos.selection.show(id),
			cells.message.update(|_| ""),
		]
		_ => [cells.message.update(|_| nowhere)]
	}
}

# end::follow-link[]

# tag::notification-buttons[]
## The buttons of a reminder. To-Do can have ended since macOS showed it, so a press
## can be what starts To-Do again.
reminder_buttons : List(Notifications.Button)
reminder_buttons = [{ id: "done", label: "Done" }, { id: "later", label: "In an Hour" }]

## Change the task. The notification can be older than the list, so nothing happens to a
## task that is done or gone. The next round withdraws the notification, and not before
## the change is saved, so that a failure leaves it there.
pressed : OrderedTable(U64, Todos.Todo), { tag : Str, button : Str } -> List(Engine.Write(_))
pressed = |todos, { tag, button }| match Reminders.task(tag).map_ok(|id| (id, todos.get(id))) {
	Ok((id, Ok(task))) if task.state == Open => if (button == "later") [cells.postponed.post(id)] else changed_by_press(todos, id, task, after_press(task, button))
	Ok((_, Ok(_))) => [check_reminders]
	_ => [check_reminders, cells.message.update(|_| task_is_gone)]
}

after_press : Todos.Todo, Str -> Todos.Todo
after_press = |task, button| if (button == "done") { ..task, state: Done } else task

## Several can have waited for the tasks, and each finds what the one before it did.
followed_all : OrderedTable(U64, Todos.Todo), List(Target) -> List(Engine.Write(_))
followed_all = |todos, links| links.fold(
	{ now: todos, writes: [] },
	|{ now, writes }, target| {
		after = match target {
			Pressed({ tag, button }) => match Reminders.task(tag).map_ok(|id| (id, now.get(id))) {
				Ok((id, Ok(task))) => now.apply([Put(id, after_press(task, button), Last)])
				_ => now
			}
			_ => now
		}
		{ now: after, writes: writes.concat(followed(now, target)) }
	},
).writes

## The hour begins when To-Do hears of the press, so ask what time it is.
postponed : OrderedTable(U64, Todos.Todo), U64, Try(Engine.Boot, Engine.EnvironmentError) -> List(Engine.Write(_))
postponed = |todos, id, answer| match (answer, todos.get(id)) {
	(Ok(boot), Ok(task)) if task.state == Open => {
		now_offset = boot.zone.offset_at(boot.now_ms) ?? 0
		{ day, time } = Todos.in_an_hour(boot.now_ms, |at| boot.zone.offset_at(at) ?? now_offset)
		[cells.reminders.update(|round| round.postpone(Reminders.name(id))), cells.not_postponed.set(0)]
			.concat(changed_by_press(todos, id, task, { ..task, due: Due(day), reminder: Reminder(time) }))
	}
	(Err(_), Ok(_)) => [cells.not_postponed.update(|count| count + 1)]
	_ => []
}

changed_by_press : OrderedTable(U64, Todos.Todo), U64, Todos.Todo, Todos.Todo -> List(Engine.Write(_))
changed_by_press = |todos, id, was, now| if (now == was) [check_reminders] else edited(todos, id, was, now).append(cells.unsaved.update(|unsaved| unsaved.pressed()))

# end::notification-buttons[]

# tag::press-news[]
## Why what the user did in a notification is not saved. `presses` tells a new press
## from an earlier one that had the same trouble.
Unheard : [Saved, NotSaved({ title : Str, why : Str, presses : U64 })]

unheard : () -> Signal(ctx, Unheard)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
unheard = || { unsaved: cells.unsaved.signal(), loading: cells.loading.signal(), links: cells.links.signal(), not_postponed: cells.not_postponed.signal() }.Signal.map(
	|{ unsaved, loading, links, not_postponed }| match (unsaved.trouble, loading) {
		(Trouble(why), _) if unsaved.failed_presses > 0 => NotSaved({ title: "To-Do can’t save your change", why, presses: unsaved.failed_presses })
		(_, Failed(why)) if presses_in(links) > 0 => NotSaved({ title: "To-Do can’t read your tasks", why, presses: presses_in(links) })
		_ if not_postponed > 0 => NotSaved({ title: "To-Do can’t move your reminder", why: "Open To-Do and set the time there.", presses: not_postponed })
		_ => Saved
	},
)

presses_in : List(Target) -> U64
presses_in = |links| links.count_if(
	|target| match target {
		Pressed(_) => Bool.True
		_ => Bool.False
	},
)

## Whoever pressed a button is in another app and doesn't see the window, so a
## notification says it to them. The window says it too, with *Try Again*. A click on the
## notification brings it in front. Once all is saved, the next round takes it back.
press_news : () -> Elem(Engine.StoreRoot(_))
press_news = || Engine.watch(
	unheard(),
	|news| match news {
		NotSaved({ title, why, .. }) => [Notifications.post({ tag: Reminders.unsaved_name, title: title, body: why })]
		Saved => []
	},
	Engine.ignore({}),
)

# end::press-news[]

explain : Worker.Error(Str) -> Str
explain = |problem| match problem {
	Failed(why) => why
	_ => "The tasks can't be read or written."
}

## `next_morning` is the day of a new reminder: today until nine, and then tomorrow.
## `region` says how the user writes dates and times.
CalendarClock : { today : GregorianDate, next_morning : GregorianDate, region : Format.Region, next : [Wait(U32), Sample] }

calendar_reading : Engine.Boot -> CalendarClock
calendar_reading = |boot| {
	offset = boot.zone.offset_at(boot.now_ms) ?? 0
	{
		today: Todos.calendar_today(boot.now_ms, offset),
		next_morning: Todos.next_morning(boot.now_ms, offset),
		region: boot.region,
		next: Wait(Todos.calendar_delay(boot.now_ms, |at| boot.zone.offset_at(at) ?? offset)),
	}
}

CalendarAnswer : [Wake, Sampled(CalendarClock)]

## Keep the boot date live with one timer at a time. Each wake samples
## the wall clock and zone again, including after sleep or an offset change.
calendar_refresh : () -> Elem(Engine.StoreRoot(_))
calendar_refresh = || Engine.watch_latest(
	cells.calendar_clock.signal(),
	# Only one timer is on its way, also when the user came back before it was over.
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
	[cells.calendar_clock.set(next), check_reminders]
}

# TODO(omitted-signals)
view : () -> Elem(Engine.StoreRoot(_))
view = || {
	open = cells.open.signal()
	Ui.window(
		# tag::todo-window[]
		{
			# Keep the app name in the title. A document app can use Title(name).
			title: Engine.const(AppTitle),
			# The number is status for the list, so it belongs in the subtitle.
			# Nobody knows it before the tasks have been read.
			subtitle: { open, loading: cells.loading.signal() }.Signal.map(|at| if (at.loading != Here) "" else if (at.open == 1) "1 item left" else "${at.open.to_str()} items left"),
			startup: { size: Size({ width: 520, height: 640 }) },
			# The name keys the saved position and size. Give each open window its own name.
			frame: Remember("main"),
			# Keep the Add field and the filters visible while resizing.
			min_size: Engine.const(Constrained({ width: Points(480), height: Points(500) })),
			appearance: Engine.const(Look.window),
			edited: at_risk().map(|why| why != ""),
			# The user can have been in System Settings, or in another time zone or region.
			on_activate: Handle(Engine.handle(|_| [cells.calendar_clock.update(|clock| { ..clock, next: Sample })])),
			close: Handle(Engine.handle_by(at_risk(), |why, _| if (why == "") leave(App.quit()) else [cells.leaving.set(Presented)])),
		},
		# end::todo-window[]
		Ui.vstack(
			Look.page,
			[
				Ui.box(Look.heading, Ui.text("To-Do", Look.title)),
				loader(),
				link_opener(),
				saver(),
				reminder_keeper(),
				press_news(),
				Engine.guard_leave(at_risk().map(|why| why != "")),
				unsaved_alert(),
				calendar_refresh(),
				# tag::dock-badge[]
				# Clear the badge when all tasks are complete.
				Ui.dock_tile({ badge: open.map(Todos.remaining_badge) }),
				# end::dock-badge[]
				checklist(),
			],
		),
	)
}

# tag::leave-with-changes[]
## Why a quit would lose something, or "". What a job is saving is safe, because a
## quit waits for it. This is for what a full disk refused, or was never sent.
at_risk : () -> Signal(ctx, Str)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
at_risk = || {
	unsaved: cells.unsaved.signal(),
	early: cells.early.signal(),
	loading: cells.loading.signal(),
	links: cells.links.signal(),
	notes: cells.notes.signal(),
	todos: cells.todos.rows.signal(),
}.Signal.map(
	|at| match (at.unsaved.trouble, at.loading) {
		(Trouble(why), _) => why
		(_, Failed(why)) if !at.early.is_empty() or presses_in(at.links) > 0 => why
		_ => if (at.notes.to_list().any(|(id, typed)| at.todos.get(id).map_ok(|task| task.notes != typed) == Ok(Bool.True))) "The notes of a task are not saved." else ""
	},
)

unsaved_alert : () -> Elem(Engine.StoreRoot(_))
unsaved_alert = || Ui.alert(
	"Do you want to quit To-Do?",
	{
		presentation: cells.leaving.signal(),
		detail: at_risk().map(quit_detail),
		style: Warning,
		buttons: [
			{ title: "Don’t Quit", role: Cancel, on_press: Engine.handle(|_| leave(App.cancel_quit())) },
			{ title: "Quit Anyway", role: Destructive, on_press: Engine.handle(|_| leave(App.continue_quit())) },
		],
	},
)

## A save can still end well while the alert is open.
quit_detail : Str -> Str
quit_detail = |why| if (why == "") "Your changes are saved now." else "Some of your changes are not saved. ${why} If you quit now, they are lost."

leave : Engine.Command -> List(Engine.Write(_))
leave = |command| [cells.leaving.set(Dismissed), cells.commands.post(command)]

# end::leave-with-changes[]

## The tasks are being read, or can't be. This has the place of the list, so that
## nothing moves when they come.
not_here : Signal(ctx, Loading) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
not_here = |loading| Ui.vstack(
	{ spacing: 0, align: Fill, width: Fill, height: FillAtLeast(220) },
	[
		problem_bar(
			loading.map(
				|at| match at {
					Failed(why) => Trouble(why)
					_ => NoTrouble
				},
			),
			Engine.handle(|_| [cells.loading.set(Reading)]),
		),
		Ui.spacer(),
	],
)

## Say what went wrong, with a button to try again.
problem_bar : Signal(ctx, [NoTrouble, Trouble(Str)]), HandlerOf(ctx, Engine.Click) -> Elem(ctx)
problem_bar = |trouble, again| Engine.when(
	trouble.map(|at| at != NoTrouble),
	|| Ui.hstack(
		{ padding: Look.notice },
		[
			Ui.text(
				trouble.map(
					|at| match at {
						Trouble(why) => why
						NoTrouble => ""
					},
				),
				Look.trouble,
			),
			Ui.spacer(),
			Ui.button("Try Again", { on_press: again }),
		],
	),
	|| Ui.empty(),
)

## The form edits the draft. The footer counts and clears tasks across
## the whole list, including any the current filter hides.
checklist : () -> Elem(Engine.StoreRoot(_))
checklist = || {
	draft = adding()
	Ui.vstack(
		{ spacing: 0, align: Fill, height: Fill },
		[
			# tag::add-form[]
			Ui.form(
				{ on_submit: Engine.handle_by(draft, |at, _| added(at)), align: Fill },
				[
					Ui.box(
						Look.first_line,
						Ui.hstack(
							{ spacing: 8 },
							[
								Ui.text_field(cells.draft.signal(), { label: "New to-do", focus_name: Named("draft"), placeholder: "What needs doing?", on_input: Engine.handle(|typed| [cells.draft.set(typed)]), border: Look.field, tint: Look.stamp, size: Large, width: Fill }),
								Ui.submit_button("Add", { icon: Symbol("plus"), tint: Look.stamp }),
							],
						),
					),
				],
			),
			# end::add-form[]
			task_list(),
			problem_bar(cells.unsaved.signal().map(|unsaved| unsaved.trouble), Engine.handle(|_| [cells.unsaved.update(|unsaved| unsaved.next())])),
			# The only selected task that the filter shows can move or be deleted.
			Engine.selected_in_ordered(cells.todos, { query: cells.filter.signal(), keep }, |{ only, .. }| footer(only)),
			reminder_news(),
			history_command(Undo),
			history_command(Redo),
		],
	)
}

## The number of tasks, a button that acts on them, and the commands for the selected
## one.
footer : Signal(ctx, [One(U64), NotOne]) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
footer = |only| {
	counts = both_counts()
	Ui.box(
		Look.footer,
		Ui.hstack(
			{},
			[
				Ui.text({ counts, loading: cells.loading.signal() }.Signal.map(|at| if (at.loading == Here) "${at.counts.open.to_str()} of ${at.counts.total.to_str()} left" else ""), Look.quiet),
				# VoiceOver reads this when it changes, so it stays on the page.
				Ui.status_text(cells.message.signal(), { text: Look.trouble }),
				Ui.spacer(),
				Ui.button(
					"Clear Completed",
					{
						enabled: counts.map(|{ open, total }| open < total),
						bezel: Borderless,
						tint: Look.pen,
						on_press: Engine.handle_by(cells.todos.rows.signal(), |todos, _| cleared(todos)),
					},
				),
				menus(only),
				copy_command(Cut, only),
				copy_command(Copy, only),
				paste_command(only),
				delete_command(only),
			],
		),
	)
}

both_counts : () -> Signal(ctx, { open : U64, total : U64 })
	where [ctx.store : () -> Engine.Reach(ctx, _)]
both_counts = || { open: cells.open.signal(), total: cells.todos.rows.signal().map(|todos| todos.len()) }.Signal.map(|counts| counts)

# tag::move-commands[]
## Move Up and Move Down act on the selected task. Each is dimmed when the task
## has nowhere to go.
menus : Signal(ctx, [One(U64), NotOne]) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
menus = |only| {
	move = |title, arrow, direction| {
		step = { only, todos: cells.todos.rows.signal(), filter: cells.filter.signal() }.Signal.map(
			|at| match at.only {
				One(id) => next_place(at.todos, at.filter, id, direction).map_ok(|place| { id, place })
				NotOne => Err(Nowhere)
			},
		)
		Ui.menu_action({
			title,
			key: Key(Ui.command_key(arrow).with_ctrl()),
			enabled: step.map(|found| found.is_ok()),
			on_run: Engine.handle_by(
				{ step, todos: cells.todos.rows.signal() }.Signal.map(|at| at),
				|at, _| match at.step {
					Ok({ id, place }) => moved(at.todos, id, place)
					Err(Nowhere) => []
				},
			),
		})
	}
	Ui.menu_bar(
		{
			file: [
				Ui.menu_action({
					title: "New To-Do",
					enabled: Engine.const(Bool.True),
					on_run: Engine.handle_by(adding(), |at, _| added(at)),
					key: Key(Ui.command_key("n")),
				}),
			],
		},
		[Ui.menu("Task", [move("Move Up", "ArrowUp", Up), move("Move Down", "ArrowDown", Down)])],
	)
}

## The place beside the next task that the filter shows. The hidden ones between
## keep their order.
next_place : OrderedTable(U64, Todos.Todo), Todos.Filter, U64, [Up, Down] -> Try(Todos.Place, [Nowhere])
next_place = |todos, filter, id, direction| {
	var $at = id
	while Bool.True {
		{ before, after } = todos.neighbours($at) ? |_| Nowhere
		$at = (if (direction == Up) before.map_err(|_| Nowhere) else after.map_err(|_| Nowhere))?
		if todos.get($at).map_ok(|task| Todos.matches(task, filter)) == Ok(Bool.True) {
			return Ok(if (direction == Up) Before($at) else After($at))
		}
	}
}

## Show the task at its new place.
moved : OrderedTable(U64, Todos.Todo), U64, Todos.Place -> List(Engine.Write(_))
moved = |todos, id, place| did(todos, "Move Task", [Move(id, place)]).append(cells.todos.selection.show(id))

# end::move-commands[]

# tag::edit-commands[]
## The Delete key and Edit > Delete remove the selected task.
delete_command : Signal(ctx, [One(U64), NotOne]) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
delete_command = |only| Ui.edit_command(
	Delete,
	{
		enabled: only.map(|found| found != NotOne),
		on_run: Engine.handle_by(
			{ only, todos: cells.todos.rows.signal() }.Signal.map(|at| at),
			|at, _| match at.only {
				One(id) => removed(at.todos, id)
				NotOne => []
			},
		),
	},
)

# tag::cut-task[]
## A task that Cut or Copy of the Edit menu puts on the clipboard. Each has its own, so
## that two quick cuts remove two tasks.
Copy : { title : Str, cut : [Keeps, Removes(U64)] }

copy_command : [Cut, Copy], Signal(ctx, [One(U64), NotOne]) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
copy_command = |way, only| Ui.edit_command(
	match way {
		Cut => Cut
		Copy => Copy
	},
	{
		enabled: only.map(|found| found != NotOne),
		on_run: Engine.handle_by(
			{ only, todos: cells.todos.rows.signal() }.Signal.map(|at| at),
			|at, _| match at.only {
				One(id) => match at.todos.get(id) {
					Ok({ title, .. }) => [cells.copies.post({ title, cut: if (way == Cut) Removes(id) else Keeps })]
					Err(_) => []
				}
				NotOne => []
			},
		),
	},
)

## A cut removes its task only when the clipboard has it.
copied : OrderedTable(U64, Todos.Todo), Copy, Try({}, Clipboard.CopyError) -> List(Engine.Write(_))
copied = |todos, { cut, .. }, answer| match (answer, cut) {
	(Ok({}), Removes(id)) if todos.contains(id) => did(todos, "Cut Task", [Remove(id)])
	(Ok({}), _) => [cells.message.set("")]
	(Err(Replaced), _) => [cells.message.set("Something else was copied before the task. Try again.")]
	(Err(TooLarge), _) => [cells.message.set("The task is too long for the clipboard.")]
	(Err(_), _) => [cells.message.set("The task could not be copied. Try again.")]
}

# end::cut-task[]

# tag::paste-task[]
## Paste adds a task for each line of the text. So a task that was cut comes back, with
## its title only: the notes and the date aren't in the text. Without a selected task the new ones go to the
## end. Before the tasks have been read, Paste is dimmed.
paste_command : Signal(ctx, [One(U64), NotOne]) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
paste_command = |only| Engine.when(
	cells.loading.signal().map(|loading| loading == Here),
	|| Ui.paste_text({
		on_text: Engine.handle_by(
			{ only, id: cells.next_number.signal(), todos: cells.todos.rows.signal() }.Signal.map(|at| at),
			|at, answer| match answer.map_ok(Todos.pasted_titles) {
				Ok(Ok([])) => [cells.message.set("The clipboard has only blank lines.")]
				Ok(Ok(titles)) => pasted(at, titles)
				Ok(Err(TooMany)) | Err(TooLarge) => [cells.message.set("That is too much to paste at once. Paste at most 1,000 lines and 64 KB.")]
				Err(Unavailable) => [cells.message.set("The copied text could not be read. Copy it again.")]
			},
		),
	}),
	|| Ui.empty(),
)

## All go before the task after the selected one, so they stand in the order of their
## lines, and are one step to undo. The last one is selected, so another paste goes behind it.
pasted : { only : [One(U64), NotOne], id : U64, todos : OrderedTable(U64, Todos.Todo) }, List(Str) -> List(Engine.Write(_))
pasted = |{ only, id, todos }, titles| {
	place = match only {
		One(chosen) => match todos.neighbours(chosen) {
			Ok({ after: Ok(next), .. }) => Before(next)
			_ => Last
		}
		NotOne => Last
	}
	count = titles.len()
	did(todos, if (count == 1) "Paste Task" else "Paste Tasks", titles.map_with_index(|title, at| Put(id + at, Todos.new_task(title), place))).concat([
		cells.next_number.update(|number| number + count),
		# The new tasks are open.
		cells.filter.update(|filter| if (filter == Done) All else filter),
		cells.todos.selection.select([id + count - 1]),
		cells.todos.selection.show(id + count - 1),
	])
}

# end::paste-task[]

## Undo and Redo of the Edit menu, with what they do in the title.
history_command : [Undo, Redo] -> Elem(Engine.StoreRoot(_))
history_command = |way| {
	what = cells.history.signal().map(|history| next_step(way, history).map_ok(|step| step.what))
	(command, word) = match way {
		Undo => (Undo, "Undo")
		Redo => (Redo, "Redo")
	}
	Ui.edit_command(
		command,
		{
			enabled: what.map(|found| found.is_ok()),
			title: Titled(what.map(|found| found.map_ok(|name| "${word} ${name}") ?? word)),
			on_run: Engine.handle_by({ history: cells.history.signal(), todos: cells.todos.rows.signal() }.Signal.map(|at| at), |{ history, todos }, _| gone_through(way, history, todos)),
		},
	)
}

next_step : [Undo, Redo], Todos.History -> Try(Todos.Step, [Nothing])
next_step = |way, { undo, redo, .. }| (if (way == Undo) undo else redo).last().map_err(|_| Nothing)

# end::edit-commands[]

# tag::undo[]
## Everything that the user does to the tasks goes through this, so that it can be
## taken back. `what` names it in the Edit menu.
did : OrderedTable(U64, Todos.Todo), Str, List(Todos.Change) -> List(Engine.Write(_))
did = |todos, what, changes| did_all(todos, what, changes, Changes(changes))

## The same for a change of every task, which has a save of its own.
did_all : OrderedTable(U64, Todos.Todo), Str, List(Todos.Change), Todos.Save -> List(Engine.Write(_))
did_all = |todos, what, changes, saved| if (changes.is_empty()) [] else {
	step = { what, back: taking_back(todos, changes), again: changes }
	made(todos, changes, saved).concat([cells.history.update(|history| history.add(step)), cells.message.update(|_| "")])
}

## Change the table, correct the number of open tasks and save the changes.
made : OrderedTable(U64, Todos.Todo), List(Todos.Change), Todos.Save -> List(Engine.Write(_))
made = |todos, changes, saved| {
	{ more, fewer } = changes.fold(
		{ more: 0, fewer: 0 },
		|sum, change| {
			held = |id| todos.get(id).map_ok(Todos.open_count) ?? 0
			match change {
				Put(id, task, _) => { more: sum.more + Todos.open_count(task), fewer: sum.fewer + held(id) }
				Remove(id) => { ..sum, fewer: sum.fewer + held(id) }
				Move(_, _) => sum
			}
		},
	)
	[cells.todos.rows.update(|held| held.apply(changes)), cells.open.update(|open| open + more - fewer), save(saved)]
}

## The changes that take a step back, from the table before it. Tasks that were removed
## come back in the order of the list, whatever the order of `changes`, and each goes
## before the next one that stayed. So no task needs one that isn't there.
taking_back : OrderedTable(U64, Todos.Todo), List(Todos.Change) -> List(Todos.Change)
taking_back = |todos, changes| {
	after = |id| match todos.neighbours(id) {
		Ok({ after: Ok(next), .. }) => Before(next)
		_ => Last
	}
	var $back = []
	var $gone = []
	for change in changes {
		match change {
			Move(id, _) => {
				$back = $back.append(Move(id, after(id)))
			}
			# A task that is there stays where it is, and a new one leaves again.
			Put(id, _, _) => {
				$back = $back.append(todos.get(id).map_ok(|was| Put(id, was, Last)) ?? Remove(id))
			}
			Remove(id) => match (todos.index_of(id), todos.get(id)) {
				(Ok(at), Ok(was)) => {
					$gone = $gone.append({ at, id, was })
				}
				_ => {}
			}
		}
	}
	var $restored = []
	var $next = Last
	var $below = Last
	for { id, was, .. } in $gone.sort_with(|one, other| if (one.at > other.at) Before else if (one.at < other.at) After else Same) {
		here = after(id)
		$next = if (here == $below) $next else here
		$below = Before(id)
		$restored = $restored.append(Put(id, was, $next))
	}
	$restored.rev().concat($back.rev())
}

## Make the changes of a step, and show the task that came back or changed. They are
## saved like any others, after those that wait for "Try Again".
gone_through : [Undo, Redo], Todos.History, OrderedTable(U64, Todos.Todo) -> List(Engine.Write(_))
gone_through = |way, history, todos| match next_step(way, history) {
	Err(Nothing) => []
	Ok({ back, again, .. }) => {
		changes = if (way == Undo) back else again
		shown = match changes {
			[Put(id, _, _)] | [Move(id, _)] => [cells.todos.selection.select([id]), cells.todos.selection.show(id)]
			_ => []
		}
		made(todos, changes, Changes(changes))
			.concat(shown)
			.append(cells.history.update(|held| if (way == Undo) held.undone() else held.redone()))
	}
}

# end::undo[]

# tag::save-todos[]
## Every change to the tasks goes with a write of this, which keeps it for the
## next save.
save : Todos.Save -> Engine.Write(_)
save = |change| cells.unsaved.update(|unsaved| unsaved.add(change))

## Run one save at a time. The answer sends what came meanwhile.
saver : () -> Elem(Engine.StoreRoot(_))
saver = || Engine.watch(
	cells.unsaved.signal().map(|{ job, sent, .. }| { job, sent }),
	|{ sent, .. }| if (sent.is_empty()) [] else [Shelf.save.ask(sent)],
	Engine.react(
		|_, answer| match answer {
			Ok({}) => [cells.unsaved.update(|unsaved| unsaved.saved()), check_reminders]
			Err(problem) => [cells.unsaved.update(|unsaved| unsaved.failed(explain(problem)))]
		},
	),
)

# end::save-todos[]

# tag::keep-reminders[]
## Bring the notifications in step with the saved tasks. This goes with everything that
## can make them differ: the tasks were read or saved, a day began, the user came back
## to the app, or they answered about the permission.
check_reminders : Engine.Write(_)
check_reminders = cells.reminders.update(|round| round.start())

ReminderAnswer : [Woke, Permitted(Reminders.Permission), Looked(Reminders.Held), Planned(Reminders.Plan), Told(List(Notifications.Missing)), Kept, Refused(Reminders.Permission), Stopped]

## Do the next step of a round. No save waits for this, and a quit waits for the round
## of a save that has ended. Only `Wake` can give way to another step before its answer.
## `watch_latest` then stops its timer, where `watch` would leave one more for each save.
reminder_keeper : () -> Elem(Engine.StoreRoot(_))
reminder_keeper = || Engine.watch_latest(
	cells.reminders.signal().map(|{ round, step, .. }| { round, step }),
	|{ step, .. }| match step {
		Rest => []
		# The first reminder that waits has passed, so there is room for another.
		Wake(ms) => [Engine.timer(ms).map(|_| Ok(Woke))]
		AskPermission => [Notifications.permission().map(|answer| Ok(permitted(answer)))]
		Look => [Notifications.posted().map(|answer| Ok(answer.map_ok(|held| Looked(held)) ?? Stopped))]
		Compare(held) => [Shelf.plan.ask(held).map(|answer| Ok(answer.map_ok(|plan| Planned(plan)) ?? Stopped))]
		Tell({ changes, .. }) => [tell(changes, |at| At(at))]
		TellNow({ late, .. }) => [tell(late, |_| Now)]
		Keep(told) => [Shelf.keep.ask(told).map(|_| Ok(Kept))]
	},
	Engine.react_by(
		unheard(),
		|news, _, answer| [
			cells.reminders.update(
				|round| match answer {
					Ok(Woke) => round.start()
					Ok(Permitted(permission)) => round.permitted(permission)
					Ok(Looked(held)) => round.looked(if (news == Saved) held else Reminders.without_unsaved(held))
					Ok(Planned(plan)) => round.planned(plan)
					Ok(Told(missing)) => round.answered(missing)
					Ok(Kept) => round.kept()
					Ok(Refused(permission)) => round.refused(permission)
					Ok(Stopped) => round.stopped()
				},
			),
		],
	),
)

## A program without a bundle has no notifications, and the user can't change that.
permitted : Try(Notifications.Permission, Notifications.Error) -> ReminderAnswer
permitted = |answer| match answer {
	Ok(NotAsked) => Permitted(NotAsked)
	Ok(Allowed) => Permitted(Allowed)
	Ok(Denied) => Permitted(Denied)
	Err(NoBundle) => Permitted(Unknown)
	Err(_) => Stopped
}

## A notification shows on a locked screen too, so it has the title and not the notes.
tell : List(Reminders.Change), (Reminders.Moment -> [Now, At(Notifications.Moment)]) -> Engine.Ask(ReminderAnswer, [])
tell = |changes, when| Notifications.change(
	changes.map(
		|change| match change {
			Withdraw(tag) => Remove(tag)
			Remind({ tag, title, at, .. }) => Put({ tag: tag, title: title, when: when(at), buttons: reminder_buttons })
			Missed(missed) => {
				{ title, body } = Reminders.missed_text(missed)
				Put({ tag: Reminders.missed_name, title: title, body: body })
			}
		},
	),
).map(
	|answer| match answer {
		Ok(missing) => Ok(Told(missing))
		Err(NotAsked) => Ok(Refused(NotAsked))
		Err(Denied) => Ok(Refused(Denied))
		Err(_) => Ok(Stopped)
	},
)

## Say in the window when no reminder will come, also to somebody who never opens the
## details of a task, and up to which day they are set if macOS can't hold them all.
reminder_news : () -> Elem(Engine.StoreRoot(_))
reminder_news = || {
	news = cells.reminders.signal().map(Reminders.news)
	Engine.when(
		news.map(|what| what != Nothing),
		|| Ui.hstack(
			{ spacing: 8, padding: Look.notice },
			[
				Ui.text(
					news.map2(
						cells.calendar_clock.signal().map(|clock| clock.region),
						|what, region| match what {
							NoneYet => "To-Do can remind you once you allow notifications."
							AllOff => "Notifications are off for To-Do, so no reminder will come. Turn them on in System Settings."
							SomeWrong => "Some reminders could not be changed. To-Do tries again after the next change."
							SetUntil(day) => "Reminders are set until ${Format.date(day, region)}. Open To-Do before then for the later ones."
							Nothing => ""
						},
					),
					{ ..Look.quiet, overflow: Wrap },
				),
				allow_button(news.map(|what| what == NoneYet)),
			],
		),
		|| Ui.empty(),
	)
}

allow_button : Signal(r, Bool) -> Elem(r)
	where [r.store : () -> Engine.Reach(r, _)]
allow_button = |is_needed| Engine.when(
	is_needed,
	|| Ui.button("Allow Notifications…", { on_press: Engine.handle(|_| [cells.permission_asks.post({})]) }),
	|| Ui.empty(),
)

# end::keep-reminders[]

## The tasks that the filter lets through.
keep : Todos.Filter -> (U64, Todos.Todo -> Bool)
keep = |filter| |_, task| Todos.matches(task, filter)

task_list : () -> Elem(Engine.StoreRoot(_))
task_list = || {
	filter = cells.filter.signal()
	counts = both_counts()
	Ui.vstack(
		{ spacing: 0, align: Fill, height: Fill },
		[
			Ui.box(
				Look.above_list,
				Ui.vstack(
					{ spacing: 12, align: Fill, width: Fill },
					[
						# tag::filter-control[]
						Ui.segmented(
							filter.map(Todos.filter_name),
							{
								label: "To-do filter",
								choices: Engine.const([{ key: "all", label: "All" }, { key: "active", label: "Active" }, { key: "done", label: "Done" }]),
								on_change: Engine.handle(|key| [cells.filter.update(|held| Todos.filter_from_name(key) ?? held)]),
								tint: Look.stamp,
								width: Fill,
							},
						),
						# end::filter-control[]
						# tag::aggregate-checkbox[]
						Ui.aggregate_checkbox(
							"Mark all as done",
							{
								state: counts.map(Todos.all_done),
								enabled: counts.map(|{ total, .. }| total > 0),
								on_change: Engine.handle_by(cells.todos.rows.signal(), all_marked),
								tint: Look.stamp,
							},
						),
						# end::aggregate-checkbox[]
					],
				),
			),
			Engine.when(
				{ filter, counts }.Signal.map(|at| Todos.has_any(at.filter, at.counts)),
				# tag::ordered-list[]
				|| Ui.ordered_list(
					{ label: "To-dos", style: Plain, opening_height: 220, height: Fill, width: Fill, border: NoBorder, background: Look.card, tint: Look.stamp, grid: Look.lines, filter: filter.map(Todos.filter_name) },
					# A task that the user drags is one step to undo, as with the menu.
					SelectOne({
						table: cells.todos,
						on_move: Handled(Engine.handle_by(cells.todos.rows.signal(), |todos, { keys, place }| did(todos, "Move Task", keys.map(|key| Move(key, place))))),
					}),
					{ query: cells.filter.signal(), keep },
					|key, todo| row(key, todo.signal()),
				),
				# end::ordered-list[]
				|| Engine.when(cells.loading.signal().map(|at| at == Here), || empty(filter), || not_here(cells.loading.signal())),
			),
		],
	)
}

## Give each empty filter its own message, over the whole place of the list so
## that adding a task doesn't shift the footer.
empty : Signal(ctx, Todos.Filter) -> Elem(ctx)
empty = |filter|
	Ui.vstack(
		{ spacing: 8, align: Center, width: Fill, height: FillAtLeast(220), padding: All(24) },
		[
			Ui.spacer(),
			Ui.image("checkmark.circle", Look.empty_symbol),
			Ui.text(
				filter.map(
					|chosen| match chosen {
						All => "Nothing to do"
						Open => "Nothing left to do"
						Done => "Nothing done yet"
					},
				),
				Look.empty_title,
			),
			Ui.text(
				filter.map(
					|chosen| match chosen {
						All => "Add a task above to start your list."
						Open => "Add a task or switch to All to see completed tasks."
						Done => "Check off a task and it will appear here."
					},
				),
				Look.quiet,
			),
			Ui.spacer(),
		],
	)

## The list builds the rows near those in sight, and keeps a row's views while
## the task changes or moves.
row : Signal(r, U64), Signal(r, Todos.Todo) -> Ui.TableRow(r)
	where [r.store : () -> Engine.Reach(r, _)]
row = |key, held| {
	title = held.map(|task| task.title)
	remove_title = title.map(|name| "Remove ${name}")
	done = held.map(|task| Todos.matches(task, Done))
	due_status = { task: held, clock: cells.calendar_clock.signal().map(|clock| { today: clock.today, region: clock.region }) }.Signal

	Ui.table_row(
		{ spacing: 10, padding: Look.row },
		[
			Ui.checkbox(
				title,
				{
					checked: done,
					on_change: edit(key, held, |was, checked| { ..was, state: if (checked) Done else Open }),
					# The name still identifies this checkbox to VoiceOver.
					title_display: Hidden,
					tint: Look.stamp,
				},
			),
			# The editor keeps its draft until commit. Only this row's title
			# can change, and a blank commit restores the previous title.
			# tag::rename-task[]
			Ui.editable_text(
				title,
				{
					on_commit: edit(key, held, Todos.retitle),
					color: done.map(|is_done| Look.task(if (is_done) Done else Open)),
					# The title is edited where it stands, without a box around it.
					background: Clear,
					tint: Look.stamp,
					squeeze: Yield,
				},
			),
			# end::rename-task[]
			Engine.when(
				held.map(|task| task.due != NoDueDate),
				|| Ui.text_s(
					due_status.map(|{ task, clock }| due_text(task, clock)),
					due_status.map(|{ task, clock }| Look.due(if (Todos.overdue(task, clock.today)) Late else InTime)),
				),
				|| Ui.empty(),
			),
			Ui.tooltip(
				remove_title,
				Ui.button(
					remove_title,
					{
						on_press: Engine.handle_by({ key, todos: cells.todos.rows.signal() }.Signal.map(|at| at), |at, _| removed(at.todos, at.key)),
						icon: Symbol("trash"),
						title_display: Hidden,
						bezel: Borderless,
						size: Small,
					},
				),
			),
			details(key, held),
		],
	)
}

# tag::due-text[]
## The due date and the time of the reminder, as the user's region writes them. Overdue
## tasks have a text cue as well as a color cue.
due_text : Todos.Todo, { today : GregorianDate, region : Format.Region } -> Str
due_text = |task, { today, region }| match task.due {
	NoDueDate => ""
	Due(day) => {
		date = Format.date(day, region)
		moment = match task.reminder {
			Reminder(time) => "${date}, ${Format.time(time, region)}"
			NoReminder => date
		}
		if (Todos.overdue(task, today)) "Overdue · ${moment}" else "Due ${moment}"
	}
}

expect {
	today = GregorianDate.parse("2028-02-29") ?? crash "Invalid test date"
	noon = ClockTime.parse("12:00:00") ?? crash "Invalid test time"
	text = |due, reminder| due_text({ title: "Pack tea", state: Open, notes: "", due, reminder }, { today, region: Format.en_us })
	yesterday = today.add_days(-1) ?? crash "Invalid test date"
	[text(NoDueDate, NoReminder), text(Due(today), NoReminder), text(Due(yesterday), Reminder(noon))]
		== ["", "Due Feb 29, 2028", "Overdue · Feb 28, 2028, 12:00 PM"]
}
# end::due-text[]

# tag::task-popover[]
## `cells.notes` holds the notes being edited in each open popover. A row that
## scrolls out of sight or is hidden by the filter is dropped with all its views, so
## text that isn't saved yet has to be on the page.
details : Signal(r, U64), Signal(r, Todos.Todo) -> Elem(r)
	where [r.store : () -> Engine.Reach(r, _)]
details = |key, task| {
	saved = task.map(|item| item.notes)
	typed = { key, notes: cells.notes.signal() }.Signal.map(|at| at.notes.get(at.key).map_err(|_| Closed))
	text = typed.map(|notes| notes ?? "")
	changed = { text, saved }.Signal.map(|at| at.text != at.saved)
	open = |at, _| [cells.notes.update(|all| if (all.contains(at.key)) all else all.insert(at.key, at.saved))]
	write = |id, notes| [cells.notes.update(|all| all.insert(id, notes))]
	close = |id| cells.notes.update(|all| all.remove(id))
	Ui.popover(
		{
			presentation: typed.map(|notes| if (notes.is_ok()) Presented else Dismissed),
			label: "Details",
			edge: Leading,
			on_dismiss: Engine.handle_by({ key, changed }.Signal.map(|at| at), |at, _| if (at.changed) [] else [close(at.key)]),
			content: || Ui.vstack(
				{ spacing: 8, padding: All(16), width: Fixed(300) },
				[
					Ui.text(task.map(|item| item.title), Look.details_title),
					schedule(key, task),
					Ui.text_area(text, { label: "Task notes", on_input: Engine.handle_by(key, write), tint: Look.stamp }),
					Ui.hstack(
						{ spacing: 8 },
						[
							Ui.button("Discard", { on_press: Engine.handle_by(key, |id, _| [close(id)]) }),
							Ui.button(
								"Save Notes",
								{
									enabled: changed,
									on_press: edit(key, task, |item, notes| { ..item, notes }).from_payload_by(text, |notes, _| notes),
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
				on_press: Engine.handle_by({ key, saved }.Signal.map(|at| at), open),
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
	clock = cells.calendar_clock.signal()
	today = clock.map(|at| at.today)
	has_due = task.map(|item| item.due != NoDueDate)
	due = { due: task.map(|item| item.due), today }.Signal.map(
		|at| match at.due {
			NoDueDate => at.today
			Due(date) => date
		},
	)
	remind = task.map(|item| item.reminder != NoReminder)
	time = task.map(
		|item| match item.reminder {
			NoReminder => Todos.morning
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
					tint: Look.stamp,
					on_change: edit(key, task, dated).from_payload_by(today, |date, active| if (active) Due(date) else NoDueDate),
				},
			),
			Ui.date_picker(
				due,
				{
					label: "Due date",
					min: today.map(|date| Limit(date)),
					enabled: has_due,
					on_change: edit(key, task, |item, date| { ..item, due: Due(date) }),
				},
			),
			Ui.checkbox(
				"Remind me",
				{
					checked: remind,
					tint: Look.stamp,
					# Ask for the permission here, where the user sees what it is for. macOS
					# shows its dialog only the first time.
					on_change: edit_and(
						key,
						task,
						|item, day| match day {
							Morning(date) => { ..item, reminder: Reminder(Todos.morning), due: if (item.due == NoDueDate) Due(date) else item.due }
							Never => { ..item, reminder: NoReminder }
						},
						|day| if (day == Never) [] else [cells.permission_asks.post({})],
					).from_payload_by(clock, |{ next_morning, .. }, active| if (active) Morning(next_morning) else Never),
				},
			),
			Ui.time_picker(
				time,
				{
					label: "Remind at",
					enabled: remind,
					on_change: edit(key, task, |item, value| { ..item, reminder: Reminder(value) }),
				},
			),
			reminder_note(task),
		],
	)
}

## A reminder needs its day.
dated : Todos.Todo, Todos.DueDate -> Todos.Todo
dated = |item, due| { ..item, due, reminder: if (due == NoDueDate) NoReminder else item.reminder }

# end::todo-pickers[]

# tag::reminder-note[]
## Say here why no reminder will come. The user turned it on here.
reminder_note : Signal(r, Todos.Todo) -> Elem(r)
	where [r.store : () -> Engine.Reach(r, _)]
reminder_note = |task| {
	note = { task, round: cells.reminders.signal() }.Signal.map(|at| Reminders.note(at.task, at.round))
	text = note.map(
		|why| match why {
			Quiet => ""
			NeedsDate => "A reminder needs a due date."
			NotAllowed => "Notifications are not allowed yet."
			Off => "Notifications are off for To-Do. Turn them on in System Settings."
			Passed => "The time of this reminder has passed."
		},
	)
	Ui.vstack(
		{ spacing: 6 },
		[
			# VoiceOver reads this when it changes, so it stays on the page.
			Ui.status_text(text, { text: { style: Subheadline, color: SecondaryLabel, overflow: Wrap } }),
			allow_button(note.map(|why| why == NotAllowed)),
		],
	)
}

# end::reminder-note[]

# tag::edit-task[]
## A handler that changes one task. The key and the task are read when the
## event comes.
edit : Signal(r, U64), Signal(r, Todos.Todo), (Todos.Todo, payload -> Todos.Todo) -> HandlerOf(r, payload)
	where [r.store : () -> Engine.Reach(r, _)]
edit = |key, task, change| edit_and(key, task, change, |_| [])

## The same with more to do for what the user said.
edit_and : Signal(r, U64), Signal(r, Todos.Todo), (Todos.Todo, payload -> Todos.Todo), (payload -> List(Engine.Write(_))) -> HandlerOf(r, payload)
	where [r.store : () -> Engine.Reach(r, _)]
edit_and = |key, task, change, more| Engine.handle_by({ key, task, todos: cells.todos.rows.signal() }.Signal.map(|at| at), |{ key: id, task: was, todos }, said| edited(todos, id, was, change(was, said)).concat(more(said)))

edited : OrderedTable(U64, Todos.Todo), U64, Todos.Todo, Todos.Todo -> List(Engine.Write(_))
edited = |todos, id, was, now| if (now == was) [] else did(todos, Todos.edit_name(was, now), [Put(id, now, Last)])

# end::edit-task[]

# tag::remove-task[]
removed : OrderedTable(U64, Todos.Todo), U64 -> List(Engine.Write(_))
removed = |todos, id| did(todos, "Remove Task", [Remove(id)])

# end::remove-task[]

## What a new task needs.
Adding : { title : Str, id : U64, loading : Loading, todos : OrderedTable(U64, Todos.Todo) }

## Read the draft and the task's number only at submission time.
adding : () -> Signal(ctx, Adding)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
adding = || { title: cells.draft.signal(), id: cells.next_number.signal(), loading: cells.loading.signal(), todos: cells.todos.rows.signal() }.Signal.map(|draft| draft)

# tag::add-task[]
## A blank title leaves the draft and store alone. A valid one adds its task and
## empties the draft in the same turn, ready for the next one. Before the tasks have
## been read there is no number to give, so the title waits for them. If they can't be
## read, it stays in the field.
added : Adding -> List(Engine.Write(_))
added = |{ title, id, loading, todos }| {
	ready = [cells.draft.set(""), cells.commands.post(Focus("draft"))]
	match loading {
		_ if title.trim().is_empty() => []
		Here => ready.concat(inserted(todos, id, title))
		Reading => ready.append(cells.early.update(|titles| titles.append(title)))
		Failed(_) => []
	}
}

## A new task goes to the end, where the list shows it.
inserted : OrderedTable(U64, Todos.Todo), U64, Str -> List(Engine.Write(_))
inserted = |todos, id, title| {
	task = Todos.new_task(title)
	did(todos, "Add Task", [Put(id, task, Last)]).concat([
		cells.todos.selection.show(id),
		cells.next_number.update(|number| number + 1),
	])
}

# end::add-task[]

# tag::mark-all[]
## This looks at every task, and changes those that differ.
all_marked : OrderedTable(U64, Todos.Todo), Bool -> List(Engine.Write(_))
all_marked = |todos, done| {
	state = if (done) Done else Open
	changes = todos.fold([], |out, id, task| if (task.state == state) out else out.append(Put(id, { ..task, state }, Last)))
	did_all(todos, if (done) "Mark All as Done" else "Mark All as Not Done", changes, MarkAll(state))
}

# end::mark-all[]

# tag::clear-completed[]
## Remove only the completed tasks. The open ones stay as they are, with their
## rows and what a row remembers.
cleared : OrderedTable(U64, Todos.Todo) -> List(Engine.Write(_))
cleared = |todos| {
	changes = todos.fold([], |out, id, task| if (Todos.matches(task, Done)) out.append(Remove(id)) else out)
	did_all(todos, "Clear Completed", changes, ClearDone)
}

# end::clear-completed[]

## Everything here needs the database.
expect Grants.check(grants) == Ok({})

## Three tasks, of which the second is done.
some_todos : OrderedTable(U64, Todos.Todo)
some_todos = {
	task = |title| Todos.new_task(title)
	OrderedTable.from_list([{ key: 1, row: task("Milk") }, { key: 2, row: { ..task("Bread"), state: Done } }, { key: 3, row: task("Tea") }]) ?? OrderedTable.empty({})
}

## A task passes the hidden ones between it and the next that is shown.
expect next_place(some_todos, Open, 1, Down) == Ok(After(3))
	and next_place(some_todos, Open, 3, Up) == Ok(Before(1))
	and next_place(some_todos, All, 1, Down) == Ok(After(2))
	and next_place(some_todos, All, 1, Up) == Err(Nowhere)
	and next_place(some_todos, Open, 3, Down) == Err(Nowhere)
	and next_place(some_todos, All, 9, Up) == Err(Nowhere)

## The number of open tasks follows each change.
expect {
	ready = store.with_initial(cells.todos.rows, some_todos).with_initial(cells.open, 2).with_initial(cells.next_number, 4)
	open = |writes| ready.after(writes).read(cells.open)
	milk = some_todos.get(1)?
	bread = some_todos.get(2)?
	open(added({ title: "Jam", id: 4, loading: Here, todos: some_todos })) == 3
		and open(edited(some_todos, 1, milk, { ..milk, state: Done })) == 1
		and open(edited(some_todos, 2, bread, { ..bread, state: Open })) == 3
		and open(edited(some_todos, 2, bread, { ..bread, notes: "Rye" })) == 2
		and open(removed(some_todos, 1)) == 1
		and open(removed(some_todos, 2)) == 2
		and open(all_marked(some_todos, Bool.True)) == 0
		and open(all_marked(some_todos, Bool.False)) == 3
}

## A blank draft writes nothing, and neither does an edit that changes nothing.
expect {
	milk = some_todos.get(1)?
	added({ title: " \t", id: 5, loading: Here, todos: some_todos }).is_empty() and edited(some_todos, 1, milk, Todos.retitle(milk, " ")).is_empty()
}

## Clearing keeps the open tasks and their keys.
expect store.with_initial(cells.todos.rows, some_todos).with_initial(cells.open, 2).after(cleared(some_todos)).read(cells.todos.rows).to_list().map(|{ key, .. }| key) == [1, 3]

## Neighbours that were removed come back in their places, in the middle and at both
## ends of the list, in whatever order they are named.
expect {
	task = |title| Todos.new_task(title)
	six = OrderedTable.from_list([1, 2, 3, 4, 5, 6].map(|id| { key: id, row: task(id.to_str()) })) ?? OrderedTable.empty({})
	[[2, 3], [3, 2], [6, 5, 4], [1, 2], [2, 6, 1, 5, 3], [1, 2, 3, 4, 5, 6]].all(
		|ids| {
			removal = ids.map(|id| Remove(id))
			six.apply(removal).len() == 6 - ids.len() and six.apply(removal).apply(taking_back(six, removal)).to_list() == six.to_list()
		},
	)
}

## Tasks that moved together go back to where each was.
expect {
	six = OrderedTable.from_list([1, 2, 3, 4, 5, 6].map(|id| { key: id, row: Todos.new_task(id.to_str()) })) ?? OrderedTable.empty({})
	[{ ids: [2, 3], place: Before(6) }, { ids: [1, 3, 4], place: Last }, { ids: [2, 5, 6], place: Before(1) }, { ids: [4], place: Before(2) }].all(
		|{ ids, place }| {
			moves = ids.map(|id| Move(id, place))
			six.apply(moves).to_list() != six.to_list() and six.apply(moves).apply(taking_back(six, moves)).to_list() == six.to_list()
		},
	)
}

## After any changes, taking all of them back gives the first list, and making them
## again gives the last one.
expect {
	some_change = |todos, number, dice| {
		{ key: id, row: task } = todos.at((dice // 8) % todos.len().max(1)) ?? { key: 0, row: Todos.new_task("") }
		step = |direction| next_place(todos, All, id, direction).map_ok(|place| moved(todos, id, place)) ?? []
		match dice % 8 {
			0 | 1 => inserted(todos, number, "Task ${number.to_str()}")
			2 => removed(todos, id)
			3 => edited(todos, id, task, { ..task, state: if (task.state == Done) Open else Done })
			4 => step(Up)
			5 => step(Down)
			6 => if (dice % 3 == 0) cleared(todos) else []
			_ => if (dice % 5 == 0) all_marked(todos, dice % 2 == 0) else []
		}
	}
	ready = store.with_initial(cells.todos.rows, some_todos).with_initial(cells.open, 2).with_initial(cells.next_number, 4)
	var $at = ready
	var $dice = 7.U64
	for _ in (0.U64).until(120) {
		$dice = ($dice * 1_103_515_245 + 12_345) % 2_147_483_648
		$at = $at.after(some_change($at.read(cells.todos.rows), $at.read(cells.next_number), $dice // 256))
	}
	end = $at
	steps = end.read(cells.history).undo.len()
	for _ in (0.U64).until(steps) {
		$at = $at.after(gone_through(Undo, $at.read(cells.history), $at.read(cells.todos.rows)))
	}
	first = $at
	for _ in (0.U64).until(steps) {
		$at = $at.after(gone_through(Redo, $at.read(cells.history), $at.read(cells.todos.rows)))
	}
	steps > 60
		and first.read(cells.todos.rows).to_list() == some_todos.to_list()
		and first.read(cells.open) == 2
		and $at.read(cells.todos.rows).to_list() == end.read(cells.todos.rows).to_list()
		and $at.read(cells.open) == end.read(cells.open)
}

## A task that was added before the tasks had been read comes after them, with a
## number of its own.
expect {
	cells_of = |id, title| Todos.to_cells(id, Todos.new_task(title))
	answer = Ok(Sqlite.Rows.from_list([cells_of(7, "Milk"), cells_of(3, "Tea")]))
	after = store.after(loaded({ early: ["Jam", "Bread"], links: [] }, answer))
	after.read(cells.todos.rows).to_list().map(|{ key, .. }| key) == [7, 3, 8, 9] and after.read(cells.open) == 4 and after.read(cells.early) == []
}

## A task that can't be read stops the load, and nothing can be written over it.
expect {
	after = store.after(loaded({ early: [], links: [] }, Ok(Sqlite.Rows.from_list([[Int(1), Text("Milk"), Int(0), Text(""), Text("some day"), Text("")]]))))
	after.read(cells.loading) != Here and after.read(cells.todos.rows).len() == 0
}

## Without the time a press changes nothing, and the user hears of it.
expect {
	tasks = OrderedTable.from_list([{ key: 7, row: Todos.new_task("Milk") }]) ?? OrderedTable.empty({})
	after = store.after(postponed(tasks, 7, Err(TimedOut)))
	after.read(cells.not_postponed) == 1 and after.read(cells.unsaved) == Todos.Unsaved.none and after.read(cells.reminders).postponed == []
}

expect quit_detail("") == "Your changes are saved now."

# The logic can't import the platform.
expect Reminders.most == Notifications.most_waiting
