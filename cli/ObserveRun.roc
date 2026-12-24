import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Random
import cli.Stdout
import Command
import Judge
import Observe
import Queries
import SpecFile
import SpecRun

## Materialize the standard SQL files and read a capture with sqlite3.
ObserveRun := [].{
	run! : Observe.Invocation => Try({}, Observe.Error)
	run! = |invocation|
		match invocation {
			ListOnly => Stdout.line!(query_list).map_err(|err| QueryFailed({ query: "--list", exit_code: 1, stderr: Str.inspect(err) }))
			Judge(pairs) => ObserveRun.judge_all!(pairs)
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

	## Judge a spec's recording. A recording that cannot be read is a problem
	## of its spec, and the others are still judged.
	judge! : { capture : Str, spec : Str, finished : Bool } => Try(Judge.Judgement, Observe.Error)
	judge! = |{ capture, spec, finished }| {
		write_queries!([check_file!(capture, CaptureNotFound(capture))?])?
		loaded = SpecRun.load!(spec) ? |_| MissingSpec(capture)
		parsed = loaded.parsed ? |problem| BadSpec(SpecFile.located(spec, problem))
		# One process reads all of it, because a run judges hundreds of recordings.
		asked = [
			"SELECT value FROM metadata WHERE key='schema_version';",
			"SELECT measure FROM spec_rules WHERE rule='digest';",
			".read ${Observe.queries_dir}/checks.sql",
			".read ${Observe.queries_dir}/findings.sql",
		]
		args = ["-batch", "-bail", "-readonly", "-noheader", "-tabs"].concat(Observe.targets_args).append(Observe.file_arg(capture)).concat(Judge.asked_apart(asked))
		answered = match run_sqlite!(Cmd.new("sqlite3").args(args.map(OsStr.from_str)), "findings") {
			Ok(output) => Judge.answers(Str.from_utf8_lossy(output.stdout_bytes))
			Err(problem) => {
				# A recording of another version is the likely cause, and says so.
				verify_capture!(capture, One(Findings))?
				return Err(problem)
			}
		}
		(recorded, checks, rows) = match answered {
			[[version], digest, failed, found] if version == Queries.capture_schema => (Str.join_with(digest, " "), failed, found)
			_ => {
				verify_capture!(capture, One(Findings))?
				return Err(QueryFailed({ query: "findings", exit_code: 1, stderr: "sqlite3 answered ${answered.len().to_str()} of ${asked.len().to_str()} queries" }))
			}
		}
		shared = !(Env.var_str!(OsStr.from_str("CI")) ?? "").is_empty()
		Ok(Judge.judge(rows, { spec: SpecFile.digest(parsed), recorded, checks, shared, finished }))
	}

	## Judge each recording. The three of a spec that has sizes are also judged
	## together, and what grew too fast fails the largest.
	judge_all! : List({ capture : Str, spec : Str }) => Try({}, Observe.Error)
	judge_all! = |pairs| {
		sized = Observe.sizes(pairs)
		unsized = Observe.unsized(pairs)
		var $failed = 0.U64
		for { capture, spec } in pairs {
			alone = match ObserveRun.judge!({ capture, spec, finished: Bool.True }) {
				Ok(found) => found
				Err(SqliteMissing) => return Err(SqliteMissing)
				Err(QueryFilesFailed(why)) => return Err(QueryFilesFailed(why))
				Err(problem) => { findings: [], problems: [Command.explain_observe(problem)], unsure: Bool.False }
			}
			grown = match sized.find_first(|{ large, .. }| large == capture) {
				Ok({ file, small, medium, large }) => match ObserveRun.growth!(file, { small, medium, large }) {
					Ok(found) => { found, unread: [] }
					Err(problem) => { found: { problems: [], loose: [] }, unread: [Command.explain_observe(problem)] }
				}
				Err(_) => { found: { problems: [], loose: [] }, unread: [] }
			}
			whole = if (grown.unread.is_empty()) alone else { ..alone, problems: alone.problems.concat(grown.unread), unsure: Bool.False }
			judged = Judge.with_growth(whole, grown.found)
			if !judged.problems.is_empty() {
				$failed = $failed + 1
			}
			skipped = match unsized.find_first(|item| item.capture == capture) {
				Ok({ count, .. }) => ["${capture}\tskipped\tIts growth was not judged, because ${count.to_str()} of its spec's three sizes ${if (count == 1) "is" else "are"} here."]
				Err(_) => []
			}
			for line in skipped.concat(Judge.lines(capture, judged)) {
				Stdout.line!(line) ? |err| QueryFailed({ query: "findings", exit_code: 1, stderr: Str.inspect(err) })
			}
		}
		if ($failed == 0) Ok({}) else Err(JudgedToFail($failed))
	}

	## Judge a spec's recordings at its three sizes.
	growth! : Str, { small : Str, medium : Str, large : Str } => Try({ problems : List(Str), loose : List(SpecFile.LooseLimit) }, Observe.Error)
	growth! = |spec, { small, medium, large }| {
		reading = Growth({ medium, large })
		write_queries!([])?
		verify_capture!(small, reading)?
		args = ["-batch", "-bail", "-readonly", "-noheader", "-tabs"].concat(Observe.setup_args(reading)).concat([Observe.file_arg(small), ".read ${Observe.queries_dir}/growth.sql"])
		output = run_sqlite!(Cmd.new("sqlite3").args(args.map(OsStr.from_str)), "growth")?
		rows = Str.from_utf8_lossy(output.stdout_bytes).split_on("\n").drop_if(Str.is_empty)
		Ok({ problems: rows.keep_oks(|row| SpecFile.growth_problem(spec, row)), loose: rows.keep_oks(SpecFile.loose_limit) })
	}
}

query_list =
	\\health         Is the capture complete, and what did recording cost?
	\\summary        How long did ticks, turns, syncs and paints take?
	\\launch         Where did the time go until the first window was drawn?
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
	\\logs           What did the app and the host say, and in what order?
	\\transitions    Which model actions ran, and how often?
	\\compare OTHER  How did timings and work change between captures?
	\\growth MEDIUM LARGE
	\\               Which steps cost more than their size allows, over three sizes?
	\\--judge CAPTURE SPEC
	\\               Is a spec's recording whole, and does all in it pass?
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

## Check both schema versions before presenting any report. Missing metadata
## and unreadable databases produce sqlite3's own error.
verify_capture! : Str, Observe.Reading => Try({}, Observe.Error)
verify_capture! = |capture, reading| {
	primary = "SELECT COALESCE((SELECT value FROM main.metadata WHERE key='schema_version'), 'missing')"
	(sql, expected, setup) = match reading {
		Compare(_) => ("${primary} UNION ALL SELECT COALESCE((SELECT value FROM other.metadata WHERE key='schema_version'), 'missing');", "${Queries.capture_schema}\n${Queries.capture_schema}", Observe.setup_args(reading))
		Growth(_) => ("${primary} UNION ALL SELECT COALESCE((SELECT value FROM medium.metadata WHERE key='schema_version'), 'missing') UNION ALL SELECT COALESCE((SELECT value FROM large.metadata WHERE key='schema_version'), 'missing');", "${Queries.capture_schema}\n${Queries.capture_schema}\n${Queries.capture_schema}", Observe.setup_args(reading))
		One(Frames) => ("${primary} UNION ALL SELECT EXISTS(SELECT 1 FROM pragma_table_info('surface_frames') WHERE name='surface_id');", "${Queries.capture_schema}\n1", [])
		One(SpecSteps) => ("${primary} UNION ALL ${spec_steps_shape};", "${Queries.capture_schema}\n1", [])
		_ => ("${primary};", Queries.capture_schema, [])
	}
	args = ["-batch", "-bail", "-readonly", "-noheader", "-list"].concat(setup).concat([Observe.file_arg(capture), sql])
	output = run_sqlite!(Cmd.new("sqlite3").args(args.map(OsStr.from_str)), "schema_version")?
	versions = Str.from_utf8_lossy(output.stdout_bytes).replace_each("\r\n", "\n").trim()
	if versions == "3\n0" or versions == "${Queries.capture_schema}\n0" {
		match reading {
			One(Frames) => return Err(FramesUnavailable)
			One(SpecSteps) => return Err(SpecStepsUnavailable)
			_ => {}
		}
	}
	if versions != expected {
		found = versions.split_on("\n").find_first(|version| version != Queries.capture_schema) ?? "missing"
		return Err(OtherSchema({ found, wanted: Queries.capture_schema }))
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
