import HostModules
import Meta

## The pure decisions of the build script: what it was asked to do, how the
## Swift host is compiled and fingerprinted, and an example's `.app` bundle.
Build := [].{

	## What `scripts/build.roc` was asked to do. `link_inputs` is a candidate
	## directory from `link_inputs.roc build`, or empty for the lock's
	## release.
	Command : [All, Platform, NativePlatform, Examples(List(Str)), Glue, GlueCheck, Engine, EngineCheck, Host, HostFingerprint, HostReproduce]

	Options : { command : Command, link_inputs : Str }

	usage : Str
	usage = "usage: build [--link-inputs DIR] [--platform [--native] | NAME... | glue [--check] | engine [--check] | host [--fingerprint | --reproduce]]"

	options : List(Str) -> Try(Options, [Usage])
	options = |raw| {
		args = raw.drop_if(|arg| arg == "--")
		(link_inputs, rest) = Build.take_link_inputs(args, [])?
		command = match rest {
			[] => All
			["--platform"] => Platform
			["--platform", "--native"] => NativePlatform
			["glue"] => Glue
			["glue", "--check"] => GlueCheck
			["engine"] => Engine
			["engine", "--check"] => EngineCheck
			["host"] => Host
			["host", "--fingerprint"] => HostFingerprint
			["host", "--reproduce"] => HostReproduce
			names if names.all(|name| !name.starts_with("-") and name != "glue" and name != "engine" and name != "host") => Examples(names)
			_ => return Err(Usage)
		}
		Ok({ command, link_inputs })
	}

	take_link_inputs : List(Str), List(Str) -> Try((Str, List(Str)), [Usage])
	take_link_inputs = |args, kept|
		match args {
			["--link-inputs", dir, .. as rest] => Build.take_link_inputs(rest, kept).map_ok(|(_, others)| (dir, others))
			["--link-inputs"] => Err(Usage)
			[arg, .. as rest] => Build.take_link_inputs(rest, kept.append(arg))
			[] => Ok(("", kept))
		}

	## A Roc target the platform declares, the TAPI target of its linker
	## stubs, the Swift target its host is compiled for, and the other Roc
	## targets that link the same host (`also`).
	HostTarget : { roc : Str, tapi : Str, swift : Str, also : List(Str) }

	## The oldest macOS the host is compiled for, on every architecture: the
	## deployment target of `swift`, given explicitly so that the host does
	## not depend on the macOS of the machine that builds it. It is the
	## oldest macOS an app runs on (`LSMinimumSystemVersion`).
	deployment_target : Str
	deployment_target = "15.0"

	## The platform's targets: Apple silicon and Intel Macs. Each has its
	## own `libhost.a`, cross-compiled from either architecture, and both
	## link against the one `targets/macos-sysroot`. Roc's `x64mac` code
	## needs an x86-64-v3 CPU, which every Intel Mac that runs macOS 15 has;
	## `x64v1mac` is Roc's baseline, which `roc` picks for a machine whose
	## CPU does not report v3 (Rosetta, and some virtual machines). The Swift
	## host uses no v3 instruction, so `x64v1mac` links a copy of the same
	## `libhost.a`.
	host_targets : List(HostTarget)
	host_targets = [
		{ roc: "arm64mac", tapi: "arm64-macos", swift: "arm64-apple-macos${Build.deployment_target}", also: [] },
		{ roc: "x64mac", tapi: "x86_64-macos", swift: "x86_64-apple-macos${Build.deployment_target}", also: ["x64v1mac"] },
	]

	## The target a Mac runs itself, by `uname -m`.
	native_targets : Str -> List(HostTarget)
	native_targets = |machine| Build.host_targets.keep_if(|target| target.swift.starts_with("${machine}-"))

	## Every Roc target's `libhost.a` under `platform/`, the copies too.
	host_libraries : List(Str)
	host_libraries = Build.host_targets.map(|t| [t.roc].concat(t.also)).join().map(|roc| "targets/${roc}/libhost.a")

	## Where a target's host objects are compiled, relative to the checkout,
	## two levels below it. The swiftc and libtool commands run there, and
	## name everything by a relative path: Swift hashes an object's output
	## path into its `__swift_modhash`, so fixed relative paths are what
	## makes the same commit build the same `libhost.a` on any checkout path.
	objects_dir : HostTarget -> Str
	objects_dir = |target| "build/host-${target.roc}"

	## Where a development build keeps its objects between builds.
	development_dir : HostTarget -> Str
	development_dir = |target| "build/host-dev-${target.roc}"

	## What a development build adds for each module: a test can import its
	## internal declarations.
	development_flags : List(Str)
	development_flags = ["-enable-testing"]

	## What a development build records in place of a fingerprint. The gate,
	## the bundle and a release accept only a host compiled from clean.
	development_fingerprint : Str -> Str
	development_fingerprint = |fingerprint| "development ${fingerprint}"

	is_development : Str -> Bool
	is_development = |recorded| recorded.starts_with("development ")

	## Whether a library with the record `found` can be used as it is. A
	## development build also accepts one that was compiled from clean, and no
	## build accepts a library without a record.
	accepts_host : { found : Str, fingerprint : Str, development : Bool } -> Bool
	accepts_host = |{ found, fingerprint, development }| found == fingerprint or (development and found == Build.development_fingerprint(fingerprint))

	## A target's host archive and its recorded fingerprint, under `platform/`.
	host_library : HostTarget -> Str
	host_library = |target| "targets/${target.roc}/libhost.a"

	host_fingerprint_file : HostTarget -> Str
	host_fingerprint_file = |target| "targets/${target.roc}/libhost.fingerprint"

	## Group Swift source filenames that match ignoring ASCII case, retaining
	## the first source's spelling of each shared name.
	shared_names : List(Str) -> List({ name : Str, paths : List(Str) })
	shared_names = |sources| {
		var $groups = Dict.with_capacity(sources.len())
		for path in sources {
			name = path.split_last("/").map_ok(|part| part.after) ?? path
			key = name.with_ascii_lowercased()
			{ name: first, paths } = $groups.get(key) ?? { name, paths: [] }
			# Release the dictionary's reference before appending to the group.
			$groups = $groups.remove(key)
			$groups = $groups.insert(key, { name: first, paths: paths.append(path) })
		}
		$groups.to_list().map(|(_, group)| group).keep_if(|group| group.paths.len() > 1)
	}

	## The host runner accepts a single selection. A trace directory is
	## supplied by the model stage, which runs the registered replay cases.
	## With `--built` it replays them in the runner as it is, which the caller
	## has just built. `--bench` runs the long searches of the worker runtime
	## and no Swift test.
	Mode : [RunAll, Bench, Filter(Str), ListOnly, TraceDir(Str), BuiltTraceDir(Str)]

	parse_mode : List(Str) -> Try(Mode, [UnknownFlag(Str), MissingFilter, MissingTraceDir, UnexpectedArg(Str)])
	parse_mode = |args|
		match args {
			[] => Ok(RunAll)
			["--bench"] => Ok(Bench)
			["--list"] => Ok(ListOnly)
			["--filter", value] if !value.is_empty() and !value.starts_with("--") => Ok(Filter(value))
			["--traces", path] if !path.is_empty() and !path.starts_with("--") => Ok(TraceDir(path))
			["--traces", path, "--built"] if !path.is_empty() and !path.starts_with("--") => Ok(BuiltTraceDir(path))
			[flag, extra, ..] if flag == "--list" or flag == "--bench" => Err(UnexpectedArg(extra))
			[flag, _, extra, ..] if flag == "--filter" or flag == "--traces" => Err(UnexpectedArg(extra))
			["--filter", ..] => Err(MissingFilter)
			["--traces", ..] => Err(MissingTraceDir)
			[flag, ..] if flag.starts_with("-") => Err(UnknownFlag(flag))
			[arg, ..] => Err(UnexpectedArg(arg))
		}

	## Sanitize only the unit-test executable and its C engine stub.
	Sanitizer : [Plain, Thread, Address]

	SanitizerOption : [Default, Selected(Sanitizer)]

	## Extract a single sanitizer selection before parsing the runner's arguments.
	take_sanitizer : List(Str), SanitizerOption, List(Str) -> Try((SanitizerOption, List(Str)), [MissingSanitizer, UnknownSanitizer(Str), DuplicateSanitizer])
	take_sanitizer = |args, chosen, kept| match args {
		["--sanitize", name, .. as rest] if !name.starts_with("--") => {
			if chosen != Default {
				return Err(DuplicateSanitizer)
			}
			sanitizer = match name {
				"none" => Plain
				"thread" => Thread
				"address" => Address
				_ => return Err(UnknownSanitizer(name))
			}
			Build.take_sanitizer(rest, Selected(sanitizer), kept)
		}
		["--sanitize", ..] => Err(MissingSanitizer)
		[arg, .. as rest] => Build.take_sanitizer(rest, chosen, kept.append(arg))
		[] => Ok((chosen, kept))
	}

	## The full suite runs with all three builds by default. Focused runs
	## and model replay use the plain build unless explicitly selected.
	host_test_sanitizers : Mode, SanitizerOption -> List(Sanitizer)
	host_test_sanitizers = |mode, chosen| match (mode, chosen) {
		(_, Selected(sanitizer)) => [sanitizer]
		(RunAll, Default) => [Plain, Thread, Address]
		(_, Default) => [Plain]
	}

	## The per-build directory, compiler flags for both languages and
	## runtime setting that makes any sanitizer report fail the run.
	host_test_build : Sanitizer -> { dir : Str, swift_flags : List(Str), clang_flags : List(Str), runtime : List((Str, Str)) }
	host_test_build = |sanitizer| match sanitizer {
		Plain => { dir: "build/host-tests/plain", swift_flags: [], clang_flags: [], runtime: [] }
		Thread => { dir: "build/host-tests/tsan", swift_flags: ["-sanitize=thread", "-D", "HOST_TEST_SANITIZED"], clang_flags: ["-fsanitize=thread"], runtime: [("TSAN_OPTIONS", "halt_on_error=1")] }
		Address => { dir: "build/host-tests/asan", swift_flags: ["-sanitize=address", "-D", "HOST_TEST_SANITIZED", "-D", "HOST_TEST_ASAN"], clang_flags: ["-fsanitize=address"], runtime: [("ASAN_OPTIONS", "abort_on_error=1")] }
	}

	## Swift 6 is required even when trying an unpinned compiler.
	swift_language_args : Bool -> List(Str)
	swift_language_args = |allow_warnings|
		if (allow_warnings) ["-swift-version", "6"] else ["-swift-version", "6", "-warnings-as-errors"]

	## Compile the test modules and the host beneath them from the repository
	## root. The host's internal declarations are open to `@testable import`.
	host_test_args : { target : HostTarget, group : HostModules.Group, sanitizer : Sanitizer } -> List(Str)
	host_test_args = |{ target, group, sanitizer }| {
		# The driver compiles files in batches and, with its records of the last
		# compile, only what a change reaches.
		Build.host_test_options({ target, group, sanitizer })
			.concat(["-incremental", "-enable-batch-mode"])
			.concat(Build.type_check_limit)
			.concat(HostModules.outputs("${Build.host_test_build(sanitizer).dir}/objects", group))
			.concat(group.sources)
	}

	## The compiler refuses a function that it works on for longer than this
	## many milliseconds of processor time.
	type_check_limit : List(Str)
	type_check_limit = ["-Xfrontend", "-warn-long-function-bodies=2000"]

	## Check one source with every option that the module's own sources get.
	host_test_import_args : { target : HostTarget, group : HostModules.Group, sanitizer : Sanitizer }, Str -> List(Str)
	host_test_import_args = |compile, path| Build.host_test_options(compile).concat(["-typecheck", path])

	host_test_options : { target : HostTarget, group : HostModules.Group, sanitizer : Sanitizer } -> List(Str)
	host_test_options = |{ target, group, sanitizer }| {
		# Keep -Onone for the sanitizer reports and the debugger. The objects
		# stay beside the runner, so its debug map needs no dSYM.
		["-target", target.swift, "-Onone", "-g", "-enable-testing", "-D", "HOST_TEST"]
			.concat(HostModules.options({ group, dir: "${Build.host_test_build(sanitizer).dir}/objects", up: "" }))
			.concat(Build.host_test_flags(sanitizer))
	}

	host_test_link_args : HostTarget, List(HostModules.Group), Sanitizer -> List(Str)
	host_test_link_args = |target, groups, sanitizer| {
		build = Build.host_test_build(sanitizer)
		# The stub has code where a dev build keeps Roc's, and ld makes only
		# `__TEXT` executable. 11.0 is the SDK version that Roc's linker writes, so
		# that the tool's stamp changes this program as it does an app.
		linker = ["-platform_version", "macos", Build.deployment_target, "11.0", "-segprot", "__ROC_TEXT", "rx", "rx"].map(|flag| ["-Xlinker", flag]).join()
		["-target", target.swift, "-g"].concat(linker).concat(["-o", "${build.dir}/runner", "${build.dir}/engine_stub.o", Build.zig_library(Build.zig_dir(target, sanitizer))]).concat(build.swift_flags).concat(HostModules.objects("${build.dir}/objects", groups))
	}

	## Inline C imported through either Clang module needs its own instrumentation.
	host_test_flags : Sanitizer -> List(Str)
	host_test_flags = |sanitizer| {
		build = Build.host_test_build(sanitizer)
		bridge_flags = build.clang_flags.map(|flag| ["-Xcc", flag]).join()
		flags = if (sanitizer == Plain) [] else build.swift_flags.concat(bridge_flags).concat(["-D", "HOST_TEST_SANITIZED"])
		Build.swift_language_args(Bool.False).concat(flags)
	}

	## The generated list reads every suite's cases. Without their type the
	## compiler infers it there from each test's body, so a change to what a
	## test uses compiles the list again.
	suite_check : Str, Str -> Try({}, Str)
	suite_check = |name, source|
		if source.contains("static let cases: [Case]") {
			Ok({})
		} else {
			Err("Declare `static let cases: [Case]` in host/tests/${name}.swift, so that the generated list of suites does not depend on what its tests use.")
		}

	## Generate one suite list, independent of directory enumeration order.
	## Append in statements so Swift need not infer a chain of array additions.
	cases_swift : List(Str) -> Try(Str, [DuplicateSuiteName(Str)])
	cases_swift = |names| {
		var $previous = ""
		var $lines = ["// Generated by scripts/host_tests.roc.", "@testable import HostCoreTests", "@testable import HostObserveTests", "@testable import HostTestSupport", "", "@MainActor enum GeneratedCases {", "    static let all: [Case] = {", "        var cases: [Case] = []"]
		for name in names.sort_with(Build.compare) {
			if name == $previous {
				return Err(DuplicateSuiteName(name))
			}
			$previous = name
			$lines = $lines.append("        cases.append(contentsOf: ${name}.cases)")
		}
		Ok(Str.join_with($lines.concat(["        return cases", "    }()", "}", ""]), "\n"))
	}

	## The swiftc arguments for one of the host's modules for a target, run
	## from the target's objects directory two levels below the checkout.
	## A development build keeps the driver's records and compiles only what
	## changed, with `development_flags` added. The import audit holds for both.
	## Framework autolinking and FORCE_LOAD symbols are off: the frameworks
	## the host links are exactly those the catalog generates stubs for.
	## Objective-C selector stubs are off too: from Swift 6.3, Swift's
	## Objective-C calls go through Clang's code generation, which on arm64
	## calls `_objc_msgSend$<selector>` stubs for the linker to synthesize
	## (llvm/llvm-project#186293) when the linker version allows it. Off,
	## every call is to `_objc_msgSend`, which the catalog owns, as Swift
	## 6.2 always emits it. Clang's `-fno-objc-msgsend-selector-stubs` is the
	## spelling both Xcode 26.3's and later Clangs take; Swift's own
	## `-disable-objc-msgsend-selector-stubs` is new in Swift 6.3.
	swiftc_args : HostTarget, HostModules.Group, Bool -> List(Str)
	swiftc_args = |target, group, allow_warnings|
		Build.swiftc_options({ target, group, allow_warnings, dir: ".", up: "../../" })
			.concat(HostModules.outputs(".", group))
			.concat(group.sources.map(|source| "../../${source}"))

	## Check one source with every option that the app's own sources get,
	## against the interfaces under `dir`.
	host_import_args : HostTarget, HostModules.Group, Str, Str -> List(Str)
	host_import_args = |target, group, dir, path| Build.swiftc_options({ target, group, allow_warnings: Bool.False, dir, up: "" }).concat(["-typecheck", path])

	swiftc_options : { target : HostTarget, group : HostModules.Group, allow_warnings : Bool, dir : Str, up : Str } -> List(Str)
	swiftc_options = |{ target, group, allow_warnings, dir, up }|
		[
			"-target",
			target.swift,
			"-O",
			"-Xfrontend",
			"-disable-force-load-symbols",
			"-Xfrontend",
			"-disable-autolink-frameworks",
			"-Xcc",
			"-fno-objc-msgsend-selector-stubs",
		]
			.concat(HostModules.options({ group, dir, up }))
			.concat(Build.swift_language_args(allow_warnings))

	## The Xcode that builds the host: its application under /Applications,
	## its version and build (`xcodebuild -version`), and its Swift
	## (`swiftc --version`). The pin is the defaults of the action CI and
	## releases select Xcode with, `toolchain_pin_path`, so it is written
	## once; `libtool` and `nm` come from the same Xcode.
	Toolchain : { application : Str, version : Str, build : Str, swift : Str }

	## A toolchain without its application: what this Mac reports.
	Found : { version : Str, build : Str, swift : Str }

	pinned : Toolchain -> Found
	pinned = |pin| { version: pin.version, build: pin.build, swift: pin.swift }

	toolchain_pin_path : Str
	toolchain_pin_path = ".github/actions/setup-xcode/action.yml"

	## Where someone who wants to run the examples, not change the platform,
	## is sent: a release's examples archive, which needs no Xcode.
	examples_archive_url : Str
	examples_archive_url = "https://lukewilliamboswell.github.io/roc-native-macos/get-started.html#try-an-example"

	## The pinned toolchain: the `default:` of the action's `xcode`,
	## `version`, `build` and `swift` inputs.
	toolchain_pin : Str -> Try(Toolchain, [NoPin(Str)])
	toolchain_pin = |action| {
		defaults = Build.input_defaults(action)
		application = Build.input_default(defaults, "xcode")?
		version = Build.input_default(defaults, "version")?
		build = Build.input_default(defaults, "build")?
		swift = Build.input_default(defaults, "swift")?
		Ok({ application, version, build, swift })
	}

	input_defaults : Str -> List((Str, Str))
	input_defaults = |action| {
		var $input = ""
		var $defaults = []
		for line in action.split_on("\n") {
			trimmed = line.trim()
			if line.starts_with("  ") and !line.starts_with("   ") and trimmed.ends_with(":") {
				$input = trimmed.drop_suffix(":")
			} else if trimmed.starts_with("default:") and !$input.is_empty() {
				$defaults = $defaults.append(($input, trimmed.drop_prefix("default:").trim().drop_prefix("\"").drop_suffix("\"")))
			}
		}
		$defaults
	}

	zig_pin_path : Str
	zig_pin_path = ".github/actions/setup-zig/action.yml"

	## Read the same pin that the CI and release jobs install.
	zig_pin : Str -> Try(Str, [NoPin(Str)])
	zig_pin = |action| Build.input_default(Build.input_defaults(action), "version")

	zig_check : Str, Str, Str -> Try([Pinned, Differs(Str)], Str)
	zig_check = |expected, actual, override| {
		found = actual.trim()
		if found == expected {
			Ok(Pinned)
		} else if found.is_empty() {
			Err("Install Zig ${expected} from https://ziglang.org/download/ and put it on PATH before building the host.")
		} else if override == "any" {
			Ok(Differs(found))
		} else {
			Err("This host needs Zig ${expected} pinned in ${Build.zig_pin_path} but zig version reports ${found}, so install the pinned compiler from https://ziglang.org/download/ or use ROC_HOST_TOOLCHAIN=any for a local experiment.")
		}
	}

	## Keep the compiler which built the archive visible in any audit failure.
	zig_audit_note : Str, Str -> Str
	zig_audit_note = |expected, actual|
		if actual == expected {
			""
		} else {
			"\nROC_HOST_TOOLCHAIN=any used Zig ${actual}, which may import other symbols, so check with Zig ${expected} pinned in ${Build.zig_pin_path}."
		}

	## Where a target's worker runtime is installed. Address Sanitizer does
	## not instrument Zig, so its tests link the plain runtime.
	zig_dir : HostTarget, Sanitizer -> Str
	zig_dir = |target, sanitizer| "build/zig/${target.roc}-${if (sanitizer == Thread) "tsan" else "plain"}"

	zig_library : Str -> Str
	zig_library = |dir| "${dir}/lib/libzl.a"

	## Zig 0.17.1 calls its safe release mode `safe`. Every target uses the
	## checkout's one local cache, except when the host is built twice.
	zig_args : HostTarget, { prefix : Str, caches : Str }, Sanitizer -> List(Str)
	zig_args = |target, { prefix, caches }, sanitizer| {
		arch = if target.tapi == "arm64-macos" {
			"aarch64"
		} else {
			"x86_64"
		}
		args = [
			"build",
			"-Doptimize=safe",
			"-Dtarget=${arch}-macos.${Build.deployment_target}",
			"--prefix",
			prefix,
			"--cache-dir",
			"${caches}/zig-cache",
			"--pkg-dir",
			"${caches}/zig-packages",
		]
		if sanitizer == Thread {
			args.append("-Dsanitize-thread=true")
		} else {
			args
		}
	}

	## A worker's signal is lost unless the raise and the clear both acquire and
	## release, the raise before it touches zio's event and the clear after
	## (docs/architecture-services.adoc, "Jobs that wait"). Read that from the
	## disassembly of `zl_signal_raise` and `zl_signal_clear`.
	signal_order : HostTarget, { raise : Str, clear : Str } -> Try({}, Str)
	signal_order = |target, { raise, clear }| {
		exchange = if (target.tapi == "arm64-macos") "swpalb" else "xchgb"
		if Build.memory_accesses(raise).first() != Ok(exchange) {
			Err("${target.roc}: zl_signal_raise does not begin with ${exchange}, so a worker could miss a wake-up.")
		} else if Build.memory_accesses(clear).last() != Ok(exchange) {
			Err("${target.roc}: zl_signal_clear does not end with ${exchange}, so a worker could miss the wake-up that it clears.")
		} else {
			Ok({})
		}
	}

	## The instructions that call, or that read or write memory other than the
	## stack, by name and in order.
	memory_accesses : Str -> List(Str)
	memory_accesses = |disassembly| disassembly.split_on("\n").join_map(
		|line| match line.split_on("\t") {
			[_, name, operands, ..] => {
				# A call in the last place is a jump.
				calls = ["bl", "blr", "b", "br", "callq", "jmp", "jmpq"].contains(name.trim())
				memory = operands.contains("[") or operands.contains("(%")
				stack = operands.contains("[sp") or operands.contains("(%rsp") or operands.contains("(%rbp")
				if (calls or (memory and !stack and !name.starts_with("nop"))) [name.trim()] else []
			}
			_ => []
		},
	)

	## Name the host's own code section `__TEXT,__host` in each member of its
	## archive. An optimized app then has nothing but Roc's code in
	## `__TEXT,__text`, and a stop can tell the two apart
	## (docs/architecture-services.adoc, "Stopping a job"). Each object has one
	## such section: Swift gives even an object without code an empty one.
	host_section : List(U8) -> Try({ bytes : List(U8), objects : U64 }, Str)
	host_section = |archive| {
		if archive.take_first(8) != "!<arch>\n".to_utf8() {
			return Err("The host library is not an archive.")
		}
		var $bytes = archive
		var $objects = 0
		var $at = 8
		while $at + 60 <= $bytes.len() {
			header = $bytes.sublist({ start: $at, len: 60 })
			size = Build.archive_number(header, 48, 10) ? |_| "Could not read the size of a member of the host library."
			# A long name is the first part of the member's data.
			name = if header.take_first(3) == "#1/".to_utf8() {
				Build.archive_number(header, 3, 13) ? |_| "Could not read the name of a member of the host library."
			} else {
				0
			}
			start = $at + 60 + name
			if Build.word($bytes, start) == 0xfeedfacf {
				var $renamed = 0
				var $command = start + 32
				var $left = Build.word($bytes, start + 16)
				while $left > 0 {
					if Build.word($bytes, $command) == 0x19 {
						var $section = $command + 72
						var $sections = Build.word($bytes, $command + 64)
						while $sections > 0 {
							if $bytes.sublist({ start: $section, len: 32 }) == Build.section_name("__text", "__TEXT") {
								$bytes = Build.section_name("__host", "__TEXT").fold_with_index($bytes, |bytes, byte, i| bytes.set($section + i, byte) ?? bytes)
								$renamed = $renamed + 1
							}
							$section = $section + 80
							$sections = $sections - 1
						}
					}
					$command = $command + Build.word($bytes, $command + 4)
					$left = $left - 1
				}
				if $renamed != 1 {
					member = Str.from_utf8_lossy(archive.sublist({ start: $at + 60, len: name }).keep_if(|byte| byte != 0))
					return Err("${member} in the host library has ${$renamed.to_str()} code sections instead of one, so a stop could take host code for Roc's.")
				}
				$objects = $objects + 1
			}
			# Members start at even offsets.
			$at = $at + 60 + size + size % 2
		}
		Ok({ bytes: $bytes, objects: $objects })
	}

	section_name : Str, Str -> List(U8)
	section_name = |section, segment| {
		padded = |name| name.to_utf8().concat(List.repeat(0, 16)).take_first(16)
		padded(section).concat(padded(segment))
	}

	## A number of at most 32 bits, least significant byte first.
	word : List(U8), U64 -> U64
	word = |bytes, at| bytes.sublist({ start: at, len: 4 }).fold_rev(0, |byte, sum| sum * 256 + byte.to_u64())

	archive_number : List(U8), U64, U64 -> Try(U64, _)
	archive_number = |header, start, len| U64.from_str(Str.from_utf8_lossy(header.sublist({ start, len })).trim())

	## Swift must never park a Roc frame. These C entry points, and every
	## `roc_wait_` function, can resume on another thread.
	parking : List(Str)
	parking = ["_zl_yield", "_zl_sleep", "_zl_event_wait"]

	## The objects with Swift frames that call Roc on a worker's coroutine.
	## Such a call can return on another thread.

	beneath_roc : List(Str)
	beneath_roc = ["WorkerThread.o", "RocGlueWorkers.o"]

	worker_entries : List(Str)
	worker_entries = ["_roc_engine_ask", "_roc_engine_forget", "_roc_engine_prepare", "_roc_engine_work"]

	thread_affine : List(Str)
	thread_affine = ["__objc_autoreleasePoolPush", "_objc_autoreleasePoolPush", "_os_unfair_lock_lock", "_pthread_getspecific", "_pthread_self", "_OBJC_CLASS_$_NSThread"]

	## The members of the Zig library: the worker runtime, and two that every app
	## links, for the report of a signal and for the functions that wait.
	zig_members : List(Str)
	zig_members = ["zl_zcu.o", "crash.o", "waits.o"]

	archive_members : List(Str), U64, Str -> Try({}, Str)
	archive_members = |objects, expected, dir| {
		if objects.len() != expected {
			return Err("Swift produced ${objects.len().to_str()} objects for ${expected.to_str()} host sources in ${dir}, but the host build requires one object per source.")
		}
		for object in objects {
			if Build.zig_members.contains(object.with_ascii_lowercased()) {
				return Err("Rename the Swift source that produces ${object} because the Zig library has a member of that name.")
			}
		}
		Ok({})
	}

	## `nm -A -u -j` gives one object and one undefined symbol per line.
	park_check : List(Str), List(Str) -> Try({}, Str)
	park_check = |lines, beneath| {
		for line in lines {
			if !line.is_empty() {
				parts = line.split_on(": ")
				symbol = parts.last() ?? ""
				if parts.len() < 2 or symbol.is_empty() {
					return Err("Could not read the Swift object and symbol from ${Str.inspect(line)}.")
				}
				path = line.drop_suffix(": ${symbol}")
				object = path.split_on("/").last() ?? path
				# Swift lowers OSSignposter to the emitter named in the open-source
				# os API notes. Check new private C references even if the catalog
				# already owns a symbol for a different translation unit.
				if object == "Signposts.o" and symbol.starts_with("__os_") and symbol != "__os_signpost_emit_with_name_impl" {
					return Err("Review the undocumented signpost import ${symbol} in ${object}.")
				}
				if object == "Runtime.o" or object == "RocGlueCore.o" {
					if symbol.starts_with("_zl_") or symbol.starts_with("_roc_task_") or symbol.starts_with("_roc_wait_") or symbol.starts_with("_roc_stream_") or symbol.contains("WorkerContext") or symbol.contains("RocHosted") {
						return Err("${object} imports ${symbol}, but page runtime and glue must link without worker services.")
					}
				}
				# A hosted function that called Roc would put a host frame, with what
				# it holds, below Roc code that can give way.
				if Build.worker_entries.contains(symbol) and object != "RocGlueWorkers.o" {
					return Err("${object} imports ${symbol}, but only the guarded glue may enter Roc in a worker.")
				}
				# Swift writes a repeated word once, as in `Roc.workForA7Guarded`.
				if symbol.contains("3RocO") and ["askFor", "forgetFor", "prepareFor", "workFor"].any(|entry| symbol.contains(entry)) and !Build.beneath_roc.contains(object) {
					return Err("${object} imports ${symbol}, but only the worker's loop may enter Roc in a worker.")
				}
				if Build.parking.contains(symbol) or symbol.starts_with("_roc_wait_") or symbol.starts_with("_roc_stream_") {
					return Err("${object} imports ${symbol}, but only a C or Zig frame may park a coroutine.")
				}
				if beneath.contains(object) and Build.thread_affine.contains(symbol) {
					return Err("${object} imports ${symbol}, but a Swift frame below Roc cannot rely on the current thread.")
				}
			}
		}
		Ok({})
	}

	## Check Swift import declarations without mistaking literal data for code.
	core_import_check : Str, Str -> Try({}, Str)
	core_import_check = |path, source| {
		bytes = source.to_utf8()
		var $at = if (bytes.take_first(3) == [0xef, 0xbb, 0xbf]) 3 else 0
		var $previous = ""
		while $at < bytes.len() {
			(token, next) = Build.swift_token(bytes, $at, $previous)
			$at = next
			# Swift also accepts the keyword as a member name or an argument label.
			# Look at the label's colon so unbalanced inactive branches cannot hide imports.
			if token == "import" and $previous != "." {
				(first, after) = Build.swift_token(bytes, $at, token)
				(second, end) = Build.swift_token(bytes, after, first)
				if first != ":" and second != ":" {
					scoped = ["typealias", "struct", "class", "enum", "protocol", "let", "var", "func"].contains(first)
					(imported, past_import) = if scoped {
						(second, end)
					} else {
						(first, after)
					}
					$at = past_import
					name = imported.drop_prefix("`").drop_suffix("`")
					if name != "Foundation" and name != "Synchronization" and name != "RocABI" {
						return Err("${path} imports ${Str.inspect(name)}, but the host core allows only Foundation, Synchronization and RocABI.")
					}
					$previous = imported
				} else {
					$previous = token
				}
			} else {
				$previous = token
			}
		}
		Ok({})
	}

	## A host task starts at a known hop or in the driver.
	host_task_check : Str, Str -> Try({}, Str)
	host_task_check = |path, source| {
		allowed_files = [
			"host/core/MainActorHop.swift",
			"host/core/Pending.swift",
			"host/effects/HttpService.swift",
			"host/driver/Spec.swift",
			"host/driver/Script.swift",
		]
		if path.starts_with("host/tests/") or allowed_files.contains(path) {
			return Ok({})
		}
		host_file = path == "host/app/Host.swift"
		request_file = path == "host/core/Requests.swift"
		bytes = source.to_utf8()
		var $at = if (bytes.take_first(3) == [0xef, 0xbb, 0xbf]) 3 else 0
		var $previous = ""
		var $depth = 0
		var $in_owner = Bool.False
		var $allowed_depth = 0
		var $opening_allowed = Bool.False
		while $at < bytes.len() {
			(token, next) = Build.swift_token(bytes, $at, $previous)
			$at = next
			# Only methods directly on a top-level owner or its extensions
			# can start these tasks.
			if (host_file or request_file) and $depth == 0 and (token == "class" or token == "extension") {
				(owner, after) = Build.swift_token(bytes, $at, token)
				(following, _) = Build.swift_token(bytes, after, owner)
				$in_owner = ((host_file and owner == "Host") or (request_file and owner == "Requests")) and ["{", ":", "where", "<"].contains(following)
			}
			if $in_owner and $depth == 1 and token == "func" {
				(name, _) = Build.swift_token(bytes, $at, token)
				$opening_allowed = (host_file and name == "post") or (request_file and name == "start")
			}
			if token == "{" {
				if $previous == "Task" and $allowed_depth == 0 {
					return Err("${path} starts a task outside the host's task entry points.")
				}
				$depth = $depth + 1
				if $opening_allowed {
					$allowed_depth = $depth
					$opening_allowed = Bool.False
				}
			} else if token == "}" {
				if $depth == $allowed_depth {
					$allowed_depth = 0
				}
				if $depth > 0 {
					$depth = $depth - 1
				}
				if $depth == 0 {
					$in_owner = Bool.False
					$opening_allowed = Bool.False
				}
			}
			$previous = token
		}
		Ok({})
	}

	swift_token : List(U8), U64, Str -> (Str, U64)
	swift_token = |bytes, start, previous| {
		var $at = start
		var $new_line = Bool.False
		while $at < bytes.len() {
			b = bytes.get($at) ?? 0
			end = Build.swift_comment_end(bytes, $at)
			if end > $at {
				comment = bytes.sublist({ start: $at, len: end - $at })
				$new_line = $new_line or comment.any(Build.swift_newline)
				$at = end
			} else if Build.swift_nbsp(bytes, $at) {
				$at = $at + 2
			} else if Build.swift_space(b) {
				$new_line = $new_line or Build.swift_newline(b)
				$at = $at + 1
			} else {
				literal_end = Build.swift_literal_end(bytes, $at, previous, $new_line)
				if literal_end > $at {
					# Keep a token boundary between code on either side of a literal.
					return ("\"", literal_end)
				}
				begin = $at
				$at = $at + 1
				if b == '`' {
					while $at < bytes.len() and bytes.get($at) != Ok('`') and !Build.swift_newline(bytes.get($at) ?? 0) {
						$at = $at + 1
					}
					if bytes.get($at) == Ok('`') {
						$at = $at + 1
					}
				} else {
					operator_width = Build.swift_operator_width(bytes, begin, Bool.False)
					if operator_width > 0 {
						$at = begin + operator_width
						var $width = Build.swift_operator_width(bytes, $at, Bool.True)
						while $width > 0 and (b == '.' or bytes.get($at) != Ok('.')) and Build.swift_comment_end(bytes, $at) == $at {
							$at = $at + $width
							$width = Build.swift_operator_width(bytes, $at, Bool.True)
						}
					} else if Build.swift_word_byte(b) {
						while Build.swift_word_byte(bytes.get($at) ?? 0) and !Build.swift_nbsp(bytes, $at) and Build.swift_operator_width(bytes, $at, Bool.False) == 0 {
							$at = $at + 1
						}
					}
				}
				return (Str.from_utf8_lossy(bytes.sublist({ start: begin, len: $at - begin })), $at)
			}
		}
		("", $at)
	}

	swift_newline : U8 -> Bool
	swift_newline = |b| b == '\n' or b == '\r'

	swift_space : U8 -> Bool
	swift_space = |b| Build.swift_newline(b) or b == ' ' or b == '\t' or b == 0 or b == 11 or b == 12

	# Swift diagnoses NBSP but lexes it as whitespace.
	swift_nbsp : List(U8), U64 -> Bool
	swift_nbsp = |bytes, at| bytes.get(at) == Ok(0xc2) and bytes.get(at + 1) == Ok(0xa0)

	## Swift's operator-head and operator-character Unicode ranges.
	## https://docs.swift.org/swift-book/documentation/the-swift-programming-language/lexicalstructure/#Operators
	swift_operator_width : List(U8), U64, Bool -> U64
	swift_operator_width = |bytes, at, continued| {
		b = bytes.get(at) ?? 0
		if b < 128 {
			return if ['/', '=', '-', '+', '!', '*', '%', '<', '>', '&', '|', '^', '~', '?', '.'].contains(b) {
				1
			} else {
				0
			}
		}
		if b < 0xc2 {
			return 0
		}
		first = b.to_u32()
		next = |offset| (bytes.get(at + offset) ?? 0).to_u32() % 64
		(code, width) = if b < 0xe0 {
			((first % 32) * 64 + next(1), 2)
		} else if b < 0xf0 {
			((first % 16) * 4096 + next(1) * 64 + next(2), 3)
		} else {
			((first % 8) * 262144 + next(1) * 4096 + next(2) * 64 + next(3), 4)
		}
		ranges = [(0x00a1, 0x00a7), (0x00ab, 0x00ac), (0x00b0, 0x00b1), (0x2016, 0x2017), (0x2020, 0x2027), (0x2030, 0x203e), (0x2041, 0x2053), (0x2055, 0x205e), (0x2190, 0x23ff), (0x2500, 0x2775), (0x2794, 0x2bff), (0x2e00, 0x2e7f), (0x3001, 0x3003), (0x3008, 0x3020)]
		heads = [0x00a9, 0x00ae, 0x00b6, 0x00bb, 0x00bf, 0x00d7, 0x00f7, 0x3030]
		combining = [(0x0300, 0x036f), (0x1dc0, 0x1dff), (0x20d0, 0x20ff), (0xfe00, 0xfe0f), (0xfe20, 0xfe2f), (0xe0100, 0xe01ef)]
		in_range = |(lower, upper)| lower <= code and code <= upper
		if heads.contains(code) or ranges.any(in_range) or (continued and combining.any(in_range)) {
			width
		} else {
			0
		}
	}

	swift_literal_end : List(U8), U64, Str, Bool -> U64
	swift_literal_end = |bytes, start, previous, new_line| {
		var $delimiter = start
		while bytes.get($delimiter) == Ok('#') {
			$delimiter = $delimiter + 1
		}
		hashes = bytes.sublist({ start, len: $delimiter - start })
		if bytes.get($delimiter) == Ok('"') {
			return Build.swift_string_end(bytes, $delimiter, hashes)
		}
		if hashes.is_empty() {
			if !Build.swift_bare_regex_position(previous, new_line) {
				return start
			}
			# A prefix operator can attach to a bare regex (SE-0354).
			var $width = Build.swift_operator_width(bytes, $delimiter, Bool.False)
			while $width > 0 and !['/', '=', '.'].contains(bytes.get($delimiter) ?? 0) {
				$delimiter = $delimiter + $width
				$width = Build.swift_operator_width(bytes, $delimiter, Bool.True)
			}
			if Build.swift_comment_end(bytes, $delimiter) > $delimiter {
				return start
			}
		}
		if bytes.get($delimiter) != Ok('/') {
			return start
		}
		end = Build.swift_regex_end(bytes, $delimiter, hashes)
		if end > $delimiter {
			end
		} else {
			start
		}
	}

	swift_bare_regex_position : Str, Bool -> Bool
	swift_bare_regex_position = |previous, new_line| {
		if [".", "func", "operator", "import"].contains(previous) {
			return Bool.False
		}
		new_line or ["", "(", "[", "{", ",", ":", ";", "return", "throw", "yield", "case", "in", "where", "if", "while", "guard", "try", "await"].contains(previous)
			or Build.swift_operator_width(previous.to_utf8(), 0, Bool.False) > 0
	}

	swift_regex_end : List(U8), U64, List(U8) -> U64
	swift_regex_end = |bytes, slash, hashes| {
		bare = hashes.is_empty()
		start = slash + 1
		first = bytes.get(start) ?? 0
		if bare and Build.swift_space(first) {
			return slash
		}
		close = ['/'].concat(hashes)
		var $line_head = start
		while bytes.get($line_head) == Ok(' ') or bytes.get($line_head) == Ok('\t') {
			$line_head = $line_head + 1
		}
		multiline = !bare and Build.swift_newline(bytes.get($line_head) ?? 0)
		var $at = start
		var $groups = 0
		var $classes = 0
		var $last_space = Bool.False
		while $at < bytes.len() {
			b = bytes.get($at) ?? 0
			if Build.swift_newline(b) {
				if !multiline {
					return slash
				}
				$line_head = $at + 1
				while bytes.get($line_head) == Ok(' ') or bytes.get($line_head) == Ok('\t') {
					$line_head = $line_head + 1
				}
			}
			if b == '/' and bytes.sublist({ start: $at, len: close.len() }) == close {
				if (multiline and $at != $line_head) or (bare and ($last_space or Build.swift_comment_end(bytes, $at) > $at)) {
					return slash
				}
				return $at + close.len()
			}
			if b == '\\' {
				if Build.swift_newline(bytes.get($at + 1) ?? 0) {
					if !multiline {
						return slash
					}
					# Visit the escaped line break to locate the next line's closing delimiter.
					$at = $at + 1
				} else {
					$at = $at + 2
				}
				$last_space = Bool.False
			} else {
				# Swift uses unbalanced ')' to disambiguate bare slashes from operators.
				if bare {
					if b == '[' {
						$classes = $classes + 1
					} else if b == ']' and $classes > 0 {
						$classes = $classes - 1
					} else if b == '(' and $classes == 0 {
						$groups = $groups + 1
					} else if b == ')' and $classes == 0 {
						if $groups == 0 {
							return slash
						}
						$groups = $groups - 1
					}
				}
				$last_space = b == ' ' or b == '\t'
				$at = $at + 1
			}
		}
		slash
	}

	swift_word_byte : U8 -> Bool
	swift_word_byte = |b| (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '_' or b == '$' or b >= 128

	swift_comment_end : List(U8), U64 -> U64
	swift_comment_end = |bytes, start| match bytes.sublist({ start, len: 2 }) {
		['/', '/'] => {
			var $at = start + 2
			while $at < bytes.len() and bytes.get($at) != Ok('\n') and bytes.get($at) != Ok('\r') {
				$at = $at + 1
			}
			$at
		}
		['/', '*'] => {
			var $at = start + 2
			var $depth = 1
			while $at < bytes.len() and $depth > 0 {
				match bytes.sublist({ start: $at, len: 2 }) {
					['/', '*'] => {
						$depth = $depth + 1
						$at = $at + 2
					}
					['*', '/'] => {
						$depth = $depth - 1
						$at = $at + 2
					}
					_ => {
						$at = $at + 1
					}
				}
			}
			$at
		}
		_ => start
	}

	swift_string_end : List(U8), U64, List(U8) -> U64
	swift_string_end = |source, quote, hashes| {
		var $at = quote
		quotes = if (source.sublist({ start: $at, len: 3 }) == ['"', '"', '"']) ['"', '"', '"'] else ['"']
		# A single-line interpolation must stop at the same line as its string.
		bytes = if quotes.len() == 1 {
			source.take_first(Build.swift_line_end(source, quote + 1))
		} else {
			source
		}
		close = quotes.concat(hashes)
		escape = ['\\'].concat(hashes)
		$at = $at + quotes.len()
		while $at < bytes.len() {
			if bytes.sublist({ start: $at, len: close.len() }) == close {
				return $at + close.len()
			}
			if bytes.sublist({ start: $at, len: escape.len() }) == escape {
				$at = $at + escape.len()
				$at = if (bytes.get($at) == Ok('(')) Build.swift_interpolation_end(bytes, $at + 1) else ($at + 1).min(bytes.len())
			} else {
				$at = $at + 1
			}
		}
		$at
	}

	swift_line_end : List(U8), U64 -> U64
	swift_line_end = |bytes, start| {
		var $end = start
		while $end < bytes.len() and !Build.swift_newline(bytes.get($end) ?? 0) {
			$end = $end + 1
		}
		$end
	}

	## Parentheses and nested literals inside a string interpolation belong to the string.
	swift_interpolation_end : List(U8), U64 -> U64
	swift_interpolation_end = |bytes, start| {
		var $at = start
		var $depth = 1
		var $previous = "("
		while $at < bytes.len() and $depth > 0 {
			(token, next) = Build.swift_token(bytes, $at, $previous)
			match token {
				"(" => {
					$depth = $depth + 1
				}
				")" => {
					$depth = $depth - 1
				}
				_ => {}
			}
			$at = next
			$previous = token
		}
		$at
	}

	## A Swift @_cdecl definition is only type-checked against the bridging
	## header if the same file also calls the imported C name.
	defined_for_zig : Str, Str -> Try({}, Str)
	defined_for_zig = |path, source| {
		lines = source.split_on("\n").map(Str.trim).drop_if(|line| line.starts_with("//"))
		for line in lines {
			if line.starts_with("@_cdecl(\"zl_host_") {
				name = line.split_on("\"").get(1) ?? ""
				if !lines.any(|other| other.drop_prefix("_ = ").starts_with("${name}(")) {
					return Err("${path} defines ${name} for Zig but needs a call through the C header in the same file to check its signature.")
				}
			}
		}
		Ok({})
	}

	input_default : List((Str, Str)), Str -> Try(Str, [NoPin(Str)])
	input_default = |defaults, name|
		match defaults.find_first(|(input, value)| input == name and !value.is_empty()) {
			Ok((_, value)) => Ok(value)
			Err(_) => Err(NoPin(name))
		}

	## The toolchain this Mac has, from `xcodebuild -version` and
	## `swiftc --version`; a part either does not print is `unknown`.
	toolchain_found : Str, Str -> Found
	toolchain_found = |xcodebuild, swiftc| {
		lines = xcodebuild.split_on("\n").map(Str.trim)
		version = lines.find_first(|line| line.starts_with("Xcode ")).map_ok(|line| line.drop_prefix("Xcode ")) ?? "unknown"
		build = lines.find_first(|line| line.starts_with("Build version ")).map_ok(|line| line.drop_prefix("Build version ")) ?? "unknown"
		swift = match swiftc.split_on("Apple Swift version ") {
			[_, after, ..] => after.trim().split_on(" ").first() ?? "unknown"
			_ => "unknown"
		}
		{ version, build, swift }
	}

	## How a toolchain is named in a message: `Xcode 26.3 (17C529, Swift 6.2.4)`.
	toolchain_name : Found -> Str
	toolchain_name = |t| "Xcode ${t.version} (${t.build}, Swift ${t.swift})"

	## Whether this Mac's toolchain is the pinned one. `override` is
	## `ROC_HOST_TOOLCHAIN`: `any` builds with a different one on purpose (an
	## Xcode bump), and is `Ok(Differs(found))` so the audit can say so.
	toolchain_check : Toolchain, Found, Str -> Try([Pinned, Differs(Str)], Str)
	toolchain_check = |pin, found, override| {
		same = found.version == pin.version and found.build == pin.build and found.swift == pin.swift
		if same {
			Ok(Pinned)
		} else if override == "any" {
			Ok(Differs(Build.toolchain_name(found)))
		} else if !override.is_empty() {
			Err("ROC_HOST_TOOLCHAIN is `${override}`, but the only value it takes is `any`, to build the host with an Xcode other than the pinned ${Build.toolchain_name(Build.pinned(pin))}")
		} else {
			Err("This checkout builds its host with ${Build.toolchain_name(Build.pinned(pin))}, but this Mac has ${Build.toolchain_name(found)}: install Xcode ${pin.version} and select it with `sudo xcode-select -s /Applications/${pin.application}` (or set DEVELOPER_DIR to /Applications/${pin.application}/Contents/Developer), or, to run the examples rather than change the platform, use the examples archive from a release (${Build.examples_archive_url}). To build with this Xcode on purpose, to move the pin, set ROC_HOST_TOOLCHAIN=any.")
		}
	}

	## What the audit's failure adds when the host was built with an Xcode
	## other than the pinned one.
	toolchain_audit_note : Toolchain, Str -> Str
	toolchain_audit_note = |pin, found| "\nThis host was built with ${found}, not the pinned ${Build.toolchain_name(Build.pinned(pin))} (ROC_HOST_TOOLCHAIN=any): a different compiler references symbols the catalog may not own yet. Build with Xcode ${pin.version}, or, to move the pin, catalog each symbol with its evidence and change ${Build.toolchain_pin_path}."

	## `libtool -static -D` over the sorted objects: zero dates, IDs and modes
	## in the archive (with `ZERO_AR_DATE=1` for the table of contents).
	libtool_args : Str, List(Str), Str -> List(Str)
	libtool_args = |output, objects, runtime| ["-static", "-D", "-o", output].concat(objects.sort_with(Build.compare)).append(runtime)

	## The files of the repository that a C header or a module map names,
	## each beside the file that names it.
	included : Str, Str -> List(Str)
	included = |path, text| {
		parent = Str.join_with(path.split_on("/").drop_last(1), "/")
		text.split_on("\n").map(Str.trim).keep_if(|line| line.starts_with("#include \"") or line.starts_with("#import \"") or line.starts_with("header \"")).map(|line| "${parent}/${line.split_on("\"").get(1) ?? ""}")
	}

	## Every archive input: the sources, the headers that the bridge includes,
	## the dependency hash inside the Zig package manifest, and the scripts
	## that decide what is compiled and what an earlier build left can be used.
	host_inputs : List(Str), List(Str), List(Str) -> List(Str)
	host_inputs = |swift_sources, zig_sources, headers| {
		scripts = ["scripts/build.roc"].concat(["Build", "Files", "HostModules", "HostRecord", "HostSources", "SwiftRecords", "ZigBuild"].map(|name| "scripts/src/${name}.roc"))
		# The Zig runtime's header is one of its sources too.
		swift_sources.concat(zig_sources).concat(headers.drop_if(|path| zig_sources.contains(path))).concat(scripts).sort_with(Build.compare)
	}

	## The text a target's host fingerprint is the SHA-256 of: a version, the
	## target, the Swift compiler and Xcode that build it, the swiftc
	## arguments, and each input's digest. A host whose recorded fingerprint
	## matches is reused. `swiftc --version`'s `Target:` line names the
	## machine's default target, which the explicit `-target` overrides, so
	## it is left out: the same host has the same fingerprint built on
	## either architecture.
	host_fingerprint_text : { target : HostTarget, swiftc : Str, xcode : Str, zig : Str, allow_warnings : Bool, files : List({ path : Str, sha256 : Str }) } -> Str
	host_fingerprint_text = |{ target, swiftc, xcode, zig, allow_warnings, files }| {
		swift = swiftc.trim().split_on("\n").drop_if(|line| line.starts_with("Target:"))
		lines =
			["roc-native-macos host v4", "target ${target.swift}", "swiftc ${Str.join_with(swift, " / ")}", "xcode ${Str.join_with(xcode.trim().split_on("\n"), " / ")}", "zig ${zig.trim()}", "args ${Str.join_with(Build.swiftc_args(target, { name: "MODULE", sees: [], sources: [] }, allow_warnings), " ")}"]
				.concat(files.map(|file| "${file.sha256}  ${file.path}"))
		"${Str.join_with(lines, "\n")}\n"
	}

	## The text the platform's host fingerprint is the SHA-256 of: each
	## target's fingerprint (CI's cache key for every `libhost.a`).
	hosts_fingerprint_text : List((HostTarget, Str)) -> Str
	hosts_fingerprint_text = |found| Str.join_with(found.map(|(target, fingerprint)| "${fingerprint}  ${target.roc}\n"), "")

	## The files `glue/SwiftGlue.roc` writes into `host/`, which are committed.
	glue_files : List(Str)
	glue_files = ["roc_swift_abi.h", "RocGlueCore.swift", "RocGlueWorkers.swift", "RocGlueHosted.swift"]

	## An example's `Contents/Info.plist`: its bundle identifier, name and
	## executable, and its icon when its assets hold an `icon.icns`.
	## LSMinimumSystemVersion defaults to the host’s deployment target;
	## the app can require a newer macOS version in its metadata.
	info_plist : Meta.Resolved, Str, Bool -> Str
	info_plist = |meta, executable, icon| {
		lines = [
			"<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
			"<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">",
			"<plist version=\"1.0\">",
			"<dict>",
			"<key>CFBundleIdentifier</key><string>${meta.id}</string>",
			"<key>CFBundleName</key><string>${Build.plist_text(meta.name)}</string>",
			"<key>CFBundleDisplayName</key><string>${Build.plist_text(meta.name)}</string>",
			Build.executable_plist_key(executable),
			"<key>CFBundlePackageType</key><string>APPL</string>",
			"<key>CFBundleDevelopmentRegion</key><string>${meta.language}</string>",
			"<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>",
			"<key>CFBundleShortVersionString</key><string>${meta.version}</string>",
			"<key>CFBundleVersion</key><string>${meta.build}</string>",
			"<key>NSPrincipalClass</key><string>NSApplication</string>",
			"<key>NSHighResolutionCapable</key><true/>",
			"<key>RocDevelopmentVariables</key><true/>",
			"<key>LSMinimumSystemVersion</key><string>${meta.minimum_macos}</string>",
		]
		icon_line = if (icon) ["<key>CFBundleIconFile</key><string>AppIcon</string>"] else []
		agent = if (meta.dock_icon) [] else ["<key>LSUIElement</key><true/>"]
		optional = [("NSHumanReadableCopyright", meta.copyright), ("LSApplicationCategoryType", meta.category)]
			.keep_if(|(_, value)| !value.is_empty())
			.map(|(key, value)| "<key>${key}</key><string>${Build.plist_text(value)}</string>")
		"${Str.join_with(lines.concat(agent).concat(optional).concat(icon_line).concat(["</dict>", "</plist>"]), "\n")}\n"
	}

	## Bundle replacement checks the executable the previous plist names.
	executable_plist_key : Str -> Str
	executable_plist_key = |name| "<key>CFBundleExecutable</key><string>${Build.plist_text(name)}</string>"

	plist_text : Str -> Str
	plist_text = |value| value.replace_each("&", "&amp;").replace_each("<", "&lt;").replace_each(">", "&gt;")

	compare : Str, Str -> [Before, Same, After]
	compare = |a, b| Build.compare_bytes(a.to_utf8(), b.to_utf8())

	compare_bytes : List(U8), List(U8) -> [Before, Same, After]
	compare_bytes = |a, b|
		match (a, b) {
			([], []) => Same
			([], _) => Before
			(_, []) => After
			([x, .. as xs], [y, .. as ys]) => if (x < y) Before else if (x > y) After else Build.compare_bytes(xs, ys)
		}
}

no_module : HostModules.Group
no_module = { name: "MODULE", sees: [], sources: [] }

expect Build.native_targets("arm64").map(|target| target.roc) == ["arm64mac"] and Build.native_targets("x86_64").map(|target| target.roc) == ["x64mac"]
expect Build.options([]) == Ok({ command: All, link_inputs: "" })
expect Build.options(["--", "--platform"]) == Ok({ command: Platform, link_inputs: "" })
expect Build.options(["--platform", "--native"]) == Ok({ command: NativePlatform, link_inputs: "" }) and Build.options(["--native"]) == Err(Usage)
expect Build.options(["counter", "todos"]) == Ok({ command: Examples(["counter", "todos"]), link_inputs: "" })
expect Build.options(["--link-inputs", "build/li", "--platform"]) == Ok({ command: Platform, link_inputs: "build/li" })
expect Build.options(["glue", "--check"]) == Ok({ command: GlueCheck, link_inputs: "" })
expect Build.options(["engine", "--check"]) == Ok({ command: EngineCheck, link_inputs: "" })
expect Build.options(["host", "--fingerprint"]) == Ok({ command: HostFingerprint, link_inputs: "" })
expect Build.options(["--bogus"]) == Err(Usage)
expect Build.options(["--link-inputs"]) == Err(Usage)

x64 : Build.HostTarget
x64 = { roc: "x64mac", tapi: "x86_64-macos", swift: "x86_64-apple-macos15.0", also: ["x64v1mac"] }

## Both Macs, each named the same way everywhere.
expect Build.host_targets.map(|t| (t.roc, t.tapi, t.swift)) == [("arm64mac", "arm64-macos", "arm64-apple-macos15.0"), ("x64mac", "x86_64-macos", "x86_64-apple-macos15.0")]
expect Build.host_libraries == ["targets/arm64mac/libhost.a", "targets/x64mac/libhost.a", "targets/x64v1mac/libhost.a"]
expect Build.host_library(x64) == "targets/x64mac/libhost.a" and Build.objects_dir(x64) == "build/host-x64mac"

## No sources have no shared filename.
expect Build.shared_names([]) == []

## Sources at any depth can have distinct filenames.
expect Build.shared_names(["host/View.swift", "host/window/Modal.swift", "host/window/menu/Menu.swift"]) == []

## A filename shared by a root source and a nested source reports both paths.
expect Build.shared_names(["host/App.swift", "host/Views.swift", "host/window/App.swift"]) == [{ name: "App.swift", paths: ["host/App.swift", "host/window/App.swift"] }]

## A filename shared across three directories reports all three paths.
expect Build.shared_names(["host/Views.swift", "host/window/Views.swift", "host/window/menu/Views.swift"]) == [{ name: "Views.swift", paths: ["host/Views.swift", "host/window/Views.swift", "host/window/menu/Views.swift"] }]

## Case-only variants share an object name on a case-insensitive filesystem.
## The group keeps the first source's spelling and reports both original paths.
expect Build.shared_names(["host/alpha/Views.swift", "host/beta/views.swift"]) == [{ name: "Views.swift", paths: ["host/alpha/Views.swift", "host/beta/views.swift"] }]

## Sources are sorted and named from two levels below the checkout, for
## the explicit target.
expect
	Build.swiftc_args(x64, { name: "RocHost", sees: [], sources: ["host/app/App.swift", "host/window/menu/Menu.swift"] }, Bool.False).take_last(2) == ["../../host/app/App.swift", "../../host/window/menu/Menu.swift"]
		and Build.swiftc_args(x64, no_module, Bool.False).take_first(2) == ["-target", "x86_64-apple-macos15.0"]
		and Build.swiftc_args(x64, no_module, Bool.False).contains("-disable-autolink-frameworks")
		and Build.swiftc_args(x64, no_module, Bool.False).contains("-disable-force-load-symbols")

expect Build.libtool_args("/x/libhost.a", ["Views.o", "App.o"], "/x/libzl.a") == ["-static", "-D", "-o", "/x/libhost.a", "App.o", "Views.o", "/x/libzl.a"]

## Fingerprint inputs include each nested source under its full path.
expect Build.host_inputs(["host/window/menu/Menu.swift", "host/app/App.swift"], ["host/zig/include/zl.h", "host/zig/build.zig.zon"], ["host/module.modulemap", "host/zig/include/zl.h"]) == ["host/app/App.swift", "host/module.modulemap", "host/window/menu/Menu.swift", "host/zig/build.zig.zon", "host/zig/include/zl.h", "scripts/build.roc", "scripts/src/Build.roc", "scripts/src/Files.roc", "scripts/src/HostModules.roc", "scripts/src/HostRecord.roc", "scripts/src/HostSources.roc", "scripts/src/SwiftRecords.roc", "scripts/src/ZigBuild.roc"]

expect Build.included("host/module.modulemap", "module A {\n    header \"bridging.h\"\n    export *\n}\n") == ["host/bridging.h"]
expect Build.included("host/bridging.h", "#include \"roc.h\"\n#include <errno.h>\n#include \"zig/include/zl.h\"\n") == ["host/roc.h", "host/zig/include/zl.h"]

## A library without a record, as a stopped build leaves it, is never used,
## and a clean build does not use a development one.
expect {
	accepts = |found, development| Build.accepts_host({ found, fingerprint: "f", development })
	!accepts("", Bool.True) and !accepts("", Bool.False) and !accepts("g", Bool.True)
		and accepts("f", Bool.True) and accepts("f", Bool.False)
		and accepts("development f", Bool.True) and !accepts("development f", Bool.False)
}

## The machine's default target is not part of the fingerprint: the
## explicit one is.
expect {
	text = Build.host_fingerprint_text({ target: x64, allow_warnings: Bool.False, zig: "0.17.1\n", swiftc: "Apple Swift 6.2\nTarget: arm64-apple-macosx15.0\n", xcode: "Xcode 26.3\nBuild version 17C529\n", files: [{ path: "host/A.swift", sha256: "aa" }] })
	on_intel = Build.host_fingerprint_text({ target: x64, allow_warnings: Bool.False, zig: "0.17.1\n", swiftc: "Apple Swift 6.2\nTarget: x86_64-apple-macosx15.0\n", xcode: "Xcode 26.3\nBuild version 17C529\n", files: [{ path: "host/A.swift", sha256: "aa" }] })
	text.starts_with("roc-native-macos host v4\ntarget x86_64-apple-macos15.0\nswiftc Apple Swift 6.2\nxcode Xcode 26.3 / Build version 17C529\nzig 0.17.1\nargs -target x86_64-apple-macos15.0 -O ")
		and text.ends_with("\naa  host/A.swift\n")
		and text == on_intel
}

expect Build.hosts_fingerprint_text([(x64, "ab"), ({ ..x64, roc: "arm64mac" }, "cd")]) == "ab  x64mac\ncd  arm64mac\n"
expect Build.info_plist(Meta.resolve({ ..Meta.none, id: "dev.roc.native.counter" }, "counter"), "counter", Bool.False).contains("<key>LSMinimumSystemVersion</key><string>15.0</string>\n")

expect Build.info_plist(Meta.resolve({ ..Meta.none, id: "dev.roc.native.counter" }, "counter"), "counter", Bool.False).contains("<key>CFBundleIdentifier</key><string>dev.roc.native.counter</string>\n") and !Build.info_plist(Meta.resolve({ ..Meta.none, id: "dev.roc.native.counter" }, "counter"), "counter", Bool.False).contains("CFBundleIconFile")
expect {
	plist = Build.info_plist(Meta.resolve(Meta.none, "about"), "about", Bool.True)
	plist.contains("<key>CFBundleIconFile</key><string>AppIcon</string>\n</dict>\n</plist>\n")
		and plist.contains("<key>RocDevelopmentVariables</key><true/>\n")
}

expect Build.swiftc_args(x64, no_module, Bool.False).contains("-fno-objc-msgsend-selector-stubs")

## Only a development build lets tests import internal declarations.
expect Build.development_flags.contains("-enable-testing")
expect !Build.swiftc_args(x64, no_module, Bool.False).contains("-enable-testing")
expect Build.swift_language_args(Bool.False) == ["-swift-version", "6", "-warnings-as-errors"] and Build.swift_language_args(Bool.False).all(|arg| Build.swiftc_args(x64, no_module, Bool.False).contains(arg))
expect Build.swift_language_args(Bool.True) == ["-swift-version", "6"]
	and !Build.swiftc_args(x64, no_module, Bool.True).contains("-warnings-as-errors")

## The pin is the setup-xcode action's input defaults.
expect {
	action = "name: Select\ninputs:\n  xcode:\n    description: app\n    default: Xcode_26.3.app\n  version:\n    default: \"26.3\"\n  build:\n    description: The build\n    default: 17C529\n  swift:\n    default: 6.2.4\n\nruns:\n  using: composite\n"
	Build.toolchain_pin(action) == Ok({ application: "Xcode_26.3.app", version: "26.3", build: "17C529", swift: "6.2.4" })
}
expect Build.toolchain_pin("inputs:\n  xcode:\n    default: Xcode_26.3.app\n") == Err(NoPin("version"))

expect
	Build.toolchain_found("Xcode 26.3\nBuild version 17C529\n", "swift-driver version: 1.127.15 Apple Swift version 6.2.4 (swiftlang-6.2.4.1.4 clang-1700.6.4.2)\nTarget: arm64-apple-macosx26.0\n")
		== { version: "26.3", build: "17C529", swift: "6.2.4" }
expect Build.toolchain_found("", "") == { version: "unknown", build: "unknown", swift: "unknown" }

test_pin : Build.Toolchain
test_pin = { application: "Xcode_26.3.app", version: "26.3", build: "17C529", swift: "6.2.4" }

newer : Build.Found
newer = { version: "26.6", build: "17F42", swift: "6.3.3" }

## The pinned toolchain builds; another fails with what to do, unless
## ROC_HOST_TOOLCHAIN is `any`; any other value of it fails.
expect Build.toolchain_check(test_pin, Build.pinned(test_pin), "") == Ok(Pinned)
expect Build.toolchain_check(test_pin, newer, "any") == Ok(Differs("Xcode 26.6 (17F42, Swift 6.3.3)"))
expect
	match Build.toolchain_check(test_pin, newer, "") {
		Err(message) => message.starts_with("This checkout builds its host with Xcode 26.3 (17C529, Swift 6.2.4), but this Mac has Xcode 26.6 (17F42, Swift 6.3.3): install Xcode 26.3 and select it with `sudo xcode-select -s /Applications/Xcode_26.3.app`") and message.contains("ROC_HOST_TOOLCHAIN=any")
		Ok(_) => Bool.False
	}
expect Build.toolchain_check(test_pin, { version: "26.3", build: "17C529", swift: "6.3" }, "").is_err()
expect Build.toolchain_check(test_pin, newer, "yes").is_err()

## The runner defaults to all cases and accepts only one selection.
expect Build.parse_mode([]) == Ok(RunAll) and Build.parse_mode(["--bench"]) == Ok(Bench) and Build.parse_mode(["--bench", "extra"]) == Err(UnexpectedArg("extra")) and Build.parse_mode(["--list"]) == Ok(ListOnly)

## Filter and replay keep their arguments intact.
expect Build.parse_mode(["--filter", "ReaderTests"]) == Ok(Filter("ReaderTests")) and Build.parse_mode(["--traces", "build/traces"]) == Ok(TraceDir("build/traces")) and Build.parse_mode(["--traces", "build/traces", "--built"]) == Ok(BuiltTraceDir("build/traces")) and Build.parse_mode(["--built"]) == Err(UnknownFlag("--built"))

## Missing operands cannot silently select all cases.
expect Build.parse_mode(["--filter"]) == Err(MissingFilter) and Build.parse_mode(["--traces"]) == Err(MissingTraceDir) and Build.parse_mode(["--filter", "--list"]) == Err(MissingFilter)

## Unknown flags, positional arguments and extra selectors are rejected.
expect Build.parse_mode(["--unknown"]) == Err(UnknownFlag("--unknown")) and Build.parse_mode(["--list", "extra"]) == Err(UnexpectedArg("extra")) and Build.parse_mode(["--filter", "a", "b"]) == Err(UnexpectedArg("b"))

## A test module can use its host's internal declarations and the stub engine.
expect {
	group = { name: "HostTests", sees: [], sources: ["host/tests/Runner.swift"] }
	args = Build.host_test_args({ target: x64, group, sanitizer: Plain })
	args.contains("-enable-testing") and args.contains("build/host-tests/plain/objects/HostTests.json") and args.last() == Ok("host/tests/Runner.swift")
		and Build.host_test_link_args(x64, [group], Plain).last() == Ok("build/host-tests/plain/objects/HostTests/Runner.o")
}

## No module's compile, of the app or of the tests, searches a place beyond
## those of the modules it sees.
expect {
	# Swift and Clang both take a path joined to its flag, as in `-Ihost`.
	places = |args| args.map_with_index(|arg, index| if (["-I", "-F", "-Fsystem", "-Xcc"].contains(arg)) args.get(index + 1) ?? "" else if (arg.starts_with("-I") or arg.starts_with("-F")) arg else "").drop_if(|value| value.is_empty() or value == "-fno-objc-msgsend-selector-stubs")
	host = HostModules.groups(HostModules.host, [])
	host.all(|group| places(Build.swiftc_args(x64, group, Bool.False)) == places(HostModules.search({ group, dir: ".", up: "../../" })))
		and host.concat(HostModules.groups(HostModules.tests, [])).all(|group| places(Build.host_test_args({ target: x64, group, sanitizer: Plain })) == places(HostModules.search({ group, dir: "build/host-tests/plain/objects", up: "" })))
}

## A development host never passes for one compiled from clean.
expect Build.is_development(Build.development_fingerprint("ab")) and !Build.is_development("ab")

## All sanitizer spellings compose with a selection and specify a single build.
expect Build.take_sanitizer(["--sanitize", "none"], Default, []) == Ok((Selected(Plain), []))
expect Build.take_sanitizer(["--filter", "FileJob", "--sanitize", "thread"], Default, []) == Ok((Selected(Thread), ["--filter", "FileJob"]))
expect Build.take_sanitizer(["--sanitize", "address", "--list"], Default, []) == Ok((Selected(Address), ["--list"]))

## Reject an unknown, absent or repeated sanitizer before running a compiler.
expect Build.take_sanitizer(["--sanitize", "memory"], Default, []) == Err(UnknownSanitizer("memory"))
expect Build.take_sanitizer(["--sanitize", "--list"], Default, []) == Err(MissingSanitizer)
expect Build.take_sanitizer(["--sanitize", "none", "--sanitize", "address"], Default, []) == Err(DuplicateSanitizer)

## The gate covers all three builds and default replay stays plain.
expect Build.host_test_sanitizers(RunAll, Default) == [Plain, Thread, Address]
expect Build.host_test_sanitizers(TraceDir("build/traces"), Default) == [Plain]
expect Build.host_test_sanitizers(RunAll, Selected(Thread)) == [Thread]

## Sanitized builds get distinct output paths, compiler flags and fatal runtime options.
expect Build.host_test_build(Thread) == { dir: "build/host-tests/tsan", swift_flags: ["-sanitize=thread", "-D", "HOST_TEST_SANITIZED"], clang_flags: ["-fsanitize=thread"], runtime: [("TSAN_OPTIONS", "halt_on_error=1")] }
expect Build.host_test_build(Address) == { dir: "build/host-tests/asan", swift_flags: ["-sanitize=address", "-D", "HOST_TEST_SANITIZED", "-D", "HOST_TEST_ASAN"], clang_flags: ["-fsanitize=address"], runtime: [("ASAN_OPTIONS", "abort_on_error=1")] }
expect {
	thread_args = Build.host_test_args({ target: x64, group: no_module, sanitizer: Thread })
	address_args = Build.host_test_args({ target: x64, group: no_module, sanitizer: Address })
	["-sanitize=thread", "-Xcc", "-fsanitize=thread"].all(|flag| thread_args.contains(flag))
		and ["-sanitize=address", "-Xcc", "-fsanitize=address"].all(|flag| address_args.contains(flag))
}

## Registry generation is deterministic and registers every suite exactly once.
expect {
	sorted = Build.cases_swift(["ATests", "BTests"])
	sorted == Build.cases_swift(["BTests", "ATests"]) and (sorted ?? "").contains("        cases.append(contentsOf: ATests.cases)\n        cases.append(contentsOf: BTests.cases)\n")
}

## Duplicate suite names are errors even if separated by other names.
expect Build.suite_check("ATests", "    static let cases: [Case] = []") == Ok({}) and Build.suite_check("ATests", "    static let cases = []").is_err()

expect Build.cases_swift(["ATests", "BTests", "ATests"]) == Err(DuplicateSuiteName("ATests"))

## The example without a Dock icon has none in its archive either.
expect [Bool.True, Bool.False].map(|dock_icon| Build.info_plist({ ..Meta.resolve(Meta.none, "counter"), dock_icon }, "counter", Bool.False).contains("<key>LSUIElement</key><true/>")) == [Bool.False, Bool.True]

## Display names and copyright are XML text, and prerelease suffixes stay out of bundle versions.
expect {
	meta = Meta.resolve({ ..Meta.none, name: "Count & Compare", id: "org.example.counter", version: "1.2.3-rc.1", build: "7", copyright: "© <Authors>", category: "public.app-category.utilities" }, "counter")
	plist = Build.info_plist(meta, "counter", Bool.False)
	plist.contains("<key>CFBundleIdentifier</key><string>org.example.counter</string>")
		and plist.contains("<key>CFBundleDisplayName</key><string>Count &amp; Compare</string>")
		and plist.contains("<key>CFBundleExecutable</key><string>counter</string>")
		and plist.contains("<key>CFBundleShortVersionString</key><string>1.2.3</string>")
		and plist.contains("<key>CFBundleVersion</key><string>7</string>")
		and plist.contains("<key>NSHumanReadableCopyright</key><string>© &lt;Authors&gt;</string>")
		and plist.contains("<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>")
}

## Read the compiler pin from the version input, independently of digest pins.
expect {
	action = "inputs:\n  version:\n    default: \"0.17.1\"\n  arm64-sha256:\n    default: \"aabb\"\n"
	Build.zig_pin(action) == Ok("0.17.1")
		and Build.zig_pin("inputs:\n  digest:\n    default: \"old\"\n") == Err(NoPin("version"))
}

## A missing compiler never qualifies for a toolchain override.
expect {
	Build.zig_check("0.17.1", "0.17.1\n", "") == Ok(Pinned)
		and Build.zig_check("0.17.1", "0.17.0", "yes").is_err()
		and Build.zig_check("0.17.1", "0.17.0\n", "any") == Ok(Differs("0.17.0"))
		and Build.zig_check("0.17.1", " ", "any").is_err()
}

## The initial mismatch and a subsequent audit both identify the pin.
expect {
	mismatch = Build.zig_check("0.17.1", "0.17.2", "")
	note = Build.zig_audit_note("0.17.1", "0.17.2")
	Build.zig_audit_note("0.17.1", "0.17.1").is_empty()
		and note.contains("ROC_HOST_TOOLCHAIN=any")
		and ["0.17.1", "0.17.2", Build.zig_pin_path].all(|field| note.contains(field) and Str.inspect(mismatch).contains(field))
}

## Both targets use safe release mode. Only Thread Sanitizer instruments Zig.
expect {
	arm = { ..x64, roc: "arm64mac", tapi: "arm64-macos", swift: "arm64-apple-macos15.0", also: [] }
	plain = ["build", "-Doptimize=safe", "-Dtarget=x86_64-macos.15.0", "--prefix", "out", "--cache-dir", "build/zig-cache", "--pkg-dir", "build/zig-packages"]
	dirs = { prefix: "out", caches: "build" }
	Build.zig_args(x64, dirs, Plain) == plain
		and Build.zig_args(x64, dirs, Thread) == plain.append("-Dsanitize-thread=true")
		and Build.zig_args(x64, dirs, Address) == plain
		and Build.zig_args(arm, dirs, Plain).get(2) == Ok("-Dtarget=aarch64-macos.15.0")
}

expect {
	arm = { ..x64, roc: "arm64mac", tapi: "arm64-macos" }
	code = |instructions| Str.join_with(instructions.map(|text| "    1b54: 38ff8108     \t${text}"), "\n")
	(enter, swap, event, leave) = ("stp\tx29, x30, [sp, #-0x10]!", "swpalb\twzr, w8, [x8]", "casl\tx9, x10, [x0]", "ldp\tx29, x30, [sp], #0x10")
	raise = code([enter, swap, event, leave, "ret"])
	clear = code([enter, event, swap, leave, "ret"])
	weak = "swplb\twzr, w8, [x8]"
	intel = |instructions| code(["pushq\t%rbp", "nopw\t%cs:(%rax,%rax)"].concat(instructions).append("retq"))
	Build.signal_order(arm, { raise, clear }) == Ok({})
		and Build.signal_order(arm, { raise: code([weak, event]), clear }).is_err()
		and Build.signal_order(arm, { raise, clear: code([event, weak]) }).is_err()
		and Build.signal_order(arm, { raise: clear, clear }).is_err()
		and Build.signal_order(arm, { raise, clear: raise }).is_err()
		and Build.signal_order(arm, { raise, clear: code([swap, "bl\t0x1b20"]) }).is_err()
		and Build.signal_order(arm, { raise, clear: code([swap, leave, "b\t0x1b20"]) }).is_err()
		and Build.signal_order(x64, { raise: intel(["xchgb\t%al, 0x8(%rdi)"]), clear: intel(["xchgb\t%al, 0x8(%rdi)", "jmp\t0x1b20"]) }).is_err()
		and Build.signal_order(arm, { raise: "", clear: "" }).is_err()
		and Build.signal_order(x64, { raise: intel(["xchgb\t%al, 0x8(%rdi)", "movq\t(%rbx), %rax"]), clear: intel(["movq\t(%rdi), %rax", "xchgb\t%al, 0x8(%rdi)"]) }) == Ok({})
}

## A host library with one member: a Mach-O object whose segment has two
## sections. An object with two code sections must not hide one with none.
expect {
	le = |n| [n % 256, n // 256 % 256, n // 65536 % 256, n // 16777216].map(U64.to_u8_wrap)
	section = |name, segment| Build.section_name(name, segment).concat(List.repeat(0, 48))
	object = |code, other| {
		sections = section(code, "__TEXT").concat(section(other, "__TEXT"))
		command = le(0x19).concat(le(72 + 160)).concat(List.repeat(0, 56)).concat(le(2)).concat(le(0)).concat(sections)
		le(0xfeedfacf).concat(List.repeat(0, 12)).concat(le(2)).concat(List.repeat(0, 12)).concat(le(0x1b)).concat(le(8)).concat(command)
	}
	pad = |text, len| text.concat(Str.repeat(" ", len - text.count_utf8_bytes())).to_utf8()
	archive = |code, other| {
		data = "Views.o\u(0)".to_utf8().concat(object(code, other))
		"!<arch>\n".to_utf8().concat(pad("#1/8", 16)).concat(pad("", 32)).concat(pad(data.len().to_str(), 10)).concat("`\n".to_utf8()).concat(data)
	}
	Build.host_section(archive("__text", "__const")) == Ok({ bytes: archive("__host", "__const"), objects: 1 })
		and Build.host_section(archive("__other", "__const")).map_err(|error| error.starts_with("Views.o ")) == Err(Bool.True)
		and Build.host_section(archive("__text", "__text")).is_err()
		and Build.host_section([1, 2]).is_err()
}

## These digests are for host/zig/build.zig before and after appending one LF.
## A cached host from before the edit must not match the edited build recipe.
expect {
	recipe = |digest| Build.host_fingerprint_text({ target: x64, allow_warnings: Bool.False, zig: "0.17.1", swiftc: "6.2", xcode: "26.3", files: [{ path: "host/zig/build.zig", sha256: digest }] })
	recipe("49a04fc661c3911f2fc9a1fec6d9442b16236982ef79bdf32b8dc008bf056078") != recipe("6331043d3464e6ee3e4b374b0f839e09259ac2d09d7fa675921eaaa7f8f34e6c")
}

## A Swift file cannot use the Zig member's name even if it imports nothing.
expect {
	Build.archive_members(["App.o"], 1, "out") == Ok({})
		and Build.archive_members([], 1, "out").is_err()
		and ["ZL_Zcu.o", "Crash.o", "Waits.o"].all(|name| Build.archive_members([name], 1, "out").is_err())
}

## No Swift frame may park. Only the frames beneath Roc must avoid thread-local state.
expect {
	lock = "build/host-x64mac/Instance.o: _os_unfair_lock_lock"
	Build.park_check(["build/host-arm64mac/Bridge.o: _zl_yield"], []) == Err("Bridge.o imports _zl_yield, but only a C or Zig frame may park a coroutine.")
		and ["_roc_wait_sleep", "_roc_stream_emit"].all(|symbol| Build.park_check(["Bridge.o: ${symbol}"], []).is_err())
		and Build.park_check(["build/host-x64mac/WorkerThread.o: _os_unfair_lock_lock"], Build.beneath_roc).is_err()
		and Build.park_check([lock], ["Instance.o"]) == Err("Instance.o imports _os_unfair_lock_lock, but a Swift frame below Roc cannot rely on the current thread.")
		and Build.park_check([lock, "Instance.o: _zl_current", ""], ["Other.o"]) == Ok({})
		and Build.park_check(["unexpected nm format"], []).is_err()
		and Build.park_check(["HostedSqlite.o: _roc_engine_work"], []) == Err("HostedSqlite.o imports _roc_engine_work, but only the guarded glue may enter Roc in a worker.")
		and Build.park_check(["HostedSqlite.o: _$s8HostCore3RocO07workForA7GuardedySo0C4ListaSg"], []).is_err()
		and Build.park_check(["RocGlueWorkers.o: _roc_engine_work", "WorkerThread.o: _$s8HostCore3RocO07workForA7GuardedySo0C4ListaSg"], Build.beneath_roc) == Ok({})
		and Build.park_check(["build/zig/lib/libzl.a:zl_zcu.o: _roc_engine_work"], []).is_err()
		and Build.park_check(["build/zig/lib/libzl.a:zl_zcu.o: _os_unfair_lock_lock"], []) == Ok({})
		and Build.park_check(["Signposts.o: __os_signpost_emit_with_name_impl"], []).is_ok()
		and Build.park_check(["build/host-x64mac/Signposts.o: __os_signpost_unreviewed"], []).is_err()
}

## Page-only archive members must not pull in worker entry points.
expect {
	["_zl_current", "_roc_task_size", "_$s7RocHost13WorkerContextV", "_$s7RocHost9RocHostedO"].all(
		|symbol| Build.park_check(["Runtime.o: ${symbol}"], []).is_err()
			and Build.park_check(["RocGlueCore.o: ${symbol}"], []).is_err()
			and Build.park_check(["RocGlueWorkers.o: ${symbol}"], []).is_ok(),
	)
}

## A comment mentioning the imported name does not prove the Swift signature.
expect {
	source = "@_cdecl(\"zl_host_fatal\")\npublic func fail() {}\n// zl_host_fatal(nil, 0)\n"
	Build.defined_for_zig("Fatal.swift", source).is_err()
		and Build.defined_for_zig("Fatal.swift", Str.concat(source, "    zl_host_fatal(nil, 0)\n")) == Ok({})
		and Build.defined_for_zig("Fatal.swift", Str.concat(source, "    _ = zl_host_fatal(nil, 0)\n")) == Ok({})
		and Build.defined_for_zig("Fatal.swift", Str.concat(source, "    _ = other.zl_host_fatal(nil, 0)\n")).is_err()
		and Build.defined_for_zig("Runtime.swift", "@_cdecl(\"roc_alloc\")") == Ok({})
}

## Skip nested comments, quoted identifiers and ordinary, raw and multiline strings.
expect Build.core_import_check("Reader.swift", "// import AppKit\n/* import AppKit /* nested */ import Metal */\nlet `import` = 1\nlet message = \"import AppKit\"\nimport Foundation; import Synchronization") == Ok({})
expect Build.core_import_check("Reader.swift", "let raw = #\"import AppKit\"#\nlet multiline = \"\"\"\nimport Metal\n\"\"\"\nimport Foundation") == Ok({})
expect Build.core_import_check("Reader.swift", "let interpolation = \"\\(String(\"import AppKit\"))\"\nimport Foundation") == Ok({})
expect Build.core_import_check("Reader.swift", "@_exported import struct /* module */ AppKit.NSView") == Err("Reader.swift imports \"AppKit\", but the host core allows only Foundation, Synchronization and RocABI.")
expect Build.core_import_check("Reader.swift", "import Foundation; import `Metal`").is_err()
expect Build.core_import_check("Reader.swift", "#if NEVER\nimport Metal\n#endif").is_err()

expect Build.core_import_check("Reader.swift", Str.from_utf8_lossy([0xef, 0xbb, 0xbf].concat("import AppKit".to_utf8()))).is_err()
expect Build.core_import_check("Reader.swift", Str.from_utf8_lossy("import".to_utf8().concat([0, 11]).concat("AppKit".to_utf8()))).is_err()

## Regex literals can contain quotes and import-shaped text without consuming the next declaration.
expect Build.core_import_check("Reader.swift", "let a = #/\"/#\nimport Dispatch\n") == Err("Reader.swift imports \"Dispatch\", but the host core allows only Foundation, Synchronization and RocABI.")
expect Build.core_import_check("Reader.swift", "let a = #/import AppKit/#\nlet b = /import Dispatch/\nimport Foundation") == Ok({})
expect Build.core_import_check("Reader.swift", "let a = ##/import AppKit \" /# \\/## end/##\nimport Synchronization") == Ok({})
expect Build.core_import_check("Reader.swift", "// #/import Metal/#\n/* /import AppKit/ */\nlet a = #/  \n   # import AppKit \"\n   import Dispatch\n   /#\nimport Foundation") == Ok({})
expect Build.core_import_check("Reader.swift", "let a = /[)]\\//\nlet b = /import AppKit\\ /\nlet c = /[\" ]/; import Foundation") == Ok({})
expect Build.core_import_check("Reader.swift", "let a = /[\" ]/; import Dispatch") == Err("Reader.swift imports \"Dispatch\", but the host core allows only Foundation, Synchronization and RocABI.")
expect Build.core_import_check("Reader.swift", "let a = \"\\(String(describing: /import AppKit/))\"\nimport Dispatch") == Err("Reader.swift imports \"Dispatch\", but the host core allows only Foundation, Synchronization and RocABI.")

## Division, unapplied operators and comments retain their meaning in Swift 6.
expect Build.core_import_check("Reader.swift", "let ratio = 36/3/2; let n = [36, 3, 2].reduce(1, /) / 5\nlet q = n/* /import AppKit/ */ / 2 // /import Dispatch/\nimport Foundation") == Ok({})
expect Build.core_import_check("Reader.swift", "let a = 36 / 3 / 2; import Dispatch") == Err("Reader.swift imports \"Dispatch\", but the host core allows only Foundation, Synchronization and RocABI.")

## The keyword can also be a member name or a label in a declaration or call.
expect Build.core_import_check("Reader.swift", "struct M { var `import` = 0 }\nfunc make() -> M? { M() }\nlet a = M().import\nlet b = make()?.import\nlet c = M()/* comment */.import\nfunc probe(import value: Int) -> Int { value }\nlet n = probe(import: 1)\nimport Foundation") == Ok({})
expect Build.core_import_check("Reader.swift", "func probe(import value: Int) -> Int { value }\nlet n = probe(import: 1)\nimport Dispatch") == Err("Reader.swift imports \"Dispatch\", but the host core allows only Foundation, Synchronization and RocABI.")

expect Build.core_import_check("Reader.swift", "let a = #/\n   import AppKit\\\n   /#\nimport Foundation") == Ok({})
expect Build.core_import_check("Reader.swift", "prefix operator ^^\nlet r = ^^/import AppKit/\nimport Foundation") == Ok({})

## Lexical nesting in an inactive branch cannot hide the following import.
expect Build.core_import_check("Reader.swift", "#if swift(>=999)\nlet future = (\n#endif\nimport Dispatch\n") == Err("Reader.swift imports \"Dispatch\", but the host core allows only Foundation, Synchronization and RocABI.")
expect Build.core_import_check("Reader.swift", "#if compiler(>=999)\nlet future = [\n#else\nimport Dispatch\n#endif\n").is_err()
expect Build.core_import_check("Reader.swift", "#if swift(>=999)\nlet future = `\n#endif\nimport Dispatch\n").is_err()
expect Build.core_import_check("Reader.swift", "#if swift(>=999)\nlet future = \"\\(String(\n#endif\nimport Dispatch\n").is_err()
expect Build.core_import_check("Reader.swift", "#if swift(>=999)\nimport Dispatch\n#endif\n").is_err()
expect Build.core_import_check("Reader.swift", Str.from_utf8_lossy("import".to_utf8().concat([0xc2, 0xa0]).concat("Dispatch".to_utf8()))).is_err()

expect Build.core_import_check("Reader.swift", "infix operator ÷\nlet r = 2 ÷ /import AppKit/\nimport Foundation\n") == Ok({})
expect Build.core_import_check("Reader.swift", "prefix operator √\nlet r = √/import AppKit/\nimport Dispatch\n") == Err("Reader.swift imports \"Dispatch\", but the host core allows only Foundation, Synchronization and RocABI.")
expect Build.core_import_check("Reader.swift", "let αριθμός = 42; let q = αριθμός/2/3; import Dispatch").is_err()

expect Build.host_task_check("host/app/App.swift", "// Task { }\nlet message = \"Task { }\"\nTask /* actual */ \n { run() }") == Err("host/app/App.swift starts a task outside the host's task entry points.")
expect Build.host_task_check("host/app/App.swift", "// Task { }\nlet message = \"Task { }\"") == Ok({})
expect Build.host_task_check("host/core/Pending.swift", "Task { cancel() }") == Ok({})
expect Build.host_task_check("host/tests/MainActorOrderTests.swift", "Task { run() }") == Ok({})
expect Build.host_task_check("host/core/Requests.swift", "final class Requests { func start() { Task { run() } } }") == Ok({})
expect Build.host_task_check("host/core/Requests.swift", "final class Requests { func cancel() { Task { run() } } }").is_err()
expect Build.host_task_check("host/app/Host.swift", "extension Host { func post() { Task { run() } } }") == Ok({})
expect Build.host_task_check("host/app/Host.swift", "@MainActor final class Host: NSObject { func request<T>(_ work: () -> T) { Task { work() } } }").is_err()
expect Build.host_task_check("host/app/Host.swift", "struct Owner { func post() { Task { work() } } }").is_err()
expect Build.host_task_check("host/app/Host.swift", "extension Owner { func request() { Task { work() } } }").is_err()
expect Build.host_task_check("host/app/Host.swift", "extension Host.Nested { func post() { Task { work() } } }").is_err()
expect Build.host_task_check("host/app/Host.swift", "class Host { struct Nested { func post() { Task { work() } } } }").is_err()
expect Build.host_task_check("host/app/Host.swift", "extension Host {} class Other { func post() { Task { work() } } }").is_err()
expect Build.host_task_check("host/app/Host.swift", "extension Host { func post() { Task { run() } } func start() { Task { run() } } }").is_err()
