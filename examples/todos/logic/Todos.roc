import time.ClockTime
import time.GregorianDate

## Task data, list decisions and the local-storage format. This package
## can run anywhere Roc runs. See `src/main.roc` for the store and effects.
Todos := [].{
	# tag::todo-type[]
	## A task is open when added and done when checked.
	TodoState : [Open, Done]

	## Add new task fields here, then update the row and the codec. The
	## codec preserves the id independently of the app's table key.
	DueDate : [NoDueDate, Due(GregorianDate)]
	Reminder : [NoReminder, Reminder(ClockTime)]
	Todo : { id : U64, title : Str, state : TodoState, notes : Str, due : DueDate, reminder : Reminder }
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

	## Make a task only when the draft has something besides whitespace.
	## Preserve the text the user entered, including any internal line breaks.
	new_task : { id : U64, title : Str } -> Try(Todo, [BlankTitle])
	new_task = |{ id, title }| {
		if title.trim().is_empty() {
			Err(BlankTitle)
		} else {
			Ok({ id, title, state: Open, notes: "", due: NoDueDate, reminder: NoReminder })
		}
	}

	## Trim a committed title. A blank edit leaves the task as it was.
	retitle : Todo, Str -> Todo
	retitle = |task, typed| {
		title = typed.trim()
		if (title.is_empty()) task else { ..task, title }
	}

	## Append a task under the fresh id supplied by the caller.
	add : List(Todo), { id : U64, title : Str } -> Try(List(Todo), [BlankTitle])
	add = |tasks, draft| Ok(tasks.append(Todos.new_task(draft)?))

	## Change one task's completion state without changing its key or title.
	toggled : Todo -> Todo
	toggled = |task| {
		..task,
		state: match task.state {
			Open => Done
			Done => Open
		},
	}

	## Toggle tasks with this id, leaving the list alone if it is absent.
	toggle : List(Todo), U64 -> List(Todo)
	toggle = |tasks, id| tasks.map(|task| if (task.id == id) Todos.toggled(task) else task)

	## Remove tasks with this id, keeping the other tasks in order.
	remove : List(Todo), U64 -> List(Todo)
	remove = |tasks, id| tasks.drop_if(|task| task.id == id)

	## Whether the row belongs in the selected view.
	matches : Todo, Filter -> Bool
	matches = |task, filter|
		match filter {
			All => Bool.True
			Open => task.state == Open
			Done => task.state == Done
		}

	## Show just the matching tasks in their original order.
	visible : List(Todo), Filter -> List(Todo)
	visible = |tasks, filter| tasks.keep_if(|task| Todos.matches(task, filter))

	## Keep the open tasks in their original order.
	clear_done : List(Todo) -> List(Todo)
	clear_done = |tasks| Todos.visible(tasks, Open)

	## The number of open tasks and the size of the whole list.
	remaining : List(Todo) -> { open : U64, total : U64 }
	remaining = |tasks| {
		open = tasks.fold(0.U64, |count, task| if (Todos.matches(task, Open)) count + 1 else count)
		{ open, total: tasks.len() }
	}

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

	## Sort dated tasks first, keeping table order for ties.
	SortKey := { day : I64, key : U64 }.{
		order_relative_to : SortKey, SortKey -> [Before, Same, After]
		order_relative_to = |a, b|
			if a.day == b.day {
				a.key.order_relative_to(b.key)
			} else {
				a.day.order_relative_to(b.day)
			}
	}

	sort_key : U64, Todo -> SortKey
	sort_key = |key, task| SortKey.{
		key,
		day: match task.due {
			NoDueDate => I64.highest
			Due(due) => {
				{ year, month, day } = due.to_fields()
				year * 512 + month.to_i64() * 32 + day.to_i64()
			}
		},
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

	## Each line contains an id, the signed title, notes, due date and reminder time.
	format_header : Str
	format_header = "todos/3\n"

	## Save titles and notes with the same escapes, including literal tabs.
	encode : List(Todo) -> Str
	encode = |tasks| {
		lines = tasks.map(
			|task| {
				sign = if (Todos.matches(task, Done)) "+" else "-"
				title = escape(task.title)
				notes = escape(task.notes)
				due = match task.due {
					NoDueDate => ""
					Due(date) => date.to_text()
				}
				reminder = match task.reminder {
					NoReminder => ""
					Reminder(time) => time.to_text()
				}
				"${task.id.to_str()}:${sign}${title}\t${notes}\t${due}\t${reminder}"
			},
		)
		"${format_header}${Str.join_with(lines, "\n")}"
	}

	escape : Str -> Str
	escape = |text| text.replace_each("\\", "\\\\").replace_each("\n", "\\n").replace_each("\r", "\\r").replace_each("\t", "\\t")

	## Read dated tasks, notes-only tasks, and the original title-only format.
	decode : Str -> List(Todo)
	decode = |text| {
		{ before: version, after: content } = text.split_first("\n") ?? { before: "", after: "" }
		match version {
			"todos/3" | "todos/2" | "todos/1" => content.split_on("\n").keep_oks(|line| decode_line(line, version))
			_ => []
		}
	}

	## Split the date and time fields before unescaping notes and titles.
	decode_line : Str, Str -> Try(Todo, [BadLine])
	decode_line = |line, version| {
		{ before: id_text, after: rest } = line.split_first(":") ? |_| BadLine
		id = U64.from_str(id_text) ? |_| BadLine
		(has_tabs, signed_title, notes_text, due, reminder) = match (version, rest.split_on("\t")) {
			("todos/3", [title, notes, date_text, time_text]) => {
				date = if date_text.is_empty() {
					NoDueDate
				} else {
					Due(GregorianDate.parse(date_text) ? |_| BadLine)
				}
				time = if time_text.is_empty() {
					NoReminder
				} else {
					Reminder(ClockTime.parse(time_text) ? |_| BadLine)
				}
				(Bool.True, title, notes, date, time)
			}
			("todos/2", [title, notes]) => (Bool.True, title, notes, NoDueDate, NoReminder)
			("todos/1", _) => (Bool.False, rest, "", NoDueDate, NoReminder)
			_ => return Err(BadLine)
		}
		notes = unescape(notes_text, has_tabs)?
		if signed_title.starts_with("+") {
			Ok({ id, title: unescape(signed_title.drop_prefix("+"), has_tabs)?, state: Done, notes, due, reminder })
		} else if signed_title.starts_with("-") {
			Ok({ id, title: unescape(signed_title.drop_prefix("-"), has_tabs)?, state: Open, notes, due, reminder })
		} else {
			Err(BadLine)
		}
	}

	## Copy UTF-8 bytes, giving only ASCII backslash and carriage return
	## special meaning. A replacement never changes neighboring bytes.
	unescape : Str, Bool -> Try(Str, [BadLine])
	unescape = |text, has_notes| {
		var $out = []
		var $escaped = Bool.False
		for byte in text.to_utf8() {
			if $escaped {
				decoded = match byte {
					'\\' => '\\'
					'n' => '\n'
					'r' => '\r'
					't' if has_notes => '\t'
					_ => return Err(BadLine)
				}
				$out = $out.append(decoded)
				$escaped = Bool.False
			} else if byte == '\\' {
				$escaped = Bool.True
			} else if byte == '\r' or (has_notes and byte == '\t') {
				return Err(BadLine)
			} else {
				$out = $out.append(byte)
			}
		}
		if $escaped {
			$out = $out.append('\\')
		}
		Str.from_utf8($out).map_err(|_| BadLine)
	}
}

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
expect {
	Todos.add([], { id: 4, title: " \r\n\t " }) == Err(BlankTitle)
		and Todos.add([], { id: 4, title: " Write\nnotes " }) == Ok([{ id: 4, title: " Write\nnotes ", state: Open, notes: "", due: NoDueDate, reminder: NoReminder }])
}

## Toggling affects only the matching id, and removing does not reuse it.
expect {
	tasks = [{ id: 1, title: "Milk", state: Done, notes: "", due: NoDueDate, reminder: NoReminder }, { id: 2, title: "Bread", state: Open, notes: "", due: NoDueDate, reminder: NoReminder }]
	Todos.toggle(tasks, 1) == [{ id: 1, title: "Milk", state: Open, notes: "", due: NoDueDate, reminder: NoReminder }, { id: 2, title: "Bread", state: Open, notes: "", due: NoDueDate, reminder: NoReminder }]
		and Todos.remove(tasks, 1) == [{ id: 2, title: "Bread", state: Open, notes: "", due: NoDueDate, reminder: NoReminder }]
		and Todos.toggle(tasks, 99) == tasks
		and Todos.remove(tasks, 99) == tasks
}

## Counts and filters work over the whole list, with exact order preserved.
expect {
	open = [{ id: 1, title: "Milk", state: Open, notes: "", due: NoDueDate, reminder: NoReminder }, { id: 7, title: "Bread", state: Open, notes: "", due: NoDueDate, reminder: NoReminder }]
	done = [{ id: 3, title: "Tea", state: Done, notes: "", due: NoDueDate, reminder: NoReminder }]
	tasks = [open.get(0)?].concat(done).concat([open.get(1)?])
	Todos.remaining(tasks) == { open: 2, total: 3 }
		and Todos.visible(tasks, Open) == open
		and Todos.visible(tasks, Done) == done
		and Todos.visible(tasks, All) == tasks
		and Todos.clear_done(tasks) == open
}

## The codec keeps gapped and duplicate ids, even at the limits of U64.
## Titles may be empty or contain signs, colons, line breaks and backslashes.
expect {
	tasks = [
		{ id: 18446744073709551615, title: "🍵+:\r\n-\\n\\", state: Open, notes: "", due: NoDueDate, reminder: NoReminder },
		{ id: 0, title: "", state: Done, notes: "", due: NoDueDate, reminder: NoReminder },
		{ id: 18446744073709551615, title: "Duplicate id", state: Done, notes: "", due: NoDueDate, reminder: NoReminder },
	]
	Todos.encode(tasks) == "todos/3\n18446744073709551615:-🍵+:\\r\\n-\\\\n\\\\\t\t\t\n0:+\t\t\t\n18446744073709551615:+Duplicate id\t\t\t"
		and Todos.decode(Todos.encode(tasks)) == tasks
		and Todos.decode(Todos.encode([])) == []
}

## Ignore older formats, bad ids, unknown escapes and raw carriage returns.
## A final unpaired backslash stays in the title.
expect {
	Todos.decode("todos/1\nunknown\n2:-open\\q\n8:+ok\\\n\n0:-raw\rreturn\n18446744073709551616:+overflow\n9:-keep")
		== [{ id: 8, title: "ok\\", state: Done, notes: "", due: NoDueDate, reminder: NoReminder }, { id: 9, title: "keep", state: Open, notes: "", due: NoDueDate, reminder: NoReminder }]
		and Todos.decode("-Raw\\nold title\n+Another task") == []
		and Todos.decode("todos/3\n9:-keep") == []
}

## Tabs and line breaks in the title and notes survive a reload.
expect {
	tasks = [{ id: 1, title: "Tea\tand biscuits", state: Open, notes: "Bring\nTea\t🍵\r\\t", due: NoDueDate, reminder: NoReminder }]
	Todos.decode(Todos.encode(tasks)) == tasks
}

## Offsets move the civil date on either side of the epoch.
expect
	Todos.calendar_today(0, -60).to_text() == "1969-12-31"
		and Todos.calendar_today(-1, 0).to_text() == "1969-12-31"
		and Todos.calendar_today(-1, 60).to_text() == "1970-01-01"

## The notes-only format migrates without assigning scheduled values.
expect Todos.decode("todos/2\n8:+Read\tPage 5") == [
	{ id: 8, title: "Read", state: Done, notes: "Page 5", due: NoDueDate, reminder: NoReminder },
]

## Dated tasks preserve both choices across save and reload.
expect {
	due = GregorianDate.parse("2028-02-29")?
	reminder = ClockTime.parse("02:30:00")?
	tasks = [{ id: 8, title: "Read", state: Open, notes: "Page 5", due: Due(due), reminder: Reminder(reminder) }]
	Todos.decode(Todos.encode(tasks)) == tasks
}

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
