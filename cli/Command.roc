import BuildProfile
import Dev
import Meta
import Observe
import Observing
import PlatformOverride
import Record
import Spec
import Variant

## The command line accepted by the installed tool and its error messages.
Command := [].{

	## The command name used in help and diagnostics.
	tool_name : Str
	tool_name = "roc run macos"

	init_usage : Str
	init_usage = "${Command.tool_name} init [--simple] [DIR] [--platform PLATFORM]"

	## What the user asked for.
	Request : [Help, CommandHelp(Str), Init(Initialized), Build(Built), Run({ build : Built, observing : Observing.Observing }), Dev(Developed), Test(Tested), Record(Record.Options), Observe(Observe.Invocation), Star(StarOptions), Package(PackageOptions), CiPackage(Built), CiRelease]

	## Which example supplies the new app's files.
	Template : [Starter, Simple]

	## Where to create the app and which platform its header declares.
	Initialized : { dir : Str, override : PlatformOverride.Choice, template : Template }

	## What `build`, `run` and `ci package` were asked for: the metadata
	## flags, the build profile and the target (universal or one Mac).
	Built : { fields : Meta.Fields, how : BuildMode, profile : BuildProfile.Profile, config : Variant.Option, override : PlatformOverride.Choice }

	Developed : { home : Dev.DevHome, fields : Meta.Fields, config : Variant.Option, override : PlatformOverride.Choice, observing : Observing.Observing }

	## How to run the specs and which build to run them against.
	Tested : { mode : TestMode, failure_shot : Spec.FailureShot, specs : Str, names : List(Str), expects : [RunExpects, SkipExpects], profile : BuildProfile.Profile, config : Variant.Option, override : PlatformOverride.Choice, observing : Observing.Observing }

	## How to handle the selected specs.
	TestMode : [Judge, Update, Measure, Parse]

	## Errors in the test arguments.
	TestError : [ConflictingTestModes({ first : Str, second : Str }), DuplicateFlag(Str), MissingSpecsDir, UnknownFlag(Str)]

	## The commands, in the order `help` lists them.
	commands : List(Str)
	commands = ["init", "build", "run", "dev", "test", "record", "observe", "star", "package", "ci"]

	## What to build by default, or with --target.
	BuildMode : [Native(Str), Universal]

	## The supported Mac targets, in universal build order.
	mac_targets : List(Str)
	mac_targets = ["arm64mac", "x64mac"]

	## The metadata and signing flags for package.
	PackageOptions : { fields : Meta.Fields, sign : Bool, notarize : Bool, how : BuildMode, profile : BuildProfile.Profile, config : Variant.Option, override : PlatformOverride.Choice }

	## The choice of roc-star runner.
	StarMode : [Campaign({ seed : U64, runs : U64 }), Explore({ seconds : U64 }), Examples, Growth]

	## A runner and the targets selected on the command line.
	StarOptions : { mode : StarMode, names : List(Str) }

	## Errors in the arguments to star.
	StarError : [UnknownFlag(Str), MissingTimeValue, InvalidTimeValue(Str), ConflictingModes({ first : Str, second : Str }), TargetsNotAllowedForGrowth]

	RecordArgument : [MissingDemoPath, MissingFormat, BadFormat(Str), MissingWidth, InvalidWidth(Str), DuplicateRecordFlag(Str), ExtraRecordArgument(Str)]

	## Errors in the arguments to the installed tool.
	ParseError : [UnknownCommand(Str), UnexpectedArguments({ command : Str, extra : List(Str) }), UnknownTarget(Str), StarProblem(StarError), TestProblem(TestError), RecordProblem(RecordArgument), UnknownProfile(Str), MissingProfileValue, DuplicateProfile, MissingConfigValue, DuplicateConfig, InvalidPlatform, DuplicatePlatform, BadObserve(Observing.ParseError), ObserveProblem(Observe.Error), DuplicateObserve, DuplicateBundle, ObserveTestPath, ObserveTestMode(Str), InvalidArgumentEncoding]

	## The command the arguments name.
	parse : List(Str) -> Try(Request, ParseError)
	parse = |args|
		match args {
			[] => Ok(Help)
			["help", ..] | ["--help", ..] | ["-h", ..] => Ok(Help)
			[command, "--help"] | [command, "-h"] if Command.commands.contains(command) => Ok(CommandHelp(command))
			["init", .. as rest] => Command.init_options(rest, { dir: "", override: DefaultPlatform, template: Starter }, rest)
			["build", .. as rest] => Command.build_options("build", rest, Speed).map_ok(|{ fields, how, profile, config, override, .. }| Build({ fields, how, profile, config, override }))
			["run", .. as rest] => Command.build_options("run", rest, Dev).map_ok(|{ fields, how, profile, config, override, observing, .. }| Run({ build: { fields, how, profile, config, override }, observing }))
			["package", .. as rest] => Command.build_options("package", rest, Speed).map_ok(|{ fields, how, profile, config, override, sign, notarize, .. }| Package({ fields, how, profile, config, override, sign, notarize }))
			["ci", "package", .. as extra] if extra.contains("--platform") => Err(UnexpectedArguments({ command: "ci package", extra }))
			["ci", "package", .. as rest] => Command.build_options("ci package", rest, Speed).map_ok(|{ fields, how, profile, config, override, .. }| CiPackage({ fields, how, profile, config, override }))
			["ci", "release"] => Ok(CiRelease)
			["ci", "release", .. as extra] if extra.contains("--profile") or extra.contains("--platform") => Err(UnexpectedArguments({ command: "ci release", extra }))
			["dev", .. as rest] => Command.dev_options(rest)
			["observe", .. as rest] => Observe.parse(rest).map_ok(|chosen| Observe(chosen)).map_err(|problem| ObserveProblem(problem))
			["test", .. as rest] => Command.parse_test_args(rest).map_ok(|chosen| Test(chosen))
			["record", .. as rest] => Command.record_options(rest, Record.default, Bool.False, Bool.False).map_ok(|chosen| Record(chosen)).map_err(|problem| RecordProblem(problem))
			["star", .. as extra] if extra.contains("--profile") => Err(UnexpectedArguments({ command: "star", extra }))
			["star", .. as rest] => Command.parse_star(rest).map_ok(|chosen| Star(chosen)).map_err(|problem| StarProblem(problem))
			[command, .. as extra] if Command.commands.contains(command) => Err(UnexpectedArguments({ command, extra }))
			[command, ..] => Err(UnknownCommand(command))
		}

	platform_override : Request -> PlatformOverride.Choice
	platform_override = |request|
		match request {
			Init({ override, .. }) => override
			Build({ override, .. }) | Package({ override, .. }) | Test({ override, .. }) => override
			Dev({ override, .. }) | Run({ build: { override, .. }, .. }) => override
			_ => DefaultPlatform
		}

	record_options : List(Str), Record.Options, Bool, Bool -> Try(Record.Options, RecordArgument)
	record_options = |args, chosen, format_set, width_set|
		match args {
			[] if chosen.spec.is_empty() => Err(MissingDemoPath)
			[] => Ok(chosen)
			["--format", ..] if format_set => Err(DuplicateRecordFlag("--format"))
			["--format", "gif", .. as rest] => Command.record_options(rest, { ..chosen, format: Gif }, Bool.True, width_set)
			["--format", "png", .. as rest] => Command.record_options(rest, { ..chosen, format: Png }, Bool.True, width_set)
			["--format", value, ..] if !value.starts_with("--") => Err(BadFormat(value))
			["--format", ..] => Err(MissingFormat)
			["--width", ..] if width_set => Err(DuplicateRecordFlag("--width"))
			["--width", value, .. as rest] if !value.starts_with("--") => Command.record_options(rest, { ..chosen, width: Record.width(value)? }, format_set, Bool.True)
			["--width", ..] => Err(MissingWidth)
			[spec, .. as rest] if chosen.spec.is_empty() and !spec.is_empty() and !spec.starts_with("-") => Command.record_options(rest, { ..chosen, spec }, format_set, width_set)
			[extra, ..] => Err(ExtraRecordArgument(extra))
		}

	init_options : List(Str), Initialized, List(Str) -> Try(Request, ParseError)
	init_options = |args, found, original|
		match args {
			[] => Ok(Init({ ..found, dir: if (found.dir.is_empty()) "." else found.dir }))
			["--simple", .. as rest] if found.template == Starter =>
				Command.init_options(rest, { ..found, template: Simple }, original)
			["--platform", .. as rest] => {
				{ override, remaining } = Command.platform_option(rest, found.override)?
				Command.init_options(remaining, { ..found, override }, original)
			}
			[value, .. as rest] if found.dir.is_empty() and !value.is_empty() and !value.starts_with("-") =>
				Command.init_options(rest, { ..found, dir: value }, original)
			_ => Err(UnexpectedArguments({ command: "init", extra: original }))
		}

	dev_options : List(Str) -> Try(Request, ParseError)
	dev_options = |args|
		match args.keep_if(|arg| arg == "--bundle").len() {
			0 => Command.bare_options(args, default_dev)
			1 => Command.build_options("dev", args, Dev).map_ok(|{ fields, config, override, observing, .. }| Dev({ home: Bundled, fields, config, override, observing }))
			_ => Err(DuplicateBundle)
		}

	bare_options : List(Str), Developed -> Try(Request, ParseError)
	bare_options = |args, found|
		match args {
			[] => Ok(Dev(found))
			["--platform", .. as rest] => {
				{ override, remaining } = Command.platform_option(rest, found.override)?
				Command.bare_options(remaining, { ..found, override })
			}
			[flag, .. as rest] if Command.is_observe(flag) =>
				Command.bare_options(rest, { ..found, observing: Command.observe_option(flag, found.observing)? })
			extra => Err(UnexpectedArguments({ command: "dev", extra }))
		}

	is_observe : Str -> Bool
	is_observe = |flag| flag == "--observe" or flag.starts_with("--observe=")

	observe_option : Str, Observing.Observing -> Try(Observing.Observing, ParseError)
	observe_option = |flag, previous|
		match previous {
			Recorded(_) => Err(DuplicateObserve)
			Unrecorded if flag == "--observe" => Ok(Recorded(Observing.default))
			Unrecorded => Observing.parse(flag.drop_prefix("--observe=")).map_ok(|settings| Recorded(settings)).map_err(|problem| BadObserve(problem))
		}

	test_observe : Tested -> Try(Tested, ParseError)
	test_observe = |found|
		match found.observing {
			Recorded({ to: At(_), .. }) => Err(ObserveTestPath)
			Recorded(_) if found.mode == Parse => Err(ObserveTestMode("--check"))
			Recorded(_) if found.mode == Update => Err(ObserveTestMode("--update"))
			_ => Ok(found)
		}

	platform_option : List(Str), PlatformOverride.Choice -> Try({ override : PlatformOverride.Choice, remaining : List(Str) }, ParseError)
	platform_option = |args, previous|
		if previous != DefaultPlatform {
			Err(DuplicatePlatform)
		} else {
			match args {
				[value, .. as remaining] if !value.trim().is_empty() and !value.starts_with("--") => Ok({ override: ReplacePlatform(value), remaining })
				_ => Err(InvalidPlatform)
			}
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

	config_option : List(Str), Variant.Option -> Try({ config : Variant.Option, remaining : List(Str) }, ParseError)
	config_option = |args, previous|
		if previous != DefaultVariant {
			Err(DuplicateConfig)
		} else {
			match args {
				[value, .. as remaining] => Ok({ config: ConfigName(value), remaining })
				_ => Err(MissingConfigValue)
			}
		}

	build_options : Str, List(Str), BuildProfile.Profile -> Try(LaunchOptions, ParseError)
	build_options = |command, args, default|
		Command.options(command, args, { fields: Meta.none, sign: Bool.False, notarize: Bool.False, how: Universal, profile: default, config: DefaultVariant, override: DefaultPlatform, observing: Unrecorded }, Err(Default))

	## Parse flags and optional spec names, keeping the first occurrence of each name.
	parse_test_args : List(Str) -> Try(Tested, ParseError)
	parse_test_args = |args| Command.test_observe(Command.test_options(args, default_test, Err(Default), Bool.False)?)

	test_options : List(Str), Tested, Try(BuildProfile.Profile, [Default]), Bool -> Try(Tested, ParseError)
	test_options = |args, found, chosen, has_specs|
		match args {
			[] => Ok(found)
			["--profile", .. as rest] => {
				{ profile, remaining } = Command.profile_option(rest, chosen)?
				Command.test_options(remaining, { ..found, profile }, Ok(profile), has_specs)
			}
			["--platform", .. as rest] => {
				{ override, remaining } = Command.platform_option(rest, found.override)?
				Command.test_options(remaining, { ..found, override }, chosen, has_specs)
			}
			["--config", .. as rest] => {
				{ config, remaining } = Command.config_option(rest, found.config)?
				Command.test_options(remaining, { ..found, config }, chosen, has_specs)
			}
			["--specs", ..] if has_specs => Err(TestProblem(DuplicateFlag("--specs")))
			["--specs", specs, .. as rest] if !specs.is_empty() and !specs.starts_with("-") =>
				Command.test_options(rest, { ..found, specs }, chosen, Bool.True)
			["--specs", ..] => Err(TestProblem(MissingSpecsDir))
			["--skip-expects", ..] if found.expects == SkipExpects => Err(TestProblem(DuplicateFlag("--skip-expects")))
			["--skip-expects", .. as rest] => Command.test_options(rest, { ..found, expects: SkipExpects }, chosen, has_specs)
			["--screenshot-on-failure", ..] if found.failure_shot == SaveFailureShot => Err(TestProblem(DuplicateFlag("--screenshot-on-failure")))
			["--screenshot-on-failure", .. as rest] => Command.test_options(rest, { ..found, failure_shot: SaveFailureShot }, chosen, has_specs)
			[flag, .. as rest] if ["--update", "--check", "--metrics"].contains(flag) => {
				mode = match flag {
					"--update" => Update
					"--check" => Parse
					_ => Measure
				}
				if found.mode == Judge {
					Command.test_options(rest, { ..found, mode }, chosen, has_specs)
				} else if found.mode == mode {
					Err(TestProblem(DuplicateFlag(flag)))
				} else {
					first = match found.mode {
						Update => "--update"
						Parse => "--check"
						Measure => "--metrics"
						Judge => ""
					}
					Err(TestProblem(ConflictingTestModes({ first, second: flag })))
				}
			}
			[flag, .. as rest] if Command.is_observe(flag) =>
				Command.test_options(rest, { ..found, observing: Command.observe_option(flag, found.observing)? }, chosen, has_specs)
			[flag, ..] if flag.starts_with("-") => Err(TestProblem(UnknownFlag(flag)))
			[name, .. as rest] => {
				selected = if (found.names.contains(name)) found.names else found.names.append(name)
				Command.test_options(rest, { ..found, names: selected }, chosen, has_specs)
			}
		}

	## Select file stems in argument order, reporting every unknown stem together.
	select_specs : List(Str), List(Str) -> Try(List(Str), [UnknownSpecs({ unknown : List(Str), known : List(Str) })])
	select_specs = |requested, known| {
		unknown = requested.drop_if(|name| known.contains(name))
		if !unknown.is_empty() {
			Err(UnknownSpecs({ unknown, known }))
		} else if requested.is_empty() {
			Ok(known)
		} else {
			Ok(requested)
		}
	}

	## The metadata flags and `--target`, which `build`, `run` and `package`
	## take, and `package`'s `--sign` and `--notarize`.
	LaunchOptions : { fields : Meta.Fields, sign : Bool, notarize : Bool, how : BuildMode, profile : BuildProfile.Profile, config : Variant.Option, override : PlatformOverride.Choice, observing : Observing.Observing }
	options : Str, List(Str), LaunchOptions, Try(BuildProfile.Profile, [Default]) -> Try(LaunchOptions, ParseError)
	options = |command, args, found, chosen| {
		packaging = command == "package"
		match args {
			[] => Ok(found)
			["--bundle", .. as rest] if command == "dev" => Command.options(command, rest, found, chosen)
			["--profile", .. as tail] if command != "dev" => {
				{ profile, remaining } = Command.profile_option(tail, chosen)?
				Command.options(command, remaining, { ..found, profile }, Ok(profile))
			}
			["--platform", .. as rest] => {
				{ override, remaining } = Command.platform_option(rest, found.override)?
				Command.options(command, remaining, { ..found, override }, chosen)
			}
			["--config", "--bundle", ..] if command == "dev" => Err(MissingConfigValue)
			["--config", .. as rest] => {
				{ config, remaining } = Command.config_option(rest, found.config)?
				Command.options(command, remaining, { ..found, config }, chosen)
			}
			["--sign", .. as rest] if packaging => Command.options(command, rest, { ..found, sign: Bool.True }, chosen)
			["--notarize", .. as rest] if packaging => Command.options(command, rest, { ..found, notarize: Bool.True }, chosen)
			["--target", value, .. as rest] if command != "dev" => Command.options(command, rest, { ..found, how: Command.target_of(value)? }, chosen)
			[flag, .. as rest] if ["run", "dev"].contains(command) and Command.is_observe(flag) =>
				Command.options(command, rest, { ..found, observing: Command.observe_option(flag, found.observing)? }, chosen)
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

	variants : List(Str) -> Str
	variants = |available| if (available.is_empty()) "there are no variants under config/" else "available variants are ${Command.names(available)}"

	## How a command is used, for a misused command line.
	synopsis : Str -> Str
	synopsis = |command|
		match command {
			"dev" => "Use it as `${Command.tool_name} dev [--platform PLATFORM] [--observe[=SETTINGS]]` or add `--bundle [--config NAME] [METADATA FLAGS]`; `${Command.tool_name} dev --help` describes it."
			"run" => "Use it as `${Command.tool_name} run [--observe[=SETTINGS]] [METADATA FLAGS]`; `${Command.tool_name} run --help` lists the flags."
			"build" => "Use it as `${Command.tool_name} ${command} [--platform PLATFORM] [--target arm64mac|x64mac] [--profile dev|size|speed] [METADATA FLAGS]`; `${Command.tool_name} ${command} --help` lists the flags."
			"package" => "Use it as `${Command.tool_name} package [--platform PLATFORM] [--sign] [--notarize] [--target arm64mac|x64mac] [--profile dev|size|speed] [METADATA FLAGS]`; `${Command.tool_name} package --help` lists the flags."
			"ci" | "ci package" => "Use it as `${Command.tool_name} ci package [--target arm64mac|x64mac] [--profile dev|size|speed] [METADATA FLAGS]` or `${Command.tool_name} ci release`; ci decides how to sign from the secrets that are set. `${Command.tool_name} ci --help` describes them."
			"test" => "Use it as `${Command.tool_name} test [--platform PLATFORM] [--update | --check | --metrics] [--profile dev|size|speed] [--specs DIR] [--skip-expects] [--observe[=SETTINGS]] [--screenshot-on-failure] [NAME...]`."
			"star" => "Use it as `${Command.tool_name} star [--check | --time SECONDS] [TARGET...]` or `${Command.tool_name} star --growth`."
			_ => "`${Command.tool_name} help` describes it."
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
		given = "${Command.source(field, from)}, ${Command.quote(value)},"
		match field {
			"id" => "${given} is not a bundle identifier: it needs two or more parts separated by dots, made of letters, digits and hyphens, such as com.example.counter."
			"version" => "${given} is not a version: write one to three whole numbers separated by dots, such as 1.2.0, with no v, and optionally a pre-release suffix, such as 1.2.0-beta.1."
			"build" => "${given} is not a build number: write one to three whole numbers separated by dots, such as 7 or 1.2.0, with no suffix."
			"minimum_macos" => "${given} is not a macOS version this platform runs on: write ${Meta.oldest_macos} or later, such as 26.0."
			"language" => "${given} is not a language: write its code, such as en, de or pt-BR."
			"category" => "${given} is not an App Store category: write public.app-category. and the category's name, such as public.app-category.utilities."
			"url_schemes" => "${Command.source(field, from)} needs at most 16 distinct URL schemes."
			"document_types" => "${Command.source(field, from)} needs at most 16 document types, each with 1 to 16 types or extensions and a name of 1 to 128 UTF-8 bytes after trimming, without control characters, U+FFFE, or U+FFFF."
			"name" | "copyright" | "local_network" => "${Command.source(field, from)} needs text without control characters, U+FFFE, or U+FFFF."
			_ => "${given} holds a control character, such as a tab or a line break, which an app's ${field} cannot."
		}
	}

	## The diagnostic and exit code for a misused command line.
	explain : ParseError -> { text : Str, code : I32 }
	explain = |problem|
		match problem {
			UnknownCommand(command) => { code: 2, text: "There is no command ${Command.quote(command)}. The commands are init, build, run, dev, test, record, observe, star, package and ci; `${Command.tool_name} help` describes them." }
			UnexpectedArguments({ command, extra }) if ["ci package", "ci release"].contains(command) and extra.contains("--platform") =>
				{ code: 2, text: "`${Command.tool_name} ${command}` refuses `--platform` so released apps use the platform declared in src/main.roc." }
			InvalidPlatform => { code: 2, text: "`--platform` needs a bundle URL or a path to platform/main.roc." }
			ObserveProblem(error) => { code: 2, text: Command.explain_observe(error) }
			BadObserve(NothingToRecord) => { code: 2, text: "Use `sentry` or `signposts` with `to=none`, or omit `to=none` to record a capture." }
			BadObserve(NothingToKeep) => { code: 2, text: "Omit `lossless` and `max=N` when `to=none` disables the capture file." }
			BadObserve(_) => { code: 2, text: "Use `--observe` or `--observe=1` for defaults, or give a comma-separated list of summary, standard or full, signposts, sentry, lossless, max=1 through 1048576, sample=1 through 1000000, buffer=1 through 4096 and a final to=PATH, with each setting at most once." }
			DuplicateBundle => { code: 2, text: "Use `--bundle` only once per command." }
			DuplicateObserve => { code: 2, text: "Use `--observe` only once per command." }
			ObserveTestPath => { code: 2, text: "`test --observe` chooses a separate destination for each spec, so omit `to=PATH`." }
			ObserveTestMode(flag) => { code: 2, text: "`test ${flag}` cannot record a spec, so use `--observe` with `--metrics` or by itself." }
			InvalidArgumentEncoding => { code: 2, text: "Use valid UTF-8 without zero bytes in command-line arguments." }
			DuplicatePlatform => { code: 2, text: "Use `--platform` only once per command." }
			UnexpectedArguments({ command, extra }) if ["init", "dev", "star", "ci release"].contains(command) and extra.contains("--profile") =>
				{ code: 2, text: "`${Command.tool_name} ${command}` does not accept `--profile`." }
			UnexpectedArguments({ command: "init", extra }) =>
				{ code: 2, text: "Use `${Command.init_usage}` with each option and the directory at most once (received ${Str.join_with(extra.map(Command.quote), " ")})." }
			UnexpectedArguments({ command, extra }) => { code: 2, text: "${command} does not take ${Str.join_with(extra.map(Command.quote), " ")}. ${Command.synopsis(command)}" }
			StarProblem(error) => { code: 2, text: Command.explain_star(error) }
			RecordProblem(error) => { code: 2, text: Command.explain_record(error) }
			TestProblem(error) => { code: 2, text: Command.explain_test(error) }
			UnknownProfile(given) => { code: 2, text: "`--profile` accepts `dev`, `size`, or `speed`, and ${Command.quote(given)} is unknown." }
			MissingProfileValue => { code: 2, text: "`--profile` needs `dev`, `size`, or `speed`." }
			MissingConfigValue => { code: 2, text: "`--config` needs the name of a build variant." }
			DuplicateConfig => { code: 2, text: "Use `--config` only once per command." }
			DuplicateProfile => { code: 2, text: "Use `--profile` only once per command." }
			UnknownTarget(given) => { code: 2, text: "--target is arm64mac (Apple silicon Macs) or x64mac (Intel Macs), not ${Command.quote(given)}: leave it out to build a universal app, which runs on both." }
		}

	## Explain errors from executing a command.
	explain_failure : _ -> { text : Str, code : I32 }
	explain_failure = |problem|
		match problem {
			BadField({ field, value, from }) => { code: if (from == Flag) 2 else 1, text: Command.bad_field(field, value, from) }
			MetaMalformed({ line, expected }) => { code: 1, text: "${Meta.file} is not the JSON object the tool reads: on line ${U64.to_str(line)} it expected ${expected}." }
			MetaNotText({ field, line }) => { code: 1, text: "${Meta.file}'s ${field}, on line ${U64.to_str(line)}, needs text in double quotes." }
			MetaUnknownField({ field, line }) => { code: 1, text: "${Meta.file} has an unknown field ${Str.inspect(field)} on line ${U64.to_str(line)}." }
			MetaDuplicate({ field, line }) => { code: 1, text: "${Meta.file} gives ${field} twice, with the second occurrence on line ${U64.to_str(line)}." }
			MetaWrongShape({ field, line, expected }) | MetaInvalid({ field, line, expected }) => { code: 1, text: "${Meta.file}'s ${field}, on line ${U64.to_str(line)}, needs ${expected}." }
			MetaSchemeMalformed({ line, value }) => { code: 1, text: "${Meta.file}'s URL scheme ${Str.inspect(value)}, on line ${U64.to_str(line)}, needs a lower-case ASCII letter followed by 1 to 31 lower-case ASCII letters, digits, plus signs, dots, or hyphens." }
			MetaSchemeReserved({ line, value }) => { code: 1, text: "${Meta.file}'s URL scheme ${Str.inspect(value)}, on line ${U64.to_str(line)}, is reserved for web or system use." }
			MetaUtiMalformed({ line, value }) => { code: 1, text: "${Meta.file}'s uniform type identifier ${Str.inspect(value)}, on line ${U64.to_str(line)}, needs two or more non-empty dot-separated parts of ASCII letters, digits, or hyphens, with at most 255 bytes in total, or to be audio, image or video." }
			MetaSandboxGrant({ line, value, why }) => {
				reason = match why {
					SandboxNeedsNothing => "needs no entitlement in the App Sandbox, so leave it out"
					SandboxRefuses => "doesn't work in the App Sandbox, where a program that the app starts has the app's own limits; remove \"cmd\" and `Grants.cmd`, or remove `sandbox`"
					SandboxUnknown => "is none of \"http\", \"tcp\", \"files\" and \"print\""
				}
				{ code: 1, text: "${Meta.file}'s sandbox lists ${Str.inspect(value)} on line ${U64.to_str(line)}, which ${reason}." }
			}
			SandboxUnsigned => { code: 1, text: "${Meta.file} sets `sandbox`, and only a signature turns the App Sandbox on, but neither codesign nor rcodesign is on PATH: install rcodesign, or package on a Mac." }
			BadSignTool(tool) => { code: 1, text: "MACOS_SIGN_TOOL is ${Command.quote(tool)}, and the signing tools are codesign and rcodesign: set it to one of them, or unset it to use the one here." }
			SignToolMissing(tool) => { code: 1, text: "MACOS_SIGN_TOOL names ${tool}, which is not ${if (tool == "codesign") "here: codesign is on Macs only" else "on PATH"}: install it, or unset MACOS_SIGN_TOOL." }
			NoDeveloperId(why) => { code: 1, text: "Signing with a Developer ID needs your certificate: ${why}. `${Command.tool_name} package --help` describes it." }
			NoP12File(path) => { code: 1, text: "MACOS_SIGN_P12 names ${Command.quote(path)}, and there is no such file: it is the path of your Developer ID Application certificate, exported as a .p12 file." }
			NoP12Password => { code: 1, text: "MACOS_SIGN_P12 names a certificate, but MACOS_SIGN_P12_PASSWORD is not set: set it to the password the .p12 file was exported with." }
			NoNotaryKey(missing) => { code: 1, text: "Notarizing needs an App Store Connect API key, and ${Str.join_with(missing, ", ")} ${if (missing.len() == 1) "is" else "are"} not set. `${Command.tool_name} package --help` describes them." }
			NoNotaryKeyFile(path) => { code: 1, text: "MACOS_NOTARY_KEY names ${Command.quote(path)}, and there is no such file: set it to your API key's .p8 file, or to the file's contents." }
			NotaryToolMissing => { code: 1, text: "Notarizing from the keychain uses xcrun notarytool, which is not on PATH: install Xcode's command line tools (xcode-select --install), or sign with MACOS_SIGN_P12 and rcodesign instead." }
			BadSourceDateEpoch(text) => { code: 1, text: "SOURCE_DATE_EPOCH is ${Command.quote(text)}, which is not a number of seconds since 1970: set it to one, such as the last commit's time (git log -1 --format=%ct), or unset it." }
			StepFailed(shown) => { code: 1, text: "Packaging stopped: `${shown}` failed, with its report above." }
			CannotZip(why) => { code: 1, text: "package could not zip the app: roc-zip refused it with ${why}." }
			NoReleaseVersion(ref) => { code: 1, text: "ci package needs a version, and this run has none: it is for ${Command.quote(ref)}, not a tag such as v1.0.0. Push a tag, or give one with --version or RELEASE_VERSION." }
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
			NoPlatformInHeader => { code: 1, text: "Declare a platform in the app header of src/main.roc to use `--platform`." }
			InvalidPlatformSource(value) => { code: 1, text: "Roc requires a plain platform URL or path without escapes, interpolation or unsupported control characters, so init cannot write ${Command.quote(value)}." }
			NoRelativePlatform(path) => { code: 1, text: "The platform ${Command.quote(path)} cannot be written as a relative path from the new app's src directory." }
			NoMainRoc => { code: 1, text: "There is no src/main.roc here, so there is no app to build. Run this from your app's directory, or create an app with `${Command.tool_name} init my-app`." }
			ExpectsFailed(entry) => { code: 1, text: "roc test ${entry} failed, so the specs did not run: its report is above. Fix the expect, or the code it checks, and run test again." }
			NoStarSuite(path) => { code: 1, text: "There is no ${path} here, so star has no suite to run." }
			StarNotHere => { code: 1, text: Command.star_platforms }
			StarStepFailed(command) => { code: 1, text: "`${command}` failed, with its report above." }
			UnknownStarTargets({ unknown, known }) => { code: 2, text: "star could not find ${Command.names(unknown)} in tests/star/correctness.roc (available targets are ${if (known.is_empty()) "none" else Command.names(known)})." }
			NoStarTargets => { code: 1, text: "tests/star/correctness.roc has no targets for this mode." }
			StarWrongMode({ selected, allowed }) => { code: 2, text: "star cannot run ${Command.names(selected)} in this mode (available targets are ${if (allowed.is_empty()) "none" else Command.names(allowed)})." }
			StarFailed({ failed, reports }) => {
				kept = if (reports.is_empty()) "with its report above" else "and kept what replays them in ${Str.join_with(reports, " and ")}"
				{ code: 1, text: "roc-star reported failures for ${Command.names(failed)}, ${kept}." }
			}
			BuildFailed => { code: 1, text: "The build failed: the compiler's report is above." }
			NotAMac({ command, system, bundle }) =>
				match command {
					"dev" => { code: 1, text: "dev --bundle runs only on a Mac, so use `${Command.tool_name} build` to build the app on ${system}." }
					"run" =>
						{ code: 1, text: "Built ${bundle}, but this is ${system}, and the app runs only on a Mac: copy ${bundle} to one and open it there." }
					_ => { code: 1, text: "The specs run the app, which runs only on a Mac, and this is ${system}, so test cannot run them here; `${Command.tool_name} test --check` checks the app and parses its specs on any system, and `${Command.tool_name} build` builds the app." }
				}
			DevNotAMac(system) => { code: 1, text: "dev starts the app, which runs only on a Mac, and this is ${system}, so it cannot start it here. `${Command.tool_name} build` builds the app on any system." }
			NotThisMac({ bundle, mac, built }) => { code: 1, text: "Built ${bundle} for ${built}, which this Mac, one of the ${mac}, cannot run: build it with --target x64mac, or without --target for a universal app." }
			NotUniversal(_) => { code: 1, text: "roc build did not write one Mac program for Apple silicon and one for Intel in .macos/, so they cannot be joined into the app's universal program: build again, and report it if it recurs." }
			NotStamped({ program, problem: NoRoom }) => { code: 1, text: "Could not give ${Command.quote(program)} a UUID, by which macOS tells apps apart, because its header has no room for one, so report it." }
			NotStamped({ program, problem: why }) => { code: 1, text: "Could not write the macOS SDK version and a UUID into ${Command.quote(program)}, which is not a program as Roc 0.1.0 links it (${Str.inspect(why)}), so build again, and report it if it recurs." }
			DevBundleBusy(path) => { code: 1, text: "Another dev --bundle session holds ${Command.quote(path)}, so wait for it to finish or remove that directory if the tool and its app have stopped." }
			DevBundleUnmanaged(path) => { code: 1, text: "Move ${Command.quote(path)} aside because dev --bundle can only replace its own outputs." }
			DevBundleCleanup(path) => { code: 1, text: "Could not make the development staging directory ${Command.quote(path)} writable for cleanup." }
			DevBundleInterrupted(code) => { code, text: "The development bundle session was interrupted." }
			DevBundleFailed({ bundle, how, code }) => { code, text: "${bundle} ${how} and its output is above." }
			DevFailed({ how, code, entry }) => { code, text: "roc ${entry} ${how}: its output is above." }
			SpecOutput({ spec, problem: reason }) => { code: 1, text: "Could not prepare output for ${Command.quote(spec)} because the tool reports ${reason}." }
			NoSpecsInDir(dir) => { code: 1, text: "Select a directory with runnable .scm specs because ${Command.quote(dir)} has none." }
			UnknownSpecs({ unknown, known }) => { code: 2, text: "test could not find ${Command.names(unknown)} (available spec names without the .scm suffix are ${if (known.is_empty()) "none" else Command.names(known)})." }
			SpecIsDemo(name) => { code: 2, text: "Spec ${Command.quote(name)} is a demo, so use `${Command.tool_name} record SPEC` with its file path." }
			NotADemo(spec) => { code: 2, text: "${Command.quote(spec)} is a test spec, so use `${Command.tool_name} test` to run it." }
			InvalidDemo({ spec, problem: { pos, message } }) =>
				{ code: 1, text: "Could not parse the demo at ${Command.quote(spec)} line ${U64.to_str(pos.line)}, column ${U64.to_str(pos.column)} (${Command.quote(message)})." }
			RecordNotAMac(system) => { code: 1, text: "record runs the app on a Mac, so it cannot record a demo on ${system}." }
			EmptyRecordingFile(path) => { code: 1, text: "The recording output ${Command.quote(path)} is empty." }
			NoFramesCaptured(spec) => { code: 1, text: "The app captured no frames for ${Command.quote(spec)}." }
			DemoFailed({ spec, reason }) => { code: 1, text: "Could not record ${Command.quote(spec)} because ${reason}." }
			RecordingSpecName(name) => { code: 2, text: "Rename ${Command.quote(name)} to give the spec a name other than an empty string, a dot or two dots before the .scm suffix." }
			RecordingDirectory(path) => { code: 1, text: "Spec output needs a directory at ${Command.quote(path)} that is inside the app and free of symbolic links." }
			RecordingBusy(directory) => { code: 1, text: "Another spec run holds ${Command.quote("${directory}/.observe.lock")}, so wait for it to finish or remove that empty directory if both the tool and its app have stopped." }
			RecordingFile(path) => { code: 1, text: "Spec recording cannot replace ${Command.quote(path)} because it is not a regular file." }
			MeasurementsFailed({ failed, total }) => { code: 1, text: "Measurements failed for ${failed.len().to_str()} of ${U64.to_str(total)} specs (${Command.names(failed)}), with details above." }
			CasesFailed({ failed, total }) => { code: 1, text: "${failed.len().to_str()} of ${U64.to_str(total)} specs failed (${Command.names(failed)}), so rerun in `--update` mode with the same spec names and directory if the app changed on purpose." }
			SpecsInvalid({ invalid, total }) => { code: 1, text: "${U64.to_str(invalid)} of ${U64.to_str(total)} specs could not be parsed, at the places above; `${Command.tool_name} test --help` describes the form." }
			AppFailed(how) => { code: 1, text: "The app ${how}: its output is above." }
			AssetsNotADirectory => { code: 1, text: "assets is not a directory: the app's images and other files go in a directory named assets in the app's directory." }
			TwoIcons => { code: 1, text: "assets/ holds both icon.png and icon.icns, and an app has one icon: remove one of them." }
			BadIcon(NotPng) => { code: 1, text: "assets/icon.png is not a PNG file, so it cannot be the app's icon: save it as a PNG, 1024 by 1024 pixels." }
			BadIcon(NotSquare({ width, height })) => { code: 1, text: "assets/icon.png is ${U32.to_str(width)} by ${U32.to_str(height)} pixels, and an app's icon is square: make it 1024 by 1024 pixels." }
			BadIcon(UnsupportedSize(size)) => { code: 1, text: "assets/icon.png is ${U32.to_str(size)} pixels square, and an app's icon is 16, 32, 64, 128, 256, 512 or 1024: make it 1024 by 1024 pixels." }
			BadIcon(NotIcns) => { code: 1, text: "assets/icon.icns is not an .icns file, so it cannot be the app's icon: use a 1024 by 1024 pixel assets/icon.png instead." }
			ToolInstallManifestMissing => { code: 1, text: "Install this release with `roc install macos URL` from its release notes before running `${Command.tool_name} init`." }
			InitWouldOverwrite(path) => { code: 1, text: "${Command.quote(path)} already exists, so init changed nothing: it only creates files that are not there yet. Choose a new directory, for example `${Command.tool_name} init my-app`." }
			InvalidVariant({ name, available }) => { code: 2, text: "Invalid config variant ${Command.quote(name)} (${Command.variants(available)})." }
			UnknownVariant({ name, available }) => { code: 1, text: "Config variant ${Command.quote(name)} is unavailable (${Command.variants(available)})." }
			DevelopmentVariant(name) => { code: 1, text: "Packaging refuses the development config variant ${Command.quote(name)}, so choose a shipping variant." }
			UnsafeVariantFile(path) => { code: 1, text: "Config path ${Command.quote(path)} is unsafe or does not resolve to a file inside its variant." }
			MissingVariantFiles(paths) => { code: 1, text: "Copy the matching example files to ${Command.names(paths)} before using this config variant." }
			VariantIo(detail) => { code: 1, text: "Config selection failed (${Command.quote(detail)})." }
			VariantBusy => { code: 1, text: "Another config selection holds config/.selected.lock, so retry after it finishes." }
			UnmanagedSelection => { code: 1, text: "Move config/selected aside before building because it has no valid tool stamp." }
			VariantRestoreFailed => { code: 1, text: "Could not restore config/selected from config/.selected.lock/previous after publication failed." }
			PublicationBusy(path) => { code: 1, text: "Another build holds ${Command.quote(path)}, so retry after it publishes its outputs." }
			PublicationDestination(path) => { code: 1, text: "Publication cannot replace ${Command.quote(path)} because its file type is unexpected." }
			PublicationRestoreFailed(paths) => { code: 1, text: "Publication could not restore ${Command.names(paths)}, so recover the previous outputs while the publication lock is in place." }
			PublicationCleanupFailed(path) => { code: 1, text: "The new outputs are in place, but publication could not clean up ${Command.quote(path)}." }
			ObserveFailed(error) => { code: 1, text: Command.explain_observe(error) }
			VariantReplaced(name) => { code: 1, text: "Another selection replaced config ${Command.quote(name)} during compilation, so rerun the command." }
			other => { code: 1, text: "${Command.tool_name} stopped on an error it did not expect: ${Str.inspect(other)}" }
		}
	explain_observe : Observe.Error -> Str
	explain_observe = |problem|
		match problem {
			MissingCapture => "Give `observe` a capture path or use `observe --list` to list the queries."
			CaptureNotFound(path) => "The capture ${Command.quote(path)} does not exist."
			CaptureIsDirectory(path) => "The capture path ${Command.quote(path)} is a directory, so give a SQLite file."
			CompareTargetNotFound(path) if path.is_empty() => "Give `observe CAPTURE compare` the path to a second capture."
			GrowthSizesMissing => "Give `observe SMALL growth MEDIUM LARGE` the captures of one spec at its three sizes."
			CompareTargetNotFound(path) => "The comparison capture ${Command.quote(path)} does not exist."
			UnknownQuery(name) => "The observatory query ${Command.quote(name)} is unknown, so choose ${Str.join_with(Observe.query_names, ", ")} or use `--seq SEQ`."
			InvalidSeq(raw) => "Give `--seq` a positive whole number up to 18446744073709551615, since ${Command.quote(raw)} is invalid."
			UnexpectedArguments(args) => "Unexpected arguments ${Command.names(args)}, so see `${Command.tool_name} observe --help` for the accepted forms."
			FramesUnavailable => "This capture lacks surface frame identities, so record a new session at standard or full detail to inspect frame pacing."
			SpecStepsUnavailable => "This capture lacks the columns for measured spec work, so record the spec again with a current host to inspect it."
			MissingSpec(capture) => "Give `observe --judge` the spec that made ${Command.quote(capture)}, after the capture."
			BadSpec(found) => "The spec has a problem at ${found}."
			JudgedToFail(count) => if (count == 1) "One recording failed." else "${count.to_str()} recordings failed."
			OtherSchema({ found, wanted }) => "This capture has schema ${found}, and this version of the tool reads schema ${wanted}, so record it again."
			SqliteMissing => "Install the `sqlite3` program on PATH, or read the SQL files in `${Observe.queries_dir}/` with another SQLite client."
			QueryFailed({ query, exit_code, stderr }) => "SQLite query ${Command.quote(query)} failed (code ${exit_code.to_str()}, ${Command.quote(stderr)})."
			QueryFilesFailed(detail) => "Could not write the SQL pack to `${Observe.queries_dir}/` (${Command.quote(detail)})."
		}

	explain_record : RecordArgument -> Str
	explain_record = |problem|
		match problem {
			MissingDemoPath => "Give `${Command.tool_name} record` one demo spec path."
			MissingFormat => "`--format` needs `gif` or `png`."
			BadFormat(format) => "`--format` accepts `gif` or `png`, and ${Command.quote(format)} is unknown."
			MissingWidth => "`--width` needs a whole number from 16 through 3840."
			InvalidWidth(width) => "`--width` must be a whole number from 16 through 3840, and ${Command.quote(width)} is invalid."
			DuplicateRecordFlag(flag) => "Use `${flag}` only once per record command."
			ExtraRecordArgument(extra) => "record does not accept ${Command.quote(extra)} (see `${Command.tool_name} record --help`)."
		}

	explain_test : TestError -> Str
	explain_test = |problem|
		match problem {
			ConflictingTestModes({ first, second }) => "test accepts one mode, so choose either ${first} or ${second}."
			DuplicateFlag(flag) => "Use ${flag} only once per test command."
			MissingSpecsDir => "`--specs` needs a directory containing spec files."
			UnknownFlag(flag) => "Unknown test flag ${Command.quote(flag)} (see `${Command.tool_name} test --help` for valid flags)."
		}

	explain_star : StarError -> Str
	explain_star = |problem|
		match problem {
			UnknownFlag(flag) => "Unknown star flag ${Command.quote(flag)} (see `${Command.tool_name} star --help` for valid flags)."
			MissingTimeValue => "star --time needs a positive whole number of seconds."
			InvalidTimeValue(value) => "star --time needs a positive whole number of seconds, and ${Command.quote(value)} is invalid."
			ConflictingModes({ first, second }) => "star accepts one mode, so choose either ${first} or ${second}."
			TargetsNotAllowedForGrowth => "star --growth measures the entire performance suite and takes no target names."
		}

}

## No flags given.
nothing : Command.PackageOptions
nothing = { fields: Meta.none, sign: Bool.False, notarize: Bool.False, how: Universal, profile: Speed, config: DefaultVariant, override: DefaultPlatform }

default_dev : Command.Developed
default_dev = { home: Bare, fields: Meta.none, config: DefaultVariant, override: DefaultPlatform, observing: Unrecorded }

## The usual test runs every spec after the app's expects.
default_test : Command.Tested
default_test = { mode: Judge, failure_shot: NoFailureShot, specs: "tests/specs", names: [], expects: RunExpects, profile: Dev, config: DefaultVariant, override: DefaultPlatform, observing: Unrecorded }

## Each command line names its command, with the defaults filled in.
expect {
	actual = [[], ["help"], ["init"], ["init", "my-app"], ["build"], ["run", "--id", "org.me.app", "--name", "My App"], ["dev"], ["test"], ["test", "--update"]].map(Command.parse)
	expected = [Ok(Help), Ok(Help), Ok(Init({ dir: ".", override: DefaultPlatform, template: Starter })), Ok(Init({ dir: "my-app", override: DefaultPlatform, template: Starter })), Ok(Build({ fields: Meta.none, how: Universal, profile: Speed, config: DefaultVariant, override: DefaultPlatform })), Ok(Run({ build: { fields: { ..Meta.none, id: "org.me.app", name: "My App" }, how: Universal, profile: Dev, config: DefaultVariant, override: DefaultPlatform }, observing: Unrecorded })), Ok(Dev(default_dev)), Ok(Test(default_test)), Ok(Test({ ..default_test, mode: Update }))]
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
		Ok(Build({ fields: Meta.none, how: Native("x64mac"), profile: Speed, config: DefaultVariant, override: DefaultPlatform })),
		Ok(Run({ build: { fields: { ..Meta.none, version: "1.2.0" }, how: Native("arm64mac"), profile: Dev, config: DefaultVariant, override: DefaultPlatform }, observing: Unrecorded })),
		Ok(Package({ ..nothing, sign: Bool.True, how: Native("x64mac") })),
		Ok(CiPackage({ fields: Meta.none, how: Native("arm64mac"), profile: Speed, config: DefaultVariant, override: DefaultPlatform })),
		Err(UnknownTarget("x64v1mac")),
		Err(UnexpectedArguments({ command: "build", extra: ["--target"] })),
		Err(TestProblem(UnknownFlag("--target"))),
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
		Err(TestProblem(UnknownFlag("--record"))),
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
		MetaUnknownField({ field: "nmae", line: 2.U64 }),
		MetaMalformed({ line: 3.U64, expected: "a comma or the closing }" }),
	].map(Command.explain_failure)
	match actual {
		[flag, file, unknown, malformed] =>
			flag == { code: 2, text: "--version, \"v1.0\", is not a version: write one to three whole numbers separated by dots, such as 1.2.0, with no v, and optionally a pre-release suffix, such as 1.2.0-beta.1." }
				and file.text.starts_with("macos.json's minimum_macos, \"10.15\", is not a macOS version")
				and unknown.text == "macos.json has an unknown field \"nmae\" on line 2."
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
	expected = [Err(UnknownCommand("bogus")), Err(UnexpectedArguments({ command: "init", extra: ["my-app", "--help"] })), Err(UnexpectedArguments({ command: "build", extra: ["--watch", "--help"] })), Err(TestProblem(UnknownFlag("--help")))]
	actual == expected
}

## Every failure is a sentence, and a misused command line exits with 2.
expect {
	explained = [UnknownCommand("x"), UnexpectedArguments({ command: "test", extra: ["-v"] })].map(Command.explain).concat([BadField({ field: "id", value: "x", from: Flag }), NoMainRoc, NotAMac({ command: "run", system: "Linux", bundle: "counter.app" }), CasesFailed({ failed: ["reset"], total: 2 })].map(Command.explain_failure))
	run_elsewhere = explained.drop_first(4).first().map_ok(|e| e.text)
	explained.map(|e| e.code) == [2, 2, 2, 1, 1, 1] and run_elsewhere == Ok("Built counter.app, but this is Linux, and the app runs only on a Mac: copy counter.app to one and open it there.")
}

## A failed spec suggests an update that preserves the selection.
expect Command.explain_failure(CasesFailed({ failed: ["tests/live/reset.scm"], total: 2 })) == {
	code: 1,
	text: "1 of 2 specs failed (\"tests/live/reset.scm\"), so rerun in `--update` mode with the same spec names and directory if the app changed on purpose.",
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
		Ok(CiPackage({ fields: Meta.none, how: Universal, profile: Speed, config: DefaultVariant, override: DefaultPlatform })),
		Ok(CiPackage({ fields: { ..Meta.none, version: "1.0.0-beta.1" }, how: Universal, profile: Speed, config: DefaultVariant, override: DefaultPlatform })),
		Ok(CiRelease),
		Err(UnexpectedArguments({ command: "ci package", extra: ["--sign"] })),
		Err(UnexpectedArguments({ command: "ci", extra: ["release", "--draft"] })),
		Err(UnexpectedArguments({ command: "ci", extra: [] })),
	]
	actual == expected
}

## Metadata flags and extra positional arguments belong to other commands.
expect {
	actual = [["dev", "--id", "org.me.app"], ["dev", "main.roc"], ["dev", "-h"]].map(Command.parse)
	expected = [Err(UnexpectedArguments({ command: "dev", extra: ["--id", "org.me.app"] })), Err(UnexpectedArguments({ command: "dev", extra: ["main.roc"] })), Ok(CommandHelp("dev"))]
	actual == expected
}

## dev elsewhere points at build; a failed run keeps roc's exit code.
expect {
	explained = [DevNotAMac("Linux"), DevFailed({ how: "exited with code 3", code: 3, entry: "src/main.roc" })].map(Command.explain_failure)
	explained == [
		{ code: 1, text: "dev starts the app, which runs only on a Mac, and this is Linux, so it cannot start it here. `${Command.tool_name} build` builds the app on any system." },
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
		Ok(Build({ fields: Meta.none, how: Native("arm64mac"), profile: Dev, config: DefaultVariant, override: DefaultPlatform })),
		Ok(Run({ build: { fields: { ..Meta.none, name: "Example" }, how: Universal, profile: Speed, config: DefaultVariant, override: DefaultPlatform }, observing: Unrecorded })),
		Ok(Package({ ..nothing, fields: { ..Meta.none, version: "1.2.0" }, sign: Bool.True, profile: Size })),
		Ok(CiPackage({ fields: { ..Meta.none, version: "1.2.0" }, how: Universal, profile: Dev, config: DefaultVariant, override: DefaultPlatform })),
		Ok(Test({ ..default_test, profile: Speed, mode: Update })),
		Ok(Test({ ..default_test, profile: Size, mode: Measure })),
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
		and Command.explain(UnexpectedArguments({ command: "ci release", extra: ["--profile", "dev"] })) == { code: 2, text: "`${Command.tool_name} ci release` does not accept `--profile`." }
		and Command.explain(UnknownProfile("fast")) == { code: 2, text: "`--profile` accepts `dev`, `size`, or `speed`, and \"fast\" is unknown." }
}

## Test flags can surround names, which are kept in first-occurrence order.
expect {
	base = { ..default_test, mode: Update, specs: "tests/live", names: ["reset", "increment"], expects: SkipExpects, profile: Speed }
	results = [
		["test", "--update", "--specs", "tests/live", "--skip-expects", "--profile", "speed", "reset", "increment", "reset"],
		["test", "reset", "--skip-expects", "--profile", "speed", "increment", "--specs", "tests/live", "reset", "--update"],
		["test", "--profile", "speed", "reset", "--update", "reset", "--skip-expects", "increment", "--specs", "tests/live"],
	].map(Command.parse)
	results == [Ok(Test(base)), Ok(Test(base)), Ok(Test(base))]
		and Command.parse(["test", "reset", "--check"]) == Ok(Test({ ..default_test, mode: Parse, names: ["reset"] }))
}

## Modes and options can appear once, and --specs consumes a directory argument.
expect {
	actual = [
		["test", "--update", "--check"],
		["test", "--metrics", "--update"],
		["test", "--check", "one", "--metrics"],
		["test", "--update", "--update"],
		["test", "--check", "--check"],
		["test", "--metrics", "--metrics"],
		["test", "--specs", "tests/live", "--specs"],
		["test", "--skip-expects", "--skip-expects"],
		["test", "--profile", "dev", "reset", "--profile", "speed"],
		["test", "--specs"],
		["test", "--specs", ""],
		["test", "--specs", "--skip-expects"],
		["test", "--specs", "-x"],
		["test", "--unknown"],
	].map(Command.parse)
	actual == [
		Err(TestProblem(ConflictingTestModes({ first: "--update", second: "--check" }))),
		Err(TestProblem(ConflictingTestModes({ first: "--metrics", second: "--update" }))),
		Err(TestProblem(ConflictingTestModes({ first: "--check", second: "--metrics" }))),
		Err(TestProblem(DuplicateFlag("--update"))),
		Err(TestProblem(DuplicateFlag("--check"))),
		Err(TestProblem(DuplicateFlag("--metrics"))),
		Err(TestProblem(DuplicateFlag("--specs"))),
		Err(TestProblem(DuplicateFlag("--skip-expects"))),
		Err(DuplicateProfile),
		Err(TestProblem(MissingSpecsDir)),
		Err(TestProblem(MissingSpecsDir)),
		Err(TestProblem(MissingSpecsDir)),
		Err(TestProblem(MissingSpecsDir)),
		Err(TestProblem(UnknownFlag("--unknown"))),
	]
}

## Select by file stem and report all unknown names together.
expect {
	known = ["increment", "reset"]
	Command.select_specs([], known) == Ok(known)
		and Command.select_specs(["reset", "increment"], known) == Ok(["reset", "increment"])
		and Command.select_specs(["increment.scm", "reset", "missing"], known) == Err(UnknownSpecs({ unknown: ["increment.scm", "missing"], known }))
}

## Invalid test arguments and selections explain what to pass or run next.
expect {
	usage = [
		ConflictingTestModes({ first: "--update", second: "--metrics" }),
		DuplicateFlag("--specs"),
		MissingSpecsDir,
		UnknownFlag("--a\nb"),
	].map(|problem| Command.explain(TestProblem(problem)))
	selection = [
		NoSpecsInDir("tests/live"),
		UnknownSpecs({ unknown: ["increment.scm", "missing"], known: ["increment"] }),
		SpecIsDemo("demo"),
	].map(Command.explain_failure)
	usage.concat(selection) == [
		{ code: 2, text: "test accepts one mode, so choose either --update or --metrics." },
		{ code: 2, text: "Use --specs only once per test command." },
		{ code: 2, text: "`--specs` needs a directory containing spec files." },
		{ code: 2, text: "Unknown test flag \"--a\\nb\" (see `${Command.tool_name} test --help` for valid flags)." },
		{ code: 1, text: "Select a directory with runnable .scm specs because \"tests/live\" has none." },
		{ code: 2, text: "test could not find \"increment.scm\", \"missing\" (available spec names without the .scm suffix are \"increment\")." },
		{ code: 2, text: "Spec \"demo\" is a demo, so use `${Command.tool_name} record SPEC` with its file path." },
	]
}

## Config names keep their positions alongside profiles, flags and spec names.
expect {
	build = { fields: Meta.none, how: Native("arm64mac"), profile: Size, config: ConfigName("staging"), override: DefaultPlatform }
	Command.parse(["build", "--config", "staging", "--profile", "size", "--target", "arm64mac"]) == Ok(Build(build))
		and Command.parse(["run", "--target", "arm64mac", "--profile", "size", "--config", "staging"]) == Ok(Run({ build, observing: Unrecorded }))
		and Command.parse(["package", "--config", "staging", "--sign", "--target", "arm64mac", "--profile", "size"]) == Ok(Package({ ..nothing, how: build.how, profile: build.profile, config: build.config, sign: Bool.True }))
		and Command.parse(["ci", "package", "--profile", "size", "--target", "arm64mac", "--config", "staging"]) == Ok(CiPackage(build))
		and Command.parse(["test", "one", "--config", "staging", "--specs", "tests/live", "--skip-expects", "--check", "two"]) == Ok(Test({ ..default_test, mode: Parse, config: ConfigName("staging"), specs: "tests/live", expects: SkipExpects, names: ["one", "two"] }))
		and Command.parse(["build", "--config", ""]) == Ok(Build({ ..build, how: Universal, profile: Speed, config: ConfigName("") }))
		and Command.parse(["build", "--config", "--"]) == Ok(Build({ ..build, how: Universal, profile: Speed, config: ConfigName("--") }))
		and Command.parse(["build", "--config"]) == Err(MissingConfigValue)
		and Command.parse(["test", "--config", "dev", "one", "--config", "release"]) == Err(DuplicateConfig)
}

expect {
	value = "../candidate/platform/main.roc"
	override = ReplacePlatform(value)
	options = ["--platform", value]
	build = { fields: Meta.none, how: Universal, profile: Speed, config: DefaultVariant, override }
	Command.parse(["build"].concat(options)) == Ok(Build(build))
		and Command.parse(["run"].concat(options)) == Ok(Run({ build: { ..build, profile: Dev }, observing: Unrecorded }))
		and Command.parse(["dev"].concat(options)) == Ok(Dev({ ..default_dev, override }))
		and Command.parse(["test", "--check", "--config", "dev"].concat(options)) == Ok(Test({ ..default_test, mode: Parse, override, config: ConfigName("dev") }))
		and Command.parse(["package"].concat(options)) == Ok(Package({ ..nothing, override }))
		and Command.parse(["init"].concat(options).append("new-app")) == Ok(Init({ dir: "new-app", override, template: Starter }))
		and Command.parse(["init", "new-app"].concat(options)) == Ok(Init({ dir: "new-app", override, template: Starter }))
		and ["build", "run", "dev", "test", "package", "init"].all(
			|cmd| Command.parse([cmd, "--platform", ""]) == Err(InvalidPlatform)
				and Command.parse([cmd, "--platform"]) == Err(InvalidPlatform)
				and Command.parse([cmd].concat(options).concat(options)) == Err(DuplicatePlatform),
		)
		and ["package", "release"].all(
			|cmd| {
				args = ["ci", cmd].concat(options)
				problem = UnexpectedArguments({ command: "ci ${cmd}", extra: options })
				Command.parse(args) == Err(problem)
					and Command.explain(problem) == { code: 2, text: "`${Command.tool_name} ci ${cmd}` refuses `--platform` so released apps use the platform declared in src/main.roc." }
			},
		)
}

expect {
	default_recording = Recorded(Observing.default)
	dev = { ..default_dev, observing: default_recording }
	run = { fields: Meta.none, how: Native("arm64mac"), profile: Dev, config: DefaultVariant, override: DefaultPlatform }
	Command.parse(["dev", "--observe"]) == Ok(Dev(dev))
		and Command.parse(["dev", "--observe=full,lossless,max=512"]) == Ok(Dev({ ..dev, observing: Recorded({ detail: Full, pressure: Wait, max_mib: 512 }) }))
		and Command.parse(["dev", "--observe=to=build/a.db"]) == Ok(Dev({ ..dev, observing: Recorded({ to: At("build/a.db") }) }))
		and Command.parse(["run", "--observe", "--target", "arm64mac"]) == Ok(Run({ build: run, observing: default_recording }))
		and Command.parse(["test", "--observe"]) == Ok(Test({ ..default_test, observing: default_recording }))
		and Command.parse(["test", "--metrics", "--observe"]) == Ok(Test({ ..default_test, mode: Measure, observing: default_recording }))
}

expect {
	Command.parse(["test", "--check", "--observe"]) == Err(ObserveTestMode("--check"))
		and Command.parse(["test", "--observe", "--update"]) == Err(ObserveTestMode("--update"))
		and Command.parse(["test", "--observe=to=x.db"]) == Err(ObserveTestPath)
		and Command.parse(["dev", "--observe=loseless"]) == Err(BadObserve(UnknownSetting("loseless")))
		and Command.parse(["dev", "--observe=summary,full"]) == Err(BadObserve(ConflictingSetting("full")))
		and Command.parse(["dev", "--observe=max=0"]) == Err(BadObserve(InvalidLimit("0")))
		and Command.parse(["dev", "--observe="]) == Err(BadObserve(EmptySettings))
		and Command.parse(["run", "--observe", "--observe=1"]) == Err(DuplicateObserve)
		and ["build", "package", "init", "star"].all(|command| Command.parse([command, "--observe"]).is_err())
}

expect Command.parse(["test", "reset", "--screenshot-on-failure"]) == Ok(Test({ ..default_test, names: ["reset"], failure_shot: SaveFailureShot }))

expect Command.parse(["test", "--screenshot-on-failure", "--screenshot-on-failure"]) == Err(TestProblem(DuplicateFlag("--screenshot-on-failure")))

expect Command.parse(["test", "--observe=lossless", "--screenshot-on-failure", "reset"])
	== Ok(Test({ ..default_test, names: ["reset"], failure_shot: SaveFailureShot, observing: Recorded({ ..Observing.default, pressure: Wait }) }))

expect {
	override = ReplacePlatform("../platform/main.roc")
	fields = { ..Meta.none, name: "Test App", version: "1.2.3" }
	observation = Recorded(Observing.default)
	args = ["dev", "--version", "1.2.3", "--config", "dev-local", "--observe", "--bundle", "--name", "Test App", "--platform", "../platform/main.roc"]
	Command.parse(args) == Ok(Dev({ home: Bundled, fields, config: ConfigName("dev-local"), override, observing: observation }))
		and Command.parse(["dev", "--bundle", "--bundle"]) == Err(DuplicateBundle)
		and Command.parse(["dev", "--bundle", "--profile", "dev"]).is_err()
		and Command.parse(["dev", "--bundle", "--target", "arm64mac"]).is_err()
		and Command.parse(["dev", "--bundle", "--sign"]).is_err()
		and Command.parse(["dev", "--config", "release"]).is_err()
		and Command.parse(["dev", "--config", "--bundle"]) == Err(MissingConfigValue)
		and Command.explain_failure(NotAMac({ command: "dev", system: "Linux", bundle: "" })).code == 1
}

expect {
	spec = "tests/specs/demo.scm"
	defaults = { ..Record.default, spec }
	Command.parse(["record", spec]) == Ok(Record(defaults))
		and Command.parse(["record", "--width", "800", spec, "--format", "png"]) == Ok(Record({ ..defaults, format: Png }))
		and Command.parse(["record", "--format", "gif", spec, "--width", "16"]) == Ok(Record({ ..defaults, width: 16 }))
		and Command.parse(["record", spec, "--width", "3840"]) == Ok(Record({ ..defaults, width: 3840 }))
		and ["0", "15", "3841", "4000", "-1", "4294967296", "800px"].all(
			|value| Command.parse(["record", spec, "--width", value]) == Err(RecordProblem(InvalidWidth(value))),
		)
		and Command.parse(["record", spec, "--format", "jpeg"]) == Err(RecordProblem(BadFormat("jpeg")))
		and Command.parse(["record", spec, "--format", "png", "--format", "gif"]) == Err(RecordProblem(DuplicateRecordFlag("--format")))
		and Command.parse(["record", spec, "--width", "800", "--width", "16"]) == Err(RecordProblem(DuplicateRecordFlag("--width")))
		and Command.parse(["record", "--width", "800"]) == Err(RecordProblem(MissingDemoPath))
		and Command.parse(["record", spec, "extra.scm"]) == Err(RecordProblem(ExtraRecordArgument("extra.scm")))
}

expect Command.explain_failure(RecordNotAMac("Linux")) == { code: 1, text: "record runs the app on a Mac, so it cannot record a demo on Linux." }

expect Command.explain_failure(NotADemo("spec\nname.scm"))
	== { code: 2, text: "\"spec\\nname.scm\" is a test spec, so use `${Command.tool_name} test` to run it." }
