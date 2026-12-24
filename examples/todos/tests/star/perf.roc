app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst",
}

import logic.Todos
import star.Bench
import star.Star

## Inputs double in size. Setup prepares them outside the timed operations.
target = Star.suite([
	Bench.workload({ name: "read saved tasks", cases: sizes, setup: saved, run: |rows| rows.keep_oks(Todos.from_cells), max_growth: Linear }),
	Bench.workload({ name: "retitle by title bytes", cases: title_sizes, setup: retitle_draft, run: rename, max_growth: Linear }),
	Bench.workload({ name: "save an undone Clear Completed", cases: sizes, setup: cleared, run: |back| Todos.batches(back).map(|{ rows, .. }| rows.len()), max_growth: Linear }),
])

## Tasks per workload, from a short list to a stress case.
sizes : List(U64)
sizes = [250, 500, 1000, 2000, 4000, 8000]

## The rows of the database, half of them done.
saved : U64 -> List(List(Todos.Cell))
saved = |size| (0.U64).until(size).map(|id| [Int(id.to_i64_wrap()), Text("Pay 📋 Dad"), Int((id % 2).to_i64_wrap()), Text(""), Text("2028-02-29"), Text("")]).collect()

## As many tasks come back, each before one that stayed.
cleared : U64 -> List(Todos.Change)
cleared = |size| (0.U64).until(size).map(|id| Put(2 * id + 1, Todos.new_task("Pay Dad"), Before(2 * id + 2))).collect()

title_sizes : List(U64)
title_sizes = [16, 32, 64, 128, 256, 512, 1024, 2048, 4096]

RetitleInput : { task : Todos.Todo, draft : Str }

## Whitespace at both ends makes the trim visit bytes at every scale.
retitle_draft : U64 -> RetitleInput
retitle_draft = |bytes| {
	task = Todos.new_task("Pay Dad")
	edge = Str.repeat(" ", bytes // 2 - 1)
	{ task, draft: "${edge}OK${edge}" }
}

rename : RetitleInput -> Todos.Todo
rename = |{ task, draft }| Todos.retitle(task, draft)

expect title_sizes.all(
	|bytes| {
		at = retitle_draft(bytes)
		at.draft.count_utf8_bytes() == bytes and rename(at) == { ..at.task, title: "OK" }
	},
)

expect saved(250).keep_oks(Todos.from_cells).len() == 250
