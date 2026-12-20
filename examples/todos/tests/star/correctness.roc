app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst",
}

import logic.Todos
import time.ClockTime
import time.GregorianDate
import star.Fuzz
import star.Star

## Run `roc run macos star` from the app directory.
target = Star.suite([decode_text, round_trip, list_decisions, add_remove, retitle, dock_badge, due_dates])

## Decode arbitrary UTF-8 both as a file and as the body of a versioned
## file. Re-encoding the decoded tasks keeps every valid record.
decode_text = Fuzz.target_with({
	name: "decode-text",
	generator: Fuzz.str,
	test: |text| {
		files = [text, "todos/1\n${text}", "todos/2\n${text}", "todos/3\n${text}"]
		if files.all(
			|file| {
				tasks = Todos.decode(file)
				Todos.decode(Todos.encode(tasks)) == tasks
			},
		) {
			Fuzz.keep
		} else {
			crash "Decoded tasks changed after saving."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "malformed-lines", revision: "2", make: || "todos/1\nunknown\n7:-invalid\\q\n8:-raw\rreturn\n12:+keep\\nthis\\\n" }),
	],
})

## Generate title and state independently for the list operations.
Generated : { title : Str, state_bit : U8 }

## Include the empty list, arbitrary text, and both task states.
generated_tasks = Fuzz.list({ title: Fuzz.str, state_bit: Fuzz.u8 }.Fuzz, 32)

## Make tasks from generated fields, assigning their ids in list order.
tasks_from : List(Generated) -> List(Todos.Todo)
tasks_from = |generated|
	generated.map_with_index(|{ title, state_bit }, id| { title, id, state: if (state_bit % 2 == 0) Open else Done, notes: "", due: NoDueDate, reminder: NoReminder })

## The codec round-trips whole records with arbitrary ids, including
## duplicates and gaps, and titles with arbitrary UTF-8 and escapes.
round_trip = Fuzz.target_with({
	name: "round-trip",
	generator: Fuzz.list({ id: Fuzz.u64, title: Fuzz.str, state_bit: Fuzz.u8 }.Fuzz, 32),
	test: |generated| {
		tasks = generated.map(|{ id, title, state_bit }| { id, title, state: if (state_bit % 2 == 0) Open else Done, notes: "", due: NoDueDate, reminder: NoReminder })
		if Todos.decode(Todos.encode(tasks)) == tasks {
			Fuzz.keep
		} else {
			crash "A task changed across a save and reload."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({
			name: "ids-escapes-and-empty",
			revision: "1",
			make: || [
				{ id: 18446744073709551615, title: "+🍵\n-\\n\r\\", state_bit: 0 },
				{ id: 0, title: "", state_bit: 1 },
				{ id: 18446744073709551615, title: "duplicate: id", state_bit: 1 },
			],
		}),
	],
})

## Counts use the whole list. The two narrower filters partition it and
## keep the original order, as does clearing completed tasks.
list_decisions = Fuzz.target_with({
	name: "list-decisions",
	generator: generated_tasks,
	test: |generated| {
		tasks = tasks_from(generated)
		open = tasks.keep_if(|task| task.state == Open)
		done = tasks.keep_if(|task| task.state == Done)
		if Todos.remaining(tasks) == { open: open.len(), total: tasks.len() }
			and Todos.visible(tasks, Open) == open
			and Todos.visible(tasks, Done) == done
			and Todos.visible(tasks, All) == tasks
			and open.concat(done).sort_by(|task| task.id) == tasks
			and Todos.clear_done(tasks) == open {
			Fuzz.keep
		} else {
			crash "A count or filtered view disagrees with the task list."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "interspersed", revision: "1", make: || [{ title: "one", state_bit: 0 }, { title: "two", state_bit: 1 }, { title: "three", state_bit: 0 }] }),
	],
})

## Appending rejects a blank draft. For a valid draft, the new task is
## open and removing its fresh key restores the exact list.
add_remove = Fuzz.target_with({
	name: "add-remove",
	generator: { tasks: generated_tasks, title: Fuzz.str }.Fuzz,
	test: |generated| {
		tasks = tasks_from(generated.tasks)
		id = tasks.len()
		match Todos.add(tasks, { id, title: generated.title }) {
			Ok(added) =>
				if !generated.title.trim().is_empty()
					and added == tasks.append({ id, title: generated.title, state: Open, notes: "", due: NoDueDate, reminder: NoReminder })
					and Todos.remove(added, id) == tasks {
					Fuzz.keep
				} else {
					crash "Adding and removing a draft did not restore the original tasks."
				}
			Err(BlankTitle) =>
				if generated.title.trim().is_empty() {
					Fuzz.keep
				} else {
					crash "A nonblank draft was refused."
				}
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "only-whitespace", revision: "1", make: || { tasks: [{ title: "keep", state_bit: 0 }], title: " \r\n\t " } }),
		Fuzz.example({ name: "new-task", revision: "1", make: || { tasks: [{ title: "keep", state_bit: 0 }], title: "New task" } }),
	],
})

## Retitling changes only the title and applying the same edit again is harmless.
retitle = Fuzz.target_with({
	name: "retitle",
	generator: { id: Fuzz.u64, title: Fuzz.str, notes: Fuzz.str, state_bit: Fuzz.u8, typed: Fuzz.str }.Fuzz,
	test: |{ id, title, notes, state_bit, typed }| {
		due = GregorianDate.parse("2028-02-29") ?? crash "Invalid test date."
		reminder = ClockTime.parse("02:30:00") ?? crash "Invalid test time."
		before = { id, title, notes, state: if (state_bit % 2 == 0) Open else Done, due: Due(due), reminder: Reminder(reminder) }
		after = Todos.retitle(before, typed)
		trimmed = typed.trim()
		expected = if (trimmed.is_empty()) before else { ..before, title: trimmed }
		if after == expected and Todos.retitle(after, typed) == after {
			Fuzz.keep
		} else {
			crash "Retitling failed to trim the title, reject a blank edit, or preserve task details."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty", revision: "1", make: || { id: 42, title: "Keep title", notes: "Keep notes", state_bit: 1, typed: "" } }),
		Fuzz.example({ name: "only-whitespace", revision: "1", make: || { id: 42, title: "Keep title", notes: "Keep notes", state_bit: 1, typed: " \r\n\t " } }),
		Fuzz.example({ name: "trim-edges", revision: "1", make: || { id: 42, title: "Old title", notes: "Keep notes", state_bit: 1, typed: "\t Buy  tea 🍵 \n" } }),
	],
})

## The Dock badge counts open tasks across the entire list.
dock_badge = Fuzz.target_with({
	name: "remaining-badge",
	generator: generated_tasks,
	test: |generated| {
		open = generated.keep_if(|row| row.state_bit % 2 == 0).len()
		badge = Todos.remaining_badge(Todos.remaining(tasks_from(generated)).open)
		expected = if (open == 0) NoBadge else Badge(open.to_str())
		if (badge == expected) Fuzz.keep else crash "The Dock badge did not show the open task count."
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty", revision: "1", make: || [] }),
		Fuzz.example({ name: "all-done", revision: "1", make: || [{ title: "A", state_bit: 1 }] }),
		Fuzz.example({ name: "one-open", revision: "1", make: || [{ title: "A", state_bit: 0 }, { title: "B", state_bit: 1 }] }),
	],
})

due_dates = Fuzz.target_with({
	name: "due-dates",
	generator: Fuzz.list(Fuzz.u8, 32),
	test: |days| {
		today = GregorianDate.parse("2028-02-29") ?? crash "Invalid test date"
		rows = days.map_with_index(
			|day, id| {
				date = today.add_days(day.to_i64() - 128) ?? crash "Invalid generated date"
				{ id, title: "", notes: "", state: Open, due: Due(date), reminder: NoReminder }
			},
		)
		want = rows.sort_by(|row| (days.get(row.id) ?? 0).to_u64() * 32 + row.id)
		have = rows.sort_by(|row| Todos.sort_key(row.id, row))
		states_correct = rows.all(
			|row| {
				day = days.get(row.id) ?? crash "Missing generated due day"
				Todos.overdue(row, today) == (day < 128)
					and !Todos.overdue(Todos.toggled(row), today)
					and (day != 128 or Todos.due_text(row, today) == "Due 2028-02-29")
			},
		)
		if have == want and states_correct and Todos.decode(Todos.encode(rows)) == rows {
			Fuzz.keep
		} else {
			crash "Due dates disagreed with the expected order, overdue state or saved values."
		}
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "ties-and-leap-day", revision: "1", make: || [129, 128, 127, 128] })],
})
