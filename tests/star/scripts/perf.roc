app [target] {
	scripts: "../../../scripts/src/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import star.Bench
import star.Star
import scripts.Trace
import scripts.CaptureModels

target = Star.suite([
	Bench.workload({
		name: "capture-convert",
		cases: [400, 800, 1600, 3200, 6400, 12800],
		setup: input,
		run: |capture| Trace.convert(CaptureModels.schemas, capture),
		measure: Bench.input(|capture| { rows: capture.rows.len() }),
		max_growth: Linear,
	}),
])

input : U64 -> Trace.Input
input = |steps| {
	start : Trace.Row
	start = { seq: 1, turn_id: 5, thread_id: 6, kind: Snapshot, model: "handle_table", instance: "page", action: "", args: [1, 1, 1, 0, 1, 0, 1, 0] }
	step = { ..start, kind: Step, action: "route", args: [-1, 0, 0] }
	rows = List.repeat(step, steps + steps // 200 + 1).map_with_index(|row, i|
		if (i % 201 == 0) { ..start, seq: i + 1 } else { ..row, seq: i + 1 })
	{ rows, status: Complete, stopped_seq: Unbounded, crash_mode: Strict, window_size: 200 }
}

expect Trace.convert(CaptureModels.schemas, input(800)).map_ok(|windows| windows.map(|window| window.steps.len())) == Ok([200, 200, 200, 200])
