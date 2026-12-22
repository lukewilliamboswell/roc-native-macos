#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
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
import src/Reuse

## Each family has correctness properties. Families with meaningful growth
## ceilings also declare performance workloads. Examples
## exercise the same package their app imports, in their own directory.
star_families : List(Str)
star_families = ["spec", "spec-work", "tool", "tool-args", "scripts", "release", "packages", "services", "system-facts", "collections", "controls", "menus", "ui", "text", "window", "grants", "observe", "capture-check"]

star_examples : List(Str)
star_examples = ["checksum", "contacts", "mandelbrot", "releases", "starter", "stopwatch", "todos"]

Suite : { name : Str, cwd : Str, dir : Str }

suites : List(Suite)
suites = star_families.map(|name| { name, cwd: ".", dir: "tests/star/${name}" }).concat(star_examples.map(|name| { name, cwd: "examples/${name}", dir: "tests/star" }))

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

Mode : [Prepare, Gate, Smoke, Profile]

run! : List(Str) => Try({}, Str)
run! = |args| {
	mode = match args {
		["prepare"] => Prepare
		["bench"] => Profile
		["test", "--smoke"] => Smoke
		[] | ["test"] => Gate
		_ => return Err("Choose prepare, test [--smoke] or bench.")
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
	widths = Jobs.machine!()
	# Check the roots directly even before a suite needs their first module.
	roots = ["build/star/platform/test.roc", "scripts/src/test.roc", "cli/test.roc"].map(|path| { name: path, steps: [Jobs.step("roc", ["check", path])] })
	Jobs.check(Jobs.run!(widths.light, roots)?)?
	compiler = Reuse.tool!("roc", ["version"])?
	checks = suites.map(
		|suite| {
			subject: { name: "star/${suite.name}/checks", roots: files(suite).map(|file| entry(suite, file)), files: [], facts: [compiler] },
			output: "",
			steps: files(suite).map(|file| ["check", "test"].map(|action| at(suite.cwd, "roc", [action, "${suite.dir}/${file}"]))).join(),
		},
	)
	keep = if (mode == Smoke) Reuse else Rerun
	passed(Programs.run!(keep, widths.light, checks)?)?
	check_trim!()?
	match native {
		CheckOnly => Ok({})
		RunNative(suffix) => {
			if mode != Profile {
				campaigns!(mode, keep, widths, suffix)?
			}
			if (mode == Smoke) Ok({}) else growth!(mode, widths.heavy, suffix)
		}
	}
}

## These suites have no growth workloads.
files : Suite -> List(Str)
files = |suite| if (["release", "packages"].contains(suite.name)) ["correctness.roc"] else ["correctness.roc", "perf.roc"]

## A suite's root from the checkout's root.
entry : Suite, Str -> Str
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

## Build every suite, then run each one's properties in order beside other
## suites. A campaign repeats exactly for the same program and seed, so a
## smoke run keeps one that passed until its program or options change.
campaigns! : Mode, Programs.Keep, Jobs.Widths, Str => Try({}, Str)
campaigns! = |mode, keep, widths, suffix| {
	name = "campaign${suffix}"
	runs = if (mode == Smoke) 500 else 10000
	passed(Programs.build!("roc", widths.heavy, suites.map(|suite| { entry: entry(suite, "correctness.roc"), output: "build/star/${suite.name}/${name}", flags: campaign_flags }))?)?
	var $work = []
	for suite in suites {
		dir = "build/star/${suite.name}"
		out = (Path.absolute!(Path.utf8(dir)) ? |_| "Could not resolve ${dir}.").display()
		program = "${out}/${name}"
		listed = Cmd.new(OsStr.from_str(program)).args(["--list-targets"]).cwd(Path.utf8(dir)).capture!() ? |_| "Could not list the targets of ${program}."
		lines = listed.split_on("\n").map(|line| line.drop_suffix("\r")).drop_if(Str.is_empty)
		if lines.is_empty() {
			return Err("${suite.name} declared no correctness targets.")
		}
		# roc-star keeps the coverage and input of every example and has no
		# setting for it, which came to gigabytes. A property that passed keeps
		# only what a person reads. One that failed ends the suite here, with
		# everything that replays it.
		reports = "${dir}/.roc-star/reports"
		trim = Jobs.step("find", trim_args(reports))
		var $steps = [Jobs.step("rm", ["-rf", reports]), Jobs.step("mkdir", ["-p", reports])]
		for line in lines {
			args = target_args(line, runs) ? |_| "Unknown roc-star target ${Str.inspect(line)} in ${suite.name}."
			$steps = $steps.append(at(dir, program, args)).append(trim)
		}
		$work = $work.append({
			subject: { name: "star/${suite.name}/${runs.to_str()}-inputs", roots: [], files: ["${dir}/${name}"], facts: $steps.map(|step| step.shown) },
			output: "",
			steps: $steps,
		})
	}
	problems = Programs.run!(keep, widths.light, $work)?
	passed(
		problems.map(
			|problem| match suites.find_first(|suite| problem.contains("/build/star/${suite.name}/${name} ")) {
				Ok(suite) => "${problem} Everything that replays it is the newest entry of build/star/${suite.name}/.roc-star/reports/."
				Err(_) => problem
			},
		),
	)
}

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
growth! : Mode, U64, Str => Try({}, Str)
growth! = |mode, width, suffix| {
	measured = suites.keep_if(|suite| files(suite).contains("perf.roc"))
	name = "measure${suffix}"
	passed(Programs.build!("roc", width, measured.map(|suite| { entry: entry(suite, "perf.roc"), output: "build/star/${suite.name}/${name}", flags: growth_flags }))?)?
	var $work = []
	for suite in measured {
		dir = "build/star/${suite.name}"
		out = (Path.absolute!(Path.utf8(dir)) ? |_| "Could not resolve ${dir}.").display()
		step = at(dir, "${out}/${name}", bench_args(mode == Profile))
		$work = $work.append({ name: suite.name, steps: [step] })
	}
	Jobs.check(Jobs.run!(1, $work)?)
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
			source = if (["Hosted.roc", "WaitHost.roc"].contains(name)) "tests/star/host/${name}" else "platform/${name}"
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
		[name] => Ok(["--target=${name}", "run", ".roc-star/corpus/${Crypto.SHA256.hash(name.to_utf8()).to_hex()}", "--seed=1", "--runs=${runs.to_str()}", "--agent"])
		[name, kind] if ["model explore", "model mutants", "fuzz mutants", "solve"].contains(kind) => Ok(["suite", "--target=${name}", "--db=.roc-star/reports/${name}.sqlite"])
		_ => Err(UnknownKind)
	}

bench_args : Bool -> List(Str)
bench_args = |long|
	if long {
		["bench", "--time=5", "--min-time=1", "--fail-on=max-growth"]
	} else {
		["bench", "--time=0.75", "--min-time=0.2", "--fail-on=max-growth", "--agent"]
	}

## Families and examples must not share an output directory.
expect suites.all(|suite| suites.keep_if(|other| other.name == suite.name).len() == 1)

## Key the corpus by the target name so suite order and path separators
## cannot redirect a campaign to another property's inputs.
expect target_args("parse", 10000) == Ok(["--target=parse", "run", ".roc-star/corpus/30c471f6aafbca7085640653eeef555e85eb0df1602c98a662814c27767d1188", "--seed=1", "--runs=10000", "--agent"]) and target_args("parse\tbench workload", 10000) == Err(UnknownKind)

## A model uses the suite runner, which writes its database below build/.
expect target_args("stale\tmodel explore", 500) == Ok(["suite", "--target=stale", "--db=.roc-star/reports/stale.sqlite"])

## Long and short measurements both enforce the ceiling.
expect [Bool.False, Bool.True].all(|long| bench_args(long).contains("--fail-on=max-growth"))

## Reuse follows a suite's sources from the checkout's root.
expect suites.map(|suite| entry(suite, "perf.roc")).contains("examples/starter/tests/star/perf.roc") and suites.map(|suite| entry(suite, "perf.roc")).contains("tests/star/spec/perf.roc")
