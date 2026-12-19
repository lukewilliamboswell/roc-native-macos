import Meta

## The pure decisions of the build script: what it was asked to do, how the
## Swift host is compiled and fingerprinted, and an example's `.app` bundle.
Build := [].{

	## What `scripts/build.roc` was asked to do. `link_inputs` is a candidate
	## directory from `link_inputs.roc build`, or empty for the lock's
	## release.
	Command : [All, Platform, Examples(List(Str)), Glue, GlueCheck, Engine, EngineCheck, Host, HostFingerprint, HostReproduce]

	Options : { command : Command, link_inputs : Str }

	usage : Str
	usage = "usage: build [--link-inputs DIR] [--platform | NAME... | glue [--check] | engine [--check] | host [--fingerprint | --reproduce]]"

	options : List(Str) -> Try(Options, [Usage])
	options = |raw| {
		args = raw.drop_if(|arg| arg == "--")
		(link_inputs, rest) = Build.take_link_inputs(args, [])?
		command = match rest {
			[] => All
			["--platform"] => Platform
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
	Mode : [RunAll, Filter(Str), ListOnly, TraceDir(Str)]

	parse_mode : List(Str) -> Try(Mode, [UnknownFlag(Str), MissingFilter, MissingTraceDir, UnexpectedArg(Str)])
	parse_mode = |args|
		match args {
			[] => Ok(RunAll)
			["--list"] => Ok(ListOnly)
			["--filter", value] if !value.is_empty() and !value.starts_with("--") => Ok(Filter(value))
			["--traces", path] if !path.is_empty() and !path.starts_with("--") => Ok(TraceDir(path))
			["--list", extra, ..] => Err(UnexpectedArg(extra))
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
		Thread => { dir: "build/host-tests/tsan", swift_flags: ["-sanitize=thread"], clang_flags: ["-fsanitize=thread"], runtime: [("TSAN_OPTIONS", "halt_on_error=1")] }
		Address => { dir: "build/host-tests/asan", swift_flags: ["-sanitize=address"], clang_flags: ["-fsanitize=address"], runtime: [("ASAN_OPTIONS", "abort_on_error=1")] }
	}

	## Compile the test module from the repository root. The test bridge
	## includes the real generated header and declares the engine stub.
	host_test_args : { target : HostTarget, host_sources : List(Str), test_sources : List(Str), sanitizer : Sanitizer } -> List(Str)
	host_test_args = |{ target, host_sources, test_sources, sanitizer }| {
		sources = host_sources.drop_if(|path| path.ends_with("/Main.swift")).concat(test_sources)
		build = Build.host_test_build(sanitizer)
		# Inline C imported through the bridge needs its own instrumentation.
		bridge_flags = build.clang_flags.map(|flag| ["-Xcc", flag]).join()
		flags = if (sanitizer == Plain) [] else build.swift_flags.concat(bridge_flags).concat(["-D", "HOST_TEST_SANITIZED"])
		# One Swift frontend reads the test module once per configuration.
		# Keep -Onone for the sanitizer reports and the debugger.
		["-target", target.swift, "-Onone", "-g", "-whole-module-optimization", "-parse-as-library", "-import-objc-header", "host/tests/EngineStub.h", "-D", "HOST_TEST", "-o", "${build.dir}/runner", "${build.dir}/engine_stub.o"].concat(flags).concat(sources.sort_with(Build.compare))
	}

	## Generate one suite list, independent of directory enumeration order.
	## Append in statements so Swift need not infer a chain of array additions.
	cases_swift : List(Str) -> Try(Str, [DuplicateSuiteName(Str)])
	cases_swift = |names| {
		var $previous = ""
		var $lines = ["// Generated by scripts/host_tests.roc.", "enum GeneratedCases {", "    static let all: [Case] = {", "        var cases: [Case] = []"]
		for name in names.sort_with(Build.compare) {
			if name == $previous {
				return Err(DuplicateSuiteName(name))
			}
			$previous = name
			$lines = $lines.append("        cases.append(contentsOf: ${name}.cases)")
		}
		Ok(Str.join_with($lines.concat(["        return cases", "    }()", "}", ""]), "\n"))
	}

	## The swiftc arguments for the host's sources (paths relative to the
	## checkout) for a target, run from a directory two levels below it.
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
	swiftc_args : HostTarget, List(Str) -> List(Str)
	swiftc_args = |target, sources|
		[
			"-target",
			target.swift,
			"-O",
			"-parse-as-library",
			"-c",
			"-module-name",
			"RocHost",
			"-Xfrontend",
			"-disable-force-load-symbols",
			"-Xfrontend",
			"-disable-autolink-frameworks",
			"-Xcc",
			"-fno-objc-msgsend-selector-stubs",
			"-import-objc-header",
			"../../host/roc_swift_abi.h",
		].concat(sources.sort_with(Build.compare).map(|source| "../../${source}"))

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
		application = Build.input_default($defaults, "xcode")?
		version = Build.input_default($defaults, "version")?
		build = Build.input_default($defaults, "build")?
		swift = Build.input_default($defaults, "swift")?
		Ok({ application, version, build, swift })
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
	libtool_args : Str, List(Str) -> List(Str)
	libtool_args = |output, objects| ["-static", "-D", "-o", output].concat(objects.sort_with(Build.compare))

	## The files whose contents make up the host: its Swift sources and the
	## committed glue header, and this build recipe.
	host_inputs : List(Str) -> List(Str)
	host_inputs = |swift_sources| swift_sources.append("host/roc_swift_abi.h").sort_with(Build.compare).concat(["scripts/build.roc", "scripts/src/Build.roc", "scripts/src/HostSources.roc"])

	## The text a target's host fingerprint is the SHA-256 of: a version, the
	## target, the Swift compiler and Xcode that build it, the swiftc
	## arguments, and each input's digest. A host whose recorded fingerprint
	## matches is reused. `swiftc --version`'s `Target:` line names the
	## machine's default target, which the explicit `-target` overrides, so
	## it is left out: the same host has the same fingerprint built on
	## either architecture.
	host_fingerprint_text : { target : HostTarget, swiftc : Str, xcode : Str, files : List({ path : Str, sha256 : Str }) } -> Str
	host_fingerprint_text = |{ target, swiftc, xcode, files }| {
		swift = swiftc.trim().split_on("\n").drop_if(|line| line.starts_with("Target:"))
		lines =
			["roc-native-macos host v2", "target ${target.swift}", "swiftc ${Str.join_with(swift, " / ")}", "xcode ${Str.join_with(xcode.trim().split_on("\n"), " / ")}", "args ${Str.join_with(Build.swiftc_args(target, []), " ")}"]
				.concat(files.map(|file| "${file.sha256}  ${file.path}"))
		"${Str.join_with(lines, "\n")}\n"
	}

	## The text the platform's host fingerprint is the SHA-256 of: each
	## target's fingerprint (CI's cache key for every `libhost.a`).
	hosts_fingerprint_text : List((HostTarget, Str)) -> Str
	hosts_fingerprint_text = |found| Str.join_with(found.map(|(target, fingerprint)| "${fingerprint}  ${target.roc}\n"), "")

	## The files `glue/SwiftGlue.roc` writes into `host/`, which are committed.
	glue_files : List(Str)
	glue_files = ["roc_swift_abi.h", "RocGlue.swift"]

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
			"<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>",
			"<key>CFBundleShortVersionString</key><string>${meta.version}</string>",
			"<key>CFBundleVersion</key><string>${meta.build}</string>",
			"<key>NSPrincipalClass</key><string>NSApplication</string>",
			"<key>NSHighResolutionCapable</key><true/>",
			"<key>LSMinimumSystemVersion</key><string>${meta.minimum_macos}</string>",
		]
		icon_line = if (icon) ["<key>CFBundleIconFile</key><string>AppIcon</string>"] else []
		optional = [("NSHumanReadableCopyright", meta.copyright), ("LSApplicationCategoryType", meta.category)]
			.keep_if(|(_, value)| !value.is_empty())
			.map(|(key, value)| "<key>${key}</key><string>${Build.plist_text(value)}</string>")
		"${Str.join_with(lines.concat(optional).concat(icon_line).concat(["</dict>", "</plist>"]), "\n")}\n"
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

expect Build.options([]) == Ok({ command: All, link_inputs: "" })
expect Build.options(["--", "--platform"]) == Ok({ command: Platform, link_inputs: "" })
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
	Build.swiftc_args(x64, ["host/window/menu/Menu.swift", "host/app/App.swift"]).take_last(2) == ["../../host/app/App.swift", "../../host/window/menu/Menu.swift"]
		and Build.swiftc_args(x64, []).take_first(2) == ["-target", "x86_64-apple-macos15.0"]
		and Build.swiftc_args(x64, []).contains("-disable-autolink-frameworks")
		and Build.swiftc_args(x64, []).contains("-disable-force-load-symbols")

expect Build.libtool_args("/x/libhost.a", ["Views.o", "App.o"]) == ["-static", "-D", "-o", "/x/libhost.a", "App.o", "Views.o"]

## Fingerprint inputs include each nested source under its full path.
expect Build.host_inputs(["host/window/menu/Menu.swift", "host/app/App.swift"]) == ["host/app/App.swift", "host/roc_swift_abi.h", "host/window/menu/Menu.swift", "scripts/build.roc", "scripts/src/Build.roc", "scripts/src/HostSources.roc"]

## The machine's default target is not part of the fingerprint: the
## explicit one is.
expect {
	text = Build.host_fingerprint_text({ target: x64, swiftc: "Apple Swift 6.2\nTarget: arm64-apple-macosx15.0\n", xcode: "Xcode 26.3\nBuild version 17C529\n", files: [{ path: "host/A.swift", sha256: "aa" }] })
	on_intel = Build.host_fingerprint_text({ target: x64, swiftc: "Apple Swift 6.2\nTarget: x86_64-apple-macosx15.0\n", xcode: "Xcode 26.3\nBuild version 17C529\n", files: [{ path: "host/A.swift", sha256: "aa" }] })
	text.starts_with("roc-native-macos host v2\ntarget x86_64-apple-macos15.0\nswiftc Apple Swift 6.2\nxcode Xcode 26.3 / Build version 17C529\nargs -target x86_64-apple-macos15.0 -O ")
		and text.ends_with("\naa  host/A.swift\n")
		and text == on_intel
}

expect Build.hosts_fingerprint_text([(x64, "ab"), ({ ..x64, roc: "arm64mac" }, "cd")]) == "ab  x64mac\ncd  arm64mac\n"
expect Build.info_plist(Meta.resolve({ ..Meta.none, id: "dev.roc.native.counter" }, "counter"), "counter", Bool.False).contains("<key>LSMinimumSystemVersion</key><string>15.0</string>\n")

expect Build.info_plist(Meta.resolve({ ..Meta.none, id: "dev.roc.native.counter" }, "counter"), "counter", Bool.False).contains("<key>CFBundleIdentifier</key><string>dev.roc.native.counter</string>\n") and !Build.info_plist(Meta.resolve({ ..Meta.none, id: "dev.roc.native.counter" }, "counter"), "counter", Bool.False).contains("CFBundleIconFile")
expect Build.info_plist(Meta.resolve(Meta.none, "about"), "about", Bool.True).contains("<key>CFBundleIconFile</key><string>AppIcon</string>\n</dict>\n</plist>\n")

expect Build.swiftc_args(x64, []).contains("-fno-objc-msgsend-selector-stubs")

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

pin : Build.Toolchain
pin = { application: "Xcode_26.3.app", version: "26.3", build: "17C529", swift: "6.2.4" }

newer : Build.Found
newer = { version: "26.6", build: "17F42", swift: "6.3.3" }

## The pinned toolchain builds; another fails with what to do, unless
## ROC_HOST_TOOLCHAIN is `any`; any other value of it fails.
expect Build.toolchain_check(pin, Build.pinned(pin), "") == Ok(Pinned)
expect Build.toolchain_check(pin, newer, "any") == Ok(Differs("Xcode 26.6 (17F42, Swift 6.3.3)"))
expect
	match Build.toolchain_check(pin, newer, "") {
		Err(message) => message.starts_with("This checkout builds its host with Xcode 26.3 (17C529, Swift 6.2.4), but this Mac has Xcode 26.6 (17F42, Swift 6.3.3): install Xcode 26.3 and select it with `sudo xcode-select -s /Applications/Xcode_26.3.app`") and message.contains("ROC_HOST_TOOLCHAIN=any")
		Ok(_) => Bool.False
	}
expect Build.toolchain_check(pin, { version: "26.3", build: "17C529", swift: "6.3" }, "").is_err()
expect Build.toolchain_check(pin, newer, "yes").is_err()

## The runner defaults to all cases and accepts only one selection.
expect Build.parse_mode([]) == Ok(RunAll) and Build.parse_mode(["--list"]) == Ok(ListOnly)

## Filter and replay keep their arguments intact.
expect Build.parse_mode(["--filter", "ReaderTests"]) == Ok(Filter("ReaderTests")) and Build.parse_mode(["--traces", "build/traces"]) == Ok(TraceDir("build/traces"))

## Missing operands cannot silently select all cases.
expect Build.parse_mode(["--filter"]) == Err(MissingFilter) and Build.parse_mode(["--traces"]) == Err(MissingTraceDir) and Build.parse_mode(["--filter", "--list"]) == Err(MissingFilter)

## Unknown flags, positional arguments and extra selectors are rejected.
expect Build.parse_mode(["--unknown"]) == Err(UnknownFlag("--unknown")) and Build.parse_mode(["--list", "extra"]) == Err(UnexpectedArg("extra")) and Build.parse_mode(["--filter", "a", "b"]) == Err(UnexpectedArg("b"))

## The shipped main stays out of the test executable and all other sources are sorted.
expect Build.host_test_args({ target: x64, host_sources: ["host/Z.swift", "host/app/Main.swift", "host/A.swift"], test_sources: ["host/tests/Runner.swift", "build/host-tests/plain/Cases.swift"], sanitizer: Plain }) == ["-target", "x86_64-apple-macos15.0", "-Onone", "-g", "-whole-module-optimization", "-parse-as-library", "-import-objc-header", "host/tests/EngineStub.h", "-D", "HOST_TEST", "-o", "build/host-tests/plain/runner", "build/host-tests/plain/engine_stub.o", "build/host-tests/plain/Cases.swift", "host/A.swift", "host/Z.swift", "host/tests/Runner.swift"]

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
expect Build.host_test_build(Thread) == { dir: "build/host-tests/tsan", swift_flags: ["-sanitize=thread"], clang_flags: ["-fsanitize=thread"], runtime: [("TSAN_OPTIONS", "halt_on_error=1")] }
expect Build.host_test_build(Address) == { dir: "build/host-tests/asan", swift_flags: ["-sanitize=address"], clang_flags: ["-fsanitize=address"], runtime: [("ASAN_OPTIONS", "abort_on_error=1")] }
expect {
	thread_args = Build.host_test_args({ target: x64, host_sources: [], test_sources: [], sanitizer: Thread })
	address_args = Build.host_test_args({ target: x64, host_sources: [], test_sources: [], sanitizer: Address })
	["-sanitize=thread", "-Xcc", "-fsanitize=thread"].all(|flag| thread_args.contains(flag))
		and ["-sanitize=address", "-Xcc", "-fsanitize=address"].all(|flag| address_args.contains(flag))
}

## Registry generation is deterministic and registers every suite exactly once.
expect {
	sorted = Build.cases_swift(["ATests", "BTests"])
	sorted == Build.cases_swift(["BTests", "ATests"]) and (sorted ?? "").contains("        cases.append(contentsOf: ATests.cases)\n        cases.append(contentsOf: BTests.cases)\n")
}

## Duplicate suite names are errors even if separated by other names.
expect Build.cases_swift(["ATests", "BTests", "ATests"]) == Err(DuplicateSuiteName("ATests"))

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
