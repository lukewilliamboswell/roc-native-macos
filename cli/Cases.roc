import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import cli.System
import App
import BuildProfile
import Command
import ObserveRun
import Judge
import Meta
import Observing
import Spec
import SpecFile
import SpecRun
import SpecOutput
import VariantFiles

## Select, validate and run the app's specs for `roc run macos test`.
Cases := [].{

	run! : Command.Tested => Try({}, _)
	run! = |chosen| {
		selection = VariantFiles.select!(TestCmd, chosen.config)?
		if chosen.mode == Parse {
			entry = App.entry!()?
			replacements = App.replacement_args!(entry, chosen.override)?
			return check!(entry, chosen.specs, chosen.names, chosen.expects, replacements, selection)
		}
		work = Path.utf8(App.work)
		SpecOutput.ensure_directory!(work)?
		stage = Env.create_temp_dir_in!(work, "spec-run-") ? |_| RecordingDirectory(App.work)
		result = Cases.run_selected!(chosen, selection, stage.display())
		cleaned = if Path.is_dir!(work) == Ok(Bool.True) {
			Path.delete_all!(stage)
		} else {
			Err(RecordingDirectory(App.work))
		}
		result?
		cleaned
	}

	run_selected! : Command.Tested, VariantFiles.Selection, Str => Try({}, _)
	run_selected! = |{ mode, specs, names, expects, profile, override, observing, failure_shot, .. }, selection, stage| {
		entry = App.entry!()?
		paths = select!(specs, names)?
		# Refuse the whole named selection before running expects or rewriting any files.
		if !names.is_empty() {
			validate!(paths, Bool.True)?
		}
		var $cases = []
		for path in paths {
			if !names.is_empty() or !SpecRun.is_demo!(path.display()) {
				_ = SpecRun.spec_output(path)?
				$cases = $cases.concat(SpecRun.runs!(path.display()).map(Path.utf8))
			}
		}
		if $cases.is_empty() {
			return Err(NoSpecsInDir(specs))
		}
		if !Cmd.check_available!("roc") {
			return Err(RocMissing)
		}
		replacements = App.replacement_args!(entry, override)?
		update = mode == Update
		metrics = mode == Measure
		profile_name = BuildProfile.name(profile)
		bounds = Spec.bounds(profile)
		if metrics {
			Stdout.line!("Measuring specs in a ${profile_name} build.")?
		}
		if update and bounds != Judged {
			Stdout.line!("${if (profile == Dev) "This lowers only the bounds given with `:dev`. " else ""}To lower ${if (profile == Dev) "the other" else "allocation"} bounds, rerun this update with `--profile speed` and the same spec names and directory.")?
		}
		if expects == RunExpects {
			test_expects!(entry, WarningsFail, replacements, selection)?
		}
		target = match App.system(System.target!()) {
			Mac(own) => own
			Other(system) => return Err(NotAMac({ command: "test", system, bundle: "" }))
		}
		# The specs run this Mac's own program: one build, not two.
		{ program, .. } = App.compile_test!(entry, { how: Native(target), profile, owner: "" }, replacements, selection, stage)?
		root = Path.canonicalize!(Path.utf8("."))?.display()
		executable = Path.absolute!(Path.utf8(program))?.display()
		assets = Path.utf8("${stage}/assets")
		environment = [("ROC_HOST_OBSERVE", "")]
		env = if Env.var_str!(OsStr.from_str("ROC_ASSETS")).is_err() and Path.is_dir!(assets)? {
			environment.append(("ROC_ASSETS", Path.absolute!(assets)?.display()))
		} else {
			environment
		}
		total = $cases.len()
		rewrite = if update {
			if (bounds == Judged) ", rewriting their dumps and allocation bounds" else ", rewriting their dumps"
		} else {
			""
		}
		Stdout.line!("Running ${total.to_str()} specs${rewrite}...")?
		var $failed = []
		var $not_run = []
		var $reported = 0.U64
		var $sized = []
		var $kept = []
		var $steep = []
		# A spec whose drag macOS lost comes once more, after all others.
		var $queue = $cases.map(|path| { path, turn: First, aside: "" })
		while !$queue.is_empty() {
			{ path, turn, aside } = $queue.first() ?? crash "Cases: the queue is empty"
			$queue = $queue.drop_first(1)
			spec = path.display()
			run = { program: executable, dir: root, spec, update, bounds, metrics, failure_shot, args: [], env }
			first = judged_run!(run, path, observing)?
			# Only a wait that the recording could not explain runs again, and
			# only when nothing else failed.
			last = if (first.judged.unsure) judged_run!(run, path, observing)? else first
			if SpecRun.runs_again(last.result, turn) {
				Stdout.line!("LOST ${spec}: ${SpecRun.put_off}")?
				kept = if (last.capture.is_empty()) "" else set_aside!(last.capture)?
				$queue = $queue.append({ path, turn: Repeated, aside: kept })
			} else {
				{ capture, judged, result: { outcome, reported, held, shots, stderr, .. } } = last
				$kept = $kept.append({ file: SpecFile.source_file(spec), held: first.result.held }).append({ file: SpecFile.source_file(spec), held })
				measurements = match outcome {
					Measured(lines) => lines
					_ => []
				}
				for line in budget_lines(observing, stderr) {
					Stderr.line!(line)?
				}
				match outcome {
					Passed | Measured(_) if !judged.problems.is_empty() => {
						Stdout.line!("FAIL ${spec}")?
						for problem in judged.problems {
							Stdout.line!("  ${problem}")?
						}
						if judged.findings.any(|item| item.kind == "freeze" and judged.problems.contains(item.text)) {
							Stdout.line!("  Fix the cause, or give the turn a limit that names its fix.")?
						}
						for line in measurements {
							Stdout.line!("  ${line}")?
						}
						$failed = $failed.append(spec)
					}
					Measured(_) => {
						Stdout.line!("MEASURE ${spec}")?
						for line in measurements {
							Stdout.line!("  ${line}")?
						}
					}
					Passed => Stdout.line!("PASS ${spec}")?
					Updated => Stdout.line!("SAVE ${spec}")?
					NotRun(why) => {
						Stdout.line!("NOT RUN ${spec}: ${why}")?
						$not_run = $not_run.append(spec)
					}
					Failed(problems) => {
						Stdout.line!("FAIL ${spec}")?
						for problem in problems.concat(judged.problems) {
							Stdout.line!("  ${problem}")?
						}
						$failed = $failed.append(spec)
					}
				}
				if first.judged.unsure {
					for problem in first.judged.problems {
						Stdout.line!("  Ran once more, because the first recording could not tell: ${problem}")?
					}
				}
				if turn == Repeated {
					Stdout.line!("  ${SpecRun.repeated}${if (aside.is_empty()) "" else " The first recording is in ${aside}."}")?
				}
				if !capture.is_empty() {
					Stdout.line!("  Observatory: ${capture}")?
					for item in judged.findings {
						if item.verdict != "look" and !judged.problems.contains(item.text) {
							Stdout.line!("  ${item.verdict}: ${item.text}")?
						}
					}
				}
				if SpecFile.source_file(spec) != spec and !$not_run.contains(spec) {
					$sized = $sized.append({ spec, capture })
				}
				for shot in shots {
					Stdout.line!("  Screenshot: ${shot.path}")?
				}
				for line in reported {
					Stdout.line!("  ${line}")?
				}
				$reported = $reported + reported.len()
			}
		}
		# The runs of one spec are together, small to large.
		if !metrics {
			ordered = $cases.keep_oks(|path| $sized.find_first(|run| run.spec == path.display()))
			for runs in ordered.chunks_of(3) {
				match runs {
					[small, medium, large] if ![small, medium, large].any(|run| run.capture.is_empty()) => {
						file = SpecFile.source_file(small.spec)
						{ problems, loose } = ObserveRun.growth!(file, { small: small.capture, medium: medium.capture, large: large.capture }) ? |problem| ObserveFailed(problem)
						$steep = $steep.concat(loose.map(|limit| "  ${file}: ${limit.text}"))
						for problem in problems {
							Stdout.line!("  ${problem}")?
						}
						if problems.is_empty() {
							Stdout.line!("PASS ${file} grows as it says")?
						} else {
							Stdout.line!("FAIL ${file} grows faster than it says")?
							$failed = $failed.append(file)
						}
					}
					[{ spec, .. }, ..] => Stdout.line!("  ${SpecFile.source_file(spec)}: its growth was not judged. Add `--observe` to record and compare its sizes.")?
					[] => {}
				}
			}
		}
		if metrics {
			if observing != Unrecorded and !$failed.is_empty() {
				return Err(MeasurementsFailed({ failed: $failed, total }))
			}
			Stdout.line!("Measured ${total.to_str()} specs. Keep the same spec names and directory when rerunning with `--profile speed --metrics` to measure allocation bounds or `--profile speed --update` to lower them.")?
			return Ok({})
		}
		var $loose = []
		for { file, runs } in SpecRun.by_file($kept) {
			if !update {
				$loose = $loose.concat(Spec.loose(runs).map(|bound| "  ${SpecFile.loose_bound(file, bound)}"))
			} else if SpecRun.lower!(file, runs)? {
				Stdout.line!("SAVE ${file}")?
			}
		}
		if !$loose.is_empty() {
			Stdout.line!("Loose bounds, more than twice what was counted: ${$loose.len().to_str()}\n${Str.join_with($loose, "\n")}\n  To lower them, run `${Command.tool_name} test --profile ${profile_name} --update` with the same spec names and directory.")?
		}
		if !$steep.is_empty() {
			Stdout.line!("Loose limits on growth, for you to lower in the spec: ${$steep.len().to_str()}\n${Str.join_with($steep, "\n")}")?
		}
		if !$failed.is_empty() {
			return Err(CasesFailed({ failed: $failed, total }))
		}
		summary = if (update) "Ran ${total.to_str()} specs in update mode. Review the changes in ${Command.quote(specs)} before committing them." else if ($not_run.is_empty()) "All ${total.to_str()} passed." else "${(total - $not_run.len()).to_str()} of ${total.to_str()} passed. This Mac could not run ${Str.join_with($not_run, ", ")}."
		skipped = if $reported > 0 {
			subject = if ($reported == 1) "1 allocation bound was" else "${$reported.to_str()} allocation bounds were"
			" ${subject} not judged in a ${profile_name} build. To judge them, use the default test mode with `--profile speed` and the same spec names and directory."
		} else {
			""
		}
		slack = match $loose.len() + $steep.len() {
			0 => ""
			1 => " 1 bound is loose."
			count => " ${count.to_str()} bounds are loose."
		}
		Stdout.line!("${summary}${slack}${skipped}")
	}
}

## Keep explicitly requested warnings even when the spec passed. Other
## stderr, including the capture summary, belongs to the spec runner.
budget_lines : Observing.Observing, Str -> List(Str)
budget_lines = |observing, stderr| match observing {
	Recorded({ sentry: Judged, .. }) => stderr.split_on("\n").keep_if(|line| line.starts_with("roc-native-macos: budget: "))
	_ => []
}

expect {
	line = "roc-native-macos: budget: sync 2 changed 1 node, attr-apply 300 (allowed 256)"
	log = "unrelated\n${line}\n  sentry        1 finding\n"
	choices = ["sentry", "sentry,to=none", "signposts,sentry,to=none"]
	choices.all(
		|choice| match Observing.parse(choice) {
			Ok(options) => budget_lines(Recorded(options), log) == [line]
			Err(_) => Bool.False
		},
	) and budget_lines(Unrecorded, log).is_empty()
}

## Run a spec and judge its recording. One that stopped early says where.
judged_run! : SpecRun.Run, Path.Path, Observing.Observing => Try({ capture : Str, judged : Judge.Judgement, result : SpecRun.Result }, _)
judged_run! = |run, path, observing| {
	{ capture, result } = run_one!(run, path, observing)?
	nothing = { findings: [], problems: [], unsure: Bool.False }
	judged = match result.outcome {
		_ if capture.is_empty() => nothing
		Updated | NotRun(_) => nothing
		Passed | Measured(_) => ObserveRun.judge!({ capture, spec: path.display(), finished: Bool.True }) ? |problem| ObserveFailed(problem)
		Failed(_) => ObserveRun.judge!({ capture, spec: path.display(), finished: Bool.False }) ?? nothing
	}
	Ok({ capture, judged, result })
}

## Parse the source before touching an earlier capture, then run that same source.
run_one! : SpecRun.Run, Path.Path, Observing.Observing => Try({ capture : Str, result : SpecRun.Result }, _)
run_one! = |run, path, observing| {
	{ source, parsed: loaded } = SpecRun.load!(path.display())?
	parsed = match loaded {
		Ok(good) => good
		Err(problem) => return Ok({ capture: "", result: { outcome: Failed([SpecFile.located(run.spec, problem)]), reported: [], held: [], shots: [], stderr: "", lost_drag: Bool.False } })
	}
	missing = undeclared!(parsed)?
	if !missing.is_empty() {
		return Ok({ capture: "", result: { outcome: Failed(missing.map(|problem| SpecFile.located(run.spec, problem))), reported: [], held: [], shots: [], stderr: "", lost_drag: Bool.False } })
	}
	relative = SpecRun.spec_output(path)?
	spec_path = Path.absolute!(path)?
	SpecOutput.with_lock!(run.dir, relative, |directory| run_locked!(run, spec_path, source, parsed, observing, directory))
}

## Plain and observed runs share a screenshot directory. Finalize the
## failure image only once the recording verdict is known.
run_locked! : SpecRun.Run, Path.Path, Str, Spec.Parsed, Observing.Observing, Str => Try({ capture : Str, result : SpecRun.Result }, _)
run_locked! = |run, path, source, parsed, observing, directory| {
	relative = SpecRun.spec_output(path)?
	SpecRun.prepare!(run.dir, relative) ? |problem| SpecOutput({ spec: run.spec, problem })
	{ capture, result } = match observing {
		Unrecorded => { capture: "", result: SpecRun.run_parsed!(run, path, source, parsed, relative)? }
		Recorded({ to: NoFile, .. }) => {
			setting = match Observing.host_variable(observing) {
				Set(value) => value
				Cleared => ""
			}
			{ capture: "", result: SpecRun.run_parsed!({ ..run, env: recorder_env(run.env, setting) }, path, source, parsed, relative)? }
		}
		Recorded(_) => record!(run, path, source, parsed, observing, directory, relative)?
	}
	Ok({ capture, result: SpecRun.finish!(run, result, relative)? })
}

record! : SpecRun.Run, Path.Path, Str, Spec.Parsed, Observing.Observing, Str, Str => Try({ capture : Str, result : SpecRun.Result }, _)
record! = |run, path, source, parsed, observing, directory, relative| {
	capture = "${directory}/observatory.db"
	var $previous = []
	for leaf in ["observatory.db-shm", "observatory.db-wal", "observatory.db"] {
		old = Path.utf8(leaf)
		match Path.type!(old) {
			Ok(IsFile) => {
				$previous = $previous.append(old)
			}
			Err(PathErr(NotFound, _)) => {}
			Err(problem) => return Err(problem)
			Ok(_) => return Err(RecordingFile("${directory}/${leaf}"))
		}
	}
	for old in $previous {
		Path.delete!(old)?
	}
	setting = match Observing.host_variable(Observing.for_judging(Observing.with_destination(observing, capture))) {
		Set(value) => value
		Cleared => ""
	}
	result = SpecRun.run_parsed!({ ..run, env: recorder_env(run.env, setting) }, path, source, parsed, relative)?
	present = Path.is_file!(Path.utf8("observatory.db"))?
	complete = present and recording_complete(result.stderr, capture)
	if complete {
		return Ok({ capture, result })
	}
	report = "${run.spec}: the observatory did not complete the recording at ${capture}"
	problems = match result.outcome {
		Failed(lines) => lines.append(report)
		_ => [report].concat(SpecFile.tail(result.stderr))
	}
	Ok({ capture: if (present) capture else "", result: { ..result, outcome: Failed(problems), lost_drag: Bool.False } })
}

## Move the recording of a lost drag out of the way of the second run's, with
## its log, and give its new path.
set_aside! : Str => Try(Str, _)
set_aside! = |capture| {
	aside = "${capture.drop_suffix(".db")}-first.db"
	for suffix in ["-shm", "-wal", ""] {
		old = Path.utf8("${aside}${suffix}")
		if Path.exists!(old)? {
			Path.delete!(old)?
		}
		current = Path.utf8("${capture}${suffix}")
		if Path.exists!(current)? {
			Path.rename!(current, old)?
		}
	}
	Ok(aside)
}

## Set the recorder configuration and retain the run's other overrides,
## including the staged asset path shared with an unrecorded run.
recorder_env : List((Str, Str)), Str -> List((Str, Str))
recorder_env = |env, setting| env.drop_if(|(name, _)| name == "ROC_HOST_OBSERVE").append(("ROC_HOST_OBSERVE", setting))

## Each recording mode keeps the private asset copy and unrelated overrides.
expect {
	other = [("ROC_ASSETS", "/stage/assets"), ("APP_VALUE", "as supplied")]
	initial = [("ROC_HOST_OBSERVE", "")].concat(other)
	settings = ["signposts,to=none", "lossless,to=/run/observatory.db"]
	settings.all(|setting| recorder_env(initial, setting) == other.append(("ROC_HOST_OBSERVE", setting)))
}

## The host writes the summary after the closing COMMIT. Match the
## literal file path before splitting lines, since a path can contain LF.
recording_complete : Str, Str -> Bool
recording_complete = |stderr, capture| {
	marker = "\nroc-native-macos: observatory capture saved\n  file          ${capture}\n  recorded      "
	match "\n${stderr}".split_on(marker) {
		[_, report] =>
			match report.split_on("\n") {
				[_, state, ..] => state == "  status        complete" or state.starts_with("  status        complete, lost ")
				_ => Bool.False
			}
		_ => Bool.False
	}
}

expect {
	path = "a\nb/observatory.db"
	summary = |status| "roc-native-macos: observatory capture saved\n  file          ${path}\n  recorded      0.1 s\n  status        ${status}\n"
	recording_complete(summary("complete"), path)
		and recording_complete("host\n${summary("complete, lost 1 from ticks")}", path)
		and !recording_complete(summary("output_limit"), path)
		and !recording_complete(summary("complete"), "other.db")
		and !recording_complete("roc-native-macos: observatory capture incomplete", path)
}

## Check the app in stages that need only Roc and the app's files.
check! : Str, Str, List(Str), [RunExpects, SkipExpects], List(Str), VariantFiles.Selection => Try({}, _)
check! = |entry, specs, names, expects, replacements, selection| {
	if !Cmd.check_available!("roc") {
		return Err(RocMissing)
	}
	for stage in check_stages(expects) {
		match stage {
			Source => {
				Stdout.line!("Checking the app's source: roc check ${entry}")?
				VariantFiles.verify!(selection)?
				result = Cmd.new("roc").args(["check", entry].concat(replacements).map(OsStr.from_str)).inherit_stdio().run!()
				VariantFiles.verify!(selection)?
				checked = result?
				if !roc_passed(checked.status, WarningsPass) {
					return Err(CheckFailed(entry))
				}
			}
			Expects => test_expects!(entry, WarningsPass, replacements, selection)?
			AppInputs => {
				Stdout.line!("Checking macos.json and the app icon.")?
				_ = App.validate_app_inputs!()?
			}
			Specs => {
				Stdout.line!("Parsing specs in ${Command.quote(specs)}.")?
				paths = select!(specs, names)?
				validate!(paths, !names.is_empty())?
			}
		}
	}
	Ok({})
}

## The order of the portable checks, with the optional expect stage.
check_stages : [RunExpects, SkipExpects] -> List([Source, Expects, AppInputs, Specs])
check_stages = |expects|
	match expects {
		RunExpects => [Source, Expects, AppInputs, Specs]
		SkipExpects => [Source, AppInputs, Specs]
	}

## Roc 0.1.0 gives both check and test exit status 2 for warnings alone.
## A compiler error or failing expect exits 1, even alongside warnings.
roc_passed : Cmd.ExitStatus, [WarningsFail, WarningsPass] -> Bool
roc_passed = |status, warnings| status == Exited(0) or (warnings == WarningsPass and status == Exited(2))

## Run the app's expects with the compiler's report on the terminal.
test_expects! : Str, [WarningsFail, WarningsPass], List(Str), VariantFiles.Selection => Try({}, _)
test_expects! = |entry, warnings, replacements, selection| {
	Stdout.line!("Running the expect tests: roc test ${entry}")?
	VariantFiles.verify!(selection)?
	result = Cmd.new("roc").args(["test", entry].concat(replacements).map(OsStr.from_str)).inherit_stdio().run!()
	VariantFiles.verify!(selection)?
	tested = result?
	if !roc_passed(tested.status, warnings) {
		return Err(ExpectsFailed(entry))
	}
	Ok({})
}

## Discover and select spec files in the order the command will process them.
select! : Str, List(Str) => Try(List(Path.Path), _)
select! = |specs, names| {
	dir = Path.utf8(specs)
	files = Path.list!(dir) ? |_| NoSpecsInDir(specs)
	var $filenames = []
	for file in files {
		filename = match Path.filename(file) {
			Ok(path) => Path.to_str(path) ?? ""
			Err(_) => ""
		}
		if filename.ends_with(".scm") and is_spec_file!(file) {
			$filenames = $filenames.append(filename)
		}
	}
	known = SpecFile.names($filenames).map(|file| file.drop_suffix(".scm"))
	picked = Command.select_specs(names, known)?
	if picked.is_empty() {
		return Err(NoSpecsInDir(specs))
	}
	Ok(picked.map(|name| Path.join(dir, "${name}.scm")))
}

## Include regular files and links to them, the same files the runner can read.
is_spec_file! : Path.Path => Bool
is_spec_file! = |path|
	match Path.type!(path) {
		Ok(IsFile) => Bool.True
		Ok(IsSymLink) =>
			match Path.canonicalize!(path) {
				Ok(target) => Path.is_file!(target) ?? Bool.False
				Err(_) => Bool.False
			}
		_ => Bool.False
	}

## What the spec opens and `macos.json` does not declare. A person could not ask for it.
undeclared! : Spec.Parsed => Try(List(Spec.Problem), _)
undeclared! = |parsed| {
	asked = Spec.asked(parsed)
	if (asked.is_empty()) Ok([]) else Ok(not_declared(asked, App.fields!()?))
}

not_declared : List({ op : Spec.Op, pos : Spec.Pos }), Meta.Fields -> List(Spec.Problem)
not_declared = |asked, { url_schemes, document_types, .. }| asked.keep_oks(
	|{ op, pos }| match op {
		OpenUrl(url) => match Spec.scheme(url) {
			Ok(scheme) if !url_schemes.map(Meta.Scheme.to_str).contains(scheme) =>
				Ok({ pos, message: "${Meta.file} does not declare the scheme ${scheme}, so browsers and other apps don't offer the app its links. Add ${Str.inspect(scheme)} to url_schemes." })
			_ => Err(Declared)
		}
		OpenFiles(_) if document_types.is_empty() =>
			Ok({ pos, message: "${Meta.file} declares no document_types, so Finder does not offer the app for files. Add an entry with the types or extensions that it opens." })
		_ => Err(Declared)
	},
)

expect {
	at = |line| { line, column: 1.U64 }
	fields = |json| Meta.validate_file(json) ?? Meta.none
	asked = [{ op: OpenUrl("Notes:1"), pos: at(1) }, { op: OpenUrl("other:1"), pos: at(2) }, { op: OpenFiles({ once: ["a.csv"], times: Count(1) }), pos: at(3) }]
	lines = |json| not_declared(asked, fields(json)).map(|{ pos, .. }| pos.line)
	lines("{}") == [1, 2, 3]
		and lines("{\"url_schemes\":[\"notes\"]}") == [2, 3]
		and lines("{\"url_schemes\":[\"notes\",\"other\"],\"document_types\":[{\"name\":\"Table\",\"extensions\":[\"csv\"]}]}") == []
}

## Report parse problems for the whole selection and refuse a named demo.
validate! : List(Path.Path), Bool => Try({}, _)
validate! = |paths, named| {
	var $problems = []
	for path in paths {
		spec = path.display()
		match Path.read_utf8!(path) {
			Ok(source) =>
				match Spec.parse(source) {
					Ok(parsed) if named and parsed.demo => {
						name = Path.filename(path).map_ok(Path.display) ?? spec
						return Err(SpecIsDemo(name.drop_suffix(".scm")))
					}
					Ok(parsed) => {
						$problems = $problems.concat(undeclared!(parsed)?.map(|problem| SpecFile.located(spec, problem)))
					}
					Err(problem) => {
						$problems = $problems.append(SpecFile.located(spec, problem))
					}
				}
			Err(_) => {
				$problems = $problems.append("${spec}: could not be read")
			}
		}
	}
	if !$problems.is_empty() {
		for problem in $problems {
			Stdout.line!(problem)?
		}
		return Err(SpecsInvalid({ invalid: $problems.len(), total: paths.len() }))
	}
	Ok({})
}

## Portable checks type-check, test expects, validate app inputs and then parse specs.
expect check_stages(RunExpects) == [Source, Expects, AppInputs, Specs]

## Skipping expects leaves each of the other checks in place.
expect check_stages(SkipExpects) == [Source, AppInputs, Specs]

## A portable check accepts both clean and warnings-only Roc results.
expect [Exited(0), Exited(2)].all(|status| roc_passed(status, WarningsPass))

## Compiler errors, failed expects and interrupted processes still fail.
expect [Exited(1), Exited(3), Signaled(2)].all(|status| !roc_passed(status, WarningsPass))
	and !roc_passed(Exited(2), WarningsFail)
