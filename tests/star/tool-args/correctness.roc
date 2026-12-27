app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	tool: "../../../cli/test.roc",
}

import star.Fuzz
import star.Star
import tool.Command
import tool.Meta
import tool.Observing

target = Star.suite([arguments, raw_settings, observation_roundtrip])

arguments = Fuzz.target_with({
	name: "observe-arbitrary-arguments",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.list(Fuzz.str, 24), |index, rest| [command(index), "--observe"].concat(rest)),
	test: |args| {
		match Command.parse(args) {
			Ok(_) => Fuzz.keep
			Err(problem) if Command.explain(problem).code == 2 => Fuzz.keep
			Err(_) => crash "An invalid command must give a usage error"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "dev", revision: "1", make: || ["dev", "--observe"] }),
		Fuzz.example({ name: "run", revision: "1", make: || ["run", "--observe", "--target", "arm64mac"] }),
		Fuzz.example({ name: "test", revision: "1", make: || ["test", "--metrics", "--observe"] }),
	],
})

raw_settings = Fuzz.target_with({
	name: "observe-arbitrary-settings",
	generator: Fuzz.list(Fuzz.str, 8),
	test: |words| {
		text = Str.join_with(words, ",")
		expected = |home| Observing.parse(text).map_ok(|settings| Dev({ home, fields: Meta.none, config: DefaultVariant, override: DefaultPlatform, observing: Recorded(settings) })).map_err(|problem| BadObserve(problem))
		if Command.parse(["dev", "--observe=${text}"]) == expected(Bare) and Command.parse(["dev", "--bundle", "--observe=${text}"]) == expected(Bundled) {
			Fuzz.keep
		} else {
			crash "The command must preserve the parser's recording or error"
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty-settings", revision: "1", make: || [] }),
		Fuzz.example({ name: "final-destination", revision: "1", make: || ["full", "lossless", "to=a", " max=0", "--"] }),
		Fuzz.example({ name: "all-blocks", revision: "1", make: || ["full", "sample=1", "buffer=1", "lossless"] }),
		Fuzz.example({ name: "upper-bounds", revision: "1", make: || ["sample=1000000", "buffer=4096", "full"] }),
		Fuzz.example({ name: "invalid-limit", revision: "1", make: || ["max=0"] }),
	],
})

observation_roundtrip = Fuzz.target_with({
	name: "observe-roundtrip",
	generator: Fuzz.map2(Fuzz.u8, Fuzz.str, |choice, path| { choice, path }),
	test: |input|
		if roundtrip(input) {
			Fuzz.keep
		} else {
			crash "The observation setting changed after rendering and parsing"
		},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "commas-and-spaces", revision: "1", make: || { choice: 0, path: "files/a, b," } }),
		Fuzz.example({ name: "settings-word", revision: "1", make: || { choice: 1, path: "lossless" } }),
		Fuzz.example({ name: "flag-prefix", revision: "1", make: || { choice: 4, path: "--observe" } }),
		Fuzz.example({ name: "leading-combining-mark", revision: "1", make: || { choice: 0, path: "\u(0301)x, --full" } }),
		Fuzz.example({ name: "per-spec", revision: "1", make: || { choice: 2, path: "" } }),
		Fuzz.example({ name: "intervals-only", revision: "1", make: || { choice: 11, path: "ignored" } }),
		Fuzz.example({ name: "intervals-and-file", revision: "1", make: || { choice: 7, path: "none" } }),
	],
})

command : U8 -> Str
command = |index| ["dev", "run", "test"].get(index.to_u64() % 3) ?? "dev"

roundtrip : { choice : U8, path : Str } -> Bool
roundtrip = |{ choice, path }| {
	detail = [Summary, Standard, Full].get((choice.to_u64() // 3) % 3) ?? Standard
	no_file = choice % 11 == 0 and choice != 0
	sentry = if ((choice // 9) % 2 == 1) Judged else Unjudged
	signposts = if ((no_file and sentry == Unjudged) or choice % 4 == 3) Signposts else NoSignposts
	pressure = if (choice % 2 == 0 and !no_file) Wait else Drop
	max_mib = if (no_file) 2048 else (choice.to_u32() * 4096) + 1
	name = command(choice)
	to = if (no_file) NoFile else if (path.is_empty() or name == "test") DefaultPath else if (path == "none") At("./none") else At(path)
	sample_rate = if (choice % 5 == 0) 64 else (choice.to_u32() * 3921) + 1
	detail_buffer = if (choice % 7 == 0) DefaultForDetail else MiB((choice.to_u32() + 1) * 16)
	settings : Observing.Settings
	settings = { detail, pressure, max_mib, sample_rate, detail_buffer, signposts, sentry, to }
	recording = Recorded(settings)
	other_args = match name {
		"dev" => ["--platform", "platform/main.roc"]
		"run" => ["--target", "arm64mac", "--name", "Recorder", "--profile", "speed"]
		_ => ["--metrics", "--skip-expects", "presets"]
	}
	match Observing.host_variable(recording) {
		Cleared => Bool.False
		Set(text) => {
			args = [name].concat(other_args)
			request = Command.parse(args.append("--observe=${text}"))
			observing = match request {
				Ok(Dev({ observing: parsed, .. })) | Ok(Run({ observing: parsed, .. })) | Ok(Test({ observing: parsed, .. })) => parsed
				_ => Unrecorded
			}
			level = if (choice % 2 == 1) "full" else "summary"
			buffer = (choice.to_u32() + 1).to_str()
			prefix = "${level},buffer=${buffer},sample=${buffer},"
			sink = if (choice % 2 == 0) "sentry" else "signposts,sentry"
			Observing.parse("${prefix}to=none") == Err(NothingToRecord)
				and Observing.parse("${prefix}lossless,to=none") == Err(NothingToKeep)
				and Observing.parse("${prefix}max=${buffer},to=none") == Err(NothingToKeep)
				and Observing.parse("${prefix}${sink},lossless,to=none") == Err(NothingToKeep)
				and Observing.parse(text) == Ok(settings) and observing == recording
				and match Observing.host_variable(observing) {
					Set(rendered) => Command.parse([name, "--observe=${rendered}"].concat(other_args)) == request
					Cleared => Bool.False
				}
		}
	}
}

expect ["files/a, b,", "lossless", "--observe", "\u(0301)x, --full"].all(|path| roundtrip({ choice: 0, path }) and roundtrip({ choice: 1, path }))
expect Observing.host_variable(Unrecorded) == Cleared
expect {
	cases = [
		("", EmptySettings),
		("to=", EmptyPath),
		("loseless", UnknownSetting("loseless")),
		("summary,full", ConflictingSetting("full")),
		("to=none", NothingToRecord),
		("full,to=none", NothingToRecord),
		("lossless,to=none", NothingToKeep),
		("max=1,to=none", NothingToKeep),
		("signposts,max=2048,to=none", NothingToKeep),
		("signposts,lossless,to=none", NothingToKeep),
		("signposts,summary,signposts", ConflictingSetting("signposts")),
		("standard,standard", ConflictingSetting("standard")),
		("lossless,lossless", ConflictingSetting("lossless")),
		("max=1,max=2", ConflictingSetting("max")),
		("max=0", InvalidLimit("0")),
		("max=-1", InvalidLimit("-1")),
		("max=1048577", InvalidLimit("1048577")),
		("max=4294967296", InvalidLimit("4294967296")),
		("sample=0", InvalidLimit("0")),
		("sample=1000001", InvalidLimit("1000001")),
		("sample=4294967296", InvalidLimit("4294967296")),
		("buffer=0", InvalidLimit("0")),
		("buffer=4097", InvalidLimit("4097")),
		("buffer=4294967296", InvalidLimit("4294967296")),
		("sample=64,full,sample=64", ConflictingSetting("sample")),
		("buffer=256,lossless,buffer=1", ConflictingSetting("buffer")),
	]
	cases.all(|(text, problem)| Observing.parse(text) == Err(problem) and Command.parse(["dev", "--observe=${text}"]) == Err(BadObserve(problem)))
}
