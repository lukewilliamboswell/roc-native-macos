import cli.Cmd
import cli.Duration
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stdout
import Build
import CaptureModels
import Trace

## Read the SQLite contract and run the generated, deterministic Quint tests.
Validate := [].{
	Options : { quint : Str, paths : List(Str), truncated : Bool, from_seq : U64, windows : [All, Take(U64)] }

	defaults : Options
	defaults = { quint: "models/node_modules/.bin/quint", paths: [], truncated: Bool.False, from_seq: 0, windows: All }

	output_dir : Str
	output_dir = "build/model-validation"

	parse : List(Str), Options -> Try(Options, Str)
	parse = |args, options| match args {
		[] if options.paths.is_empty() => Err("Give validate at least one capture path.")
		[] => Ok(options)
		["--truncated", .. as rest] => Validate.parse(rest, { ..options, truncated: Bool.True })
		["--quint", path, .. as rest] if !path.is_empty() and !path.starts_with("-") => Validate.parse(rest, { ..options, quint: path })
		["--quint", ..] => Err("Give --quint the path to the locked Quint executable.")
		[flag, text, .. as rest] if flag == "--from-seq" or flag == "--windows" => {
			n = U64.from_str(text) ? |_| "Give ${flag} an unsigned integer."
			if flag == "--from-seq" {
				Validate.parse(rest, { ..options, from_seq: n })
			} else if n == 0 {
				Err("Give --windows a positive integer.")
			} else {
				Validate.parse(rest, { ..options, windows: Take(n) })
			}
		}
		[flag, ..] if flag.starts_with("-") => Err("Unknown or incomplete validation option ${Str.inspect(flag)}.")
		[path, .. as rest] => Validate.parse(rest, { ..options, paths: options.paths.append(path) })
	}

	run! : Options, [Uncapped, Capped(U64)] => Try({}, Str)
	run! = |options, cap| {
		if !(Path.exists!(Path.utf8(options.quint)) ?? Bool.False) {
			return Err("Install Quint with npm ci --prefix models because ${options.quint} is missing.")
		}
		dir = Validate.invocation_dir!()?
		var $totals = []
		var $capture_index = 0.U64
		for path in options.paths {
			windows = Validate.read_windows!(path, options.truncated) ? |message| "${path}: ${message}"
			requested = Validate.slice(windows, options.from_seq, options.windows)
			if requested.is_empty() {
				return Err("${path}: No windows include or follow seq ${options.from_seq.to_str()}.")
			}
			selection = Validate.limit(requested, cap, $totals)
			$totals = selection.totals
			Validate.test_windows!(options.quint, path, selection.windows, "${dir}/capture-${$capture_index.to_str()}")?
			$capture_index = $capture_index + 1
			steps = selection.windows.map(|window| window.steps).join()
			actions = steps.map(|row| row.action).sort_with(Build.compare)
			var $counts = []
			var $name = ""
			var $count = 0.U64
			for action in actions {
				if action == $name {
					$count = $count + 1
				} else {
					if $count > 0 {
						$counts = $counts.append("${$name}=${$count.to_str()}")
					}
					$name = action
					$count = 1
				}
			}
			if $count > 0 {
				$counts = $counts.append("${$name}=${$count.to_str()}")
			}
			skipped = windows.fold(0, |n, window| n + window.steps.len()) - steps.len()
			Validate.note!("${path}: ${steps.len().to_str()} transitions validated in ${selection.windows.len().to_str()} windows, ${skipped.to_str()} skipped; ${Str.join_with($counts, ", ")}")?
		}
		Path.delete_all!(Path.utf8(dir)).map_err(|_| "Could not remove completed validation source from ${dir}.")
	}

	invocation_dir! : () => Try(Str, Str)
	invocation_dir! = || {
		Validate.create_dir!(Validate.output_dir)?
		prefix = "${Validate.output_dir}/validate."
		created = Cmd.new("/usr/bin/mktemp").args(["-d", OsStr.from_str("${prefix}XXXXXXXX")])
			.run!() ? |_| "Could not create a directory for this validation."
		dir = Str.from_utf8_lossy(created.stdout_bytes).drop_suffix("\n")
		if created.status == Exited(0) and dir.starts_with(prefix) {
			Ok(dir)
		} else {
			Err("Could not create a directory for this validation.")
		}
	}

	slice : List(Trace.Window), U64, [All, Take(U64)] -> List(Trace.Window)
	slice = |windows, from_seq, count| {
		if from_seq == 0 and count == All {
			return windows
		}
		ordered = windows.keep_if(|window| (window.steps.last() ?? window.start).seq >= from_seq)
			.sort_with(|a, b| if (a.start.seq < b.start.seq) Before else if (a.start.seq > b.start.seq) After else Same)
		match count {
			All => ordered
			Take(n) => ordered.take_first(n)
		}
	}

	Totals : List({ model : Str, steps : U64 })

	limit : List(Trace.Window), [Uncapped, Capped(U64)], Validate.Totals -> { windows : List(Trace.Window), totals : Validate.Totals }
	limit = |windows, cap, totals| match cap {
		Uncapped => { windows, totals }
		Capped(n) => {
			var $totals = totals
			var $kept = []
			var $skipped_instance = []
			for window in windows {
				start = window.start
				identity = (start.model, start.instance)
				used = ($totals.find_first(|entry| entry.model == start.model) ?? { model: start.model, steps: 0 }).steps
				if $skipped_instance != [identity] and used + window.steps.len() <= n {
					$kept = $kept.append(window)
					$totals = $totals.drop_if(|entry| entry.model == start.model).append({ model: start.model, steps: used + window.steps.len() })
				} else {
					$skipped_instance = [identity]
				}
			}
			{ windows: $kept, totals: $totals }
		}
	}

	read_windows! : Str, Bool => Try(List(Trace.Window), Str)
	read_windows! = |path, truncated| {
		health = Validate.read_health!(path, truncated)?
		Trace.check_status(health.status).map_err(Trace.explain)?
		stop = health.stop.to_str()
		(boundaries, source) = if health.mode == AllowTruncated {
			(
				"WITH closed AS (SELECT model, instance, max(seq) AS last_seq FROM transitions WHERE kind='snapshot' AND seq <= ${stop} GROUP BY model COLLATE BINARY, instance COLLATE BINARY HAVING count(*) >= 2)",
				"FROM transitions t JOIN closed c ON t.model = c.model COLLATE BINARY AND t.instance = c.instance COLLATE BINARY WHERE t.seq <= c.last_seq",
			)
		} else {
			("", "FROM transitions t WHERE seq <= ${stop}")
		}
		# Reject embedded line and field separators in SQL so a malformed
		# text column cannot be read as a different transition.
		row_sql = Str.join_with(
			[
				boundaries,
				"SELECT seq, thread_id, turn_id, kind,",
				"CASE WHEN t.model GLOB '*[^a-zA-Z0-9_-]*' OR instr(t.model, char(0)) > 0 THEN '' ELSE t.model END,",
				"CASE WHEN t.instance GLOB '*[^a-zA-Z0-9_-]*' OR instr(t.instance, char(0)) > 0 THEN '' ELSE t.instance END,",
				"CASE WHEN action GLOB '*[^a-zA-Z0-9_]*' OR instr(action, char(0)) > 0 THEN '?' ELSE action END,",
				"CASE WHEN args GLOB '*[^0-9 -]*' OR instr(args, char(0)) > 0 THEN '?' ELSE args END",
				source,
				"ORDER BY t.model COLLATE BINARY, t.instance COLLATE BINARY, seq",
			],
			"\n",
		)
		output = Validate.sqlite!(path, row_sql)?
		if output.is_empty() and health.mode == AllowTruncated {
			return Err(Trace.explain(UnclosedCapture))
		}
		var $rows = []
		for line in output.split_on("\n").drop_last(1) {
			row = Trace.parse_row(line).map_err(Trace.explain)?
			$rows = $rows.append(row)
		}
		Trace.convert(CaptureModels.schemas, { rows: $rows, status: Complete, stopped_seq: At(health.stop), crash_mode: health.mode, window_size: 200 }).map_err(Trace.explain)
	}

	Health : { status : Trace.Status, stop : U64, mode : [Strict, AllowTruncated] }

	read_health! : Str, Bool => Try(Validate.Health, Str)
	read_health! = |path, truncated| {
		text = Validate.sqlite!(
			path,
			Str.join_with(
				[
					"WITH shutdown AS (SELECT value AS stop FROM metadata WHERE key = 'stopped_seq'),",
					"transition_gaps AS (SELECT seq_start, seq_end, dropped, lost FROM gaps WHERE family = 'transitions')",
					"SELECT coalesce((SELECT status FROM measurement_status WHERE family = 'transitions'), 'missing'),",
					"coalesce((SELECT dropped FROM measurement_status WHERE family = 'transitions'), 0),",
					"coalesce((SELECT stop FROM shutdown), '?'),",
					"coalesce((SELECT value FROM metadata WHERE key = 'final_state'), '?'),",
					"coalesce((SELECT sum(dropped) FROM transition_gaps), 0),",
					"coalesce((SELECT sum(dropped) FROM transition_gaps WHERE seq_start > CAST((SELECT stop FROM shutdown) AS INTEGER)), 0),",
					"(SELECT count(*) FROM transition_gaps WHERE seq_start <= 0 OR typeof(seq_end) <> 'integer' OR seq_end < seq_start",
					" OR typeof(dropped) <> 'integer' OR dropped <= 0 OR dropped > seq_end - seq_start + 1",
					" OR typeof(lost) <> 'integer' OR lost <> dropped)",
				],
				"\n",
			),
		)?
		Validate.parse_health(text, truncated)
	}

	parse_health : Str, Bool -> Try(Validate.Health, Str)
	parse_health = |text, truncated| match text.drop_suffix("\n").split_on("\t") {
		[raw, lost_text, stop_text, state, total_text, late_text, bad_gaps_text] => {
			bad = "The capture returned malformed transitions status or shutdown metadata."
			lost = U64.from_str(lost_text) ? |_| bad
			stop = U64.from_str(stop_text) ? |_| bad
			total = U64.from_str(total_text) ? |_| bad
			late = U64.from_str(late_text) ? |_| bad
			if bad_gaps_text != "0" or late > total {
				return Err("The transitions family has a malformed gap.")
			}
			if total != lost {
				return Err("Transition gaps give a loss count of ${total.to_str()} but measurement_status reports ${lost.to_str()}.")
			}
			if raw == "complete" and lost != 0 {
				return Err("The transitions family reports complete with ${lost.to_str()} lost records.")
			}
			if raw == "not_recorded" or raw == "missing" or raw == "unavailable" {
				if lost != 0 {
					return Err("The ${raw} transitions family reports ${lost.to_str()} lost records.")
				}
				status = if (raw == "not_recorded") SummaryOnly else Missing
				return Ok({ status, stop, mode: Strict })
			}
			if state == "app_crashed" and !truncated {
				return Err("The app crashed. Use --truncated to check complete snapshot-bounded windows.")
			}
			mode = if (state == "app_crashed") AllowTruncated else Strict
			status = match raw {
				"partial" if (state == "complete" and lost > 0 and late == lost) or (state == "app_crashed" and late == lost) => Complete
				"complete" if state == "complete" or state == "app_crashed" => Complete
				"partial" | "complete" => Partial(lost)
				_ => return Err(bad)
			}
			Ok({ status, stop, mode })
		}
		_ => Err("The capture returned malformed transitions status or shutdown metadata.")
	}

	test_windows! : Str, Str, List(Trace.Window), Str => Try({}, Str)
	test_windows! = |quint, path, windows, prefix| {
		var $batch_index = 0.U64
		var $batch = []
		var $count = 0.U64
		for window in windows {
			size = window.steps.len()
			if $count + size > 2000 {
				Validate.quint!(quint, path, $batch, "${prefix}-${$batch_index.to_str()}.qnt")?
				$batch_index = $batch_index + 1
				$batch = []
				$count = 0
			}
			$batch = $batch.append(window)
			$count = $count + size
		}
		if !$batch.is_empty() {
			Validate.quint!(quint, path, $batch, "${prefix}-${$batch_index.to_str()}.qnt")?
		}
		Ok({})
	}

	quint! : Str, Str, List(Trace.Window), Str => Try({}, Str)
	quint! = |quint, path, windows, file| {
		batch = Trace.render(windows)
		Path.write_utf8!(Path.utf8(file), batch.source) ? |_| "Could not write ${file}."
		result = Cmd.new(OsStr.from_str(quint))
			.args(["test", OsStr.from_str(file), "--main=capture", "--backend=typescript", "--max-samples=1"])
			.env("NO_COLOR", "1").timeout(Duration.seconds(120)).run!() ? |_| "Could not run Quint for ${path}."
		if result.status == Exited(0) {
			return Ok({})
		}
		report = Str.from_utf8_lossy(result.stdout_bytes).concat(Str.from_utf8_lossy(result.stderr_bytes))
		match Validate.failed_line(report) {
			Ok(line) if line > 0 => match batch.lines.get(line - 1) {
				Ok(At(row)) => Validate.report_row!(path, row, report)
				_ => Err("${path}: Quint failed on generated line ${line.to_str()}.\n${report}")
			}
			_ => Err("${path}: Quint failed.\n${report}")
		}
	}

	## QNT513 points directly to the disabled action. Quint 0.35 reports a
	## failed expect over the whole run, whose last printed line is matches.
	failed_line : Str -> Try(U64, [MissingLine])
	failed_line = |report| {
		error = report.split_on("Error [").get(1) ?? ""
		lines = error.split_on("\n").map(Str.trim)
		if error.starts_with("QNT508]: Expect condition does not hold true") {
			for line in lines {
				match line.split_first(":") {
					Ok(parts) if parts.after.trim().starts_with(".expect(") =>
						return U64.from_str(parts.before).map_err(|_| MissingLine)
					_ => {}
				}
			}
		}
		for line in lines {
			if line.starts_with("at ") and line.contains(".qnt:") {
				parts = line.split_on(":")
				if parts.len() >= 3 {
					number = parts.get(parts.len() - 2) ?? ""
					return U64.from_str(number).map_err(|_| MissingLine)
				}
			}
		}
		Err(MissingLine)
	}

	report_row! : Str, Trace.Row, Str => Try({}, Str)
	report_row! = |path, row, report| {
		at = row.seq.to_str()
		turn = row.turn_id.to_str()
		thread = row.thread_id.to_str()
		context = Validate.sqlite!(
			path,
			Str.join_with(
				[
					"SELECT 'Thread ' || name || ' (' || role || ').' FROM threads WHERE id = ${thread};",
					"SELECT coalesce(",
					"(SELECT 'Turn ' || kind || ' on node ' || node || ' with handler ' || handler || '.' FROM turns WHERE id = ${turn} AND thread_id = ${thread}),",
					"(SELECT 'Worker job ' || id || ' ran task ' || task || ' with outcome ' || outcome || '.' FROM worker_jobs WHERE id = ${turn} AND thread_id = ${thread}),",
					"CASE WHEN ${turn} = 0 THEN 'This transition has no turn or job id.'",
					"WHEN EXISTS(SELECT 1 FROM threads WHERE id = ${thread} AND role = 'worker')",
					"THEN 'Worker job ${turn} details are unavailable in this capture.'",
					"ELSE 'Turn ${turn} details are unavailable in this capture.' END);",
					"SELECT 'Preceding transitions (oldest first)';",
					"SELECT seq, thread_id, turn_id, model, instance, coalesce(nullif(action, ''), kind), args",
					"FROM (SELECT * FROM transitions WHERE seq < ${at} ORDER BY seq DESC LIMIT 10)",
					"ORDER BY seq;",
				],
				"\n",
			),
		) ?? "(context query failed)"
		action = if (row.kind == Snapshot) "snapshot" else row.action
		Err("${path}: ${row.model}/${row.instance} ${action} failed at seq ${at}, thread_id ${thread}, turn_id ${turn}.\n${context}\n${report}")
	}

	sqlite! : Str, Str => Try(Str, Str)
	sqlite! = |path, sql| Validate.sql!(path, sql, ["-readonly"])

	sql! : Str, Str, List(Str) => Try(Str, Str)
	sql! = |path, sql, flags| {
		root = Env.cwd!().map_ok(Path.display) ?? "."
		absolute = if (path.starts_with("/")) path else "${root}/${path}"
		args = ["-init", "/dev/null", "-batch", "-bail", "-list", "-separator", "\t"].concat(flags).append(absolute)
		result = Cmd.new("/usr/bin/sqlite3").args(args.map(OsStr.from_str)).stdin(Bytes(sql.to_utf8())).timeout(Duration.seconds(30)).run!() ? |_| "Could not start /usr/bin/sqlite3 for ${path}."
		if result.status != Exited(0) {
			return Err("SQLite could not query ${path}: ${Str.from_utf8_lossy(result.stderr_bytes).trim()}")
		}
		text = Str.from_utf8(result.stdout_bytes) ? |_| "SQLite returned invalid UTF-8."
		if !text.is_empty() and !text.ends_with("\n") {
			return Err("SQLite returned an incomplete row.")
		}
		Ok(text)
	}

	create_dir! : Str => Try({}, Str)
	create_dir! = |dir| Path.create_all!(Path.utf8(dir)).map_err(|_| "Could not create ${dir}.")

	note! : Str => Try({}, Str)
	note! = |line| Stdout.line!(line).map_err(|_| "Could not print the validation result.")
}

expect {
	start : Trace.Row
	start = { seq: 40, turn_id: 1, thread_id: 2, model: "handle_table", instance: "a", action: "", kind: Snapshot, args: [1, 0, 0, 1, 0] }
	later = { start, steps: [{ ..start, seq: 50, kind: Step, action: "discard", args: [] }], end: Open, bindings: [("CAPACITY", 1)] }
	earlier_start = { ..start, seq: 10, instance: "z" }
	earlier = { start: earlier_start, steps: [{ ..earlier_start, seq: 20, kind: Step, action: "discard", args: [] }], end: Open, bindings: [("CAPACITY", 1)] }
	Validate.slice([later, earlier], 15, Take(1)) == [earlier] and
		Validate.slice([later, earlier], 21, Take(1)) == [later]
}

expect Validate.parse_health("complete\t0\t100\tcomplete\t1\t0\t0\n", Bool.False).is_err()
expect Validate.parse_health("complete\t1\t100\tcomplete\t1\t1\t0\n", Bool.False).is_err()
expect Validate.parse_health("partial\t1\t100\tcomplete\t1\t1\t0\n", Bool.False) == Ok({ stop: 100, status: Complete, mode: Strict })
expect Validate.parse_health("partial\t2\t100\tcomplete\t2\t1\t0\n", Bool.False) == Ok({ stop: 100, status: Partial(2), mode: Strict })
