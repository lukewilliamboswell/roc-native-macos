#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
	tool: "../cli/development.roc",
}

import cli.Cmd
import cli.Env
import cli.Monotonic
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import tool.VariantFiles
import src/BuildProfile
import src/Build
import src/Facade
import src/HostModules
import src/HostRecord
import src/HostSources
import src/Jobs
import src/Icon
import src/ZigBuild
import src/Meta
import src/Programs
import src/Files
import src/Repo
import src/LinkInputs
import src/SwiftRecords
import src/Tar

## The `build` task: the platform's native inputs, examples and fixture apps.
##
##     blueprint run build                         # the host, the linker inputs, examples and fixture apps
##     blueprint run build -- counter todos        # the named examples (after the platform is built)
##     blueprint run build -- --platform           # the platform only: the host and the linker inputs
##     blueprint run build -- --platform --native  # the same with only this Mac's host, for work in progress: only what changed is compiled
##     blueprint run build -- --link-inputs DIR    # with a candidate from `link-inputs -- build DIR`
##     blueprint run build -- glue                 # regenerate the committed glue in host/
##     blueprint run build -- glue --check         # require the committed glue to be what roc generates
##     blueprint run build -- engine               # regenerate the engine facades in platform/
##     blueprint run build -- engine --check       # require the committed facades to be what the engine package gives
##     blueprint run build -- host --fingerprint   # print the hosts' fingerprint (CI's cache key)
##     blueprint run build -- host --reproduce     # build each host twice and require identical bytes
##
## The host: Swift sources under `host/`, the runtime in `host/zig/` and
## their shared `host/bridging.h`, compiled module by module
## (`HostModules.host`) for each target
## (`Build.host_targets`: `arm64mac` and `x64mac`, with an explicit Swift
## `-target`, so either Mac cross-compiles both) object by object under
## `build/host-<target>` and archived by `libtool -static -D` into
## `platform/targets/<target>/libhost.a`. Each is reproducible, so each is
## fingerprinted: its target, its sources, the glue header, this recipe,
## swiftc and Xcode. A `libhost.a` whose recorded `libhost.fingerprint`
## matches is reused, not recompiled.
##
## The linker inputs: the macOS TAPI stubs `platform/targets/macos-sysroot`,
## from the release `link-inputs.lock.json` selects (downloaded once into
## `build/link-inputs-cache`, and verified by size and SHA-256 on every
## use), or from a candidate directory. A lock whose input fingerprint is not
## this checkout's fails: a changed catalog or producer is a new release
## (`link-inputs.yml`, then `publish-link-inputs.yml`). Until the first
## release there is no lock, and the stubs are generated from the catalog.
## Then the host's unresolved references are audited against the catalog: a
## reference the catalog does not own fails the build. So are the system
## imports of the package compiler's run shims, the archives `roc main.roc`
## links the host with (carved out of the compiler, where they are embedded,
## into `build/run-shims`): one the catalog does not own, or owns without
## listing it in `run_shim`, fails the build too.
##
## An example or fixture app: `roc build`, then the display-named bundle beside
## the binary, with its `assets/` under `Contents/Resources/assets` and its
## PNG or ICNS app icon. The package compiler is `$ROC`, by default `roc` on PATH.
main! : List(OsStr) => Try({}, _)
main! = |raw_args| {
	options = match Build.options(raw_args.map(OsStr.display)) {
		Ok(found) => found
		Err(Usage) => {
			warn!(Build.usage)
			return Err(Exit(2))
		}
	}
	roc = env!("ROC", "roc")
	result = match options.command {
		All => everything!(roc, options.link_inputs)
		Platform => platform!(roc, options.link_inputs, Build.host_targets, Clean)
		NativePlatform => {
			machine = (Cmd.new("uname").args(["-m"]).capture!() ?? "").trim()
			platform!(roc, options.link_inputs, Build.native_targets(machine), Development)
		}
		Examples(names) => build_apps!(roc, names.map(|name| ("examples", name)))
		Glue => glue!(roc, Bool.False)
		GlueCheck => glue!(roc, Bool.True)
		Engine => engine!(Bool.False)
		EngineCheck => engine!(Bool.True)
		Host => host!(Build.host_targets, Clean).map_ok(|_| {})
		HostFingerprint => print_fingerprint!()
		HostReproduce => reproduce!()
	}
	match result {
		Ok({}) => Ok({})
		Err(problem) => {
			warn!("build: ${problem}")
			Err(Exit(1))
		}
	}
}

## The platform, then every example.
everything! : Str, Str => Try({}, Str)
everything! = |roc, candidate| {
	platform!(roc, candidate, Build.host_targets, Clean)?
	var $apps = []
	for parent in ["examples", Repo.fixture_apps] {
		for name in list!(parent)? {
			if Path.exists!(Path.utf8("${parent}/${name}/${example_entry}")) ?? Bool.False {
				$apps = $apps.append((parent, name))
			}
		}
	}
	build_apps!(roc, $apps)
}

## The hosts' fingerprint, over every target's, also as the step output
## `fingerprint` when the build runs in a workflow (the host job's cache key
## for every `libhost.a`).
print_fingerprint! : () => Try({}, Str)
print_fingerprint! = || {
	sources = swift_sources!()?
	{ version, .. } = ZigBuild.check!(env!("ROC_HOST_TOOLCHAIN", ""))?
	var $each = []
	for target in Build.host_targets {
		$each = $each.append((target, host_fingerprint!(target, sources, version)?))
	}
	write!("build/hosts-fingerprint.txt", Build.hosts_fingerprint_text($each))?
	found = sha256!("build/hosts-fingerprint.txt")?
	note!(found)
	output = env!("GITHUB_OUTPUT", "")
	if output.is_empty() {
		Ok({})
	} else {
		before = Path.read_utf8!(Path.utf8(output)) ?? ""
		Path.write_utf8!(Path.utf8(output), "${before}fingerprint=${found}\n").map_err(|error| "could not write GITHUB_OUTPUT: ${Str.inspect(error)}")
	}
}

## The host, the linker inputs, and the audit of the host and of the
## compiler's run shims against them.
platform! : Str, Str, List(Build.HostTarget), HostBuild => Try({}, Str)
platform! = |roc, candidate, hosts, mode| {
	engine_checkout!()?
	zig_note = host!(hosts, mode)?
	link_inputs!(candidate)?
	audit!(roc, zig_note, hosts, mode)
}

## The sorted Swift sources of the host, relative to the checkout.
swift_sources! : () => Try(List(Str), Str)
swift_sources! = || {
	sources = HostSources.collect!("host", ["host/tests", "host/zig"])?
	match Build.shared_names(sources) {
		[] => Ok(sources)
		[collision, ..] => {
			paths = Str.join_with(collision.paths.map(Str.inspect), ", ")
			Err("Every host Swift source needs a unique file name, but ${paths} match ${Str.inspect(collision.name)} when ASCII case is ignored.")
		}
	}
}

host_fingerprint! : Build.HostTarget, List(Str), Str => Try(Str, Str)
host_fingerprint! = |target, sources, zig| {
	paths = Build.host_inputs(sources, HostSources.zig!()?, HostSources.headers!()?)
	digests = Files.digests!(paths)?
	var $files = []
	for path in paths {
		$files = $files.append({ path, sha256: digests.get(path) ? |_| "${path} has no digest" })
	}
	text = Build.host_fingerprint_text({ target, zig, allow_warnings: allow_warnings!(), swiftc: capture!("swiftc", ["--version"])?, xcode: capture!("xcodebuild", ["-version"])?, files: $files })
	path = "build/host-fingerprint-${target.roc}.txt"
	write!(path, text)?
	sha256!(path)
}

## This Mac's Xcode and Swift against the pin, `Build.toolchain_pin_path`:
## `Pinned`, or `Differs(found)` when `ROC_HOST_TOOLCHAIN=any` allows another;
## any other difference fails, before `swiftc` runs.
toolchain! : () => Try([Pinned, Differs(Str)], Str)
toolchain! = || {
	pin = pin!()?
	xcodebuild = capture!("xcodebuild", ["-version"]) ?? ""
	swiftc = capture!("swiftc", ["--version"]) ?? ""
	Build.toolchain_check(pin, Build.toolchain_found(xcodebuild, swiftc), env!("ROC_HOST_TOOLCHAIN", ""))
}

## The pinned toolchain.
pin! : () => Try(Build.Toolchain, Str)
pin! = || Build.toolchain_pin(read!(Build.toolchain_pin_path)?).map_err(|NoPin(input)| "${Build.toolchain_pin_path} gives no default for its `${input}` input, which pins the host's toolchain")

## Fail on a toolchain other than the pinned one, or say that
## `ROC_HOST_TOOLCHAIN=any` allows it.
require_toolchain! : () => Try({}, Str)
require_toolchain! = || {
	match toolchain!()? {
		Pinned => {}
		Differs(found) => warn!("build: ROC_HOST_TOOLCHAIN=any: building the host with ${found}, not the Xcode ${Build.toolchain_pin_path} pins")
	}
	Ok({})
}

## Only the explicit toolchain override allows compiler warnings.
allow_warnings! : () => Bool
allow_warnings! = || env!("ROC_HOST_TOOLCHAIN", "") == "any"

## The core module may import only what runs without AppKit. The compiler
## holds every other boundary, because a module sees only its imports.
check_core! : List(Str) => Try({}, Str)
check_core! = |sources| {
	for path in sources.keep_if(|source| HostModules.owner(HostModules.host, source) == "HostCore") {
		Build.core_import_check(path, read!(path)?)?
	}
	Ok({})
}

## `Clean` empties the objects first. `Separate` also builds the worker
## runtime with its own caches, to compare two hosts. `Development` compiles
## what changed.
HostBuild : [Clean, Separate, Development]

## Build each target's host unless its recorded fingerprint is this
## checkout's. A development build marks its fingerprint, and accepts a
## host that was compiled from clean.
host! : List(Build.HostTarget), HostBuild => Try(Str, Str)
host! = |hosts, mode| {
	sources = swift_sources!()?
	require_toolchain!()?
	check_core!(sources)?
	{ version, audit_note } = ZigBuild.check!(env!("ROC_HOST_TOOLCHAIN", ""))?
	for target in hosts {
		fingerprint = host_fingerprint!(target, sources, version)?
		library = "platform/${Build.host_library(target)}"
		record = "platform/${Build.host_fingerprint_file(target)}"
		found = HostRecord.read!({ library, record })
		development = Build.development_fingerprint(fingerprint)
		current = Build.accepts_host({ found, fingerprint, development: mode == Development })
		if current {
			note!("build: ${library} is current (host fingerprint ${fingerprint})")
			copies!(target)?
		} else {
			dir = if (mode == Development) Build.development_dir(target) else Build.objects_dir(target)
			made = if (mode == Development) development else fingerprint
			# The record speaks for the copies too.
			HostRecord.replace!(
				record,
				made,
				|| {
					compile!(target, sources, dir, library, mode)?
					copies!(target)
				},
			)?
			note!("build: ${library}, host fingerprint ${made}")
		}
	}
	Ok(audit_note)
}

## Copy a target's host to the other Roc targets that link it (`also`).
copies! : Build.HostTarget => Try({}, Str)
copies! = |target| {
	library = "platform/${Build.host_library(target)}"
	for other in target.also {
		copy = "platform/targets/${other}/libhost.a"
		Path.create_all!(Path.utf8("platform/targets/${other}")) ? |error| "could not create platform/targets/${other}: ${Str.inspect(error)}"
		Path.copy!(Path.utf8(library), Path.utf8(copy)) ? |error| "could not copy ${library} to ${copy}: ${Str.inspect(error)}"
		note!("build: ${copy}, a copy of ${library}")
	}
	Ok({})
}

## Compile a target's host modules in `dir` (two levels below the checkout)
## and archive their objects into `library`.
compile! : Build.HostTarget, List(Str), Str, Str, HostBuild => Try({}, Str)
compile! = |target, sources, dir, library, mode| {
	root = cwd!()?
	groups = HostModules.groups(HostModules.host, sources)
	warnings = allow_warnings!()
	added = if (mode == Development) Build.development_flags else []
	compiles = groups.map(|group| { group, args: added.concat(Build.swiftc_args(target, group, warnings)) })
	match mode {
		Clean | Separate => fresh!(dir)?
		Development => SwiftRecords.keep!(dir, compiles, { headers: HostSources.headers!()?, facts: [capture!("swiftc", ["--version"])?, capture!("xcodebuild", ["-version"])?, "checkout ${root}"] })?
	}
	parent = Str.join_with(library.split_on("/").drop_last(1), "/")
	for path in HostModules.directories(dir, groups).append(parent) {
		Path.create_all!(Path.utf8(path)) ? |error| "could not create ${path}: ${Str.inspect(error)}"
	}
	for path in sources {
		source = read!(path)?
		Build.host_task_check(path, source)?
		Build.defined_for_zig(path, source)?
	}
	# Each source has its own object, so the number of jobs changes only the
	# time and stays out of the host's fingerprint.
	jobs = "-j${Jobs.machine!().swift.to_str()}"
	# Without batches the driver starts a compiler for each source, and each
	# one loads AppKit again.
	flags = if (mode == Development) [jobs, "-incremental", "-enable-batch-mode"] else [jobs]
	for { group, args } in compiles {
		write!(HostModules.map_file(dir, group), HostModules.output_map(".", "../../", group))?
		step!(Cmd.new("swiftc").args(flags.concat(args).map(OsStr.from_str)).cwd(Path.utf8(dir)), "swiftc -target ${target.swift} (${group.name}, into ${dir})")?
	}
	var $made = []
	for group in groups {
		$made = $made.concat(list!("${dir}/${group.name}")?.keep_if(|name| name.ends_with(".o")))
	}
	Build.archive_members($made, sources.len(), dir)?
	objects = HostModules.objects(".", groups)
	swift_imports = capture!("nm", ["-A", "-u", "-j"].concat(HostModules.objects(dir, groups)))?
	Build.park_check(swift_imports.split_on("\n"), Build.beneath_roc)?
	runtime = match mode {
		Clean | Development => ZigBuild.library!(target, Plain)?
		Separate => ZigBuild.private!(target, dir)?
	}
	runtime_imports = capture!("nm", ["-A", "-u", "-j", runtime])?.split_on("\n")
	Build.park_check(runtime_imports, [])?
	shared = HostModules.import_problems(HostModules.host, swift_imports.split_on("\n").concat(runtime_imports)).concat(HostModules.runtime_problems(capture!("nm", ["-A", "-U", "-j", runtime])?.split_on("\n")))
	if !shared.is_empty() {
		return Err(Str.join_with(shared, "\n"))
	}
	# It warns about the member without the symbol. An empty answer fails the check below.
	disassembled! = |symbol| Cmd.new("objdump").args(["--disassemble-symbols=${symbol}", runtime].map(OsStr.from_str)).stderr(Null).capture!().map_err(|error| "objdump failed for ${symbol} in ${runtime}: ${Str.inspect(error)}")
	Build.signal_order(target, { raise: disassembled!("_zl_signal_raise")?, clear: disassembled!("_zl_signal_clear")? })?
	step!(Cmd.new("libtool").args(Build.libtool_args("${root}/${library}", objects, "${root}/${runtime}").map(OsStr.from_str)).cwd(Path.utf8(dir)).env("ZERO_AR_DATE", "1"), "libtool -static -D (${objects.len().to_str()} Swift objects and libzl.a)")?
	archive = Path.utf8(library)
	bytes = Path.read_bytes!(archive) ? |error| "could not read ${library}: ${Str.inspect(error)}"
	host = Build.host_section(bytes)?
	if host.objects != objects.len() + Build.zig_members.len() {
		return Err("${library} has ${host.objects.to_str()} objects for ${objects.len().to_str()} Swift objects and libzl.a.")
	}
	Path.write_bytes!(archive, host.bytes).map_err(|error| "could not write ${library}: ${Str.inspect(error)}")
}

## Build each target's host twice, in two directories, require the same
## bytes, and install the first as the platform's host with its fingerprint.
reproduce! : () => Try({}, Str)
reproduce! = || {
	sources = swift_sources!()?
	require_toolchain!()?
	check_core!(sources)?
	{ version, .. } = ZigBuild.check!(env!("ROC_HOST_TOOLCHAIN", ""))?
	for target in Build.host_targets {
		fingerprint = host_fingerprint!(target, sources, version)?
		first_path = "build/host-${target.roc}-first.a"
		second_path = "build/host-${target.roc}-second.a"
		compile!(target, sources, Build.objects_dir(target), first_path, Separate)?
		compile!(target, sources, "build/again-${target.roc}", second_path, Separate)?
		first = sha256!(first_path)?
		second = sha256!(second_path)?
		if first != second {
			return Err("two builds of the ${target.roc} host differ: ${first} and ${second}")
		}
		library = "platform/${Build.host_library(target)}"
		HostRecord.replace!(
			"platform/${Build.host_fingerprint_file(target)}",
			fingerprint,
			|| {
				Path.create_all!(Path.utf8("platform/targets/${target.roc}")) ? |error| "could not create platform/targets/${target.roc}: ${Str.inspect(error)}"
				Path.copy!(Path.utf8(first_path), Path.utf8(library)) ? |error| "could not install ${library}: ${Str.inspect(error)}"
				copies!(target)
			},
		)?
		note!("build: the ${target.roc} host is reproducible: both builds are sha256 ${first}; installed as ${library}, host fingerprint ${fingerprint}")
	}
	Ok({})
}

## Install the linker inputs into `platform/targets/macos-sysroot`: from a
## candidate directory, the lock's release, or before any release, the
## catalog.
link_inputs! : Str => Try({}, Str)
link_inputs! = |candidate| {
	fingerprint = link_fingerprint!()?
	archive = if !candidate.is_empty() {
		manifest_text = read!("${candidate}/${LinkInputs.manifest_name}")?
		parsed : Try(LinkInputs.Manifest, _)
		parsed = Json.parse(manifest_text)
		manifest = parsed ? |error| "${candidate}/${LinkInputs.manifest_name} is not a manifest: ${Str.inspect(error)}"
		LinkInputs.current(manifest.source.input_fingerprint, fingerprint) ? |Stale(why)| "the candidate in ${candidate} is not built from this checkout: ${why}"
		verified!("${candidate}/${LinkInputs.archive_name}", manifest.assets.macos)?
	} else if Path.exists!(Path.utf8(LinkInputs.lock_path)) ?? Bool.False {
		locked!(fingerprint)?
	} else {
		note!("build: no ${LinkInputs.lock_path} yet, so the stubs are generated from host/interfaces.json (until the first linker-input release)")
		generated!()?
	}
	install!(archive)
}

## The lock's archive, from the cache or its release, verified.
locked! : Str => Try(List(U8), Str)
locked! = |fingerprint| {
	text = read!(LinkInputs.lock_path)?
	parsed : Try(LinkInputs.Lock, _)
	parsed = Json.parse(text)
	lock = parsed ? |error| "${LinkInputs.lock_path} is not a lock: ${Str.inspect(error)}"
	targets_text = LinkInputs.object_at(text, "targets") ? |_| "${LinkInputs.lock_path} has no targets"
	targets_parsed : Try(LinkInputs.Targets, _)
	targets_parsed = Json.parse(targets_text)
	asset = (targets_parsed ? |_| "${LinkInputs.lock_path} has no ${LinkInputs.asset_key} target").macos
	match LinkInputs.current(lock.source.input_fingerprint, fingerprint) {
		Ok({}) => {}
		Err(Stale(why)) => return Err("${LinkInputs.lock_path} selects linker inputs for other sources (${why}). A change to the catalog or its producer is a new release: push it in a pull request, then dispatch publish-link-inputs.yml from main with its number, which commits the new lock")
	}
	cached = "build/link-inputs-cache/${asset.sha256}.tar"
	match verified!(cached, asset) {
		Ok(bytes) => Ok(bytes)
		Err(_) => {
			url = LinkInputs.download_url(lock, asset)
			download = "build/link-inputs-cache/download.tar"
			Path.create_all!(Path.utf8("build/link-inputs-cache")) ? |error| "could not create build/link-inputs-cache: ${Str.inspect(error)}"
			step!(Cmd.new("curl").args(["-fsSL", "--retry", "3", "-o", download, url].map(OsStr.from_str)), "curl ${url}")?
			bytes = verified!(download, asset)?
			Path.rename!(Path.utf8(download), Path.utf8(cached)) ? |error| "could not keep ${cached}: ${Str.inspect(error)}"
			Ok(bytes)
		}
	}
}

## A file's bytes, if its size and SHA-256 are the asset's.
verified! : Str, LinkInputs.Asset => Try(List(U8), Str)
verified! = |path, asset| {
	bytes = Path.read_bytes!(Path.utf8(path)) ? |_| "${path} is missing"
	if bytes.len() != asset.size {
		return Err("${path} is ${bytes.len().to_str()} bytes, not ${asset.size.to_str()}")
	}
	digest = sha256!(path)?
	if digest != asset.sha256 {
		return Err("${path} has sha256 ${digest}, not ${asset.sha256}")
	}
	Ok(bytes)
}

## The archive `link_inputs.roc build` would write, generated here.
generated! : () => Try(List(U8), Str)
generated! = || {
	dir = "build/link-inputs-bootstrap"
	step!(Cmd.new("roc-stable").args(["scripts/link_inputs.roc", "--", "build", dir].map(OsStr.from_str)), "scripts/link_inputs.roc -- build ${dir}")?
	Path.read_bytes!(Path.utf8("${dir}/${LinkInputs.archive_name}")).map_err(|error| "could not read the generated archive: ${Str.inspect(error)}")
}

## Unpack the archive's `macos-sysroot/` into `platform/targets/macos-sysroot`.
install! : List(U8) => Try({}, Str)
install! = |archive| {
	entries = Tar.read(archive) ? |Malformed(why)| "the linker-input archive is malformed: ${why}"
	sysroot = "platform/targets/macos-sysroot"
	fresh!(sysroot)?
	prefix = "${LinkInputs.sysroot_dir}/"
	stubs = entries.keep_if(|entry| entry.path.starts_with(prefix))
	if stubs.is_empty() {
		return Err("the linker-input archive holds no ${prefix} files")
	}
	for entry in stubs {
		path = "${sysroot}/${entry.path.drop_prefix(prefix)}"
		parent = Str.join_with(path.split_on("/").drop_last(1), "/")
		Path.create_all!(Path.utf8(parent)) ? |error| "could not create ${parent}: ${Str.inspect(error)}"
		Path.write_bytes!(Path.utf8(path), entry.bytes) ? |error| "could not write ${path}: ${Str.inspect(error)}"
	}
	note!("build: ${sysroot}, ${stubs.len().to_str()} interfaces")
	Ok({})
}

## Each target's host's unresolved references against what the catalog
## exports for that target, then the system imports of the compiler's run
## shims against what it exports for the compiler's own. Reading the shims out
## of the compiler is slow, and only `roc main.roc` links them, so a
## development build leaves them out.
audit! : Str, Str, List(Build.HostTarget), HostBuild => Try({}, Str)
audit! = |roc, zig_note, hosts, mode| {
	text = read!("host/interfaces.json")?
	parsed : Try(LinkInputs.Catalog, _)
	parsed = Json.parse(text)
	catalog = parsed ? |error| "host/interfaces.json is not a schema 3 catalog: ${Str.inspect(error)}"
	owners = LinkInputs.check(catalog) ? |problem| "host/interfaces.json: ${problem}"
	# Noted only when no target's host references it.
	var $unused = owners.map(|(name, _)| name)
	for target in hosts {
		library = "platform/${Build.host_library(target)}"
		undefined = capture!("nm", ["-u", library])?.split_on("\n")
		defined = capture!("nm", ["-gUj", library])?.split_on("\n")
		exported = LinkInputs.exported(catalog, target.tapi)
		result = LinkInputs.audit({ undefined, defined, owners: exported, run_shim: catalog.run_shim.symbols })
		if !result.missing.is_empty() {
			# Name any compiler overrides used for this build.
			note = match toolchain!() {
				Ok(Differs(found)) => Build.toolchain_audit_note(pin!()?, found)
				_ => ""
			}
			return Err("${target.roc}: ${LinkInputs.missing_message(result.missing)}${note}${zig_note}")
		}
		note!("build: the ${target.roc} host references only symbols the catalog exports for ${target.tapi} (${exported.len().to_str()} symbols)")
		here = LinkInputs.audit({ undefined, defined, owners, run_shim: catalog.run_shim.symbols }).unused
		$unused = $unused.keep_if(|name| here.contains(name))
	}
	if !$unused.is_empty() {
		warn!(LinkInputs.unused_message($unused.sort_with(LinkInputs.compare)))
	}
	if (mode == Development) Ok({}) else shim_audit!(roc, catalog, catalog.run_shim.symbols)
}

## The run shims embedded in the compiler `roc`, carved out into
## `build/run-shims` and their imports (`nm -u` less `nm -gUj`) audited
## against what the catalog exports for the compiler's own architecture,
## which is the shims' (an Intel `roc`'s run mode links the `x64mac` host):
## `roc main.roc` links the host with one of them.
shim_audit! : Str, LinkInputs.Catalog, List(Str) => Try({}, Str)
shim_audit! = |roc, catalog, run_shim| {
	compiler = capture!("which", [roc])?.trim()
	version = capture!(compiler, ["version"])?.trim()
	bytes = Path.read_bytes!(Path.utf8(compiler)) ? |error| "could not read ${compiler}: ${Str.inspect(error)}"
	target = LinkInputs.macho_target(bytes) ? |_| "${compiler} is not a 64-bit Mach-O program for Apple silicon or Intel, so its run shims cannot be audited"
	owners = LinkInputs.exported(catalog, target)
	fresh!("build/run-shims")?
	var $names = []
	var $references = []
	for found in LinkInputs.embedded_archives(bytes) {
		match LinkInputs.run_shim_name(found.members) {
			Ok(name) => {
				path = "build/run-shims/lib${name}.a"
				Path.write_bytes!(Path.utf8(path), bytes.sublist({ start: found.start, len: found.len })) ? |error| "could not write ${path}: ${Str.inspect(error)}"
				undefined = capture!("nm", ["-u", path])?.split_on("\n")
				defined = capture!("nm", ["-gUj", path])?.split_on("\n")
				$names = $names.append(name)
				$references = $references.concat(LinkInputs.references(undefined, defined))
			}
			Err(NotAShim) => {}
		}
	}
	if $names.is_empty() {
		return Err("${compiler} (${version}) embeds no run shim that the audit can find; its run mode cannot be checked")
	}
	result = LinkInputs.shim_audit({ shim_refs: $references, owners, run_shim })
	if !result.stale.is_empty() {
		warn!(LinkInputs.shim_stale_message(version, result.stale))
	}
	if !result.missing.is_empty() {
		return Err(LinkInputs.shim_missing_message(version, result.missing))
	}
	if !result.unlisted.is_empty() {
		return Err(LinkInputs.shim_unlisted_message(version, result.unlisted))
	}
	note!("build: the run shims of ${version} (${Str.join_with($names, ", ")}) import only symbols the catalog exports for ${target}")
	Ok({})
}

## The linker inputs' fingerprint, as `link_inputs.roc fingerprint` prints it.
link_fingerprint! : () => Try(Str, Str)
link_fingerprint! = || {
	printed = capture!("roc-stable", ["scripts/link_inputs.roc", "--", "fingerprint"])?
	Ok(printed.trim())
}

## Regenerate the committed glue, or check that it is current.
glue! : Str, Bool => Try({}, Str)
glue! = |roc, check| {
	out = if (check) "build/glue" else "host"
	if check {
		fresh!(out)?
	}
	step!(Cmd.new(OsStr.from_str(roc)).args(["glue", "glue/SwiftGlue.roc", out, "platform/main.roc"].map(OsStr.from_str)).stdout(Null), "${roc} glue glue/SwiftGlue.roc ${out} platform/main.roc")?
	if !check {
		note!("build: wrote host/${Str.join_with(Build.glue_files, " and host/")}; review the diff, and the host with it")
		return Ok({})
	}
	var $stale = []
	for name in Build.glue_files {
		if Path.read_bytes!(Path.utf8("host/${name}")) ?? [] != Path.read_bytes!(Path.utf8("${out}/${name}")) ?? [1] {
			$stale = $stale.append("host/${name}")
		}
	}
	if $stale.is_empty() {
		note!("build: the committed glue is what ${roc} generates")
		Ok({})
	} else {
		Err("${Str.join_with($stale, " and ")} differ from what glue/SwiftGlue.roc generates with this roc: run `blueprint run build -- glue`, review the diff and change the host to match")
	}
}

## Require the engine that `platform/main.roc` names by a path to be the
## commit in `Facade.engine_commit`. A release's URL holds its own hash.
engine_checkout! : () => Try({}, Str)
engine_checkout! = || {
	url = Facade.package_url(read!("platform/main.roc")?) ? |_| "platform/main.roc names no `engine:` package"
	if url.starts_with("https://") {
		return Ok({})
	}
	dir = url.drop_prefix("../").drop_suffix("/engine/main.roc")
	# Git names this checkout to its hooks in these variables, and they win
	# over `-C`. The engine stage of the check sets them as a hook would.
	ours = ["GIT_DIR", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_WORK_TREE"].map(|name| ["-u", name]).join()
	git! = |args| Cmd.new("env").args(ours.concat(["git", "-C", dir]).concat(args).map(OsStr.from_str)).capture!().map_ok(Str.trim)
	head = git!(["rev-parse", "HEAD"])
	changes = if (head.is_ok()) git!(["status", "--porcelain", "--", "engine"]) ? |_| "git could not list the changes of the engine in ${dir}" else ""
	Facade.checkout({ dir, head, changes })
}

## Regenerate the engine facades, `platform/{Engine,Layout}.roc`,
## from the engine package `platform/main.roc` names (`scripts/src/Facade.roc`),
## or check that the committed ones are current. The package is downloaded
## once into `build/engine-package`; `roc` verifies the same URL's hash
## whenever it builds the platform. A path to a checkout is read in place.
engine! : Bool => Try({}, Str)
engine! = |check| {
	engine_checkout!()?
	url = Facade.package_url(read!("platform/main.roc")?) ? |_| "platform/main.roc names no `engine:` package"
	archive = url.split_on("/").last() ? |_| "${url} names no file"
	cache = "build/engine-package"
	local = !url.starts_with("https://")
	source = if (local) "platform/${url.drop_suffix("/main.roc")}" else "${cache}/${archive.drop_suffix(".tar.zst")}"
	if !local and !(Path.exists!(Path.utf8("${source}/main.roc")) ?? Bool.False) {
		fresh!(source)?
		download = "${cache}/${archive}"
		step!(Cmd.new("curl").args(["-fsSL", "--retry", "3", "-o", download, url].map(OsStr.from_str)), "curl ${url}")?
		step!(Cmd.new("zstd").args(["-q", "-d", "-f", "-o", "${cache}/package.tar", download].map(OsStr.from_str)), "zstd -d ${download}")?
		step!(Cmd.new("tar").args(["-x", "-f", "${cache}/package.tar", "-C", source].map(OsStr.from_str)), "tar -x -C ${source}")?
	}
	var $stale = []
	for name in Facade.modules {
		var $inputs = []
		for entry in Facade.sources(name) {
			root = if (entry.upstream) source else "platform"
			$inputs = $inputs.append({ source: entry, text: read!("${root}/${entry.module_name}.roc")? })
		}
		text = Facade.source_of(name, $inputs, url) ? |error| match error {
			NoBlock(module_name) => "${module_name}.roc has no `${module_name} := [].{` block"
			NoMember({ module_name, member }) => "${module_name}.roc has no facade member `${member}`"
		}
		path = "platform/${name}.roc"
		if check {
			if (Path.read_utf8!(Path.utf8(path)) ?? "") != text {
				$stale = $stale.append(path)
			}
		} else {
			write!(path, text)?
		}
	}
	if !check {
		note!("build: wrote the engine facades in platform/ from ${url}")
		Ok({})
	} else if $stale.is_empty() {
		note!("build: the engine facades are what ${url} gives")
		Ok({})
	} else {
		Err("the engine package gives other facades than ${Str.join_with($stale, " and ")}: run `blueprint run build -- engine` and review the diff")
	}
}

## Build applications from the example and fixture trees. The compiler runs
## for a few at once.
build_apps! : Str, List((Str, Str)) => Try({}, Str)
build_apps! = |roc, apps| {
	engine_checkout!()?
	machine = (Cmd.new("uname").args(["-m"]).capture!() ?? "").trim()
	for target in Build.native_targets(machine) {
		library = "platform/${Build.host_library(target)}"
		if HostRecord.read!({ library, record: "platform/${Build.host_fingerprint_file(target)}" }).is_empty() {
			return Err("${library} is missing, or was left by a build that stopped: run `blueprint run build -- --platform --native` first")
		}
	}
	var $staged = []
	for (parent, name) in apps {
		$staged = $staged.append(stage_app!("${parent}/${name}", name, parent == "examples")?)
	}
	programs = $staged.map(|{ dir, name, .. }| { entry: "${dir}/${example_entry}", output: "${dir}/${name}", flags: BuildProfile.flags(Repo.profile) })
	problems = Programs.apps!(roc, Jobs.machine!().heavy, programs)?
	for { dir, selection, .. } in $staged {
		VariantFiles.verify!(selection) ? |_| "The config selection for ${dir} changed during compilation."
	}
	match problems.first() {
		Ok(problem) => return Err(problem)
		Err(_) => {}
	}
	for ready in $staged {
		bundle_app!(ready)?
	}
	Ok({})
}

## An example's entry, where the tool finds an app's.
example_entry : Str
example_entry = "src/main.roc"

## What an app's bundle needs, checked before its compile starts.
Staged : { dir : Str, name : Str, meta : Meta.Resolved, bundle_dir : Str, assets : Str, has_assets : Bool, icon : List(U8), selection : VariantFiles.Selection }

stage_app! : Str, Str, Bool => Try(Staged, Str)
stage_app! = |dir, project, is_example| {
	name = Repo.app_binary(project)
	path = "${dir}/${Meta.file}"
	fields = if is_example and (Path.exists!(Path.utf8(path)) ? |problem| "could not inspect ${path}: ${Str.inspect(problem)}") {
		Repo.example_metadata(read!(path)?) ? |problem| "${path} has ${problem}"
	} else if is_example and !Repo.scaffold_examples.contains(project) and !Repo.examples_below_bar.contains(project) {
		return Err("${path} is required for an example")
	} else {
		{ ..Meta.none, id: "dev.roc.native.${name}" }
	}
	meta = Meta.resolve(fields, name)
	bundle_dir = "${dir}/${Meta.bundle_name(meta.name)}.app"
	assets = "${dir}/assets"
	has_assets = Path.exists!(Path.utf8(assets)) ? |error| "could not inspect ${assets}: ${Str.inspect(error)}"
	if has_assets and !(Path.is_dir!(Path.utf8(assets)) ? |error| "could not inspect ${assets}: ${Str.inspect(error)}") {
		return Err("${assets} must be a directory")
	}
	icon = app_icon!(assets)?
	replaceable_bundle!(bundle_dir, name)?
	selection = VariantFiles.select_in!(dir, BuildCmd, DefaultVariant) ? |error| "could not select release config for ${dir}: ${Str.inspect(error)}"
	Ok({ dir, name, meta, bundle_dir, assets, has_assets, icon, selection })
}

## One compiled app's bundle.
bundle_app! : Staged => Try({}, Str)
bundle_app! = |{ dir, name, meta, bundle_dir, assets, has_assets, icon, .. }| {
	fresh!(bundle_dir)?
	resources = "${bundle_dir}/Contents/Resources"
	Path.create_all!(Path.utf8("${bundle_dir}/Contents/MacOS")) ? |error| "could not create ${bundle_dir}: ${Str.inspect(error)}"
	Path.create_all!(Path.utf8(resources)) ? |error| "could not create ${resources}: ${Str.inspect(error)}"
	write!("${bundle_dir}/Contents/Info.plist", Build.info_plist(meta, name, !icon.is_empty()))?
	Path.copy!(Path.utf8("${dir}/${name}"), Path.utf8("${bundle_dir}/Contents/MacOS/${name}")) ? |error| "could not copy ${name} into ${bundle_dir}: ${Str.inspect(error)}"
	if has_assets {
		Path.copy_dir!(Path.utf8(assets), Path.utf8("${resources}/assets")) ? |error| "could not copy ${assets}: ${Str.inspect(error)}"
	}
	if !icon.is_empty() {
		path_to_icon = "${resources}/${Icon.bundled}"
		Path.write_bytes!(Path.utf8(path_to_icon), icon) ? |error| "could not write ${path_to_icon}: ${Str.inspect(error)}"
	}
	Ok({})
}

## A metadata-derived bundle name may coincide with an unrelated path.
replaceable_bundle! : Str, Str => Try({}, Str)
replaceable_bundle! = |dir, name| {
	checked = Cmd.new("test").args(["-L", OsStr.from_str(dir)]).run!() ? |error| "could not inspect ${dir}: ${Str.inspect(error)}"
	match checked.status {
		Exited(0) => return Err("refusing to replace the symbolic link ${dir}")
		Exited(1) => {}
		_ => return Err("could not inspect ${dir}: ${Str.inspect(checked.status)}")
	}
	if Path.exists!(Path.utf8(dir)) ? |error| "could not inspect ${dir}: ${Str.inspect(error)}" {
		plist = read!("${dir}/Contents/Info.plist") ?? ""
		if !plist.contains(Build.executable_plist_key(name)) {
			return Err("refusing to replace ${dir} without a bundle plist for ${name}")
		}
	}
	Ok({})
}

## Read an existing icon or wrap a PNG with the same rules as the tool.
app_icon! : Str => Try(List(U8), Str)
app_icon! = |assets| {
	png = "${assets}/${Icon.png}"
	icns = "${assets}/${Icon.icns}"
	has_png = Path.exists!(Path.utf8(png)) ? |error| "could not inspect ${png}: ${Str.inspect(error)}"
	has_icns = Path.exists!(Path.utf8(icns)) ? |error| "could not inspect ${icns}: ${Str.inspect(error)}"
	match (has_png, has_icns) {
		(Bool.True, Bool.True) => Err("keep just one of ${png} and ${icns}")
		(Bool.True, _) => {
			bytes = Path.read_bytes!(Path.utf8(png)) ? |error| "could not read ${png}: ${Str.inspect(error)}"
			Icon.from_png(bytes).map_err(|error| "${png} cannot be used as an app icon: ${Str.inspect(error)}")
		}
		(_, Bool.True) => {
			bytes = Path.read_bytes!(Path.utf8(icns)) ? |error| "could not read ${icns}: ${Str.inspect(error)}"
			if (Icon.is_icns(bytes)) Ok(bytes) else Err("${icns} is not an ICNS file")
		}
		_ => Ok([])
	}
}

## A directory's entry names, sorted.
list! : Str => Try(List(Str), Str)
list! = |dir| {
	entries = Path.list!(Path.utf8(dir)) ? |error| "could not list ${dir}: ${Str.inspect(error)}"
	Ok(entries.keep_oks(|path| Path.filename(path).map_ok(Path.display)).sort_with(Build.compare))
}

sha256! : Str => Try(Str, Str)
sha256! = |path| {
	printed = capture!("shasum", ["-a", "256", path])?
	printed.split_on(" ").first().map_err(|_| "shasum printed nothing for ${path}")
}

cwd! : () => Try(Str, Str)
cwd! = || Env.cwd!().map_ok(|path| path.display()).map_err(|error| "no working directory: ${Str.inspect(error)}")

env! : Str, Str => Str
env! = |name, default| {
	found = Env.var_str!(OsStr.from_str(name)) ?? ""
	if (found.is_empty()) default else found
}

capture! : Str, List(Str) => Try(Str, Str)
capture! = |program, args|
	Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)).capture!().map_err(|error| "${program} ${Str.join_with(args, " ")} failed: ${Str.inspect(error)}")

read! : Str => Try(Str, Str)
read! = |path| Path.read_utf8!(Path.utf8(path)).map_err(|error| "could not read ${path}: ${Str.inspect(error)}")

## Write a file, creating its directory.
write! : Str, Str => Try({}, Str)
write! = |path, text| {
	parent = Str.join_with(path.split_on("/").drop_last(1), "/")
	Path.create_all!(Path.utf8(parent)) ? |error| "could not create ${parent}: ${Str.inspect(error)}"
	Path.write_utf8!(Path.utf8(path), text).map_err(|error| "could not write ${path}: ${Str.inspect(error)}")
}

## Remove a directory and everything in it, then create it empty.
fresh! : Str => Try({}, Str)
fresh! = |dir| {
	if Path.exists!(Path.utf8(dir)) ?? Bool.False {
		Path.delete_all!(Path.utf8(dir)) ? |error| "could not empty ${dir}: ${Str.inspect(error)}"
	}
	Path.create_all!(Path.utf8(dir)).map_err(|error| "could not create ${dir}: ${Str.inspect(error)}")
}

## Run a program with the terminal inherited; it must exit 0.
step! : Cmd.Command, Str => Try({}, Str)
step! = |command, shown| {
	note!("RUN ${shown}")
	started = Monotonic.now!()
	output = command.inherit_stdio().run!() ? |error| "${shown} did not run: ${Str.inspect(error)}"
	match output.status {
		Exited(0) => {
			note!("TIME ${shown}: ${Monotonic.elapsed!(started).to_millis().to_str()} ms")
			Ok({})
		}
		_ => Err("${shown} failed: ${Str.inspect(output.status)}")
	}
}

note! : Str => {}
note! = |line| Stdout.line!(line) ?? {}

warn! : Str => {}
warn! = |line| Stderr.line!(line) ?? {}
