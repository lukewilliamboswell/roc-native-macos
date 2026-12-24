import time.ClockTime
import time.GregorianDate

## Task data, the decisions about it, and the statements that keep it in
## SQLite. This package can run anywhere Roc runs. See `src/main.roc` for the
## store and `src/Shelf.roc` for the jobs that run the statements.
Todos := [].{
	# tag::todo-type[]
	## A task is open when added and done when checked.
	TodoState : [Open, Done]

	## Add new task fields here, then update the row on the page, `schema`,
	## `put` and `from_cells`. A task's number is its key, on the page and in the
	## database.
	DueDate : [NoDueDate, Due(GregorianDate)]
	Reminder : [NoReminder, Reminder(ClockTime)]
	Todo : { title : Str, state : TodoState, notes : Str, due : DueDate, reminder : Reminder }
	# end::todo-type[]

	## The three ways to look at the same list of tasks.
	Filter : [All, Open, Done]

	# tag::filter-keys[]
	## These keys stay stable when a segment's label changes.
	filter_name : Filter -> Str
	filter_name = |filter|
		match filter {
			All => "all"
			Open => "active"
			Done => "done"
		}

	## The handler decodes the key once. The query uses the resulting tag.
	filter_from_name : Str -> Try(Filter, [NotAFilter])
	filter_from_name = |key|
		match key {
			"all" => Ok(All)
			"active" => Ok(Open)
			"done" => Ok(Done)
			_ => Err(NotAFilter)
		}
	# end::filter-keys[]

	## A new task. The title is kept as it was typed, with its line breaks.
	new_task : Str -> Todo
	new_task = |title| { title, state: Open, notes: "", due: NoDueDate, reminder: NoReminder }

	## Trim a committed title. A blank edit leaves the task as it was.
	retitle : Todo, Str -> Todo
	retitle = |task, typed| {
		title = typed.trim()
		if (title.is_empty()) task else { ..task, title }
	}

	## Whether the row belongs in the selected view.
	matches : Todo, Filter -> Bool
	matches = |task, filter|
		match filter {
			All => Bool.True
			Open => task.state == Open
			Done => task.state == Done
		}

	## How much a task adds to the number of open tasks.
	open_count : Todo -> U64
	open_count = |task| if (task.state == Open) 1 else 0

	## Whether the selected view shows any of the tasks.
	has_any : Filter, { open : U64, total : U64 } -> Bool
	has_any = |filter, { open, total }| match filter {
		All => total > 0
		Open => open > 0
		Done => open < total
	}

	## What the checkbox for the whole list shows, from the two counts.
	all_done : { open : U64, total : U64 } -> [Unchecked, Checked, Mixed]
	all_done = |{ open, total }| if (open == total) Unchecked else if (open == 0) Checked else Mixed

	## The Dock badge shows the open count. Zero clears the badge.
	remaining_badge : U64 -> [NoBadge, Badge(Str)]
	remaining_badge = |open| if (open == 0) NoBadge else Badge(open.to_str())

	## Show the due date even when the task is complete. Overdue tasks
	## have a text cue as well as a color cue.
	due_text : Todo, GregorianDate -> Str
	due_text = |todo, today| match todo.due {
		NoDueDate => ""
		Due(due) => {
			date = due.to_text()
			if Todos.overdue(todo, today) {
				"Overdue · ${date}"
			} else {
				"Due ${date}"
			}
		}
	}

	overdue : Todo, GregorianDate -> Bool
	overdue = |todo, today| match todo.due {
		Due(due) => todo.state == Open and due.is_lt(today)
		NoDueDate => Bool.False
	}

	## Convert the sampled wall time to a date in the sampled zone.
	calendar_today : I64, I32 -> GregorianDate
	calendar_today = |ms, offset_minutes| {
		day = ms // day_ms
		local = ms - day * day_ms + offset_ms(offset_minutes)
		day_number = day + whole_days(local)
		(GregorianDate.parse("1970-01-01") ?? crash "To-Do: invalid epoch").add_days(day_number) ?? crash "To-Do: wall clock is outside the calendar"
	}

	## Wake at local midnight or at an earlier offset transition. At a
	## transition the app takes a new sample and schedules using the new
	## offset, including when the clock skips or repeats midnight itself.
	calendar_delay : I64, (I64 -> I32) -> U32
	calendar_delay = |ms, offset_at| {
		offset = offset_at(ms)
		local = ms - (ms // day_ms) * day_ms + offset_ms(offset)
		midnight = day_ms - (local - whole_days(local) * day_ms)
		if offset_at(ms.plus_saturated(midnight)) == offset {
			return midnight.to_u32_wrap()
		}

		var $before = 0.I64
		var $after = midnight
		while $after - $before > 1 {
			probe = $before + ($after - $before) // 2
			if offset_at(ms.plus_saturated(probe)) == offset {
				$before = probe
			} else {
				$after = probe
			}
		}
		$after.to_u32_wrap()
	}

	# tag::todo-statements[]
	## A cell of a row, as `Sqlite.Cell` has it.
	Cell : [Null, Int(I64), Real(F64), Text(Str), Blob(List(U8))]

	Statement : { sql : Str, params : List(Cell) }

	## `place` puts the tasks in the user's order.
	schema : List(Str)
	schema = [
		"CREATE TABLE IF NOT EXISTS tasks (id INTEGER PRIMARY KEY, place INTEGER NOT NULL, title TEXT NOT NULL, done INTEGER NOT NULL, notes TEXT NOT NULL, due TEXT NOT NULL, reminder TEXT NOT NULL)",
		"CREATE INDEX IF NOT EXISTS tasks_by_place ON tasks (place)",
	]

	every_task : Str
	every_task = "SELECT id, title, done, notes, due, reminder FROM tasks ORDER BY place"

	## Keep a task. A new one goes to the end, and any other stays at its place.
	save_task : U64, Todo -> List(Statement)
	save_task = |id, { title, state, notes, due, reminder }| {
		due_day = match due {
			NoDueDate => ""
			Due(date) => date.to_text()
		}
		reminder_time = match reminder {
			NoReminder => ""
			Reminder(time) => time.to_text()
		}
		[
			{
				sql: "INSERT INTO tasks (id, place, title, done, notes, due, reminder) VALUES (?1, (SELECT coalesce(max(place), 0) + 1 FROM tasks), ?2, ?3, ?4, ?5, ?6) ON CONFLICT (id) DO UPDATE SET title = excluded.title, done = excluded.done, notes = excluded.notes, due = excluded.due, reminder = excluded.reminder",
				params: [id_cell(id), Text(title), done_cell(state), Text(notes), Text(due_day), Text(reminder_time)],
			},
		]
	}

	## Where a task goes: beside another one.
	Place : [Before(U64), After(U64)]

	## Make room beside the other task, and put this one there.
	save_move : U64, Place -> List(Statement)
	save_move = |id, place| match place {
		Before(other) => [
			{ sql: "UPDATE tasks SET place = place + 1 WHERE place >= (SELECT place FROM tasks WHERE id = ?1)", params: [id_cell(other)] },
			{ sql: "UPDATE tasks SET place = (SELECT place - 1 FROM tasks WHERE id = ?2) WHERE id = ?1", params: [id_cell(id), id_cell(other)] },
		]
		After(other) => [
			{ sql: "UPDATE tasks SET place = place + 1 WHERE place > (SELECT place FROM tasks WHERE id = ?1)", params: [id_cell(other)] },
			{ sql: "UPDATE tasks SET place = (SELECT place + 1 FROM tasks WHERE id = ?2) WHERE id = ?1", params: [id_cell(id), id_cell(other)] },
		]
	}

	save_removal : U64 -> List(Statement)
	save_removal = |id| [{ sql: "DELETE FROM tasks WHERE id = ?1", params: [id_cell(id)] }]

	save_marks : TodoState -> List(Statement)
	save_marks = |state| [{ sql: "UPDATE tasks SET done = ?1", params: [done_cell(state)] }]

	save_clearing : List(Statement)
	save_clearing = [{ sql: "DELETE FROM tasks WHERE done = 1", params: [] }]

	## Read a row of `every_task`.
	from_cells : List(Cell) -> Try({ key : U64, row : Todo }, [NotATask])
	from_cells = |cells| match cells {
		[Int(id), Text(title), Int(done), Text(notes), Text(due_day), Text(reminder_time)] => {
			due = if (due_day.is_empty()) NoDueDate else Due(GregorianDate.parse(due_day) ? |_| NotATask)
			reminder = if (reminder_time.is_empty()) NoReminder else Reminder(ClockTime.parse(reminder_time) ? |_| NotATask)
			Ok({ key: id.to_u64_try() ? |_| NotATask, row: { title, state: if (done == 1) Done else Open, notes, due, reminder } })
		}
		_ => Err(NotATask)
	}

	## Read all the rows, or none.
	all_from_cells : List(List(Cell)) -> Try(List({ key : U64, row : Todo }), [NotATask])
	all_from_cells = |rows| {
		var $read = []
		for cells in rows {
			$read = $read.append(Todos.from_cells(cells)?)
		}
		Ok($read)
	}
	# end::todo-statements[]

	# tag::todo-unsaved[]
	## The changes that are not in the database yet. One job at a time takes all
	## that wait, so they are saved in the order in which they were made.
	## `job` counts the jobs, because two in a row can have equal statements.
	Unsaved := { job : U64, sent : List(Statement), waiting : List(Statement), trouble : [NoTrouble, Trouble(Str)] }.{

		is_eq : _

		none : Unsaved
		none = { job: 0, sent: [], waiting: [], trouble: NoTrouble }

		## Take a change, and send it unless a job runs.
		add : Unsaved, List(Statement) -> Unsaved
		add = |unsaved, change| { ..unsaved, waiting: unsaved.waiting.concat(change) }.next()

		## Send what waits, unless a job runs.
		next : Unsaved -> Unsaved
		next = |unsaved| if unsaved.sent.is_empty() and !unsaved.waiting.is_empty() {
			{ ..unsaved, job: unsaved.job + 1, sent: unsaved.waiting, waiting: [] }
		} else {
			unsaved
		}

		## The job saved all it had.
		saved : Unsaved -> Unsaved
		saved = |unsaved| { ..unsaved, sent: [], trouble: NoTrouble }.next()

		## The job saved nothing. Its changes wait again, before the later ones,
		## until the next change or `next`.
		failed : Unsaved, Str -> Unsaved
		failed = |{ job, sent, waiting, .. }, why| { job, sent: [], waiting: sent.concat(waiting), trouble: Trouble(why) }
	}
	# end::todo-unsaved[]
}

id_cell : U64 -> Todos.Cell
id_cell = |id| Int(id.to_i64_wrap())

done_cell : Todos.TodoState -> Todos.Cell
done_cell = |state| Int(if (state == Done) 1 else 0)

day_ms : I64
day_ms = 86_400_000

offset_ms : I32 -> I64
offset_ms = |minutes| minutes.to_i64() * 60_000

whole_days : I64 -> I64
whole_days = |ms| {
	quotient = ms // day_ms
	if (ms < quotient * day_ms) quotient - 1 else quotient
}

## The filter's user-facing label is independent of its wire key.
expect [All, Open, Done].all(|filter| Todos.filter_from_name(Todos.filter_name(filter)) == Ok(filter)) and Todos.filter_from_name("Active") == Err(NotAFilter)

## Adding rejects whitespace and keeps the exact title of a valid task.
expect Todos.new_task(" Write\nnotes ") == { title: " Write\nnotes ", state: Open, notes: "", due: NoDueDate, reminder: NoReminder }

## A row of the database gives back the task that `put` wrote.
expect {
	due = GregorianDate.parse("2028-02-29")?
	reminder = ClockTime.parse("02:30:00")?
	task = { title: "Read", state: Done, notes: "Page 5", due: Due(due), reminder: Reminder(reminder) }
	cells = [Int(8), Text("Read"), Int(1), Text("Page 5"), Text("2028-02-29"), Text("02:30:00")]
	Todos.from_cells(cells) == Ok({ key: 8, row: task })
		and Todos.save_task(8, task).map(|{ params, .. }| params) == [cells]
		and Todos.from_cells([Int(8), Text("Read"), Int(1), Text(""), Text("February"), Text("")]) == Err(NotATask)
}

## Changes made while a job runs wait for it, and a job that failed gives its
## own back in front of them.
expect {
	of = |id| Todos.save_removal(id)
	busy = Todos.Unsaved.none.add(of(1)).add(of(2)).add(of(3))
	after = busy.failed("The disk is full.")
	busy.sent == of(1)
		and busy.waiting == of(2).concat(of(3))
		and busy.saved().sent == of(2).concat(of(3))
		and busy.saved().saved() == { job: 2, sent: [], waiting: [], trouble: NoTrouble }
		and after.sent.is_empty()
		and after.trouble == Trouble("The disk is full.")
		and after.add(of(4)).sent == [1, 2, 3, 4].map(of).join()
		and after.next().sent == [1, 2, 3].map(of).join()
}

## The two counts say what the page shows about the whole list.
expect Todos.all_done({ open: 0, total: 0 }) == Unchecked
	and Todos.all_done({ open: 2, total: 2 }) == Unchecked
	and Todos.all_done({ open: 1, total: 2 }) == Mixed
	and Todos.all_done({ open: 0, total: 2 }) == Checked
	and [All, Open, Done].map(|filter| Todos.has_any(filter, { open: 0, total: 2 })) == [True, False, True]

## Offsets move the civil date on either side of the epoch.
expect
	Todos.calendar_today(0, -60).to_text() == "1969-12-31"
		and Todos.calendar_today(-1, 0).to_text() == "1969-12-31"
		and Todos.calendar_today(-1, 60).to_text() == "1970-01-01"

## A spring-forward or fall-back day changes the next UTC midnight.
## Wake at the transition, then compute the rest of that local day.
expect {
	hour = 3_600_000.I64
	spring = |at| if (at < 7 * hour) -300.I32 else -240.I32
	fall = |at| if (at < 6 * hour) -240.I32 else -300.I32
	Todos.calendar_delay(5 * hour, spring) == (2 * hour).to_u32_wrap()
		and Todos.calendar_delay(7 * hour, spring) == (21 * hour).to_u32_wrap()
		and Todos.calendar_delay(4 * hour, fall) == (2 * hour).to_u32_wrap()
		and Todos.calendar_delay(6 * hour, fall) == (23 * hour).to_u32_wrap()
}

## A transition at midnight can skip the first hour or repeat the
## previous day. Resampling the actual offset gives the civil date.
expect {
	hour = 3_600_000.I64
	forward = |at| if (at < 24 * hour) 0.I32 else 60.I32
	backward = |at| if (at < 24 * hour) 0.I32 else -60.I32
	Todos.calendar_delay(24 * hour - 1, forward) == 1
		and Todos.calendar_today(24 * hour, forward(24 * hour)).to_text() == "1970-01-02"
		and Todos.calendar_delay(24 * hour - 1, backward) == 1
		and Todos.calendar_today(24 * hour, backward(24 * hour)).to_text() == "1970-01-01"
		and Todos.calendar_delay(24 * hour, backward) == hour.to_u32_wrap()
}
