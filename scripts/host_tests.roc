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
import src/HostModules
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
	# assets that a test sets as its app's. The driver's records and the
	# runner hold the checkout's path.
	inputs = {
		files: Reuse.sources!(["host", "models/traces", "platform/Ui.roc", "examples/counter/assets", "tests/apps/windows/assets"])?.drop_if(|path| path.ends_with(".md") or path == "host/interfaces.json"),
		facts: [Reuse.tool!("swiftc", ["--version"])?, "xcode ${xcode.trim()}", "zig ${zig}", "checkout ${ZigBuild.root!()?}"],
	}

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
		linked = linked_inputs(inputs, ZigBuild.library!(target, sanitizer)?)
		$builds = $builds.append(test_build!(target, host_sources, test_sources, generated, sanitizer, jobs, linked)?)
	}
	compile_changed!($builds.map(|{ modules, .. }| modules).drop_if(List.is_empty))?
	built!(Reuse, $builds.map(|{ runner, .. }| runner))?
	if mode == RunAll and sanitizers.contains(Plain) {
		# Run the C interface stress and panic tests once, in the plain pass.
		built!(Programs.keep!(), [ZigBuild.work!(target, Plain, Tests)?])?
	}
	if mode == RunAll {
		check_imports!(target, sanitizers.first() ?? Plain, inputs)?
		check_concurrency!(target, diagnostics, sanitizers.first() ?? Plain, inputs)?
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

## Every interface is on disk by now, as in any build after the first. Check
## that a module still finds only the modules it sees, with the options of the
## tests and, for the app's modules, with those of a release.
check_imports! : Build.HostTarget, Build.Sanitizer, Inputs => Try({}, Str)
check_imports! = |target, sanitizer, inputs| {
	{ dir, .. } = Build.host_test_build(sanitizer)
	groups = HostModules.groups(HostModules.host.concat(HostModules.tests), [])
	# Nothing can import the last module, which has no interface.
	names = HostModules.clang.map(|item| item.name).concat(groups.map(|group| group.name).drop_last(1))
	Path.create_all!(Path.utf8("${dir}/imports")) ? |_| "Could not create ${dir}/imports."
	# Moving or adding a module map changes what a search path finds.
	headers = headers_of(inputs)
	var $checks = []
	for group in groups {
		path = "${dir}/imports/${group.name}.swift"
		write_changed!(path, HostModules.import_check(group, names))?
		tested = Build.host_test_import_args({ target, group, sanitizer }, path)
		released = Build.host_import_args(target, group, "${dir}/objects", path)
		compiles = if (HostModules.host.any(|item| item.name == group.name)) [("tests", tested), ("release", released)] else [("tests", tested)]
		for (name, args) in compiles {
			$checks = $checks.append(work({ ..inputs, files: [path].concat(headers) }, "imports/${group.name}/${name}", "", [Jobs.step("swiftc", args)]))
		}
	}
	built!(Programs.keep!(), $checks)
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

## Compile negative fixtures individually against the host's modules.
check_concurrency! : Build.HostTarget, Str, Build.Sanitizer, Inputs => Try({}, Str)
check_concurrency! = |target, dir, sanitizer, inputs| {
	fixtures = HostSources.collect!(dir, [])?
	if !each_named_once(fixtures, refused.map(|entry| "${dir}/${entry.fixture}")) {
		return Err("Name each Swift fixture under ${dir} once in scripts/host_tests.roc, with the error that it must give. There must be at least one.")
	}
	groups = HostModules.groups(HostModules.host, [])
	page = groups.find_first(|group| group.name == "RocHost") ? |_| "The host has no RocHost module."
	search = HostModules.search({ group: { ..page, sees: page.sees.append(page.name) }, dir: "${Build.host_test_build(sanitizer).dir}/objects", up: "" })
	flags = ["-target", target.swift, "-typecheck", "-package-name", HostModules.package_name].concat(search).concat(Build.swift_language_args(Bool.False))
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
		result = Cmd.new("swiftc").args(flags.append(fixture).map(OsStr.from_str)).run!() ? |err| "Could not typecheck ${fixture}: ${Str.inspect(err)}."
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
## `modules` are to be compiled first, and there are none when the runner is
## current or compiles everything itself.
TestBuild : { runner : Programs.Work, modules : List(Module) }

## `reads` are the interfaces of the modules it sees, which appear or change
## as those are compiled.
Module : { work : Programs.Work, reads : List(Str) }

test_build! : Build.HostTarget, List(Str), List(Str), Str, Build.Sanitizer, U64, Inputs => Try(TestBuild, Str)
test_build! = |target, host_sources, test_sources, generated, sanitizer, jobs, inputs| {
	{ dir, clang_flags, .. } = Build.host_test_build(sanitizer)
	output = "${dir}/runner"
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
	registered = { ..inputs, files: inputs.files.concat([registry, names]) }
	objects = "${dir}/objects"
	compiles = groups.map(|group| { group, args: Build.host_test_args({ target, group, sanitizer }) })
	keep_records!(objects, compiles, registered)?
	headers = headers_of(registered)
	modules = compiles.map(
		|{ group, args }| {
			# The number of jobs changes only the time, so it is not in the step's name.
			step = { ..Jobs.step("swiftc", args), command: Jobs.step("swiftc", ["-j${jobs.to_str()}"].concat(args)).command }
			made = if (group.name == "HostTests") "" else HostModules.interface_file(objects, group.name)
			{ work: work({ ..registered, files: group.sources.concat(headers) }, "${objects}/${group.name}", made, [step]), reads: HostModules.interfaces(objects, group) }
		},
	)
	stub = Jobs.step("xcrun", clang_args)
	link = Jobs.step("swiftc", Build.host_test_link_args(target, groups, sanitizer))
	directories = HostModules.directories(objects, groups)
	fresh = [Jobs.step("rm", ["-rf"].concat(directories)), Jobs.step("mkdir", ["-p"].concat(directories)), stub]
	clean = work({ ..registered, facts: registered.facts.append("compiled from clean") }, output, output, fresh.concat(modules.map(|item| item.work.steps).join()).append(link))
	if Programs.keep!() == Rerun {
		# These objects replace the ones that the modules' own results describe.
		for { work: { subject, .. }, .. } in modules {
			Reuse.forget!({ name: subject.name, text: "" })?
		}
		return Ok({ runner: clean, modules: [] })
	}
	# A runner that was compiled from clean serves here as well.
	linked = work({ ..registered, facts: registered.facts.concat(compiles.map(|{ args, .. }| args).join()) }, output, output, [stub, link])
	plans = Reuse.plans!([clean.subject, linked.subject])?
	Ok(
		match Reuse.current_all!(plans.map(|plan| (plan, output))) {
			[True, _] => { runner: clean, modules: [] }
			[_, True] => { runner: linked, modules: [] }
			_ => { runner: linked, modules }
		},
	)
}

## Compile the modules whose own sources changed or that import a module
## whose interface did. An edit inside a function leaves its module's
## interface as it was, so the modules after it are not compiled. Builds
## for different sanitizers run together.
compile_changed! : List(List(Module)) => Try({}, Str)
compile_changed! = |builds| {
	var $left = builds
	while !$left.is_empty() {
		var $ready = []
		var $later = []
		for modules in $left {
			var $works = []
			for { work: item, reads } in modules {
				var $found = []
				for path in reads {
					if Path.exists!(Path.utf8(path)) ?? Bool.False {
						$found = $found.append(path)
					}
				}
				$works = $works.append({ ..item, subject: { ..item.subject, files: item.subject.files.concat($found) } })
			}
			plans = Reuse.plans!($works.map(|{ subject, .. }| subject))?
			current = Reuse.current_all!(List.map2($works, plans, |item, plan| (plan, item.output)))
			var $skipped = 0.U64
			while current.get($skipped) == Ok(Bool.True) {
				$skipped = $skipped + 1
			}
			match $works.get($skipped) {
				Ok(item) => {
					$ready = $ready.append(item)
					$later = $later.append(modules.drop_first($skipped + 1))
				}
				Err(_) => {}
			}
		}
		if !$ready.is_empty() {
			built!(Reuse, $ready)?
		}
		$left = $later
	}
	Ok({})
}

## The driver follows changes to Swift sources and to the modules they
## import. Start a module's records again when anything else that it
## compiles with changes: the compiler, the options, the list of files, a
## header or the checkout's path.
keep_records! : Str, List({ group : HostModules.Group, args : List(Str) }), Inputs => Try({}, Str)
keep_records! = |objects, compiles, inputs| {
	headers = headers_of(inputs)
	plans = Reuse.plans!(compiles.map(|{ args, .. }| { name: "", roots: [], files: headers, facts: inputs.facts.concat(args) }))?
	for ({ group, .. }, plan) in List.map2(compiles, plans, |compile, plan| (compile, plan)) {
		key = "${objects}/${group.name}.txt"
		dir = "${objects}/${group.name}"
		for path in HostModules.directories(objects, [group]) {
			Path.create_all!(Path.utf8(path)) ? |_| "Could not create ${path}."
		}
		if (Path.read_utf8!(Path.utf8(key)) ?? "") != plan.text {
			Path.delete_all!(Path.utf8(dir)) ? |_| "Could not clear ${dir}."
			Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
			Path.write_utf8!(Path.utf8(HostModules.map_file(objects, group)), HostModules.output_map(objects, "", group)) ? |_| "Could not write the outputs of ${group.name}."
			Path.write_utf8!(Path.utf8(key), plan.text) ? |_| "Could not write ${key}."
		}
	}
	Ok({})
}

headers_of : Inputs -> List(Str)
headers_of = |inputs| inputs.files.keep_if(|path| path.ends_with(".h") or HostModules.is_module_map(path))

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
