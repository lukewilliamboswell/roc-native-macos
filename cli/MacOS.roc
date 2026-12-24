import cli.OsStr
import cli.Stderr
import cli.Stdout
import App
import Bundle
import Cases
import Command
import ObserveRun
import RecordRun
import Init
import Star
import Ci
import Package
import VariantFiles

## Use the installed tool from the app's directory to create, build, run,
## test and package a roc-native-macos app.
##
## ```sh
## roc run macos init my-app   # create a music player
## roc run macos run           # build it and start it
## roc run macos dev           # start it with hot reloading
## roc run macos build         # build my-app.app, on any system
## roc run macos test          # run its expect tests and specs
## roc run macos star          # run its roc-star targets in tests/star/
## roc run macos package       # dist/my-app-<version>.zip, to share
## ```
##
## The app's root module is `src/main.roc`, where `init` puts it
## (`App.entry!`). Everything else is at the top of the app's directory.
MacOS :: [].{

	## Run the tool on the arguments the installed tool received. Every failure
	## is explained in a sentence on standard error and ends the program with
	## a non-zero exit code (2 for a misused command line).
	run! : List(OsStr.OsStr) => Try({}, [Exit(I32)])
	run! = |raw| {
		parsed = match MacOS.decode(raw) {
			Ok(given) => {
				args = if (given.first() == Ok("--")) given.drop_first(1) else given
				Command.parse(args)
			}
			Err(problem) => Err(problem)
		}
		outcome = match parsed {
			Ok(request) => MacOS.execute!(request)
			Err(problem) => Err(BadArguments(problem))
		}
		match outcome {
			Ok({}) => Ok({})
			Err(problem) => {
				{ text, code } = MacOS.explain(problem)
				Stderr.line!(text) ?? {}
				Err(Exit(code))
			}
		}
	}

	decode : List(OsStr.OsStr) -> Try(List(Str), [InvalidArgumentEncoding])
	decode = |raw| {
		var $args = []
		for item in raw {
			text = OsStr.to_str_try(item) ? |_| InvalidArgumentEncoding
			if text.to_utf8().contains(0) {
				return Err(InvalidArgumentEncoding)
			}
			$args = $args.append(text)
		}
		Ok($args)
	}

	expect MacOS.decode([OsStr.unix_bytes([0xFF])]) == Err(InvalidArgumentEncoding)
	expect MacOS.decode([OsStr.from_str("a\u(0000)b")]) == Err(InvalidArgumentEncoding)
	expect MacOS.decode([OsStr.unix("--observe=to=β,  --"), OsStr.utf8("run")]) == Ok(["--observe=to=β,  --", "run"])

	execute! : Command.Request => Try({}, _)
	execute! = |request| {
		match Command.platform_override(request) {
			ReplacePlatform(value) => Stderr.line!("Using replacement platform ${Command.quote(value)}.")?
			DefaultPlatform => {}
		}
		match request {
			Help => Stdout.line!(MacOS.usage)
			CommandHelp(command) => Stdout.line!(MacOS.command_usage(command))
			Init(chosen) => Init.run!(chosen)
			Build(chosen) => match VariantFiles.select!(BuildCmd, chosen.config) {
				Ok(selection) => App.build!(chosen, selection)
				Err(problem) => Err(problem)
			}
			Run({ build, observing }) => match VariantFiles.select!(RunCmd, build.config) {
				Ok(selection) => App.run!(build, selection, observing)
				Err(problem) => Err(problem)
			}
			Dev({ home: Bare, override, observing, .. }) => App.dev!(override, observing)
			Dev(chosen) => App.dev_bundle!(chosen)
			Test(chosen) => Cases.run!(chosen)
			Record(chosen) => RecordRun.run!(chosen)
			Observe(chosen) => ObserveRun.run!(chosen).map_err(|problem| ObserveFailed(problem))
			Star(chosen) => Star.run!(chosen)
			Package(chosen) => match VariantFiles.select!(PackageCmd, chosen.config) {
				Ok(selection) => Package.run!(chosen, Package.environment!(), selection).map_ok(|_| {})
				Err(problem) => Err(problem)
			}
			CiPackage(chosen) => match VariantFiles.select!(CiPackageCmd, chosen.config) {
				Ok(selection) => Ci.package!(chosen, selection)
				Err(problem) => Err(problem)
			}
			CiRelease => Ci.release!()
		}
	}

	usage =
		\\${Command.tool_name} creates, builds, runs, tests and packages a roc-native-macos app.
		\\Run it from the app's directory:
		\\
		\\  ${Command.tool_name} init [DIR]        Create a music player in DIR, or in this directory.
		\\  ${Command.tool_name} init --simple [DIR]  Create a counter with its specs.
		\\  ${Command.tool_name} build            Build the app, a universal <name>.app, on any system.
		\\  ${Command.tool_name} run              Build it and start it, its output in this terminal.
		\\  ${Command.tool_name} dev              Start it with hot reloading. Add --bundle to rebuild and relaunch with Command-R.
		\\  ${Command.tool_name} test [NAME...]   Run its expect tests, then all or selected specs.
		\\  ${Command.tool_name} test --check     Check its source, expects, metadata, icon and specs on any system.
		\\  ${Command.tool_name} record SPEC     Record a demo as a GIF or PNG frames on this Mac.
		\\  ${Command.tool_name} observe CAPTURE  Read a SQLite capture and report its health and timings.
		\\  ${Command.tool_name} star [--check]   Run its roc-star suites under tests/star/.
		\\  ${Command.tool_name} package          Build it, sign it and zip it, as dist/<name>-<version>.zip.
		\\  ${Command.tool_name} ci package       Package it in CI, signing it as the secrets allow.
		\\  ${Command.tool_name} ci release       Attach dist/*.zip to the pushed tag's GitHub release.
		\\
		\\build, run, test, package and ci package take --profile dev|size|speed and --config NAME.
		\\init, build, run, dev, test and package take --platform PLATFORM.
		\\dev --bundle takes --config NAME and the metadata flags.
		\\
		\\<name> is the app's directory, which holds src/main.roc. The app's metadata
		\\is in macos.json there: its name, bundle identifier (by default
		\\com.example.<name>), version, build number, copyright, category and oldest
		\\macOS. build, run and package take each as a flag too,
		\\such as --version 1.2.0, which overrides the file, and --target arm64mac or
		\\--target x64mac, which builds for that Mac alone. Images and other files go
		\\in assets/, and assets/icon.png is the app's icon. `${Command.tool_name} COMMAND
		\\--help` describes a command.
		\\
		\\They need Roc as `roc`, on macOS, Linux or Windows; no Xcode is needed. The app
		\\runs on Apple silicon and Intel Macs with macOS 15 or later, so run, dev and the
		\\specs work only there. ${Command.star_platforms}
		\\This is roc-native-macos ${Bundle.version}, tested with Roc ${Bundle.roc_version}.
		\\Documentation: https://lukewilliamboswell.github.io/roc-native-macos/get-started.html

	## Describe one command, without looking at the app or building anything.
	command_usage : Str -> Str
	command_usage = |command| {
		description = match command {
			"init" =>
				\\Create an app to build on: a music player, or with --simple a counter,
				\\each with its tests.
				\\
				\\Usage: ${Command.init_usage}
				\\
				\\DIR defaults to the current directory. The music player has its app in
				\\src/, its logic in logic/, its icon in assets/, its build variants in
				\\config/, and its specs, fixtures and roc-star suites in tests/.
				\\With --simple, the counter has one src/main.roc and specs in tests/specs/.
				\\
				\\Both templates include macos.json (the app's name, identifier and version),
				\\.gitignore, and .github/workflows/release.yml, which packages the app on
				\\GitHub when you push a tag such as v1.0.0. init only writes missing files.
				\\Use --platform to write a bundle URL or a local platform path in src/main.roc.
			"build" =>
				\\Build the app as <name>.app, where <name> is the app's directory.
				\\
				\\Usage: ${Command.tool_name} build [--platform PLATFORM] [--target arm64mac|x64mac] [--profile dev|size|speed] [--config NAME] [METADATA FLAGS]
				\\
				\\Run from the app's directory, containing src/main.roc. It works
				\\on macOS, Linux and Windows alike: the platform carries everything the link
				\\needs. The app is built for Apple silicon and for Intel Macs (roc build
				\\--target=arm64mac, then --target=x64mac), and the two programs are joined
				\\into one universal program, which each Mac runs natively. --target arm64mac
				\\(Apple silicon) or --target x64mac (Intel) builds only that one, a smaller
				\\app for that Mac alone. The build goes to .macos/, and then replaces
				\\<name>.app. The default profile is speed (LLVM with --specialize=no).
				\\Choose --profile dev for faster compilation or --profile size for a smaller app.
				\\With config/ present, --config NAME selects the files the app imports, defaulting to release.
				\\The app directory's assets/, if there is one, is copied into the
				\\app, where Ui.asset_image finds its images. assets/icon.png (square, best
				\\1024 by 1024 pixels) or assets/icon.icns becomes the app's icon.
				\\A .app copied to a Mac from elsewhere may be quarantined; clear it with
				\\xattr -dr com.apple.quarantine <name>.app before you open it.
				\\
				\\${metadata_help}
			"run" =>
				\\Build the app and start it, with its output in this terminal.
				\\
				\\Usage: ${Command.tool_name} run [--observe[=SETTINGS]] [--platform PLATFORM] [--target arm64mac|x64mac] [--profile dev|size|speed] [--config NAME] [METADATA FLAGS]
				\\
				\\Run from the app's directory, on a Mac. It builds <name>.app
				\\as build does, then runs the program inside it, so dbg
				\\output and crash reports appear here. Quit the app to return. It takes the
				\\flags build takes and defaults to the dev profile. An Apple silicon Mac runs
				\\an x64mac build under Rosetta.
				\\Use --observe to record to the app's Application Support directory.
				\\Use --observe=signposts to include Instruments intervals, or --observe=signposts,to=none for intervals alone.
			"dev" =>
				\\Start the app on a Mac with its output in this terminal.
				\\
				\\Usage: ${Command.tool_name} dev [--observe[=SETTINGS]] [--platform PLATFORM]
				\\       ${Command.tool_name} dev --bundle [--config NAME] [--observe[=SETTINGS]]
				\\                            [--platform PLATFORM] [METADATA FLAGS]
				\\
				\\Run from the app's directory. Plain dev uses Roc's watcher to swap in new
				\\code when you save. Command-R (Reload) remounts it in the same window.
				\\Plain dev selects config/dev or config/release once at startup.
				\\
				\\With --bundle, dev builds .macos/dev/<name>.app with macos.json, the icon
				\\and assets. It uses --opt=dev for this Mac's native architecture.
				\\Command-R (Rebuild and Reload) recompiles and relaunches the app. If a
				\\rebuild fails, dev relaunches the previous successful build.
				\\The bundle preserves local storage across reloads. Session storage,
				\\windows and in-flight work start fresh. Each build selects a new copy
				\\of config/dev, falls back to config/release, or uses --config NAME.
				\\
				\\Both modes accept host development variables such as ROC_APPEARANCE and
				\\ROC_TRACE. Use --observe to record to .macos/observatory/.
				\\With no --observe or ROC_HOST_OBSERVE, dev reports excessive layout work
				\\without a file. Use --observe=sentry to also record the findings.
				\\Use --observe=signposts to include Instruments intervals, or --observe=signposts,to=none for intervals alone.
				\\Quit the app to return to the terminal.
				\\
				\\With --bundle, these flags override macos.json:
				\\${metadata_help}
			"package" =>
				\\Build the app, sign it, and zip it as dist/<name>-<version>.zip, to share.
				\\
				\\Usage: ${Command.tool_name} package [--platform PLATFORM] [--sign] [--notarize] [--target arm64mac|x64mac]
				\\                            [--profile dev|size|speed] [--config NAME] [METADATA FLAGS]
				\\
				\\Run from the app's directory, on any system. It builds <name>.app as build
				\\does (universal, or with --target for one Mac), using speed unless you
				\\choose another profile, selects config/release/ by default and refuses dev
				\\or dev-* even with --config. It seals the build with an ad hoc
				\\signature (with codesign on a Mac, or rcodesign anywhere, when either is on
				\\PATH), and zips it with the program's execute
				\\bit set. Whoever downloads an ad hoc zip approves the app once, in System
				\\Settings > Privacy & Security, before it opens.
				\\
				\\--sign signs it with your Developer ID Application certificate, with the
				\\hardened runtime: on a Mac from the keychain, naming the identity in
				\\MACOS_SIGN_IDENTITY; anywhere with rcodesign, from the .p12 file at
				\\MACOS_SIGN_P12, whose password is MACOS_SIGN_P12_PASSWORD.
				\\--notarize also signs it, sends it to Apple's notary service, staples the
				\\ticket to the app and zips it again; then it opens with no warning. It uses
				\\an App Store Connect API key: MACOS_NOTARY_ISSUER (the issuer ID),
				\\MACOS_NOTARY_KEY_ID (the key ID) and MACOS_NOTARY_KEY (the .p8 file's path,
				\\or its contents). MACOS_SIGN_TOOL=codesign or rcodesign picks the tool.
				\\SOURCE_DATE_EPOCH, if set, is the time the zip's entries carry.
				\\
				\\The zip is named for the app's name and version, and with --target for its
				\\target too, as dist/<name>-<version>-x64mac.zip. A version may have a
				\\pre-release suffix, as 1.0.0-beta.1 does: the zip's name keeps it, and the
				\\app's Info.plist has 1.0.0.
				\\
				\\${metadata_help}
			"ci" =>
				\\Package the app in a CI run, and attach it to a GitHub release.
				\\
				\\Usage: ${Command.tool_name} ci package [--target arm64mac|x64mac] [--profile dev|size|speed] [--config NAME] [METADATA FLAGS]
				\\       ${Command.tool_name} ci release
				\\
				\\The workflow init writes, .github/workflows/release.yml, runs these, so that
				\\each of its steps is one command.
				\\
				\\ci package defaults to the speed profile and release config, and refuses dev
				\\or dev-* even with --config. The version is --version, else
				\\RELEASE_VERSION, else the pushed tag without its v (v1.0.0-beta.1 is
				\\1.0.0-beta.1). With MACOS_SIGN_P12_BASE64 (a .p12 certificate, base64) or
				\\MACOS_SIGN_P12 or MACOS_SIGN_IDENTITY it signs with that Developer ID, and
				\\with all three MACOS_NOTARY_* it also notarizes; it says so when they are
				\\not set, and refuses part of a notary key. It decodes the certificate to a
				\\file only you can read, removed afterwards. When signing needs rcodesign
				\\and none is on PATH, it installs rcodesign ${Ci.rcodesign_version}, checked
				\\against its SHA-256, in RUNNER_TEMP. SOURCE_DATE_EPOCH, when unset, is the
				\\last commit's time.
				\\
				\\ci release attaches dist/*.zip to the release of the pushed tag
				\\(GITHUB_REF_NAME, in GITHUB_REPOSITORY) with gh, which reads GH_TOKEN. It
				\\creates the release when there is none, as a pre-release for a tag with a
				\\suffix, and replaces zips of the same name.
			"test" =>
				\\Run the app's expect tests, then build the app and run its specs.
				\\
				\\Usage: ${Command.tool_name} test [--observe[=SETTINGS]] [--platform PLATFORM] [--update | --check | --metrics] [--profile dev|size|speed]
				\\                          [--config NAME] [--specs DIR] [--skip-expects] [--screenshot-on-failure] [NAME...]
				\\
				\\Run from the app's directory. It runs `roc test src/main.roc`, which runs
				\\the expects of every module of the app and of the packages it names by
				\\path, such as logic/; that works on any system. Then, on a Mac, it builds
				\\the app for that Mac with the dev profile and runs its specs. Use
				\\--skip-expects to omit the expect tests.
				\\
				\\With config/ present, --config NAME selects the variant, defaulting to release.
				\\The default spec directory is tests/specs/. Use --specs DIR to choose another.
				\\Give names without .scm to select specs in the order you name them.
				\\Each tests/specs/<name>.scm holds one spec, (test "name" (steps ...)): steps such as
				\\(click (button "Increase")), which drive the app's real controls without taking
				\\focus, and expectations such as (expect-text (text "1") "1") or a whole
				\\(expect-dump (window ...)), the window's view tree, compared node by node.
				\\A failure names the spec's file, line and column. --screenshot-on-failure
				\\also saves its window in .macos/specs/<spec>/failure.png.
				\\Allocation bounds are judged with --profile speed. The dev and size profiles report the measurements
				\\and judge the other expectations. --update records expect-dump and expect-accessibility
				\\trees. With --profile speed it also lowers each allocation
				\\bound the app beat. Review the change before committing it. --metrics prints
				\\the profile and each spec's measurements. Use --profile speed --metrics
				\\to set allocation bounds.
				\\Use --observe to record one capture per spec under .macos/specs/.
				\\A spec then fails when its recording does: when a turn freezes and no
				\\limit accepts it, when an update does too much native work, when worker
				\\jobs end in ways that expect-jobs does not name, or when events were lost.
				\\The settings lossless and sentry are always on for this.
				\\It combines with --metrics and chooses the destination for each spec.
				\\It also prints where the app froze.
				\\Use --observe=signposts to include Instruments intervals, or --observe=signposts,to=none for intervals alone.
				\\
				\\On any system, --check type-checks the source, runs the expect tests (unless
				\\--skip-expects), validates macos.json and the icon, then parses the selected
				\\specs. It stops at the first failing stage. A directory-wide check includes
				\\(demo "name" ...) recordings. Leave demo names off the command line.

			"record" =>
				\\Record a (demo "name" (steps ...)) spec on this Mac.
				\\
				\\Usage: ${Command.tool_name} record SPEC [--format gif|png] [--width N]
				\\
				\\The default format is a looping GIF (.macos/specs/<stem>/demo.gif).
				\\Use --format png to save numbered PNG frames and their timings in frames.txt.
				\\The content width defaults to 800 pixels and accepts 16 through 3840.
				\\
				\\Use `${Command.tool_name} test` to run test specs.
			"observe" =>
				\\Usage: ${Command.tool_name} observe CAPTURE [QUERY | compare OTHER | --seq SEQ]
				\\       ${Command.tool_name} observe --judge CAPTURE SPEC [CAPTURE SPEC…]
				\\       ${Command.tool_name} observe --list
				\\
				\\Read a finished observatory capture with sqlite3 on PATH.
				\\With no query, print recording health, timing percentiles and what was slow.
				\\The recording of a spec holds the limits of that spec, and findings applies them.
				\\Use --seq SEQ to see the ten transitions before a sequence number.
				\\The SQL files are written to .macos/observatory/queries/.
			"star" =>
				\\Check pure Roc with the app's roc-star suites.
				\\
				\\Usage: ${Command.tool_name} star [--check | --time SECONDS] [TARGET...]
				\\       ${Command.tool_name} star --growth
				\\
				\\Run from the app's directory. By default star builds tests/star/correctness.roc
				\\with coverage instrumentation into .macos/star/campaign. It runs Fuzz targets
				\\with seed 1 and 10,000 runs and runs Model and Solve targets as a suite.
				\\Name targets to select them. --check runs declared Fuzz examples, and --time
				\\explores Fuzz targets for SECONDS each.
				\\--growth measures the workloads in tests/star/perf.roc with .macos/star/measure
				\\and fails when growth exceeds a declared ceiling.
				\\
				\\A failed campaign prints its report and any saved input path. Run
				\\`.macos/star/campaign --target=NAME replay INPUT` to replay a saved input.
				\\${Command.star_platforms} Intel Macs check and test both suites with Roc.
			_ => return MacOS.usage
		}
		replacement = if ["build", "run", "dev", "test", "package"].contains(command) {
			"\n\n--platform uses a bundle URL or a local platform/main.roc for this command."
		} else {
			""
		}
		"${description}${replacement}\n\nThis is roc-native-macos ${Bundle.version}, tested with Roc ${Bundle.roc_version}."
	}

	## Explain failures using the release and output directory of this tool.
	explain : _ -> { text : Str, code : I32 }
	explain = |problem|
		match problem {
			RocMissing => { code: 1, text: "Install Roc ${Bundle.roc_version} and put it on your PATH as `roc`." }
			CheckFailed(entry) => { code: 1, text: "`roc check ${entry}` failed, with the compiler's report above." }
			NoZips => { code: 1, text: "There is no zip in ${Package.dist}/ to attach: run `${Command.tool_name} ci package` first, or download its artifact there." }
			BadArguments(arguments) => Command.explain(arguments)
			other => Command.explain_failure(other)
		}

}

## What `build --help` and `package --help` say about the metadata.
metadata_help : Str
metadata_help =
	\\The app's metadata comes from macos.json in the app's directory, if there is one,
	\\and from these flags, which override it. Each field is optional:
	\\
	\\  --name TEXT           its name in the menu bar and About (by default <name>)
	\\  --id ID               its bundle identifier, which also names its saved
	\\                        settings (by default com.example.<name>)
	\\  --version 1.2.0       CFBundleShortVersionString (by default 0.1)
	\\  --build 42            CFBundleVersion, the build number (by default the version)
	\\  --copyright TEXT      NSHumanReadableCopyright, shown in About
	\\  --category CATEGORY   LSApplicationCategoryType, such as public.app-category.utilities
	\\  --minimum-macos 26.0  LSMinimumSystemVersion (by default 15.0, the oldest it runs on)
	\\  --language en         the language of its texts (CFBundleDevelopmentRegion)
	\\  --local-network TEXT  what the app uses the local network for, which macOS shows
	\\                        as it asks the person (NSLocalNetworkUsageDescription)
	\\
	\\In macos.json the fields above are text, such as { "version": "1.2.0" }.
	\\To declare URL schemes or file associations, set url_schemes or document_types
	\\in macos.json. To reach a server over plain http://, list its host in
	\\insecure_http_hosts there.

## Each help page names its usage and the release.
expect Command.commands.all(|command| MacOS.command_usage(command).contains("Usage: ${Command.tool_name} ${command}") and MacOS.command_usage(command).contains("roc-native-macos ${Bundle.version}"))

## A failed type-check points to the compiler report and exits with a failure.
expect MacOS.explain(StarFailed({ failed: ["queue"], reports: [".roc-star/reports/1-2"] })).text == "roc-star reported failures for \"queue\", and kept what replays them in .roc-star/reports/1-2."
expect MacOS.explain(CheckFailed("src/main.roc")) == { code: 1, text: "`roc check src/main.roc` failed, with the compiler's report above." }

expect {
	help = MacOS.command_usage("test")
	help.contains("[--screenshot-on-failure]") and help.contains(".macos/specs/<spec>/failure.png")
}
