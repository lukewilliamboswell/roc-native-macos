#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
	tool: "../cli/development.roc",
}

import cli.Cmd
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import cli.System
import src/BuildProfile
import src/HostTestLock
import src/Jobs
import src/Programs
import src/StarPins

main! : List(OsStr) => Try({}, _)
main! = |raw| {
	if !HostTestLock.star_held!() {
		return HostTestLock.star!(raw.drop_if(|arg| arg.display() == "--"))
	}
	args = raw.map(OsStr.display)
	match run!(if (args.first() == Ok("--")) args.drop_first(1) else args) {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!("star: ${problem}")?
			Err(Exit(1))
		}
	}
}

Mode : [Prepare, Gate, Smoke, Bench, Profile]

run! : List(Str) => Try({}, Str)
run! = |args| {
	mode = match args {
		["prepare"] => Prepare
		["bench"] => Profile
		["test", "--smoke"] => Smoke
		["test", "--bench"] => Bench
		[] | ["test"] => Gate
		_ => return Err("Choose prepare, test [--smoke | --bench] or bench.")
	}
	prepare!()?
	if mode == Prepare {
		return Ok({})
	}
	host = System.target!()
	native = match (host.os(), host.arch()) {
		(MacOS(_), X64) => {
			Stdout.line!("Intel Macs check and test the suites because roc-star has no Intel Mac runner.") ? |_| "Could not print the Intel notice."
			CheckOnly
		}
		(MacOS(_), Arm64) | (Linux(_), X64) => RunNative("")
		(Windows(_), X64) => RunNative(".exe")
		_ => return Err("Run on a Mac, Linux x64 or Windows x64.")
	}
	suites = StarPins.suites(tracked!()?)?
	widths = Jobs.machine!()
	if mode != Bench {
		# Check the roots directly even before a suite needs their first module.
		roots = ["build/star/platform/test.roc", "scripts/src/test.roc", "cli/test.roc"].map(|path| { name: path, steps: [Jobs.step("roc", ["check", path])] })
		checks = suites.map(
			|suite| { name: suite.name, steps: suite.files.map(|file| ["check", "test"].map(|action| at(suite.cwd, "roc", [action, "${suite.dir}/${file}"]))).join() },
		)
		Jobs.check(Jobs.run!(widths.light, roots.concat(checks))?)?
	}
	match native {
		CheckOnly => Ok({})
		RunNative(suffix) => {
			if mode == Gate or mode == Smoke {
				fixed_cases!(suites, widths.light, suffix)?
			}
			# A failed campaign says nothing about how work grows, so both run.
			found = if (mode == Gate or mode == Bench) campaigns!(suites, widths, suffix) else Ok({})
			grown = if (mode == Smoke) Ok({}) else growth!(suites, mode, widths.heavy, suffix)
			match (found, grown) {
				(Err(finding), Err(growth)) => Err("${finding}\n${growth}")
				(Err(finding), Ok({})) => Err(finding)
				(Ok({}), _) => grown
			}
		}
	}
}

## The files that git tracks or would track, so a folder that only holds an old
## run's reports is not a suite.
tracked! : () => Try(List(Str), Str)
tracked! = || {
	listed = Cmd.new("git").args(["ls-files", "--cached", "--others", "--exclude-standard", "--", "tests/star", "examples"].map(OsStr.from_str)).capture!() ? |_| "Could not list the suites with git."
	Ok(listed.split_on("\n").map(|line| line.drop_suffix("\r")).drop_if(Str.is_empty))
}

## A suite's root from the checkout's root.
entry : StarPins.Suite, Str -> Str
entry = |suite, file| if (suite.cwd == ".") "${suite.dir}/${file}" else "${suite.cwd}/${suite.dir}/${file}"

at : Str, Str, List(Str) -> Jobs.Step
at = |dir, program, args| {
	step = Jobs.step(program, args)
	{ ..step, command: step.command.cwd(Path.utf8(dir)) }
}

passed : List(Str) -> Try({}, Str)
passed = |problems| match problems.first() {
	Ok(problem) => Err(problem)
	Err(_) => Ok({})
}

## Replay each property's fixed cases and explore each model, in programs
## without the instrumentation that only a campaign uses. `roc build` finishes
## such a program in a fraction of the time. The properties of a suite's
## `fixed.roc` run here alone, once, because another input would repeat them.
fixed_cases! : List(StarPins.Suite), U64, Str => Try({}, Str)
fixed_cases! = |suites, width, suffix| {
	roots = [{ file: "correctness.roc", name: "replay${suffix}" }, { file: "fixed.roc", name: "fixed${suffix}" }]
	programs = suites.map(|suite| roots.keep_if(|root| suite.files.contains(root.file)).map(|root| { entry: entry(suite, root.file), output: "build/star/${suite.name}/${root.name}", flags: BuildProfile.flags(Dev) })).join()
	passed(Programs.build!("roc", width, programs)?)?
	var $work = []
	var $cases = []
	for suite in suites {
		dir = "build/star/${suite.name}"
		reports = "${dir}/cases"
		var $steps = [Jobs.step("rm", ["-rf", reports]), Jobs.step("mkdir", ["-p", reports])]
		for root in roots.keep_if(|one| suite.files.contains(one.file)) {
			{ program, lines } = targets!(suite, root.name)?
			for line in lines {
				args = case_args(line) ? |_| "Unknown roc-star target ${Str.inspect(line)} in ${suite.name}."
				$steps = $steps.append(at(dir, program, args))
				if !line.contains("\t") {
					$cases = $cases.append({ suite: suite.name, target: line, report: "${reports}/${line}/report.json" })
				}
			}
		}
		$work = $work.append({ name: suite.name, steps: $steps.append(Jobs.step("find", trim_args(reports))) })
	}
	Jobs.check(Jobs.run!(width, $work)?)?
	for { suite, target, report } in $cases {
		text = Path.read_utf8!(Path.utf8(report)) ? |_| "Could not read ${report}."
		cases = StarPins.fixed_cases(text) ? |_| "Could not read the cases in ${report}."
		if cases == 0 {
			return Err("The property ${target} of ${suite} has no fixed case. Give it one in `examples`, because a smoke run replays only those.")
		}
	}
	Ok({})
}

## A built suite's program and the lines that name its targets.
targets! : StarPins.Suite, Str => Try({ program : Str, lines : List(Str) }, Str)
targets! = |suite, name| {
	dir = "build/star/${suite.name}"
	out = (Path.absolute!(Path.utf8(dir)) ? |_| "Could not resolve ${dir}.").display()
	program = "${out}/${name}"
	listed = Cmd.new(OsStr.from_str(program)).args(["--list-targets"]).cwd(Path.utf8(dir)).capture!() ? |_| "Could not list the targets of ${program}."
	lines = listed.split_on("\n").map(|line| line.drop_suffix("\r")).drop_if(Str.is_empty)
	if (lines.is_empty()) Err("${suite.name} declared no correctness targets.") else Ok({ program, lines })
}

## Build every suite, then run every property and model, whatever fails. A run
## takes long, so it names all that failed.
campaigns! : List(StarPins.Suite), Jobs.Widths, Str => Try({}, Str)
campaigns! = |suites, widths, suffix| {
	check_trim!()?
	name = "campaign${suffix}"
	runs = 10000
	passed(Programs.build!("roc", widths.heavy, suites.map(|suite| { entry: entry(suite, "correctness.roc"), output: "build/star/${suite.name}/${name}", flags: campaign_flags }))?)?
	var $fresh = []
	var $work = []
	for suite in suites {
		dir = "build/star/${suite.name}"
		{ program, lines } = targets!(suite, name)?
		reports = "${dir}/${report_root}"
		$fresh = $fresh.append({ name: suite.name, steps: [Jobs.step("rm", ["-rf", reports]), Jobs.step("mkdir", ["-p", reports])] })
		for line in lines {
			args = target_args(line, runs) ? |_| "Unknown roc-star target ${Str.inspect(line)} in ${suite.name}."
			# roc-star keeps the coverage and input of every example and has no
			# setting for it, which came to gigabytes. A property that passed
			# keeps only what a person reads. A failure ends the job before
			# that, with everything that replays it.
			trim = if (line.contains("\t")) [] else [Jobs.step("find", trim_args("${reports}/${line}"))]
			$work = $work.append({ name: "${suite.name} ${line}", steps: [at(dir, program, args)].concat(trim) })
		}
	}
	Jobs.check(Jobs.run!(1, $fresh)?)?
	problems = Jobs.run_every!(widths.light, $work)?.map(|job| job.problem).drop_if(Str.is_empty)
	if (problems.is_empty()) Ok({}) else Err("${Str.join_with(problems, "\n")}\nEverything that replays a failure is in the folder of its --report-dir, under build/star/SUITE.")
}

## Where a suite's campaign keeps its reports, a folder for each property.
report_root : Str
report_root = ".roc-star/reports"

## The parts of a report that stay after a pass.
report_files : List(Str)
report_files = ["report.json", "summary.md", "run.log", "*.sqlite"]

## Delete every other file below a suite's own reports.
trim_args : Str -> List(Str)
trim_args = |reports| [reports, "-type", "f"].concat(report_files.map(|file| ["!", "-name", file]).join()).append("-delete")

## Trim a small report of each kind of file, and look at what is left.
check_trim! : () => Try({}, Str)
check_trim! = || {
	root = "build/star/trim-check"
	stays = ["reports/1-2/report.json", "reports/1-2/run.log", "reports/1-2/summary.md", "reports/search.sqlite"]
	goes = ["reports/1-2/example-0.bin", "reports/1-2/example-0.json", "reports/1-2/example-0.shared", "reports/1-2/failures/crash-1", "reports/1-2/original-trace.json"]
	outside = "beside.bin"
	Path.delete_all!(Path.utf8(root)) ?? {}
	Path.create_all!(Path.utf8("${root}/reports/1-2/failures")) ? |_| "Could not make ${root}."
	for file in stays.concat(goes).append(outside) {
		Path.write_utf8!(Path.utf8("${root}/${file}"), "x") ? |_| "Could not write ${root}/${file}."
	}
	Jobs.check(Jobs.run!(1, [{ name: root, steps: [Jobs.step("find", trim_args("${root}/reports"))] }])?)?
	for file in stays.append(outside) {
		if !(Path.is_file!(Path.utf8("${root}/${file}")) ?? Bool.False) {
			return Err("Trimming a report removed ${file}.")
		}
	}
	for file in goes {
		if Path.is_file!(Path.utf8("${root}/${file}")) ?? Bool.True {
			return Err("Trimming a report left ${file}.")
		}
	}
	Path.delete_all!(Path.utf8(root)) ? |_| "Could not remove ${root}."
	Ok({})
}

## Growth is a ratio of measured costs, so each workload runs alone, and
## every time: one lucky pass must not stand for later runs.
growth! : List(StarPins.Suite), Mode, U64, Str => Try({}, Str)
growth! = |suites, mode, width, suffix| {
	measured = suites.keep_if(|suite| suite.files.contains("perf.roc"))
	name = "measure${suffix}"
	passed(Programs.build!("roc", width, measured.map(|suite| { entry: entry(suite, "perf.roc"), output: "build/star/${suite.name}/${name}", flags: growth_flags }))?)?
	var $work = []
	for suite in measured {
		dir = "build/star/${suite.name}"
		out = (Path.absolute!(Path.utf8(dir)) ? |_| "Could not resolve ${dir}.").display()
		step = at(dir, "${out}/${name}", bench_args(mode == Profile))
		$work = $work.append({ name: suite.name, steps: [step] })
	}
	problems = Jobs.run_every!(1, $work)?.map(|job| job.problem).drop_if(Str.is_empty)
	if (problems.is_empty()) Ok({}) else Err(Str.join_with(problems, "\n"))
}

campaign_flags : List(Str)
campaign_flags = ["--fuzz"].concat(BuildProfile.specialization)

growth_flags : List(Str)
growth_flags = ["--debug"]

## Recreate just the staged package. The reports and corpora in sibling
## directories stay available for replay and inspection.
prepare! : () => Try({}, Str)
prepare! = || {
	dir = "build/star/platform"
	dest = Path.utf8(dir)
	if Path.exists!(dest) ?? Bool.False {
		Path.delete_all!(dest) ? |_| "Could not clear ${dir}."
	}
	Path.create_all!(dest) ? |_| "Could not create ${dir}."
	# Only the pure test package exposes a builder with a fixed date type.
	Path.copy!(Path.utf8("tests/star/host/DateProbe.roc"), Path.utf8("${dir}/DateProbe.roc")) ? |_| "Could not stage DateProbe.roc."
	entries = Path.list!(Path.utf8("platform")) ? |_| "Could not list platform/."
	for name in entries.keep_oks(|path| Path.filename(path).map_ok(Path.display)) {
		if name.ends_with(".roc") and name != "main.roc" {
			source = if (["CmdHost.roc", "FolderHost.roc", "Hosted.roc", "JobInputHost.roc", "ProgressHost.roc", "SqliteHost.roc", "StreamHost.roc", "TcpHost.roc", "WaitHost.roc"].contains(name)) "tests/star/host/${name}" else "platform/${name}"
			Path.copy!(Path.utf8(source), Path.utf8("${dir}/${name}")) ? |_| "Could not stage ${source}."
		}
	}
	Ok({})
}

## The 0.10.0 runner requires a selector for a multi-property campaign.
## Give each target its own input directory and the full run budget.
target_args : Str, U64 -> Try(List(Str), [UnknownKind])
target_args = |line, runs|
	match line.split_on("\t") {
		[name] => Ok(["--target=${name}", "run", ".roc-star/corpus/${Crypto.SHA256.hash(name.to_utf8()).to_hex()}", "--seed=1", "--runs=${runs.to_str()}", "--report-dir=${report_root}/${name}", "--agent"])
		[name, kind] if model_kinds.contains(kind) => Ok(["suite", "--target=${name}", "--db=${report_root}/${name}.sqlite"])
		_ => Err(UnknownKind)
	}

## Replay a property's fixed cases, or explore a whole model.
case_args : Str -> Try(List(Str), [UnknownKind])
case_args = |line|
	match line.split_on("\t") {
		[name] => Ok(["--target=${name}", "check", "--profile=fixed-examples-plain", "--timeout=60", "--report-dir=cases/${name}"])
		[name, kind] if model_kinds.contains(kind) => Ok(["suite", "--target=${name}", "--db=cases/${name}.sqlite"])
		_ => Err(UnknownKind)
	}

model_kinds : List(Str)
model_kinds = ["model explore", "model mutants", "fuzz mutants", "solve"]

bench_args : Bool -> List(Str)
bench_args = |long|
	if long {
		["bench", "--time=5", "--min-time=1", "--fail-on=max-growth"]
	} else {
		["bench", "--time=0.75", "--min-time=0.2", "--fail-on=max-growth", "--agent"]
	}

## Key the corpus by the target name so suite order and path separators
## cannot redirect a campaign to another property's inputs.
expect target_args("parse", 10000) == Ok(["--target=parse", "run", ".roc-star/corpus/30c471f6aafbca7085640653eeef555e85eb0df1602c98a662814c27767d1188", "--seed=1", "--runs=10000", "--report-dir=.roc-star/reports/parse", "--agent"]) and target_args("parse\tbench workload", 10000) == Err(UnknownKind)

## A model uses the suite runner, which writes its database below build/.
expect target_args("stale\tmodel explore", 500) == Ok(["suite", "--target=stale", "--db=.roc-star/reports/stale.sqlite"])

expect case_args("parse") == Ok(["--target=parse", "check", "--profile=fixed-examples-plain", "--timeout=60", "--report-dir=cases/parse"]) and case_args("stale\tmodel explore") == Ok(["suite", "--target=stale", "--db=cases/stale.sqlite"]) and case_args("parse\tbench workload") == Err(UnknownKind)

## Long and short measurements both enforce the ceiling.
expect [Bool.False, Bool.True].all(|long| bench_args(long).contains("--fail-on=max-growth"))

## Roc is given a suite's path from the checkout's root.
expect entry({ name: "media-player", cwd: "examples/media-player", dir: "tests/star", files: [] }, "perf.roc") == "examples/media-player/tests/star/perf.roc" and entry({ name: "spec", cwd: ".", dir: "tests/star/spec", files: [] }, "perf.roc") == "tests/star/spec/perf.roc"
