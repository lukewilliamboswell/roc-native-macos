import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stdout
import cli.System
import App
import BuildProfile
import Command
import Spec
import SpecRun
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
		App.prepare_stage!(selection)?
		result = Cases.run_selected!(chosen, selection)
		App.clean_stage!(selection)
		result
	}

	run_selected! : Command.Tested, VariantFiles.Selection => Try({}, _)
	run_selected! = |{ mode, specs, names, expects, profile, override, .. }, selection| {
		entry = App.entry!()?
		paths = select!(specs, names)?
		# Refuse the whole named selection before running expects or rewriting any files.
		if !names.is_empty() {
			validate!(paths, Bool.True)?
		}
		var $cases = []
		for path in paths {
			if !names.is_empty() or !SpecRun.is_demo!(path.display()) {
				$cases = $cases.append(path)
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
			Stdout.line!("To lower allocation bounds, rerun this update with `--profile speed` and the same spec names and directory.")?
		}
		if expects == RunExpects {
			test_expects!(entry, WarningsFail, replacements, selection)?
		}
		target = match App.system(System.target!()) {
			Mac(own) => own
			Other(system) => return Err(NotAMac({ command: "test", system, bundle: "" }))
		}
		# The specs run this Mac's own program: one build, not two.
		{ program, .. } = App.compile!(entry, { how: Native(target), profile }, replacements, selection)?
		root = Env.cwd!()?.display()
		total = $cases.len()
		rewrite = if update {
			if (bounds == Judged) ", rewriting their dumps and allocation bounds" else ", rewriting their dumps"
		} else {
			""
		}
		Stdout.line!("Running ${total.to_str()} specs${rewrite}...")?
		var $failed = []
		var $reported = 0.U64
		for path in $cases {
			spec = path.display()
			{ outcome, reported } = SpecRun.run_at!({ program: "${root}/${program}", dir: root, spec, update, bounds, metrics, args: [], env: [] }, path)?
			match outcome {
				Measured(lines) => {
					Stdout.line!("MEASURE ${spec}")?
					for line in lines {
						Stdout.line!("  ${line}")?
					}
				}
				Passed => Stdout.line!("PASS ${spec}")?
				Updated => Stdout.line!("SAVE ${spec}")?
				Failed(problems) => {
					Stdout.line!("FAIL ${spec}")?
					for problem in problems {
						Stdout.line!("  ${problem}")?
					}
					$failed = $failed.append(spec)
				}
			}
			for line in reported {
				Stdout.line!("  ${line}")?
			}
			$reported = $reported + reported.len()
		}
		if metrics {
			Stdout.line!("Measured ${total.to_str()} specs. Keep the same spec names and directory when rerunning with `--profile speed --metrics` to measure allocation bounds or `--profile speed --update` to lower them.")?
			return Ok({})
		}
		if !$failed.is_empty() {
			return Err(CasesFailed({ failed: $failed, total }))
		}
		summary = if (update) "Ran ${total.to_str()} specs in update mode. Review the changes in ${Command.quote(specs)} before committing them." else "All ${total.to_str()} passed."
		skipped = if $reported > 0 {
			subject = if ($reported == 1) "1 allocation bound was" else "${$reported.to_str()} allocation bounds were"
			" ${subject} not judged in a ${profile_name} build. To judge them, use the default test mode with `--profile speed` and the same spec names and directory."
		} else {
			""
		}
		Stdout.line!("${summary}${skipped}")
	}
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
	known = SpecRun.names($filenames).map(|file| file.drop_suffix(".scm"))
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
					Ok(_) => {}
					Err(problem) => {
						$problems = $problems.append(SpecRun.located(spec, problem))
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
