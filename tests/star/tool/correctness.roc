app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	tool: "../../../cli/test.roc",
}

import star.Fuzz
import star.Star
import tool.Command
import tool.Meta
import tool.Universal

target = Star.suite([command_arguments, metadata_text, merge_programs])

## Exercise both arbitrary argument vectors and arbitrary tails of known commands and options.
command_arguments = Fuzz.target_with({
	name: "command-parse",
	generator: Fuzz.map2(
		Fuzz.u8,
		Fuzz.list(Fuzz.str, 32),
		|index, args| {
			prefixes = [[], ["init"], ["build"], ["build", "--target"], ["run"], ["dev"], ["test"], ["star"], ["star", "--time"], ["star", "--growth"], ["package", "--sign"], ["ci", "package"]]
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
			code == 2 and !text.trim().is_empty() and breaks.all(|separator| !text.contains(separator))
		}
	}

## A quoted newline in an unknown target must take the diagnostic branch.
expect {
	args = ["build", "--target", "bad\ntarget"]
	Command.parse(args) == Err(UnknownTarget("bad\ntarget")) and explains_arguments(args)
}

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
		Ok(_) | Err(MetaUnknownField(_)) | Err(MetaDuplicate(_)) => Bool.True
		Err(MetaMalformed({ line, expected })) => line > 0 and !expected.is_empty()
		Err(MetaNotText({ line, .. })) => line > 0
	}

## Text escapes are decoded before assigning a field or checking for duplication.
expect Meta.from_json("{\"name\": \"\\uD834\\uDD1E\"}") == Ok({ ..Meta.none, name: "𝄞" })
	and Meta.from_json("{\"name\": \"first\", \"\\u006Eame\": \"second\"}") == Err(MetaDuplicate("name"))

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
