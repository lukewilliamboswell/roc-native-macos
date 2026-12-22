## The most that one test may use in every run but `check -- --bench`.
## Processor time is the same on a busy Mac, so its limit is close. The wide
## limit on elapsed time catches a test that waits. The Swift runner has its
## own limits for a host case (`host/tests/CaseCost.swift`).
TestCost := [].{
	Limits : { cpu_ms : U64, elapsed_ms : U64 }

	spec : Limits
	spec = { cpu_ms: 2000, elapsed_ms: 5000 }

	## One `roc test`. The first after a platform change compiles the platform
	## and runs its `expect`s too, which takes about 8 s.
	suite : Limits
	suite = { cpu_ms: 15000, elapsed_ms: 60000 }

	## The problem of a test that used more than its limits, or none.
	problem : Limits, Limits -> Try({}, Str)
	problem = |limits, used| {
		(kind, spent, limit) = if (used.cpu_ms > limits.cpu_ms) ("processor time", used.cpu_ms, limits.cpu_ms) else ("elapsed time", used.elapsed_ms, limits.elapsed_ms)
		if spent > limit {
			Err("used ${tenths(spent)} s of ${kind}, and the limit is ${(limit // 1000).to_str()} s. Make the test faster, or put it behind `check -- --bench`.")
		} else {
			Ok({})
		}
	}

	## Read what `time -p` prints after a program's own output.
	timed : Str -> Try(Limits, [NoTimes])
	timed = |text| {
		read = |name| {
			line = text.split_on("\n").keep_if(|item| item.starts_with("${name} ")).last() ?? ""
			match line.drop_prefix("${name} ").trim().split_on(".") {
				[whole, part] if part.count_utf8_bytes() == 2 => match (U64.from_str(whole), U64.from_str(part)) {
					(Ok(seconds), Ok(hundredths)) => Ok(seconds * 1000 + hundredths * 10)
					_ => Err(NoTimes)
				}
				_ => Err(NoTimes)
			}
		}
		Ok({ cpu_ms: read("user")? + read("sys")?, elapsed_ms: read("real")? })
	}
}

tenths : U64 -> Str
tenths = |ms| "${(ms // 1000).to_str()}.${(ms % 1000 // 100).to_str()}"

expect TestCost.problem(TestCost.spec, { cpu_ms: 2000, elapsed_ms: 5000 }) == Ok({})
expect TestCost.problem(TestCost.spec, { cpu_ms: 2340, elapsed_ms: 9000 }) == Err("used 2.3 s of processor time, and the limit is 2 s. Make the test faster, or put it behind `check -- --bench`.")
expect TestCost.problem(TestCost.spec, { cpu_ms: 40, elapsed_ms: 5100 }) == Err("used 5.1 s of elapsed time, and the limit is 5 s. Make the test faster, or put it behind `check -- --bench`.")
expect TestCost.timed("All (2) tests passed.\nreal 7.97\nuser 7.29\nsys 0.05\n") == Ok({ cpu_ms: 7340, elapsed_ms: 7970 })
expect TestCost.timed("real 1.00\n") == Err(NoTimes)
