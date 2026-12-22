#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.Cmd
import cli.OsStr
import cli.Path
import cli.Random
import cli.Stderr
import cli.Stdout
import src/Build
import src/CaptureChecks
import src/CaptureModels
import src/Evaluator
import src/HostTestLock
import src/Jobs
import src/ModelCache
import src/Reuse
import src/Validate

## Simulate the models in models/ and replay the resulting transitions
## against the Swift host. Quint's native evaluator runs the parsed forms in
## models/parsed/, so only `parse`, which writes them, needs Node.js. Several
## models run at once. A run with a seed reuses the searches and replays
## whose inputs are unchanged.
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
	evaluator : [Pinned, At(Str)],
	max_steps : U32,
	max_samples : U32,
	n_traces : U32,
	seed : [Random, Fixed(U64)],
	only : List(Str),
}

defaults : Options
defaults = {
	evaluator: Pinned,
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
	["--evaluator", path, .. as rest] if !path.trim().is_empty() and !path.starts_with("-") => parse(rest, { ..options, evaluator: At(path) })
	["--evaluator", ..] => Err("Give --evaluator a path to the executable.")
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

run! : List(Str) => Try({}, Str)
run! = |args| {
	match args {
		["parse", .. as rest] => return parse_models!(rest)
		["validate", .. as rest] => return Validate.run!(Validate.parse(rest, Validate.defaults)?, Uncapped)
		["check-captures"] => return CaptureChecks.run!(Gate, [])
		["check-captures", "--uncapped"] => return CaptureChecks.run!(Full, [])
		["check-captures", "--recorded", .. as paths] => return CaptureChecks.run!(Gate, paths)
		_ => {}
	}
	options = parse(args, defaults)?
	available = names!("models")?
	selected = select(available, options.only)?
	pair(available, names!("models/parsed")?)?
	pair(names!("models/captures")?, names!("models/parsed/captures")?)?
	drivers = check_drivers!(names!("models/captures")?)?.keep_if(|name| selected.contains(name))
	_ = Evaluator.current!(selected.concat(drivers.map(|name| "captures/${name}")))?
	# A replay must never pick up unselected models or a previous run's
	# traces, even after a partial failure or a decrease in --n-traces.
	if Path.exists!(Path.utf8(trace_root)) ?? Bool.False {
		Path.delete_all!(Path.utf8(trace_root)) ? |_| "Could not clear ${trace_root}."
	}
	Path.create_all!(Path.utf8(trace_root)) ? |_| "Could not create ${trace_root}."
	# Another executable is not pinned, and a random search differs each time.
	seed = match options.seed {
		Fixed(n) => n
		Random => (Random.seed_u32!() ? |_| "Could not choose a seed.").to_u64()
	}
	search = { samples: options.max_samples, steps: options.max_steps, traces: options.n_traces, seed }
	if options.seed == Random or options.evaluator != Pinned {
		Stdout.line!("Seed ${seed.to_str()}") ? |_| "Could not print the seed."
		check_all(search!(options.evaluator, search, selected)?)?
		return replay!()
	}
	if options.only.is_empty() {
		check_validation!()?
	}
	ignored = ModelCache.ignored!()
	searches = ModelCache.searches!(selected, Str.inspect(search))?
	var $stale = []
	for cached in searches {
		if ignored or !(Path.is_file!(Path.utf8(cached.archive)) ?? Bool.False) {
			$stale = $stale.append(cached)
		}
	}
	reused!(searches.len() - $stale.len(), searches.len(), "model searches")?
	done = search!(Pinned, search, $stale.map(|{ name, .. }| name))?
	for cached in $stale {
		# Keep what passed even when another model failed.
		if done.any(|{ name, problem }| name == cached.name and problem.is_empty()) {
			ModelCache.save!(cached, trace_root)?
		}
	}
	check_all(done)?

	host = Reuse.sources!(["host"])?
	tools = ModelCache.tools!()?
	var $subjects = []
	for cached in searches {
		$subjects = $subjects.append(ModelCache.replay!(cached, host, tools)?)
	}
	plans = Reuse.plans!($subjects)?
	var $replays = []
	for (cached, (subject, plan)) in List.map2(searches, List.map2($subjects, plans, |a, b| (a, b)), |a, b| (a, b)) {
		searched = $stale.any(|{ name, .. }| name == cached.name)
		if searched or !Reuse.current!(plan, "") {
			Reuse.forget!(plan)?
			if !searched {
				ModelCache.restore!(cached, trace_root)?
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

## A capture driver, its model and `CaptureModels` must name the same
## actions. Return the models that have a driver.
check_drivers! : List(Str) => Try(List(Str), Str)
check_drivers! = |files| {
	drivers = files.map(|file| file.drop_suffix(".qnt"))
	models = CaptureModels.schemas.map(|schema| schema.model)
	if Set.from_list(drivers) != Set.from_list(models) {
		return Err("models/captures/ and scripts/src/CaptureModels.roc name different models.")
	}
	# `CaptureModels` names each action it accepts in quotation marks.
	words = read!("scripts/src/CaptureModels.roc")?.split_on("\"")
	for { model, check_action, .. } in CaptureModels.schemas {
		accepted = words.keep_if(|word| check_action(word, []) != Unknown)
		same_actions(model, accepted, read!("models/${model}.qnt")?, read!("models/captures/${model}.qnt")?)?
	}
	Ok(drivers)
}

same_actions : Str, List(Str), Str, Str -> Try({}, Str)
same_actions = |model, accepted, rules, driver| {
	names = |text, opening, closing| text.split_on(opening).drop_first(1).keep_oks(|part| Ok(part.split_first(closing)?.before))
	defined = Set.from_list(names(rules, "action capture_", "("))
	driven = Set.from_list(names(driver, "row.name == \"", "\"").keep_if(|name| driver.contains("\"${name}\") rules::capture_${name}(row.args)\n")))
	all = defined.union(driven).union(Set.from_list(accepted))
	odd = all.to_list().drop_if(|name| defined.contains(name) and driven.contains(name) and accepted.contains(name))
	if odd.is_empty() {
		Ok({})
	} else {
		Err("models/${model}.qnt, models/captures/${model}.qnt and scripts/src/CaptureModels.roc do not all have ${Str.join_with(odd.sort_with(Build.compare), ", ")}.")
	}
}

expect {
	rules = "  action capture_go(args) = go\n  action capture_stop(args) = stop\n"
	line = |name, action| "    else if (row.name == \"${name}\") rules::capture_${action}(row.args)\n"
	same_actions("m", ["go", "stop"], rules, line("go", "go").concat(line("stop", "stop"))) == Ok({}) and
		same_actions("m", ["go", "stop"], rules, line("go", "go")).is_err() and
			same_actions("m", ["go", "stop"], rules, line("go", "go").concat(line("stop", "go"))).is_err() and
				same_actions("m", ["go"], rules, line("go", "go").concat(line("stop", "stop"))).is_err()
}

## Every model has a parsed form and every parsed form has a model.
pair : List(Str), List(Str) -> Try({}, Str)
pair = |models, parsed| {
	stems = |files, suffix| Set.from_list(files.keep_if(|file| file.ends_with(suffix)).map(|file| file.drop_suffix(suffix)))
	(sources, forms) = (stems(models, ".qnt"), stems(parsed, ".txt"))
	odd = sources.difference(forms).union(forms.difference(sources)).to_list().sort_with(Build.compare)
	if odd.is_empty() {
		Ok({})
	} else {
		Err("models/parsed/ does not match the models: ${Str.join_with(odd, ", ")}. Run `blueprint run test-models -- parse`, which needs Node.js.")
	}
}

expect pair(["a.qnt", "README.md"], ["a.txt", "captures"]) == Ok({}) and pair(["a.qnt"], []).is_err() and pair([], ["a.txt"]).is_err()

Outcome : { name : Str, problem : Str }

check_all : List(Outcome) -> Try({}, Str)
check_all = |outcomes| {
	problems = outcomes.map(|{ problem, .. }| problem).drop_if(Str.is_empty)
	if (problems.is_empty()) Ok({}) else Err(Str.join_with(problems, "\nmodels: "))
}

work_root : Str
work_root = "build/model-searches"

## Run the witnesses and the search of these models, leaving the traces of
## each one that passes under `trace_root`.
search! : [Pinned, At(Str)], Evaluator.Search, List(Str) => Try(List(Outcome), Str)
search! = |chosen, search, names| {
	if names.is_empty() {
		return Ok([])
	}
	evaluator = match chosen {
		Pinned => Evaluator.install!()?
		At(path) => path
	}
	if Path.exists!(Path.utf8(work_root)) ?? Bool.False {
		Path.delete_all!(Path.utf8(work_root)) ? |_| "Could not clear ${work_root}."
	}
	models = Evaluator.load!(names)?
	for parsed in models {
		dir = "${work_root}/${parsed.name}"
		Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
		write!("${dir}/table", parsed.table)?
		{ head, tail } = Evaluator.search_input(parsed, search)
		write!("${dir}/search.head", head)?
		write!("${dir}/search.tail", tail)?
		for witness in parsed.witnesses {
			input = Evaluator.witness_input(witness)
			write!("${dir}/witness-${witness.name}.head", input.head)?
			write!("${dir}/witness-${witness.name}.tail", input.tail)?
		}
	}
	# The largest models usually take longest. Start them first, so that the
	# last one does not run alone.
	jobs = largest_first(models.map(|{ name, table, .. }| (name, table.count_utf8_bytes()))).map(
		|name| {
			run = |what, command| { ..Jobs.step("sh", ["-c", evaluate, "sh", "${work_root}/${name}", evaluator, what, command]), shown: "${what} of models/${name}.qnt" }
			{ name, steps: [run("witness", "test-from-stdin"), run("search", "simulate-from-stdin")] }
		},
	)
	Jobs.check(Jobs.run!(Jobs.machine!().light, jobs)?)?
	var $outcomes = []
	for parsed in models {
		problem = match judge!(parsed, search)? {
			Ok({}) => ""
			Err(message) => message
		}
		$outcomes = $outcomes.append({ name: parsed.name, problem })
	}
	Ok($outcomes)
}

## Join each input around the model's table, which its commands share.
evaluate : Str
evaluate = "set -eo pipefail; cd \"$1\"; for head in \"$3\"*.head; do name=\"\${head%.head}\"; cat \"$head\" table \"$name.tail\" | \"$2\" \"$4\" > \"$name.out\" 2> error || { cat error >&2; exit 1; }; done"

## Whether one model passed, once its traces are where the replay reads them.
judge! : Evaluator.Parsed, Evaluator.Search => Try(Try({}, Str), Str)
judge! = |parsed, { samples, traces: wanted, .. }| {
	dir = "${work_root}/${parsed.name}"
	for witness in parsed.witnesses {
		output = read!("${dir}/witness-${witness.name}.out")?
		match Evaluator.judge_witness(parsed, witness, output) {
			Ok({}) => {}
			Err(problem) => return Ok(Err(problem))
		}
	}
	output = read!("${dir}/search.out")?
	traces = Evaluator.traces(output)
	match Evaluator.judge_search(parsed, output) {
		Ok({}) => {}
		Err(problem) => {
			trace = "${dir}/failed.itf.json"
			write!(trace, traces.first() ?? "")?
			return Ok(Err("${problem} The trace is in ${trace}."))
		}
	}
	if traces.len() != wanted.to_u64() {
		return Ok(Err("${parsed.name}: The search kept ${traces.len().to_str()} traces but ${wanted.to_str()} were requested."))
	}
	Path.create_all!(Path.utf8("${trace_root}/${parsed.name}")) ? |_| "Could not create ${trace_root}/${parsed.name}."
	var $index = 0.U64
	for trace in traces {
		write!("${trace_root}/${parsed.name}/gen-${$index.to_str()}.itf.json", trace)?
		$index = $index + 1
	}
	Stdout.line!("PASS ${parsed.name} ${parsed.witnesses.len().to_str()} witnesses and ${samples.to_str()} simulations") ? |_| "Could not print the result."
	Ok(Ok({}))
}

read! : Str => Try(Str, Str)
read! = |path| Path.read_utf8!(Path.utf8(path)).map_err(|_| "Could not read ${path}.")

write! : Str, Str => Try({}, Str)
write! = |path, text| Path.write_utf8!(Path.utf8(path), text).map_err(|_| "Could not write ${path}.")

## Check that the capture validator still refuses a wrong recording.
check_validation! : () => Try({}, Str)
check_validation! = || {
	drivers = Reuse.sources!(["models/parsed/captures"])?
	subject = { name: "validator", roots: ["scripts/src/Validate.roc"], files: drivers.append("models/evaluator.sha256"), facts: [] }
	plan = Reuse.plans!([subject])?.first() ? |_| "The validator check has no fingerprint."
	if !ModelCache.ignored!() and Reuse.current!(plan, "") {
		return Ok({})
	}
	Reuse.forget!(plan)?
	Validate.check!()?
	Reuse.record!(subject, plan, "")
}

## Write the parsed forms. This is the one command that needs Node.js.
parse_models! : List(Str) => Try({}, Str)
parse_models! = |args| {
	if !(Path.is_file!(Path.utf8("models/node_modules/.package-lock.json")) ?? Bool.False) {
		step!("npm", ["ci", "--prefix", "models"])?
	}
	step!("node", ["models/parse.mjs"].concat(args))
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
expect parse(["--evaluator", "./evaluator", "--n-traces", "3", "--max-samples=4", "--max-steps", "5", "--seed=1", "models/handle_table.qnt"], defaults) == Ok({ ..defaults, evaluator: At("./evaluator"), n_traces: 3, max_samples: 4, max_steps: 5, seed: Fixed(1), only: ["handle_table"] })

## Validate all three positive bounds including missing and malformed values.
expect ["--max-samples", "--max-steps", "--n-traces"].all(|flag|
	parse([flag], defaults).is_err() and ["0", "-1", "x", "4294967296"].all(|value| parse([flag, value], defaults).is_err()))

## Retaining more traces than simulations must fail in either order.
expect parse(["--max-samples", "3", "--n-traces", "4"], defaults).is_err() and parse(["--n-traces=4", "--max-samples=3"], defaults).is_err() and parse(["--max-samples", "100"], defaults).is_ok()

## Reject unknown options, absent paths and invalid seeds.
expect [["--seeds"], ["--evaluator"], ["--evaluator", ""], ["--evaluator", "--seed"], ["--seed"], ["--seed=-1"], ["--seed", "abc"]].all(|args| parse(args, defaults).is_err())

## Selection checks every name and excludes unrelated files.
expect select(["b.qnt", "a.qnt", "README.md"], []) == Ok(["a", "b"]) and select(["a.qnt"], ["a", "a"]) == Ok(["a"]) and select(["a.qnt"], ["b"]).is_err() and select([], []).is_err()

expect largest_first([("a", 1), ("b", 3), ("c", 2)]) == ["b", "c", "a"]
