import BuildProfile
import Meta

## The command line accepted by `macos.roc` and its error messages.
Command := [].{

	## What the user asked for.
	Request : [Help, CommandHelp(Str), Init(Str), Build(Built), Run(Built), Dev, Test(TestOptions), Star(StarOptions), Package(PackageOptions), CiPackage(Built), CiRelease]

	## What `build`, `run` and `ci package` were asked for: the metadata
	## flags, the build profile and the target (universal or one Mac).
	Built : { fields : Meta.Fields, how : BuildMode, profile : BuildProfile.Profile }

	## How to run the specs and which build to run them against.
	TestOptions : { update : Bool, check : Bool, metrics : Bool, profile : BuildProfile.Profile }

	## The commands, in the order `help` lists them.
	commands : List(Str)
	commands = ["init", "build", "run", "dev", "test", "star", "package", "ci"]

	## What to build by default, or with --target.
	BuildMode : [Native(Str), Universal]

	## The supported Mac targets, in universal build order.
	mac_targets : List(Str)
	mac_targets = ["arm64mac", "x64mac"]

	## The metadata and signing flags for package.
	PackageOptions : { fields : Meta.Fields, sign : Bool, notarize : Bool, how : BuildMode, profile : BuildProfile.Profile }

	## The choice of roc-star runner.
	StarMode : [Campaign({ seed : U64, runs : U64 }), Explore({ seconds : U64 }), Examples, Growth]

	## A runner and the targets selected on the command line.
	StarOptions : { mode : StarMode, names : List(Str) }

	## Errors in the arguments to star.
	StarError : [UnknownFlag(Str), MissingTimeValue, InvalidTimeValue(Str), ConflictingModes({ first : Str, second : Str }), TargetsNotAllowedForGrowth]

	## Errors in the arguments to macos.roc.
	ParseError : [UnknownCommand(Str), UnexpectedArguments({ command : Str, extra : List(Str) }), UnknownTarget(Str), StarProblem(StarError), UnknownProfile(Str), MissingProfileValue, DuplicateProfile]

	## The command the arguments name.
	parse : List(Str) -> Try(Request, ParseError)
	parse = |args|
		match args {
			[] => Ok(Help)
			["help", ..] | ["--help", ..] | ["-h", ..] => Ok(Help)
			[command, "--help"] | [command, "-h"] if Command.commands.contains(command) => Ok(CommandHelp(command))
			["init"] => Ok(Init("."))
			["init", dir] if !dir.starts_with("-") => Ok(Init(dir))
			["build", .. as rest] => Command.build_options("build", rest, Speed).map_ok(|{ fields, how, profile, .. }| Build({ fields, how, profile }))
			["run", .. as rest] => Command.build_options("run", rest, Dev).map_ok(|{ fields, how, profile, .. }| Run({ fields, how, profile }))
			["package", .. as rest] => Command.build_options("package", rest, Speed).map_ok(|chosen| Package(chosen))
			["ci", "package", .. as rest] => Command.build_options("ci package", rest, Speed).map_ok(|{ fields, how, profile, .. }| CiPackage({ fields, how, profile }))
			["ci", "release"] => Ok(CiRelease)
			["ci", "release", .. as extra] if extra.contains("--profile") => Err(UnexpectedArguments({ command: "ci release", extra }))
			["dev"] => Ok(Dev)
			["test", .. as rest] => Command.test_options(rest, rest, Err(Default), RunSpecs).map_ok(|chosen| Test(chosen))
			["star", .. as extra] if extra.contains("--profile") => Err(UnexpectedArguments({ command: "star", extra }))
			["star", .. as rest] => Command.parse_star(rest).map_ok(|chosen| Star(chosen)).map_err(|problem| StarProblem(problem))
			[command, .. as extra] if Command.commands.contains(command) => Err(UnexpectedArguments({ command, extra }))
			[command, ..] => Err(UnknownCommand(command))
		}

	## Consume the value of a profile option at its position in the command line.
	profile_option : List(Str), Try(BuildProfile.Profile, [Default]) -> Try({ profile : BuildProfile.Profile, remaining : List(Str) }, ParseError)
	profile_option = |args, previous|
		if previous.is_ok() {
			Err(DuplicateProfile)
		} else {
			match args {
				[value, .. as remaining] if !value.starts_with("--") =>
					match value {
						"dev" => Ok({ profile: Dev, remaining })
						"size" => Ok({ profile: Size, remaining })
						"speed" => Ok({ profile: Speed, remaining })
						_ => Err(UnknownProfile(value))
					}
				_ => Err(MissingProfileValue)
			}
		}

	build_options : Str, List(Str), BuildProfile.Profile -> Try(PackageOptions, ParseError)
	build_options = |command, args, default|
		Command.options(command, args, { ..nothing, profile: default }, Err(Default))

	test_options : List(Str), List(Str), Try(BuildProfile.Profile, [Default]), [RunSpecs, Update, Check, Metrics] -> Try(TestOptions, ParseError)
	test_options = |args, original, chosen, mode|
		match args {
			[] => Ok({ profile: chosen ?? Dev, update: mode == Update, check: mode == Check, metrics: mode == Metrics })
			["--profile", .. as rest] => {
				{ profile, remaining } = Command.profile_option(rest, chosen)?
				Command.test_options(remaining, original, Ok(profile), mode)
			}
			["--update", .. as rest] if mode == RunSpecs => Command.test_options(rest, original, chosen, Update)
			["--check", .. as rest] if mode == RunSpecs => Command.test_options(rest, original, chosen, Check)
			["--metrics", .. as rest] if mode == RunSpecs => Command.test_options(rest, original, chosen, Metrics)
			_ => Err(UnexpectedArguments({ command: "test", extra: original }))
		}

	## The metadata flags and `--target`, which `build`, `run` and `package`
	## take, and `package`'s `--sign` and `--notarize`.
	options : Str, List(Str), PackageOptions, Try(BuildProfile.Profile, [Default]) -> Try(PackageOptions, ParseError)
	options = |command, args, found, chosen| {
		packaging = command == "package"
		match args {
			[] => Ok(found)
			["--profile", .. as tail] => {
				{ profile, remaining } = Command.profile_option(tail, chosen)?
				Command.options(command, remaining, { ..found, profile }, Ok(profile))
			}
			["--sign", .. as rest] if packaging => Command.options(command, rest, { ..found, sign: Bool.True }, chosen)
			["--notarize", .. as rest] if packaging => Command.options(command, rest, { ..found, notarize: Bool.True }, chosen)
			["--target", value, .. as rest] => Command.options(command, rest, { ..found, how: Command.target_of(value)? }, chosen)
			[flag, value, .. as rest] if !value.starts_with("--") =>
				match Meta.flag_field(flag) {
					Ok(field) =>
						match Meta.set(found.fields, field, value) {
							Ok(fields) => Command.options(command, rest, { ..found, fields }, chosen)
							Err(_) => Err(UnexpectedArguments({ command, extra: args }))
						}
					Err(_) => Err(UnexpectedArguments({ command, extra: args }))
				}
			extra => Err(UnexpectedArguments({ command, extra }))
		}
	}

	## A --target value must name a supported Mac.
	target_of : Str -> Try(BuildMode, [UnknownTarget(Str)])
	target_of = |given| if (Command.mac_targets.contains(given)) Ok(Native(given)) else Err(UnknownTarget(given))

	## Parse the arguments passed to star.
	parse_star : List(Str) -> Try(StarOptions, StarError)
	parse_star = |args| Command.star_options(args, { mode: Campaign({ seed: 1, runs: 10_000 }), names: [] }, "")

	star_options : List(Str), StarOptions, Str -> Try(StarOptions, StarError)
	star_options = |args, found, previous|
		match args {
			[] if found.mode == Growth and !found.names.is_empty() => Err(TargetsNotAllowedForGrowth)
			[] => Ok(found)
			["--check", .. as rest] => Command.star_mode(rest, found, previous, "--check", Examples)
			["--growth", .. as rest] => Command.star_mode(rest, found, previous, "--growth", Growth)
			["--time"] => Err(MissingTimeValue)
			["--time", value, .. as rest] =>
				if value.starts_with("--") {
					Err(MissingTimeValue)
				} else {
					match U64.from_str(value) {
						Ok(seconds) if seconds > 0 and value.to_utf8().all(|b| b >= '0' and b <= '9') =>
							Command.star_mode(rest, found, previous, "--time", Explore({ seconds: seconds }))
						_ => Err(InvalidTimeValue(value))
					}
				}
			[flag, ..] if flag.starts_with("-") => Err(UnknownFlag(flag))
			[target, .. as rest] => Command.star_options(rest, { ..found, names: found.names.append(target) }, previous)
		}

	star_mode : List(Str), StarOptions, Str, Str, StarMode -> Try(StarOptions, StarError)
	star_mode = |rest, found, previous, flag, mode|
		if previous.is_empty() or previous == flag {
			Command.star_options(rest, { ..found, mode }, flag)
		} else {
			Err(ConflictingModes({ first: previous, second: flag }))
		}

	## Native support for roc-star campaigns and growth measurements.
	star_platforms : Str
	star_platforms = "roc-star campaigns and benches require Apple silicon, Linux x64, or Windows x64."

	## Keep an argument legible on one line of a diagnostic.
	quote : Str -> Str
	quote = |arg| {
		shown = arg
			.replace_each("\\", "\\\\")
			.replace_each("\"", "\\\"")
			.replace_each("\r", "\\r")
			.replace_each("\n", "\\n")
			.replace_each("\u(000B)", "\\u(000B)")
			.replace_each("\u(000C)", "\\u(000C)")
			.replace_each("\u(0085)", "\\u(0085)")
			.replace_each("\u(2028)", "\\u(2028)")
			.replace_each("\u(2029)", "\\u(2029)")
		"\"${shown}\""
	}

	names : List(Str) -> Str
	names = |items| Str.join_with(items.map(Command.quote), ", ")

	## How a command is used, for a misused command line.
	synopsis : Str -> Str
	synopsis = |command|
		match command {
			"init" => "Use it as `roc macos.roc init [DIR]`."
			"dev" => "Use it as `roc macos.roc dev`, with no arguments; `roc macos.roc dev --help` describes it."
			"build" | "run" => "Use it as `roc macos.roc ${command} [--target arm64mac|x64mac] [--profile dev|size|speed] [METADATA FLAGS]`; `roc macos.roc ${command} --help` lists the flags."
			"package" => "Use it as `roc macos.roc package [--sign] [--notarize] [--target arm64mac|x64mac] [--profile dev|size|speed] [METADATA FLAGS]`; `roc macos.roc package --help` lists the flags."
			"ci" | "ci package" => "Use it as `roc macos.roc ci package [--target arm64mac|x64mac] [--profile dev|size|speed] [METADATA FLAGS]` or `roc macos.roc ci release`; ci decides how to sign from the secrets that are set. `roc macos.roc ci --help` describes them."
			"test" => "Use it as `roc macos.roc test [--update | --check | --metrics] [--profile dev|size|speed]`."
			"star" => "Use it as `roc macos.roc star [--check | --time SECONDS] [TARGET...]` or `roc macos.roc star --growth`."
			_ => "`roc macos.roc help` describes it."
		}

	## Where a field's value came from, for a sentence.
	source : Str, [File, Flag] -> Str
	source = |field, from|
		match from {
			Flag => "--${field.replace_each("_", "-")}"
			File => "${Meta.file}'s ${field}"
		}

	## Why a field's value is refused.
	bad_field : Str, Str, [File, Flag] -> Str
	bad_field = |field, value, from| {
		given = "${Command.source(field, from)}, \"${value}\","
		match field {
			"id" => "${given} is not a bundle identifier: it needs two or more parts separated by dots, made of letters, digits and hyphens, such as com.example.counter."
			"version" => "${given} is not a version: write one to three whole numbers separated by dots, such as 1.2.0, with no v, and optionally a pre-release suffix, such as 1.2.0-beta.1."
			"build" => "${given} is not a build number: write one to three whole numbers separated by dots, such as 7 or 1.2.0, with no suffix."
			"minimum_macos" => "${given} is not a macOS version this platform runs on: write ${Meta.oldest_macos} or later, such as 26.0."
			"category" => "${given} is not an App Store category: write public.app-category. and the category's name, such as public.app-category.utilities."
			_ => "${given} holds a control character, such as a tab or a line break, which an app's ${field} cannot."
		}
	}

	## The diagnostic and exit code for a misused command line.
	explain : ParseError -> { text : Str, code : I32 }
	explain = |problem|
		match problem {
			UnknownCommand(command) => { code: 2, text: "There is no command ${Command.quote(command)}. The commands are init, build, run, dev, test, star, package and ci; `roc macos.roc help` describes them." }
			UnexpectedArguments({ command, extra }) if ["init", "dev", "star", "ci release"].contains(command) and extra.contains("--profile") =>
				{ code: 2, text: "`roc macos.roc ${command}` does not accept `--profile`." }
			UnexpectedArguments({ command, extra }) => { code: 2, text: "${command} does not take ${Str.join_with(extra.map(Command.quote), " ")}. ${Command.synopsis(command)}" }
			StarProblem(error) => { code: 2, text: Command.explain_star(error) }
			UnknownProfile(given) => { code: 2, text: "`--profile` accepts `dev`, `size`, or `speed`, and ${Command.quote(given)} is unknown." }
			MissingProfileValue => { code: 2, text: "`--profile` needs `dev`, `size`, or `speed`." }
			DuplicateProfile => { code: 2, text: "Use `--profile` only once per command." }
			UnknownTarget(given) => { code: 2, text: "--target is arm64mac (Apple silicon Macs) or x64mac (Intel Macs), not ${Command.quote(given)}: leave it out to build a universal app, which runs on both." }
		}

	## Explain errors from executing a command.
	explain_failure : _ -> { text : Str, code : I32 }
	explain_failure = |problem|
		match problem {
			BadField({ field, value, from }) => { code: if (from == Flag) 2 else 1, text: Command.bad_field(field, value, from) }
			MetaMalformed({ line, expected }) => { code: 1, text: "${Meta.file} is not the JSON object the tool reads: on line ${U64.to_str(line)} it expected ${expected}. It holds one object of text fields, such as { \"version\": \"1.2.0\" }." }
			MetaNotText({ field, line }) => { code: 1, text: "${Meta.file}'s ${field}, on line ${U64.to_str(line)}, is not text: write it in double quotes, as \"${field}\": \"...\"." }
			MetaUnknownField(field) => { code: 1, text: "${Meta.file} has a field \"${field}\", which the tool does not know: the fields are ${Str.join_with(Meta.names, ", ")}." }
			MetaDuplicate(field) => { code: 1, text: "${Meta.file} gives ${field} twice: keep one of them." }
			BadSignTool(tool) => { code: 1, text: "MACOS_SIGN_TOOL is \"${tool}\", and the signing tools are codesign and rcodesign: set it to one of them, or unset it to use the one here." }
			SignToolMissing(tool) => { code: 1, text: "MACOS_SIGN_TOOL names ${tool}, which is not ${if (tool == "codesign") "here: codesign is on Macs only" else "on PATH"}: install it, or unset MACOS_SIGN_TOOL." }
			NoDeveloperId(why) => { code: 1, text: "Signing with a Developer ID needs your certificate: ${why}. `roc macos.roc package --help` describes it." }
			NoP12File(path) => { code: 1, text: "MACOS_SIGN_P12 names ${path}, and there is no such file: it is the path of your Developer ID Application certificate, exported as a .p12 file." }
			NoP12Password => { code: 1, text: "MACOS_SIGN_P12 names a certificate, but MACOS_SIGN_P12_PASSWORD is not set: set it to the password the .p12 file was exported with." }
			NoNotaryKey(missing) => { code: 1, text: "Notarizing needs an App Store Connect API key, and ${Str.join_with(missing, ", ")} ${if (missing.len() == 1) "is" else "are"} not set. `roc macos.roc package --help` describes them." }
			NoNotaryKeyFile(path) => { code: 1, text: "MACOS_NOTARY_KEY names ${path}, and there is no such file: set it to your API key's .p8 file, or to the file's contents." }
			NotaryToolMissing => { code: 1, text: "Notarizing from the keychain uses xcrun notarytool, which is not on PATH: install Xcode's command line tools (xcode-select --install), or sign with MACOS_SIGN_P12 and rcodesign instead." }
			BadSourceDateEpoch(text) => { code: 1, text: "SOURCE_DATE_EPOCH is \"${text}\", which is not a number of seconds since 1970: set it to one, such as the last commit's time (git log -1 --format=%ct), or unset it." }
			StepFailed(shown) => { code: 1, text: "Packaging stopped: `${shown}` failed, with its report above." }
			CannotZip(why) => { code: 1, text: "package could not zip the app: roc-zip refused it with ${why}." }
			NoReleaseVersion(ref) => { code: 1, text: "ci package needs a version, and this run has none: it is for ${ref}, not a tag such as v1.0.0. Push a tag, or give one with --version or RELEASE_VERSION." }
			PartialNotaryKey(missing) => { code: 1, text: "Some of the notary key's secrets are set, but not ${Str.join_with(missing, " or ")}: set all three to notarize, or none to sign without notarizing." }
			BadP12Base64 => { code: 1, text: "MACOS_SIGN_P12_BASE64 is not base64: set it to the .p12 file's base64, as `base64 -i developer-id.p12` prints it." }
			NoRcodesignHere => { code: 1, text: "Signing here needs rcodesign, and it is not released for this system: install it and put it on PATH." }
			RcodesignDownload(url) => { code: 1, text: "Could not download rcodesign from ${url}: curl's report is above." }
			RcodesignChecksum({ archive, expected, actual }) => { code: 1, text: "The downloaded ${archive} has SHA-256 ${actual}, not ${expected}, so it was not used." }
			RcodesignUnpack(file) => { code: 1, text: "Could not unpack rcodesign from ${file}: tar's report is above." }
			NotATag(ref) => { code: 1, text: "ci release attaches the zip to a pushed tag's release, and this run is for ${ref}: run it for a tag such as v1.0.0." }
			NoRepository => { code: 1, text: "ci release needs GITHUB_REPOSITORY, the owner/name of the repository whose release it adds to, which GitHub Actions sets." }
			GhMissing => { code: 1, text: "ci release uploads with GitHub's gh, which is not on PATH: install it (GitHub's runners have it)." }
			LinkInBundle(path) => { code: 1, text: "${path} is a symbolic link, which package does not zip: copy the file it names into assets/ instead." }
			NoMainRoc => { code: 1, text: "There is no src/main.roc here, so there is no app to build. Run this from your app's directory, or create an app with `roc macos.roc init my-app`." }
			ExpectsFailed(entry) => { code: 1, text: "roc test ${entry} failed, so the specs did not run: its report is above. Fix the expect, or the code it checks, and run test again." }
			NoStarSuite(path) => { code: 1, text: "There is no ${path} here, so star has no suite to run." }
			StarNotHere => { code: 1, text: Command.star_platforms }
			StarStepFailed(command) => { code: 1, text: "`${command}` failed, with its report above." }
			UnknownStarTargets({ unknown, known }) => { code: 2, text: "star could not find ${Command.names(unknown)} in tests/star/correctness.roc (available targets are ${if (known.is_empty()) "none" else Command.names(known)})." }
			NoStarTargets => { code: 1, text: "tests/star/correctness.roc has no targets for this mode." }
			StarWrongMode({ selected, allowed }) => { code: 2, text: "star cannot run ${Command.names(selected)} in this mode (available targets are ${if (allowed.is_empty()) "none" else Command.names(allowed)})." }
			StarFailed(failed) => { code: 1, text: "roc-star reported failures for ${Command.names(failed)}, with reports and any saved input paths above." }
			BuildFailed => { code: 1, text: "The build failed: the compiler's report is above." }
			NotAMac({ command, system, bundle }) =>
				match command {
					"run" =>
						{ code: 1, text: "Built ${bundle}, but this is ${system}, and the app runs only on a Mac: copy ${bundle} to one and open it there." }
					_ => { code: 1, text: "The specs run the app, which runs only on a Mac, and this is ${system}, so test cannot run them here; `roc macos.roc test --check` parses them on any system, and `roc macos.roc build` builds the app." }
				}
			DevNotAMac(system) => { code: 1, text: "dev starts the app, which runs only on a Mac, and this is ${system}, so it cannot start it here. `roc macos.roc build` builds the app on any system." }
			NotThisMac({ bundle, mac, built }) => { code: 1, text: "Built ${bundle} for ${built}, which this Mac, one of the ${mac}, cannot run: build it with --target x64mac, or without --target for a universal app." }
			NotUniversal(_) => { code: 1, text: "roc build did not write one Mac program for Apple silicon and one for Intel in .macos/, so they cannot be joined into the app's universal program: build again, and report it if it recurs." }
			DevFailed({ how, code, entry }) => { code, text: "roc ${entry} ${how}: its output is above." }
			NoCases => { code: 1, text: "There is nothing to test: tests/specs/ holds no (test ...) spec. `roc macos.roc init` writes tests/specs/presets.scm as an example, and `roc macos.roc test --help` describes them." }
			CasesFailed({ failed, total }) => { code: 1, text: "${failed.len().to_str()} of ${U64.to_str(total)} specs failed: ${Str.join_with(failed, ", ")}. If the app changed on purpose, rewrite their dumps with `roc macos.roc test --update`." }
			SpecsInvalid({ invalid, total }) => { code: 1, text: "${U64.to_str(invalid)} of ${U64.to_str(total)} specs could not be parsed, at the places above; `roc macos.roc test --help` describes the form." }
			AppFailed(how) => { code: 1, text: "The app ${how}: its output is above." }
			AssetsNotADirectory => { code: 1, text: "assets is not a directory: the app's images and other files go in a directory named assets in the app's directory." }
			TwoIcons => { code: 1, text: "assets/ holds both icon.png and icon.icns, and an app has one icon: remove one of them." }
			BadIcon(NotPng) => { code: 1, text: "assets/icon.png is not a PNG file, so it cannot be the app's icon: save it as a PNG, 1024 by 1024 pixels." }
			BadIcon(NotSquare({ width, height })) => { code: 1, text: "assets/icon.png is ${U32.to_str(width)} by ${U32.to_str(height)} pixels, and an app's icon is square: make it 1024 by 1024 pixels." }
			BadIcon(UnsupportedSize(size)) => { code: 1, text: "assets/icon.png is ${U32.to_str(size)} pixels square, and an app's icon is 16, 32, 64, 128, 256, 512 or 1024: make it 1024 by 1024 pixels." }
			BadIcon(NotIcns) => { code: 1, text: "assets/icon.icns is not an .icns file, so it cannot be the app's icon: use a 1024 by 1024 pixel assets/icon.png instead." }
			InitWouldOverwrite(path) => { code: 1, text: "${path} already exists, so init changed nothing: it only creates files that are not there yet. Choose a new directory, for example `roc macos.roc init my-app`." }
			NoToolToCopy(dir) => { code: 1, text: "init copies macos.roc into the new app, but there is no macos.roc in this directory, so ${dir} was not created. Run init from the directory that holds macos.roc." }
			other => { code: 1, text: "macos.roc stopped on an error it did not expect: ${Str.inspect(other)}" }
		}
	explain_star : StarError -> Str
	explain_star = |problem|
		match problem {
			UnknownFlag(flag) => "Unknown star flag ${Command.quote(flag)} (see `roc macos.roc star --help` for valid flags)."
			MissingTimeValue => "star --time needs a positive whole number of seconds."
			InvalidTimeValue(value) => "star --time needs a positive whole number of seconds, and ${Command.quote(value)} is invalid."
			ConflictingModes({ first, second }) => "star accepts one mode, so choose either ${first} or ${second}."
			TargetsNotAllowedForGrowth => "star --growth measures the entire performance suite and takes no target names."
		}

}

## No flags given.
nothing : Command.PackageOptions
nothing = { fields: Meta.none, sign: Bool.False, notarize: Bool.False, how: Universal, profile: Speed }

## Each command line names its command, with the defaults filled in.
expect {
	actual = [[], ["help"], ["init"], ["init", "my-app"], ["build"], ["run", "--id", "org.me.app", "--name", "My App"], ["dev"], ["test"], ["test", "--update"]].map(Command.parse)
	expected = [Ok(Help), Ok(Help), Ok(Init(".")), Ok(Init("my-app")), Ok(Build({ fields: Meta.none, how: Universal, profile: Speed })), Ok(Run({ fields: { ..Meta.none, id: "org.me.app", name: "My App" }, how: Universal, profile: Dev })), Ok(Dev), Ok(Test({ update: Bool.False, check: Bool.False, metrics: Bool.False, profile: Dev })), Ok(Test({ update: Bool.True, check: Bool.False, metrics: Bool.False, profile: Dev }))]
	actual == expected
}

## package takes the metadata flags, --sign and --notarize, in any order.
expect {
	actual = [["package"], ["package", "--version", "1.2.0", "--sign"], ["package", "--notarize", "--minimum-macos", "13.0", "--build", "7"]].map(Command.parse)
	expected = [
		Ok(Package(nothing)),
		Ok(Package({ ..nothing, fields: { ..Meta.none, version: "1.2.0" }, sign: Bool.True })),
		Ok(Package({ ..nothing, fields: { ..Meta.none, minimum_macos: "13.0", build: "7" }, notarize: Bool.True })),
	]
	actual == expected
}

## --target builds one Mac's thin program, for build, run, package and ci
## package alike; a target that is not a Mac's is refused, and test and dev
## take none.
expect {
	actual = [["build", "--target", "x64mac"], ["run", "--target", "arm64mac", "--version", "1.2.0"], ["package", "--sign", "--target", "x64mac"], ["ci", "package", "--target", "arm64mac"], ["build", "--target", "x64v1mac"], ["build", "--target"], ["test", "--target", "x64mac"]].map(Command.parse)
	expected = [
		Ok(Build({ fields: Meta.none, how: Native("x64mac"), profile: Speed })),
		Ok(Run({ fields: { ..Meta.none, version: "1.2.0" }, how: Native("arm64mac"), profile: Dev })),
		Ok(Package({ ..nothing, sign: Bool.True, how: Native("x64mac") })),
		Ok(CiPackage({ fields: Meta.none, how: Native("arm64mac"), profile: Speed })),
		Err(UnknownTarget("x64v1mac")),
		Err(UnexpectedArguments({ command: "build", extra: ["--target"] })),
		Err(UnexpectedArguments({ command: "test", extra: ["--target", "x64mac"] })),
	]
	actual == expected
}

## An unknown target, and a build this Mac cannot run, each say what to do.
expect {
	explained = [Command.explain(UnknownTarget("x86")), Command.explain_failure(NotThisMac({ bundle: "counter.app", mac: "Intel Macs (x64mac)", built: "Apple silicon Macs (arm64mac)" }))]
	explained == [
		{ code: 2, text: "--target is arm64mac (Apple silicon Macs) or x64mac (Intel Macs), not \"x86\": leave it out to build a universal app, which runs on both." },
		{ code: 1, text: "Built counter.app for Apple silicon Macs (arm64mac), which this Mac, one of the Intel Macs (x64mac), cannot run: build it with --target x64mac, or without --target for a universal app." },
	]
}

## A misused command line is refused with what was wrong.
expect {
	actual = [["buld"], ["build", "--watch"], ["run", "--id"], ["init", "a", "b"], ["test", "--record"], ["build", "--sign"], ["package", "--version", "--sign"]].map(Command.parse)
	expected = [
		Err(UnknownCommand("buld")),
		Err(UnexpectedArguments({ command: "build", extra: ["--watch"] })),
		Err(UnexpectedArguments({ command: "run", extra: ["--id"] })),
		Err(UnexpectedArguments({ command: "init", extra: ["a", "b"] })),
		Err(UnexpectedArguments({ command: "test", extra: ["--record"] })),
		Err(UnexpectedArguments({ command: "build", extra: ["--sign"] })),
		Err(UnexpectedArguments({ command: "package", extra: ["--version", "--sign"] })),
	]
	actual == expected
}

## A bad field says which, where it came from, and what is wanted.
expect {
	actual = [
		BadField({ field: "version", value: "v1.0", from: Flag }),
		BadField({ field: "minimum_macos", value: "10.15", from: File }),
		MetaUnknownField("nmae"),
		MetaMalformed({ line: 3.U64, expected: "a comma or the closing }" }),
	].map(Command.explain_failure)
	match actual {
		[flag, file, unknown, malformed] =>
			flag == { code: 2, text: "--version, \"v1.0\", is not a version: write one to three whole numbers separated by dots, such as 1.2.0, with no v, and optionally a pre-release suffix, such as 1.2.0-beta.1." }
				and file.text.starts_with("macos.json's minimum_macos, \"10.15\", is not a macOS version")
				and unknown.text.ends_with("the fields are name, id, version, build, copyright, category, minimum_macos.")
				and malformed.text.starts_with("macos.json is not the JSON object the tool reads: on line 3 it expected a comma or the closing }.")
		_ => Bool.False
	}
}

## Help belongs to an exact known command, and needs no app.
expect Command.commands.all(|command| ["--help", "-h"].all(|flag| Command.parse([command, flag]) == Ok(CommandHelp(command))))

## The removed command is unknown, and star's parse failures reach explain.
expect {
	invalid : Command.ParseError
	invalid = StarProblem(InvalidTimeValue("days"))
	Command.parse(["fuzz"]) == Err(UnknownCommand("fuzz"))
		and Command.parse(["star", "--time"]) == Err(StarProblem(MissingTimeValue))
		and Command.explain(invalid).code == 2
}

## Command-line diagnostics put line breaks in quoted arguments on one line.
expect {
	problems : List(Command.ParseError)
	problems = [
		UnknownCommand("a\nb"),
		UnexpectedArguments({ command: "init", extra: ["a\r\nb"] }),
		UnknownTarget("a\u(2028)b"),
		StarProblem(UnknownFlag("--a\u(2029)b")),
		StarProblem(UnknownFlag("--a\u(000B)b")),
		StarProblem(UnknownFlag("--a\u(000C)b")),
	]
	problems.all(
		|problem| {
			explained = Command.explain(problem)
			explained.code == 2 and !explained.text.is_empty() and ["\n", "\r", "\u(000B)", "\u(000C)", "\u(2028)", "\u(2029)"].all(|separator| !explained.text.contains(separator))
		},
	)
}

## A help flag never turns an unknown command or extra arguments into help.
expect {
	actual = [["bogus", "--help"], ["init", "my-app", "--help"], ["build", "--watch", "--help"], ["test", "--update", "--help"]].map(Command.parse)
	expected = [Err(UnknownCommand("bogus")), Err(UnexpectedArguments({ command: "init", extra: ["my-app", "--help"] })), Err(UnexpectedArguments({ command: "build", extra: ["--watch", "--help"] })), Err(UnexpectedArguments({ command: "test", extra: ["--update", "--help"] }))]
	actual == expected
}

## Every failure is a sentence, and a misused command line exits with 2.
expect {
	explained = [UnknownCommand("x"), UnexpectedArguments({ command: "test", extra: ["-v"] })].map(Command.explain).concat([BadField({ field: "id", value: "x", from: Flag }), NoMainRoc, NotAMac({ command: "run", system: "Linux", bundle: "counter.app" }), CasesFailed({ failed: ["reset"], total: 2 })].map(Command.explain_failure))
	run_elsewhere = explained.drop_first(4).first().map_ok(|e| e.text)
	explained.map(|e| e.code) == [2, 2, 2, 1, 1, 1] and run_elsewhere == Ok("Built counter.app, but this is Linux, and the app runs only on a Mac: copy counter.app to one and open it there.")
}

## An icon that cannot be used says why, in its own words.
expect {
	explained = [BadIcon(NotSquare({ width: 1024.U32, height: 512.U32 })), BadIcon(UnsupportedSize(100.U32)), TwoIcons].map(|problem| Command.explain_failure(problem).text)
	explained.all(|text| text.starts_with("assets/")) and explained.first() == Ok("assets/icon.png is 1024 by 512 pixels, and an app's icon is square: make it 1024 by 1024 pixels.")
}

## ci packages with metadata flags and decides signing itself; ci release takes nothing.
expect {
	actual = [["ci", "package"], ["ci", "package", "--version", "1.0.0-beta.1"], ["ci", "release"], ["ci", "package", "--sign"], ["ci", "release", "--draft"], ["ci"]].map(Command.parse)
	expected = [
		Ok(CiPackage({ fields: Meta.none, how: Universal, profile: Speed })),
		Ok(CiPackage({ fields: { ..Meta.none, version: "1.0.0-beta.1" }, how: Universal, profile: Speed })),
		Ok(CiRelease),
		Err(UnexpectedArguments({ command: "ci package", extra: ["--sign"] })),
		Err(UnexpectedArguments({ command: "ci", extra: ["release", "--draft"] })),
		Err(UnexpectedArguments({ command: "ci", extra: [] })),
	]
	actual == expected
}

## dev takes no arguments: the metadata flags belong to the .app, which it
## does not make, and `--` with arguments after it is refused, not passed on.
expect {
	actual = [["dev", "--id", "org.me.app"], ["dev", "main.roc"], ["dev", "-h"]].map(Command.parse)
	expected = [Err(UnexpectedArguments({ command: "dev", extra: ["--id", "org.me.app"] })), Err(UnexpectedArguments({ command: "dev", extra: ["main.roc"] })), Ok(CommandHelp("dev"))]
	actual == expected
}

## dev elsewhere points at build; a failed run keeps roc's exit code.
expect {
	explained = [DevNotAMac("Linux"), DevFailed({ how: "exited with code 3", code: 3, entry: "src/main.roc" })].map(Command.explain_failure)
	explained == [
		{ code: 1, text: "dev starts the app, which runs only on a Mac, and this is Linux, so it cannot start it here. `roc macos.roc build` builds the app on any system." },
		{ code: 3, text: "roc src/main.roc exited with code 3: its output is above." },
	]
}

## Every build command accepts a profile alongside its own options.
expect {
	actual = [
		["build", "--profile", "dev", "--target", "arm64mac"],
		["run", "--name", "Example", "--profile", "speed"],
		["package", "--version", "1.2.0", "--profile", "size", "--sign"],
		["ci", "package", "--profile", "dev", "--version", "1.2.0"],
		["test", "--profile", "speed", "--update"],
		["test", "--metrics", "--profile", "size"],
	].map(Command.parse)
	expected = [
		Ok(Build({ fields: Meta.none, how: Native("arm64mac"), profile: Dev })),
		Ok(Run({ fields: { ..Meta.none, name: "Example" }, how: Universal, profile: Speed })),
		Ok(Package({ ..nothing, fields: { ..Meta.none, version: "1.2.0" }, sign: Bool.True, profile: Size })),
		Ok(CiPackage({ fields: { ..Meta.none, version: "1.2.0" }, how: Universal, profile: Dev })),
		Ok(Test({ profile: Speed, update: Bool.True, check: Bool.False, metrics: Bool.False })),
		Ok(Test({ profile: Size, update: Bool.False, check: Bool.False, metrics: Bool.True })),
	]
	actual == expected
}

## A profile needs a known value, can only be given once, and belongs to build commands.
expect {
	invalid = [
		["build", "--profile"],
		["test", "--profile", "--metrics"],
		["package", "--profile", "fast"],
		["ci", "package", "--profile", "size", "--version", "1", "--profile", "speed"],
	].map(Command.parse)
	unsupported =
		[["init"], ["dev"], ["fmt"], ["ci", "release"], ["star"]]
			.map(|args| Command.parse(args.concat(["--profile", "dev"])))
	invalid == [Err(MissingProfileValue), Err(MissingProfileValue), Err(UnknownProfile("fast")), Err(DuplicateProfile)]
		and unsupported == [
			Err(UnexpectedArguments({ command: "init", extra: ["--profile", "dev"] })),
			Err(UnexpectedArguments({ command: "dev", extra: ["--profile", "dev"] })),
			Err(UnknownCommand("fmt")),
			Err(UnexpectedArguments({ command: "ci release", extra: ["--profile", "dev"] })),
			Err(UnexpectedArguments({ command: "star", extra: ["--profile", "dev"] })),
		]
		and Command.explain(UnexpectedArguments({ command: "ci release", extra: ["--profile", "dev"] })) == { code: 2, text: "`roc macos.roc ci release` does not accept `--profile`." }
		and Command.explain(UnknownProfile("fast")) == { code: 2, text: "`--profile` accepts `dev`, `size`, or `speed`, and \"fast\" is unknown." }
}
