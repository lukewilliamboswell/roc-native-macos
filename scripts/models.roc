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
import src/Build
import src/CaptureChecks
import src/HostTestLock
import src/Validate

## Simulate the models in models/ and replay the resulting transitions
## against the Swift host. Only test and run execute Quint code. Keep both
## on the TypeScript backend included in the locked npm installation.
main! : List(OsStr) => Try({}, _)
main! = |raw| {
	args = match raw {
		[first, .. as rest] if OsStr.display(first) == "--" => rest
		_ => raw
	}
	selected = args.map(OsStr.display)
	if selected.first() != Ok("validate") and !HostTestLock.held!() {
		return HostTestLock.run!("scripts/models.roc", args)
	}
	match run!(selected) {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!("models: ${problem}")?
			Err(Exit(1))
		}
	}
}

Options : {
	quint : Str,
	max_steps : U32,
	max_samples : U32,
	n_traces : U32,
	seed : [Random, Fixed(U64)],
	only : List(Str),
}

defaults : Options
defaults = {
	quint: "models/node_modules/.bin/quint",
	max_steps: 40,
	max_samples: 2000,
	n_traces: 100,
	seed: Random,
	only: [],
}

trace_root : Str
trace_root = "build/quint-traces"

## Validate the trace count after parsing, independent of option order.
parse : List(Str), Options -> Try(Options, Str)
parse = |args, options| match args {
	[] if options.n_traces > options.max_samples => Err("Give --n-traces a value no greater than --max-samples.")
	[] => Ok(options)
	["--quint", path, .. as rest] if !path.trim().is_empty() and !path.starts_with("-") => parse(rest, { ..options, quint: path })
	["--quint", ..] => Err("Give --quint a path to the executable.")
	["--seed", text, .. as rest] => match U64.from_str(text) {
		Ok(seed) => parse(rest, { ..options, seed: Fixed(seed) })
		Err(_) => Err("Give --seed an unsigned integer.")
	}
	["--seed"] => Err("Give --seed an unsigned integer.")
	[flag, value, .. as rest] if flag == "--max-steps" or flag == "--max-samples" or flag == "--n-traces" => {
		n = match U32.from_str(value) {
			Ok(count) if count > 0 => count
			_ => return Err("Give ${flag} a positive integer.")
		}
		match flag {
			"--max-steps" => parse(rest, { ..options, max_steps: n })
			"--max-samples" => parse(rest, { ..options, max_samples: n })
			_ => parse(rest, { ..options, n_traces: n })
		}
	}
	[flag] if flag == "--max-steps" or flag == "--max-samples" or flag == "--n-traces" => Err("Give ${flag} a positive integer.")
	[flag, .. as rest] if flag.starts_with("--") and flag.contains("=") => {
		parts = flag.split_first("=") ? |_| "Invalid option ${Str.inspect(flag)}."
		parse([parts.before, parts.after].concat(rest), options)
	}
	[flag, ..] if flag.starts_with("-") => Err("Unknown model option ${Str.inspect(flag)}.")
	[name, .. as rest] => parse(rest, { ..options, only: options.only.append(name.drop_prefix("models/").drop_suffix(".qnt")) })
}

## Run each selected model once, in a stable order, and fail on a typo.
select : List(Str), List(Str) -> Try(List(Str), Str)
select = |available, requested| {
	names = available.keep_if(|name| name.ends_with(".qnt")).map(|name| name.drop_suffix(".qnt")).sort_with(Build.compare)
	if names.is_empty() {
		return Err("There are no Quint models under models/.")
	}
	for name in requested {
		if !names.contains(name) {
			return Err("Unknown model ${Str.inspect(name)} under models/.")
		}
	}
	Ok(names.keep_if(|name| requested.is_empty() or requested.contains(name)))
}

commands : Options, Str -> List(List(Str))
commands = |options, name| {
	file = "models/${name}.qnt"
	seed = match options.seed {
		Random => []
		Fixed(n) => ["--seed=${n.to_str()}"]
	}
	[
		["parse", file],
		["typecheck", file],
		["test", file, "--backend=typescript"],
		[
			"run",
			file,
			"--backend=typescript",
			"--mbt",
			"--verbosity=1",
			"--invariant=allInvariants",
			"--max-steps=${options.max_steps.to_str()}",
			"--max-samples=${options.max_samples.to_str()}",
			"--n-traces=${options.n_traces.to_str()}",
			"--out-itf=${trace_root}/${name}/gen-{seq}.itf.json",
		].concat(seed),
	]
}

run! : List(Str) => Try({}, Str)
run! = |args| {
	match args {
		["validate", .. as rest] => return Validate.run!(Validate.parse(rest, Validate.defaults)?, Uncapped)
		["check-captures"] => return CaptureChecks.run!(Gate, [])
		["check-captures", "--uncapped"] => return CaptureChecks.run!(Full, [])
		["check-captures", "--recorded", .. as paths] => return CaptureChecks.run!(Gate, paths)
		_ => {}
	}
	options = parse(args, defaults)?
	if !(Path.exists!(Path.utf8(options.quint)) ?? Bool.False) {
		return Err("Install Quint with `npm ci --prefix models` or give --quint a valid path because ${options.quint} is missing.")
	}
	files = names!("models")?
	selected = select(files, options.only)?
	# A replay must never pick up unselected models or a previous run's
	# traces, even after a partial failure or a decrease in --n-traces.
	if Path.exists!(Path.utf8(trace_root)) ?? Bool.False {
		Path.delete_all!(Path.utf8(trace_root)) ? |_| "Could not clear ${trace_root}."
	}
	for name in selected {
		dir = "${trace_root}/${name}"
		Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
		for command in commands(options, name) {
			step!(options.quint, command)?
		}
		count = names!(dir)?.keep_if(|file| file.starts_with("gen-") and file.ends_with(".itf.json")).len()
		if count != options.n_traces.to_u64() {
			return Err("Quint wrote ${count.to_str()} traces for ${name} but ${options.n_traces.to_str()} were requested.")
		}
	}
	step!("roc-stable", ["scripts/host_tests.roc", "--", "--traces", trace_root])
}

names! : Str => Try(List(Str), Str)
names! = |dir| {
	paths = Path.list!(Path.utf8(dir)) ? |_| "Could not list ${dir}."
	Ok(paths.keep_oks(|path| Path.filename(path).map_ok(Path.display)))
}

step! : Str, List(Str) => Try({}, Str)
step! = |program, args| {
	command = Str.join_with([program].concat(args), " ")
	Stdout.line!("RUN ${command}") ? |_| "Could not print the command."
	result = Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)).inherit_stdio().run!() ? |_| "Could not start ${command}."
	match result.status {
		Exited(0) => Ok({})
		_ => Err("${command} failed with ${Str.inspect(result.status)}.")
	}
}

## The default search covers 2,000 runs and retains 100 for replay.
expect parse([], defaults) == Ok(defaults) and defaults.max_steps == 40 and defaults.max_samples == 2000 and defaults.n_traces == 100

## Both option spellings, model paths and a custom executable compose.
expect parse(["--quint", "./quint", "--n-traces", "3", "--max-samples=4", "--max-steps", "5", "--seed=1", "models/handle_table.qnt"], defaults) == Ok({ ..defaults, quint: "./quint", n_traces: 3, max_samples: 4, max_steps: 5, seed: Fixed(1), only: ["handle_table"] })

## Validate all three positive bounds including missing and malformed values.
expect ["--max-samples", "--max-steps", "--n-traces"].all(|flag|
	parse([flag], defaults).is_err() and ["0", "-1", "x", "4294967296"].all(|value| parse([flag, value], defaults).is_err()))

## Retaining more traces than simulations must fail in either order.
expect parse(["--max-samples", "3", "--n-traces", "4"], defaults).is_err() and parse(["--n-traces=4", "--max-samples=3"], defaults).is_err() and parse(["--max-samples", "100"], defaults).is_ok()

## Reject unknown options, absent paths and invalid seeds.
expect [["--seeds"], ["--quint"], ["--quint", ""], ["--quint", "--seed"], ["--seed"], ["--seed=-1"], ["--seed", "abc"]].all(|args| parse(args, defaults).is_err())

## Selection checks every name and excludes unrelated files.
expect select(["b.qnt", "a.qnt", "README.md"], []) == Ok(["a", "b"]) and select(["a.qnt"], ["a", "a"]) == Ok(["a"]) and select(["a.qnt"], ["b"]).is_err() and select([], []).is_err()

## An explicit seed must not lower Quint's simulation count to one.
expect commands({ ..defaults, seed: Fixed(1) }, "example") == [
	["parse", "models/example.qnt"],
	["typecheck", "models/example.qnt"],
	["test", "models/example.qnt", "--backend=typescript"],
	["run", "models/example.qnt", "--backend=typescript", "--mbt", "--verbosity=1", "--invariant=allInvariants", "--max-steps=40", "--max-samples=2000", "--n-traces=100", "--out-itf=build/quint-traces/example/gen-{seq}.itf.json", "--seed=1"],
]
