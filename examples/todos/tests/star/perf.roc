app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst",
}

import logic.Todos
import time.GregorianDate
import star.Bench
import star.Star

## Inputs double in size. Setup prepares them outside the timed operations.
target = Star.suite([
	Bench.workload({ name: "encode", cases: sizes, setup: tasks, run: Todos.encode, max_growth: Linear }),
	Bench.workload({ name: "decode", cases: sizes, setup: saved, run: Todos.decode, max_growth: Linear }),
	Bench.workload({ name: "sort-by-due-date", cases: sizes, setup: dated, run: |rows| rows.sort_by(|row| Todos.sort_key(row.id, row)), max_growth: NLogN }),
	Bench.workload({ name: "visible", cases: sizes, setup: tasks, run: open_tasks, max_growth: Linear }),
	Bench.workload({ name: "remaining-badge", cases: sizes, setup: tasks, run: |rows| Todos.remaining_badge(Todos.remaining(rows).open), max_growth: Linear }),
])

## Tasks per workload, from a short list to a stress case.
sizes : List(U64)
sizes = [250, 500, 1000, 2000, 4000, 8000]

## A task title has all three characters the encoder needs to escape.
title : Str
title = "Pay 📋\nDad\\shop\r"

## Half the rows are open, half done, in alternating order.
tasks : U64 -> List(Todos.Todo)
tasks = |size| (0.U64).until(size).map(|id| { id, title, state: if (id % 2 == 0) Open else Done, notes: "", due: NoDueDate, reminder: NoReminder }).collect()

## Use the same rows for decoding, but provide the encoded text up front.
saved : U64 -> Str
saved = |size| Todos.encode(tasks(size))

## Time just the selection of open tasks from the prepared list.
open_tasks : List(Todos.Todo) -> List(Todos.Todo)
open_tasks = |rows| Todos.visible(rows, Open)

## At both ends the encoded input has a header and one line per task.
## The decoder consumes them all and the filter keeps half the rows.
expect [250, 8000].all(
	|size| {
		rows = tasks(size)
		text = saved(size)
		rows.len() == size
			and text.split_on("\n").len() == size + 1
			and Todos.decode(text) == rows
			and open_tasks(rows).len() == size // 2
	},
)

dated : U64 -> List(Todos.Todo)
dated = |size| {
	epoch = GregorianDate.parse("2028-02-29") ?? crash "Invalid benchmark date"
	tasks(size).map(
		|row| {
			date = epoch.add_days((row.id * 127 % size).to_i64_wrap()) ?? crash "Invalid benchmark due date"
			{ ..row, due: Due(date) }
		},
	)
}
