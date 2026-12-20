## Task data, list decisions and the local-storage format. This package
## can run anywhere Roc runs. See `src/main.roc` for the store and effects.
Todos := [].{
	# tag::todo-type[]
	## A task is open when added and done when checked.
	TodoState : [Open, Done]

	## Add new task fields here, then update the row and the codec. The
	## codec preserves the id independently of the app's table key.
	Todo : { id : U64, title : Str, state : TodoState }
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
			Ok({ id, title, state: Open })
		}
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

	## The header identifies the format before any title escapes are read.
	format_header : Str
	format_header = "todos/1\n"

	## Save each task as an id, a colon, a completion sign and an escaped title.
	encode : List(Todo) -> Str
	encode = |tasks| {
		lines = tasks.map(
			|task| {
				sign = if (Todos.matches(task, Done)) "+" else "-"
				title = task.title.replace_each("\\", "\\\\").replace_each("\n", "\\n").replace_each("\r", "\\r")
				"${task.id.to_str()}:${sign}${title}"
			},
		)
		"${format_header}${Str.join_with(lines, "\n")}"
	}

	## Load valid lines from this format in order, retaining their ids.
	## Keep a trailing backslash as literal title text.
	decode : Str -> List(Todo)
	decode = |text| {
		if text.starts_with(format_header) {
			text.drop_prefix(format_header).split_on("\n").keep_oks(decode_line)
		} else {
			[]
		}
	}

	## Split off the id, then read the sign and unescape the remaining title.
	decode_line : Str -> Try(Todo, [BadLine])
	decode_line = |line| {
		{ before: id_text, after: signed_title } = line.split_first(":") ? |_| BadLine
		id = U64.from_str(id_text) ? |_| BadLine
		if signed_title.starts_with("+") {
			Ok({ id, title: unescape(signed_title.drop_prefix("+"))?, state: Done })
		} else if signed_title.starts_with("-") {
			Ok({ id, title: unescape(signed_title.drop_prefix("-"))?, state: Open })
		} else {
			Err(BadLine)
		}
	}

	## Copy UTF-8 bytes, giving only ASCII backslash and carriage return
	## special meaning. A replacement never changes neighboring bytes.
	unescape : Str -> Try(Str, [BadLine])
	unescape = |text| {
		var $out = []
		var $escaped = Bool.False
		for byte in text.to_utf8() {
			if $escaped {
				decoded = match byte {
					'\\' => '\\'
					'n' => '\n'
					'r' => '\r'
					_ => return Err(BadLine)
				}
				$out = $out.append(decoded)
				$escaped = Bool.False
			} else if byte == '\\' {
				$escaped = Bool.True
			} else if byte == '\r' {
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

## The filter's user-facing label is independent of its wire key.
expect [All, Open, Done].all(|filter| Todos.filter_from_name(Todos.filter_name(filter)) == Ok(filter)) and Todos.filter_from_name("Active") == Err(NotAFilter)

## Adding rejects whitespace and keeps the exact title of a valid task.
expect {
	Todos.add([], { id: 4, title: " \r\n\t " }) == Err(BlankTitle)
		and Todos.add([], { id: 4, title: " Write\nnotes " }) == Ok([{ id: 4, title: " Write\nnotes ", state: Open }])
}

## Toggling affects only the matching id, and removing does not reuse it.
expect {
	tasks = [{ id: 1, title: "Milk", state: Done }, { id: 2, title: "Bread", state: Open }]
	Todos.toggle(tasks, 1) == [{ id: 1, title: "Milk", state: Open }, { id: 2, title: "Bread", state: Open }]
		and Todos.remove(tasks, 1) == [{ id: 2, title: "Bread", state: Open }]
		and Todos.toggle(tasks, 99) == tasks
		and Todos.remove(tasks, 99) == tasks
}

## Counts and filters work over the whole list, with exact order preserved.
expect {
	open = [{ id: 1, title: "Milk", state: Open }, { id: 7, title: "Bread", state: Open }]
	done = [{ id: 3, title: "Tea", state: Done }]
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
		{ id: 18446744073709551615, title: "🍵+:\r\n-\\n\\", state: Open },
		{ id: 0, title: "", state: Done },
		{ id: 18446744073709551615, title: "Duplicate id", state: Done },
	]
	Todos.encode(tasks) == "todos/1\n18446744073709551615:-🍵+:\\r\\n-\\\\n\\\\\n0:+\n18446744073709551615:+Duplicate id"
		and Todos.decode(Todos.encode(tasks)) == tasks
		and Todos.decode(Todos.encode([])) == []
}

## Ignore older formats, bad ids, unknown escapes and raw carriage returns.
## A final unpaired backslash stays in the title.
expect {
	Todos.decode("todos/1\nunknown\n2:-open\\q\n8:+ok\\\n\n0:-raw\rreturn\n18446744073709551616:+overflow\n9:-keep")
		== [{ id: 8, title: "ok\\", state: Done }, { id: 9, title: "keep", state: Open }]
		and Todos.decode("-Raw\\nold title\n+Another task") == []
		and Todos.decode("todos/2\n9:-keep") == []
}
