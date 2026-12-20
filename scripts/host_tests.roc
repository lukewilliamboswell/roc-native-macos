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
	match mode {
		RunAll => core_test!(target, mode, sanitizers.first() ?? Plain)?
		_ => {}
	}

	_ = ZigBuild.check!("")?
	host_sources = HostSources.collect!("host", ["host/tests", "host/zig"])?
	diagnostics = "host/tests/concurrency"
	test_sources = HostSources.collect!("host/tests", [diagnostics])?.drop_if(|path| path == "host/tests/CoreShim.swift")
	if mode == RunAll {
		check_concurrency!(target, host_sources, diagnostics)?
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
	for sanitizer in sanitizers {
		test_build!(target, host_sources, test_sources, generated, mode, sanitizer)?
	}
	Ok({})
}

## Compile negative fixtures individually against the production host.
check_concurrency! : Build.HostTarget, List(Str), Str => Try({}, Str)
check_concurrency! = |target, host_sources, dir| {
	fixtures = HostSources.collect!(dir, [])?
	if fixtures.len() != 2 {
		return Err("Expected two Swift concurrency fixtures under ${dir}.")
	}
	flags = ["-target", target.swift, "-whole-module-optimization", "-typecheck", "-import-objc-header", "host/bridging.h"].concat(Build.swift_language_args(Bool.False))
	for fixture in fixtures {
		source = Path.read_utf8!(Path.utf8(fixture)) ? |_| "Could not read ${fixture}."
		marker = "// expected-error: "
		message = source.split_on("\n").map(Str.trim).find_first(|line| line.starts_with(marker)) ? |_| "${fixture} has no expected-error comment."
		expected = message.drop_prefix(marker)
		result = Cmd.new("swiftc").args(flags.concat(host_sources).append(fixture).map(OsStr.from_str)).run!() ? |err| "Could not typecheck ${fixture}: ${Str.inspect(err)}."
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

test_build! : Build.HostTarget, List(Str), List(Str), Str, Build.Mode, Build.Sanitizer => Try({}, Str)
test_build! = |target, host_sources, test_sources, generated, mode, sanitizer| {
	{ dir, clang_flags, runtime, swift_flags: _ } = Build.host_test_build(sanitizer)
	output = "${dir}/runner"
	registry = "${dir}/Cases.swift"
	sources = test_sources.append(registry)
	match Build.shared_names(host_sources.concat(sources)) {
		[collision, ..] => return Err("Every Swift source needs its own name, but ${Str.join_with(collision.paths, ", ")} share ${collision.name}.")
		[] => {}
	}
	Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
	Path.write_utf8!(Path.utf8(registry), generated.concat(work_counter_names_swift)) ? |_| "Could not write ${registry}."
	# Run the C interface stress and panic tests once, in the plain pass.
	ZigBuild.compile!(target, dir, sanitizer, sanitizer == Plain and mode == RunAll)?
	clang_args = ["clang", "-target", target.swift, "-g", "-c", "host/tests/engine_stub.c", "-o", "${dir}/engine_stub.o"].concat(clang_flags)
	step!(Cmd.new("xcrun").args(clang_args.map(OsStr.from_str)), "Compiling the stub engine in ${dir}")?
	swift_args = Build.host_test_args({ target, host_sources, test_sources: sources, sanitizer })
	step!(Cmd.new("swiftc").args(swift_args.map(OsStr.from_str)), "Compiling the Swift host tests in ${dir}")?
	run_tests!(output, runtime, mode)
}

## Link the core with its own test runner and the generated ABI alone. Whole-module
## optimization removes the unused generated wrappers that call into Roc.
core_test! : Build.HostTarget, Build.Mode, Build.Sanitizer => Try({}, Str)
core_test! = |target, mode, sanitizer| {
	{ dir, runtime, .. } = Build.host_test_build(sanitizer)
	output = "${dir}/core-runner"
	registry = "${dir}/CoreCases.swift"
	suites = ["DeclarationsTests", "HandleTableModelTests", "HttpRequestTests", "KeyFocusModelTests", "KeymapTests", "MediaQueriesModelTests", "PendingModelTests", "ReaderTests", "SettingsTests", "SpecStepsTests", "TurnQueueModelTests", "WireTests", "WorkTests"]
	generated = Build.cases_swift(suites) ? |DuplicateSuiteName(name)| "Duplicate core test suite ${name}."
	Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
	Path.write_utf8!(Path.utf8(registry), generated.concat(work_counter_names_swift)) ? |_| "Could not write ${registry}."
	sources = HostSources.collect!("host/core", [])?
	test_sources = ["host/tests/Runner.swift", "host/tests/ItfTrace.swift", registry].concat(suites.map(|suite| "host/tests/${suite}.swift"))
	args = ["-target", target.swift, "-O", "-whole-module-optimization", "-D", "HOST_TEST", "-D", "CORE_TEST", "-o", output, "-Xlinker", "-dead_strip"]
		.concat(Build.host_test_flags(sanitizer))
		.concat(Build.core_swift_args(sources))
		.concat(test_sources)
	step!(Cmd.new("swiftc").args(args.map(OsStr.from_str)), "Compiling the standalone Swift core tests in ${dir}")?
	run_tests!(output, runtime, mode)
}

# Check the tool's names against the actual enum in the Swift test runner.
work_counter_names_swift = "\nlet specWorkCounterNames = [${Str.join_with(Spec.work_counter_names.map(Str.inspect), ", ")}]\n"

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
