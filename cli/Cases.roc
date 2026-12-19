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

## `test [--update | --check | --metrics] [--profile dev|size|speed]`: run the app's `expect` tests,
## then build the app and run its specs.
##
## `roc test` on the app's root module runs the `expect`s of every module
## the app has, its local packages' (such as `logic/`) included. Those run
## on any system; the specs need a Mac, Apple silicon or Intel.
##
## `tests/specs/<name>.scm` holds one behaviour spec (`Spec.roc`): steps
## that drive the real controls without taking focus, and expectations of
## what the app then shows. A `(demo …)` spec is a recording, with real
## effects and waits: `--check` parses it, and a run skips it. `--update`
## rewrites each spec's `expect-dump` trees with what the run showed and
## lowers its allocation bounds under the speed profile;
## `--metrics` prints what each spec measured without judging it; `--check`
## only parses every spec, on any system.
Cases := [].{

	## Where an app keeps its specs.
	specs : Str
	specs = "tests/specs"

	run! : Command.TestOptions => Try({}, _)
	run! = |{ update, check, metrics, profile }| {
		entry = App.entry!()?
		checked = SpecRun.names(files!(Cases.specs)).map(|name| "${Cases.specs}/${name}")
		cases = SpecRun.tests!(".", checked)
		if cases.is_empty() and !(check and !checked.is_empty()) {
			return Err(NoCases)
		}
		if check {
			var $invalid = 0.U64
			for spec in checked {
				match SpecRun.check!(".", spec) {
					Ok({}) => {}
					Err(problem) => {
						Stdout.line!(problem)?
						$invalid = $invalid + 1
					}
				}
			}
			return if ($invalid == 0) Stdout.line!("All ${checked.len().to_str()} specs parse.") else Err(SpecsInvalid({ invalid: $invalid, total: checked.len() }))
		}
		if !Cmd.check_available!("roc") {
			return Err(RocMissing)
		}
		profile_name = BuildProfile.name(profile)
		bounds = Spec.bounds(profile)
		if metrics {
			Stdout.line!("Measuring specs in a ${profile_name} build.")?
		}
		if update and bounds != Judged {
			Stdout.line!("To lower allocation bounds, run `roc macos.roc test --profile speed --update`.")?
		}
		Stdout.line!("Running the expect tests: roc test ${entry}")?
		tested = Cmd.new("roc").args(["test", entry].map(OsStr.from_str)).inherit_stdio().run!()?
		if tested.status != Exited(0) {
			return Err(ExpectsFailed(entry))
		}
		target = match App.system(System.target!()) {
			Mac(own) => own
			Other(system) => return Err(NotAMac({ command: "test", system, bundle: "" }))
		}
		# The specs run this Mac's own program: one build, not two.
		{ program, .. } = App.compile!({ how: Native(target), profile })?
		root = Env.cwd!()?.display()
		total = cases.len()
		rewrite = if update {
			if (bounds == Judged) ", rewriting their dumps and allocation bounds" else ", rewriting their dumps"
		} else {
			""
		}
		Stdout.line!("Running ${total.to_str()} specs${rewrite}...")?
		var $failed = []
		var $reported = 0.U64
		for spec in cases {
			{ outcome, reported } = SpecRun.run!({ program: "${root}/${program}", dir: root, spec, update, bounds, metrics, args: [], env: [] })?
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
			Stdout.line!("Measured ${total.to_str()} specs. To set allocation bounds, use `--profile speed --metrics`. To lower them, use `--profile speed --update`.")?
			return Ok({})
		}
		if !$failed.is_empty() {
			return Err(CasesFailed({ failed: $failed, total }))
		}
		summary = if (update) "Ran ${total.to_str()} specs in update mode. Review the change to tests/specs/ before committing it." else "All ${total.to_str()} passed."
		skipped = if $reported > 0 {
			subject = if ($reported == 1) "1 allocation bound was" else "${$reported.to_str()} allocation bounds were"
			" ${subject} not judged in a ${profile_name} build. Run `roc macos.roc test --profile speed` to judge them."
		} else {
			""
		}
		Stdout.line!("${summary}${skipped}")
	}
}

## The file names in a directory, or none if it cannot be listed.
files! : Str => List(Str)
files! = |dir|
	match Path.list!(Path.utf8(dir)) {
		Ok(paths) => paths.keep_oks(|path| Path.filename(path).map_ok(Path.display))
		Err(_) => []
	}
