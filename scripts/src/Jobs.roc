import cli.Cmd
import cli.Duration
import cli.Monotonic
import cli.OsStr
import cli.Sleep
import cli.Stdout
import TestCost

## Run independent commands at once, a bounded number at a time. Each job's
## output is held and printed whole when the job ends, so logs never mix.
Jobs := [].{

	## A command given a `timeout` is killed at its deadline and fails its job.
	## With `cpu_limit`, the command runs under `time -p` and fails when it used
	## more.
	Step : { shown : Str, command : Cmd.Command, cpu_limit : [Unlimited, Milliseconds(U64)] }

	## A job's steps run in order, and the first failure ends the job.
	Job : { name : Str, steps : List(Step) }

	## The job's failure, or an empty string, and how long it took.
	Done : { name : Str, problem : Str, ms : U64 }

	## Light jobs take one core and little memory. Heavy ones are optimizing
	## Roc builds and Swift compiles, which can each need gigabytes.
	Widths : { swift : U64, light : U64, heavy : U64 }

	widths : { cores : U64, memory : U64 } -> Widths
	widths = |{ cores, memory }| {
		by_memory = memory // 8_000_000_000
		by_cores = cores // 4
		heavy = if (by_memory < by_cores) by_memory else by_cores
		{ swift: Jobs.swift_jobs({ cores, memory }), light: Jobs.at_least_one(cores // 2), heavy: Jobs.at_least_one(heavy) }
	}

	## Swift compiles that fit at once. A batch process has needed 1 GB, so
	## leave as much again for everything else.
	swift_jobs : { cores : U64, memory : U64 } -> U64
	swift_jobs = |{ cores, memory }| {
		by_memory = memory // 2_000_000_000
		Jobs.at_least_one(if (by_memory < cores) by_memory else cores)
	}

	at_least_one : U64 -> U64
	at_least_one = |n| if (n == 0) 1 else n

	## One of each when the machine cannot be read.
	machine! : () => Widths
	machine! = || {
		printed = Cmd.new("sysctl").args(["-n", "hw.ncpu", "hw.memsize"]).capture!() ?? ""
		match printed.trim().split_on("\n").map(U64.from_str) {
			[Ok(cores), Ok(memory)] => Jobs.widths({ cores, memory })
			_ => { swift: 1, light: 1, heavy: 1 }
		}
	}

	## Print each step with its time and output when it ends.
	##
	## Run jobs in the given order, at most `limit` at once, and return them
	## in the order they ended. After a failure the running jobs finish and
	## no more start, so a job missing from the result did not run.
	run! : U64, List(Job) => Try(List(Done), Str)
	run! = |limit, jobs| run_jobs!(limit, jobs, StopStarting)

	## The same, but every job runs, whatever fails. For jobs that take long and
	## don't depend on one another, so that one run finds every failure.
	run_every! : U64, List(Job) => Try(List(Done), Str)
	run_every! = |limit, jobs| run_jobs!(limit, jobs, GoOn)

	## The same, for callers that need only what failed.
	problems! : U64, List(Job) => Try(List(Str), Str)
	problems! = |limit, jobs| Jobs.run!(limit, jobs).map_ok(|done| done.map(|job| job.problem).drop_if(Str.is_empty))

	## The first failure, for callers that stop there.
	check : List(Done) -> Try({}, Str)
	check = |done| match done.find_first(|job| !job.problem.is_empty()) {
		Ok(job) => Err(job.problem)
		Err(_) => Ok({})
	}

	step : Str, List(Str) -> Step
	step = |program, args| {
		shown: Str.join_with([program].concat(args), " "),
		command: Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)),
		cpu_limit: Unlimited,
	}

	## Run one file's `expect`s within the limits of a suite.
	roc_test : Str -> Step
	roc_test = |path| {
		timed = Jobs.step("/usr/bin/time", ["-p", "roc", "test", path])
		{
			shown: "roc test ${path}",
			command: timed.command.timeout(Duration.seconds(TestCost.suite_ends_after_s)),
			cpu_limit: Milliseconds(TestCost.suite_cpu_ms),
		}
	}
}

run_jobs! : U64, List(Jobs.Job), [StopStarting, GoOn] => Try(List(Jobs.Done), Str)
run_jobs! = |limit, jobs, after_failure| {
	var $waiting = jobs
	var $running = []
	var $done = []
	var $failed = Bool.False
	while !$running.is_empty() or (!$waiting.is_empty() and !$failed) {
		while $running.len() < limit and !$failed and !$waiting.is_empty() {
			match $waiting {
				[{ name, steps: [first, .. as later] }, .. as rest] => {
					$waiting = rest
					child = start!(first)?
					$running = $running.append({ name, child, shown: first.shown, cpu_limit: first.cpu_limit, later, started: Monotonic.now!(), step_started: Monotonic.now!() })
				}
				[{ name, steps: [] }, .. as rest] => {
					$waiting = rest
					$done = $done.append({ name, problem: "", ms: 0 })
				}
				[] => {}
			}
		}
		var $still = []
		for active in $running {
			polled = match active.child.poll!() {
				Ok(state) => state
				Err(CmdErr(TimedOut(partial))) => TimedOut(partial)
				Err(error) => return Err("Could not wait for ${active.shown}: ${Str.inspect(error)}.")
			}
			match polled {
				TimedOut(partial) => {
					ms = Monotonic.elapsed!(active.started).to_millis()
					text = Str.from_utf8_lossy(partial.stdout_bytes).concat(Str.from_utf8_lossy(partial.stderr_bytes))
					Stdout.line!("RUN ${active.shown}\n${text.trim_end()}") ? |_| "Could not print the output of ${active.shown}."
					$failed = after_failure == StopStarting
					$done = $done.append({ name: active.name, problem: "${active.shown} reached its time limit.", ms })
				}
				Running => {
					$still = $still.append(active)
				}
				Finished(output) => {
					ms = Monotonic.elapsed!(active.started).to_millis()
					text = Str.from_utf8_lossy(output.stdout_bytes).concat(Str.from_utf8_lossy(output.stderr_bytes))
					spent = Monotonic.elapsed!(active.step_started).to_millis()
					Stdout.line!("RUN ${active.shown} (${spent.to_str()} ms)\n${text.trim_end()}") ? |_| "Could not print the output of ${active.shown}."
					slow = match active.cpu_limit {
						Unlimited => ""
						Milliseconds(most) => match TestCost.timed_cpu_ms(text) {
							Ok(used) => match TestCost.cpu_problem(most, used) {
								Ok({}) => ""
								Err(problem) => "${active.shown} ${problem}"
							}
							Err(NoTimes) => "${active.shown} ended without the times of `time -p`."
						}
					}
					if output.status != Exited(0) {
						$failed = after_failure == StopStarting
						$done = $done.append({ name: active.name, problem: "${active.shown} failed with ${Str.inspect(output.status)}.", ms })
					} else if !slow.is_empty() {
						$failed = after_failure == StopStarting
						$done = $done.append({ name: active.name, problem: slow, ms })
					} else {
						match active.later {
							[next, .. as later] => {
								$still = $still.append({ ..active, child: start!(next)?, shown: next.shown, cpu_limit: next.cpu_limit, later, step_started: Monotonic.now!() })
							}
							[] => {
								$done = $done.append({ name: active.name, problem: "", ms })
							}
						}
					}
				}
			}
		}
		$running = $still
		if !$running.is_empty() {
			Sleep.millis!(20) ? |_| "The jobs were interrupted."
		}
	}
	Ok($done)
}

start! : Jobs.Step => Try(Cmd.Child, Str)
start! = |{ shown, command, .. }|
	command.stdin(Null).stdout(Capture).stderr(Capture).manage_tree(Bool.True).spawn!().map_err(|error| "Could not start ${shown}: ${Str.inspect(error)}.")

## The 8-core, 16 GB Mac runs two optimizing builds, and a 3-core runner one.
expect Jobs.widths({ cores: 8, memory: 17_179_869_184 }) == { swift: 8, light: 4, heavy: 2 }
expect Jobs.widths({ cores: 3, memory: 7_516_192_768 }) == { swift: 3, light: 1, heavy: 1 }
expect Jobs.widths({ cores: 16, memory: 17_179_869_184 }) == { swift: 8, light: 8, heavy: 2 }

expect Jobs.check([{ name: "a", problem: "", ms: 1 }, { name: "b", problem: "b failed", ms: 1 }]) == Err("b failed")
expect Jobs.check([{ name: "a", problem: "", ms: 1 }]) == Ok({})
