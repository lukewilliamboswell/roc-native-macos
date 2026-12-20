import cli.Cmd
import cli.Duration
import cli.Monotonic
import cli.OsStr
import cli.Path
import cli.Stdout
import cli.System
import CaptureCheck

## Only the gate owns this directory. Standalone model validation has its
## own temporary directory and cannot supply recordings to a later check.
CaptureRun := [].{
	Stage : { problems : List(Str), ran : List(CaptureCheck.SpecMetadata) }
	Pass : { ns : U64, id : U64, spec : Str }
	Report : { problems : List(Str), slow : U64, longest : List(Pass), writer_ns : U64, check_ms : U64 }

	empty : Report
	empty = { problems: [], slow: 0, longest: [], writer_ns: 0, check_ms: 0 }

	none : List(Str) -> Stage
	none = |problems| { problems, ran: [] }

	directory : Str
	directory = "build/observatory"

	prepare! : () => Try({}, _)
	prepare! = || {
		dir = Path.utf8(CaptureRun.directory)
		if Path.exists!(dir)? {
			Path.delete_all!(dir)?
		}
		Path.create_all!(dir)
	}

	## Escape the escape character and separator before flattening.
	## An app or spec name containing a doubled hyphen is ordinary text.
	metadata : Str, Str, Str -> CaptureCheck.SpecMetadata
	metadata = |root, example, spec| {
		name = "${example}/${spec.drop_prefix("tests/specs/").drop_suffix(".scm")}".replace_each("%", "%25").replace_each("+", "%2B").replace_each("/", "+")
		{ example, spec, capture_path: "${root}/${CaptureRun.directory}/${name}.db" }
	}

	settings : CaptureCheck.SpecMetadata -> (Str, Str)
	settings = |run| ("ROC_HOST_OBSERVE", "lossless,sentry,to=${run.capture_path}")

	## The app tool owns the destination of variant recordings. Once it
	## exits, keep its database and WAL together. A fresh read-only SQLite
	## connection can rebuild the shared-memory index from the log.
	copy_closed! : Path.Path, Str => Try({}, _)
	copy_closed! = |source, destination| {
		Path.copy!(source, Path.utf8(destination))?
		wal = Path.utf8("${source.display()}-wal")
		target = Path.utf8("${destination}-wal")
		if Path.exists!(wal)? {
			Path.copy!(wal, target)
		} else {
			Path.write_utf8!(target, "")
		}
	}

	inventory! : List(CaptureCheck.SpecMetadata) => Try(List(Str), _)
	inventory! = |runs| {
		dir = Path.absolute!(Path.utf8(CaptureRun.directory))?
		ran = runs.map(|item| item.capture_path)
		selected = Set.from_list(ran)
		names = Path.list!(dir)?.keep_oks(|path| Path.filename(path).map_ok(Path.display))
		# A read-only SQLite connection can leave shared-memory and WAL
		# companions. Ignore a companion only for a database in this run.
		found = names.map(|name| dir.join(name).display())
			.drop_if(|path| (path.ends_with(".db-shm") or path.ends_with(".db-wal")) and selected.contains(path.drop_suffix("-shm").drop_suffix("-wal")))
		Ok(CaptureCheck.verify_capture_set({ ran, found }))
	}

	## Both .dbconfig commands echo their state. Keep the result rows
	## tab-separated, and reject a shell that didn't disable both options.
	query! : Str, Str => Try(List(Str), Str)
	query! = |path, sql| {
		args = ["-batch", "-bail", "-readonly", "-noheader", "-tabs", "-cmd", ".dbconfig dqs_dml off", "-cmd", ".dbconfig dqs_ddl off", path]
		result = Cmd.new("/usr/bin/sqlite3").args(args.map(OsStr.from_str)).stdin(Bytes(sql.to_utf8())).timeout(Duration.seconds(60)).run!() ? |_| "could not start sqlite3"
		if result.status != Exited(0) {
			detail = Str.from_utf8_lossy(result.stderr_bytes).split_on("\n").first() ?? "query failed"
			return Err("sqlite3 ${detail}")
		}
		match Str.from_utf8_lossy(result.stdout_bytes).drop_suffix("\n").split_on("\n") {
			[dml, ddl, .. as lines] if dml.trim() == "dqs_dml off" and ddl.trim() == "dqs_ddl off" => Ok(lines)
			_ => Err("double-quoted string literals still enabled")
		}
	}

	## The ordinary recorded run and the poisoned Counter control must
	## both report the same peak on stderr as in their database.
	check_peak! : Str, Str => Try({}, Str)
	check_peak! = |path, stderr| {
		peak = match CaptureRun.query!(path, "SELECT value FROM metadata WHERE key='roc_peak_bytes';")? {
			[value] => value
			_ => return Err("Expected one recorded peak in ${path}.")
		}
		actual = stderr.split_on("\n").keep_if(|line| line.starts_with("  memory        ") and line.contains("peak Roc heap ")).map(|line| Str.join_with((line.split_on("peak Roc heap ").last() ?? "").drop_suffix(" bytes").split_on(","), ""))
		if (U64.from_str(peak) ?? 0) == 0 or actual != [peak] {
			return Err("The peak in the exit summary did not match the ${peak} bytes recorded in ${path}.")
		}
		Ok({})
	}

	merge : Report, Report -> Report
	merge = |total, item| {
		problems: total.problems.concat(item.problems),
		slow: total.slow + item.slow,
		longest: total.longest.concat(item.longest).sort_with(|a, b| if (a.ns > b.ns) Before else if (a.ns < b.ns) After else Same).take_first(5),
		writer_ns: total.writer_ns + item.writer_ns,
		check_ms: total.check_ms + item.check_ms,
	}

	check! : List(CaptureCheck.SpecMetadata) => Try(Report, _)
	check! = |runs| {
		if runs.is_empty() {
			return Ok(CaptureRun.empty)
		}
		started = Monotonic.now!()
		sql = Path.read_utf8!(Path.utf8("observatory/queries/gate.sql"))?
		query = Str.join_with(
			[
				sql,
				"SELECT 'stats', (SELECT count(*) FROM findings WHERE kind='slow'), coalesce(writer_active_ns,0) FROM recorder_health;",
				"SELECT 'sync', id, end_ns-start_ns FROM syncs ORDER BY end_ns-start_ns DESC, id LIMIT 5;",
			],
			"\n",
		)
		var $summary = CaptureRun.empty
		for run in runs {
			source = Path.read_utf8!(Path.utf8("${run.example}/${run.spec}"))?
			result = match CaptureRun.check_one!(run, source, query) {
				Ok(checked) => checked
				Err(problem) => { ..CaptureRun.empty, problems: [CaptureCheck.problem(run, { rule: "capture", detail: problem })] }
			}
			$summary = CaptureRun.merge($summary, result)
		}
		Ok({ ..$summary, check_ms: Monotonic.elapsed!(started).to_millis() })
	}

	check_one! : CaptureCheck.SpecMetadata, Str, Str => Try(Report, Str)
	check_one! = |meta, source, sql| {
		expected = CaptureCheck.parse_expectations(source) ? |BadCaptureComment({ line, .. })| "invalid capture comment on line ${line.to_str()}"
		path = meta.capture_path
		exists = Cmd.new("test").args(["-s", OsStr.from_str(path)]).run!() ? |_| "could not check the recording"
		if exists.status != Exited(0) {
			return Err("empty or missing database")
		}
		rows = match CaptureRun.query!(path, sql) {
			Ok(result) => result
			Err(message) => {
				# If SQLite cannot even read the schema, the UNION may
				# fail before it can report a failed integrity check.
				match CaptureRun.query!(path, "PRAGMA quick_check;") {
					Ok(["ok"]) => return Err(message)
					_ => {
						problem = CaptureCheck.problem(meta, { rule: "quick_check", detail: message })
						return Ok({ ..CaptureRun.empty, problems: [problem] })
					}
				}
			}
		}
		var $violations = []
		var $longest = []
		var $slow = 0
		var $writer = 0
		for row in rows {
			match row.split_on("\t") {
				["stats", count, active] => {
					$slow = U64.from_str(count) ? |_| "invalid finding count"
					$writer = U64.from_str(active) ? |_| "invalid writer time"
				}
				["sync", id, duration] => {
					ns = U64.from_str(duration) ? |_| "invalid sync time"
					number = U64.from_str(id) ? |_| "invalid sync id"
					$longest = $longest.append({ ns, id: number, spec: "${meta.example}/${meta.spec}" })
				}
				[rule, detail] => {
					$violations = $violations.append({ rule, detail })
				}
				_ => return Err("invalid gate query row")
			}
		}
		problems = CaptureCheck.judge_capture({ meta, expected, violations: $violations })
		Ok({ problems, slow: $slow, longest: $longest, writer_ns: $writer, check_ms: 0 })
	}

	## Music reads the very same clicks.lrc bytes as the first lrc parse
	## case. A turn includes the rest of the app and the engine, too.
	allocations! : List(CaptureCheck.SpecMetadata) => Try(List(Str), _)
	allocations! = |runs| {
		if System.target!().arch() == X64 {
			# roc-star checks the sources on Intel Macs without measuring.
			return Ok([])
		}
		match runs.find_first(|item| item.example == "examples/starter" and item.spec == "tests/specs/lyrics.scm") {
			Err(_) => Ok([])
			Ok(run) => {
				sql =
					\\WITH suite AS (
					\\    SELECT json_extract(value, '$.cases[0].metrics.allocs.median') AS allocations
					\\    FROM json_each(CAST(readfile('build/star/starter/.roc-star/bench/bench.json') AS TEXT), '$.workloads')
					\\    WHERE json_extract(value, '$.name')='lrc parse'
					\\)
					\\SELECT s.allocations, t.alloc_calls FROM suite s, turns t
					\\JOIN effects e ON e.turn_id=t.id WHERE e.kind=11 AND e.event='delivered';
				match CaptureRun.query!(run.capture_path, sql) {
					Ok([row]) => match row.split_on("\t") {
						[pure, total] if U64.from_str(pure).is_ok() and U64.from_str(total).is_ok() => {
							Stdout.line!("Music lyrics allocations: ${pure} for lrc parse, ${total} for the recorded file-response turn.")?
							Ok([])
						}
						_ => Ok(["Invalid allocation counts for Music in ${run.capture_path}."])
					}
					Err(message) => Ok(["Could not compare Music allocations in ${run.capture_path} (${message})."])
					_ => Ok(["Expected one lrc parse workload and one Music file-response turn in ${run.capture_path}."])
				}
			}
		}
	}

	print! : Report, U64 => Try({}, _)
	print! = |report, count| {
		Stdout.line!("Observatory: ${count.to_str()} specs, ${report.slow.to_str()} slow findings, ${(report.writer_ns // 1_000_000).to_str()} ms of writer work, ${report.check_ms.to_str()} ms checking captures.")?
		Stdout.line!("Slowest syncs (diagnostic only)")?
		for item in report.longest {
			Stdout.line!("  ${(item.ns // 1000).to_str()} us  ${item.spec}  sync ${item.id.to_str()}")?
		}
		Ok({})
	}
}

expect CaptureRun.metadata(".", "examples/foo-bar", "tests/specs/baz--qux.scm").capture_path != CaptureRun.metadata(".", "examples/foo-bar--baz", "tests/specs/qux.scm").capture_path
expect CaptureRun.metadata(".", "examples/foo+bar", "tests/specs/baz%2Bqux.scm").capture_path == "./build/observatory/examples+foo%2Bbar+baz%252Bqux.db"
