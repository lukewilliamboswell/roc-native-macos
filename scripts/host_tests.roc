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
import src/Build
import src/HostTestLock
import src/HostModules
import src/HostSources
import src/Jobs
import src/Programs
import src/Files
import src/Spec
import src/SwiftRecords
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
	match mode {
		BuiltTraceDir(_) => {
			runner = runner_path(Plain)
			if !(Path.is_file!(Path.utf8(runner)) ?? Bool.False) {
				return Err("${runner} is not built. Leave out --built.")
			}
			Programs.stamp!(runner)?
			return run_tests!(runner, Build.host_test_build(Plain).runtime, mode)
		}
		_ => {}
	}

	# A test may not opt out of the pinned compiler check.
	action = Path.read_utf8!(Path.utf8(Build.toolchain_pin_path)) ? |_| "Could not read ${Build.toolchain_pin_path}."
	pin = Build.toolchain_pin(action) ? |NoPin(field)| "Missing Xcode pin ${field} in ${Build.toolchain_pin_path}."
	xcode = Cmd.new("xcodebuild").args(["-version"]).capture!() ?? ""
	swift = Cmd.new("swiftc").args(["--version"]).capture!() ?? ""
	_ = Build.toolchain_check(pin, Build.toolchain_found(xcode, swift), "")?
	machine = (Cmd.new("uname").args(["-m"]).capture!() ?? "").trim()
	target = Build.host_targets.find_first(|t| t.swift.starts_with("${machine}-")) ? |_| "Unsupported host architecture ${Str.inspect(machine)}."

	{ version: zig, .. } = ZigBuild.check!("")?
	if mode == Bench {
		if chosen != Default {
			return Err("Give --bench without --sanitize, because the Zig searches run in the plain build.")
		}
		return report([
			{ name: "long searches of the Zig runtime", result: ran(ZigBuild.bench!(target)) },
			{ name: "many switches of Roc's code", result: ran(check_switches!(target, Dev, "20000")) },
			{ name: "switches of Roc's code, as an app ships", result: ran(check_switches!(target, Speed, "20000")) },
			{ name: "no switches in Roc's interpreter", result: ran(check_switches!(target, Interpreter, "0")) },
		])
	}
	sanitizers = Build.host_test_sanitizers(mode, chosen)
	# What a compile reads beside its sources. The driver's records hold the
	# checkout's path.
	headers = Files.sources!(["host"])?.keep_if(|path| path.ends_with(".h") or HostModules.is_module_map(path))
	facts = [swift.trim(), "xcode ${xcode.trim()}", "zig ${zig}", "checkout ${ZigBuild.root!()?}"]

	host_sources = HostSources.collect!("host", ["host/tests", "host/zig"])?
	diagnostics = "host/tests/concurrency"
	test_sources = HostSources.collect!("host/tests", [diagnostics])?
	var $names = []
	for path in test_sources {
		name = path.drop_prefix("host/tests/").drop_suffix(".swift")
		if name.contains("/") {
			return Err("Put ${path} directly under host/tests/.")
		}
		if name.ends_with("Tests") {
			source = Path.read_utf8!(Path.utf8(path)) ? |_| "Could not read ${path}."
			Build.suite_check(name, source)?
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
		_ = ZigBuild.library!(target, sanitizer)?
		$builds = $builds.append(test_build!(target, host_sources, test_sources, generated, sanitizer, jobs, { headers, facts })?)
	}
	built = Jobs.run!(heavy, $builds)?
	var $outcomes = [{ name: "clock reads and recorder switches", result: ran(check_timings!()) }]
	if mode == RunAll and sanitizers.contains(Plain) and build_of(built, runner_path(Plain)) == Built {
		# Run the C interface stress and panic tests once, in the plain pass.
		$outcomes = $outcomes.concat([
			{ name: "Zig tests", result: ran(ZigBuild.test!(target)) },
			{ name: "switches of Roc's code", result: ran(check_switches!(target, Dev, "500")) },
			{ name: "imports", result: ran(check_imports!(target)) },
			{ name: "refused code", result: ran(check_concurrency!(target, diagnostics)) },
		])
	}
	# The cases time out and race on purpose, so each build's run is alone.
	# A failure in one says nothing of the next, so each that was built runs.
	for sanitizer in sanitizers {
		runner = runner_path(sanitizer)
		# The linker writes the SDK version that Roc's does (`Build.host_test_link_args`),
		# and the tool's own code changes it as in an app.
		result = match build_of(built, runner) {
			Built => match Programs.stamp!(runner) {
				Ok({}) => ran(run_tests!(runner, Build.host_test_build(sanitizer).runtime, mode))
				Err(problem) => Failed(problem)
			}
			NotBuilt(why) => DidNotRun(why)
		}
		$outcomes = $outcomes.append({ name: runner, result })
	}
	report($outcomes)
}

runner_path : Build.Sanitizer -> Str
runner_path = |sanitizer| "${Build.host_test_build(sanitizer).dir}/runner"

## The check of the sources that stage `pins` runs too, so that an author sees
## it here first.
check_timings! : () => Try({}, Str)
check_timings! = || Jobs.check(Jobs.run!(1, [{ name: "timings", steps: [Jobs.step("python3", ["tests/tool/host_timings.py"])] }])?)

## A build that is missing from the list never started, because one before it
## failed.
build_of : List(Jobs.Done), Str -> [Built, NotBuilt(Str)]
build_of = |done, runner| match done.find_first(|job| job.name == runner) {
	Ok({ problem: "", .. }) => Built
	Ok({ problem, .. }) => NotBuilt(problem)
	Err(_) => NotBuilt("Another build failed before this one began.")
}

Outcome : { name : Str, result : [Passed, Failed(Str), DidNotRun(Str)] }

ran : Try({}, Str) -> [Passed, Failed(Str), DidNotRun(Str)]
ran = |result| match result {
	Ok({}) => Passed
	Err(problem) => Failed(problem)
}

## When something failed, say how each part ended.
report : List(Outcome) -> Try({}, Str)
report = |outcomes| {
	if outcomes.all(|{ result, .. }| result == Passed) {
		return Ok({})
	}
	lines = outcomes.map(
		|{ name, result }| match result {
			Passed => "${name}: passed"
			Failed(problem) => "${name}: failed. ${problem}"
			DidNotRun(why) => "${name}: did not run. ${why}"
		},
	)
	Err("not everything passed.\n${Str.join_with(lines, "\n")}")
}

expect report([{ name: "a", result: Passed }]) == Ok({})
expect {
	done = [{ name: "a", problem: "", ms: 1 }, { name: "b", problem: "It broke.", ms: 1 }]
	built = ["a", "b", "c"].map(|name| build_of(done, name))
	built == [Built, NotBuilt("It broke."), NotBuilt("Another build failed before this one began.")]
}
expect report([{ name: "a", result: Failed("One case.") }, { name: "b", result: Passed }, { name: "c", result: DidNotRun("No build.") }]) == Err("not everything passed.\na: failed. One case.\nb: passed\nc: did not run. No build.")

## Interrupt real Roc code in the middle of its instructions, as a preemption
## does. The host's code gets the section that it has in an app, so that only
## Roc's is interrupted. No job may give way in an interpreter, under
## `roc main.roc` or on an Intel Mac (`mayGiveWay` in host/zig/src/stop.zig).
check_switches! : Build.HostTarget, [Dev, Speed, Interpreter], Str => Try({}, Str)
check_switches! = |target, profile, wanted| {
	library = ZigBuild.switch_host!(target)?
	bytes = Path.read_bytes!(Path.utf8(library)) ? |_| "Could not read ${library}."
	host = Build.host_section(bytes)?
	# Roc looks for the host beside the platform, so both are in the build folder.
	dir = "build/switch"
	inputs = "${dir}/targets/${target.roc}"
	Path.create_all!(Path.utf8(inputs)) ? |_| "Could not create ${inputs}."
	for file in ["main.roc", "platform.roc"] {
		text = Path.read_utf8!(Path.utf8("tests/switch/${file}")) ? |_| "Could not read tests/switch/${file}."
		write_changed!("${dir}/${file}", text)?
	}
	Path.write_bytes!(Path.utf8("${inputs}/libhost.a"), host.bytes) ? |_| "Could not write ${inputs}/libhost.a."
	switches = if (target.roc == "arm64mac") wanted else "0"
	(name, flags) = match profile {
		Dev => ("dev", ["--opt=dev"])
		Speed => ("speed", ["--opt=speed", "--specialize=no"])
		Interpreter => ("interpreter", ["--opt=interpreter"])
	}
	program = "${Build.zig_dir(target, Plain)}/switch-${name}"
	build = Jobs.step("roc", ["build"].concat(flags).concat(["--output=${program}", "${dir}/main.roc"]))
	run_mode = if (profile == Dev) [Jobs.step("roc", ["--opt=dev", "${dir}/main.roc", "--", "0"])] else []
	Jobs.check(Jobs.run!(1, [{ name: "switches of Roc's code, ${name}", steps: [build, Jobs.step(program, [switches])].concat(run_mode) }])?)
}

## Every interface is on disk by now, as in any build after the first. Check
## that a module still finds only the modules it sees, with the options of the
## tests and, for the app's modules, with those of a release.
check_imports! : Build.HostTarget => Try({}, Str)
check_imports! = |target| {
	{ dir, .. } = Build.host_test_build(Plain)
	groups = HostModules.groups(HostModules.host.concat(HostModules.tests), [])
	# Nothing can import the last module, which has no interface.
	names = HostModules.clang.map(|item| item.name).concat(groups.map(|group| group.name).drop_last(1))
	Path.create_all!(Path.utf8("${dir}/imports")) ? |_| "Could not create ${dir}/imports."
	var $checks = []
	for group in groups {
		path = "${dir}/imports/${group.name}.swift"
		write_changed!(path, HostModules.import_check(group, names))?
		tested = Build.host_test_import_args({ target, group, sanitizer: Plain }, path)
		released = Build.host_import_args(target, group, "${dir}/objects", path)
		compiles = if (HostModules.host.any(|item| item.name == group.name)) [("tests", tested), ("release", released)] else [("tests", tested)]
		$checks = $checks.concat(compiles.map(|(name, args)| { name: "imports of ${group.name} for ${name}", steps: [Jobs.step("swiftc", args)] }))
	}
	Jobs.check(Jobs.run!(Jobs.machine!().swift, $checks)?)
}

## Code that Swift must refuse, with the error that it must give.
refused : List({ fixture : Str, expected : Str })
refused = [
	{ fixture: "HostFromBackground.swift", expected: "call to main actor-isolated instance method 'send(" },
	{ fixture: "RocListAcrossQueues.swift", expected: "capture of 'list' with non-Sendable type 'RocList'" },
]

## Whether there are fixtures and each has exactly one row, and no row is left.
each_named_once : List(Str), List(Str) -> Bool
each_named_once = |fixtures, rows| !rows.is_empty() and rows.len() == fixtures.len() and Set.from_list(rows) == Set.from_list(fixtures)

expect each_named_once(["a", "b"], ["b", "a"])
expect !each_named_once([], []) and !each_named_once(["a"], []) and !each_named_once([], ["a"]) and !each_named_once(["a"], ["a", "a"]) and !each_named_once(["a", "b"], ["a"])

## Compile negative fixtures individually against the host's modules.
check_concurrency! : Build.HostTarget, Str => Try({}, Str)
check_concurrency! = |target, dir| {
	fixtures = HostSources.collect!(dir, [])?
	if !each_named_once(fixtures, refused.map(|entry| "${dir}/${entry.fixture}")) {
		return Err("Name each Swift fixture under ${dir} once in scripts/host_tests.roc, with the error that it must give. There must be at least one.")
	}
	groups = HostModules.groups(HostModules.host, [])
	page = groups.find_first(|group| group.name == "RocHost") ? |_| "The host has no RocHost module."
	search = HostModules.search({ group: { ..page, sees: page.sees.append(page.name) }, dir: "${Build.host_test_build(Plain).dir}/objects", up: "" })
	flags = ["-target", target.swift, "-typecheck", "-package-name", HostModules.package_name].concat(search).concat(Build.swift_language_args(Bool.False))
	for { fixture: name, expected } in refused {
		fixture = "${dir}/${name}"
		result = Cmd.new("swiftc").args(flags.append(fixture).map(OsStr.from_str)).run!() ? |err| "Could not typecheck ${fixture}: ${Str.inspect(err)}."
		diagnostics = Str.from_utf8_lossy(result.stderr_bytes)
		errors = diagnostics.split_on("\n").keep_if(|line| !line.starts_with(" ") and line.contains(": error: "))
		match errors {
			[error] if result.status == Exited(1) and error.starts_with(fixture) and error.contains(expected) => {}
			_ => return Err("${fixture} did not produce exactly the expected diagnostic ${Str.inspect(expected)}:\n${diagnostics}")
		}
		Stdout.line!("PASS ${fixture}") ? |_| "Could not print the concurrency check result."
	}
	Ok({})
}

## One sanitizer's runner. Model replay and the capture checks use the same
## executables. The driver compiles only what a change reaches.
test_build! : Build.HostTarget, List(Str), List(Str), Str, Build.Sanitizer, U64, SwiftRecords.Inputs => Try(Jobs.Job, Str)
test_build! = |target, host_sources, test_sources, generated, sanitizer, jobs, inputs| {
	{ dir, clang_flags, .. } = Build.host_test_build(sanitizer)
	registry = "${dir}/Cases.swift"
	names = "${dir}/WorkCounterNames.swift"
	match Build.shared_names(host_sources.concat(test_sources).concat([registry, names])) {
		[collision, ..] => return Err("Every Swift source needs its own name, but ${Str.join_with(collision.paths, ", ")} share ${collision.name}.")
		[] => {}
	}
	Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
	write_changed!(registry, generated)?
	write_changed!(names, work_counter_names_swift)?
	tests = HostModules.groups(HostModules.tests, test_sources).map(
		|group| match group.name {
			"HostTests" => { ..group, sources: group.sources.append(registry) }
			"HostCoreTests" => { ..group, sources: group.sources.append(names) }
			_ => group
		},
	)
	# The app's own entry point stays out of the test executable.
	groups = HostModules.groups(HostModules.host, host_sources.drop_if(|path| path.ends_with("/Main.swift"))).concat(tests)
	clang_args = ["clang", "-target", target.swift, "-g", "-c", "host/tests/engine_stub.c", "-o", "${dir}/engine_stub.o"].concat(clang_flags)
	objects = "${dir}/objects"
	compiles = groups.map(|group| { group, args: Build.host_test_args({ target, group, sanitizer }) })
	SwiftRecords.keep!(objects, compiles, inputs)?
	for group in groups {
		write_changed!(HostModules.map_file(objects, group), HostModules.output_map(objects, "", group))?
	}
	# The number of jobs changes only the time, so it is not in the step's name.
	modules = compiles.map(|{ args, .. }| { ..Jobs.step("swiftc", args), command: Jobs.step("swiftc", ["-j${jobs.to_str()}"].concat(args)).command })
	stub = Jobs.step("xcrun", clang_args)
	link = Jobs.step("swiftc", Build.host_test_link_args(target, groups, sanitizer))
	Ok({ name: runner_path(sanitizer), steps: [stub].concat(modules).append(link) })
}

## The driver compares times, so leave a file that already holds this text.
write_changed! : Str, Str => Try({}, Str)
write_changed! = |path, text|
	if (Path.read_utf8!(Path.utf8(path)) ?? "") == text {
		Ok({})
	} else {
		Path.write_utf8!(Path.utf8(path), text).map_err(|_| "Could not write ${path}.")
	}

# Check the tool's names against the actual enum in the Swift test runner.
work_counter_names_swift = "// Generated by scripts/host_tests.roc.\nlet specWorkCounterNames = [${Str.join_with(Spec.work_counter_names.map(Str.inspect), ", ")}]\n"

run_tests! : Str, List((Str, Str)), Build.Mode => Try({}, Str)
run_tests! = |output, runtime, mode| {
	runner = runtime.append(Spec.no_printers).fold(Cmd.new(OsStr.from_str(output)), |command, (name, value)| command.env(OsStr.from_str(name), OsStr.from_str(value)))
	selected = match mode {
		RunAll | Bench => runner
		ListOnly => runner.args(["--list"])
		Filter(value) => runner.args(["--filter", OsStr.from_str(value)])
		TraceDir(path) | BuiltTraceDir(path) => runner.args(["--traces", OsStr.from_str(path)])
	}
	if mode == RunAll {
		Stdout.line!("RUN ${output}") ? |_| "Could not print the runner path."
	}
	# What failed goes to standard error, which is kept to name it at the end.
	result = selected.stdin(Null).stdout(Inherit).stderr(Capture).run!() ? |err| "It could not run: ${Str.inspect(err)}."
	errors = Str.from_utf8_lossy(result.stderr_bytes)
	if !errors.is_empty() {
		Stderr.line!(errors.trim_end()) ? |_| "Could not print the errors of ${output}."
	}
	match result.status {
		Exited(0) => Ok({})
		status => Err(Str.join_with(["It ended with ${Str.inspect(status)}."].concat(failures(errors)), "\n\t"))
	}
}

failures : Str -> List(Str)
failures = |errors| errors.split_on("\n").keep_if(|line| line.starts_with("FAIL "))

expect failures("note\nFAIL a.swift:1: A.one: No.\n  more\nFAIL B.two: No.\n") == ["FAIL a.swift:1: A.one: No.", "FAIL B.two: No."]
