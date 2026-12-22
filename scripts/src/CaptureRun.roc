import cli.Cmd
import cli.Duration
import cli.Monotonic
import cli.OsStr
import cli.Path
import cli.Stdout
import cli.System
import CaptureCheck
import Programs
import Reuse
import SpecCase

## Only the gate owns this directory. Standalone model validation has its
## own temporary directory and cannot supply recordings to a later check.
CaptureRun := [].{

	## `ran` recorded now and `reused` passed in an earlier smoke run with the
	## same inputs. The checks judge both. `passes` holds what to record once
	## the stage and the run's recordings have passed.
	Stage : { problems : List(Str), ran : List(SpecCase.Recording), reused : List(SpecCase.Recording), passes : List(Reuse.Pass) }
	Pass : { ns : U64, id : U64, spec : Str }
	Report : { problems : List(Str), slow : U64, longest : List(Pass), writer_ns : U64, check_ms : U64 }

	empty : Report
	empty = { problems: [], slow: 0, longest: [], writer_ns: 0, check_ms: 0 }

	none : List(Str) -> Stage
	none = |problems| { problems, ran: [], reused: [], passes: [] }

	## Name what a spec's result is recorded under after its recording.
	result_name : Str, Str -> Str
	result_name = |dir, spec| "spec/${SpecCase.capture(dir, spec)}"

	## The gate starts with an empty directory. A smoke run keeps the
	## recording of each spec that passed before and still exists. Give the
	## recordings that were kept, for `inventory!`.
	prepare! : Programs.Keep => Try(List(Str), _)
	prepare! = |keep| {
		dir = Path.utf8(SpecCase.directory)
		if keep == Rerun and Path.exists!(dir)? {
			Path.delete_all!(dir)?
		}
		Path.create_all!(dir)?
		var $kept = []
		for path in Path.list!(dir)? {
			name = Path.filename(path).map_ok(Path.display) ?? ""
			spec = (Reuse.recorded!("spec/${database(name)}") ?? "").split_on("\n").first() ?? ""
			if spec.starts_with("spec ") and (Path.is_file!(Path.utf8(spec.drop_prefix("spec "))) ?? Bool.False) {
				$kept = $kept.append(name)
			} else {
				Path.delete!(path)?
			}
		}
		Ok($kept)
	}

	## Remove a spec's recording before it runs again, so that an old one
	## cannot stand in for a missing one.
	clear! : Str, Str => Try({}, _)
	clear! = |dir, spec| {
		for suffix in ["", "-shm", "-wal"] {
			path = Path.utf8("${SpecCase.directory}/${SpecCase.capture(dir, spec)}${suffix}")
			if Path.exists!(path)? {
				Path.delete!(path)?
			}
		}
		Ok({})
	}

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

	## Every spec this run judged has one recording, and nothing else
	## appeared. `kept` were there before, from stages or apps this run did
	## not select.
	inventory! : List(SpecCase.Recording), List(Str) => Try(List(Str), _)
	inventory! = |runs, kept| {
		dir = Path.absolute!(Path.utf8(SpecCase.directory))?
		ran = runs.map(|item| item.capture_path)
		selected = Set.from_list(ran)
		names = Path.list!(dir)?.keep_oks(|path| Path.filename(path).map_ok(Path.display))
		# A read-only SQLite connection can leave shared-memory and WAL
		# companions. Ignore a companion only for a database in this run.
		found = names.drop_if(
			|name| {
				selected_here = selected.contains(dir.join(database(name)).display())
				if (selected_here) name != database(name) else kept.contains(name)
			},
		).map(|name| dir.join(name).display())
		Ok(CaptureCheck.verify_capture_set({ ran, found }))
	}

	merge : Report, Report -> Report
	merge = |total, item| {
		problems: total.problems.concat(item.problems),
		slow: total.slow + item.slow,
		longest: total.longest.concat(item.longest).sort_with(|a, b| if (a.ns > b.ns) Before else if (a.ns < b.ns) After else Same).take_first(5),
		writer_ns: total.writer_ns + item.writer_ns,
		check_ms: total.check_ms + item.check_ms,
	}

	check! : List(SpecCase.Recording) => Try(Report, _)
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

	check_one! : SpecCase.Recording, Str, Str => Try(Report, Str)
	check_one! = |meta, source, sql| {
		expected = CaptureCheck.parse_expectations(source) ? |BadCaptureComment({ line, .. })| "invalid capture comment on line ${line.to_str()}"
		path = meta.capture_path
		exists = Cmd.new("test").args(["-s", OsStr.from_str(path)]).run!() ? |_| "could not check the recording"
		if exists.status != Exited(0) {
			return Err("empty or missing database")
		}
		rows = match SpecCase.query!(path, sql) {
			Ok(result) => result
			Err(message) => {
				# If SQLite cannot even read the schema, the UNION may
				# fail before it can report a failed integrity check.
				match SpecCase.query!(path, "PRAGMA quick_check;") {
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
	allocations! : List(SpecCase.Recording) => Try(List(Str), _)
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
				match SpecCase.query!(run.capture_path, sql) {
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

## The database a file belongs to: itself, or the one it accompanies.
database : Str -> Str
database = |name| name.drop_suffix("-shm").drop_suffix("-wal")
