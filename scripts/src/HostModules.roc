## The Swift host as modules: what each holds and how each is compiled.
##
## A module finds only the modules in its `sees`, so the compiler rejects any
## other import, in a warm build as in a clean one.
## Together they are one Swift package, whose modules share declarations
## with `package` access. Nothing in the host is `public` but the C entry
## points.
HostModules := [].{

	## A module's sources are those under its paths. The longest path that
	## matches a source decides, so a module can take one file of a directory.
	## `sees` names the modules that it can import.
	Module : { name : Str, sees : List(Str), paths : List(Str) }

	Group : { name : Str, sees : List(Str), sources : List(Str) }

	package_name : Str
	package_name = "roc-native-macos"

	## The C modules, each found through the directory of its module map. Clang
	## also looks one directory below a search path.
	clang : List({ name : Str, dir : Str })
	clang = [{ name: "RocABI", dir: "host" }, { name: "EngineStub", dir: "host/tests/stub" }]

	is_module_map : Str -> Bool
	is_module_map = |path| path.ends_with(".modulemap") or path.ends_with("/module.map")

	## What is wrong with the module maps on disk. Each has one row in `clang`
	## with the one module that it declares, and none is in a directory where
	## Clang finds it through another's search path.
	module_map_problems : List({ name : Str, dir : Str }), List({ path : Str, source : Str }) -> List(Str)
	module_map_problems = |listed, found| {
		declared = found.map(
			|{ path, source }| {
				words = Str.join_with(source.split_on("\n").map(|line| line.split_on("//").first() ?? ""), " ").replace_each("{", " { ").split_on(" ").map(Str.trim).drop_if(Str.is_empty)
				names = words.map_with_index(|word, index| if (word == "module") words.get(index + 1) ?? "" else "").drop_if(Str.is_empty)
				{ path, names }
			},
		)
		unlisted = declared.drop_if(|{ path, names }| listed.any(|row| path == "${row.dir}/module.modulemap" and names == [row.name])).map(|{ path, names }| "${path} declares ${Str.join_with(names, ", ")}, but HostModules.clang has no such row.")
		missing = listed.drop_if(|row| found.any(|{ path, .. }| path == "${row.dir}/module.modulemap")).map(|row| "HostModules.clang lists ${row.name}, but ${row.dir} has no module.modulemap.")
		parent = |dir| Str.join_with(dir.split_on("/").drop_last(1), "/")
		exposed = listed.keep_if(|row| listed.any(|other| other.dir == parent(row.dir))).map(|row| "Every module that searches ${parent(row.dir)} can also import ${row.name}. Move ${row.dir}/module.modulemap one directory further down.")
		unlisted.concat(missing).concat(exposed)
	}

	## In the order they are compiled. The last four are the services an app
	## asks for with a grant, which nothing below them refers to.
	host : List(Module)
	host = [
		{ name: "HostCore", sees: ["RocABI"], paths: ["host/core/", "host/RocGlueCore.swift", "host/RocGlueWorkers.swift", "host/RocGlueHosted.swift", "host/abi/AllocTally.swift", "host/app/MainActorFIFO.swift"] },
		{ name: "HostObserve", sees: ["RocABI", "HostCore"], paths: ["host/observe/"] },
		{ name: "HostDrawing", sees: ["RocABI", "HostCore", "HostObserve"], paths: ["host/drawing/", "host/audio/AVTiming.swift"] },
		{ name: "RocHost", sees: ["RocABI", "HostCore", "HostObserve", "HostDrawing"], paths: ["host/"] },
		{ name: "HostHttp", sees: HostModules.page, paths: ["host/effects/Http.swift", "host/effects/HttpService.swift"] },
		{ name: "HostWorkers", sees: HostModules.page, paths: ["host/workers/", "host/effects/WorkService.swift"] },
		{ name: "HostAudio", sees: HostModules.page, paths: ["host/audio/", "host/driver/AudioScript.swift"] },
		{ name: "HostNotifications", sees: HostModules.page, paths: ["host/notifications/", "host/driver/NotificationScript.swift"] },
	]

	## What each of the four services builds on.
	page : List(Str)
	page = ["RocABI", "HostCore", "HostObserve", "HostDrawing", "RocHost"]

	grant_prefix : Str
	grant_prefix = "roc_grant_register_"

	## What is wrong with the entry points of the granted services, from the
	## platform's root and the `path:number:line` of each host line that names
	## one. An app links a service only for its grant when each entry point is
	## declared in a module that no other sees and nothing else names it.
	grant_problems : List(Module), Str, Str -> List(Str)
	grant_problems = |modules, main, named| {
		granted = main.split_on("\n").map(Str.trim).keep_if(|line| line.starts_with("\"${HostModules.grant_prefix}")).map(|line| line.split_on("\"").get(1) ?? "")
		lines = named.split_on("\n").drop_if(Str.is_empty).map(
			|found| {
				parts = found.split_on(":")
				{ path: parts.first() ?? "", code: Str.join_with(parts.drop_first(2), ":").trim() }
			},
		).drop_if(|{ code, .. }| code.starts_with("//"))
		declares = |code, symbol| code == "@_cdecl(\"${symbol}\")"
		misplaced = lines.drop_if(
			|{ path, code }| {
				holder = HostModules.owner(modules, path)
				granted.any(|symbol| declares(code, symbol)) and !modules.any(|item| item.sees.contains(holder))
			},
		).map(|{ path, code }| "${path} has `${code}`. Only a module that no other sees may name a grant's entry point, to declare it, or every app links its service.")
		missing = granted.keep_if(|symbol| !lines.any(|{ code, .. }| declares(code, symbol))).map(|symbol| "platform/main.roc grants ${symbol}, which no host source declares.")
		none = if (granted.is_empty()) ["platform/main.roc names no ${HostModules.grant_prefix} entry point."] else []
		none.concat(misplaced).concat(missing)
	}

	## What the symbols of a program that declares `Grants.none` show of a
	## service, as `nm -U -j` lists them. A service is every module of the host
	## that the page does not build on, found by its name in a Swift symbol.
	service_problems : List(Module), Str, List(Str) -> List(Str)
	service_problems = |modules, program, symbols| {
		var $problems = []
		for part in service_names(modules) {
			match symbols.find_first(|symbol| symbol.contains(part)) {
				Ok(symbol) => {
					$problems = $problems.append("${program} declares Grants.none but links ${symbol}")
				}
				Err(_) => {}
			}
		}
		for part in [mangled("HostCore"), "SpecSteps"] {
			if !symbols.any(|symbol| symbol.contains(part)) {
				$problems = $problems.append("${program} shows no symbol with ${part}, so its symbols say nothing")
			}
		}
		$problems
	}

	## What makes every app link a service, from the `nm -A -u -j` lines of the
	## objects. The linker takes a whole object for one name in it, so no object
	## that the page builds on may import a name of a service. Neither may what is
	## beside the worker runtime in the Zig archive. Only a worker's objects refer
	## to the glue that enters Roc in a job.
	import_problems : List(Module), List(Str) -> List(Str)
	import_problems = |modules, lines| {
		names = service_names(modules)
		lines.keep_if(
			|line| {
				path = line.split_on(": ").first() ?? ""
				everywhere = HostModules.page.any(|name| path.contains("/${name}/")) or (path.contains(".a:") and !path.ends_with(":zl_zcu.o"))
				everywhere and !path.ends_with("/RocGlueWorkers.o") and names.any(|name| line.contains(name))
			},
		).map(
			|line| {
				parts = line.split_on(": ")
				object = (parts.first() ?? "").split_on("/").last() ?? ""
				"${object} imports ${parts.last() ?? ""}, so every app would link that service. Ask for it through ServiceHandler."
			},
		)
	}

	## What the worker runtime defines for Roc, from the `nm -A -U -j` lines of
	## the Zig library. The compiled code of an app that never calls such a
	## function can name it, because the platform gives `roc_engine_work` the
	## effects of a job in every app.
	runtime_problems : List(Str) -> List(Str)
	runtime_problems = |lines| lines.keep_if(|line| line.contains(":zl_zcu.o: _roc_")).map(|line| "The worker runtime defines ${line.split_on(": ").last() ?? ""}, so an app without workers whose code names it would link all of it. Define it in host/zig/src/waits.zig.")

	core_suites : List(Str)
	core_suites = ["CmdProcessModelTests", "ControlEditTests", "DeclarationsTests", "GrantsModelTests", "HandleTableModelTests", "HeldEffectsModelTests", "HttpOriginTests", "HttpRequestTests", "KeyFocusModelTests", "KeymapTests", "LayoutRulesTests", "MediaQueriesModelTests", "PendingModelTests", "ReaderTests", "RunFolderTests", "SettingsTests", "ShortcutIndexTests", "SpecStepsTests", "TcpConnectionModelTests", "TcpPolicyModelTests", "TurnQueueModelTests", "WireTests", "WorkTests", "WorkerPoolModelTests"]

	observe_suites : List(Str)
	observe_suites = ["EffectRecordsModelTests", "FrameRecordsModelTests", "FrameRecordsTests", "MainThreadWatchTests", "ObserveDetailLaneModelTests", "ObserveSummaryTests", "ObserveThreadsModelTests", "ObserveWriterModelTests", "SqliteLibraryTests"]

	## A test file is compiled again when a module it imports has a new
	## top-level name, so a suite belongs beside the lowest module it needs.
	tests : List(Module)
	tests = [
		{ name: "HostTestSupport", sees: [], paths: ["host/tests/Case.swift", "host/tests/Itf.swift"] },
		{ name: "HostCoreTests", sees: ["RocABI", "HostCore", "HostTestSupport"], paths: HostModules.core_suites.map(|suite| "host/tests/${suite}.swift") },
		{ name: "HostObserveTests", sees: ["RocABI", "HostCore", "HostObserve", "HostTestSupport"], paths: HostModules.observe_suites.map(|suite| "host/tests/${suite}.swift") },
		{ name: "HostTests", sees: HostModules.host.map(|item| item.name).concat(["RocABI", "EngineStub", "HostTestSupport", "HostCoreTests", "HostObserveTests"]), paths: ["host/tests/"] },
	]

	groups : List(Module), List(Str) -> List(Group)
	groups = |modules, sources|
		modules.map(|{ name, sees, .. }| { name, sees, sources: sources.keep_if(|source| HostModules.owner(modules, source) == name) })

	owner : List(Module), Str -> Str
	owner = |modules, source| {
		var $length = 0
		var $name = ""
		for { name, paths, .. } in modules {
			for path in paths {
				length = path.count_utf8_bytes()
				if length > $length and source.starts_with(path) {
					$length = length
					$name = name
				}
			}
		}
		$name
	}

	## Each interface has a directory of its own, so that a search path can
	## name some modules and leave out the rest.
	interface_file : Str, Str -> Str
	interface_file = |dir, name| "${dir}/modules/${name}/${name}.swiftmodule"

	## The interfaces of the Swift modules it sees.
	interfaces : Str, Group -> List(Str)
	interfaces = |dir, group| group.sees.drop_if(|name| HostModules.clang.any(|module_map| module_map.name == name)).map(|name| HostModules.interface_file(dir, name))

	## The search paths of one module: a directory for each module it sees.
	search : { group : Group, dir : Str, up : Str } -> List(Str)
	search = |{ group, dir, up }|
		group.sees.map(
			|name| match HostModules.clang.find_first(|module_map| module_map.name == name) {
				Ok(found) => ["-I", "${up}${found.dir}"]
				Err(_) => ["-I", "${dir}/modules/${name}"]
			},
		).join()

	## A source that compiles with a module's search paths only when they
	## find each module of `all` that it sees and none of the others. A module
	## can always import itself.
	import_check : Group, List(Str) -> Str
	import_check = |group, all| {
		checks = all.drop_if(|name| name == group.name).map(
			|name|
				if group.sees.contains(name) {
					"#if !canImport(${name})\n#error(\"${group.name} cannot import ${name}\")\n#endif\n"
				} else {
					"#if canImport(${name})\n#error(\"${group.name} can import ${name}\")\n#endif\n"
				},
		)
		Str.join_with(checks, "")
	}

	## What a module's sources mean: its names and the modules it can import.
	## `up` leads from the working directory to the checkout.
	options : { group : Group, dir : Str, up : Str } -> List(Str)
	options = |{ group, dir, up }| ["-parse-as-library", "-module-name", group.name, "-package-name", HostModules.package_name].concat(HostModules.search({ group, dir, up }))

	## Compile a module into its own directory under `dir`.
	outputs : Str, Group -> List(Str)
	outputs = |dir, group| {
		# Nothing imports the last module, so it has no interface to write.
		emitted = if (group.name == "HostTests") [] else ["-emit-module", "-emit-module-path", HostModules.interface_file(dir, group.name)]
		["-c", "-output-file-map", HostModules.map_file(dir, group)].concat(emitted)
	}

	map_file : Str, Group -> Str
	map_file = |dir, group| "${dir}/${group.name}.json"

	## Every source has its own file name, which `Build.shared_names` checks.
	output : Str, Group, Str, Str -> Str
	output = |dir, group, source, kind| "${dir}/${group.name}/${(source.split_on("/").last() ?? source).drop_suffix(".swift")}.${kind}"

	objects : Str, List(Group) -> List(Str)
	objects = |dir, found| found.map(|group| group.sources.map(|source| HostModules.output(dir, group, source, "o"))).join()

	directories : Str, List(Group) -> List(Str)
	directories = |dir, found| found.map(|group| ["${dir}/modules/${group.name}", "${dir}/${group.name}"]).join()

	## Tells the Swift driver where a module's objects and its records of the
	## last compile go.
	output_map : Str, Str, Group -> Str
	output_map = |objects_dir, up, group| {
		entry = |source, kinds| "${Str.inspect(source)}: {${Str.join_with(kinds.map(|(kind, path)| "${Str.inspect(kind)}: ${Str.inspect(path)}"), ", ")}}"
		whole = entry("", [("swift-dependencies", "${objects_dir}/${group.name}/module.swiftdeps")])
		each = group.sources.map(|source| entry("${up}${source}", [("object", "o"), ("swift-dependencies", "swiftdeps"), ("dependencies", "d")].map(|(kind, suffix)| (kind, HostModules.output(objects_dir, group, source, suffix)))))
		"{\n${Str.join_with([whole].concat(each), ",\n")}\n}\n"
	}
}

## A named file leaves the directory that another module holds.
expect ["host/core/Reader.swift", "host/RocGlueCore.swift", "host/app/Host.swift", "host/app/MainActorFIFO.swift", "host/audio/Audio.swift", "host/audio/AVTiming.swift", "host/effects/Http.swift", "host/effects/Files.swift"].map(|source| HostModules.owner(HostModules.host, source)) == ["HostCore", "HostCore", "RocHost", "HostCore", "HostAudio", "HostDrawing", "HostHttp", "RocHost"]

expect HostModules.groups(HostModules.tests, ["host/tests/Case.swift", "host/tests/ReaderTests.swift", "host/tests/ObserveSummaryTests.swift", "host/tests/MenusTests.swift"]).map(|group| group.sources) == [["host/tests/Case.swift"], ["host/tests/ReaderTests.swift"], ["host/tests/ObserveSummaryTests.swift"], ["host/tests/MenusTests.swift"]]

## Each source has its own outputs, and the module has its own record.
expect HostModules.output_map("out", "../", { name: "A", sees: [], sources: ["host/app/B.swift"] }) == "{\n\"\": {\"swift-dependencies\": \"out/A/module.swiftdeps\"},\n\"../host/app/B.swift\": {\"object\": \"out/A/B.o\", \"swift-dependencies\": \"out/A/B.swiftdeps\", \"dependencies\": \"out/A/B.d\"}\n}\n"
expect HostModules.objects(".", [{ name: "A", sees: [], sources: ["host/app/B.swift"] }]) == ["./A/B.o"]

## A module sees only modules compiled before it.
expect {
	modules = HostModules.host.concat(HostModules.tests)
	c_names = HostModules.clang.map(|item| item.name)
	modules.map_with_index(|item, index| item.sees.all(|name| c_names.concat(modules.take_first(index).map(|earlier| earlier.name)).contains(name))).all(|before| before)
}

## A module sees everything that a module it sees does, because the compiler
## loads those too.
expect {
	modules = HostModules.host.concat(HostModules.tests)
	modules.all(|item| modules.keep_if(|other| item.sees.contains(other.name)).all(|other| other.sees.all(|name| item.sees.contains(name))))
}

## Only the last test module sees the stub engine.
expect HostModules.host.concat(HostModules.tests).keep_if(|item| item.sees.contains("EngineStub")).map(|item| item.name) == ["HostTests"]

## The four services do not see each other.
expect {
	services = HostModules.host.take_last(4)
	services.all(|item| !services.any(|other| item.sees.contains(other.name)))
}

expect HostModules.search({ group: { name: "B", sees: ["RocABI", "A"], sources: [] }, dir: "out", up: "../" }) == ["-I", "../host", "-I", "out/modules/A"]
expect HostModules.import_check({ name: "B", sees: ["A"], sources: [] }, ["A", "B", "C"]) == "#if !canImport(A)\n#error(\"B cannot import A\")\n#endif\n#if canImport(C)\n#error(\"B can import C\")\n#endif\n"

## A module map that no row names, a row without its map, a second module in a
## map and a directory that Clang searches from another are each a problem.
expect {
	core = { name: "A", dir: "host" }
	map = { path: "host/module.modulemap", source: "// module B\nmodule A {\n    header \"a.h\"\n    export *\n}\n" }
	deep = { path: "host/tests/stub/module.modulemap", source: "module C{ export * }" }
	problems = |listed, found| HostModules.module_map_problems(listed, found).len()
	problems([core, { name: "C", dir: "host/tests/stub" }], [map, deep]) == 0
		and problems([core], [map, deep]) == 1
		and problems([core, { name: "C", dir: "host/tests/stub" }], [map]) == 1
		and problems([core], [{ ..map, source: "module A { module B { export * } }" }]) == 1
		and problems([core, { name: "C", dir: "host/tests" }], [map, { ..deep, path: "host/tests/module.modulemap" }]) == 1
}

## A service declares its own entry point, and nothing else names it.
expect {
	main = "\t\t\"roc_grant_register_http\": Hosted.register_http!,"
	found = |path, code| "${path}:25:${code}"
	declared = found("host/effects/Http.swift", "@_cdecl(\"roc_grant_register_http\")")
	said = found("host/app/Host.swift", "// roc_grant_register_http")
	problems = |lines| HostModules.grant_problems(HostModules.host, main, Str.join_with(lines, "\n")).len()
	problems([declared, said]) == 0
		and problems([declared, found("host/app/Host.swift", "_ = roc_grant_register_http()")]) == 1
		# Declared in a module that the services build on.
		and problems([found("host/app/Host.swift", "@_cdecl(\"roc_grant_register_http\")")]) == 1
		and problems([]) == 1
}

## What the names of the services' symbols contain.
service_names : List(HostModules.Module) -> List(Str)
service_names = |modules| {
	modules.drop_if(|item| HostModules.page.contains(item.name)).map(|item| mangled(item.name)).concat(["_zl_", "zig_probe_stack", "roc_engine_ask", "roc_engine_forget", "roc_engine_prepare", "roc_engine_work", HostModules.grant_prefix])
}

## A module's name in a Swift symbol.
mangled : Str -> Str
mangled = |name| "${name.count_utf8_bytes().to_str()}${name}"

expect {
	problems = |line| HostModules.import_problems(HostModules.host, [line]).len()
	# The list's clock made every app link the worker runtime.
	problems("build/host-arm64mac/RocHost/Lists.o: _zl_clock") == 1
		and problems("build/host-arm64mac/HostObserve/ObserveWriter.o: _$s11HostWorkers8WorkPoolCN") == 1
		and problems("build/zig/lib/libzl.a:crash.o: _zl_host_fatal") == 1
		and problems("build/host-arm64mac/RocHost/Main.o: _crash_report_signals") == 0
		and problems("build/host-arm64mac/HostWorkers/WorkPool.o: _zl_clock") == 0
		and problems("build/host-arm64mac/HostCore/RocGlueWorkers.o: _roc_engine_work") == 0
		and problems("build/zig/lib/libzl.a:zl_zcu.o: _zl_host_fatal") == 0
		# This one did too, by the Roc code of every app.
		and HostModules.runtime_problems(["libzl.a:zl_zcu.o: _roc_wait_read", "libzl.a:zl_zcu.o: _zl_start", "libzl.a:waits.o: _roc_wait_read"]).len() == 1
}

## Lines that `nm -U -j` listed for shipped programs. Core's declarations of
## workers are in every program; an app that uses them also links the service.
expect {
	core = [
		"_$s8HostCore12DeclarationsV10hasWorkersSbvg",
		"_$s8HostCore18RocHostedFunctionsMp",
		"_$s8HostCore9SpecStepsCN",
	]
	workers = ["_$s11HostWorkers8WorkPoolCN", "_zl_drop", "_roc_engine_work", "_roc_grant_register_workers"]
	problems = |symbols| HostModules.service_problems(HostModules.host, "worker-waits", symbols)
	problems(core) == []
		and problems(core.concat(workers)) == workers.map(|symbol| "worker-waits declares Grants.none but links ${symbol}")
		and problems([]).len() == 2
}
