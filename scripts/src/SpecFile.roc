import Spec

## A spec's file and what is said about it, without effects: the names of its
## runs, the digest that a recording keeps, and the words for its problems.
##
## `scripts/src/SpecFile.roc` is a byte-identical copy of `cli/SpecFile.roc`,
## and `check` fails when the two differ. Change this one, then copy it.
SpecFile := [].{

	## What a recording keeps to tell whether its spec has changed since: all
	## that the host is given of it, and how each count may grow, which the
	## recording also keeps. A dump or a bound that `--update` rewrites
	## is no part of that, because it changes nothing in the recording.
	digest : Spec.Parsed -> Str
	digest = |parsed| {
		given = Spec.lower_options(parsed, { out: "", failure_shot: NoFailureShot, metrics: Bool.False, recording: NoRecording }, Capture({ file: "", detail: Measurements, digest: "" }))
		growth = parsed.steps.keep_oks(
			|step| match step.op {
				ExpectGrowth(Constant(_)) => Ok("${step.number.to_str()}\tconstant")
				ExpectGrowth(Linear(_)) => Ok("${step.number.to_str()}\tlinear")
				_ => Err(NoGrowth)
			},
		)
		Crypto.SHA256.hash(Str.join_with([given].concat(growth), "\n").to_utf8()).to_hex()
	}

	## The file a run's spec is in, without the size its name may end with.
	source_file : Str -> Str
	source_file = |run|
		match sized(run) {
			Ok({ path, .. }) => path
			Err(Whole) => run
		}

	## The size a run's name ends with, or 0 for a spec that has none.
	run_size : Str -> I64
	run_size = |run| sized(run).map_ok(|named| named.size) ?? 0

	## Parse the spec that a run names, at the run's size.
	parse : Str, Str -> Try(Spec.Parsed, Spec.Problem)
	parse = |run, source|
		match sized(run) {
			Ok({ size, .. }) => Spec.parse(source).map_ok(|spec| Spec.at_size(spec, size))
			Err(Whole) => Spec.parse(source)
		}

	## A limit on growth far above what was recorded, and what to write.
	LooseLimit : { place : Str, measure : Str, to : Str, text : Str }

	loose_limit : Str -> Try(LooseLimit, [Fine])
	loose_limit = |row|
		match row.split_on("\t") {
			[_, _, "loose", step, _, _, _, count, _, _, _, growth, ceiling, to] => Ok({ place: "growth ${step}", measure: count, to, text: "the limit of ${count} at growth step ${step} is ${ceiling}, and it grew by ${growth}, so write ${to}" })
			_ => Err(Fine)
		}

	## An allocation bound far above what was counted, and what to write.
	loose_bound : Str, Spec.Held -> Str
	loose_bound = |spec, { pos, name, most, count }| SpecFile.located(spec, { pos, message: "the bound of ${name} is ${most.to_str()}, and the most counted was ${count.to_str()}, so write ${count.to_str()}" })

	## What a tab-separated row of `growth.sql` found wrong with a sized spec.
	growth_problem : Str, Str -> Try(Str, [Fine])
	growth_problem = |spec, row|
		match row.split_on("\t") {
			[_, _, "ok", ..] | [_, _, "accepted", ..] | [_, _, "loose", ..] => Err(Fine)
			[_, _, "no work", step, line, action, ..] => Ok("${spec}:${line}: ${action} did nothing at one of its sizes, so its cost says nothing (growth step ${step})")
			[_, _, "unneeded", step, line, _, _, count, ..] => Ok("${spec}:${line}: ${count} needs no limit at growth step ${step}, so remove it")
			[_, evidence, "not comparable", step, _, action, ..] => Ok("${spec}: its three recordings are not complete runs of the same steps at three sizes, at growth step ${step} (${action}; ${evidence})")
			[_, _, "over", step, line, action, _, count, small, medium, large, _, most, ..] => Ok("${spec}:${line}: ${action} should take at most ${most} ${count} for each of the size, but ${count} went ${small}, ${medium}, ${large} (growth step ${step})")
			[_, _, _, step, line, action, declared, count, small, medium, large, growth, ..] => Ok("${spec}:${line}: ${action} should be ${declared}, but ${count} went ${small}, ${medium}, ${large} (growth ${growth}, growth step ${step})")
			_ => Ok("${spec}: unexpected growth row ${Str.inspect(row)}")
		}

	## A problem as `file:line:col: message`.
	located : Str, Spec.Problem -> Str
	located = |spec, { pos, message }| "${spec}:${pos.line.to_str()}:${pos.column.to_str()}: ${message}"

	## The last lines the app wrote on standard error, to say why it stopped.
	## A signal's report is given whole, because its first lines say most.
	tail : Str -> List(Str)
	tail = |stderr| {
		lines = stderr.trim().split_on("\n").keep_if(|line| !line.is_empty())
		if lines.is_empty() {
			[]
		} else {
			signal = lines.find_first_index(|line| line.starts_with("roc-native-macos: the app stopped on signal ")) ?? lines.len()
			last = (12.U64).max(lines.len() - signal)
			["  the app's standard error ended:"].concat(lines.take_last(last).map(|line| "    ${line}"))
		}
	}

	## The specs among a directory's file names, sorted.
	names : List(Str) -> List(Str)
	names = |files| files.keep_if(|name| name.ends_with(".scm")).sort_with(compare)
}

## A run's file and its size, when its name ends with `@` and a number.
sized : Str -> Try({ path : Str, size : I64 }, [Whole])
sized = |run| {
	parts = run.drop_suffix(".scm").split_on("@")
	match parts {
		[.. as before, last] if !before.is_empty() and !last.is_empty() and last.to_utf8().all(|byte| byte >= '0' and byte <= '9') => {
			size = I64.from_str(last) ? |_| Whole
			Ok({ path: "${Str.join_with(before, "@")}.scm", size })
		}
		_ => Err(Whole)
	}
}

expect sized("tests/specs/list@1000.scm") == Ok({ path: "tests/specs/list.scm", size: 1000 })
expect ["tests/specs/list.scm", "a@b/list.scm", "list@.scm"].all(|run| SpecFile.source_file(run) == run)

expect SpecFile.growth_problem("list.scm", "complete\tevery family is complete\tok\t1\t9\t(click)\tconstant\tattr-apply\t1\t1\t2\t0.0") == Err(Fine)
expect SpecFile.growth_problem("list.scm", "complete\tevery family is complete\tgrows\t2\t9\t(click)\tconstant\tattr-apply\t10\t40\t160\t1.0\t\t") == Ok("list.scm:9: (click) should be constant, but attr-apply went 10, 40, 160 (growth 1.0, growth step 2)")
expect SpecFile.growth_problem("list.scm", "complete\tevery family is complete\tover\t2\t9\t(click)\tlinear\tmain-wake\t10\t90\t160\t1.0\t2\t") == Ok("list.scm:9: (click) should take at most 2 main-wake for each of the size, but main-wake went 10, 90, 160 (growth step 2)")
expect {
	row = |verdict| "complete\tevery family is complete\t${verdict}\t2\t9\t(click)\tconstant\tattr-apply\t10\t40\t160\t1.0\t1.7\t1.1"
	SpecFile.growth_problem("list.scm", row("loose")) == Err(Fine)
		and SpecFile.loose_limit(row("accepted")) == Err(Fine)
		and SpecFile.loose_limit(row("loose")) == Ok({ place: "growth 2", measure: "attr-apply", to: "1.1", text: "the limit of attr-apply at growth step 2 is 1.7, and it grew by 1.0, so write 1.1" })
}
expect SpecFile.loose_bound("a.scm", { pos: { line: 3, column: 40 }, name: "allocations", most: 90, count: 50 }) == "a.scm:3:40: the bound of allocations is 90, and the most counted was 50, so write 50"

compare : Str, Str -> [Before, Same, After]
compare = |a, b| compare_bytes(a.to_utf8(), b.to_utf8())

compare_bytes : List(U8), List(U8) -> [Before, Same, After]
compare_bytes = |a, b|
	match (a, b) {
		([], []) => Same
		([], _) => Before
		(_, []) => After
		([x, .. as xs], [y, .. as ys]) => if (x < y) Before else if (x > y) After else compare_bytes(xs, ys)
	}

expect SpecFile.names(["b.scm", "a.scm", "notes.txt"]) == ["a.scm", "b.scm"]

expect SpecFile.located("tests/specs/a.scm", { pos: { line: 3, column: 5 }, message: "expected one (button \"+\"), saw none" }) == "tests/specs/a.scm:3:5: expected one (button \"+\"), saw none"

## Twelve lines are the end of an ordinary failure, and a signal's report is longer.
expect {
	lines = |count| List.repeat("line", count)
	report = lines(20).append("roc-native-macos: the app stopped on signal 11 on the main thread").concat(lines(32))
	shown = |written| SpecFile.tail(Str.join_with(written, "\n")).drop_first(1)
	shown(lines(20)).len() == 12
		and shown(report).len() == 33
		and (shown(report).first() ?? "").contains("signal 11")
}

## What `--update` writes leaves the digest as it was, and a changed step, size,
## limit or growth does not.
expect {
	spec = |{ dump, most, bound }| "(test \"a\" (setup (sizes \"n\" 1 2 4)) (limits (event 1 :whole-turn ${most} :fix \"a.md\"))\n  (steps (click (button \"n\")) (expect-growth linear) (expect-dump ${dump}) (expect-allocations-at-most ${bound})))"
	digest = |source, size| Spec.parse(source).map_ok(|parsed| SpecFile.digest(Spec.at_size(parsed, size)))
	before = { dump: "_", most: "20", bound: "9" }
	ran = digest(spec(before), 1)
	ran.is_ok()
		and digest(spec({ ..before, dump: "\n\n(window :width 361 (text \"1\"))", bound: "7" }), 1) == ran
		and digest(spec({ ..before, most: "21" }), 4) != digest(spec(before), 4)
		and digest(spec(before), 2) != ran
		and digest(spec(before).replace_each("(button", "(link"), 1) != ran
		and digest(spec(before).replace_each("linear", "constant"), 1) != ran
}
