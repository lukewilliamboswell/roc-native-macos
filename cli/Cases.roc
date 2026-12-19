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

## Select, validate and run the app's specs for `macos.roc test`.
Cases := [].{

	run! : Command.Tested => Try({}, _)
	run! = |{ mode, specs, names, expects, profile }| {
		entry = App.entry!()?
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
		paths = picked.map(|name| Path.join(dir, "${name}.scm"))
		if paths.is_empty() {
			return Err(NoSpecsInDir(specs))
		}
		# Validate the whole named selection before running expects or rewriting any files.
		if mode == Parse or !names.is_empty() {
			validate!(paths, !names.is_empty())?
		}
		if mode == Parse {
			return Stdout.line!("All ${paths.len().to_str()} specs parse.")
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
			Stdout.line!("Running the expect tests: roc test ${entry}")?
			tested = Cmd.new("roc").args(["test", entry].map(OsStr.from_str)).inherit_stdio().run!()?
			if tested.status != Exited(0) {
				return Err(ExpectsFailed(entry))
			}
		}
		target = match App.system(System.target!()) {
			Mac(own) => own
			Other(system) => return Err(NotAMac({ command: "test", system, bundle: "" }))
		}
		# The specs run this Mac's own program: one build, not two.
		{ program, .. } = App.compile!({ how: Native(target), profile })?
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
