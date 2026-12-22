import cli.Cmd
import cli.Duration
import cli.Monotonic
import cli.OsStr
import cli.Path
import cli.Stdout
import cli.System
import CaptureCheck
import SpecCase
import SpecRun
import TestCost

## Only the gate owns this directory. Standalone model validation has its
## own temporary directory and cannot supply recordings to a later check.
CaptureRun := [].{

	Stage : { problems : List(Str), ran : List(SpecCase.Recording) }
	Report : { problems : List(Str), writer_ns : U64, check_ms : U64 }

	empty : Report
	empty = { problems: [], writer_ns: 0, check_ms: 0 }

	none : List(Str) -> Stage
	none = |problems| { problems, ran: [] }

	## Every run starts with an empty directory.
	prepare! : () => Try({}, _)
	prepare! = || {
		for dir in [SpecCase.directory, CaptureRun.first_directory] {
			if Path.exists!(Path.utf8(dir))? {
				Path.delete_all!(Path.utf8(dir))?
			}
		}
		if Path.exists!(Path.utf8("build/observatory.run"))? {
			Path.delete!(Path.utf8("build/observatory.run"))?
		}
		Path.create_all!(Path.utf8(SpecCase.directory))
	}

	## Where the recording of a spec that failed on time stays when the spec
	## runs again.
	first_directory : Str
	first_directory = "build/observatory-first"

	## Keep a recording there, and give its path.
	keep_first! : SpecCase.Recording => Try(Str, _)
	keep_first! = |run| {
		Path.create_all!(Path.utf8(CaptureRun.first_directory))?
		path = "${CaptureRun.first_directory}/${SpecCase.capture(run.example, run.spec)}"
		CaptureRun.copy_closed!(Path.utf8(run.capture_path), path)?
		Ok(path)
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
	## appeared.
	inventory! : List(SpecCase.Recording) => Try(List(Str), _)
	inventory! = |runs| {
		dir = Path.absolute!(Path.utf8(SpecCase.directory))?
		ran = runs.map(|item| item.capture_path)
		selected = Set.from_list(ran)
		names = Path.list!(dir)?.keep_oks(|path| Path.filename(path).map_ok(Path.display))
		# A read-only SQLite connection can leave shared-memory and WAL
		# companions. Ignore a companion only for a database in this run.
		found = names.drop_if(
			|name| name != database(name) and selected.contains(dir.join(database(name)).display()),
		).map(|name| dir.join(name).display())
		Ok(CaptureCheck.verify_capture_set({ ran, found }))
	}

	merge : Report, Report -> Report
	merge = |total, item| {
		problems: total.problems.concat(item.problems),
		writer_ns: total.writer_ns + item.writer_ns,
		check_ms: total.check_ms + item.check_ms,
	}

	## The checks of every recording, then what it cost.
	query! : () => Try(Str, _)
	query! = || {
		sql = Path.read_utf8!(Path.utf8("observatory/queries/gate.sql"))?
		Ok("${sql}\nSELECT 'writer', coalesce(writer_active_ns,0), '' FROM recorder_health;\nSELECT 'used', (SELECT CAST(value AS INTEGER) FROM metadata WHERE key='process_cpu_ns')/1000000, MAX(exited_ns)/1000000 FROM threads WHERE role='ui';")
	}

	check! : List(SpecCase.Recording), [Unlimited, Limited(TestCost.Limits)] => Try(Report, _)
	check! = |runs, limits| {
		if runs.is_empty() {
			return Ok(CaptureRun.empty)
		}
		started = Monotonic.now!()
		query = CaptureRun.query!()?
		var $summary = CaptureRun.empty
		for run in runs {
			result = match CaptureRun.check_one!(run, query, limits) {
				Ok(checked) => checked
				Err(problem) => { ..CaptureRun.empty, problems: [CaptureCheck.problem(run, { rule: "capture", detail: problem })] }
			}
			$summary = CaptureRun.merge($summary, result)
		}
		Ok({ ..$summary, check_ms: Monotonic.elapsed!(started).to_millis() })
	}

	check_one! : SpecCase.Recording, Str, [Unlimited, Limited(TestCost.Limits)] => Try(Report, Str)
	check_one! = |meta, sql, limits| {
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
		var $problems = []
		var $writer = 0
		for row in rows {
			match row.split_on("\t") {
				["writer", active, _] => {
					$writer = U64.from_str(active) ? |_| "invalid writer time"
				}
				["used", cpu, elapsed] => match limits {
					Unlimited => {}
					Limited(most) => {
						used = { cpu_ms: U64.from_str(cpu) ? |_| "no processor time", elapsed_ms: U64.from_str(elapsed) ? |_| "no end time" }
						match TestCost.problem(most, used) {
							Ok({}) => {}
							Err(problem) => {
								$problems = $problems.append("${meta.example}/${meta.spec} ${problem}")
							}
						}
					}
				}
				[rule, detail] => {
					$problems = $problems.append(CaptureCheck.problem(meta, { rule, detail }))
				}
				_ => return Err("invalid gate query row")
			}
		}
		Ok({ problems: $problems, writer_ns: $writer, check_ms: 0 })
	}

	## Judge each spec that ran at three sizes by how its counts grow, with
	## the query that `roc run macos observe` gives an app author. A run
	## with fewer than its three sizes is not judged, and says so.
	growth! : List(SpecCase.Recording) => Try(List(Str), _)
	growth! = |runs| {
		sql = Path.read_utf8!(Path.utf8("observatory/queries/growth.sql"))?
		sized = runs.keep_if(|run| SpecRun.source_file(run.spec) != run.spec)
		var $problems = []
		var $judged = 0.U64
		var $rest = sized
		while !$rest.is_empty() {
			{ example, spec, .. } = $rest.first() ?? { example: "", spec: "", capture_path: "" }
			file = SpecRun.source_file(spec)
			same = |run| run.example == example and SpecRun.source_file(run.spec) == file
			sizes = $rest.keep_if(same).sort_with(|a, b| if (SpecRun.run_size(a.spec) < SpecRun.run_size(b.spec)) Before else After)
			$rest = $rest.drop_if(same)
			match sizes {
				[small, medium, large] => {
					attach = |path, name| "ATTACH '${path.replace_each("'", "''")}' AS ${name};"
					match SpecCase.query!(small.capture_path, Str.join_with([attach(medium.capture_path, "medium"), attach(large.capture_path, "large"), sql], "\n")) {
						Err(message) => {
							$problems = $problems.append("${example}/${file}: could not compare its sizes (${message})")
						}
						Ok(found) => {
							$judged = $judged + 1
							$problems = $problems.concat(found.keep_oks(|row| SpecRun.growth_problem("${example}/${file}", row)))
						}
					}
				}
				_ => {
					$problems = $problems.append("${example}/${file}: ${sizes.len().to_str()} of its three sizes left a recording")
				}
			}
		}
		if $judged > 0 {
			Stdout.line!("Growth: judged ${$judged.to_str()} specs at three sizes each.")?
		}
		Ok($problems)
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
}

## The database a file belongs to: itself, or the one it accompanies.
database : Str -> Str
database = |name| name.drop_suffix("-shm").drop_suffix("-wal")
