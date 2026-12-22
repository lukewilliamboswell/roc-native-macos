## Read a finished observatory capture using the embedded query pack.
Observe := [].{
	Query : [Health, Summary, Findings, SlowTicks, Turns, Syncs, Mounts, IdleWork, Effects, Workers, Frames, InputLatency, Resources, Allocations, SpecSteps, Transitions]
	Reading : [Overview, One(Query), Compare({ other : Str }), Growth({ medium : Str, large : Str }), Around({ seq : U64 }), ListQueries]
	Request : { capture : Str, reading : Reading }
	Invocation : [ListOnly, Inspect(Request)]

	Error : [MissingCapture, CaptureNotFound(Str), CaptureIsDirectory(Str), CompareTargetNotFound(Str), GrowthSizesMissing, UnknownQuery(Str), InvalidSeq(Str), FramesUnavailable, SpecStepsUnavailable, UnexpectedArguments(List(Str)), SqliteMissing, QueryFailed({ query : Str, exit_code : I32, stderr : Str }), QueryFilesFailed(Str)]

	queries : List(Query)
	queries = [Health, Summary, Findings, SlowTicks, Turns, Syncs, Mounts, IdleWork, Effects, Workers, Frames, InputLatency, Resources, Allocations, SpecSteps, Transitions]

	query_name : Query -> Str
	query_name = |query|
		match query {
			Health => "health"
			Summary => "summary"
			Findings => "findings"
			SlowTicks => "slow_ticks"
			Turns => "turns"
			Syncs => "syncs"
			Mounts => "mounts"
			IdleWork => "idle_work"
			Effects => "effects"
			Workers => "workers"
			Frames => "frames"
			InputLatency => "input_latency"
			Resources => "resources"
			Allocations => "allocations"
			SpecSteps => "spec_steps"
			Transitions => "transitions"
		}

	query_names : List(Str)
	query_names = Observe.queries.map(Observe.query_name).concat(["compare", "growth"])

	parse : List(Str) -> Try(Invocation, Error)
	parse = |args|
		match args {
			[] | ["", ..] => Err(MissingCapture)
			["--list"] => Ok(ListOnly)
			["--list", .. as extra] => Err(UnexpectedArguments(extra))
			[capture, .. as rest] => Observe.parse_reading(rest).map_ok(|reading| Inspect({ capture, reading }))
		}

	parse_reading : List(Str) -> Try(Reading, Error)
	parse_reading = |args|
		match args {
			[] => Ok(Overview)
			["compare"] | ["compare", ""] => Err(CompareTargetNotFound(""))
			["compare", path] => Ok(Compare({ other: path }))
			["growth", medium, large] if !medium.is_empty() and !large.is_empty() => Ok(Growth({ medium, large }))
			["growth", ..] => Err(GrowthSizesMissing)
			["--seq"] => Err(InvalidSeq(""))
			["--seq", raw] => {
				if raw.is_empty() or !raw.to_utf8().all(|byte| byte >= '0' and byte <= '9') {
					return Err(InvalidSeq(raw))
				}
				number = U64.from_str(raw) ? |_| InvalidSeq(raw)
				if (number == 0) Err(InvalidSeq(raw)) else Ok(Around({ seq: number }))
			}
			[name] => Observe.queries.find_first(|query| Observe.query_name(query) == name).map_ok(|query| One(query)).map_err(|_| UnknownQuery(name))
			extra => Err(UnexpectedArguments(extra))
		}

	queries_dir : Str
	queries_dir = ".macos/observatory/queries"

	## Protect SQLite option, URI and in-memory names without rewriting the path.
	file_arg : Str -> Str
	file_arg = |path| if (path.starts_with("-") or path.starts_with("file:") or path == ":memory:") "./${path}" else path

	## The only SQL interpolation is a quoted filename. SQLite escapes a quote by doubling it.
	setup_args : Reading -> List(Str)
	setup_args = |reading|
		match reading {
			Compare({ other: other }) => attached(other, "other")
			Growth({ medium, large }) => attached(medium, "medium").concat(attached(large, "large"))
			Around({ seq: seq }) => ["-cmd", ".parameter set @seq ${seq.to_str()}"]
			_ => []
		}

	sqlite_args : { capture : Str, query_file : Str, reading : Reading } -> List(Str)
	sqlite_args = |{ capture, query_file, reading }| {
		if reading == ListQueries {
			return []
		}
		["-batch", "-bail", "-readonly", "-header", "-column"]
			.concat(Observe.setup_args(reading))
			.append(Observe.file_arg(capture))
			.append(".read ${query_file}")
	}

	reading_files : Observe.Reading -> List(Str)
	reading_files = |reading|
		match reading {
			Overview => ["health", "summary", "findings"]
			One(query) => [Observe.query_name(query)]
			Compare(_) => ["compare", "rises"]
			Growth(_) => ["growth"]
			Around(_) => ["transition_at"]
			ListQueries => []
		}
}

attached : Str, Str -> List(Str)
attached = |path, name| ["-cmd", "ATTACH '${Observe.file_arg(path).replace_each("'", "''")}' AS ${name}"]

expect Observe.parse(["s.db", "growth", "m.db", "l.db"]) == Ok(Inspect({ capture: "s.db", reading: Growth({ medium: "m.db", large: "l.db" }) }))
expect [["growth"], ["growth", "m.db"], ["growth", "m.db", ""], ["growth", "a", "b", "c"]].all(|rest| Observe.parse(["s.db"].concat(rest)) == Err(GrowthSizesMissing))
expect Observe.setup_args(Growth({ medium: "m's.db", large: "l.db" })) == ["-cmd", "ATTACH 'm''s.db' AS medium", "-cmd", "ATTACH 'l.db' AS large"]
expect Observe.parse([]) == Err(MissingCapture)
expect Observe.parse(["--list"]) == Ok(ListOnly)
expect Observe.parse(["--list", "extra"]) == Err(UnexpectedArguments(["extra"]))
expect Observe.parse(["run.db", "frames"]) == Ok(Inspect({ capture: "run.db", reading: One(Frames) }))
expect Observe.parse(["run.db", "resources"]) == Ok(Inspect({ capture: "run.db", reading: One(Resources) }))
expect Observe.parse(["run.db"]) == Ok(Inspect({ capture: "run.db", reading: Overview }))
expect Observe.queries.all(|query| Observe.parse(["run.db", Observe.query_name(query)]) == Ok(Inspect({ capture: "run.db", reading: One(query) })))
expect Observe.parse(["run.db", "compare", "other.db"]) == Ok(Inspect({ capture: "run.db", reading: Compare({ other: "other.db" }) }))
expect Observe.parse(["run.db", "compare"]) == Err(CompareTargetNotFound(""))
expect Observe.parse(["run.db", "--seq"]) == Err(InvalidSeq(""))
expect Observe.parse(["run.db", "--seq", "18446744073709551615"]) == Ok(Inspect({ capture: "run.db", reading: Around({ seq: 18_446_744_073_709_551_615 }) }))
expect Observe.parse(["run.db", "--seq", "4412"]) == Ok(Inspect({ capture: "run.db", reading: Around({ seq: 4412 }) }))
expect ["", "0", "-1", "+1", " 1", "1.5", "a", "18446744073709551616"].all(|raw| Observe.parse(["run.db", "--seq", raw]) == Err(InvalidSeq(raw)))
expect Observe.parse(["run.db", "bad"]) == Err(UnknownQuery("bad"))
expect Observe.parse(["run.db", "turns", "extra"]) == Err(UnexpectedArguments(["turns", "extra"]))
expect {
	base = ["-batch", "-bail", "-readonly", "-header", "-column"]
	args = |reading, file| Observe.sqlite_args({ capture: "-a 'b.db", reading, query_file: file })
	base.concat(["./-a 'b.db", ".read health.sql"]) == args(Overview, "health.sql")
		and base.concat(["./-a 'b.db", ".read turns.sql"]) == args(One(Turns), "turns.sql")
		and base.concat(["-cmd", "ATTACH 'b''s run.db' AS other", "./-a 'b.db", ".read compare.sql"]) == args(Compare({ other: "b's run.db" }), "compare.sql")
		and base.concat(["-cmd", ".parameter set @seq 4412", "./-a 'b.db", ".read transition_at.sql"]) == args(Around({ seq: 4412 }), "transition_at.sql")
		and args(ListQueries, "health.sql").is_empty()
		and Observe.reading_files(ListQueries).is_empty()
}
