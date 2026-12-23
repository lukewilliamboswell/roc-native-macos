app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	tool: "../../../cli/test.roc",
}

import star.Bench
import star.Star
import tool.Spec

sizes : List(U64)
sizes = [256, 512, 1024, 2048, 4096, 8192]

accessibility_sizes : List(U64)
accessibility_sizes = [64, 128, 256, 512, 1024, 2048, 4096]

menu_sizes : List(U64)
menu_sizes = [64, 128, 256, 512, 1024, 2048]

focus_sizes : List(U64)
focus_sizes = [16, 32, 64, 128, 256, 512, 1024]

target = Star.suite([
	Bench.workload({
		name: "announcement-judge",
		cases: [16, 32, 64, 128, 256, 512, 1024, 2048, 4096],
		setup: announcement_input,
		run: judge,
		measure: Bench.input(|{ run, .. }| { announcements: run.observed.len() - 1 }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "press steps",
		cases: [64, 128, 256, 512, 1024, 2048],
		setup: |count| {
			steps = Str.repeat(" (press \"cmd+alt+shift+N\" :heard true)", count)
			"(test \"press\" (steps${steps}))"
		},
		run: Spec.parse,
		measure: Bench.input(|source| { bytes: source.count_utf8_bytes() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "tab-order-judge",
		cases: focus_sizes,
		setup: focus_input,
		run: judge,
		measure: Bench.input(|{ run, .. }| { controls: (run.observed.first() ?? { step: 0, lines: [] }).lines.len() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "menu-bar-judge",
		cases: menu_sizes,
		setup: menu_input,
		run: judge,
		measure: Bench.input(|{ parsed, .. }| menu_items(parsed)),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "accessibility-parse",
		cases: accessibility_sizes,
		setup: accessibility_source,
		run: Spec.parse_accessibility,
		measure: Bench.input(|source| { bytes: source.count_utf8_bytes() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "accessibility-judge",
		cases: accessibility_sizes,
		setup: |nodes| (nodes, parse_accessibility(accessibility_source(nodes)), parse_accessibility(accessibility_source(nodes))),
		run: |(_, want, got)| Spec.judge_accessibility(want, got),
		measure: Bench.input(
			|(nodes, _, _)| {
				nodes
			},
		),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "spec-lower",
		cases: [10, 100, 1000, 10000],
		setup: parsed_source,
		run: Spec.lower,
		measure: Bench.input(|parsed| { steps: parsed.steps.len() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "spec-parse",
		cases: sizes,
		setup: spec_source,
		run: Spec.parse,
		measure: Bench.input(|source| { bytes: source.count_utf8_bytes() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "spec-judge",
		cases: sizes,
		setup: judge_input,
		run: judge,
		measure: Bench.input(|{ run, .. }| { lines: 2 * run.observed.len() + 1 }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "spec-judge-requests",
		cases: sizes,
		setup: request_input,
		run: judge,
		measure: Bench.input(|{ run, .. }| { lines: ((run.observed.first() ?? { step: 0, lines: [] }).lines.len() + 2) }),
		max_growth: Linear,
	}),
])

spec_source : U64 -> Str
spec_source = |steps| "(test \"growth\" (steps\n${Str.repeat("  (expect-visible (within (drop-zone 2) (file-button \"Save\")))\n", steps)}))"

parsed_source : U64 -> Spec.Parsed
parsed_source = |steps|
	match Spec.parse(spec_source(steps)) {
		Ok(spec) => spec
		Err(problem) => crash problem.message
	}

judge_input : U64 -> { parsed : Spec.Parsed, run : Spec.Run }
judge_input = |steps| {
	parsed = parsed_source(steps)
	var $records = List.with_capacity(steps + 1)
	var $step = 1.U64
	while $step <= steps {
		count = if ($step == steps) "0" else "1"
		$records = $records.append("@${$step.to_str()} obs\n|count ${count}\n")
		$step = $step + 1
	}
	run = Spec.read_run(Str.join_with($records.append("@done\n"), ""))
	{ parsed, run }
}

judge : { parsed : Spec.Parsed, run : Spec.Run } -> List(Spec.Problem)
judge = |{ parsed, run }| Spec.judge(parsed, run, Judged).problems

## Parsing produces exactly one step per source form at each workload size.
expect sizes.all(|n| Spec.parse(spec_source(n)).map_ok(|spec| spec.steps.len()) == Ok(n))

## A run supplies one observation per step, and judging reports only the last step's miss.
expect sizes.all(
	|n| {
		input = judge_input(n)
		input.run.observed.len() == n and match judge(input) {
			[{ pos, .. }] => pos == { line: n + 1, column: 3 }
			_ => Bool.False
		}
	},
)

request_input : U64 -> { parsed : Spec.Parsed, run : Spec.Run }
request_input = |requests| {
	parsed = match Spec.parse("(test \"growth\" (steps (expect-request ${requests.to_str()} :url \"/expected\")))") {
		Ok(spec) => spec
		Err(problem) => crash problem.message
	}
	var $records = List.with_capacity(requests + 2)
	$records = $records.append("@1 obs\n")
	var $k = 1.U64
	while $k <= requests {
		id = $k.to_str()
		$records = $records.append("|effect ${id} http pending 0\n|request ${id} url /actual\n")
		$k = $k + 1
	}
	run = Spec.read_run(Str.join_with($records.append("@done\n"), ""))
	{ parsed, run }
}

## A report of HTTP effects contains both lines for each effect, and judging reports the differing URL.
expect {
	input = request_input(256)
	match input.run.observed {
		[{ lines, .. }] => lines.len() == 512 and (judge(input).map(|problem| problem.message) == ["expected request #256 to have :url \"/expected\", saw :url \"/actual\""])
		_ => Bool.False
	}
}

accessibility_source : U64 -> Str
accessibility_source = |nodes| "(window \"Growth\"${Str.repeat(" (button \"Action\" :help \"Continue\")", nodes - 1)})"

parse_accessibility : Str -> Spec.AccessibilityNode
parse_accessibility = |source|
	match Spec.parse_accessibility(source) {
		Ok(tree) => tree
		Err(problem) => crash problem.message
	}

## The accessibility workloads use the requested number of nodes.
expect accessibility_sizes.all(|nodes| parse_accessibility(accessibility_source(nodes)).children.len() + 1 == nodes)

menu_input : U64 -> { parsed : Spec.Parsed, run : Spec.Run }
menu_input = |items| {
	tree = "(menu-bar (menu \"Edit\"${Str.repeat(" (item \"Copy\" :key \"cmd+c\")", items)}))"
	parsed = match Spec.parse("(test \"menu growth\" (steps (expect-menu-bar ${tree})))") {
		Ok(spec) => spec
		Err(problem) => crash problem.message
	}
	run = Spec.read_run("@1 obs\n|${tree}\n@done\n")
	{ parsed, run }
}

menu_items : Spec.Parsed -> U64
menu_items = |parsed|
	match parsed.steps {
		[{ op: ExpectMenuBar({ tree: Expected([Menu({ items, .. })]), .. }), .. }] => items.len()
		_ => crash "The menu workload should contain one menu expectation"
	}

## The workload judges every requested number of menu items against host output.
expect menu_sizes.all(
	|size| {
		input = menu_input(size)
		menu_items(input.parsed) == size and judge(input).is_empty()
	},
)

focus_input : U64 -> { parsed : Spec.Parsed, run : Spec.Run }
focus_input = |controls| {
	var $locators = List.with_capacity(controls)
	var $lines = List.with_capacity(controls + 2).append("@1 obs\n")
	var $i = 1.U64
	while $i <= controls {
		index = $i.to_str()
		$locators = $locators.append("(button \"Control ${index}\")")
		$lines = $lines.append("|tab ${index}\n")
		$i = $i + 1
	}
	source = "(test \"Tab order growth\" (steps (expect-tab-order ${Str.join_with($locators, " ")})))"
	parsed = match Spec.parse(source) {
		Ok(spec) => spec
		Err(problem) => crash problem.message
	}
	{ parsed, run: Spec.read_run(Str.join_with($lines.append("@done\n"), "")) }
}

## The tab order workload judges exactly the requested number of controls.
expect focus_sizes.all(
	|size| {
		input = focus_input(size)
		match input.parsed.steps {
			[{ op: ExpectTabOrder(locators), .. }] => locators.len() == size and judge(input).is_empty()
			_ => Bool.False
		}
	},
)

announcement_input : U64 -> { parsed : Spec.Parsed, run : Spec.Run }
announcement_input = |n| {
	numbers : List(U64)
	numbers = (1.U64).until(n + 1).collect()
	steps = numbers.map(|i| "(expect-announcement ${i.to_str()} \"Message ${i.to_str()}\")")
	source = "(test \"announcements\" (steps\n${Str.join_with(steps, "\n")}\n(expect-announcements ${n.to_str()})))"
	parsed = Spec.parse(source) ?? crash "The announcement workload must parse"
	observed = numbers.map(|i| { step: i, lines: ["polite \"Message ${i.to_str()}\""] })
	run = { observed: observed.append({ step: n + 1, lines: ["count ${n.to_str()}"] }), failed: Err(None), skipped: Err(None), late: [], done: Bool.True }
	{ parsed, run }
}

## The workload checks each announcement and the final count.
expect {
	input = announcement_input(4096)
	input.run.observed.len() == 4097 and judge(input).is_empty()
}
