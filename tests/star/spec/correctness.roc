app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	tool: "../../../cli/test.roc",
}

import star.Fuzz
import star.Star
import tool.Spec

target = Star.suite([chord_words, parse_text, locator_forms, effect_setup, read_output, lower_fields, update_from_run, report_bounds, portable_projection, screenshot_names, accessibility_forms, menu_bar_expectation, focus_forms, media_forms, announcement_forms, accepted_rules])

## Chord identity is independent of modifier order, aliases and ASCII letter case.
chord_words = Fuzz.target_with({
	name: "chord words",
	generator: Fuzz.map2(Fuzz.list(Fuzz.u8, 24), Fuzz.str, |bytes, arbitrary| { bytes, arbitrary }),
	test: |{ bytes, arbitrary }| {
		for key in ["a", "Z", "7", ".", "+", " ", "Enter", "ArrowLeft", "ñ", "🎹", "é"] {
			words = bytes.map(|byte| ["cmd", "ctrl", "shift", "opt", "alt"].get(byte.to_u64() % 5) ?? "cmd")
			spell = |mods, name| Str.join_with(mods.append(name), "+")
			input = spell(words, key)
			equivalent = spell(["shift", "cmd", "opt", "alt", "ctrl"].keep_if(|word| words.contains(word)).concat(words).map(|word| if (word == "alt") "opt" else word), if (key == "a") "A" else if (key == "Z") "z" else key)
			match Spec.SpecChord.from_str(input) {
				Ok(parsed_chord) => {
					if Spec.SpecChord.from_str(parsed_chord.to_str()) != Ok(parsed_chord) or Spec.SpecChord.from_str(equivalent) != Ok(parsed_chord) {
						crash "chord identity changed for ${Str.inspect(input)}"
					}
					if Spec.SpecChord.from_str(spell(words, "F12")) == Ok(parsed_chord) {
						crash "distinct key compared equal to ${Str.inspect(input)}"
					}
					has_opt = words.contains("opt") or words.contains("alt")
					other = if (has_opt) words.keep_if(|word| word != "alt" and word != "opt") else words.append("opt")
					if Spec.SpecChord.from_str(spell(other, key)) == Ok(parsed_chord) {
						crash "distinct modifier state compared equal to ${Str.inspect(input)}"
					}
				}
				Err(_) => crash "generated a valid chord but parsing rejected ${Str.inspect(input)}"
			}
		}
		unknown = "unknown-${arbitrary.replace_each("+", "-")}"
		if Spec.SpecChord.from_str("${unknown}+a") != Err(UnknownModifier(unknown)) {
			crash "chord parser lost the invalid modifier"
		}
		match Spec.SpecChord.from_str(arbitrary) {
			Ok(parsed_chord) if Spec.SpecChord.from_str(parsed_chord.to_str()) != Ok(parsed_chord) => crash "an arbitrary accepted chord failed its round trip"
			_ => Fuzz.keep
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "duplicate-and-alias-modifiers", revision: "1", make: || { bytes: [4, 0, 3, 0, 1, 2], arbitrary: "meta+q" } }),
		Fuzz.example({ name: "missing-key", revision: "1", make: || { bytes: [], arbitrary: "cmd+" } }),
	],
})

chord : Str -> Spec.SpecChord
chord = |text| match Spec.SpecChord.from_str(text) {
	Ok(value) => value
	Err(_) => crash "Invalid test chord ${text}."
}

## Any text produces a non-empty spec or a diagnostic at a source position.
parse_text = Fuzz.target_with({
	name: "spec-parse",
	generator: Fuzz.str,
	test: |text|
		match Spec.parse(text) {
			Ok({ steps, .. }) if !steps.is_empty() => Fuzz.keep
			Err({ pos, message }) if pos.line > 0 and pos.column > 0 and !message.is_empty() => Fuzz.keep
			_ => crash "Spec.parse returned an empty spec or an incomplete diagnostic"
		},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "unicode-and-comments", revision: "1", make: || "; )( ignored\r\n(test \"café 🎵\" (steps (choose \"\\t\\n\\\\\\\"\")))" }),
		Fuzz.example({ name: "unfinished-lists", revision: "1", make: || Str.repeat("(", 1024) }),
		Fuzz.example({ name: "closed-deep-tree", revision: "1", make: || deep_spec(deep_tree(256)) }),
		Fuzz.example({ name: "unfinished-escape", revision: "1", make: || "(test \"name\\" }),
		Fuzz.example({ name: "overflowing-integer", revision: "1", make: || "(test \"overflow\" (steps (wait 9223372036854775808)))" }),
		Fuzz.example({ name: "trailing-form", revision: "1", make: || "(demo \"x\" (steps (reload))) (reload)" }),
	],
})

## Each kind's valid forms round-trip, including when either side of within
## is itself a within. Invalid targets report both their position and usage.
locator_forms = Fuzz.target_with({
	name: "spec-locators",
	generator: Fuzz.map2(Fuzz.str, Fuzz.u64, |label, index| { label, index }),
	test: |{ label, index }| {
		text = quote(label.replace_each("\r", "\n"))
		name = quote("Label ${label.replace_each("\r", "\n")}\n\"\\")
		# An index of zero belongs to the invalid forms below. Exercise the
		# first positive index as well when the generated input is zero.
		k = if (index == 0) "1" else index.to_str()
		for kind in Spec.locator_names {
			(valid, invalid) = match kind {
				"within" => (["(within (dropdown 1) (slider))"], [])
				"button" | "checkbox" | "text" | "editable-text" => (["(${kind} ${text})", "(${kind} ${text} ${k})"], ["0", "${text} 0"])
				"text-field" | "text-area" => (["(${kind})", "(${kind} ${name})"], ["0", "\"\""])
				"list-row" | "outline-row" | "tile" => (["(${kind} ${text})", "(${kind} ${k})"], ["0", "-1", "1.5"])
				"hover-target" | "split" => (["(${kind} ${k})"], ["", "0", "-1", "1.5", name])
				"sheet" => (["(sheet)", "(sheet ${text})"], ["0", k, "${text} 1"])
				"status-bar" | "toolbar-search" => (["(${kind})"], ["0", k, text])
				"surface" | "alert" | "toolbar-item" | "menu-button" | "status-item" | "window" => (["(${kind} ${text})"], ["", "0", "${text} 1"])
				"disclosure" | "group-box" | "link" | "image" | "file-button" | "secure-field" | "search-field" | "combo-box" | "token-field" | "popover" | "color-well" | "dropdown" | "segmented" | "switch" | "radio-group" | "slider" | "stepper" | "level" | "date-picker" | "time-picker" | "progress" | "spinner" | "list" | "outline" | "tiles" => (["(${kind})", "(${kind} ${k})", "(${kind} ${name})"], ["0", "-1", "1.5", "\"\""])
				_ => (["(${kind})", "(${kind} ${k})"], ["0", "-1", "1.5", name])
			}
			for form in valid {
				for source in [form, "(within ${form} (within (list 2) ${form}))", "(within (within (drop-zone 1) ${form}) (progress))"] {
					match parse_locator(source) {
						Ok(loc) if parse_locator(Spec.show_loc(loc)) == Ok(loc) => {}
						_ => crash "locator failed its round trip: ${source}"
					}
				}
			}
			for args in invalid {
				form = "(${kind} ${args})"
				# A missing argument points at the kind itself in column 20.
				# A present but invalid argument must point beyond it.
				match parse_locator(form) {
					Err({ pos, message }) if pos.line == 2 and (if (args.is_empty()) pos.column == 20 else if (args == "\"\"") pos.column == 21 + kind.to_utf8().len() else pos.column >= 21) and message.contains("(${kind}") => {}
					_ => crash "invalid locator did not report the accepted forms: ${form}"
				}
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "escaped-label", revision: "1", make: || { label: "café 🎵\n\t\"\\", index: 1 } }),
		Fuzz.example({ name: "zero-index", revision: "1", make: || { label: "café 🎵\n\t\"\\", index: 0 } }),
		Fuzz.example({ name: "largest-index", revision: "1", make: || { label: "", index: 18446744073709551615 } }),
	],
})

parse_locator : Str -> Try(Spec.Loc, Spec.Problem)
parse_locator = |source|
	match Spec.parse("(test \"locators\" (steps\n  (expect-visible ${source})))")? {
		{ steps: [{ op: ExpectVisible(loc), .. }], .. } => Ok(loc)
		_ => crash "expected one locator expectation"
	}

## Every live mode and ordered session seed lowers to its own protocol fields.
effect_setup = Fuzz.target_with({
	name: "spec-effect-setup",
	generator: Fuzz.map2(Fuzz.str, Fuzz.str, |key, value| { key, value }),
	test: |{ key, value }| {
		k = key.replace_each("\r", "\n")
		v = value.replace_each("\r", "\n")
		for (form, row) in [("(live-effects)", "0\tlive"), ("(live-effects http)", "0\tlive\thttp"), ("(live-effects time)", "0\tlive\ttime")] {
			source = "(test \"effects\" (setup ${form} (session-storage ${quote(k)} \"old\") (session-storage ${quote(k)} ${quote(v)})) (steps (advance-time 0)))"
			expected = "roc-spec 1\n0\ttime\t0\n0\tsession-storage\t${escape_field(k)}\told\n0\tsession-storage\t${escape_field(k)}\t${escape_field(v)}\n${row}\n1\tadvance-time\t0\n"
			if Spec.parse(source).map_ok(Spec.lower) != Ok(expected) {
				crash "Spec.parse and Spec.lower changed an effect setup record"
			}
		}
		for form in ["(live-effects unknown)", "(live-effects time http)"] {
			match Spec.parse("(test \"effects\" (setup ${form}) (steps (advance-time 1)))") {
				Err({ message, .. }) if message.contains("http") and message.contains("time") => {}
				_ => crash "Expected a diagnostic naming both live effect kinds"
			}
		}
		for ms in ["-1", "9223372036854775808"] {
			if Spec.parse("(test \"effects\" (steps (advance-time ${ms})))").is_ok() {
				crash "Spec.parse accepted an advance-time delay outside the signed 64-bit range"
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "session-escapes", revision: "1", make: || { key: "clé\t\n", value: "🎵\n\\\t" } })],
})

## Arbitrary host output is readable, and only a full @done line completes a run.
read_output = Fuzz.target_with({
	name: "spec-read-run",
	generator: Fuzz.str,
	test: |text| {
		run = Spec.read_run(text)
		if run.done == text.split_on("\n").contains("@done") {
			Fuzz.keep
		} else {
			crash "Spec.read_run misread the completion marker"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "typed-records-and-app-output", revision: "1", make: || host_output }),
		Fuzz.example({ name: "lookalike-markers", revision: "1", make: || "\t@done\n@done \napp: @done\n|@done\n@-1 obs\n@18446744073709551616 fail overflow\n" }),
		Fuzz.example({ name: "empty-output", revision: "1", make: || "" }),
	],
})

host_output : Str
host_output = "|no record yet\n@4 obs\n|first\napp output 🎵\n||second\n@oops obs\n|discard\n@2 obs\n|\n@3 fail could not open\n|a reason\n@5 skip unavailable\n@late\n|step file-read 1\n@done\n"

## Malformed markers end the current record, and payload is kept on its own record.
expect Spec.read_run(host_output) == {
	observed: [{ step: 4, lines: ["first", "|second"] }, { step: 2, lines: [""] }],
	failed: Ok({ step: 3, cause: Refused, message: "could not open", lines: ["a reason"] }),
	skipped: Ok({ step: 5, why: "unavailable" }),
	late: ["step file-read 1"],
	done: Bool.True,
}

## A quoted choice remains one protocol field and decodes back to its original text.
lower_fields = Fuzz.target_with({
	name: "spec-lower-fields",
	generator: Fuzz.str,
	test: |text| {
		# The spec grammar represents LF with an escape and rejects literal CR.
		field = text.replace_each("\r", "\n")
		source = "(test \"choose\" (steps (choose ${quote(field)})))"
		match Spec.parse(source).map_ok(Spec.lower).map_ok(|wire| wire.split_on("\n")) {
			Ok(["roc-spec 1", "0\ttime\t0", row, ""]) =>
				match row.split_on("\t") {
					["1", "choose", encoded] if decode_field(encoded) == Ok(field) => Fuzz.keep
					_ => crash "Spec.lower did not preserve the choice as one field"
				}
			_ => crash "Spec.lower changed the number of protocol lines"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "tab", revision: "1", make: || "\t" }),
		Fuzz.example({ name: "newline", revision: "1", make: || "\n" }),
		Fuzz.example({ name: "adjacent-escapes", revision: "1", make: || "é🎵\t\n\\n\\t\\" }),
		Fuzz.example({ name: "empty-field", revision: "1", make: || "" }),
	],
})

## A screenshot's path bytes survive quoting and distinct names cannot alias.
screenshot_names = Fuzz.target_with({
	name: "spec-screenshot-names",
	generator: Fuzz.map2(Fuzz.str, Fuzz.u64_in(0, 64), |text, length| { text, length }),
	test: |{ text, length }| {
		name = text.replace_each("\r", "\n")
		match (Spec.ShotName.from_str(name), Spec.ShotName.from_quote(name)) {
			(Ok(raw), Ok(quoted)) => {
				bytes = name.to_utf8()
				safe = bytes.all(|b| (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '-' or b == '_')
				folded = Str.from_utf8_lossy(bytes.map(|b| if (b >= 'A' and b <= 'Z') b + 32 else b))
				if raw != quoted or !safe or folded == "failure" or bytes.is_empty() or bytes.len() > 64 or Spec.ShotName.to_str(raw) != name or Spec.ShotName.to_inspect(raw) != "ShotName(${name})" {
					crash "ShotName accepted unsafe bytes or changed its spelling"
				}
			}
			(Err(_), Err(BadQuotedBytes(found))) if found == name => {}
			_ => crash "ShotName constructors disagreed"
		}
		valid = "A".concat(Str.repeat("z", length % 64))
		step = "(screenshot ${quote(valid)})"
		if Spec.parse("(test \"single\" (steps ${step}))").is_err() {
			crash "Spec.parse rejected a valid screenshot name"
		}
		mixed_case = valid.replace_each("A", "a")
		for repeated in [valid, mixed_case] {
			match Spec.parse("(test \"duplicate\" (steps ${step} (screenshot ${quote(repeated)})))") {
				Err({ message, .. }) if message.contains("duplicate screenshot name") => {}
				_ => crash "Spec.parse accepted two screenshots that name the same file"
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "last-valid-length", revision: "1", make: || { text: Str.repeat("X", 64), length: 63 } }),
		Fuzz.example({ name: "reserved", revision: "1", make: || { text: "Failure", length: 0 } }),
		Fuzz.example({ name: "unsafe-characters", revision: "1", make: || { text: "../x\\\u(0000)", length: 3 } }),
	],
})

## Write a Roc string as one quoted field in the spec grammar.
quote : Str -> Str
quote = |text| {
	body = text.replace_each("\\", "\\\\").replace_each("\"", "\\\"").replace_each("\n", "\\n").replace_each("\t", "\\t")
	"\"${body}\""
}

## Decode a field from the host protocol and refuse incomplete or unknown escapes.
decode_field : Str -> Try(Str, [BadEscape])
decode_field = |encoded| {
	var $bytes = []
	var $escaping = Bool.False
	for byte in encoded.to_utf8() {
		if $escaping {
			$bytes = $bytes.append(
				match byte {
					'n' => '\n'
					't' => '\t'
					'\\' => '\\'
					_ => return Err(BadEscape)
				},
			)
			$escaping = Bool.False
		} else if byte == '\\' {
			$escaping = Bool.True
		} else {
			$bytes = $bytes.append(byte)
		}
	}
	if $escaping {
		Err(BadEscape)
	} else {
		Str.from_utf8($bytes).map_err(|_| BadEscape)
	}
}

## Refresh a stale dump and a loose bound from completed host output while preserving the other source text.
update_from_run = Fuzz.target_with({
	name: "spec-update-from-run",
	generator: Fuzz.map2(Fuzz.str, Fuzz.u64_in(0, 89), |text, allocations| { text, allocations }),
	test: |{ text, allocations }| {
		label = quote(text.replace_each("\r", "\n"))
		actual = 100 + allocations % 90
		prefix = "(test ${label}\n  (steps\n    (expect-dump "
		suffix = ") ; keep this comment\n    (mark-metrics)\n    (expect-allocations-at-most "
		stale = "(window ; unmatched ) and \" are comment text\n      (text \"stale\"))"
		observed = "; leading\n|(window\n|  (vstack (text ${label}))) ; trailing"
		source = "${prefix}${stale}${suffix}+90)))\n"
		run = Spec.read_run("@1 obs\n|${observed}\n@2 obs\n|heap allocations 100\n@3 obs\n|heap allocations ${actual.to_str()}\n@done\n")
		match Spec.parse(source) {
			Ok(parsed) => {
				updated = Spec.update(source, parsed, run, Judged)
				counted = actual - 100
				bound = if (90 > counted * 2) counted.to_str() else "+90"
				expected_end = "${suffix}${bound})))\n"
				if updated.starts_with(prefix) and updated.ends_with(expected_end) and Spec.parse(updated).map_ok(|p| Spec.judge(p, run, Judged).problems) == Ok([]) {
					Fuzz.keep
				} else {
					crash "Spec.update did not record a dump and allocation bound that pass judging"
				}
			}
			Err(problem) => crash problem.message
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "multibyte-and-escaped-label", revision: "1", make: || { text: "café 🎵 (\"\\)\n\t", allocations: 0 } }),
		Fuzz.example({ name: "below-the-bound", revision: "1", make: || { text: "", allocations: 89 } }),
		Fuzz.example({ name: "half-the-bound", revision: "1", make: || { text: "", allocations: 45 } }),
		Fuzz.example({ name: "below-half-the-bound", revision: "1", make: || { text: "", allocations: 44 } }),
	],
})

## Reporting heap bounds keeps the same failures for work counters and live allocations.
report_bounds = Fuzz.target_with({
	name: "spec-report-bounds",
	generator: Fuzz.map2(Fuzz.u64_in(0, 40), Fuzz.u64_in(0, 1), |allocations, turns| { allocations, turns }),
	test: |{ allocations, turns }| {
		source = "(test \"bounds\" (steps (expect-allocations-at-most 20) (expect-metric-delta-at-most turns 0) (expect-no-new-live-allocations)))"
		work = "1f000000${Str.repeat("0000000000000000", 30)}0${turns.to_str()}00000000000000"
		run = Spec.read_run("@1 obs\n|heap allocations ${allocations.to_str()}\n@2 obs\n|work ${work}\n@3 obs\n|heap allocations ${allocations.to_str()}\n@done\n")
		match Spec.parse(source) {
			Ok(parsed) => {
				judged = Spec.judge(parsed, run, Judged)
				reported = Spec.judge(parsed, run, Reported(Dev))
				if reported.reported.len() == 1 and reported.problems == judged.problems.drop_if(|problem| reported.reported.any(|bound| bound.pos == problem.pos)) {
					Fuzz.keep
				} else {
					crash "Spec.judge changed failures outside the reported allocation bound"
				}
			}
			Err(problem) => crash problem.message
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "over-the-bound", revision: "1", make: || { allocations: 21, turns: 1 } }),
		Fuzz.example({ name: "at-the-bound", revision: "1", make: || { allocations: 20, turns: 0 } }),
	],
})

## Judging finds observations by step, keeps the first of any duplicates, and reports a missing one.
expect {
	source = "(test \"judge\" (steps (expect-visible (button \"A\")) (expect-visible (button \"B\")) (expect-visible (button \"C\"))))"
	run = Spec.read_run("@18446744073709551615 obs\n|count 0\n@2 obs\n|count 1\n@0 obs\n|count 0\n@1 obs\n|count 1\n@2 obs\n|count 0\n@done\n")
	Spec.parse(source).map_ok(|p| Spec.judge(p, run, Judged).problems.map(|problem| problem.message))
		== Ok(["expected an observation of this step, saw none: the host printed nothing for it"])
}

## Updating replaces the whole tree even when a comment contains parentheses, and consumes a signed bound.
expect {
	source = "(test \"x\" (steps (expect-dump (window ; )\n  (text \"old\")))\n  (expect-allocations-at-most +90))) ; keep\n"
	run = Spec.read_run("@1 obs\n|(window (text \"new\"))\n@2 obs\n|heap allocations 5\n@done\n")
	Spec.parse(source).map_ok(|p| Spec.update(source, p, run, Judged))
		== Ok("(test \"x\" (steps (expect-dump (window (text \"new\")))\n  (expect-allocations-at-most 5))) ; keep\n")
}

deep_tree : U64 -> Str
deep_tree = |rows| "(window ${Str.repeat("(row ", rows)}(text \"leaf\")${Str.repeat(")", rows)})"

deep_spec : Str -> Str
deep_spec = |tree| "(test \"deep\" (steps (expect-dump ${tree})))"

## Excess nesting reports the position of the 129th open list, even in unfinished input.
expect {
	source = "; comment (\n  ".concat(Str.repeat("(", 100_000))
	Spec.parse(source) == Err({ pos: { line: 2, column: 131 }, message: "lists may nest at most 128 levels" })
}

## Parsing and comparing a tree at the limit works, and a deeper host dump is diagnosed.
expect {
	tree = deep_tree(123)
	at_limit = Spec.read_run("@1 obs\n|${tree}\n@done\n")
	too_deep = Spec.read_run("@1 obs\n|${deep_tree(256)}\n@done\n")
	match Spec.parse(deep_spec(tree)) {
		Ok(parsed) =>
			Spec.judge(parsed, at_limit, Judged).problems.is_empty()
				and match Spec.judge(parsed, too_deep, Judged).problems {
					[{ message, .. }] => message.starts_with("expected a view tree, saw something unreadable (lists may nest at most 128 levels)")
					_ => Bool.False
				}
		Err(_) => Bool.False
	}
}

## Updating records an in-limit dump and skips one too deep to fit inside the spec.
expect {
	source = deep_spec("(window)")
	tree = deep_tree(123)
	fits = Spec.read_run("@1 obs\n|${tree}\n@done\n")
	over_limit = Spec.read_run("@1 obs\n|${deep_tree(124)}\n@done\n")
	match Spec.parse(source) {
		Ok(parsed) => Spec.update(source, parsed, fits, Judged) == deep_spec(tree) and Spec.update(source, parsed, over_limit, Judged) == source
		Err(_) => Bool.False
	}
}

## Long, shallow argument lists retain their ordered pairs and final stub values.
expect {
	count = 8192
	source = "(test \"wide\" (steps (expect-workers ${Str.repeat(":answered 1 ", count)}:answered 2) (expect-request 1 ${Str.repeat(":timeout 1 ", count)}:timeout 2) (expect-audio-status ${Str.repeat(":position 1 ", count)}:position 2) (stub-http \"test\" ${Str.repeat(":status 200 ", count)}:status 201)))"
	match Spec.parse(source) {
		Ok({ steps: [{ op: ExpectWorkers(workers), .. }, { op: ExpectRequest(_, request), .. }, { op: ExpectAudioStatus(audio), .. }, { op: StubHttp({ status, .. }), .. }], .. }) =>
			workers.len() == count + 1 and workers.last() == Ok({ field: "answered", count: 2 })
				and request.len() == count + 1 and request.last() == Ok({ field: "timeout", value: "2" })
				and audio.len() == count + 1 and audio.last() == Ok({ field: "position", value: "2" })
				and status == 201
		_ => Bool.False
	}
}

## Locator messages handle long flattened paths and keep the final nth selector.
expect {
	outer = { kind: "button", target: Named("X") }
	locator = List.repeat(outer, 8192).append({ kind: "button", target: NamedNth("X", 2) })
	Spec.show_loc(locator) == "${Str.repeat("(within (button \"X\") ", 8192)}(button \"X\" 2)${Str.repeat(")", 8192)}"
}

## Request lines before an effect are ignored. First declarations and field values win, with repeated values shown in order.
expect {
	source = "(test \"requests\" (steps (expect-request 7 :url \"/first\") (expect-request 7 :url \"/wanted\")))"
	lines = "|request 7 url /too-early\n|effect 7 http pending 0\n|request 7 url /first\n|effect 7 timer pending 200\n|request 2 url /other-effect\n|request 7 url /later\n"
	run = Spec.read_run("@1 obs\n${lines}@2 obs\n${lines}@done\n")
	Spec.parse(source).map_ok(|parsed| Spec.judge(parsed, run, Judged).problems.map(|problem| problem.message))
		== Ok(["expected request #7 to have :url \"/wanted\", saw :url \"/first\" :url \"/later\""])
}

## A trailing observation comment cannot hide the spec's closing delimiters.
expect {
	source = "(test \"x\" (steps (expect-dump (window))))"
	run = Spec.read_run("@1 obs\n|(window) ; trailing\n@done\n")
	Spec.parse(source).map_ok(|parsed| Spec.update(source, parsed, run, Judged)) == Ok(source)
}

## Updating keeps internal comments, whitespace and escaped strings in the observed expression.
expect {
	source = "(test \"x\" (steps\n  (expect-dump _)\n  (reload)))\n"
	run = Spec.read_run("@1 obs\n| ; outside\n| (window ; internal (\"\n|    (vstack (text \"café ; \\\" ( )\")  ))  ; outside too\n| ; after\n@done\n")
	expected = "(test \"x\" (steps\n  (expect-dump (window ; internal (\"\n                   (vstack (text \"café ; \\\" ( )\")  )))\n  (reload)))\n"
	Spec.parse(source).map_ok(|parsed| Spec.update(source, parsed, run, Judged)) == Ok(expected)
		and Spec.parse(expected).map_ok(|parsed| Spec.judge(parsed, run, Judged).problems) == Ok([])
}

## A portable run has only its kept actions and observations, in their original order.
portable_projection = Fuzz.target_with({
	name: "spec-portable",
	generator: Fuzz.map2(Fuzz.str, Fuzz.u64_in(0, 40), |text, allocations| { text, allocations }),
	test: |{ text, allocations }| {
		label = quote(text.replace_each("\r", "\n"))
		choice = "(choose ${label})"
		actual = (allocations % 41).to_str()
		replay = "${choice} (expect-text (text-field) ${label}) (reload)"
		source = "(test \"portable\" (steps (mark-metrics) ${replay} (expect-allocations-at-most ${actual})))"
		parser = |body| match Spec.parse(body) {
			Ok(parsed) => parsed
			Err(problem) => crash problem.message
		}
		parsed = parser(source)
		expected = parser("(test \"portable\" (steps ${replay}))")
		mark = "|heap allocations 0\n"
		observed = "|count 1\n|text ${escape_field(text.replace_each("\r", "\n"))}\n"
		original_run = Spec.read_run("@1 obs\n${mark}@3 obs\n${observed}@5 obs\n|heap allocations ${actual}\n@done\n")
		projected_run = Spec.read_run("@3 obs\n${observed}@done\n")
		match Spec.portable(parsed) {
			Ok(portable) => {
				steps = Spec.lower(portable)
				if Spec.portable(portable) == Ok(portable) and portable.steps.map(|step| step.op) == expected.steps.map(|step| step.op) and !steps.contains("\tmetrics") and !steps.contains("\trequire-") and Spec.judge(parsed, original_run, Judged).problems.is_empty() and Spec.judge(portable, original_run, Judged).problems.is_empty() and Spec.judge(portable, projected_run, Judged).problems.is_empty() {
					Fuzz.keep
				} else {
					crash "Spec.portable changed an action or equality observation, kept a measurement, or was not idempotent"
				}
			}
			Err(Unportable(why)) => crash why
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "escaped-text-with-bound", revision: "1", make: || { text: "café 🎵\t\n\\", allocations: 17 } }),
		Fuzz.example({ name: "empty-text-with-bound", revision: "1", make: || { text: "", allocations: 0 } }),
	],
})

escape_field : Str -> Str
escape_field = |text| text.replace_each("\\", "\\\\").replace_each("\t", "\\t").replace_each("\n", "\\n")

## Accessibility observations preserve names through parsing and printing,
## locate a changed attribute by its tree path, and reject malformed forms.
accessibility_forms = Fuzz.target_with({
	name: "accessibility-forms",
	generator: Fuzz.list(Fuzz.list(Fuzz.u8, 32), 31),
	test: |names| {
		children = names.map(
			|bytes| {
				name = byte_characters(bytes)
				{ ..accessible_node("group", name), children: [accessible_node("static-text", name)] }
			},
		)
		direction = match names.len() % 3 {
			0 => Unsorted
			1 => Ascending
			_ => Descending
		}
		button = { ..accessible_node("button", "Check"), sort: direction }
		tree = { ..accessible_node("window", "App"), children: [button].concat(children) }
		changed = { ..tree, children: [{ ..button, enabled: Disabled }].concat(children) }
		form = Spec.render_accessibility(tree)
		if Spec.parse_accessibility(form) != Ok(tree) or Spec.judge_accessibility(tree, tree) != Ok({}) {
			crash "An accessibility tree did not survive printing or comparison"
		}
		match Spec.judge_accessibility(tree, changed) {
			Err({ message, .. }) if message.contains("window/button#1") => {}
			_ => crash "The accessibility mismatch lost the path to its changed button"
		}
		bad = "(window (button :enabled maybe) ${form})"
		match Spec.parse_accessibility(bad) {
			Err({ pos, .. }) if pos.line == 1 and pos.column >= 9 and pos.column < 32 => Fuzz.keep
			_ => crash "The malformed accessibility node lost its source position"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "all-byte-values", revision: "1", make: || [all_bytes({})] }),
	],
})

## Preserve each possible byte as its corresponding Unicode code point.
byte_characters : List(U8) -> Str
byte_characters = |bytes| Str.from_utf8_lossy(bytes.join_map(|byte| if (byte < 128) [byte] else [192 + byte // 64, 128 + byte % 64]))

accessible_node : Str, Str -> Spec.AccessibilityNode
accessible_node = |role, name| {
	role: Role(role),
	name: Named(name),
	value: NoValue,
	help: NoHelp,
	enabled: Enabled,
	selected: Unselected,
	focused: Unfocused,
	sort: Unsorted,
	rows: NotTable,
	children: [],
	truncated: Complete,
}

all_bytes : {} -> List(U8)
all_bytes = |{}| {
	var $i = 0.U16
	var $out = []
	while $i < 256 {
		$out = $out.append($i.to_u8_wrap())
		$i = $i + 1
	}
	$out
}

## The typed menu bar round-trips through canonical text, update and judgment.
## A change to one field is reported even when it is surrounded by generated menus.
menu_bar_expectation = Fuzz.target_with({
	name: "menu-bar expectation",
	generator: Fuzz.map2(Fuzz.str, Fuzz.list(Fuzz.list(Fuzz.u8, 12), 7), |title, menus| { title, menus }),
	test: |{ title, menus }| {
		probe = { title: "Copy", key: Key(chord("cmd+c")), enabled: Enabled, checked: Unchecked }
		others = menus.map(
			|bytes| {
				label = "${title}${byte_characters(bytes)}\"\\\n"
				items = bytes.map(|byte| generated_menu_item(label, byte))
				depth = (bytes.first() ?? 0) % 4
				Menu({ title: label, items: nested_menu_items(label, depth, items) })
			},
		)
		bar_with = |item| [Menu({ title, items: [Item(item)] })].concat(others)
		bar = bar_with(probe)
		tree = Spec.canonical_menu_bar(bar)
		recording = parse_menu_spec("_")
		run = menu_run(tree)
		updated = Spec.update("(test \"menus\" (steps (expect-menu-bar _)))", recording, run, Judged)
		match (parse_menu_spec(tree).steps, Spec.parse(updated)) {
			([{ op: ExpectMenuBar({ tree: Expected(parsed), .. }), .. }], Ok(spec)) if parsed == bar => {
				if !Spec.judge(spec, run, Judged).problems.is_empty() {
					crash "Updating the menu bar did not produce a passing expectation"
				}
				for changed in [
					{ ..probe, title: "Paste" },
					{ ..probe, key: Key(chord("ctrl+c")) },
					{ ..probe, enabled: Disabled },
					{ ..probe, checked: Checked },
				] {
					other = menu_run(Spec.canonical_menu_bar(bar_with(changed)))
					if Spec.judge(spec, other, Judged).problems.is_empty() {
						crash "A changed menu item passed judgment"
					}
				}
			}
			_ => crash "The canonical menu bar did not round-trip or update"
		}
		too_deep = Str.repeat("(menu \"Sub\" ", 17).concat("(item \"Copy\")").concat(Str.repeat(")", 17))
		for bad in [too_deep, "(item \"Copy\" :other #t)", "(item \"Copy\" :key \"meta+c\")"] {
			bad_tree = "(menu-bar (menu \"Root\" ${bad}))"
			if Spec.parse("(test \"menus\" (steps (expect-menu-bar ${bad_tree})))").is_ok() {
				crash "A malformed menu bar parsed as a valid tree"
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "escaped-nested-and-keyless", revision: "1", make: || { title: "café \"\\\n", menus: [[3, 2, 1, 0], [2]] } }),
	],
})

generated_menu_item : Str, U8 -> Spec.MenuNode
generated_menu_item = |label, byte|
	match byte % 4 {
		0 => Separator
		1 => Item({ title: label, key: NoKey, enabled: Enabled, checked: NotCheckable })
		2 => Item({ title: label, key: Key(chord("cmd+opt+h")), enabled: Disabled, checked: Checked })
		_ => Item({ title: label, key: Key(chord("shift+Enter")), enabled: Enabled, checked: Unchecked })
	}

nested_menu_items : Str, U8, List(Spec.MenuNode) -> List(Spec.MenuNode)
nested_menu_items = |title, depth, items|
	if depth == 0 {
		items
	} else {
		[Separator, Menu({ title, items: nested_menu_items(title, depth - 1, items) })]
	}

parse_menu_spec : Str -> Spec.Parsed
parse_menu_spec = |tree|
	match Spec.parse("(test \"menus\" (steps (expect-menu-bar ${tree})))") {
		Ok(parsed) => parsed
		Err(problem) => crash problem.message
	}

menu_run : Str -> Spec.Run
menu_run = |tree| Spec.read_run("@1 obs\n|${tree}\n@done\n")

## Focus, focused expectations and ordered lists all preserve generated locators.
focus_forms = Fuzz.target_with({
	name: "focus-forms",
	generator: Fuzz.list(Fuzz.list(Fuzz.u8, 24), 31),
	test: |names| {
		locators = [parse_focus_locator("(text-area)")].concat(
			names.map(
				|bytes| parse_focus_locator("(within (list-row 2) (button ${quote(byte_characters(bytes).replace_each("\r", "\n"))}))"),
			),
		)
		forms = locators.map(Spec.show_loc)
		selected = forms.first() ?? "(text-area)"
		source = "(test \"focus\" (steps (focus ${selected}) (expect-focused ${selected}) (expect-tab-order ${Str.join_with(forms, " ")})))"
		match Spec.parse(source) {
			Ok({ steps: [{ op: Focus(first), .. }, { op: ExpectFocused(second), .. }, { op: ExpectTabOrder(order), .. }], .. })
			if first == second and order == locators => {}
			_ => crash "The focus forms did not survive printing and parsing."
		}
		match Spec.parse("(test \"focus\" (steps\n    (expect-tab-order)))") {
			Err({ pos, .. }) if pos == { line: 2, column: 5 } => Fuzz.keep
			_ => crash "An empty Tab order lost its source position."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "escaped-and-scoped", revision: "1", make: || [[0, 9, 10, 13, 22, 32, 34, 92, 129]] }),
		Fuzz.example({ name: "only-one-locator", revision: "1", make: || [] }),
	],
})

parse_focus_locator : Str -> Spec.Loc
parse_focus_locator = |source|
	match parse_locator(source) {
		Ok(locator) => locator
		Err(problem) => crash problem.message
	}

## The same query survives quoting in setup and steps, then wire escaping.
media_forms = Fuzz.target_with({
	name: "media-forms",
	generator: Fuzz.map2(Fuzz.list(Fuzz.u8, 100), Fuzz.u64, |bytes, value| { bytes, value }),
	test: |{ bytes, value }| {
		query = "(${byte_characters(bytes).replace_each("\r", "\n")})"
		printed = quote(query)
		flags = if (value % 2 == 0) (Bool.True, "true", Bool.False, "false") else (Bool.False, "false", Bool.True, "true")
		(initial, initial_text, changed, changed_text) = flags
		count = value.to_i64_wrap().max(0)
		source = "(test \"media\" (setup (initial-media ${printed} ${initial_text})) (steps (set-media ${printed} ${changed_text}) (expect-media-subscriptions ${printed} ${count.to_str()})))"
		wire_query = escape_field(query)
		wire = "roc-spec 1\n0\ttime\t0\n0\tinitial-media\t${wire_query}\t${initial_text}\n1\tset-media\t${wire_query}\t${changed_text}\n2\tmedia-subscriptions\t${wire_query}\n"
		match Spec.parse(source) {
			Ok(parsed) => {
				ops = parsed.steps.map(|step| step.op)
				if parsed.setup.media != [(query, initial)] or ops != [SetMedia(query, changed), ExpectMediaSubscriptions(query, count)] or Spec.lower(parsed) != wire {
					crash "The media forms changed their query, value or count."
				}
			}
			Err(problem) => crash problem.message
		}
		for bad in ["", Str.repeat("é", 129)] {
			for (prefix, suffix) in [
				("(test \"bad\" (setup\n (initial-media", " true)) (steps (reload)))"),
				("(test \"bad\" (steps\n (set-media", " true)))"),
				("(test \"bad\" (steps\n (expect-media-subscriptions", " 0)))"),
			] {
				match Spec.parse("${prefix} ${quote(bad)}${suffix}") {
					Err({ pos, message }) if pos.line == 2 and pos.column > 2 and message.contains("1 to 256 UTF-8 bytes") => {}
					_ => crash "An invalid media query lost its byte limit or source position."
				}
			}
		}
		match Spec.parse("(test \"duplicate\" (setup (initial-media ${printed} true)\n (initial-media ${printed} false)) (steps (reload)))") {
			Err({ pos, message }) if pos == { line: 2, column: 17 } and message.contains("only once") => Fuzz.keep
			_ => crash "A duplicate initial-media query lost its source position."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "escaped-query", revision: "1", make: || { bytes: [0, 9, 10, 13, 34, 92, 129], value: 2 } }),
		Fuzz.example({ name: "false-at-boot", revision: "1", make: || { bytes: [], value: 1 } }),
	],
})

## Announcements preserve arbitrary UTF-8 and compare the priority as well as the message.
announcement_forms = Fuzz.target_with({
	name: "announcement-forms",
	generator: Fuzz.map2(Fuzz.str, Fuzz.u8, |text, byte| { text, urgent: byte % 2 == 1 }),
	test: |{ text, urgent }| {
		encoded = quote(text).replace_each("\r", "\\r")
		priority : Spec.Politeness
		priority = if (urgent) Assertive else Polite
		word = if (urgent) "assertive" else "polite"
		other = if (urgent) "polite" else "assertive"
		source = "(test \"announcements\" (steps (expect-announcement 1 ${encoded} :politeness ${word}) (expect-announcements 1)))"
		match Spec.parse(source) {
			Ok(parsed) => {
				wanted = [ExpectAnnouncement(1, text, priority), ExpectAnnouncements(1)]
				run = |line, count| Spec.read_run("@1 obs\n|${line}\n@2 obs\n|count ${count}\n@done\n")
				got = "${word} ${quote(text)}"
				if parsed.steps.map(|step| step.op) != wanted or !Spec.judge(parsed, run(got, "1"), Judged).problems.is_empty() {
					crash "An announcement did not round-trip and pass judgment"
				}
				if Spec.judge(parsed, run("${other} ${quote(text)}", "2"), Judged).problems.len() != 2 {
					crash "The wrong announcement priority or count passed judgment"
				}
			}
			Err(problem) => crash problem.message
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "quoted-multiline-utf8", revision: "1", make: || { text: "🎵 \"Prêt\"\r\n\t\\", urgent: Bool.True } }),
	],
})

## Only a recording is told what the spec accepts, and it is told all of it.
accepted_rules = Fuzz.target_with({
	name: "accepted-rules",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.u64, |raw, count| { raw, count }),
	test: |{ raw, count }| {
		pick = |names| names.get(raw.to_u64() % names.len()) ?? ""
		outcome = pick(Spec.job_outcomes)
		growth = count % 2 == 1
		number = (1 + count % 1000).to_str()
		(place, measure) = if (growth) ("growth ${number}", pick(Spec.growth_measures)) else ("${pick(Spec.limit_places)} ${number}", pick(Spec.limit_measures))
		(setup, last) = if (growth) ("(setup (sizes \"n\" 1 4 16)) ", " (expect-growth linear)") else ("", "")
		most = 11 + count % 500
		source = |ceiling, comment| "(test \"rules\"\n${comment}${setup}(limits (${place} :${measure} ${ceiling} :fix \"plans/a/b.md\")) (expect-jobs :${outcome} ${number}) (steps (wait 1)${last}))"
		match Spec.parse(source(most.to_str(), "")) {
			Ok(parsed) => {
				sent = Spec.lower_observed(parsed, { digest: "", out: "", failure_shot: NoFailureShot, metrics: Bool.False, file: "rules.scm" })
				rules = "0\tlimit\t${place}\t${measure}\t${most.to_str()}.0\tplans/a/b.md\n0\texpect-jobs\t${outcome}\t${number}\n"
				if !sent.contains(rules) or Spec.lower(parsed).contains("0\tlimit") or (!growth and sent.replace_each(rules, "") != Spec.lower(parsed)) {
					crash "a recording lost what its spec accepts"
				}
			}
			Err({ message, .. }) => crash message
		}
		if Spec.parse(source("0", "")).is_ok() {
			crash "accepted a ceiling that accepts nothing"
		}
		match Spec.parse(source(most.to_str(), "; capture: ${outcome} 1\n")) {
			Err({ pos, .. }) if pos.line == 2 => Fuzz.keep
			_ => crash "a comment still decides what a recording may hold"
		}
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "first-of-each", revision: "1", make: || { raw: 0, count: 0 } })],
})
