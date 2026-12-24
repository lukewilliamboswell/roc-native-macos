import cli.Cmd
import cli.Duration
import cli.OsStr
import cli.Path
import Meta
import Spec
import SpecFile

## Run one spec (`Spec.roc`) against a built program: lower its steps into
## standard input, run the program from the app's directory, and judge what it
## printed. `roc run macos test` runs an app's specs with it, and the
## repository's scripts their examples'.
##
## `scripts/src/SpecRun.roc` is a byte-identical copy of `cli/SpecRun.roc`,
## and `check` fails when the two differ. Change this one, then copy it.
SpecRun := [].{

	## What a spec came to: it passed, `--update` rewrote its trees or
	## lowered its allocation bounds (and everything else held), why this Mac
	## cannot run it from some step on, why it failed, one line per problem, or with `metrics` what it measured, one
	## line per step that expects a metric and one for the whole run.
	Outcome : [Passed, Updated, NotRun(Str), Failed(List(Str)), Measured(List(Str))]

	## How to run it: the program, the app's directory it runs from, the
	## spec's path relative to that directory, whether to rewrite its dumps
	## and bounds, which bounds are judged, and whether to only measure.
	## It can also set the program's arguments and extra environment.
	Run : { program : Str, dir : Str, spec : Str, update : Bool, bounds : Spec.Bounds, metrics : Bool, failure_shot : Spec.FailureShot, args : List(Str), env : List((Str, Str)) }

	## The runs of a spec file: itself, or one for each of its sizes, named
	## `list@1000.scm` for `list.scm`. A file that cannot be read or parsed
	## has one run, which reports why.
	runs! : Str => List(Str)
	runs! = |path|
		match SpecRun.load!(path) {
			Ok({ parsed: Ok({ setup: { sizes: Each({ small, medium, large, .. }), .. }, .. }), .. }) => [small, medium, large].map(|size| "${path.drop_suffix(".scm")}@${size.to_str()}.scm")
			_ => [path]
		}

	## Read a run's spec, and parse it at the run's size.
	load! : Str => Try({ source : Str, parsed : Try(Spec.Parsed, Spec.Problem) }, _)
	load! = |run| {
		source = Path.read_utf8!(Path.utf8(SpecFile.source_file(run)))?
		Ok({ source, parsed: SpecFile.parse(run, source) })
	}

	## Parse a spec file, for `--check`: its problem as `file:line:col: …`.
	check! : Str, Str => Try({}, Str)
	check! = |dir, spec| {
		source = Path.read_utf8!(Path.utf8("${dir}/${spec}")) ? |_| "${spec}: could not be read"
		match Spec.parse(source) {
			Ok(_) => Ok({})
			Err(problem) => Err(SpecFile.located(spec, problem))
		}
	}

	## The result of the run, the measurements of any bounds it did not judge,
	## and the bounds that it kept when everything held. `lost_drag` is whether
	## it failed only because macOS lost the drag of a window's edge.
	Result : { outcome : Outcome, reported : List(Str), held : List(Spec.Held), shots : List(Shot), stderr : Str, lost_drag : Bool }

	## Which run of a spec this is. The first can lose a drag, and then the
	## spec runs once more after all others, with no other spec of the run beside
	## it. That result counts.
	Turn : [First, Repeated]

	runs_again : Result, Turn -> Bool
	runs_again = |{ lost_drag, .. }, turn| lost_drag and turn == First

	## What a runner says when it puts a spec off, and with the result.
	put_off : Str
	put_off = "macOS lost the drag of the window's edge, so this spec runs once more at the end, with no other spec of this run beside it."
	repeated : Str
	repeated = "Ran once more, with no other spec of this run beside it, because macOS lost the drag of the window's edge the first time."

	## A saved image and its expected size in backing pixels.
	Shot : { path : Str, width : U32, height : U32 }

	run! : Run => Try(Result, _)
	run! = |run| SpecRun.run_at!(run, Path.utf8("${run.dir}/${run.spec}"))

	## Screenshots, demo recordings and the database share the same safe spec stem.
	spec_output : Path.Path -> Try(Str, [RecordingSpecName(Str)])
	spec_output = |path| {
		filename = Path.filename(path).map_ok(Path.display) ?? ""
		name = filename.drop_suffix(".scm")
		if ["", ".", ".."].contains(name) {
			return Err(RecordingSpecName(filename))
		}
		Ok(".macos/specs/${name}")
	}

	## Call after acquiring the spec output lock in the app tool.
	prepare! : Str, Str => Try({}, Str)
	prepare! = |dir, relative| clear_shots!(dir, relative)

	## The PNG names owned by the last complete demo in this directory.
	## Refuse an ambiguous index before changing any existing output.
	recorded_frames! : Str => Try(List(Str), Str)
	recorded_frames! = |directory| {
		manifest = Path.utf8("${directory}/frames.txt")
		match Path.type!(manifest) {
			Ok(IsFile) => {
				text = Path.read_utf8!(manifest) ? |_| "could not read ${directory}/frames.txt"
				frames = Spec.parse_frames_txt(text) ? |_| "the recording index ${directory}/frames.txt is invalid"
				Ok(frames.map(|frame| frame.file))
			}
			Err(PathErr(NotFound, _)) => Ok([])
			Err(_) => Err("could not inspect ${directory}/frames.txt")
			Ok(_) => Err("${directory}/frames.txt is not a regular file")
		}
	}

	## Run with a spec path as seen by the tool. The app starts in dir.
	run_at! : Run, Path.Path => Try(Result, _)
	run_at! = |run, path|
		match SpecRun.start!(run, path)? {
			Ended(result) => Ok(result)
			Started(running) => SpecRun.end!(running)
		}

	## A spec whose app is running, and what is needed to judge it.
	Running : { run : Run, path : Path.Path, source : Str, parsed : Spec.Parsed, out : Str, child : Cmd.Child }

	## Start a spec's app. A spec that cannot run has ended with its result.
	start! : Run, Path.Path => Try([Ended(Result), Started(Running)], _)
	start! = |run, path| {
		out = match SpecRun.spec_output(path) {
			Ok(found) => found
			Err(_) => return Ok(Ended(refused("${run.spec}: choose a filename with a name before .scm")))
		}
		match SpecRun.prepare!(run.dir, out) {
			Ok({}) => {}
			Err(problem) => return Ok(Ended(refused("${run.spec}: ${problem}")))
		}
		{ source, parsed: loaded } = SpecRun.load!(path.display())?
		match loaded {
			Ok(parsed) =>
				match SpecRun.launch!(run, parsed, out)? {
					Refused(result) => Ok(Ended(SpecRun.finish!(run, result, out)?))
					Launched(child) => Ok(Started({ run, path, source, parsed, out, child }))
				}
			Err(problem) => Ok(Ended(refused(SpecFile.located(run.spec, problem))))
		}
	}

	## Wait for a started spec's app and judge what it printed.
	end! : Running => Try(Result, _)
	end! = |{ run, path, source, parsed, out, child }| {
		result = SpecRun.settle!(run, path, source, parsed, out, child)?
		SpecRun.finish!(run, result, out)
	}

	## Keep the failure image only for a final failure, including any
	## recording problem reported after the host exits.
	finish! : Run, Result, Str => Try(Result, _)
	finish! = |options, result, relative| {
		failure = "${relative}/failure.png"
		image = Path.utf8("${options.dir}/${failure}")
		if options.failure_shot == SaveFailureShot and (Path.is_file!(image) ?? Bool.False) {
			match result.outcome {
				Failed(problems) => return Ok({ ..result, outcome: Failed(problems.append("Screenshot: ${failure}")) })
				_ => Path.delete!(image)?
			}
		}
		Ok(result)
	}

	## Run the same parsed source that the caller validated before preparing outputs.
	run_parsed! : Run, Path.Path, Str, Spec.Parsed, Str => Try(Result, _)
	run_parsed! = |run, path, source, parsed, out|
		match SpecRun.launch!(run, parsed, out)? {
			Refused(result) => Ok(result)
			Launched(child) => SpecRun.settle!(run, path, source, parsed, out, child)
		}

	launch! : Run, Spec.Parsed, Str => Try([Launched(Cmd.Child), Refused(Result)], _)
	launch! = |{ program, dir, spec, metrics, failure_shot, args, env, .. }, parsed, out| {
		# Only runs that may take screenshots need an image directory.
		capture = failure_shot == SaveFailureShot or parsed.steps.any(
			|step| match step.op {
				Screenshot(_) => Bool.True
				_ => Bool.False
			},
		)
		if capture {
			frames = match SpecRun.recorded_frames!("${dir}/${out}") {
				Ok(found) => found
				Err(problem) => return Ok(Refused(refused("${spec}: ${problem}")))
			}
			for step in parsed.steps {
				match step.op {
					Screenshot(name) => {
						file = "${Spec.ShotName.to_str(name)}.png"
						if frames.contains(file.with_ascii_lowercased()) {
							problem = { pos: step.pos, message: "the screenshot would replace a demo frame at ${out}/${file}" }
							return Ok(Refused(refused(SpecFile.located(spec, problem))))
						}
					}
					_ => {}
				}
			}
		}
		setup_out = if (capture) out else ""
		# An explicit observatory sink is passed through the launch environment.
		observe = env.any(|(key, setting)| key == "ROC_HOST_OBSERVE" and spec_capture(setting))
		lowered = if observe {
			Spec.lower_observed(parsed, { out: setup_out, failure_shot, metrics, file: spec, digest: SpecFile.digest(parsed) })
		} else {
			Spec.lower_with(parsed, { out: setup_out, failure_shot, metrics, recording: NoRecording })
		}
		metadata = Path.utf8("${dir}/${Meta.file}")
		fields = if Path.exists!(metadata) ?? Bool.False {
			match Meta.from_json(Path.read_utf8!(metadata)?) {
				Ok(found) => found
				Err(_) => return Ok(Refused(refused("${spec}: ${Meta.file} is not valid; `test --check` says why")))
			}
		} else {
			Meta.none
		}
		input = match fields.sandbox {
			NoSandbox => lowered
			Sandboxed(grants) => Spec.in_sandbox(lowered, grants.map(Meta.SandboxGrant.to_str))
		}
		if observe and input.count_utf8_bytes() > Spec.input_limit {
			return Ok(Refused(refused("${spec}: the observed spec steps exceed the 1 MiB input limit")))
		}
		command = Cmd.new(OsStr.from_str(program))
			.args(SpecRun.arguments(args).map(OsStr.from_str))
			.cwd(Path.utf8(dir))
			.envs(env.map(|(k, v)| (OsStr.from_str(k), OsStr.from_str(v))))
			.stdin(Bytes(input.to_utf8()))
			.timeout(Duration.seconds(120))
		match command.stdout(Capture).stderr(Capture).spawn!() {
			Ok(child) => Ok(Launched(child))
			Err(CmdErr(error)) => Ok(Refused(refused("${spec}: the app did not start: ${Str.inspect(error)}")))
			Err(Interrupted) => Ok(Refused(refused("${spec}: interrupted")))
		}
	}

	settle! : Run, Path.Path, Str, Spec.Parsed, Str, Cmd.Child => Try(Result, _)
	settle! = |{ spec, update: asked, bounds, metrics, .. }, path, source, parsed, out, child| {
		# One size's trees and counts would not hold at the others.
		sized_once = asked and parsed.setup.sizes == Once
		output = match child.wait!() {
			Ok(done) => done
			Err(CmdErr(error)) => return Ok(refused("${spec}: the app did not finish: ${Str.inspect(error)}"))
			Err(Interrupted) => return Ok(refused("${spec}: interrupted"))
			Err(Closed) => return Ok(refused("${spec}: the app was closed before it finished"))
		}
		stderr = Str.from_utf8_lossy(output.stderr_bytes)
		run = Spec.read_run(Str.from_utf8_lossy(output.stdout_bytes))
		update = sized_once and run.skipped.is_err()
		shots = parsed.steps.keep_oks(
			|step| match step.op {
				Screenshot(name) => {
					record = run.observed.find_first(|row| row.step == step.number) ? |_| NotTaken
					{ width, height } = Spec.shot_dimensions(record.lines) ? |_| NotTaken
					Ok({ path: "${out}/${Spec.ShotName.to_str(name)}.png", width, height })
				}
				_ => Err(NotTaken)
			},
		)
		if metrics and output.status == Exited(0) and run.done and run.skipped.is_err() {
			return Ok({ outcome: Measured(Spec.measure(parsed, run).map(|{ pos, text }| SpecFile.located(spec, { pos, message: text }))), reported: [], held: [], shots, stderr, lost_drag: Bool.False })
		}
		(judged, wrote) = if update and output.status == Exited(0) and run.done {
			rewritten = Spec.update(source, parsed, run, bounds)
			if rewritten == source {
				(parsed, Bool.False)
			} else {
				match Spec.parse(rewritten) {
					Ok(again) => {
						Path.write_utf8!(path, rewritten)?
						(again, Bool.True)
					}
					Err(problem) => return Ok({ outcome: Failed([SpecFile.located(spec, { ..problem, message: "could not record the updated spec because ${problem.message}" })]), reported: [], held: [], shots, stderr, lost_drag: Bool.False })
				}
			}
		} else {
			(parsed, Bool.False)
		}
		{ problems, reported, held } = Spec.judge(judged, run, bounds)
		stopped = match output.status {
			Exited(0) => []
			Exited(code) => ["${spec}: the app exited with code ${code.to_str()}"]
			Signaled(signal) => ["${spec}: the app stopped on signal ${signal.to_str()}"]
		}
		all = problems.map(|problem| SpecFile.located(spec, problem)).concat(stopped)
		outcome = if all.is_empty() {
			match run.skipped {
				Ok({ why, .. }) => NotRun(why)
				Err(_) => if (wrote) Updated else Passed
			}
		} else {
			Failed(all.concat(SpecFile.tail(stderr)))
		}
		Ok({ outcome, reported: reported.map(|line| SpecFile.located(spec, line)), held: if (all.is_empty()) held else [], shots, stderr, lost_drag: output.status == Exited(1) and Spec.lost_drag(judged, run, problems) })
	}

	## The bounds that the runs of each spec file kept, a list for each run.
	by_file : List({ file : Str, held : List(Spec.Held) }) -> List({ file : Str, runs : List(List(Spec.Held)) })
	by_file = |kept|
		kept.fold([], |files, { file, .. }| if (files.contains(file)) files else files.append(file))
			.map(|file| { file, runs: kept.keep_if(|run| run.file == file).map(|run| run.held) })

	## Lower each loose bound of the spec at `path` to the highest that
	## its runs counted, and say whether that changed it. One size's count
	## would not hold at the others, so this comes after the last of them.
	lower! : Str, List(List(Spec.Held)) => Try(Bool, _)
	lower! = |path, runs| {
		numbers = Spec.loose(runs).map(|{ pos, count, .. }| { pos, to: count.to_str() })
		SpecRun.rewrite!(path, |source| Spec.rewrite(source, numbers))
	}

	## Write a spec anew when `change` makes a difference to it.
	rewrite! : Str, (Str -> Str) => Try(Bool, _)
	rewrite! = |path, change| {
		source = Path.read_utf8!(Path.utf8(path))?
		changed = change(source)
		if changed != source {
			Path.write_utf8!(Path.utf8(path), changed)?
		}
		Ok(changed != source)
	}

	## The app starts in its own directory. A launcher such as Roc can
	## take its own arguments before the host's.
	arguments : List(Str) -> List(Str)
	arguments = |prefix| prefix.concat(["--spec", "."])

	## Whether the spec at `path` is a demo, `(demo …)`: a recording with
	## real effects and real waits, which `test` and the check parse but never
	## run. A spec that cannot be read or parsed is not a demo, so running it
	## reports why.
	is_demo! : Str => Bool
	is_demo! = |path|
		match Path.read_utf8!(Path.utf8(path)) {
			Ok(source) => Spec.parse(source).map_ok(|parsed| parsed.demo) ?? Bool.False
			Err(_) => Bool.False
		}

	## The runs of the tests among `specs`, paths relative to `dir`, in
	## order: every size of every one but the demos.
	tests! : Str, List(Str) => List(Str)
	tests! = |dir, specs| {
		var $kept = []
		for spec in specs {
			if !SpecRun.is_demo!("${dir}/${spec}") {
				$kept = $kept.concat(SpecRun.runs!("${dir}/${spec}").map(|run| run.drop_prefix("${dir}/")))
			}
		}
		$kept
	}
}

refused : Str -> SpecRun.Result
refused = |problem| { outcome: Failed([problem]), reported: [], held: [], shots: [], stderr: "", lost_drag: Bool.False }

## Only the first run is repeated, and only for a lost drag.
expect {
	failed = refused("a problem")
	lost = { ..failed, lost_drag: Bool.True }
	SpecRun.runs_again(lost, First) and !SpecRun.runs_again(lost, Repeated) and !SpecRun.runs_again(failed, First)
}

## Clear screenshot PNGs, preserving the frames listed by a demo's index.
## Leave the observatory database in place and never follow redirected directories.
clear_shots! : Str, Str => Try({}, Str)
clear_shots! = |dir, out| {
	for folder in [".macos", ".macos/specs"] {
		path = Path.utf8("${dir}/${folder}")
		if Path.is_sym_link!(path) ? |error| "could not inspect ${folder}: ${Str.inspect(error)}" {
			return Err("cannot clear screenshot output through a symbolic link at ${folder}")
		}
	}
	path = Path.utf8("${dir}/${out}")
	match Path.type!(path) {
		Ok(IsDir) => {
			frames = SpecRun.recorded_frames!(path.display())?
			entries = Path.list!(path) ? |error| "could not list ${out}: ${Str.inspect(error)}"
			for entry in entries {
				file = Path.filename(entry).map_ok(Path.display) ?? ""
				if file.ends_with(".png") and !frames.contains(file.with_ascii_lowercased()) {
					Path.delete!(entry) ? |error| "could not clear ${entry.display()}: ${Str.inspect(error)}"
				}
			}
			Ok({})
		}
		Ok(IsSymLink) => Path.delete!(path).map_err(|error| "could not clear ${out}: ${Str.inspect(error)}")
		Ok(_) | Err(PathErr(NotFound, _)) => Ok({})
		Err(error) => Err("could not inspect ${out}: ${Str.inspect(error)}")
	}
}

# The destination consumes the rest of the setting, including commas.
spec_capture : Str -> Bool
spec_capture = |setting| {
	if setting.is_empty() or setting == "0" {
		return Bool.False
	}
	if setting.starts_with("to=") {
		return setting != "to=none"
	}
	match setting.split_first(",to=") {
		Ok({ after, .. }) => after != "none"
		Err(_) => Bool.True
	}
}

expect ["1", "summary", "summary,to=some,to=none", "signposts,to=./none"].all(spec_capture)
expect ["", "0", "signposts,to=none", "to=none"].all(|setting| !spec_capture(setting))

## The built app gets the spec argument, and Roc forwards it to the app.
expect [SpecRun.arguments([]), SpecRun.arguments(["src/main.roc"])] == [["--spec", "."], ["src/main.roc", "--spec", "."]]

## Recording the host's menu bar replaces the placeholder and keeps surrounding source.
expect {
	source = "(test \"menus\" (steps\n  (expect-menu-bar _))) ; keep\n"
	bar = "(menu-bar (menu \"Edit\" (item \"Copy\" :key \"cmd+c\")))"
	run = Spec.read_run("@1 obs\n|${bar}\n@done\n")
	expected = "(test \"menus\" (steps\n  (expect-menu-bar ${bar}))) ; keep\n"
	Spec.parse(source).map_ok(|parsed| Spec.lower(parsed)) == Ok("roc-spec 1\n0\ttime\t0\n1\tmenu-bar\n")
		and Spec.parse(source).map_ok(|parsed| Spec.update(source, parsed, run, Judged)) == Ok(expected)
		and Spec.parse(expected).map_ok(|parsed| Spec.judge(parsed, run, Judged).problems) == Ok([])
}

## A changed key is located at its expectation, and a malformed observation cannot replace the tree.
expect {
	source = "(test \"menus\" (steps\n  (expect-menu-bar (menu-bar (menu \"Edit\" (item \"Copy\" :key \"cmd+c\"))))))"
	changed = Spec.read_run("@1 obs\n|(menu-bar (menu \"Edit\" (item \"Copy\" :key \"ctrl+c\")))\n@done\n")
	malformed = Spec.read_run("@1 obs\n|(menu-bar (menu \"Edit\" (item \"Copy\" :key \"win+c\")))\n@done\n")
	match Spec.parse(source) {
		Ok(parsed) => {
			problems = Spec.judge(parsed, changed, Judged).problems.map(|problem| SpecFile.located("tests/specs/menu.scm", problem))
			problems == ["tests/specs/menu.scm:2:3: at menu-bar/Edit entry 1: expected (item \"Copy\" :key \"cmd+c\"), saw (item \"Copy\" :key \"ctrl+c\")"]
				and Spec.update(source, parsed, malformed, Judged) == source
				and !Spec.judge(parsed, malformed, Judged).problems.is_empty()
		}
		Err(_) => Bool.False
	}
}

expect {
	source = "(test \"media\" (steps\n  (expect-media-subscriptions \"(inverted-colors: inverted)\" 2)))"
	passed = Spec.read_run("@1 obs\n|subscriptions 2\n@done\n")
	failed = Spec.read_run("@1 obs\n|subscriptions 1\n@done\n")
	malformed = Spec.read_run("@1 obs\n|subscriptions x\n@done\n")
	match Spec.parse(source) {
		Ok(parsed) => {
			problems = |run| Spec.judge(parsed, run, Judged).problems.map(|problem| SpecFile.located("tests/specs/media.scm", problem))
			problems(passed) == []
				and problems(failed) == ["tests/specs/media.scm:2:3: expected 2 media subscriptions for \"(inverted-colors: inverted)\", saw 1"]
				and problems(malformed) == ["tests/specs/media.scm:2:3: the host did not report a valid media subscription count"]
		}
		Err(_) => Bool.False
	}
}

## A view that is clipped or on no window is in the tree but fails a visibility expectation.
expect {
	source = "(test \"scroll to\" (steps (expect-visible (button \"End\")) (scroll-to (button \"End\")) (expect-visible (button \"End\")) (expect-visible (button \"Lost\"))))"
	printed = "@1 obs\n|count 1\n|clipped true\n@3 obs\n|count 1\n@4 obs\n|count 1\n|detached true\n@done\n"
	match Spec.parse(source) {
		Ok(parsed) => Spec.judge(parsed, Spec.read_run(printed), Judged).problems.map(|problem| problem.message)
			== ["expected (button \"End\") to be visible, saw it outside the visible area", "expected (button \"Lost\") to be visible, but it is on no window"]
		Err(_) => Bool.False
	}
}

## List interactions use the ordinary spec execution protocol.
expect {
	source = "(test \"list\" (steps (activate (list-row 1)) (deselect) (expect-selected (list-row 1) false)))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tactivate\t1\tlist-row#\t1\n2\tdeselect\n3\tfind\t1\tlist-row#\t1\n")
}

## An edit drives one native session. Cancellation keeps its typed text
## distinct from the modifier, even if the new title itself is "cancel".
expect {
	source = "(test \"rename\" (steps (edit (within (list-row 3) (editable-text \"Old\")) \"cancel\") (edit (editable-text \"cancel\") \"\" :cancel)))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tedit\t2\tlist-row#\t3\teditable-text\tOld\tcancel\n2\tedit\t1\teditable-text\tcancel\t\tcancel\n")
		and Spec.parse(source.replace_each(":cancel", ":save")).is_err()
		and Spec.parse("(test \"bad\" (steps (edit (editable-text \"A\"))))").is_err()
		and Spec.parse("(test \"bad\" (steps (edit (editable-text) \"B\")))").is_err()
}

## Selection modifiers and Select All lower to the native list steps.
expect {
	source = "(test \"multi\" (steps (select (list-row 1)) (select (list-row 2) :command) (select (list-row 4) :shift) (select-all)))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tselect\t1\tlist-row#\t1\n2\tselect\t1\tlist-row#\t2\tcommand\n3\tselect\t1\tlist-row#\t4\tshift\n4\tselect-all\n")
		and Spec.parse(source.replace_each(":shift", ":option")).is_err()
		and Spec.parse(source.replace_each("(select-all)", "(select-all (list))")).is_err()
}

## A partial bar checks complete menus in order and survives --update unchanged.
expect {
	source = "(test \"menus\" (steps (expect-menu-bar :contains (menu-bar (menu \"View\" (item \"Pins\" :checked #t)) (menu \"Tools\" (item \"Run\" :enabled #f))))))"
	renamed = "@1 obs\n|(menu-bar (menu \"my-app\" (item \"Quit my-app\")) (menu \"View\" (item \"Pins\" :checked #t)) (menu \"Tools\" (item \"Run\" :enabled #f)) (menu \"Help\"))\n@done\n"
	reversed = "@1 obs\n|(menu-bar (menu \"Tools\" (item \"Run\" :enabled #f)) (menu \"View\" (item \"Pins\" :checked #t)))\n@done\n"
	parsed = Spec.parse(source) ?? crash "partial menu check did not parse"
	actual = Spec.read_run(renamed)
	Spec.judge(parsed, actual, Judged).problems.is_empty()
		and Spec.update(source, parsed, actual, Judged) == source
		and !Spec.judge(parsed, Spec.read_run(reversed), Judged).problems.is_empty()
		and !Spec.judge(parsed, Spec.read_run(renamed.replace_each(":enabled #f", "")), Judged).problems.is_empty()
		and Spec.parse("(test \"empty\" (steps (expect-menu-bar :contains (menu-bar))))").is_err()
}

## A partial bar uses the first complete match among menus with the same
## title. Duplicate titles still have to occur in the expected order.
expect {
	source = "(test \"duplicate menus\" (steps (expect-menu-bar :contains (menu-bar (menu \"Tools\" (item \"Open\")) (menu \"View\" (item \"Pins\")) (menu \"Tools\" (item \"Close\"))))))"
	observation = |bar| Spec.read_run("@1 obs\n|${bar}\n@done\n")
	in_order = "(menu-bar (menu \"Tools\" (item \"Hide\")) (menu \"Tools\" (item \"Open\")) (menu \"View\" (item \"Pins\")) (menu \"Tools\" (item \"Open\")) (menu \"Tools\" (item \"Close\")))"
	out_of_order = "(menu-bar (menu \"Tools\" (item \"Close\")) (menu \"Tools\" (item \"Open\")) (menu \"View\" (item \"Pins\")) (menu \"Tools\" (item \"Open\")))"
	parsed = Spec.parse(source) ?? crash "duplicate menu check did not parse"
	Spec.judge(parsed, observation(in_order), Judged).problems.is_empty()
		and Spec.judge(parsed, observation(out_of_order), Judged).problems.map(|problem| problem.message) ==
			["at menu-bar/Tools entry 1: expected (item \"Close\"), saw (item \"Open\")"]
}

## Header presses and sort assertions preserve spaces and punctuation in the key.
expect {
	source = "(test \"column sort\" (steps (expect-sort \"\") (press-column \"city: label \") (expect-sort \"city: label \" descending)))"
	printed = "@1 obs\n|none\n@3 obs\n|descending city: label \n@done\n"
	match Spec.parse(source) {
		Ok(parsed) =>
			Spec.lower(parsed) == "roc-spec 1\n0\ttime\t0\n1\tlist-sort\n2\tpress-column\tcity: label \n3\tlist-sort\n"
				and Spec.judge(parsed, Spec.read_run(printed), Judged).problems.is_empty()
				and !Spec.judge(parsed, Spec.read_run(printed.replace_each("descending", "ascending")), Judged).problems.is_empty()
				and !Spec.judge(parsed, Spec.read_run(printed.replace_each("city: label ", "city: label")), Judged).problems.is_empty()
		Err(_) => Bool.False
	}
}

expect ["(press-column \"\")", "(expect-sort \"name\")", "(expect-sort \"\" ascending)", "(expect-sort \"name\" reverse)"].all(|step|
	Spec.parse("(test \"bad sort\" (steps ${step}))").is_err())

## Tile locators share the select and activate steps. Only positions are one-based.
expect {
	source = "(test \"grid\" (steps (select (within (tiles \"Places\") (tile 12))) (activate (tile \"Port\")) (scroll (tiles 1) 11) (deselect)))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tselect\t2\ttiles\tPlaces\ttile#\t12\n2\tactivate\t1\ttile\tPort\n3\tscroll-at\t1\ttiles#\t1\t11\n4\tdeselect\n")
}

expect {
	["(tile)", "(tile 0)", "(tile -1)", "(tiles 0)", "(tiles \"\")", "(tile \"Here\" 2)"].all(|bad|
		Spec.parse("(test \"grid\" (steps (select ${bad})))").is_err())
}

## A disclosure request and the app's acceptance are separate steps.
expect {
	source = "(test \"tree\" (steps (expand (within (outline \"Files\") (outline-row \"Work\"))) (expect-expanded (outline-row 1) true) (collapse (outline-row 1)) (expect-expanded (outline-row 1) false)))"
	printed = "@2 obs\n|true\n@4 obs\n|false\n@done\n"
	match Spec.parse(source) {
		Ok(parsed) =>
			Spec.lower(parsed) == "roc-spec 1\n0\ttime\t0\n1\texpand\t2\toutline\tFiles\toutline-row\tWork\n2\texpanded\t1\toutline-row#\t1\n3\tcollapse\t1\toutline-row#\t1\n4\texpanded\t1\toutline-row#\t1\n"
				and Spec.judge(parsed, Spec.read_run(printed), Judged).problems.is_empty()
				and ["false", "", "expanded", "true\n|false"].all(|bad|
					!Spec.judge(parsed, Spec.read_run(printed.replace_each("|true", "|${bad}")), Judged).problems.is_empty())
		Err(_) => Bool.False
	}
}

expect {
	["(expand)", "(collapse (outline-row 0))", "(expand (outline-row))", "(expect-expanded (outline-row 1) 1)", "(expand (within (outline \"\") (outline-row 1)))"].all(|bad|
		Spec.parse("(test \"bad\" (steps ${bad}))").is_err())
}

## A captured window dump preserves element menu contents and compares them in order.
expect {
	source = "(test \"element menu dump\" (steps (expect-dump _)))"
	tree = "(window (context-menu :items (\"Play\" \"Remove from Queue\") (row (text \"Track\"))) (menu-button \"Add Layer\" :items (\"Bars\" \"Wave\") :enabled #f) (menu-button \"Empty\" :items ()))"
	observation = |dump| Spec.read_run("@1 obs\n|${dump}\n@done\n")
	run = observation(tree)
	expected = source.replace_each("_", tree)
	Spec.parse(source).map_ok(|parsed| Spec.update(source, parsed, run, Judged)) == Ok(expected)
		and match Spec.parse(expected) {
			Ok(parsed) =>
				Spec.judge(parsed, run, Judged).problems.is_empty()
					and !Spec.judge(parsed, observation(tree.replace_each("\"Bars\" \"Wave\"", "\"Wave\" \"Bars\"")), Judged).problems.is_empty()
					and !Spec.judge(parsed, observation(tree.replace_each("\"Play\" \"Remove from Queue\"", "Play \"Remove from Queue\"")), Judged).problems.is_empty()
					and !Spec.judge(parsed, observation(tree.replace_each(" :enabled #f", "")), Judged).problems.is_empty()
			Err(_) => Bool.False
		}
}
