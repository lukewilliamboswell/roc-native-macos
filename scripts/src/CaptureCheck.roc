## Pure checks shared by the gate, its examples and the roc-star suites.
CaptureCheck := [].{
	WorkerOutcome : [LostCrash, LostMemory, Failed, Timeout, Cancelled]
	RuleViolation : { rule : Str, detail : Str }
	ExpectedOutcome : { outcome : WorkerOutcome, count : U64 }
	SpecMetadata : { example : Str, spec : Str, capture_path : Str }

	parse_outcome : Str -> Try(WorkerOutcome, [Unknown])
	parse_outcome = |text| match text {
		"lost-crash" => Ok(LostCrash)
		"lost-memory" => Ok(LostMemory)
		"failed" => Ok(Failed)
		"timeout" => Ok(Timeout)
		"cancelled" => Ok(Cancelled)
		_ => Err(Unknown)
	}

	name : WorkerOutcome -> Str
	name = |outcome| match outcome {
		LostCrash => "lost-crash"
		LostMemory => "lost-memory"
		Failed => "failed"
		Timeout => "timeout"
		Cancelled => "cancelled"
	}

	## One count per outcome. Recognize comments outside quoted spec text,
	## including comments following an action and after escaped quotes.
	parse_expectations : Str -> Try(List(ExpectedOutcome), [BadCaptureComment({ line : U64, text : Str })])
	parse_expectations = |source| {
		var $found = []
		var $quoted = Bool.False
		var $line = 0
		for text in source.split_on("\n") {
			$line = $line + 1
			var $escape = Bool.False
			var $offset = 0
			for byte in text.to_utf8() {
				$offset = $offset + 1
				if $escape {
					$escape = Bool.False
				} else if $quoted and byte == '\\' {
					$escape = Bool.True
				} else if byte == '"' {
					$quoted = !$quoted
				} else if !$quoted and byte == ';' {
					comment = Str.from_utf8_lossy(text.to_utf8().drop_first($offset)).trim()
					if comment.starts_with("capture:") {
						error = BadCaptureComment({ line: $line, text })
						fields = comment.drop_prefix("capture:").replace_each("\t", " ").split_on(" ").drop_if(Str.is_empty)
						match fields {
							[raw, number] => {
								outcome = CaptureCheck.parse_outcome(raw) ? |_| error
								if !number.to_utf8().all(|digit| digit >= '0' and digit <= '9') or $found.any(|item| item.outcome == outcome) {
									return Err(error)
								}
								count = U64.from_str(number) ? |_| error
								if count == 0 {
									return Err(error)
								}
								$found = $found.append({ outcome, count })
							}
							_ => return Err(error)
						}
					}
					break
				}
			}
		}
		Ok($found)
	}

	## An expectation accounts only for worker rows of its own kind. Keep
	## reporting every other violation even when a job was expected to fail.
	judge_capture : { meta : SpecMetadata, violations : List(RuleViolation), expected : List(ExpectedOutcome) } -> List(Str)
	judge_capture = |{ meta, violations, expected }| {
		var $problems = []
		var $remaining = expected
		for row in violations {
			var $matched = Bool.False
			if row.rule == "worker" {
				# At most five outcomes, regardless of the number of jobs.
				var $i = 0
				for item in $remaining {
					if item.count > 0 and CaptureCheck.name(item.outcome) == row.detail {
						$remaining = $remaining.set($i, { ..item, count: item.count - 1 }) ?? $remaining
						$matched = Bool.True
						break
					}
					$i = $i + 1
				}
			}
			if !$matched {
				$problems = $problems.append(CaptureCheck.problem(meta, row))
			}
		}
		for item in $remaining {
			if item.count > 0 {
				$problems = $problems.append(CaptureCheck.problem(meta, { rule: "worker", detail: "missing ${item.count.to_str()} expected ${CaptureCheck.name(item.outcome)} outcomes" }))
			}
		}
		$problems
	}

	problem : SpecMetadata, RuleViolation -> Str
	problem = |meta, row| "${meta.example}/${meta.spec} failed the ${row.rule} check (${row.detail}) in ${meta.capture_path}."

	## A stale file or two runs targeting the same path must not satisfy a
	## missing recording. Report each path once, including duplicate paths.
	verify_capture_set : { ran : List(Str), found : List(Str) } -> List(Str)
	verify_capture_set = |{ ran, found }| {
		var $problems = []
		var $expected = Dict.empty()
		var $actual = Dict.empty()
		for path in ran {
			$expected = $expected.insert(path, ($expected.get(path) ?? 0.U64) + 1)
		}
		for path in found {
			$actual = $actual.insert(path, ($actual.get(path) ?? 0.U64) + 1)
		}
		var $seen = Set.empty()
		for path in ran.concat(found) {
			if !$seen.contains(path) {
				$seen = $seen.insert(path)
				expected = $expected.get(path) ?? 0
				actual = $actual.get(path) ?? 0
				if expected == 0 {
					$problems = $problems.append("Unexpected capture ${path}.")
				} else if actual == 0 {
					$problems = $problems.append("Missing capture ${path}.")
				} else if expected != 1 or actual != 1 {
					$problems = $problems.append("Duplicate capture path ${path}.")
				}
			}
		}
		$problems
	}
}

expect CaptureCheck.parse_expectations("; capture: lost-crash 1\r\n(steps) ; capture: timeout\t2") == Ok([{ outcome: LostCrash, count: 1 }, { outcome: Timeout, count: 2 }])
expect CaptureCheck.parse_expectations("(fill (text-field) \"line \\\"\n; capture: unknown 8\")") == Ok([])
expect ["", "timeout", "lost-memory 0", "crash 1", "timeout -1", "cancelled 1.2", "failed 18446744073709551616", "failed 1 extra", "failed 1\n; capture: failed 1"].all(|bad| CaptureCheck.parse_expectations(";\n; capture: ${bad}").is_err())
expect CaptureCheck.verify_capture_set({ ran: ["b", "a"], found: ["a", "b"] }) == []
expect CaptureCheck.verify_capture_set({ ran: ["b", "b", "a"], found: ["c", "b"] }) == ["Duplicate capture path b.", "Missing capture a.", "Unexpected capture c."]
expect {
	meta = { example: "tests/apps/workers", spec: "crash.scm", capture_path: "run.db" }
	row = { rule: "worker", detail: "lost-crash" }
	other = { rule: "logs", detail: "crashed" }
	expected = [{ outcome: LostCrash, count: 1 }]
	CaptureCheck.judge_capture({ meta, violations: [other, row, row], expected }) == [CaptureCheck.problem(meta, other), CaptureCheck.problem(meta, row)]
}
