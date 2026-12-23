app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	tool: "../../../cli/test.roc",
}

import star.Fuzz
import star.Star
import tool.Spec

target = Star.suite([valid, invalid])

valid = Fuzz.target_with({
	name: "native-work-roundtrip-lowering-and-verdict",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.map2(Fuzz.u8, Fuzz.u8, |expected, actual| (expected, actual)), |counter, (expected, actual)| { counter, expected, actual }),
	test: |input| {
		if agrees(input) {
			Fuzz.keep
		} else {
			crash "Native work parsing, lowering or judgment disagreed with the reference"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty-observation", revision: "1", make: || { counter: 0, expected: 0, actual: 0 } }),
		Fuzz.example({ name: "failed-exact-and-upper-bound", revision: "1", make: || { counter: 1, expected: 1, actual: 2 } }),
	],
})

invalid = Fuzz.target_with({
	name: "invalid-native-work-clauses-are-positioned",
	generator: Fuzz.u8,
	test: |choice| {
		n = choice.to_str()
		forms = ["(unknown-${n} = 1)", "(view-create bound-${n} 1)"]
		if forms.all(positioned_error) {
			Fuzz.keep
		} else {
			crash "An unknown work counter or bound needs a positioned parse error"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "zero", revision: "1", make: || 0 }),
		Fuzz.example({ name: "three-digits", revision: "1", make: || 255 }),
	],
})

positioned_error = |form| {
	line = "  (expect-work ${form})"
	match Spec.parse("(test \"work\" (steps\n${line}))") {
		Err({ pos, .. }) => pos.line == 2 and pos.column > 3 and pos.column < line.count_utf8_bytes()
		Ok(_) => Bool.False
	}
}

agrees = |{ counter, expected, actual }| {
	index = U8.to_u64(counter) % Spec.work_counter_names.len()
	name = Spec.work_counter_names.get(index) ?? ""
	op = Spec.work_counter_from_str(name) ?? ViewCreate
	limit = U8.to_u64(expected)
	count = U8.to_u64(actual)
	rules = [AtMost, Exact, AtLeast].map(|bound| { counter: op, bound, limit })
	form = Spec.render_work(rules)
	source = "(test \"native work\" (steps (click (button \"+\")) (await-work) ${form}))"
	match Spec.parse(source) {
		Err(_) => Bool.False
		Ok(parsed) => {
			# Counts of zero are represented by an omitted observation line.
			moved = Spec.work_counter_names.keep_if(|other| other != name or count > 0)
				.map(|other| "${other} ${if (other == name) count.to_str() else "1"}")
			rows = Str.join_with(moved.map(|row| "|step ${row}\n"), "")
			run = Spec.read_run("@3 obs\n|native-work\n${rows}@done\n")
			problems = Spec.judge(parsed, run, Judged).problems
			normal = Spec.lower(parsed).split_on("\n")
			capture = Spec.lower_observed(parsed, { digest: "", file: "test.scm", out: "", metrics: Bool.False, failure_shot: NoFailureShot }).split_on("\n")
			normal_steps = normal.keep_if(|row| row.starts_with("1\t") or row.starts_with("2\t") or row.starts_with("3\t"))
			captured_steps = capture.keep_if(|row| row.starts_with("1\t") or row.starts_with("2\t") or row.starts_with("3\t"))
			failed_bounds = [(count <= limit, "<="), (count == limit, "="), (count >= limit, ">=")]
				.keep_if(|(holds, _)| !holds)
				.map(|(_, symbol)| "expected ${name} ${symbol} ${limit.to_str()}")
			matches_reference = problems.map(|problem| problem.message.split_first(" for ").map_ok(|{ before, .. }| before) ?? "") == failed_bounds
			parsed.steps.last().map_ok(|step| step.op) == Ok(ExpectWork(rules))
				and normal_steps.len() == 3 and captured_steps.len() == 3
				and normal_steps.last() == Ok("3\tmetrics") and captured_steps.last().map_ok(|row| row.starts_with("3\tmetrics\t")) == Ok(Bool.True)
				and matches_reference
				and problems.all(|p| p.message.ends_with("(moved: ${Str.join_with(moved, ", ")})"))
		}
	}
}
