app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	tool: "../../../cli/test.roc",
}

import star.Bench
import star.Star
import tool.Spec

target = Star.suite([
	Bench.workload({
		name: "parse-native-work-spec",
		cases: [32, 64, 128, 256, 512, 1024],
		setup: |size| "(test \"native work\" (steps ${Str.repeat("(click (button \"+\")) (expect-work (view-create = 0) (attr-apply <= 2))\n", size)}))",
		run: Spec.parse,
		measure: Bench.input(|source| { bytes: source.count_utf8_bytes() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "judge-native-work-bounds",
		cases: [64, 128, 256, 512, 1024, 2048],
		setup: |size| {
			observed = Spec.work_counter_names.keep_oks(|name| Spec.work_counter_from_str(name).map_ok(|counter| { counter, count: 1.U64 }))
			{ rules: List.repeat({ counter: DisplayForced, bound: Exact, limit: 1.U64 }, size), observed, step: "(click (button \"+\"))", pos: { line: 3.U64, column: 5.U64 } }
		},
		run: Spec.judge_work,
		measure: Bench.input(|input| { comparisons: input.rules.len() * input.observed.len() }),
		max_growth: Linear,
	}),
])
