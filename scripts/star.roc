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
	args = raw.map(OsStr.display)
	match run!(if (args.first() == Ok("--")) args.drop_first(1) else args) {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!("star: ${problem}")?
			Err(Exit(1))
		}
	}
}

run! : List(Str) => Try({}, Str)
run! = |args| {
	mode = match args {
		["prepare"] => Prepare
		["bench"] => Profile
		[] | ["test"] => Gate
		_ => return Err("Choose prepare, test or bench.")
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
	# Check the roots directly even before a suite needs their first module.
	for path in ["build/star/platform/test.roc", "scripts/src/test.roc", "cli/test.roc"] {
		step!(".", "roc", ["check", path])?
	}
	for suite in suites {
		# These suites have no growth workloads.
		files = if (["release", "packages"].contains(suite.name)) ["correctness.roc"] else ["correctness.roc", "perf.roc"]
		for file in files {
			for action in ["check", "test"] {
				step!(suite.cwd, "roc", [action, "${suite.dir}/${file}"])?
			}
		}
		match native {
			CheckOnly => {}
			RunNative(suffix) => {
				dir = "build/star/${suite.name}"
				Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
				out = Path.absolute!(Path.utf8(dir)) ? |_| "Could not resolve ${dir}."
				if mode == Gate {
					campaign!(suite, out.display(), suffix)?
				}
				if files.contains("perf.roc") {
					measure = "${out.display()}/measure${suffix}"
					step!(suite.cwd, "roc", ["build", "--debug", "${suite.dir}/perf.roc", "--output=${measure}"])?
					step!(dir, measure, bench_args(mode == Profile))?
				}
			}
		}
	}
	Ok({})
}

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
			source = if (name == "Hosted.roc") "tests/star/host/Hosted.roc" else "platform/${name}"
			Path.copy!(Path.utf8(source), Path.utf8("${dir}/${name}")) ? |_| "Could not stage ${source}."
		}
	}
	Ok({})
}

## The 0.10.0 runner requires a selector for a multi-property campaign.
## Give each target its own input directory and the full run budget.
campaign! : Suite, Str, Str => Try({}, Str)
campaign! = |suite, dir, suffix| {
	program = "${dir}/campaign${suffix}"
	step!(suite.cwd, "roc", ["build", "--fuzz", "${suite.dir}/correctness.roc", "--output=${program}"])?
	listed = Cmd.new(OsStr.from_str(program)).args(["--list-targets"]).cwd(Path.utf8(dir)).capture!() ? |_| "Could not list the targets of ${program}."
	lines = listed.split_on("\n").map(|line| line.drop_suffix("\r")).drop_if(Str.is_empty)
	if lines.is_empty() {
		return Err("${suite.name} declared no correctness targets.")
	}
	for line in lines {
		args = target_args(line) ? |_| "Unknown roc-star target ${Str.inspect(line)} in ${suite.name}."
		step!(dir, program, args)?
	}
	Ok({})
}

target_args : Str -> Try(List(Str), [UnknownKind])
target_args = |line|
	match line.split_on("\t") {
		[name] => Ok(["--target=${name}", "run", ".roc-star/corpus/${Crypto.SHA256.hash(name.to_utf8()).to_hex()}", "--seed=1", "--runs=10000", "--agent"])
		[name, kind] if ["model explore", "model mutants", "fuzz mutants", "solve"].contains(kind) => Ok(["suite", "--target=${name}"])
		_ => Err(UnknownKind)
	}

bench_args : Bool -> List(Str)
bench_args = |long|
	if long {
		["bench", "--time=5", "--min-time=1", "--fail-on=max-growth"]
	} else {
		["bench", "--time=0.75", "--min-time=0.2", "--fail-on=max-growth", "--agent"]
	}

step! : Str, Str, List(Str) => Try({}, Str)
step! = |dir, program, args| {
	shown = Str.join_with([program].concat(args), " ")
	Stdout.line!("RUN ${shown} (in ${dir})") ? |_| "Could not print the command."
	result = Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)).cwd(Path.utf8(dir)).inherit_stdio().run!() ? |_| "Could not start ${shown}."
	match result.status {
		Exited(0) => Ok({})
		_ => Err("${shown} failed with ${Str.inspect(result.status)}.")
	}
}

## Families and examples must not share an output directory.
expect suites.all(|suite| suites.keep_if(|other| other.name == suite.name).len() == 1)

## Key the corpus by the target name so suite order and path separators
## cannot redirect a campaign to another property's inputs.
expect target_args("parse") == Ok(["--target=parse", "run", ".roc-star/corpus/30c471f6aafbca7085640653eeef555e85eb0df1602c98a662814c27767d1188", "--seed=1", "--runs=10000", "--agent"]) and target_args("parse\tbench workload") == Err(UnknownKind)

## A model uses the suite runner, which writes its database below build/.
expect target_args("stale\tmodel explore") == Ok(["suite", "--target=stale"])

## Long and short measurements both enforce the ceiling.
expect [Bool.False, Bool.True].all(|long| bench_args(long).contains("--fail-on=max-growth"))
