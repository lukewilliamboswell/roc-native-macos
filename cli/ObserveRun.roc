import cli.Cmd
import cli.OsStr
import cli.Path
import cli.Random
import cli.Stdout
import Observe
import Queries
import SpecRun

## Materialize the standard SQL files and read a capture with sqlite3.
ObserveRun := [].{
	run! : Observe.Invocation => Try({}, Observe.Error)
	run! = |invocation|
		match invocation {
			ListOnly => Stdout.line!(query_list).map_err(|err| QueryFailed({ query: "--list", exit_code: 1, stderr: Str.inspect(err) }))
			Inspect({ capture, reading }) => {
				primary = check_file!(capture, CaptureNotFound(capture))?
				captures = match reading {
					Compare({ other }) => [primary, check_file!(other, CompareTargetNotFound(other))?]
					Growth({ medium, large }) => [primary, check_file!(medium, CaptureNotFound(medium))?, check_file!(large, CaptureNotFound(large))?]
					_ => [primary]
				}
				write_queries!(captures)?
				verify_capture!(capture, reading)?
				for name in Observe.reading_files(reading) {
					file = "${Observe.queries_dir}/${name}.sql"
					args = Observe.sqlite_args({ capture, query_file: file, reading })
					_ = run_sqlite!(Cmd.new("sqlite3").args(args.map(OsStr.from_str)).stdout(Inherit), name)?
				}
				Ok({})
			}
		}

	## What a spec's recording says that `test --observe` should tell, one
	## line each: the freezes, what the spec's limits accept, and the limits
	## that can go. `froze` is whether a freeze has no limit. A recording that
	## lost events says that it was not judged.
	findings! : Str => Try({ froze : Bool, lines : List(Str) }, Observe.Error)
	findings! = |capture| {
		write_queries!([check_file!(capture, CaptureNotFound(capture))?])?
		verify_capture!(capture, One(Findings))?
		args = ["-batch", "-bail", "-readonly", "-noheader", "-tabs", Observe.file_arg(capture), ".read ${Observe.queries_dir}/findings.sql"]
		output = run_sqlite!(Cmd.new("sqlite3").args(args.map(OsStr.from_str)), "findings")?
		rows = Str.from_utf8_lossy(output.stdout_bytes).drop_suffix("\n").split_on("\n")
		Ok(
			match SpecRun.findings(rows) {
				Ok(found) => {
					froze: !SpecRun.frozen(found).is_empty(),
					lines: found.keep_if(|item| item.verdict != "look").map(|item| "${item.verdict}: ${item.text}"),
				}
				Err(problem) => { froze: Bool.False, lines: ["Its times were not judged, because ${problem}."] }
			},
		)
	}

	## Judge a spec's recordings at its three sizes, for `test --observe`.
	growth! : Str, { small : Str, medium : Str, large : Str } => Try(List(Str), Observe.Error)
	growth! = |spec, { small, medium, large }| {
		reading = Growth({ medium, large })
		write_queries!([])?
		verify_capture!(small, reading)?
		args = ["-batch", "-bail", "-readonly", "-noheader", "-tabs"].concat(Observe.setup_args(reading)).concat([Observe.file_arg(small), ".read ${Observe.queries_dir}/growth.sql"])
		output = run_sqlite!(Cmd.new("sqlite3").args(args.map(OsStr.from_str)), "growth")?
		Ok(Str.from_utf8_lossy(output.stdout_bytes).split_on("\n").drop_if(Str.is_empty).keep_oks(|row| SpecRun.growth_problem(spec, row)))
	}
}

query_list =
	\\health         Is the capture complete, and what did recording cost?
	\\summary        How long did ticks, turns, syncs and paints take?
	\\findings       What would a person notice as slow, and what did too much work?
	\\slow_ticks     Which ticks were slow, and where did they spend time?
	\\turns          Which handlers took the most time in total?
	\\syncs          Which window updates did the most work?
	\\mounts         What did Roc allocate for each view it made?
	\\idle_work      What work did layout and audio analysis do between updates?
	\\effects        How long did effects wait, run and take to deliver?
	\\workers        What work ran on other threads?
	\\frames         How regularly did surfaces draw and reach the screen?
	\\input_latency  How long did AppKit input take to reach each capture milestone?
	\\resources      How did memory use and queue depths change?
	\\allocations    Where did allocations occur, and did the live heap grow?
	\\spec_steps     What native work did each measured spec step do?
	\\transitions    Which model actions ran, and how often?
	\\compare OTHER  How did timings and work change between captures?
	\\growth MEDIUM LARGE
	\\               Which steps cost more than their size allows, over three sizes?
	\\--seq SEQ      What were the ten transitions before this sequence?

check_file! : Str, Observe.Error => Try(Path.Path, Observe.Error)
check_file! = |name, missing| {
	path = Path.utf8(name)
	# Resolve links so a directory reached through a link gets the same diagnostic.
	resolved = Path.canonicalize!(path) ? |problem| match problem {
		PathErr(NotFound, _) => missing
		other => QueryFailed({ query: "open", exit_code: 1, stderr: Str.inspect(other) })
	}
	match Path.type!(resolved) {
		Ok(IsFile) => Ok(resolved)
		Ok(IsDir) => Err(CaptureIsDirectory(name))
		Err(PathErr(NotFound, _)) => Err(missing)
		other => Err(QueryFailed({ query: "open", exit_code: 1, stderr: "Could not read ${name} (${Str.inspect(other)})" }))
	}
}

write_queries! : List(Path.Path) => Try({}, Observe.Error)
write_queries! = |captures| {
	dir = Path.utf8(Observe.queries_dir)
	Path.create_all!(dir) ? |err| QueryFilesFailed(Str.inspect(err))
	nonce = Random.seed_u64!() ? |err| QueryFilesFailed(Str.inspect(err))
	for entry in Queries.all {
		path = dir.join(entry.filename)
		resolved = Path.canonicalize!(path)
		if captures.any(|capture| resolved == Ok(capture)) {
			return Err(QueryFilesFailed("The capture occupies ${path.display()}"))
		}
		if Path.read_utf8!(path) != Ok(entry.sql) {
			# Publish each file atomically so simultaneous readers see all of its SQL.
			temp = dir.join(".${entry.filename}.${nonce.to_str()}")
			result = publish_query!(temp, path, entry.sql)
			if result.is_err() {
				_ = Path.delete!(temp)
			}
			result ? |err| QueryFilesFailed(Str.inspect(err))
		}
	}
	Ok({})
}

publish_query! : Path.Path, Path.Path, Str => Try({}, _)
publish_query! = |temp, path, sql| {
	Path.write_utf8!(temp, sql)?
	Path.rename!(temp, path)
}

capture_schema = "9"

## Check both schema versions before presenting any report. Missing metadata
## and unreadable databases produce sqlite3's own error.
verify_capture! : Str, Observe.Reading => Try({}, Observe.Error)
verify_capture! = |capture, reading| {
	primary = "SELECT COALESCE((SELECT value FROM main.metadata WHERE key='schema_version'), 'missing')"
	(sql, expected, setup) = match reading {
		Compare(_) => ("${primary} UNION ALL SELECT COALESCE((SELECT value FROM other.metadata WHERE key='schema_version'), 'missing');", "${capture_schema}\n${capture_schema}", Observe.setup_args(reading))
		Growth(_) => ("${primary} UNION ALL SELECT COALESCE((SELECT value FROM medium.metadata WHERE key='schema_version'), 'missing') UNION ALL SELECT COALESCE((SELECT value FROM large.metadata WHERE key='schema_version'), 'missing');", "${capture_schema}\n${capture_schema}\n${capture_schema}", Observe.setup_args(reading))
		One(Frames) => ("${primary} UNION ALL SELECT EXISTS(SELECT 1 FROM pragma_table_info('surface_frames') WHERE name='surface_id');", "${capture_schema}\n1", [])
		One(SpecSteps) => ("${primary} UNION ALL ${spec_steps_shape};", "${capture_schema}\n1", [])
		_ => ("${primary};", capture_schema, [])
	}
	args = ["-batch", "-bail", "-readonly", "-noheader", "-list"].concat(setup).concat([Observe.file_arg(capture), sql])
	output = run_sqlite!(Cmd.new("sqlite3").args(args.map(OsStr.from_str)), "schema_version")?
	versions = Str.from_utf8_lossy(output.stdout_bytes).replace_each("\r\n", "\n").trim()
	if versions == "3\n0" or versions == "${capture_schema}\n0" {
		match reading {
			One(Frames) => return Err(FramesUnavailable)
			One(SpecSteps) => return Err(SpecStepsUnavailable)
			_ => {}
		}
	}
	if versions != expected {
		return Err(QueryFailed({ query: "schema_version", exit_code: 1, stderr: "Expected capture schema ${capture_schema}, found ${Str.join_with(versions.split_on("\n"), ", ")}" }))
	}
	Ok({})
}

# Older captures can share a version while using reserved spec tables.
# Require the columns used by the report, including the new phase shape.
spec_steps_shape =
	\\SELECT
	\\  (SELECT COUNT(*) FROM pragma_table_info('spec_steps') WHERE name IN
	\\    ('id','spec_file','test_name','step_text','line','col','start_ns','end_ns','peak_rss_bytes','expectation','passed')) = 11
	\\  AND (SELECT COUNT(*) FROM pragma_table_info('spec_step_work') WHERE name IN ('step_id','op','count')) = 3
	\\  AND (SELECT COUNT(*) FROM pragma_table_info('spec_step_spans') WHERE name IN ('step_id','phase','duration_ns')) = 3

run_sqlite! : Cmd.Command, Str => Try(Cmd.Output, Observe.Error)
run_sqlite! = |command, query|
	match command.run!() {
		Err(CmdErr(StartFailed(NotFound, _))) => Err(SqliteMissing)
		Err(CmdErr(err)) => Err(QueryFailed({ query, exit_code: 1, stderr: err.to_str() }))
		Err(Interrupted) => Err(QueryFailed({ query, exit_code: 1, stderr: "Interrupted" }))
		Ok(output) => match output.status {
			Exited(0) => Ok(output)
			Exited(exit_code) => Err(QueryFailed({ query, exit_code, stderr: Str.from_utf8_lossy(output.stderr_bytes).trim() }))
			Signaled(signal) => Err(QueryFailed({ query, exit_code: 1, stderr: "Terminated by signal ${signal.to_str()}" }))
		}
	}
