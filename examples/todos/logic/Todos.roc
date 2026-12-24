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
	## `put_task`, `to_cells` and `from_cells`. A task's number is its key, on the page and in the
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

	# tag::pasted-titles[]
	## A title for each line of a pasted text that isn't blank. Each is a task that the page
	## adds in one turn, so there is a limit. Blank lines are no tasks and still take time to split.
	pasted_titles : Str -> Try(List(Str), [TooMany])
	pasted_titles = |text| if text.count_utf8_bytes() > most_pasted_bytes {
		Err(TooMany)
	} else {
		titles = text.split_on("\n").map(|line| line.trim()).keep_if(|line| !line.is_empty())
		if (titles.len() > most_pasted) Err(TooMany) else Ok(titles)
	}
	# end::pasted-titles[]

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

	## When a new reminder comes: at nine in the morning.
	morning : ClockTime
	morning = ClockTime.parse("09:00:00") ?? crash "To-Do: invalid morning"

	## The next day that has its morning still ahead.
	next_morning : I64, I32 -> GregorianDate
	next_morning = |ms, offset_minutes| {
		later = day_ms - morning_ms
		Todos.calendar_today(ms.plus_saturated(later), offset_minutes)
	}

	## An hour from now on the user's clock, to the minute. When the clock is put back
	## meanwhile, an hour later can show the same time as now. The reminder then comes at
	## the time after it, because one for a time that has passed never comes.
	in_an_hour : I64, (I64 -> I32) -> { day : GregorianDate, time : ClockTime }
	in_an_hour = |ms, offset_at| {
		later = ms.plus_saturated(3_600_000)
		offset = offset_at(ms).max(offset_at(later))
		local = later - (later // day_ms) * day_ms + offset_ms(offset)
		of_day = local - whole_days(local) * day_ms
		minute = of_day // 60_000 * 60_000
		{ day: Todos.calendar_today(later, offset), time: ClockTime.from_microseconds_since_midnight(minute * 1_000) ?? crash "To-Do: a time outside of its day" }
	}

	## Wake at nine, at local midnight or at an earlier offset transition. At a
	## transition the app takes a new sample and schedules using the new
	## offset, including when the clock skips or repeats midnight itself.
	calendar_delay : I64, (I64 -> I32) -> U32
	calendar_delay = |ms, offset_at| {
		offset = offset_at(ms)
		local = ms - (ms // day_ms) * day_ms + offset_ms(offset)
		of_day = local - whole_days(local) * day_ms
		ahead = (if (of_day < morning_ms) morning_ms else day_ms) - of_day
		if offset_at(ms.plus_saturated(ahead)) == offset {
			return ahead.to_u32_wrap()
		}

		var $before = 0.I64
		var $after = ahead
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

	## One statement, and the cells of each time that it runs.
	Batch : { sql : Str, rows : List(List(Cell)) }

	## `place` puts the tasks in the user's order.
	schema : List(Str)
	schema = [
		"CREATE TABLE IF NOT EXISTS tasks (id INTEGER PRIMARY KEY, place INTEGER NOT NULL, title TEXT NOT NULL, done INTEGER NOT NULL, notes TEXT NOT NULL, due TEXT NOT NULL, reminder TEXT NOT NULL)",
		"CREATE INDEX IF NOT EXISTS tasks_by_place ON tasks (place)",
	]

	every_task : Str
	every_task = "SELECT id, title, done, notes, due, reminder FROM tasks ORDER BY place"

	## Where a task goes.
	Place : [First, Last, Before(U64), After(U64)]

	## A change of the tasks, as the page's table takes it with `apply`. `Put` replaces
	## a task where it is, or adds one at that place.
	Change : [Put(U64, Todo, Place), Move(U64, Place), Remove(U64)]

	## What a job saves. A change of every task doesn't name them, so the page has
	## nothing to send for each one.
	Save : [Changes(List(Change)), MarkAll(TodoState), ClearDone]

	to_batches : Save -> List(Batch)
	to_batches = |save| match save {
		Changes(changes) => Todos.batches(changes)
		MarkAll(state) => [{ sql: "UPDATE tasks SET done = ?1", rows: [[done_cell(state)]] }]
		ClearDone => [{ sql: "DELETE FROM tasks WHERE done = 1", rows: [[]] }]
	}

	## The statements that make the same changes in the database, in order. All the
	## tasks that a step adds, changes or removes go through one statement.
	batches : List(Change) -> List(Batch)
	batches = |changes| {
		var $out = []
		var $gone = []
		var $puts = []
		var $new = Set.empty()
		for change in changes {
			# A task that goes before a new one waits until that one is in the database.
			ends = match change {
				Remove(_) => !$puts.is_empty()
				Put(_, _, Before(other)) => !$gone.is_empty() or $new.contains(other)
				Put(_, _, _) => !$gone.is_empty()
				Move(_, _) => Bool.True
			}
			if ends {
				$out = $out.concat(remove_batches($gone)).concat(put_batches($puts))
				$gone = []
				$puts = []
				$new = Set.empty()
			}
			match change {
				Remove(id) => {
					$gone = $gone.append([id_cell(id)])
				}
				Move(id, place) => {
					$out = $out.concat(move_batches(id, place))
				}
				Put(id, task, place) => {
					match place {
						First | After(_) => {
							$out = $out.concat(put_batches($puts.append({ id, task, beside: Last }))).concat(move_batches(id, place))
							$puts = []
							$new = Set.empty()
						}
						Before(other) => {
							$puts = $puts.append({ id, task, beside: Before(other) })
							$new = $new.insert(id)
						}
						Last => {
							$puts = $puts.append({ id, task, beside: Last })
							$new = $new.insert(id)
						}
					}
				}
			}
		}
		$out.concat(remove_batches($gone)).concat(put_batches($puts))
	}

	## The cells of a task, which `from_cells` reads.
	to_cells : U64, Todo -> List(Cell)
	to_cells = |id, { title, state, notes, due, reminder }| {
		due_day = match due {
			NoDueDate => ""
			Due(date) => date.to_text()
		}
		reminder_time = match reminder {
			NoReminder => ""
			Reminder(time) => time.to_text()
		}
		[id_cell(id), Text(title), done_cell(state), Text(notes), Text(due_day), Text(reminder_time)]
	}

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

	# tag::task-history[]
	## What the user did, with the changes that take it back and those that make it
	## again. `what` stands after "Undo" and "Redo" in the Edit menu.
	Step : { what : Str, back : List(Change), again : List(Change) }

	## What can be taken back and made again, the last step at the end of each list.
	## It isn't saved. `tasks` counts the changed tasks in `undo`.
	History := { undo : List(Step), redo : List(Step), tasks : U64 }.{

		is_eq : _

		none : History
		none = { undo: [], redo: [], tasks: 0 }

		## A new step empties `redo`. The oldest ones leave above 1,000 steps or 10,000
		## tasks. The last one stays, however many tasks it changed.
		add : History, Step -> History
		add = |{ undo, tasks, .. }, step| {
			var $undo = undo.append(step)
			var $tasks = tasks + step.again.len()
			while $undo.len() > 1 and ($undo.len() > most_steps or $tasks > most_tasks) {
				$tasks = $tasks - ($undo.first().map_ok(|oldest| oldest.again.len()) ?? 0)
				$undo = $undo.drop_first(1)
			}
			{ undo: $undo, redo: [], tasks: $tasks }
		}

		undone : History -> History
		undone = |{ undo, redo, tasks }| match undo.last() {
			Ok(step) => { undo: undo.drop_last(1), redo: redo.append(step), tasks: tasks - step.again.len() }
			Err(_) => { undo, redo, tasks }
		}

		redone : History -> History
		redone = |{ undo, redo, tasks }| match redo.last() {
			Ok(step) => { undo: undo.append(step), redo: redo.drop_last(1), tasks: tasks + step.again.len() }
			Err(_) => { undo, redo, tasks }
		}
	}

	# end::task-history[]

	## The name of an edit in the Edit menu.
	edit_name : Todo, Todo -> Str
	edit_name = |was, now| {
		if now.state != was.state {
			if (now.state == Done) "Mark as Done" else "Mark as Not Done"
		} else if now.title != was.title {
			"Rename Task"
		} else if now.notes != was.notes {
			"Change Notes"
		} else if now.reminder != was.reminder and now.reminder != NoReminder {
			"Change Reminder"
		} else if now.due != was.due {
			"Change Due Date"
		} else {
			"Change Reminder"
		}
	}

	# tag::todo-unsaved[]
	## The changes that are not in the database yet. One job at a time takes all
	## that wait, so they are saved in the order in which they were made.
	## `job` counts the jobs, because two in a row can save the same. `presses` counts
	## the buttons of notifications whose changes go with the next answer or the one after
	## it, and `failed_presses` those that a job could not save.
	Unsaved := { job : U64, sent : List(Save), waiting : List(Save), trouble : [NoTrouble, Trouble(Str)], presses : U64, failed_presses : U64 }.{

		is_eq : _

		none : Unsaved
		none = { job: 0, sent: [], waiting: [], trouble: NoTrouble, presses: 0, failed_presses: 0 }

		## Take a change, and send it unless a job runs.
		add : Unsaved, Save -> Unsaved
		add = |unsaved, save| { ..unsaved, waiting: unsaved.waiting.append(save) }.next()

		## The user made a change in a notification, and may not see the window.
		pressed : Unsaved -> Unsaved
		pressed = |unsaved| { ..unsaved, presses: unsaved.presses + 1 }

		## Send what waits, unless a job runs.
		next : Unsaved -> Unsaved
		next = |unsaved| if unsaved.sent.is_empty() and !unsaved.waiting.is_empty() {
			{ ..unsaved, job: unsaved.job + 1, sent: unsaved.waiting, waiting: [] }
		} else {
			unsaved
		}

		## The job saved all it had.
		saved : Unsaved -> Unsaved
		saved = |unsaved| {
			rest = { ..unsaved, sent: [], trouble: NoTrouble, failed_presses: 0 }.next()
			if (rest.sent.is_empty()) { ..rest, presses: 0 } else rest
		}

		## The job saved nothing. Its changes wait again, before the later ones,
		## until the next change or `next`.
		failed : Unsaved, Str -> Unsaved
		failed = |{ job, sent, waiting, presses, failed_presses, .. }, why| { job, sent: [], waiting: sent.concat(waiting), trouble: Trouble(why), presses: 0, failed_presses: failed_presses + presses }
	}
	# end::todo-unsaved[]
}

most_pasted : U64
most_pasted = 1_000

most_pasted_bytes : U64
most_pasted_bytes = 65_536

most_steps : U64
most_steps = 1_000

most_tasks : U64
most_tasks = 10_000

remove_batches : List(List(Todos.Cell)) -> List(Todos.Batch)
remove_batches = |rows| if (rows.is_empty()) [] else [{ sql: "DELETE FROM tasks WHERE id = ?1", rows }]

# tag::todo-places[]
## Room before a task for so many others. Where tasks were taken away there is room
## already. Then nothing is found, and no other task gets a new place.
room_before : Str
room_before = "UPDATE tasks SET place = place + ?2 WHERE place >= (SELECT next.place FROM tasks AS next WHERE next.id = ?1 AND EXISTS (SELECT 1 FROM tasks AS near WHERE near.place >= next.place - ?2 AND near.place < next.place))"

room_after : Str
room_after = "UPDATE tasks SET place = place + 1 WHERE place > (SELECT last.place FROM tasks AS last WHERE last.id = ?1 AND EXISTS (SELECT 1 FROM tasks AS near WHERE near.place = last.place + 1))"

## ?7 is the task that this one goes before, and ?8 how far before it. Without one
## it goes to the end. A task that is there keeps its place.
put_task : Str
put_task = "INSERT INTO tasks (id, place, title, done, notes, due, reminder) VALUES (?1, coalesce((SELECT place - ?8 FROM tasks WHERE id = ?7), (SELECT max(place) + 1 FROM tasks), 1), ?2, ?3, ?4, ?5, ?6) ON CONFLICT (id) DO UPDATE SET title = excluded.title, done = excluded.done, notes = excluded.notes, due = excluded.due, reminder = excluded.reminder"

## Make all the room first, and then add the tasks. Those before the same task stand
## in the order in which they come.
put_batches : List({ id : U64, task : Todos.Todo, beside : [Last, Before(U64)] }) -> List(Todos.Batch)
put_batches = |puts| if (puts.is_empty()) [] else {
	var $left = Dict.empty()
	for { beside, .. } in puts {
		match beside {
			Before(other) => {
				$left = $left.insert(other, ($left.get(other) ?? 0.U64) + 1)
			}
			Last => {}
		}
	}
	room = $left.to_list().map(|(other, count)| [id_cell(other), id_cell(count)])
	var $rows = List.with_capacity(puts.len())
	for { id, task, beside } in puts {
		place = match beside {
			Before(other) => {
				far = $left.get(other) ?? 1
				$left = $left.insert(other, far - 1)
				[id_cell(other), id_cell(far)]
			}
			Last => [Null, Null]
		}
		$rows = $rows.append(Todos.to_cells(id, task).concat(place))
	}
	put = { sql: put_task, rows: $rows }
	if (room.is_empty()) [put] else [{ sql: room_before, rows: room }, put]
}

# end::todo-places[]

move_batches : U64, Todos.Place -> List(Todos.Batch)
move_batches = |id, place| match place {
	First => [{ sql: "UPDATE tasks SET place = (SELECT min(place) - 1 FROM tasks) WHERE id = ?1", rows: [[id_cell(id)]] }]
	Last => [{ sql: "UPDATE tasks SET place = (SELECT max(place) + 1 FROM tasks) WHERE id = ?1", rows: [[id_cell(id)]] }]
	Before(other) => [
		{ sql: room_before, rows: [[id_cell(other), Int(1)]] },
		{ sql: "UPDATE tasks SET place = (SELECT place - 1 FROM tasks WHERE id = ?2) WHERE id = ?1", rows: [[id_cell(id), id_cell(other)]] },
	]
	After(other) => [
		{ sql: room_after, rows: [[id_cell(other)]] },
		{ sql: "UPDATE tasks SET place = (SELECT place + 1 FROM tasks WHERE id = ?2) WHERE id = ?1", rows: [[id_cell(id), id_cell(other)]] },
	]
}

done_cell : Todos.TodoState -> Todos.Cell
done_cell = |state| Int(if (state == Done) 1 else 0)

id_cell : U64 -> Todos.Cell
id_cell = |id| Int(id.to_i64_wrap())

day_ms : I64
day_ms = 86_400_000

morning_ms : I64
morning_ms = Todos.morning.to_microseconds_since_midnight() // 1_000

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

## A row of the database gives back the task that was written.
expect {
	due = GregorianDate.parse("2028-02-29")?
	reminder = ClockTime.parse("02:30:00")?
	task = { title: "Read", state: Done, notes: "Page 5", due: Due(due), reminder: Reminder(reminder) }
	cells = [Int(8), Text("Read"), Int(1), Text("Page 5"), Text("2028-02-29"), Text("02:30:00")]
	Todos.from_cells(cells) == Ok({ key: 8, row: task })
		and Todos.to_cells(8, task) == cells
		and Todos.from_cells([Int(8), Text("Read"), Int(1), Text(""), Text("February"), Text("")]) == Err(NotATask)
}

## Changes made while a job runs wait for it, and a job that failed gives its
## own back in front of them.
expect {
	of = |id| Changes([Remove(id)])
	busy = Todos.Unsaved.none.add(of(1)).add(of(2)).add(of(3))
	after = busy.failed("The disk is full.")
	busy.sent == [of(1)]
		and busy.waiting == [of(2), of(3)]
		and busy.saved().sent == [of(2), of(3)]
		and busy.saved().saved() == { job: 2, sent: [], waiting: [], trouble: NoTrouble, presses: 0, failed_presses: 0 }
		and after.sent.is_empty()
		and after.trouble == Trouble("The disk is full.")
		and after.add(of(4)).sent == [1, 2, 3, 4].map(of)
		and after.next().sent == [1, 2, 3].map(of)
		and busy.pressed().failed("The disk is full.").next().failed_presses == 1
		and after.pressed().add(of(4)).failed_presses == 0
		and busy.pressed().saved().presses == 1
		and busy.pressed().saved().saved().presses == 0
}

## The oldest steps leave above each of the bounds, and the last one always stays.
expect {
	step = |count| { what: "Remove Task", back: [], again: (0.U64).until(count).map(|id| Remove(id)).collect() }
	of = |counts| counts.fold(Todos.History.none, |history, count| history.add(step(count)))
	long = of(List.repeat(1, 1_001))
	long.undo.len() == 1_000
		and long.tasks == 1_000
		and of([6_000, 4_000]).undo.len() == 2
		and of([6_000, 4_000, 1]) == { undo: [step(4_000), step(1)], redo: [], tasks: 4_001 }
		and of([3, 20_000]).undo.len() == 1
		and of([20_000, 3]).undo == [step(3)]
}

## A step goes to the other list and back, and a new one empties `redo`.
expect {
	step = |what| { what, back: [], again: [Remove(1)] }
	two = Todos.History.none.add(step("Move Task")).add(step("Remove Task"))
	two.undone() == { undo: [step("Move Task")], redo: [step("Remove Task")], tasks: 1 }
		and two.undone().redone() == two
		and two.undone().undone().undone() == two.undone().undone()
		and two.redone() == two
		and two.undone().add(step("Rename Task")).redo == []
}

## Tasks that come back together take one statement for the room and one for the
## tasks, whatever their number. One that goes before a new task waits for it.
expect {
	tea = Todos.new_task("Tea")
	rows = |changes| Todos.batches(changes).map(|batch| batch.rows)
	cells = |id, place| Todos.to_cells(id, tea).concat(place)
	rows([Put(1, tea, Before(4)), Put(2, tea, Before(4)), Put(7, tea, Last), Put(5, tea, Before(6))])
		== [[[Int(4), Int(2)], [Int(6), Int(1)]], [cells(1, [Int(4), Int(2)]), cells(2, [Int(4), Int(1)]), cells(7, [Null, Null]), cells(5, [Int(6), Int(1)])]]
		and rows([Put(1, tea, Last), Put(2, tea, Before(1))]).len() == 3
		and rows([Remove(1), Remove(2), Remove(3)]) == [[[Int(1)], [Int(2)], [Int(3)]]]
		and Todos.batches([Put(1, tea, After(2))]) == Todos.batches([Put(1, tea, Last), Move(1, After(2))])
}

expect {
	task = Todos.new_task("Tea")
	names = [{ ..task, state: Done }, { ..task, title: "Jam" }, { ..task, notes: "Green" }, { ..task, due: Due(Todos.next_morning(0, 0)), reminder: Reminder(Todos.morning) }].map(|now| Todos.edit_name(task, now))
	names == ["Mark as Done", "Rename Task", "Change Notes", "Change Reminder"]
}

## A text of another system has a carriage return at the end of its lines.
expect Todos.pasted_titles("Tea\r\n\n  Jam \n\t\n") == Ok(["Tea", "Jam"])
	and Todos.pasted_titles(" \n") == Ok([])
	and Todos.pasted_titles(Str.repeat("a\n", 1_000)).map_ok(|titles| titles.len()) == Ok(1_000)
	and Todos.pasted_titles(Str.repeat("a\n", 1_001)) == Err(TooMany)
	and Todos.pasted_titles(Str.repeat("a", 65_537)) == Err(TooMany)

## The two counts say what the page shows about the whole list.
expect Todos.all_done({ open: 0, total: 0 }) == Unchecked
	and Todos.all_done({ open: 2, total: 2 }) == Unchecked
	and Todos.all_done({ open: 1, total: 2 }) == Mixed
	and Todos.all_done({ open: 0, total: 2 }) == Checked
	and [All, Open, Done].map(|filter| Todos.has_any(filter, { open: 0, total: 2 })) == [True, False, True]

## A new reminder comes this morning, or tomorrow from nine on.
expect {
	hour = 3_600_000.I64
	[9 * hour - 1, 9 * hour, 24 * hour - 1].map(|at| Todos.next_morning(at, 0).to_text()) == ["1970-01-01", "1970-01-02", "1970-01-02"]
		and Todos.next_morning(8 * hour, 60).to_text() == "1970-01-02"
		and Todos.calendar_delay(9 * hour, |_| 0) == (15 * hour).to_u32_wrap()
}

## In an hour is the next day before midnight. The clock goes forward or back at two.
expect {
	minute = 60_000.I64
	at = |now, offset_at| {
		{ day, time } = Todos.in_an_hour(now * minute + 59_000, offset_at)
		"${day.to_text()} ${time.to_text()}"
	}
	changes = |after| |ms| if (ms < 120 * minute) 0 else after
	[at(23 * 60 + 30, |_| 0), at(90, changes(60)), at(90, changes(-60)), at(150, changes(-60))]
		== ["1970-01-02 00:30:00", "1970-01-01 03:30:00", "1970-01-01 02:30:00", "1970-01-01 02:30:00"]
}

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
		and Todos.calendar_delay(7 * hour, spring) == (6 * hour).to_u32_wrap()
		and Todos.calendar_delay(4 * hour, fall) == (2 * hour).to_u32_wrap()
		and Todos.calendar_delay(6 * hour, fall) == (8 * hour).to_u32_wrap()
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
