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

	## In the order they are compiled. The last three are the services an app
	## asks for with a grant, which nothing below them refers to.
	host : List(Module)
	host = [
		{ name: "HostCore", sees: [], paths: ["host/core/", "host/RocGlueCore.swift", "host/RocGlueWorkers.swift", "host/RocGlueHosted.swift", "host/abi/AllocTally.swift", "host/app/MainActorFIFO.swift"] },
		{ name: "HostObserve", sees: ["HostCore"], paths: ["host/observe/"] },
		{ name: "HostDrawing", sees: ["HostCore", "HostObserve"], paths: ["host/drawing/", "host/audio/AVTiming.swift"] },
		{ name: "RocHost", sees: ["HostCore", "HostObserve", "HostDrawing"], paths: ["host/"] },
		{ name: "HostHttp", sees: HostModules.page, paths: ["host/effects/Http.swift", "host/effects/HttpService.swift"] },
		{ name: "HostWorkers", sees: HostModules.page, paths: ["host/workers/", "host/effects/WorkService.swift"] },
		{ name: "HostAudio", sees: HostModules.page, paths: ["host/audio/", "host/driver/AudioScript.swift"] },
	]

	## What each of the three services builds on.
	page : List(Str)
	page = ["HostCore", "HostObserve", "HostDrawing", "RocHost"]

	core_suites : List(Str)
	core_suites = ["DeclarationsTests", "GrantsModelTests", "HandleTableModelTests", "HeldEffectsModelTests", "HttpOriginTests", "HttpRequestTests", "KeyFocusModelTests", "KeymapTests", "MediaQueriesModelTests", "PendingModelTests", "ReaderTests", "SettingsTests", "SpecStepsTests", "TurnQueueModelTests", "WireTests", "WorkTests", "WorkerPoolModelTests"]

	observe_suites : List(Str)
	observe_suites = ["EffectRecordsModelTests", "FrameRecordsModelTests", "FrameRecordsTests", "ObserveDetailLaneModelTests", "ObserveSummaryTests", "ObserveThreadsModelTests", "ObserveWriterModelTests", "SqliteLibraryTests"]

	## A test file is compiled again when a module it imports has a new
	## top-level name, so a suite belongs beside the lowest module it needs.
	tests : List(Module)
	tests = [
		{ name: "HostTestSupport", sees: [], paths: ["host/tests/Case.swift", "host/tests/Itf.swift"] },
		{ name: "HostCoreTests", sees: ["HostCore", "HostTestSupport"], paths: HostModules.core_suites.map(|suite| "host/tests/${suite}.swift") },
		{ name: "HostObserveTests", sees: ["HostCore", "HostObserve", "HostTestSupport"], paths: HostModules.observe_suites.map(|suite| "host/tests/${suite}.swift") },
		{ name: "HostTests", sees: HostModules.host.map(|item| item.name).concat(["HostTestSupport", "HostCoreTests", "HostObserveTests"]), paths: ["host/tests/"] },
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

	## The search paths of one module: the modules it sees and the C modules.
	search : { group : Group, dir : Str, up : Str } -> List(Str)
	search = |{ group, dir, up }| group.sees.map(|name| ["-I", "${dir}/modules/${name}"]).join().concat(["-I", "${up}host"])

	## A source that compiles with a module's search paths only when they
	## find each module of `all` that it sees and none of the others.
	import_check : Group, List(Str) -> Str
	import_check = |group, all| {
		checks = all.map(
			|name|
				if group.sees.contains(name) {
					"#if !canImport(${name})\n#error(\"${group.name} cannot import ${name}\")\n#endif\n"
				} else {
					"#if canImport(${name})\n#error(\"${group.name} can import ${name}\")\n#endif\n"
				},
		)
		Str.join_with(checks, "")
	}

	## Compile one module from its own directory under `dir`. `up` leads from
	## the working directory to the checkout.
	args : { group : Group, dir : Str, up : Str } -> List(Str)
	args = |{ group, dir, up }| {
		# Nothing imports the last module, so it has no interface to write.
		emitted = if (group.name == "HostTests") [] else ["-emit-module", "-emit-module-path", HostModules.interface_file(dir, group.name)]
		[
			"-c",
			"-parse-as-library",
			"-module-name",
			group.name,
			"-package-name",
			HostModules.package_name,
			"-output-file-map",
			HostModules.map_file(dir, group),
		].concat(HostModules.search({ group, dir, up })).concat(emitted)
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
	names = HostModules.host.concat(HostModules.tests).map(|item| item.name)
	HostModules.host.concat(HostModules.tests).map_with_index(|item, index| item.sees.all(|name| names.take_first(index).contains(name))).all(|before| before)
}

## The three services do not see each other.
expect {
	services = HostModules.host.take_last(3)
	services.all(|item| !services.any(|other| item.sees.contains(other.name)))
}

expect HostModules.search({ group: { name: "B", sees: ["A"], sources: [] }, dir: "out", up: "../" }) == ["-I", "out/modules/A", "-I", "../host"]
expect HostModules.import_check({ name: "B", sees: ["A"], sources: [] }, ["A", "C"]) == "#if !canImport(A)\n#error(\"B cannot import A\")\n#endif\n#if canImport(C)\n#error(\"B can import C\")\n#endif\n"
