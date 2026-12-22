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
import src/Jobs
import src/ModelCache
import src/Reuse
import src/Validate

## Simulate the models in models/ and replay the resulting transitions
## against the Swift host. Witnesses run on Quint's TypeScript backend and
## searches on its Rust evaluator, both pinned by `npm ci --prefix models`.
## Several models run at once, and each command's output is printed whole.
## A run with a seed reuses the searches and replays whose inputs are
## unchanged, and needs no Quint when every one is.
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

## Both commands parse and typecheck the file first. More evaluator threads
## do not shorten a search of this size, so the job pool provides the
## parallelism. The number of threads does not change the traces.
commands : Options, Str -> List(List(Str))
commands = |options, name| {
	file = "models/${name}.qnt"
	seed = match options.seed {
		Random => []
		Fixed(n) => ["--seed=${n.to_str()}"]
	}
	[
		["test", file, "--backend=typescript"],
		[
			"run",
			file,
			"--backend=rust",
			"--n-threads=1",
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
	selected = select(names!("models")?, options.only)?
	# A replay must never pick up unselected models or a previous run's
	# traces, even after a partial failure or a decrease in --n-traces.
	if Path.exists!(Path.utf8(trace_root)) ?? Bool.False {
		Path.delete_all!(Path.utf8(trace_root)) ? |_| "Could not clear ${trace_root}."
	}
	Path.create_all!(Path.utf8(trace_root)) ? |_| "Could not create ${trace_root}."
	# A random search differs each time, and another executable is not pinned.
	if options.seed == Random or options.quint != defaults.quint {
		Jobs.check(search!(options, selected)?)?
		for name in selected {
			counted!(options, name)?
		}
		return replay!()
	}
	ignored = ModelCache.ignored!()
	searches = ModelCache.searches!(selected.map(|name| { name, commands: commands(options, name).map(|command| Str.join_with(command, " ")) }))?
	var $stale = []
	for search in searches {
		if ignored or !(Path.is_file!(Path.utf8(search.archive)) ?? Bool.False) {
			$stale = $stale.append(search)
		}
	}
	reused!(searches.len() - $stale.len(), searches.len(), "model searches")?
	done = search!(options, $stale.map(|{ name, .. }| name))?
	for search in $stale {
		# Keep what passed even when another model failed.
		if done.any(|job| job.name == search.name and job.problem.is_empty()) {
			counted!(options, search.name)?
			ModelCache.save!(search, trace_root)?
		}
	}
	Jobs.check(done)?

	host = Reuse.sources!(["host"])?
	tools = ModelCache.tools!()?
	var $subjects = []
	for search in searches {
		$subjects = $subjects.append(ModelCache.replay!(search, host, tools)?)
	}
	plans = Reuse.plans!($subjects)?
	var $replays = []
	for (search, (subject, plan)) in List.map2(searches, List.map2($subjects, plans, |a, b| (a, b)), |a, b| (a, b)) {
		searched = $stale.any(|{ name, .. }| name == search.name)
		if searched or !Reuse.current!(plan, "") {
			Reuse.forget!(plan)?
			if !searched {
				ModelCache.restore!(search, trace_root)?
				counted!(options, search.name)?
			}
			$replays = $replays.append((subject, plan))
		}
	}
	reused!(searches.len() - $replays.len(), searches.len(), "model replays")?
	if $replays.is_empty() {
		return Ok({})
	}
	replay!()?
	for (subject, plan) in $replays {
		Reuse.record!(subject, plan, "")?
	}
	Ok({})
}

reused! : U64, U64, Str => Try({}, Str)
reused! = |count, total, what|
	if count == 0 {
		Ok({})
	} else {
		Stdout.line!("REUSE ${count.to_str()} of ${total.to_str()} ${what} whose inputs are unchanged").map_err(|_| "Could not print the reused results.")
	}

## Test and search these models, leaving their traces under `trace_root`.
search! : Options, List(Str) => Try(List(Jobs.Done), Str)
search! = |options, names| {
	if names.is_empty() {
		return Ok([])
	}
	if !(Path.exists!(Path.utf8(options.quint)) ?? Bool.False) {
		return Err("Install Quint with `npm ci --prefix models` or give --quint a valid path because ${options.quint} is missing.")
	}
	step!("sh", ["models/install-evaluator.sh", "--check"])?
	# The largest models usually take longest. Start them first, so that the
	# last one does not run alone.
	var $sized = []
	for name in names {
		size = Path.size_in_bytes!(Path.utf8("models/${name}.qnt")) ? |_| "Could not read the size of models/${name}.qnt."
		$sized = $sized.append((name, size))
		dir = "${trace_root}/${name}"
		Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
	}
	jobs = largest_first($sized).map(|name| { name, steps: commands(options, name).map(|command| quint_step(options.quint, command)) })
	Jobs.run!(Jobs.machine!().light, jobs)
}

## Quint takes the evaluator from the directory that npm installed it in.
quint_step : Str, List(Str) -> Jobs.Step
quint_step = |quint, args| {
	step = Jobs.step(quint, args)
	{ ..step, command: step.command.env("QUINT_HOME", "models/node_modules/.quint") }
}

counted! : Options, Str => Try({}, Str)
counted! = |options, name| {
	count = names!("${trace_root}/${name}")?.keep_if(|file| file.starts_with("gen-") and file.ends_with(".itf.json")).len()
	if count == options.n_traces.to_u64() {
		Ok({})
	} else {
		Err("There are ${count.to_str()} traces for ${name} but ${options.n_traces.to_str()} were requested.")
	}
}

replay! : () => Try({}, Str)
replay! = || step!("roc-stable", ["scripts/host_tests.roc", "--", "--traces", trace_root])

largest_first : List((Str, U64)) -> List(Str)
largest_first = |sized|
	sized.sort_with(|(_, a), (_, b)| if (a > b) Before else if (a < b) After else Same).map(|(name, _)| name)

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
	["test", "models/example.qnt", "--backend=typescript"],
	["run", "models/example.qnt", "--backend=rust", "--n-threads=1", "--mbt", "--verbosity=1", "--invariant=allInvariants", "--max-steps=40", "--max-samples=2000", "--n-traces=100", "--out-itf=build/quint-traces/example/gen-{seq}.itf.json", "--seed=1"],
]

expect largest_first([("a", 1), ("b", 3), ("c", 2)]) == ["b", "c", "a"]
