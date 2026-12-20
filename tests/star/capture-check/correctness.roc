app [target] {
	scripts: "../../../scripts/src/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import scripts.CaptureCheck
import star.Fuzz
import star.Star

target = Star.suite([comments, judgement, inventory])

comments = Fuzz.target_with({
	name: "capture-comments",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.u64, |raw, count| { raw, count }),
	test: |{ raw, count }| {
		kind = ["lost-crash", "lost-memory", "failed", "timeout", "cancelled"].get(raw.to_u64() % 5) ?? ""
		prefix = "(test \"; capture: quoted\" (steps))\n; capture: ${kind} "
		read = CaptureCheck.parse_expectations("${prefix}${count.to_str()}")
		match read {
			Ok([{ outcome, count: actual }]) if count > 0 and actual == count and CaptureCheck.name(outcome) == kind => {}
			Err(BadCaptureComment({ line: 2, .. })) if count == 0 => {}
			_ => crash "capture comment lost its outcome, count or line"
		}
		if CaptureCheck.parse_expectations("${prefix}${count.to_str()}x").is_ok() {
			crash "accepted text following the count"
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "zero", revision: "1", make: || { raw: 0, count: 0 } }),
		Fuzz.example({ name: "last-count", revision: "1", make: || { raw: 4, count: 18446744073709551615 } }),
	],
})

meta = { example: "tests/apps/workers", spec: "crash.scm", capture_path: "crash.db" }

judgement = Fuzz.target_with({
	name: "capture-judgement",
	generator: Fuzz.map2(Fuzz.list(Fuzz.u8, 32), Fuzz.u8, |rows, count| { rows, count }),
	test: |{ rows, count }| {
		violations = rows.map(
			|r| match r % 4 {
				0 => { rule: "worker", detail: "lost-crash" }
				1 => { rule: "worker", detail: "failed" }
				2 => { rule: "logs", detail: "lost-crash" }
				_ => { rule: "mount_sync", detail: "missing" }
			},
		)
		plain = CaptureCheck.judge_capture({ meta, violations, expected: [] })
		if plain != violations.map(|row| CaptureCheck.problem(meta, row)) or plain.any(|line| !line.contains(meta.capture_path)) {
			crash "lost an unanticipated violation"
		}
		n = count.to_u64() % 9
		expected = if (n == 0) [] else [{ outcome: LostCrash, count: n }]
		actual = CaptureCheck.judge_capture({ meta, violations, expected })
		matching = rows.count_if(|r| r % 4 == 0)
		expected_count = rows.len() - (if (matching < n) matching else n) + (if (matching < n) 1 else 0)
		if actual.len() != expected_count or actual.count_if(|s| s.contains("logs check")) != rows.count_if(|r| r % 4 == 2) or actual.count_if(|s| s.contains("(failed)")) != rows.count_if(|r| r % 4 == 1) {
			crash "a worker annotation consumed unrelated violations or hid a missing job"
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "healthy", revision: "1", make: || { rows: [], count: 0 } }),
		Fuzz.example({ name: "one-lost", revision: "1", make: || { rows: [0, 1, 2, 0], count: 1 } }),
	],
})

inventory = Fuzz.target_with({
	name: "capture-inventory",
	generator: Fuzz.u8,
	test: |size| {
		ran = List.repeat("", size.to_u64() % 31).map_with_index(|_, i| "spec-${i.to_str()}.db")
		found = ran.drop_first(1).concat(ran.take_first(1))
		if CaptureCheck.verify_capture_set({ ran, found }) != [] or CaptureCheck.verify_capture_set({ ran, found: found.append("extra.db") }).is_empty() {
			crash "the gate ignored an extra capture or depended on file order"
		}
		if !ran.is_empty() and CaptureCheck.verify_capture_set({ ran, found: found.drop_first(1) }).is_empty() {
			crash "the gate ignored a missing capture"
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "empty", revision: "1", make: || 0 })],
})
