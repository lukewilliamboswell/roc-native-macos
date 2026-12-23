app [target] {
	scripts: "../../../scripts/src/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import star.Fuzz
import star.Star
import scripts.Repo
import scripts.Build
import scripts.Trace
import scripts.CaptureModels

target = Star.suite([header_reader, pin_drift, worker_build, core_imports, host_tasks, captures])

## Generate lists of package names and URLs, interleaved with comment text.
## A second parse leaves the map open and must report the line where it ends.
header_reader = Fuzz.target_with({
	name: "package-header",
	generator: Fuzz.map2(Fuzz.list(Fuzz.u8, 24), Fuzz.str, |choices, noise| { choices, noise }),
	test: |{ choices, noise }| {
		if reads_package_header(choices, noise) and reports_valid_line(noise) {
			Fuzz.keep
		} else {
			crash "The header reader lost a package pin or its malformed line"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty-map", revision: "1", make: || { choices: [], noise: "}" } }),
		Fuzz.example({ name: "comments-and-inline-entries", revision: "1", make: || { choices: [0, 1, 2, 255], noise: "\" # }\r\n packages {" } }),
	],
})

reads_package_header : List(U8), Str -> Bool
reads_package_header = |choices, noise| {
	comment = noise.replace_each("\n", " ").replace_each("\r", " ")
	pins = choices.map_with_index(
		|byte, index| Repo.PackagePin.{
			name: "pkg_${index.to_str()}",
			url: "https://example.test/pkg/releases/download/0.1.${byte.to_str()}/asset.tar.zst",
		},
	)
	lines = pins.map_with_index(
		|pin, index| {
			field = "${pin.name}: \"${pin.url}\","
			if (choices.get(index) ?? 0) % 2 == 0 {
				"\t${field} # ${comment}\n\n"
			} else {
				"\t# ${comment}\n\t${field} "
			}
		},
	)
	prefix = ["# ${comment}\n", "app [main] { pf: platform \"local/main.roc\",\n"]
	entries = Str.join_with(prefix.concat(lines), "")
	line_count = entries.split_on("\n").len()
	Repo.parse_package_pins("${entries}\n}") == Ok(pins) and
		match Repo.parse_package_pins(entries) {
			Err(MalformedPackageHeader({ line, reason })) => line == line_count and !reason.is_empty()
			Ok(_) => Bool.False
		}
}

reports_valid_line : Str -> Bool
reports_valid_line = |noise| {
	source = "app [main] {\n${noise.replace_each("\r", "\n")}"
	match Repo.parse_package_pins(source) {
		Ok(_) => Bool.True
		Err(MalformedPackageHeader({ line, reason })) => line > 0 and line <= source.split_on("\n").len() and !reason.is_empty()
	}
}

## A substituted byte anywhere in the app's URL must fail package policy.
pin_drift = Fuzz.target_with({
	name: "package-pin-drift",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.u8, |position, byte| { position, byte }),
	test: |{ position, byte }| {
		if detects_drift(position.to_u64(), byte) {
			Fuzz.keep
		} else {
			crash "The package policy missed a one-byte URL change"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "scheme-separator", revision: "1", make: || { position: 5, byte: 7 } }),
		Fuzz.example({ name: "archive-byte", revision: "2", make: || { position: 72, byte: 3 } }),
	],
})

pin_url : Str
pin_url = "${pin_release}${pin_hash}.tar.zst"

pin_release : Str
pin_release = "https://github.com/example/roc-time/releases/download/0.6.1/roc-time-"

pin_hash : Str
pin_hash = "ABC123"

detects_drift : U64, U8 -> Bool
detects_drift = |position, byte| {
	url = pin_url
	bytes = url.to_utf8()
	offset = position % bytes.len()
	replacement = 'a' + (byte % 26)
	new_byte = if (bytes.get(offset) == Ok(replacement)) '0' else replacement
	wrong = Str.from_utf8_lossy(bytes.set(offset, new_byte) ?? bytes)
	path = "tests/apps/packages/src/main.roc"
	check = |alias, candidate| Repo.package_pin_problems({
		main_root: "packages { time: \"${url}\" }",
		deps: "└── ${url}",
		test_root: "package [Ui] { time: \"${url}\" }",
		apps: [{ path, source: "app [main] { ${alias}: \"${candidate}\" }" }],
		licenses: "- [roc-time](${url})",
		sbom: "{\"components\":[{\"download\":\"${url}\"}]}",
		docs: "// tag::package-pins[]\n|===\n| Name | Release (copy the link address)\n| `time` | ${url}[0.6.1]\n|===\n// end::package-pins[]",
	})
	# Only the hash changes here. Both URLs therefore identify the same
	# release bundle even though the app uses a different Roc alias.
	hash = pin_hash.to_utf8()
	hash_offset = position % hash.len()
	hash_byte = if (hash.get(hash_offset) == Ok('1' + (byte % 9))) 'A' else '1' + (byte % 9)
	changed_hash = Str.from_utf8_lossy(hash.set(hash_offset, hash_byte) ?? hash)
	renamed = "${pin_release}${changed_hash}.tar.zst"
	check("time", url) == []
		and check("dates", url) == []
		and check("time", wrong).any(|problem| problem.starts_with("${path} pins time"))
		and check("dates", renamed).any(|problem| problem.starts_with("${path} pins dates"))
}

## Include one case for every possible changed position independently of fuzz sampling.
expect pin_url.to_utf8().map_with_index(|_, index| detects_drift(index, 0)).all(|ok| ok)

## Vary the object, its position in the archive and the imported symbol
## independently. An ordinary object may use a lock but cannot park.
worker_build = Fuzz.target_with({
	name: "worker-build",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.list(Fuzz.u8, 24), |choice, bytes| { choice, bytes }),
	test: |{ choice, bytes }| {
		if !park_rule(choice, bytes) {
			crash "The park check disagrees with the imported symbol and calling object"
		}
		if !zig_version(choice) {
			crash "The Zig pin or local override accepted the wrong version"
		}
		if !worker_archive(choice.to_u64(), bytes) {
			crash "The worker archive order or input fingerprint lost a dependency"
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "no-imports", revision: "1", make: || { choice: 0, bytes: [] } }),
		Fuzz.example({ name: "park-from-swift", revision: "1", make: || { choice: 1, bytes: [0] } }),
		Fuzz.example({ name: "instance-lock", revision: "1", make: || { choice: 2, bytes: [1] } }),
	],
})

park_rule : U8, List(U8) -> Bool
park_rule = |choice, bytes| {
	instance = choice % 2 == 0
	object = if (instance) "Instance.o" else "Service.o"
	symbols = ["_zl_yield", "_os_unfair_lock_lock", "_pthread_getspecific", "_pthread_self", "_OBJC_CLASS_$_NSThread", "__objc_autoreleasePoolPush", "_objc_autoreleasePoolPush", "_zl_current", "_zl_yielding", "_ordinary"]
	codes = bytes.map(|byte| byte.to_u64() % symbols.len())
	lines = codes.map(
		|code| {
			symbol = symbols.get(code) ?? ""
			"out/${object}: ${symbol}"
		},
	)
	forbidden = codes.any(|code| code == 0 or (instance and code <= 6))
	Build.park_check(lines, ["Instance.o"]).is_err() == forbidden
}

zig_version : U8 -> Bool
zig_version = |choice| {
	expected = "0.17.1"
	actual = "0.17.${choice.to_str()}"
	local = Build.zig_check(expected, actual, "any")
	default = Build.zig_check(expected, actual, "")
	if actual == expected {
		local == Ok(Pinned) and default == Ok(Pinned)
	} else {
		local == Ok(Differs(actual)) and default.is_err()
	}
}

worker_archive : U64, List(U8) -> Bool
worker_archive = |choice, bytes| {
	names = bytes.map_with_index(|byte, index| "${byte.to_str()}-${index.to_str()}.o")
	part = choice % (names.len() + 1)
	rotated = names.drop_first(part).concat(names.take_first(part))
	if Build.libtool_args("host.a", names, "libzl.a") != Build.libtool_args("host.a", rotated, "libzl.a") {
		return Bool.False
	}
	files = bytes.append(0).map_with_index(|byte, index| { path: "host/zig/src/${index.to_str()}.zig", sha256: byte.to_str() })
	target_info = Build.host_targets.first() ?? crash "No host target"
	fingerprint = |version, inputs| Build.host_fingerprint_text({ target: target_info, allow_warnings: Bool.False, zig: version, swiftc: "swift", xcode: "xcode", files: inputs })
	index = choice % files.len()
	original = fingerprint("0.17.1", files)
	revised = files.map_with_index(|file, i| if (i == index) { ..file, sha256: "changed" } else file)
	original != fingerprint("0.17.2", files) and original != fingerprint("0.17.1", revised)
}

## Interleave generated declarations with comments and literals carrying decoy imports.
core_imports = Fuzz.target_with({
	name: "core-swift-imports",
	generator: Fuzz.list(Fuzz.u8, 40),
	test: |choices| {
		path = "host/core/Probe.swift"
		allowed = ["Foundation", "Synchronization", "RocABI"]
		modules = allowed.concat(["AppKit", "Metal", "RocHost", "HostObserve"])
		names = choices.map(|choice| modules.get((choice % 8).to_u64()) ?? "Module${choice.to_str()}")
		before = "// import CoreGraphics\n/* import AppKit /* nested */ import Metal */ let decoy = #\"import Network\"#\n"
		lines = names.map_with_index(
			|name, index| {
				if (choices.get(index) ?? 0) % 16 < 8 {
					"import ${name}"
				} else {
					"internal import struct /* module */ ${name}.Example"
				}
			},
		)
		bare_regex = choices.len() % 2 != 0
		literal = if !bare_regex {
			"\n_ = ##/import Network \" /# \\/## end/##\n"
		} else {
			"\n_ = /import Network\"/\n"
		}
		inactive = "#if swift(>=999)\nlet future = (\n#endif\n"
		source = Str.concat(Str.concat(before, Str.concat(literal, inactive)), Str.join_with(lines, Str.concat(literal, "\n\"\"\"\nimport Dispatch\n\"\"\"\n")))
		expected = match names.find_first(|name| !allowed.contains(name)) {
			Ok(name) => Err("${path} imports ${Str.inspect(name)}, but the host core allows only Foundation, Synchronization and RocABI.")
			Err(_) => Ok({})
		}
		if Build.core_import_check(path, source) == expected {
			Fuzz.keep
		} else {
			crash "The Swift import check disagrees with the generated declarations"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "decoys-only", revision: "2", make: || [] }),
		Fuzz.example({ name: "allowed-and-scoped", revision: "3", make: || [0, 8, 1, 10] }),
		Fuzz.example({ name: "first-forbidden-import", revision: "3", make: || [0, 1, 2, 11, 4] }),
		Fuzz.example({ name: "bare-pattern-before-import", revision: "2", make: || [4] }),
		Fuzz.example({ name: "host-module-above-the-core", revision: "1", make: || [2, 5] }),
		Fuzz.example({ name: "unlisted-module", revision: "1", make: || [2, 7] }),
	],
})

## A task needs a permitted source file or an approved method on its owner.
host_tasks = Fuzz.target_with({
	name: "host-task-placement",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.u8, |where_, spacing| { where_, spacing }),
	test: |{ where_, spacing }| {
		role = where_ % 14
		path = [
			"host/app/Host.swift",
			"host/app/Host.swift",
			"host/app/Host.swift",
			"host/core/MainActorHop.swift",
			"host/core/Pending.swift",
			"host/effects/HttpService.swift",
			"host/driver/Spec.swift",
			"host/driver/Script.swift",
			"host/tests/ProbeTests.swift",
			"host/effects/Files.swift",
			"host/app/Host.swift",
			"host/app/Host.swift",
			"host/core/Requests.swift",
			"host/core/Requests.swift",
		].get(role.to_u64()) ?? ""
		gap = [" ", "\t", "\n", "/* job */"].get((spacing % 4).to_u64()) ?? ""
		owner = if role <= 2 {
			if (spacing % 2 == 0) "final class Host: NSObject" else "extension Host"
		} else if role >= 12 {
			if (spacing % 2 == 0) "final class Requests" else "extension Requests"
		} else if role == 11 {
			"extension Host.Nested"
		} else {
			"struct Owner"
		}
		method = match role {
			2 | 12 => "start"
			13 => "cancel"
			_ => if (role % 2 == 0) "post" else "request"
		}
		decoys = "/* Task { ignored() } */ let text = \"Task { ignored() }\"\n"
		source = "${decoys}${owner} { func ${method}() { Task${gap}{ work() } } }"
		allowed = role == 0 or (role >= 3 and role <= 8) or role == 12
		if Build.host_task_check(path, source).is_ok() == allowed {
			Fuzz.keep
		} else {
			crash "The host task check disagrees with the generated task placement"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "host-post", revision: "1", make: || { where_: 0, spacing: 0 } }),
		Fuzz.example({ name: "retired-host-request", revision: "1", make: || { where_: 1, spacing: 90 } }),
		Fuzz.example({ name: "requests-start", revision: "1", make: || { where_: 12, spacing: 0 } }),
		Fuzz.example({ name: "requests-extension", revision: "1", make: || { where_: 12, spacing: 3 } }),
		Fuzz.example({ name: "requests-cancel", revision: "1", make: || { where_: 13, spacing: 1 } }),
		Fuzz.example({ name: "wrong-host-method", revision: "1", make: || { where_: 2, spacing: 3 } }),
		Fuzz.example({ name: "wrong-source-file", revision: "1", make: || { where_: 9, spacing: 2 } }),
		Fuzz.example({ name: "other-post", revision: "1", make: || { where_: 10, spacing: 1 } }),
		Fuzz.example({ name: "nested-request", revision: "1", make: || { where_: 11, spacing: 2 } }),
	],
})

captures = Fuzz.target_with({
	name: "capture-windows",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.u8, |length, choice| { length, choice }),
	test: |{ length, choice }| {
		if !capture_round_trip(length.to_u64() + 1, choice) {
			crash "Capture conversion lost, reordered or mixed transitions or accepted a corrupt row"
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "one-step", revision: "1", make: || { length: 0, choice: 0 } }),
		Fuzz.example({ name: "window-boundary", revision: "1", make: || { length: 199, choice: 3 } }),
	],
})

## `roc test` runs no campaign, so it checks a short and a full window here.
expect capture_round_trip(1, 0) and capture_round_trip(200, 3)

capture_round_trip : U64, U8 -> Bool
capture_round_trip = |length, choice| {
	start : Trace.Row
	start = { seq: 1, thread_id: 2, turn_id: 7, kind: Snapshot, model: "handle_table", instance: "page", action: "", args: [1, 1, 1, 0, 1, 0, 1, 0] }
	steps = List.repeat(start, length.min(200)).map_with_index(
		|row, i| { ..row, seq: i + 2, kind: Step, action: "held", args: [0, 1, 1, 1, 0] },
	)
	page = [start].concat(steps).append({ ..start, seq: steps.len() + 2 })
	worker = page.map(|row| { ..row, seq: row.seq + 1000, instance: "worker" })
	input : Trace.Input
	input = { rows: page.concat(worker), status: Complete, stopped_seq: Unbounded, crash_mode: Strict, window_size: 200 }
	good = Trace.convert(CaptureModels.schemas, input)
	corrupt = match choice % 6 {
		0 => Trace.convert(CaptureModels.schemas, { ..input, status: Partial(length) }).map_err(
			|e| match e {
				IncompleteCapture(_) => Bool.True
				_ => Bool.False
			},
		)
		1 => Trace.convert(CaptureModels.schemas, { ..input, status: SummaryOnly }).map_err(
			|e| match e {
				IncompleteCapture(_) => Bool.True
				_ => Bool.False
			},
		)
		2 => Trace.convert(CaptureModels.schemas, { ..input, status: Missing }).map_err(
			|e| match e {
				IncompleteCapture(_) => Bool.True
				_ => Bool.False
			},
		)
		3 => Trace.convert(CaptureModels.schemas, { ..input, rows: input.rows.drop_first(1) }).map_err(
			|e| match e {
				MissingInitialSnapshot(_) => Bool.True
				_ => Bool.False
			},
		)
		4 => Trace.convert(CaptureModels.schemas, { ..input, rows: [start, { ..start, kind: Step, action: "bogus", seq: 2 }] }).map_err(
			|e| match e {
				UnknownAction(_) => Bool.True
				_ => Bool.False
			},
		)
		_ => Trace.convert(CaptureModels.schemas, { ..input, rows: [start, start] }).map_err(
			|e| match e {
				NonMonotonicSeq(_) => Bool.True
				_ => Bool.False
			},
		)
	}
	match good {
		Ok([first, second]) => {
			checks = Trace.checks([first, second])
			line_rows = checks.keep_if(|check| check.name == "held").map(|{ row, window, .. }| { row, window })
			closing = checks.keep_if(|check| check.name == "matches").map(|{ args, window, .. }| (args, window))
			page_end = (page.last() ?? start).args
			worker_end = (worker.last() ?? start).args
			# Each instance fills one window, in the order of the rows.
			steps_in = |rows, window| rows.keep_if(|row| row.kind == Step).map(|row| { row, window })
			expected = steps_in(page, 0.U64).concat(steps_in(worker, 1))
			corrupt == Err(Bool.True) and line_rows == expected and closing == [(page_end, 0), (worker_end, 1)] and
				match Trace.parse_row("2\t2\t7\tstep\thandle_table\tpage\theld\tbad${choice.to_str()}") {
					Err(MalformedArgs({ seq: 2, raw })) => raw == "bad${choice.to_str()}"
					_ => Bool.False
				}
		}
		_ => Bool.False
	}
}
