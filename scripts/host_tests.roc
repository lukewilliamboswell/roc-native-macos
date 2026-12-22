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
import src/HostTestLock
import src/HostSources
import src/Jobs
import src/Programs
import src/Reuse
import src/Spec
import src/ZigBuild

## Compile headless test executables with the host's internal declarations
## visible to the tests. The real app entry point and engine are absent.
main! : List(OsStr) => Try({}, _)
main! = |raw| {
	args = match raw {
		[first, .. as rest] if OsStr.display(first) == "--" => rest
		_ => raw
	}
	if !HostTestLock.held!() {
		return HostTestLock.run!("scripts/host_tests.roc", args)
	}
	match run!(args.map(OsStr.display)) {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!("host-tests: ${problem}")?
			Err(Exit(1))
		}
	}
}

run! : List(Str) => Try({}, Str)
run! = |args| {
	(chosen, selection) = match Build.take_sanitizer(args, Default, []) {
		Ok(parsed) => parsed
		Err(MissingSanitizer) => return Err("Give --sanitize one of none, thread or address.")
		Err(UnknownSanitizer(name)) => return Err("Unknown host test sanitizer ${Str.inspect(name)}.")
		Err(DuplicateSanitizer) => return Err("Give --sanitize at most once.")
	}
	mode = match Build.parse_mode(selection) {
		Ok(parsed) => parsed
		Err(MissingFilter) => return Err("Give --filter a case name or substring.")
		Err(MissingTraceDir) => return Err("Give --traces a directory of model traces.")
		Err(UnknownFlag(flag)) => return Err("Unknown host test option ${Str.inspect(flag)}.")
		Err(UnexpectedArg(arg)) => return Err("Unexpected host test argument ${Str.inspect(arg)}.")
	}

	# A test may not opt out of the pinned compiler check.
	action = Path.read_utf8!(Path.utf8(Build.toolchain_pin_path)) ? |_| "Could not read ${Build.toolchain_pin_path}."
	pin = Build.toolchain_pin(action) ? |NoPin(field)| "Missing Xcode pin ${field} in ${Build.toolchain_pin_path}."
	xcode = Cmd.new("xcodebuild").args(["-version"]).capture!() ?? ""
	swift = Cmd.new("swiftc").args(["--version"]).capture!() ?? ""
	_ = Build.toolchain_check(pin, Build.toolchain_found(xcode, swift), "")?
	machine = (Cmd.new("uname").args(["-m"]).capture!() ?? "").trim()
	target = Build.host_targets.find_first(|t| t.swift.starts_with("${machine}-")) ? |_| "Unsupported host architecture ${Str.inspect(machine)}."

	sanitizers = Build.host_test_sanitizers(mode, chosen)
	{ version: zig, .. } = ZigBuild.check!("")?
	# What the compiler or a test reads: sources, headers, corpora and the
	# assets that a test sets as its app's.
	inputs = {
		files: Reuse.sources!(["host", "models/traces", "platform/Ui.roc", "examples/counter/assets", "tests/apps/windows/assets"])?.drop_if(|path| path.ends_with(".md") or path == "host/interfaces.json"),
		facts: [Reuse.tool!("swiftc", ["--version"])?, "xcode ${xcode.trim()}", "zig ${zig}"],
	}
	match mode {
		RunAll => core_test!(target, mode, sanitizers.first() ?? Plain, inputs)?
		_ => {}
	}

	host_sources = HostSources.collect!("host", ["host/tests", "host/zig"])?
	diagnostics = "host/tests/concurrency"
	test_sources = HostSources.collect!("host/tests", [diagnostics])?.drop_if(|path| path == "host/tests/CoreShim.swift")
	if mode == RunAll {
		check_concurrency!(target, host_sources, diagnostics, inputs)?
	}
	var $names = []
	for path in test_sources {
		name = path.drop_prefix("host/tests/").drop_suffix(".swift")
		if name.contains("/") {
			return Err("Put ${path} directly under host/tests/.")
		}
		if name.ends_with("Tests") {
			$names = $names.append(name)
		}
	}
	if $names.is_empty() {
		return Err("No Swift test suites were found in host/tests/.")
	}
	generated = Build.cases_swift($names) ? |DuplicateSuiteName(name)| "Duplicate host test suite ${name}."
	# Builds that run together share the cores and the memory.
	{ swift: swift_width, heavy, .. } = Jobs.machine!()
	together = if (sanitizers.len() < heavy) sanitizers.len() else heavy
	jobs = Jobs.at_least_one(swift_width // Jobs.at_least_one(together))
	var $builds = []
	for sanitizer in sanitizers {
		linked = linked_inputs(inputs, ZigBuild.library!(target, sanitizer)?)
		$builds = $builds.append(test_build!(target, host_sources, test_sources, generated, sanitizer, jobs, linked)?)
	}
	built!(Reuse, $builds)?
	if mode == RunAll and sanitizers.contains(Plain) {
		# Run the C interface stress and panic tests once, in the plain pass.
		built!(Programs.keep!(), [ZigBuild.work!(target, Plain, Tests)?])?
	}
	# The cases time out and race on purpose, so each build's run is alone.
	for sanitizer in sanitizers {
		{ dir, runtime, .. } = Build.host_test_build(sanitizer)
		runner = "${dir}/runner"
		if mode == RunAll and Programs.keep!() == Reuse {
			run_changed!(runner, runtime, linked_inputs(inputs, Build.zig_library(Build.zig_dir(target, sanitizer))))?
		} else {
			run_tests!(runner, runtime, mode)?
		}
	}
	Ok({})
}

Inputs : { files : List(Str), facts : List(Str) }

## A runner links the worker runtime too.
linked_inputs : Inputs, Str -> Inputs
linked_inputs = |inputs, library| { ..inputs, files: inputs.files.append(library) }

work : Inputs, Str, Str, List(Jobs.Step) -> Programs.Work
work = |inputs, name, output, steps| {
	subject: { name: "host-tests/${name}", roots: [], files: inputs.files, facts: inputs.facts.concat(steps.map(|step| step.shown)) },
	output,
	steps,
}

built! : Programs.Keep, List(Programs.Work) => Try({}, Str)
built! = |keep, builds|
	match Programs.run!(keep, Jobs.machine!().heavy, builds)?.first() {
		Ok(problem) => Err(problem)
		Err(_) => Ok({})
	}

## Code that Swift must refuse, with the error that it must give.
refused : List({ fixture : Str, expected : Str })
refused = [
	{ fixture: "HostFromBackground.swift", expected: "call to main actor-isolated instance method 'send(_:_:_:as:sheetID:popoverDismissalID:windowEvent:order:)'" },
	{ fixture: "RocListAcrossQueues.swift", expected: "capture of 'list' with non-Sendable type 'RocList'" },
]

## Whether there are fixtures and each has exactly one row, and no row is left.
each_named_once : List(Str), List(Str) -> Bool
each_named_once = |fixtures, rows| !rows.is_empty() and rows.len() == fixtures.len() and Set.from_list(rows) == Set.from_list(fixtures)

expect each_named_once(["a", "b"], ["b", "a"])
expect !each_named_once([], []) and !each_named_once(["a"], []) and !each_named_once([], ["a"]) and !each_named_once(["a"], ["a", "a"]) and !each_named_once(["a", "b"], ["a"])

## Compile negative fixtures individually against the production host.
check_concurrency! : Build.HostTarget, List(Str), Str, Inputs => Try({}, Str)
check_concurrency! = |target, host_sources, dir, inputs| {
	fixtures = HostSources.collect!(dir, [])?
	if !each_named_once(fixtures, refused.map(|entry| "${dir}/${entry.fixture}")) {
		return Err("Name each Swift fixture under ${dir} once in scripts/host_tests.roc, with the error that it must give. There must be at least one.")
	}
	flags = ["-target", target.swift, "-whole-module-optimization", "-typecheck", "-import-objc-header", "host/bridging.h"].concat(Build.swift_language_args(Bool.False))
	concurrency = work(inputs, "concurrency", "", [Jobs.step("swiftc", flags)])
	# This script judges what the compiler reports.
	subject = { ..concurrency.subject, files: concurrency.subject.files.append("scripts/host_tests.roc") }
	plan = Reuse.plans!([subject])?.first() ? |_| "Could not plan the concurrency checks."
	if Programs.keep!() == Reuse and Reuse.current!(plan, "") {
		return Stdout.line!("REUSE ${dir}").map_err(|_| "Could not print the concurrency check result.")
	}
	Reuse.forget!(plan)?
	for { fixture: name, expected } in refused {
		fixture = "${dir}/${name}"
		result = Cmd.new("swiftc").args(flags.concat(host_sources).append(fixture).map(OsStr.from_str)).run!() ? |err| "Could not typecheck ${fixture}: ${Str.inspect(err)}."
		diagnostics = Str.from_utf8_lossy(result.stderr_bytes)
		errors = diagnostics.split_on("\n").keep_if(|line| !line.starts_with(" ") and line.contains(": error: "))
		match errors {
			[error] if result.status == Exited(1) and error.starts_with(fixture) and error.contains(expected) => {}
			_ => return Err("${fixture} did not produce exactly the expected diagnostic ${Str.inspect(expected)}:\n${diagnostics}")
		}
		Stdout.line!("PASS ${fixture}") ? |_| "Could not print the concurrency check result."
	}
	Reuse.record!(subject, plan, "")
}

## One sanitizer's runner. Model replay and the capture checks use the same
## executables, so an unchanged host is compiled once for all of them.
test_build! : Build.HostTarget, List(Str), List(Str), Str, Build.Sanitizer, U64, Inputs => Try(Programs.Work, Str)
test_build! = |target, host_sources, test_sources, generated, sanitizer, jobs, inputs| {
	{ dir, clang_flags, .. } = Build.host_test_build(sanitizer)
	output = "${dir}/runner"
	registry = "${dir}/Cases.swift"
	sources = test_sources.append(registry)
	match Build.shared_names(host_sources.concat(sources)) {
		[collision, ..] => return Err("Every Swift source needs its own name, but ${Str.join_with(collision.paths, ", ")} share ${collision.name}.")
		[] => {}
	}
	Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
	write_changed!(registry, generated.concat(work_counter_names_swift))?
	clang_args = ["clang", "-target", target.swift, "-g", "-c", "host/tests/engine_stub.c", "-o", "${dir}/engine_stub.o"].concat(clang_flags)
	swift = Build.host_test_args({ target, host_sources, test_sources: sources, sanitizer })
	# The number of jobs changes only the time, so it is not in the step's name.
	compile = { ..Jobs.step("swiftc", swift.compile), command: Jobs.step("swiftc", ["-j${jobs.to_str()}"].concat(swift.compile)).command }
	steps = [Jobs.step("xcrun", clang_args), compile, Jobs.step("swiftc", swift.link)]
	registered = { ..inputs, files: inputs.files.append(registry) }
	objects = "${dir}/objects"
	keep_records!(objects, "${dir}/outputs.json", swift.sources, registered, swift.compile)?
	fresh = [Jobs.step("rm", ["-rf", objects]), Jobs.step("mkdir", ["-p", objects])]
	clean = work({ ..registered, facts: registered.facts.append("compiled from clean") }, output, output, fresh.concat(steps))
	if Programs.keep!() == Rerun {
		return Ok(clean)
	}
	# A runner that was compiled from clean serves here as well.
	plan = Reuse.plans!([clean.subject])?.first() ? |_| "${output} has no fingerprint."
	Ok(if (Reuse.current!(plan, output)) clean else work(registered, output, output, steps))
}

## The driver follows changes to Swift sources. Start its records again when
## anything else that it compiles with changes: the compiler, the options,
## the list of files or a header.
keep_records! : Str, Str, List(Str), Inputs, List(Str) => Try({}, Str)
keep_records! = |objects, outputs, sources, inputs, args| {
	headers = inputs.files.keep_if(|path| path.ends_with(".h") or path.ends_with(".modulemap"))
	plan = Reuse.plans!([{ name: "", roots: [], files: headers, facts: inputs.facts.concat(args) }])?.first() ? |_| "The Swift options have no fingerprint."
	key = "${objects}.txt"
	if (Path.read_utf8!(Path.utf8(key)) ?? "") != plan.text {
		if Path.exists!(Path.utf8(objects)) ?? Bool.False {
			Path.delete_all!(Path.utf8(objects)) ? |_| "Could not clear ${objects}."
		}
		Path.create_all!(Path.utf8(objects)) ? |_| "Could not create ${objects}."
		Path.write_utf8!(Path.utf8(outputs), Build.swift_output_map(objects, sources)) ? |_| "Could not write ${outputs}."
		Path.write_utf8!(Path.utf8(key), plan.text) ? |_| "Could not write ${key}."
	}
	Ok({})
}

## The driver compares times, so leave a file that already holds this text.
write_changed! : Str, Str => Try({}, Str)
write_changed! = |path, text|
	if (Path.read_utf8!(Path.utf8(path)) ?? "") == text {
		Ok({})
	} else {
		Path.write_utf8!(Path.utf8(path), text).map_err(|_| "Could not write ${path}.")
	}

## Link the core with its own test runner and the generated ABI alone. Whole-module
## optimization removes the unused generated wrappers that call into Roc.
core_test! : Build.HostTarget, Build.Mode, Build.Sanitizer, Inputs => Try({}, Str)
core_test! = |target, mode, sanitizer, inputs| {
	{ dir, runtime, .. } = Build.host_test_build(sanitizer)
	output = "${dir}/core-runner"
	registry = "${dir}/CoreCases.swift"
	suites = ["DeclarationsTests", "HandleTableModelTests", "HttpRequestTests", "KeyFocusModelTests", "KeymapTests", "MediaQueriesModelTests", "PendingModelTests", "ReaderTests", "SettingsTests", "SpecStepsTests", "TurnQueueModelTests", "WireTests", "WorkTests", "WorkerPoolModelTests"]
	generated = Build.cases_swift(suites) ? |DuplicateSuiteName(name)| "Duplicate core test suite ${name}."
	Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
	Path.write_utf8!(Path.utf8(registry), generated.concat(work_counter_names_swift)) ? |_| "Could not write ${registry}."
	sources = HostSources.collect!("host/core", [])?
	test_sources = ["host/tests/Runner.swift", "host/tests/ItfTrace.swift", registry].concat(suites.map(|suite| "host/tests/${suite}.swift"))
	args = ["-target", target.swift, "-O", "-whole-module-optimization", "-D", "HOST_TEST", "-D", "CORE_TEST", "-o", output, "-Xlinker", "-dead_strip"]
		.concat(Build.host_test_flags(sanitizer))
		.concat(Build.core_swift_args(sources))
		.concat(test_sources)
	built!(Reuse, [work({ ..inputs, files: inputs.files.append(registry) }, output, output, [Jobs.step("swiftc", args)])])?
	run_tests!(output, runtime, mode)
}

# Check the tool's names against the actual enum in the Swift test runner.
work_counter_names_swift = "\nlet specWorkCounterNames = [${Str.join_with(Spec.work_counter_names.map(Str.inspect), ", ")}]\n"

## Run every case, unless this runner passed them with the same files. The
## full gate always runs them.
run_changed! : Str, List((Str, Str)), Inputs => Try({}, Str)
run_changed! = |runner, runtime, inputs| {
	system = Cmd.new("sw_vers").capture!() ? |_| "Could not read the macOS version."
	subject = {
		name: "host-tests/${runner}-passed",
		roots: [],
		files: inputs.files.append(runner),
		facts: [system.trim()].concat(runtime.map(|(name, value)| "${name}=${value}")),
	}
	plan = Reuse.plans!([subject])?.first() ? |_| "${runner} has no fingerprint."
	if Reuse.current!(plan, "") {
		return Stdout.line!("REUSE ${runner}, which passed every case with these files").map_err(|_| "Could not print the reused result.")
	}
	Reuse.forget!(plan)?
	run_tests!(runner, runtime, RunAll)?
	Reuse.record!(subject, plan, "")
}

run_tests! : Str, List((Str, Str)), Build.Mode => Try({}, Str)
run_tests! = |output, runtime, mode| {
	runner = runtime.fold(Cmd.new(OsStr.from_str(output)), |command, (name, value)| command.env(OsStr.from_str(name), OsStr.from_str(value)))
	selected = match mode {
		RunAll => runner
		ListOnly => runner.args(["--list"])
		Filter(value) => runner.args(["--filter", OsStr.from_str(value)])
		TraceDir(path) => runner.args(["--traces", OsStr.from_str(path)])
	}
	if mode == RunAll {
		Stdout.line!("RUN ${output}") ? |_| "Could not print the runner path."
	}
	step!(selected, "Running ${output}")
}

step! : Cmd.Command, Str => Try({}, Str)
step! = |command, description| {
	result = command.inherit_stdio().run!() ? |err| "${description} failed with ${Str.inspect(err)}."
	match result.status {
		Exited(0) => Ok({})
		_ => Err("${description} failed with ${Str.inspect(result.status)}.")
	}
}
