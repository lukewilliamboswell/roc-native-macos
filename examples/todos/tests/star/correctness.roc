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
target = Star.suite([saved_rows, saves_in_order, retitle, due_dates])

## A task with any title and notes comes back from the cells it is saved as.
saved_rows = Fuzz.target_with({
	name: "saved-rows",
	generator: { id: Fuzz.u64_in(0, 9_223_372_036_854_775_807), title: Fuzz.str, notes: Fuzz.str, done: Fuzz.u8, day: Fuzz.u8 }.Fuzz,
	test: |{ id, title, notes, done, day }| {
		due = match (GregorianDate.parse("2028-02-29") ?? crash "Invalid test date.").add_days(day.to_i64()) {
			Ok(date) if day % 3 != 0 => Due(date)
			_ => NoDueDate
		}
		reminder = if (day % 2 == 0) NoReminder else Reminder(ClockTime.parse("02:30:00") ?? crash "Invalid test time.")
		task = { title, notes, state: if (done % 2 == 0) Open else Done, due, reminder }
		match Todos.save_task(id, task) {
			[{ params, .. }] if Todos.from_cells(params) == Ok({ key: id, row: task }) => Fuzz.keep
			_ => crash "A task changed when it was saved."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "lines-and-quotes", revision: "1", make: || { id: 7, title: "+🍵\n-\\'\"", notes: "a\tb\r", done: 1, day: 1 } }),
		Fuzz.example({ name: "empty", revision: "1", make: || { id: 0, title: "", notes: "", done: 0, day: 0 } }),
	],
})

## Whatever fails and whenever a change comes, the database gets every change
## once, in order, and nothing waits while no job runs unless the last one failed.
saves_in_order = Fuzz.target_with({
	name: "saves-in-order",
	generator: Fuzz.list(Fuzz.u8, 40),
	test: |steps| {
		var $unsaved = Todos.Unsaved.none
		var $kept = []
		var $made = 0.U64
		for step in steps {
			if step % 4 < 2 {
				$unsaved = $unsaved.add(Todos.save_removal($made))
				$made = $made + 1
			} else if !$unsaved.sent.is_empty() {
				if step % 4 == 2 {
					$kept = $kept.concat($unsaved.sent)
					$unsaved = $unsaved.saved()
				} else {
					$unsaved = $unsaved.failed("The disk is full.")
				}
			} else {
				$unsaved = $unsaved.next()
			}
			all = $kept.concat($unsaved.sent).concat($unsaved.waiting)
			stuck = $unsaved.sent.is_empty() and !$unsaved.waiting.is_empty() and $unsaved.trouble == NoTrouble
			if all != (0.U64).until($made).fold([], |out, id| out.concat(Todos.save_removal(id))) or stuck {
				crash "A change was lost, sent twice or left waiting."
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "a-change-during-a-failing-save", revision: "1", make: || [0, 0, 3, 0, 2, 2] }),
	],
})

## Retitling changes only the title and applying the same edit again is harmless.
retitle = Fuzz.target_with({
	name: "retitle",
	generator: { title: Fuzz.str, notes: Fuzz.str, state_bit: Fuzz.u8, typed: Fuzz.str }.Fuzz,
	test: |{ title, notes, state_bit, typed }| {
		due = GregorianDate.parse("2028-02-29") ?? crash "Invalid test date."
		reminder = ClockTime.parse("02:30:00") ?? crash "Invalid test time."
		before = { title, notes, state: if (state_bit % 2 == 0) Open else Done, due: Due(due), reminder: Reminder(reminder) }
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
		Fuzz.example({ name: "empty", revision: "1", make: || { title: "Keep title", notes: "Keep notes", state_bit: 1, typed: "" } }),
		Fuzz.example({ name: "only-whitespace", revision: "1", make: || { title: "Keep title", notes: "Keep notes", state_bit: 1, typed: " \r\n\t " } }),
		Fuzz.example({ name: "trim-edges", revision: "1", make: || { title: "Old title", notes: "Keep notes", state_bit: 1, typed: "\t Buy  tea 🍵 \n" } }),
	],
})

## A task is overdue from the day after its date, unless it is done.
due_dates = Fuzz.target_with({
	name: "due-dates",
	generator: Fuzz.u8,
	test: |day| {
		today = GregorianDate.parse("2028-02-29") ?? crash "Invalid test date"
		date = today.add_days(day.to_i64() - 128) ?? crash "Invalid generated date"
		task = { title: "", notes: "", state: Open, due: Due(date), reminder: NoReminder }
		if Todos.overdue(task, today) == (day < 128)
			and !Todos.overdue({ ..task, state: Done }, today)
			and (day != 128 or Todos.due_text(task, today) == "Due 2028-02-29") {
			Fuzz.keep
		} else {
			crash "A task is overdue on the wrong day."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "today", revision: "2", make: || 128 }),
		Fuzz.example({ name: "yesterday", revision: "2", make: || 127 }),
	],
})
