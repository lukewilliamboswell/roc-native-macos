import cli.Path
import tool.Stamp
import Jobs

## Build Roc programs a few at once. The compiler's own cache makes one that
## has not changed quick.
Programs := [].{

	## An entry and its output, from the checkout's root.
	Program : { entry : Str, output : Str, flags : List(Str) }

	## The problems of what failed. A failure stops later work, so every
	## program was built only when there are none.
	build! : Str, U64, List(Program) => Try(List(Str), Str)
	build! = |roc, width, programs| {
		for { output, .. } in programs {
			dir = Str.join_with(output.split_on("/").drop_last(1), "/")
			Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
		}
		Jobs.problems!(width, programs.map(|{ entry, output, flags }| { name: output, steps: [Jobs.step(roc, ["build", entry, "--output=${output}"].concat(flags))] }))
	}

	## The same for apps, which then get the SDK version and the UUID that the tool writes.
	apps! : Str, U64, List(Program) => Try(List(Str), Str)
	apps! = |roc, width, programs| {
		problems = Programs.build!(roc, width, programs)?
		if problems.is_empty() {
			for { output, .. } in programs {
				Programs.stamp!(output)?
			}
		}
		Ok(problems)
	}

	stamp! : Str => Try({}, Str)
	stamp! = |program| Stamp.program!(program, "").map_err(|problem| "Could not write the SDK version and the UUID into ${program}: ${Str.inspect(problem)}")
}
