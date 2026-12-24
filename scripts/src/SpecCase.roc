import cli.Cmd
import cli.Duration
import cli.Env
import cli.Monotonic
import cli.OsStr
import cli.Path
import cli.Sleep
import cli.Stdout
import Icon
import Jobs
import Repo
import Spec
import SpecFile
import SpecRun
import TcpServer

## Run one app's spec and keep its recording. Code that only judges a finished
## recording belongs in `CaptureRun` or the check script.
SpecCase := [].{

	## Built runs the program, Update rewrites its dumps and RunMode runs
	## `roc src/main.roc` in the app's directory without a recording.
	## `dir` and `program` are paths from the checkout's root.
	Run : { dir : Str, spec : Str, program : Str, bounds : Spec.Bounds, metrics : Bool, how : [Built, Update, RunMode] }

	## The database a spec's run leaves behind.
	Recording : { example : Str, spec : Str, capture_path : Str }

	directory : Str
	directory = "build/observatory"

	## The recording's file name. Escape the escape character and separator
	## before flattening, so that no two specs share one.
	capture : Str, Str -> Str
	capture = |dir, spec| "${"${dir}/${spec.drop_prefix("tests/specs/").drop_suffix(".scm")}".replace_each("%", "%25").replace_each("+", "%2B").replace_each("/", "+")}.db"

	metadata : Str, Str, Str -> Recording
	metadata = |root, example, spec| { example, spec, capture_path: "${root}/${SpecCase.directory}/${SpecCase.capture(example, spec)}" }

	## Where the recording of a spec stays when the spec runs again.
	first_directory : Str
	first_directory = "build/observatory-first"

	## Keep a recording there, and give its path. `why` keeps the two reasons
	## to run a spec again apart.
	keep_first! : Recording, [Unsure, LostDrag] => Try(Str, _)
	keep_first! = |run, why| {
		Path.create_all!(Path.utf8(SpecCase.first_directory))?
		name = SpecCase.capture(run.example, run.spec)
		path = "${SpecCase.first_directory}/${if (why == LostDrag) "${name.drop_suffix(".db")}.lost-drag.db" else name}"
		SpecCase.copy_closed!(Path.utf8(run.capture_path), path)?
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

	## Make room for a second recording, and give the path of the first.
	set_aside! : Run => Try(Str, _)
	set_aside! = |{ dir, spec, .. }| {
		path = SpecCase.keep_first!(SpecCase.metadata(".", dir, spec), LostDrag)?
		SpecCase.clear!(dir, spec)?
		Ok(path)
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

	settings : Recording -> (Str, Str)
	settings = |run| ("ROC_HOST_OBSERVE", "lossless,sentry,to=${run.capture_path}")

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
		peak = match SpecCase.query!(path, "SELECT value FROM metadata WHERE key='roc_peak_bytes';")? {
			[value] => value
			_ => return Err("Expected one recorded peak in ${path}.")
		}
		actual = stderr.split_on("\n").keep_if(|line| line.starts_with("  memory        ") and line.contains("peak Roc heap ")).map(|line| Str.join_with((line.split_on("peak Roc heap ").last() ?? "").drop_suffix(" bytes").split_on(","), ""))
		if (U64.from_str(peak) ?? 0) == 0 or actual != [peak] {
			return Err("The peak in the exit summary did not match the ${peak} bytes recorded in ${path}.")
		}
		Ok({})
	}

	Verdict : Try([Passed, Recorded, NotRun(Str)], Str)

	## The bounds that a run of a spec file kept, whichever of its sizes it had.
	Kept : { file : Str, held : List(Spec.Held) }

	run! : Run => Try(Verdict, _)
	run! = |run| {
		started = SpecCase.start!(run)?
		SpecCase.end!(run, started, First).map_ok(|ended| ended.verdict)
	}

	## Run specs at most `limit` at once. They share only their program,
	## because a spec supplies the storage and files that its app sees. Print
	## each result as its run ends, and give the problems and the bounds kept.
	## A spec whose drag macOS lost runs once more after all others,
	## with no other beside it.
	run_all! : U64, List(Run), Bool => Try({ problems : List(Str), kept : List(Kept) }, _)
	run_all! = |limit, runs, colour| TcpServer.during!(runs.map(|{ dir, spec, .. }| { dir, spec }), || SpecCase.run_each!(limit, runs, colour))

	run_each! : U64, List(Run), Bool => Try({ problems : List(Str), kept : List(Kept) }, _)
	run_each! = |limit, runs, colour| {
		began = Monotonic.now!()
		var $problems = []
		var $not_run = []
		var $kept = []
		var $ended = 0
		var $waiting = runs.map(|run| { run, turn: First, first: "" })
		var $running = []
		var $lost = []
		while !$waiting.is_empty() or !$running.is_empty() or !$lost.is_empty() {
			if $waiting.is_empty() and $running.is_empty() {
				$waiting = $lost.take_first(1)
				$lost = $lost.drop_first(1)
			}
			while $running.len() < limit and !$waiting.is_empty() {
				for case in $waiting.take_first(1) {
					started = Monotonic.now!()
					$running = $running.append((case, SpecCase.start!(case.run)?, started))
				}
				$waiting = $waiting.drop_first(1)
			}
			var $still = []
			for (case, child, started) in $running {
				{ run, turn, first } = case
				if SpecCase.is_running!(child) {
					$still = $still.append((case, child, started))
				} else {
					ms = Monotonic.elapsed!(started).to_millis()
					over = SpecCase.end!(run, child, turn)?
					{ held, .. } = over
					# A recording that can't be kept fails its own spec only.
					(verdict, runs_again, aside) = if over.runs_again and run.how != RunMode {
						match SpecCase.set_aside!(run) {
							Ok(path) => (over.verdict, Bool.True, path)
							Err(problem) => (Err("macOS lost its drag, and its recording could not be kept: ${Str.inspect(problem)}"), Bool.False, "")
						}
					} else {
						(over.verdict, over.runs_again, "")
					}
					name = "${run.dir}/${run.spec}"
					if runs_again {
						Stdout.line!("LOST ${name}: ${SpecRun.put_off}")?
						$lost = $lost.append({ run, turn: Repeated, first: aside })
					} else {
						$kept = $kept.append({ file: "${run.dir}/${SpecFile.source_file(run.spec)}", held })
						$ended = $ended + 1
						label = match verdict {
							Ok(Passed) => "PASS"
							Ok(Recorded) => "SAVE"
							Ok(NotRun(_)) => "SKIP"
							Err(_) => "FAIL"
						}
						Stdout.line!(Repo.progress({ index: $ended, total: runs.len(), name, outcome: Repo.paint(label, colour), ms }))?
						if turn == Repeated {
							Stdout.line!("  ${SpecRun.repeated}${if (first.is_empty()) "" else " The first recording is in ${first}."}")?
						}
						match verdict {
							Ok(NotRun(why)) => {
								$not_run = $not_run.append("  ${name}: ${why}")
							}
							Ok(_) => {}
							Err(problem) => {
								$problems = $problems.append("${name}: ${problem}")
							}
						}
					}
				}
			}
			$running = $still
			if !$running.is_empty() {
				Sleep.millis!(5)?
			}
		}
		missed = if ($not_run.is_empty()) "" else ", ${$not_run.len().to_str()} not run on this Mac"
		Stdout.line!("Summary: ${(runs.len() - $problems.len() - $not_run.len()).to_str()} passed, ${$problems.len().to_str()} failed${missed} in ${Repo.millis(Monotonic.elapsed!(began).to_millis())}")?
		for line in $not_run {
			Stdout.line!(line)?
		}
		Ok({ problems: $problems, kept: $kept })
	}

	is_running! : [Unbuilt(Str), Begun([Ended(SpecRun.Result), Started(SpecRun.Running)])] => Bool
	is_running! = |started|
		match started {
			Begun(Started({ child, .. })) => match child.poll!() {
				Ok(Running) => Bool.True
				_ => Bool.False
			}
			_ => Bool.False
		}

	start! : Run => Try([Unbuilt(Str), Begun([Ended(SpecRun.Result), Started(SpecRun.Running)])], _)
	start! = |{ dir, spec, program, bounds, metrics, how }| {
		root = Env.cwd!().map_ok(|cwd| cwd.display()) ?? "."
		if how != RunMode and !(Path.exists!(Path.utf8(program))?) {
			return Ok(Unbuilt("${program} is not built: run the `build` stage first"))
		}
		recording = SpecCase.metadata(root, dir, spec)
		observe = if (how == RunMode) [] else [SpecCase.settings(recording)]
		assets = SpecCase.assets!(root, dir, program)
		(runner, args) = if (how == RunMode) ("roc", ["src/main.roc"]) else ("${root}/${program}", [])
		# Give the effects fixture a synthetic process value so the spec must isolate it.
		env = if dir == "tests/apps/effects" {
			[("MACOS_FIXTURE_FLAG", "from the process")]
		} else if is_surface_shot(dir, spec) {
			[("ROC_APPEARANCE", "light")]
		} else {
			[]
		}
		app_dir = "${root}/${dir}"
		Ok(Begun(SpecRun.start!({ program: runner, dir: app_dir, spec, update: how == Update, bounds, metrics: how != RunMode and metrics, failure_shot: NoFailureShot, args, env: env.concat(assets).concat(observe) }, Path.utf8("${app_dir}/${spec}"))?))
	}

	## Where `program` finds the assets of the app in `dir`: a smoke program is
	## not beside them.
	assets! : Str, Str, Str => List((Str, Str))
	assets! = |root, dir, program| {
		apart = !program.starts_with("${dir}/")
		if (apart and (Path.is_dir!(Path.utf8("${dir}/assets")) ?? Bool.False)) [("ROC_ASSETS", "${root}/${dir}/assets")] else []
	}

	end! : Run, [Unbuilt(Str), Begun([Ended(SpecRun.Result), Started(SpecRun.Running)])], SpecRun.Turn => Try({ verdict : Verdict, held : List(Spec.Held), runs_again : Bool }, _)
	end! = |{ dir, spec, how, .. }, started, turn| {
		result = match started {
			Unbuilt(problem) => return Ok({ verdict: Err(problem), held: [], runs_again: Bool.False })
			Begun(Ended(refusal)) => refusal
			Begun(Started(running)) => SpecRun.end!(running)?
		}
		{ outcome, held, shots, stderr, .. } = result
		root = Env.cwd!().map_ok(|cwd| cwd.display()) ?? "."
		recording = SpecCase.metadata(root, dir, spec)
		if !is_failed(outcome) {
			if how != RunMode {
				match SpecCase.check_peak!(recording.capture_path, stderr) {
					Ok({}) => {}
					Err(message) => return Ok({ verdict: Err(message), held: [], runs_again: Bool.False })
				}
			}
			for shot in shots {
				match check_screenshot!(dir, shot) {
					Ok({}) => {}
					Err(problem) => return Ok({ verdict: Err(problem), held: [], runs_again: Bool.False })
				}
				if is_surface_shot(dir, spec) {
					match check_surface_screenshot!("${dir}/${shot.path}") {
						Ok({}) => {}
						Err(problem) => return Ok({ verdict: Err(problem), held: [], runs_again: Bool.False })
					}
				}

				if dir.starts_with("examples/") and shot.path.ends_with("/readme.png") and (Env.var_str!(OsStr.from_str("REFRESH_EXAMPLE_SCREENSHOTS")) ?? "") == "1" {
					# Written, not read, so its directory is not part of the path.
					images = "docs/images"
					image = "${images}/${dir.drop_prefix("examples/")}.png"
					Path.copy!(Path.utf8("${dir}/${shot.path}"), Path.utf8(image))?
					Stdout.line!("wrote ${image}")?
				}
			}
		}
		verdict = match outcome {
			Measured(lines) => {
				Stdout.line!(Str.join_with(lines.map(|line| "${dir}/${line}"), "\n"))?
				Ok(Passed)
			}
			Passed => Ok(Passed)
			Updated => Ok(Recorded)
			NotRun(why) => Ok(NotRun(why))
			Failed(problems) => Err(Str.join_with(problems, "\n  "))
		}
		Ok({ verdict, held, runs_again: SpecRun.runs_again(result, turn) })
	}
}

is_surface_shot : Str, Str -> Bool
is_surface_shot = |dir, spec| dir == "tests/apps/surface" and spec.starts_with("tests/specs/screenshot-")

is_failed : SpecRun.Outcome -> Bool
is_failed = |outcome|
	match outcome {
		Failed(_) => Bool.True
		_ => Bool.False
	}

## Check the file format and the size expected from the window's backing scale.
check_screenshot! : Str, SpecRun.Shot => Try({}, Str)
check_screenshot! = |dir, { path, width, height }| {
	bytes = Path.read_bytes!(Path.utf8("${dir}/${path}")) ? |_| "could not read ${path}"
	signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
	if bytes.take_first(8) != signature or bytes.drop_first(12).take_first(4) != "IHDR".to_utf8() {
		return Err("${path} is not a PNG")
	}
	actual = (Icon.be32(bytes, 16), Icon.be32(bytes, 20))
	if actual != (width, height) {
		return Err("${path} is ${Str.inspect(actual)} pixels, expected ${width.to_str()} × ${height.to_str()}")
	}
	Ok({})
}

## Decode the fixture's PNG and sample the same marker and trail as its probe.
check_surface_screenshot! : Str => Try({}, Str)
check_surface_screenshot! = |path| {
	checker = "build/check-surface-screenshot"
	source = "scripts/check_surface_screenshot.swift"
	Jobs.check(Jobs.run!(1, [{ name: checker, steps: [Jobs.step("xcrun", ["swiftc", source, "-o", checker])] }])?)?
	checked = Cmd.new(OsStr.from_str(checker)).args([OsStr.from_str(path)]).run!() ? |_| "could not start the surface screenshot pixel check"
	if checked.status == Exited(0) {
		Ok({})
	} else {
		Err(Str.from_utf8_lossy(checked.stderr_bytes).trim())
	}
}

expect SpecCase.metadata(".", "examples/foo-bar", "tests/specs/baz--qux.scm").capture_path != SpecCase.metadata(".", "examples/foo-bar--baz", "tests/specs/qux.scm").capture_path
expect SpecCase.metadata(".", "examples/foo+bar", "tests/specs/baz%2Bqux.scm").capture_path == "./build/observatory/examples+foo%2Bbar+baz%252Bqux.db"
