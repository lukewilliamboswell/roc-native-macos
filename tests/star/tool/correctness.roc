app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	tool: "../../../cli/test.roc",
}

import star.Fuzz
import star.Model
import star.Star
import tool.Command
import tool.Dev
import tool.InfoPlist
import tool.Meta
import tool.PlatformOverride
import tool.Record
import tool.Universal
import tool.Variant

target = Star.suite([command_arguments, test_arguments, scheme_text, uti_text, metadata_bytes, metadata_text, metadata_inputs, info_plist, declared_types, merge_programs, variant_names, variant_plans, variant_paths, platform_replacements, record_frame_durations, record_manifest_text])

## Exercise both arbitrary argument vectors and arbitrary tails of known commands and options.
command_arguments = Fuzz.target_with({
	name: "command-parse",
	generator: Fuzz.map2(
		Fuzz.u8,
		Fuzz.list(Fuzz.str, 32),
		|index, args| {
			prefixes = [[], ["init"], ["build"], ["build", "--target"], ["run"], ["dev"], ["test"], ["record"], ["record", "demo.scm", "--width"], ["record", "demo.scm", "--format"], ["star"], ["star", "--time"], ["star", "--growth"], ["package", "--sign"], ["ci", "package"]]
			(prefixes.get(index.to_u64() % prefixes.len()) ?? []).concat(args)
		},
	),
	test: |args|
		if explains_arguments(args) {
			Fuzz.keep
		} else {
			crash "Command.explain did not produce a non-empty, single-line diagnostic"
		},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty-arguments", revision: "1", make: || [] }),
		Fuzz.example({ name: "unknown-command", revision: "1", make: || ["bad\r\ncommand"] }),
		Fuzz.example({ name: "unexpected-arguments", revision: "1", make: || ["package", "--sign", "--unknown\u(0085)\"\\"] }),
		Fuzz.example({ name: "unknown-target", revision: "1", make: || ["build", "--target", "bad\u(2028)target"] }),
		Fuzz.example({ name: "unknown-star-flag", revision: "1", make: || ["star", "--bad\u(2029)flag"] }),
		Fuzz.example({ name: "vertical-whitespace", revision: "1", make: || ["star", "--a\u(000B)b\u(000C)c"] }),
		Fuzz.example({ name: "invalid-time", revision: "1", make: || ["star", "--time", "18446744073709551616\n"] }),
		Fuzz.example({ name: "missing-time", revision: "1", make: || ["star", "--time", "--check"] }),
		Fuzz.example({ name: "conflicting-modes", revision: "1", make: || ["star", "--growth", "--check"] }),
		Fuzz.example({ name: "named-growth", revision: "1", make: || ["star", "--growth", "one"] }),
	],
})

explains_arguments : List(Str) -> Bool
explains_arguments = |args|
	match Command.parse(args) {
		Ok(_) => Bool.True
		Err(problem) => {
			{ code, text } = Command.explain(problem)
			breaks = ["\n", "\r", "\u(000B)", "\u(000C)", "\u(0085)", "\u(2028)", "\u(2029)"]
			usage = args.fold(text, |diagnostic, arg| diagnostic.replace_each(Command.quote(arg), ""))
			code == 2 and !text.trim().is_empty() and breaks.all(|separator| !text.contains(separator)) and !usage.contains("macos.roc") and (!usage.contains("roc ") or usage.contains("roc run macos"))
		}
	}

expect Command.explain(UnknownCommand("other")).text.contains("`roc run macos help`")

## A quoted newline in an unknown target must take the diagnostic branch.
expect {
	args = ["build", "--target", "bad\ntarget"]
	Command.parse(args) == Err(UnknownTarget("bad\ntarget")) and explains_arguments(args)
}

## Treat each flag and its value as one group, and permute those groups among spec names.
test_arguments = Fuzz.target_with({
	name: "test-parse",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.list(Fuzz.u8, 12), |order, choices| { order, choices }),
	test: |input|
		if selects_specs(input) {
			Fuzz.keep
		} else {
			crash "test arguments changed meaning when reordered or lost a spec name"
		},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "all", revision: "1", make: || { order: 0, choices: [] } }),
		Fuzz.example({ name: "ordered-unique-names", revision: "1", make: || { order: 27, choices: [2, 0, 0, 1] } }),
		Fuzz.example({ name: "every-unknown-name", revision: "1", make: || { order: 228, choices: [4, 2, 3, 4, 5] } }),
	],
})

selects_specs : { order : U8, choices : List(U8) } -> Bool
selects_specs = |{ order, choices }| {
	known = ["increment", "presets", "reset"]
	pool = known.concat(["missing", "increment.scm", "other"])
	names = choices.map(|index| pool.get(index.to_u64() % pool.len()) ?? "")
	unique = names.fold([], |seen, name| if (seen.contains(name)) seen else seen.append(name))
	unknown = unique.drop_if(|name| known.contains(name))
	(profile_arg, profile) = [("dev", Dev), ("size", Size), ("speed", Speed)].get(order.to_u64() % 3) ?? ("dev", Dev)
	(mode_arg, mode) = [("--update", Update), ("--check", Parse), ("--metrics", Measure)].get((order.to_u64() // 3) % 3) ?? ("--check", Parse)
	flags = [[mode_arg], ["--profile", profile_arg], ["--specs", "tests/live"], ["--skip-expects"]]
	permuted = flags.map_with_index(|tokens, i| { tokens, rank: (order.to_u64() // ([1, 4, 16, 64].get(i) ?? 1)) % 4 })
		.sort_with(|a, b| if (a.rank < b.rank) Before else if (a.rank > b.rank) After else Same)
	canonical = ["test"].concat(flags.join_map(|tokens| tokens)).concat(names)
	reordered = permuted.join_map(|group| group.tokens)
	# Keep the names in their own order while moving flags from before to after them.
	first = Command.parse(canonical)
	second = Command.parse(["test"].concat(names.take_first(1)).concat(reordered).concat(names.drop_first(1)))
	match first {
		Ok(Test(chosen)) =>
			first == second and chosen == { mode, profile, names: unique, specs: "tests/live", expects: SkipExpects, config: DefaultVariant, override: DefaultPlatform, observing: Unrecorded, failure_shot: NoFailureShot } and Command.select_specs(chosen.names, known) == (if (!unknown.is_empty()) Err(UnknownSpecs({ unknown, known })) else Ok(if (unique.is_empty()) known else unique))
		_ => Bool.False
	}
}

## Generate both unstructured bytes and strings close to the two grammars.
identifier_text = Fuzz.map2(
	Fuzz.u8,
	Fuzz.list(Fuzz.u8, 260),
	|mode, bytes| {
		alphabet = "abcxyz09+.-".to_utf8()
		part = Str.from_utf8_lossy(bytes.map(|b| alphabet.get(b.to_u64() % alphabet.len()) ?? 'x'))
		match mode % 6 {
			0 => Str.from_utf8_lossy(bytes)
			1 => part
			2 => "app-${part}"
			3 => "com.${part}.Report"
			4 => reserved.get(mode.to_u64() % reserved.len()) ?? "http"
			_ => "x.${part.replace_each("+", "-")}"
		}
	},
)

## Test from_quote separately so a quoted literal cannot bypass validation.
scheme_text = Fuzz.target_with({
	name: "url-scheme",
	generator: identifier_text,
	test: |text| if (scheme_matches(text)) Fuzz.keep else crash "Scheme disagreed with the scheme grammar",
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "upper-case", revision: "1", make: || "Test" }),
		Fuzz.example({ name: "short", revision: "1", make: || "a" }),
		Fuzz.example({ name: "longest", revision: "1", make: || "a1234567890123456789012345678901" }),
		Fuzz.example({ name: "too-long", revision: "1", make: || "a12345678901234567890123456789012" }),
		Fuzz.example({ name: "punctuation", revision: "1", make: || "a0+-." }),
	],
})

reserved : List(Str)
reserved = "http https file ftp ftps ws wss data javascript vbscript mailto tel sms about blob chrome devtools edge ms-settings smb afp nfs ssh sftp itms itms-apps macappstore applewebdata x-apple-helpbasic help dict feed irc news nntp urn".split_on(" ")

scheme_matches : Str -> Bool
scheme_matches = |text| {
	bytes = text.to_utf8()
	letters = "abcdefghijklmnopqrstuvwxyz".to_utf8()
	allowed = letters.concat("0123456789+.-".to_utf8())
	accept = bytes.len() >= 2 and bytes.len() <= 32 and letters.contains(bytes.first() ?? 0) and bytes.all(|b| allowed.contains(b)) and !reserved.contains(text)
	match (Meta.Scheme.from_str(text), Meta.Scheme.from_quote(text)) {
		(Ok(parsed), Ok(quoted)) => accept and parsed == quoted and parsed.to_str() == text and parsed.to_inspect() == "Scheme(${text})"
		(Err(_), Err(BadQuotedBytes(raw))) => !accept and raw == text
		_ => Bool.False
	}
}

expect reserved.all(scheme_matches)

uti_text = Fuzz.target_with({
	name: "uniform-type-identifier",
	generator: identifier_text,
	test: |text| if (uti_matches(text)) Fuzz.keep else crash "Uti disagreed with the identifier grammar",
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty-segment", revision: "1", make: || "app..type" }),
		Fuzz.example({ name: "single-segment", revision: "1", make: || "type" }),
		Fuzz.example({ name: "mixed-case", revision: "1", make: || "org.My-App.3" }),
		Fuzz.example({ name: "longest", revision: "1", make: || "x.${Str.join_with(List.repeat("a", 253), "")}" }),
		Fuzz.example({ name: "too-long", revision: "1", make: || "x.${Str.join_with(List.repeat("a", 254), "")}" }),
	],
})

uti_matches : Str -> Bool
uti_matches = |text| {
	labels = text.split_on(".")
	alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-".to_utf8()
	accept = text.count_utf8_bytes() <= 255 and labels.len() > 1 and labels.all(|part| !part.is_empty() and part.to_utf8().all(|b| alphabet.contains(b)))
	match (Meta.Uti.from_str(text), Meta.Uti.from_quote(text)) {
		(Ok(parsed), Ok(quoted)) => accept and parsed == quoted and parsed.to_str() == text and parsed.to_inspect() == "Uti(${text})"
		(Err(UtiMalformed(value)), Err(BadQuotedBytes(raw))) => !accept and value == text and raw == text
		_ => Bool.False
	}
}

## Meta accepts Str. At the byte boundary exercise invalid UTF-8 with
## replacement and place arbitrary text inside both nested value shapes.
metadata_bytes = Fuzz.target_with({
	name: "meta-nested-input",
	generator: Fuzz.list(Fuzz.u8, 512),
	test: |bytes| {
		text = Str.from_utf8(bytes) ?? Str.from_utf8_lossy(bytes)
		if valid_meta_result(text)
			and valid_meta_result("{\"url_schemes\":[\"${text}\"]}")
			and valid_meta_result("{\"document_types\":[{\"name\":\"A\",\"types\":[${text}]}]}")
			and valid_meta_result("{\"document_types\":[${text}]}") {
			Fuzz.keep
		} else {
			crash "A nested input produced an incomplete diagnostic"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "nul", revision: "1", make: || [0] }),
		Fuzz.example({ name: "invalid-utf8", revision: "1", make: || [0xC0, 0xAF, 0xFF] }),
		Fuzz.example({ name: "nested-array", revision: "1", make: || "[[{}]]".to_utf8() }),
		Fuzz.example({ name: "nested-object", revision: "1", make: || "{\"types\":[1]}".to_utf8() }),
	],
})

## Every UTF-8 input returns fields or a diagnostic. Wrapping it also reaches the string parser.
metadata_text = Fuzz.target_with({
	name: "meta-from-json",
	generator: Fuzz.str,
	test: |text| {
		quoted = "{\"name\": \"${text}\"}"
		if valid_meta_result(text) and valid_meta_result(quoted) {
			Fuzz.keep
		} else {
			crash "Meta.from_json returned an incomplete diagnostic"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "surrogate-pair", revision: "1", make: || "{\"name\": \"\\uD834\\uDD1E\"}" }),
		Fuzz.example({ name: "unpaired-surrogate", revision: "1", make: || "{\"name\": \"\\uD834\"}" }),
		Fuzz.example({ name: "truncated-string", revision: "1", make: || "{\n\"name\": \"trailing escape\\" }),
		Fuzz.example({ name: "non-string-value", revision: "1", make: || "{\"name\": [\"nested\"]}" }),
		Fuzz.example({ name: "escaped-duplicate-field", revision: "1", make: || "{\"name\": \"first\", \"\\u006Eame\": \"second\"}" }),
		Fuzz.example({ name: "unknown-field", revision: "1", make: || "{\"🎵\": \"a value\"}" }),
	],
})

valid_meta_result : Str -> Bool
valid_meta_result = |text|
	match Meta.from_json(text) {
		Ok(_) => Bool.True
		Err(MetaMalformed({ line, expected })) | Err(MetaWrongShape({ line, expected, .. })) | Err(MetaInvalid({ line, expected, .. })) => line > 0 and !expected.is_empty()
		Err(MetaNotText({ line, .. })) | Err(MetaDuplicate({ line, .. })) | Err(MetaUnknownField({ line, .. })) => line > 0
		Err(MetaSchemeMalformed({ line, .. })) | Err(MetaSchemeReserved({ line, .. })) | Err(MetaUtiMalformed({ line, .. })) | Err(MetaSandboxGrant({ line, .. })) => line > 0
	}

## Text escapes are decoded before assigning a field or checking for duplication.
expect Meta.from_json("{\"name\": \"\\uD834\\uDD1E\"}") == Ok({ ..Meta.none, name: "𝄞" })
	and Meta.from_json("{\"name\": \"first\", \"\\u006Eame\": \"second\"}") == Err(MetaDuplicate({ field: "name", line: 1 }))

## Generate names and copyright text from independently escaped XML fragments.
info_plist = Fuzz.target_with({
	name: "info-plist",
	generator: Fuzz.map2(Fuzz.list(Fuzz.u8, 48), Fuzz.list(Fuzz.u8, 48), |name, copyright| { name, copyright }),
	test: |{ name, copyright }| {
		(display_name, escaped_name) = plist_text(name)
		(copyright_line, escaped_copyright) = plist_text(copyright)
		meta = { ..Meta.resolve(Meta.none, "counter"), name: display_name, copyright: copyright_line }
		options = { meta, executable: "counter", icon: Bool.False, purpose: Local }
		development = InfoPlist.write(options)
		distribution = InfoPlist.write({ ..options, purpose: Distributed })
		marker = "\t<key>RocDevelopmentVariables</key><true/>\n"
		if distribution == original_plist(escaped_name, escaped_copyright)
			and development.split_on(marker).len() == 2
			and !distribution.contains("<key>RocDevelopmentVariables</key>")
			and development.replace_each(marker, "") == distribution
			and distribution.contains("<key>CFBundleName</key><string>${escaped_name}</string>")
			and distribution.contains("<key>CFBundleDisplayName</key><string>${escaped_name}</string>")
			and distribution.contains("<key>NSHumanReadableCopyright</key><string>${escaped_copyright}</string>") {
			Fuzz.keep
		} else {
			crash "The development plist marker or XML metadata text was wrong"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "xml-and-unicode", revision: "1", make: || { name: [1, 2, 3, 4, 5, 6], copyright: [6, 5, 4, 3, 2, 1] } }),
	],
})

plist_text : List(U8) -> (Str, Str)
plist_text = |indices| {
	fragments = [("roc", "roc"), ("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"), ("\"", "\""), ("'", "'"), ("©🎵", "©🎵")]
	indices.fold(
		(" ", " "),
		|(text, escaped), n| {
			(literal, xml) = fragments.get(n.to_u64() % fragments.len()) ?? ("", "")
			(text.concat(literal), escaped.concat(xml))
		},
	)
}

## Pin the bytes emitted before either optional array existed. The old
## metadata generator supplies independently escaped text for both fields.
original_plist : Str, Str -> Str
original_plist = |name, copyright|
	\\<?xml version="1.0" encoding="UTF-8"?>
	\\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
	\\<plist version="1.0">
	\\<dict>
	\\	<key>CFBundleIdentifier</key><string>com.example.counter</string>
	\\	<key>CFBundleName</key><string>${name}</string>
	\\	<key>CFBundleDisplayName</key><string>${name}</string>
	\\	<key>CFBundleExecutable</key><string>counter</string>
	\\	<key>CFBundlePackageType</key><string>APPL</string>
	\\	<key>CFBundleDevelopmentRegion</key><string>en</string>
	\\	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	\\	<key>CFBundleShortVersionString</key><string>0.1</string>
	\\	<key>CFBundleVersion</key><string>0.1</string>
	\\	<key>NSPrincipalClass</key><string>NSApplication</string>
	\\	<key>NSHighResolutionCapable</key><true/>
	\\	<key>LSMinimumSystemVersion</key><string>15.0</string>
	\\	<key>NSHumanReadableCopyright</key><string>${copyright}</string>
	\\</dict>
	\\</plist>
	\\

## Parse a real declaration. Independent name fragments include markup,
## quotes and Unicode. Distinct prefixes let us check omissions and repeats.
declared_types = Fuzz.target_with({
	name: "declared-types",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.list(Fuzz.u8, 12), |count, name| { count, name }),
	test: |args|
		if plist_matches(args) {
			Fuzz.keep
		} else {
			crash "The plist lost, repeated or failed to escape a declaration"
		},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty-lists", revision: "1", make: || { count: 0, name: [] } }),
		Fuzz.example({ name: "schemes-only", revision: "1", make: || { count: 16, name: [] } }),
		Fuzz.example({ name: "documents-only", revision: "1", make: || { count: 17, name: [1, 2, 3] } }),
		Fuzz.example({ name: "xml-text", revision: "1", make: || { count: 255, name: [1, 2, 3, 4, 5, 6] } }),
	],
})

plist_matches : { count : U8, name : List(U8) } -> Bool
plist_matches = |{ count, name }| {
	(text, xml) = plist_text(name)
	quoted = text.replace_each("\"", "\\\"")
	schemes = List.repeat({}, if (count == 255) 16 else count.to_u64() % 17).map_with_index(|_, i| "app-${i.to_str()}")
	docs = List.repeat({}, if (count == 255) 16 else count.to_u64() // 17).map_with_index(|_, i| i.to_str())
	urls = Str.join_with(schemes.map(|s| "\"${s}\""), ",")
	types = docs.map(
		|i| "{\"name\":\"File ${i}${quoted}.\",\"types\":[\"org.test.${i}\",\"public.data\"]}",
	)
	source = "{\"url_schemes\":[${urls}],\"document_types\":[${Str.join_with(types, ",")}]}"
	fields = Meta.from_json(source) ?? return Bool.False
	meta = Meta.resolve(fields, "counter")
	plist = InfoPlist.write({ meta, executable: "counter", icon: Bool.False, purpose: Distributed })
	once = |needle| plist.split_on(needle).len() == 2
	url_entries = Str.join_with(schemes.map(|s| "\t\t\t\t<string>${s}</string>\n"), "")
	urls_ok = if schemes.is_empty() {
		!plist.contains("CFBundleURLTypes") and !plist.contains("CFBundleURLSchemes")
	} else {
		once("<key>CFBundleURLTypes</key>") and once("<key>CFBundleURLSchemes</key>\n\t\t\t<array>\n${url_entries}\t\t\t</array>") and once("<key>CFBundleURLName</key><string>com.example.counter</string>")
	}
	urls_ok
		and plist.contains("<key>CFBundleDocumentTypes</key>") == !docs.is_empty()
		and plist.split_on("<key>CFBundleTypeName</key>").len() == docs.len() + 1
		and docs.all(|i| once("<key>CFBundleTypeName</key><string>File ${i}${xml}.</string>") and once("<string>org.test.${i}</string>"))
}

expect plist_matches({ count: 255, name: [1, 2, 3, 4, 5, 6] })

## Build and test --check agree on file validation even when build overrides a field.
metadata_inputs = Fuzz.target_with({
	name: "meta-validate-inputs",
	generator: Fuzz.map2(Fuzz.str, Fuzz.list(Fuzz.str, 7), |text, overrides| { text, overrides }),
	test: |{ text, overrides }| {
		flags = overrides.map_with_index(|value, index| (Meta.names.get(index) ?? "", value))
			.fold(Meta.none, |fields, (field, value)| Meta.set(fields, field, value) ?? fields)
		from_check = Meta.validate_file(text)
		from_build = validate_with_flags(text, { ..Meta.none, id: "com.example.override" })
		with_generated_flags = validate_with_flags(text, flags)
		expected_with_flags = match Meta.check(flags, Flag) {
			Ok({}) => from_check
			Err(problem) => Err(problem)
		}
		if from_build == from_check and with_generated_flags == expected_with_flags and names_meta_input(from_check) and names_meta_input(with_generated_flags) {
			Fuzz.keep
		} else {
			crash "build and test --check disagreed on metadata validation or omitted the invalid field"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "valid-with-override", revision: "1", make: || { text: "{\"id\": \"com.example.app\"}", overrides: ["Release app", "com.example.ship", "1.0.0"] } }),
		Fuzz.example({ name: "bad-field-with-override", revision: "1", make: || { text: "{\"id\": \"bad\"}", overrides: ["Release app", "com.example.ship", "1.0.0"] } }),
		Fuzz.example({ name: "bad-flag", revision: "1", make: || { text: "{}", overrides: ["", "", "bad"] } }),
		Fuzz.example({ name: "field-has-wrong-type", revision: "1", make: || { text: "{\"build\": 7}", overrides: [] } }),
	],
})

## Build checks flag values before reading the file and applying any overrides.
validate_with_flags = |text, flags| {
	Meta.check(flags, Flag)?
	Meta.validate_file(text)
}

names_meta_input = |result|
	match result {
		Ok(_) => Bool.True
		Err(BadField({ field, from, value })) =>
			Command.explain_failure(BadField({ field, from, value })).text.contains(Command.source(field, from))
		Err(MetaNotText({ field, line })) =>
			Command.explain_failure(MetaNotText({ field, line })).text.contains(Command.source(field, File))
		Err(problem) => {
			{ text, code } = Command.explain_failure(problem)
			code == 1 and text.contains(Meta.file) and text.contains("line ") and !text.contains("\n") and !text.contains("\r")
		}
	}

## Vary both thin programs across page boundaries, and supply them in reverse output order.
merge_programs = Fuzz.target_with({
	name: "universal-merge",
	generator: Fuzz.map2(Fuzz.u16, Fuzz.u16, |intel, arm| { intel, arm }),
	test: |{ intel, arm }|
		if preserves_programs({ intel: U64.max(32, intel.to_u64()), arm: U64.max(32, arm.to_u64()) }) {
			Fuzz.keep
		} else {
			crash "Universal.merge did not preserve both aligned Mach-O slices"
		},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "header-only", revision: "1", make: || { intel: 32, arm: 32 } }),
		Fuzz.example({ name: "intel-ends-on-arm-page", revision: "1", make: || { intel: 12_288, arm: 257 } }),
		Fuzz.example({ name: "intel-crosses-arm-page", revision: "1", make: || { intel: 12_289, arm: 257 } }),
	],
})

## Build a complete little-endian mach_header_64 with MH_EXECUTE and no load commands.
thin : U8, U8, U64 -> List(U8)
thin = |cpu, subtype, size|
	[0xCF, 0xFA, 0xED, 0xFE, cpu, 0, 0, 1, subtype, 0, 0, 0, 2, 0, 0, 0]
		.concat(List.repeat(0, 16))
		.concat(List.repeat(cpu, size - 32))

preserves_programs : { intel : U64, arm : U64 } -> Bool
preserves_programs = |lengths| {
	intel = thin(7, 3, lengths.intel)
	arm = thin(12, 0, lengths.arm)
	intel_start = 4096
	arm_start = ((intel_start + lengths.intel + 16_383) // 16_384) * 16_384
	match Universal.merge([arm, intel]) {
		Ok(bytes) =>
			Universal.cpus(bytes) == [Universal.x86_64, Universal.arm64]
				and bytes.sublist({ start: intel_start, len: lengths.intel }) == intel
				and bytes.sublist({ start: arm_start, len: lengths.arm }) == arm
				and bytes.len() == arm_start + lengths.arm
		Err(_) => Bool.False
	}
}

## Adding one Intel byte can move the entire arm64 slice to the next page.
expect preserves_programs({ intel: 12_288, arm: 257 }) and preserves_programs({ intel: 12_289, arm: 257 })

variant_names = Fuzz.target_with({
	name: "variant-names",
	generator: Fuzz.str,
	test: |text| if (valid_variant_name(text)) Fuzz.keep else crash "VariantName disagrees with the directory-name grammar",
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "valid", revision: "1", make: || "dev-local_1" }),
		Fuzz.example({ name: "empty", revision: "1", make: || "" }),
		Fuzz.example({ name: "reserved", revision: "1", make: || "selected" }),
		Fuzz.example({ name: "slash", revision: "1", make: || "a/b" }),
		Fuzz.example({ name: "backslash", revision: "1", make: || "a\\b" }),
		Fuzz.example({ name: "parent", revision: "1", make: || ".." }),
		Fuzz.example({ name: "nul", revision: "1", make: || "a\u(0000)b" }),
		Fuzz.example({ name: "too-long", revision: "1", make: || Str.join_with(List.repeat("z", 65), "") }),
	],
})

valid_variant_name : Str -> Bool
valid_variant_name = |text| {
	bytes = text.to_utf8()
	can_use = !bytes.is_empty()
		and bytes.len() <= 64
		and text != "selected"
		and bytes.all(|byte| "abcdefghijklmnopqrstuvwxyz0123456789_-".to_utf8().contains(byte))
	match (Variant.VariantName.from_str(text), Variant.VariantName.from_quote(text)) {
		(Ok(name), Ok(quoted)) => can_use and name == quoted and name.to_str() == text and Str.inspect(name) == "VariantName(${text})"
		(Err(_), Err(BadQuotedBytes(original))) => !can_use and original == text
		_ => Bool.False
	}
}

variant_plans = Fuzz.target_with({
	name: "variant-plans",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.list(Fuzz.u8, 64), |kind, items| { kind, items }),
	test: |input| if (plans_variants(input)) Fuzz.keep else crash "Variant.plan staged the wrong files or missed an example pair",
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "release", revision: "1", make: || { kind: 0, items: [0, 0, 1, 2, 3] } }),
		Fuzz.example({ name: "missing-copies", revision: "1", make: || { kind: 1, items: [1, 4, 4] } }),
		Fuzz.example({ name: "package-dev", revision: "1", make: || { kind: 3, items: [2, 3] } }),
		Fuzz.example({ name: "ci-package-dev-local", revision: "1", make: || { kind: 4, items: [2, 3] } }),
	],
})

plans_variants : { kind : U8, items : List(U8) } -> Bool
plans_variants = |{ kind, items }| {
	(command, name, use_default) = [(BuildCmd, "release", Bool.True), (TestCmd, "release", Bool.False), (DevCmd, "dev", Bool.True), (PackageCmd, "dev", Bool.False), (CiPackageCmd, "dev-local", Bool.False)].get(kind.to_u64() % 5) ?? (RunCmd, "release", Bool.True)
	directory = Variant.VariantName.from_str(name)
	match directory {
		Err(_) => Bool.False
		Ok(variant) => {
			wanted = if (use_default) DefaultVariant else Named(variant)
			files = items.map(|byte| ["local.txt", "local.example.txt", "nested/readme.txt", ".DS_Store", "nested/other.example.txt", "nested/other.txt"].get(byte.to_u64() % 6) ?? "")
			folder = "config/${name}"
			unique = files.fold([], |seen, file| if (seen.contains(file)) seen else seen.append(file))
			expected = unique.keep_if(|file| ["local.txt", "nested/readme.txt", "nested/other.txt"].contains(file))
				.map(|file| { source: "${folder}/${file}", destination: "config/selected/${file}" })
			missing = unique.keep_if(
				|file| (file == "local.example.txt" and !files.contains("local.txt")) or (file == "nested/other.example.txt" and !files.contains("nested/other.txt")),
			).map(|file| "${folder}/${file.replace_each(".example.", ".")}")
			match Variant.plan({ command, requested: wanted, available: ["release", "dev", "dev-local"], files }) {
				Err(DevelopmentVariant(a)) => (command == PackageCmd or command == CiPackageCmd) and a == name
				Err(MissingVariantFiles(paths)) => command != PackageCmd and command != CiPackageCmd and !missing.is_empty() and missing == paths
				Ok(Selected(plan)) => command != PackageCmd and command != CiPackageCmd and missing.is_empty() and plan.variant == variant and plan.files == expected
				_ => Bool.False
			}
		}
	}
}

variant_paths = Fuzz.target_with({
	name: "variant-paths",
	generator: Fuzz.list(Fuzz.str, 24),
	test: |files| {
		result = Variant.plan({ command: BuildCmd, requested: DefaultVariant, available: ["release"], files })
		match result {
			Ok(Selected(plan)) if plan.files.all(
				|{ destination, source }| {
					file = destination.drop_prefix("config/selected/")
					destination.starts_with("config/selected/")
						and !file.contains("\\")
						and !file.split_on("/").any(|part| part.is_empty() or part == "." or part == "..")
						and source == "config/release/${file}"
						and files.contains(file)
				},
			) => Fuzz.keep
			Err(UnsafeVariantFile(_)) | Err(MissingVariantFiles(_)) => Fuzz.keep
			_ => crash "Variant.plan produced a path outside the selection"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "escape", revision: "1", make: || ["nested/../../x"] }),
		Fuzz.example({ name: "absolute", revision: "1", make: || ["/outside"] }),
		Fuzz.example({ name: "regular", revision: "1", make: || ["nested/build.txt", "paths.txt"] }),
	],
})

platform_replacements = Fuzz.target_with({
	name: "platform-replacement",
	generator: Fuzz.map2(Fuzz.str, Fuzz.str, |header, replacement| { header, replacement }),
	test: |{ header, replacement }| {
		new = if (replacement.is_empty()) "../candidate/main.roc" else replacement
		choice = ReplacePlatform(new)
		old = "old path/${Str.from_utf8_lossy(header.to_utf8().keep_if(|b| b >= 'a' and b <= 'z'))}/main.roc"
		dependencies = "{\r\n pf: # platform \"ignored\"\r\n platform \"${old}\",\r\n pkg: \"../pkg.roc\",\r\n}"
		plain = "app [main!] ${dependencies}"
		constructors = "app [main, Color.*] ${dependencies}\nColor := [Red, Blue]"
		invalid = plain.replace_each(old, "control\u(000B)/main.roc")
		actual = PlatformOverride.args({ header, override: choice })
		expected = PlatformOverride.source(header).map_ok(|declared| ["--replace-dep", declared, new])
		if actual == expected
			and [plain, constructors].all(|valid| PlatformOverride.args({ header: valid, override: choice }) == Ok(["--replace-dep", old, new]))
			and [plain.drop_suffix("}"), invalid].all(|malformed| PlatformOverride.args({ header: malformed, override: choice }) == Err(NoPlatformInHeader)) {
			Fuzz.keep
		} else {
			crash "Platform replacement did not preserve the declared source or reject a truncated header"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty", revision: "1", make: || { header: "", replacement: "" } }),
		Fuzz.example({ name: "multiline-url", revision: "1", make: || { header: "app [main!] {\n pf: platform \"https://example.com/from.tar.zst\"\n}", replacement: "http://localhost:8787/to.tar.zst" } }),
		Fuzz.example({ name: "comment-and-string", revision: "1", make: || { header: "# app [main] { pf: platform \"not it\" }\napp [main] { pkg: \"platform ./not-it.roc\" }", replacement: "../with spaces/main.roc" } }),
		Fuzz.example({ name: "truncated", revision: "1", make: || { header: "app [main] { pf: platform \"../missing", replacement: "../platform/main.roc" } }),
	],
})

DevRun : { prior : Dev.DevBinary, action : Dev.DevAction }

## Include multiple reloads, a failed rebuild after a good build, and all
## ways the child can finish. The reachable graph is finite.
dev_loop : Model.Machine(DevRun, Dev.DevOutcome)
dev_loop = {
	init: { prior: NoPriorBuild, action: Dev.step({ outcome: InitialBuild, prior: NoPriorBuild }) },
	enabled: |{ prior, action }| match action {
		StopWith(_) => []
		BuildAndRelaunch => [Built, BuildFailed]
		BuildAndRun if prior == NoPriorBuild => [Built, BuildFailed]
		_ => [Exited(82), Exited(0), Exited(5), Signaled(15)]
	},
	step: |before, event| {
		action = Dev.step({ outcome: event, prior: before.prior })
		prior = if (event == Built) HasPriorBuild else before.prior
		{ action, prior }
	},
	rules: [
		Model.step_always("A build failure stops the first launch or relaunches the prior build.", |{ before, event, after }|
			event != BuildFailed or (after.prior == before.prior and after.action == (if (before.prior == HasPriorBuild) RelaunchPrior else StopWith(1)))),
		Model.step_always("Exit 82 always requests a rebuild.", |{ event, after, .. }|
			event != Exited(82) or after.action == BuildAndRelaunch),
		Model.step_always(
			"A build or a reload keeps the loop running, and any other child exit terminates it.",
			|{ event, after, .. }|
				match event {
					Exited(code) if code != 82 => after.action == StopWith(code)
					Signaled(signal) => after.action == StopWith(128 + signal)
					Built => after.action == BuildAndRun
					_ => Bool.True
				},
		),
		Model.sometimes("An initial failure reaches a terminal state.", |state| state.action == StopWith(1)),
		Model.sometimes("A failed rebuild reaches the prior executable.", |state| state.action == RelaunchPrior),
		Model.sometimes("A reload requests another build.", |state| state.action == BuildAndRelaunch),
	],
}

expect Model.check(dev_loop, { depth: 10 }).verdict == Holds(Exhausted)

## Valid numbered frames round-trip with exact duration sums. Zero and overflow
## durations are rejected by both the manifest parser and the summary.
record_frame_durations = Fuzz.target_with({
	name: "record-frame-durations",
	generator: Fuzz.map2(
		Fuzz.u8,
		Fuzz.list(Fuzz.u64, 32),
		|mode, values| if (mode % 2 == 0) values.map(|value| value % 10000 + 1) else values,
	),
	test: |durations| {
		var $frames = []
		var $expected = 0.U128
		for duration in durations {
			index = ($frames.len() + 1).to_str()
			file = "frame-${Str.repeat("0", 4 - index.to_utf8().len())}${index}.png"
			$frames = $frames.append({ file, ms: duration })
			$expected = $expected + duration.to_u128()
		}
		manifest = Str.join_with($frames.map(|frame| "${frame.file}\t${frame.ms.to_str()}\n"), "")
		summary = Record.summarize($frames)
		expected = if durations.is_empty() or durations.contains(0) or $expected > 18446744073709551615.U128 {
			summary.is_err() and Record.parse_frames_txt(manifest).is_err()
		} else {
			Record.parse_frames_txt(manifest) == Ok($frames)
				and summary.map_ok(|report| (report.count, report.duration.to_u128())) == Ok((durations.len(), $expected))
		}
		if expected {
			Fuzz.keep
		} else {
			crash "the recording summary disagreed with the frame durations"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "two-frames", revision: "1", make: || [100, 230] }),
		Fuzz.example({ name: "zero-duration", revision: "1", make: || [100, 0] }),
		Fuzz.example({ name: "duration-overflow", revision: "1", make: || [18446744073709551615, 1] }),
		Fuzz.example({ name: "maximum-duration", revision: "1", make: || [18446744073709551615] }),
	],
})

record_manifest_text = Fuzz.target_with({
	name: "record-manifest-text",
	generator: Fuzz.str,
	test: |text| {
		match Record.parse_frames_txt(text) {
			Err(_) => Fuzz.keep
			Ok(frames) => {
				normalized = Str.join_with(frames.map(|frame| "${frame.file}\t${frame.ms.to_str()}\n"), "")
				if Record.parse_frames_txt(normalized) == Ok(frames) and Record.summarize(frames).is_ok() {
					Fuzz.keep
				} else {
					crash "the accepted frame manifest could not be summarized or read back"
				}
			}
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "valid-manifest", revision: "1", make: || "frame-0001.png\t400\nframe-0002.png\t200\n" }),
		Fuzz.example({ name: "negative-duration", revision: "1", make: || "frame-0001.png\t-1\n" }),
		Fuzz.example({ name: "wrong-frame-order", revision: "1", make: || "frame-0002.png\t200\n" }),
		Fuzz.example({ name: "outside-output", revision: "1", make: || "../frame-0001.png\t200\n" }),
	],
})
