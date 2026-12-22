import cli.Env
import cli.OsStr
import cli.Path
import cli.Stdout
import Jobs
import Reuse

## Build Roc programs and run checks a few at once, and skip whatever
## already passed with the same inputs (`Reuse`). Stages that name the same
## program share one build.
Programs := [].{

	## An entry and its output, from the checkout's root.
	Program : { entry : Str, output : Str, flags : List(Str) }

	## Steps that pass or fail as one, what their result depends on, and the
	## file they write, or an empty path.
	Work : { subject : Reuse.Subject, output : Str, steps : List(Jobs.Step) }

	## Rerun does everything again and still records what passed.
	Keep : [Reuse, Rerun]

	## Set for a full gate's build and Swift tests, which repeat each check
	## and take no objects from an earlier compile. It changes how a result
	## is made, so it is not part of the environment that identifies one.
	from_clean_variable : Str
	from_clean_variable = "ROC_MACOS_FROM_CLEAN"

	keep! : () => Keep
	keep! = || if ((Env.var_str!(OsStr.from_str(Programs.from_clean_variable)) ?? "") == "1") Rerun else Reuse

	## The problems of what failed. A failure stops later work, so every
	## item passed only when there are none.
	run! : Keep, U64, List(Work) => Try(List(Str), Str)
	run! = |keep, width, all| {
		plans = Reuse.plans!(all.map(|{ subject, .. }| subject))?
		var $stale = []
		var $reused = 0.U64
		current = if (keep == Reuse) Reuse.current_all!(List.map2(all, plans, |work, plan| (plan, work.output))) else all.map(|_| Bool.False)
		for (work, (plan, same)) in List.map2(all, List.map2(plans, current, |a, b| (a, b)), |a, b| (a, b)) {
			if same {
				$reused = $reused + 1
			} else {
				Reuse.forget!(plan)?
				$stale = $stale.append((work, plan))
			}
		}
		if $reused > 0 {
			Stdout.line!("REUSE ${$reused.to_str()} of ${all.len().to_str()} results whose inputs are unchanged") ? |_| "Could not print the reused results."
		}
		done = Jobs.run!(width, $stale.map(|({ subject, steps, .. }, _)| { name: subject.name, steps }))?
		passed = $stale.keep_if(|({ subject, .. }, _)| done.any(|job| job.name == subject.name and job.problem.is_empty()))
		Reuse.record_all!(passed.map(|({ subject, output, .. }, plan)| { subject, plan, output }))?
		Ok(done.map(|job| job.problem).drop_if(Str.is_empty))
	}

	build! : Str, U64, List(Program) => Try(List(Str), Str)
	build! = |roc, width, programs| {
		if programs.is_empty() {
			return Ok([])
		}
		compiler = Reuse.tool!(roc, ["version"])?
		for { output, .. } in programs {
			dir = Str.join_with(output.split_on("/").drop_last(1), "/")
			Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
		}
		Programs.run!(
			Reuse,
			width,
			programs.map(
				|{ entry, output, flags }| {
					args = ["build", entry, "--output=${output}"].concat(flags)
					{
						subject: { name: "program/${output}", roots: [entry], files: [], facts: [compiler, "roc ${Str.join_with(args, " ")}"] },
						output,
						steps: [Jobs.step(roc, args)],
					}
				},
			),
		)
	}
}
