import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import cli.System
import BuildProfile
import Command
import Icon
import Meta
import PlatformOverride
import Universal
import VariantFiles

## Build an app with Roc into `<name>.app`, and start it.
##
## `roc build --target=arm64mac` and `--target=x64mac` write the program for
## Apple silicon and for Intel Macs, and the tool joins the two into one
## universal program under `.macos/` (`Universal`), or with `--target`
## builds only the one, a thin program: the platform carries the
## Swift host for each and the linker's inputs, and Roc's linker signs each
## program (ad hoc), so this works the same on macOS, Linux and Windows. The
## tool then writes `<name>.app` around it: the program in
## `Contents/MacOS/`, a copy of `assets/` in `Contents/Resources/`, the icon,
## and an `Info.plist` with its metadata (`Meta`: `macos.json` and the
## flags). Only running it needs a Mac.
App := [].{

	## The build directory, in the app's directory.
	work : Str
	work = ".macos"

	## The app's root module, where `init` puts it. Everything else the tool
	## reads (`assets/`, `macos.json`, `tests/`) is at the top of the
	## app's directory.
	nested_entry : Str
	nested_entry = "src/main.roc"

	## The app's root module, `src/main.roc`, if there is one.
	entry! : () => Try(Str, _)
	entry! = || App.entry_of(Path.exists!(Path.utf8(App.nested_entry))?)

	## The root module, given whether it exists.
	entry_of : Bool -> Try(Str, [NoMainRoc])
	entry_of = |exists| if (exists) Ok(App.nested_entry) else Err(NoMainRoc)

	platform_source : Str -> Try(Str, [NoPlatformInHeader])
	platform_source = PlatformOverride.source

	replace_args : { header : Str, override : PlatformOverride.Choice } -> Try(List(Str), [NoPlatformInHeader])
	replace_args = PlatformOverride.args

	## Roc normalizes a declared path before matching it against OLD. A NEW
	## path keeps its filesystem meaning, including any symlink before `..`.
	## Resolve both before dev changes cwd.
	replacement_args! : Str, PlatformOverride.Choice => Try(List(Str), _)
	replacement_args! = |entry, override|
		match override {
			DefaultPlatform => Ok([])
			ReplacePlatform(replacement) => {
				path = Path.utf8(entry)
				header = Path.read_utf8!(path)?
				declared = App.platform_source(header)?
				old = if PlatformOverride.is_url(declared) {
					declared
				} else {
					parent = Path.parent(path) ? |_| NoPlatformInHeader
					absolute = Path.absolute!(parent.join(declared))?
					PlatformOverride.lexical_path(absolute.display(), App.path_style(absolute))
				}
				new = if (PlatformOverride.is_url(replacement)) replacement else Path.absolute!(Path.utf8(replacement))?.display()
				Ok(["--replace-dep", old, new])
			}
		}

	path_style : Path.Path -> PlatformOverride.PathStyle
	path_style = |path| match Path.to_raw(path) {
		WindowsU16s(_) => Windows
		_ => Posix
	}

	## What Mac to build for and how Roc compiles it.
	Build : { how : Command.BuildMode, profile : BuildProfile.Profile }

	## The Macs a build is for, in a sentence.
	built_for : Command.BuildMode -> Str
	built_for = |how|
		match how {
			Native(target) => App.target_name(target)
			Universal => "Apple silicon and Intel Macs"
		}

	## Whether a Mac whose own target is `own` runs a build: Apple silicon
	## runs every build (an Intel one under Rosetta), and an Intel Mac all but
	## an Apple silicon one.
	runs_on : Command.BuildMode, Str -> Bool
	runs_on = |how, own|
		match how {
			Native("arm64mac") => own == "arm64mac"
			_ => Bool.True
		}

	## Build the staged program from the app's root module: for
	## this Mac's own target (`Native`), which `test` runs, or for every Mac
	## (`Universal`), which `build` and `run` put in `<name>.app`.
	compile! : Str, Build, List(Str), VariantFiles.Selection => Try({ name : Str, program : Str }, _)
	compile! = |entry, { how, profile }, replacements, selection| {
		if !Cmd.check_available!("roc") {
			return Err(RocMissing)
		}
		cwd = Env.cwd!()?.display()
		name = App.app_name(App.last_part(cwd))
		# The app's name can also be the name of a staged directory, such as assets.
		stage_dir = App.stage(selection)
		program = "${stage_dir}/program"
		Path.create_all!(Path.utf8(stage_dir))?
		if Path.exists!(Path.utf8(program))? {
			Path.delete!(Path.utf8(program))?
		}
		match how {
			Native(target) => App.build_for!(entry, target, program, profile, replacements, selection)?
			Universal => {
				var $slices = []
				for target in Command.mac_targets {
					thin = "${stage_dir}/${name}-${target}"
					App.build_for!(entry, target, thin, profile, replacements, selection)?
					$slices = $slices.append(thin)
				}
				var $bytes = []
				for thin in $slices {
					$bytes = $bytes.append(Path.read_bytes!(Path.utf8(thin))?)
				}
				universal = Universal.merge($bytes) ? |problem| NotUniversal(problem)
				# A copy keeps the thin program's execute permission, which
				# writing over it keeps too.
				first = $slices.first() ? |_| NotUniversal(NotAProgram)
				Path.copy!(Path.utf8(first), Path.utf8(program))?
				Path.write_bytes!(Path.utf8(program), universal)?
			}
		}
		App.place_assets!("${stage_dir}/assets")?
		Ok({ name, program })
	}

	## Compile the app's root module for one target with the selected profile.
	build_for! : Str, Str, Str, BuildProfile.Profile, List(Str), VariantFiles.Selection => Try({}, _)
	build_for! = |entry, target, program, profile, replacements, selection| {
		flags = BuildProfile.flags(profile)
		Stdout.line!("Building ${entry} for ${target} (${BuildProfile.name(profile)}: ${Str.join_with(flags, " ")})...")?
		args = ["build", entry, "--target=${target}", "--output=${program}"].concat(flags).concat(replacements)
		VariantFiles.verify!(selection)?
		built = Cmd.new("roc").args(args.map(OsStr.from_str)).inherit_stdio().run!()
		VariantFiles.verify!(selection)?
		output = built?
		if output.status != Exited(0) {
			return Err(BuildFailed)
		}
		Ok({})
	}

	## Configured builds need private output too, since a second compiler
	## can start while the first notices that it lost the selection.
	stage : VariantFiles.Selection -> Str
	stage = |selection| match selection {
		NoSelection => App.work
		Selected({ nonce, .. }) => "${App.work}/build-${nonce}"
	}

	prepare_stage! : VariantFiles.Selection => Try({}, _)
	prepare_stage! = |selection| {
		if selection != NoSelection {
			Path.create_all!(Path.utf8(App.work))?
			Path.create_dir!(Path.utf8(App.stage(selection)))?
		}
		Ok({})
	}

	clean_stage! : VariantFiles.Selection => {}
	clean_stage! = |selection| {
		if selection != NoSelection {
			_ = Path.delete_all!(Path.utf8(App.stage(selection)))
		}
	}

	## A target's name in a sentence.
	target_name : Str -> Str
	target_name = |target| if (target == "x64mac") "Intel Macs (x64mac)" else "Apple silicon Macs (arm64mac)"

	## Where an app keeps its images and other files, in its directory.
	assets : Str
	assets = "assets"

	## Copy the app's `assets/` to `dir`, replacing what was there. The
	## program looks for `assets/` beside it, or in the `.app`'s
	## `Contents/Resources/` (`docs/files.adoc`, "Ship assets and an icon with an app").
	place_assets! : Str => Try({}, _)
	place_assets! = |dir| {
		destination = Path.utf8(dir)
		if Path.exists!(destination)? {
			if Path.is_dir!(destination)? {
				Path.delete_all!(destination)?
			} else {
				Path.delete!(destination)?
			}
		}
		if App.has_assets!()? {
			Path.copy_dir!(Path.utf8(App.assets), destination)?
		}
		Ok({})
	}

	## Whether the optional assets path is present, which requires it to be a directory.
	has_assets! : () => Try(Bool, _)
	has_assets! = || {
		dir = Path.utf8(App.assets)
		exists = Path.exists!(dir)?
		if exists and !(Path.is_dir!(dir)?) {
			return Err(AssetsNotADirectory)
		}
		Ok(exists)
	}

	## The app's icon as an `.icns`: `assets/icon.icns` as it is, or
	## `assets/icon.png` wrapped in one; none if there is neither.
	icon! : () => Try(Icon.Checked, _)
	icon! = || {
		png = Path.utf8("${App.assets}/${Icon.png}")
		icns = Path.utf8("${App.assets}/${Icon.icns}")
		match (Path.exists!(png)?, Path.exists!(icns)?) {
			(Bool.True, Bool.True) => Err(TwoIcons)
			(Bool.True, _) =>
				match Icon.from_png(Path.read_bytes!(png)?) {
					Ok(bytes) => Ok(Icns(bytes))
					Err(problem) => Err(BadIcon(problem))
				}
			(_, Bool.True) => {
				bytes = Path.read_bytes!(icns)?
				if (Icon.is_icns(bytes)) Ok(Icns(bytes)) else Err(BadIcon(NotIcns))
			}
			_ => Ok(NoIcon)
		}
	}

	## Check the metadata and optional icon used by both build and test --check.
	validate_app_inputs! : () => Try({ fields : Meta.Fields, icon : Icon.Checked }, _)
	validate_app_inputs! = || {
		file = Path.utf8(Meta.file)
		fields = if (Path.exists!(file)?) Meta.validate_file(Path.read_utf8!(file)?)? else Meta.none
		_ = App.has_assets!()?
		icon = App.icon!()?
		Ok({ fields, icon })
	}

	Bundle : { bundle : Str, path : Str, name : Str, meta : Meta.Resolved }

	## Build and publish `<name>.app`, universal or for one Mac.
	build! : Command.Built, VariantFiles.Selection => Try({}, _)
	build! = |chosen, selection| {
		built = App.make_bundle!(chosen, selection)?
		result = App.publish!(built, selection, Move)
		App.clean_stage!(selection)
		result
	}

	## Configured builds keep their bundle private until the caller finishes
	## launching or packaging it, even if another command publishes its own.
	make_bundle! : Command.Built, VariantFiles.Selection => Try(Bundle, _)
	make_bundle! = |chosen, selection| {
		Meta.check(chosen.fields, Flag)?
		inputs = App.validate_app_inputs!()?
		App.prepare_stage!(selection)?
		result = App.bundle!(chosen, inputs, selection)
		if result.is_err() {
			App.clean_stage!(selection)
		}
		result
	}

	bundle! : Command.Built, { fields : Meta.Fields, icon : Icon.Checked }, VariantFiles.Selection => Try(Bundle, _)
	bundle! = |{ fields: flags, how, profile, override, .. }, { fields, icon }, selection| {
		entry = App.entry!()?
		replacements = App.replacement_args!(entry, override)?
		{ name, program } = App.compile!(entry, { how, profile }, replacements, selection)?
		meta = Meta.resolve(Meta.over(flags, fields), name)
		bundle = "${Meta.bundle_name(meta.name)}.app"
		path = if (selection == NoSelection) bundle else "${App.stage(selection)}/${bundle}"
		if Path.exists!(Path.utf8(path))? {
			Path.delete_all!(Path.utf8(path))?
		}
		Path.create_all!(Path.utf8("${path}/Contents/MacOS"))?
		Path.create_all!(Path.utf8("${path}/Contents/Resources"))?
		Path.copy!(Path.utf8(program), Path.utf8("${path}/Contents/MacOS/${name}"))?
		App.place_assets!("${path}/Contents/Resources/assets")?
		has_icon = match icon {
			Icns(bytes) => {
				Path.write_bytes!(Path.utf8("${path}/Contents/Resources/${Icon.bundled}"), bytes)?
				Bool.True
			}
			NoIcon => Bool.False
		}
		Path.write_utf8!(Path.utf8("${path}/Contents/Info.plist"), App.info_plist(meta, name, has_icon))?
		Stdout.line!("Built ${bundle}: ${meta.name} ${meta.release} (${meta.id}), for ${App.built_for(how)} with macOS ${meta.minimum_macos} or later.")?
		Ok({ bundle, path, name, meta })
	}

	## Publish a complete public bundle. A running app retains its private
	## copy so lookups relative to the executable remain stable until exit.
	publish! : Bundle, VariantFiles.Selection, [Move, Copy] => Try({}, _)
	publish! = |built, selection, operation| {
		if selection == NoSelection {
			return Ok({})
		}
		source = if operation == Copy {
			dir = Path.utf8("${App.stage(selection)}/publish")
			Path.create_dir!(dir)?
			copy = dir.join(built.bundle)
			Path.copy_dir!(Path.utf8(built.path), copy)?
			copy
		} else {
			Path.utf8(built.path)
		}
		publish_outputs!(built.bundle, source, [])
	}

	## Make both public artifacts visible under one publication lock. The
	## archive and its backup live on the same filesystem as its destination.
	publish_package! : Bundle, { staged : Str, destination : Str, backup : Str } => Try({}, _)
	publish_package! = |built, archive| {
		output = {
			source: Path.utf8(archive.staged),
			destination: Path.utf8(archive.destination),
			backup: Path.utf8(archive.backup),
			kind: ArchiveFile,
		}
		publish_outputs!(built.bundle, Path.utf8(built.path), [output])
	}

	## Publish the bundle and run this build's program until the app quits.
	run! : Command.Built, VariantFiles.Selection => Try({}, _)
	run! = |chosen, selection| {
		built = App.make_bundle!(chosen, selection)?
		outcome = App.run_bundle!(chosen.how, built, selection)
		App.clean_stage!(selection)
		outcome
	}

	run_bundle! : Command.BuildMode, Bundle, VariantFiles.Selection => Try({}, _)
	run_bundle! = |how, built, selection| {
		App.publish!(built, selection, Copy)?
		{ bundle, path, name, .. } = built
		match App.system(System.target!()) {
			Mac(own) if !App.runs_on(how, own) => return Err(NotThisMac({ bundle, mac: App.target_name(own), built: App.built_for(how) }))
			Mac(_) => {}
			Other(here) => return Err(NotAMac({ command: "run", system: here, bundle }))
		}
		Stdout.line!("Running ${bundle}. Quit it (Command-Q) to return here.")?
		ran = Cmd.new(OsStr.from_str("${path}/Contents/MacOS/${name}")).inherit_stdio().run!()?
		match ran.status {
			Exited(0) => Ok({})
			Exited(code) => Err(AppFailed("exited with code ${code.to_str()}"))
			Signaled(signal) => Err(AppFailed("stopped on signal ${signal.to_str()}"))
		}
	}

	## Start `roc src/main.roc`, from `.macos/` (`dev_run`), with this terminal, until it ends: Roc's
	## run mode, which rebuilds the app when a file it reads is saved and swaps
	## the new code in, for Command-R (*Reload*) to remount. The bare program
	## finds the app's `assets/`; `macos.json` and the icon belong to the
	## `.app`, which this does not make.
	dev! : PlatformOverride.Choice => Try({}, _)
	dev! = |override| {
		entry = App.entry!()?
		match App.system(System.target!()) {
			Mac(_) => {}
			Other(here) => return Err(DevNotAMac(here))
		}
		if !Cmd.check_available!("roc") {
			return Err(RocMissing)
		}
		replacements = App.replacement_args!(entry, override)?
		selection = VariantFiles.select!(DevCmd, DefaultVariant)?
		if selection != NoSelection {
			Stderr.line!("Restart dev after changing config files.")?
		}
		Path.create_all!(Path.utf8(App.work))?
		Stdout.line!("Running ${entry} with `roc ${entry}`: it rebuilds when you save, and Command-R in the app shows the new code.")?
		dev = App.dev_run(entry, Env.var_str!(OsStr.from_str("ROC_ASSETS")).is_ok(), replacements)
		VariantFiles.verify!(selection)?
		ran = Cmd.new("roc")
			.args(dev.args.map(OsStr.from_str))
			.envs(dev.env.map(|(name, value)| (OsStr.from_str(name), OsStr.from_str(value))))
			.cwd(Path.utf8(dev.dir))
			.inherit_stdio()
			.run!()?
		match ran.status {
			Exited(0) => Ok({})
			Exited(code) => Err(DevFailed({ how: "exited with code ${code.to_str()}", code, entry }))
			Signaled(signal) => Err(DevFailed({ how: "stopped on signal ${signal.to_str()}", code: 128 + signal, entry }))
		}
	}

	## How `dev` runs the app's `entry`: from the build directory, so the
	## directory Roc's watcher makes in its working directory (`.zig-cache/`,
	## for the list of files it watches) lands in `.macos/`, not in the
	## app's directory. The app then looks for its images in `../assets`, the
	## app's `assets/`, unless `ROC_ASSETS` already says where they are.
	dev_run : Str, Bool, List(Str) -> { dir : Str, args : List(Str), env : List((Str, Str)) }
	dev_run = |entry, assets_set, replacements| {
		dir: App.work,
		args: replacements.append("../${entry}"),
		env: if (assets_set) [] else [("ROC_ASSETS", "../${App.assets}")],
	}

	## Whether the app can run here: a Mac runs it, Apple silicon or Intel,
	## and its own Roc target is the one `test` builds for. Otherwise, the
	## system's name for a sentence.
	system : System.Target -> [Mac(Str), Other(Str)]
	system = |target|
		match (target.os(), target.arch()) {
			(MacOS(_), Arm64) => Mac("arm64mac")
			(MacOS(_), X64) => Mac("x64mac")
			(Linux(_), _) => Other("Linux")
			(Windows(_), _) => Other("Windows")
		}

	## The last part of a path, `/` or `\` separated.
	last_part : Str -> Str
	last_part = |path| path.split_on("\\").last().map_ok(|rest| rest.split_on("/").last() ?? rest) ?? path

	## The app's name, from its directory: lower-case letters, digits and
	## hyphens, which a bundle identifier also allows.
	app_name : Str -> Str
	app_name = |dir| {
		bytes = dir.to_utf8().map(
			|b|
				if b >= 'A' and b <= 'Z' {
					b + 32
				} else if (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') {
					b
				} else {
					'-'
				},
		)
		name = Str.from_utf8_lossy(bytes)
		if (name.is_empty() or name.to_utf8().all(|b| b == '-')) "app" else name
	}

	## The app's `Info.plist`, for the program `executable`. With an icon,
	## `CFBundleIconFile` names it; a copyright and a category are written
	## only when given. `LSMinimumSystemVersion` is by default the `minos`
	## Roc's linker writes.
	info_plist : Meta.Resolved, Str, Bool -> Str
	info_plist = |meta, executable, icon| {
		optional = [
			("NSHumanReadableCopyright", meta.copyright),
			("LSApplicationCategoryType", meta.category),
			("CFBundleIconFile", if (icon) Icon.bundled.drop_suffix(".icns") else ""),
		]
		extra = optional.keep_if(|(_, value)| !value.is_empty()).map(|(key, value)| "\t<key>${key}</key><string>${App.escape(value)}</string>\n")
		\\<?xml version="1.0" encoding="UTF-8"?>
		\\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
		\\<plist version="1.0">
		\\<dict>
		\\	<key>CFBundleIdentifier</key><string>${meta.id}</string>
		\\	<key>CFBundleName</key><string>${App.escape(meta.name)}</string>
		\\	<key>CFBundleDisplayName</key><string>${App.escape(meta.name)}</string>
		\\	<key>CFBundleExecutable</key><string>${executable}</string>
		\\	<key>CFBundlePackageType</key><string>APPL</string>
		\\	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
		\\	<key>CFBundleShortVersionString</key><string>${meta.version}</string>
		\\	<key>CFBundleVersion</key><string>${meta.build}</string>
		\\	<key>NSPrincipalClass</key><string>NSApplication</string>
		\\	<key>NSHighResolutionCapable</key><true/>
		\\	<key>LSMinimumSystemVersion</key><string>${meta.minimum_macos}</string>
		\\${Str.join_with(extra, "")}</dict>
		\\</plist>
		\\
	}

	## Text as XML character data.
	escape : Str -> Str
	escape = |text| text.replace_each("&", "&amp;").replace_each("<", "&lt;").replace_each(">", "&gt;")
}

Publication : { source : Path.Path, destination : Path.Path, backup : Path.Path, kind : [AppDirectory, ArchiveFile] }

## Hold the lock through both replacements, rollback and backup cleanup.
publish_outputs! : Str, Path.Path, List(Publication) => Try({}, _)
publish_outputs! = |bundle, source, additional| {
	lock = Path.utf8("${App.work}/.bundle.lock")
	match Path.create_dir!(lock) {
		Err(PathErr(AlreadyExists, _)) => return Err(BundleBusy)
		Err(problem) => return Err(problem)
		Ok({}) => {}
	}
	output = { source, destination: Path.utf8(bundle), backup: lock.join(bundle), kind: AppDirectory }
	match replace_outputs!([output].concat(additional)) {
		Err(PublicationRestoreFailed(paths)) => Err(PublicationRestoreFailed(paths))
		Err(problem) => {
			_ = Path.delete_empty!(lock)
			Err(problem)
		}
		Ok(backups) => {
			for old in backups {
				removed = if (old.kind == AppDirectory) Path.delete_all!(old.backup) else Path.delete!(old.backup)
				removed ? |_| PublicationCleanupFailed(old.backup.display())
			}
			Path.delete_empty!(lock) ? |_| PublicationCleanupFailed(lock.display())
			Ok({})
		}
	}
}

## Install in order and unwind in reverse on failure. Keep every old
## artifact until the last replacement succeeds.
replace_outputs! : List(Publication) => Try(List(Publication), _)
replace_outputs! = |outputs| match outputs {
	[] => Ok([])
	[output, .. as rest] => {
		{ source, destination, backup, kind } = output
		present = match Path.type!(destination) {
			Err(PathErr(NotFound, _)) => Bool.False
			Err(problem) => return Err(problem)
			Ok(IsDir) if kind == AppDirectory => Bool.True
			Ok(IsFile) if kind == ArchiveFile => Bool.True
			Ok(_) => return Err(PublicationDestination(destination.display()))
		}
		if present {
			Path.rename!(destination, backup)?
		}
		installed = Path.rename!(source, destination)
		outcome = match installed {
			Ok({}) => replace_outputs!(rest)
			Err(problem) => Err(problem)
		}
		match outcome {
			Ok(backups) => Ok(if (present) backups.append(output) else backups)
			Err(problem) => {
				restored = restore_output!(output, present, installed.is_ok())
				if restored.is_ok() {
					Err(problem)
				} else {
					path = destination.display()
					match problem {
						PublicationRestoreFailed(paths) => Err(PublicationRestoreFailed(paths.append(path)))
						_ => Err(PublicationRestoreFailed([path]))
					}
				}
			}
		}
	}
}

restore_output! : Publication, Bool, Bool => Try({}, _)
restore_output! = |{ source, destination, backup, .. }, present, installed| {
	if installed {
		Path.rename!(destination, source)?
	}
	if present {
		Path.rename!(backup, destination)?
	}
	Ok({})
}

expect [App.app_name("My App"), App.app_name("counter"), App.app_name("todo_list"), App.app_name("..")] == ["my-app", "counter", "todo-list", "app"]

## An app's root module is `src/main.roc`, where `init` puts it.
expect [App.entry_of(Bool.True), App.entry_of(Bool.False)] == [Ok("src/main.roc"), Err(NoMainRoc)]

## A build names the Macs it supports.
expect [App.built_for(Universal), App.built_for(Native("x64mac")), App.built_for(Native("arm64mac"))] == ["Apple silicon and Intel Macs", "Intel Macs (x64mac)", "Apple silicon Macs (arm64mac)"]

## An Intel Mac cannot run an Apple silicon build; everything else runs.
expect [App.runs_on(Native("arm64mac"), "x64mac"), App.runs_on(Native("arm64mac"), "arm64mac"), App.runs_on(Native("x64mac"), "arm64mac"), App.runs_on(Universal, "x64mac")] == [Bool.False, Bool.True, Bool.True, Bool.True]

expect [App.last_part("/Users/me/counter"), App.last_part("C:\\Users\\me\\counter"), App.last_part("counter")] == ["counter", "counter", "counter"]

## Without metadata the plist has the defaults, and no optional keys.
expect {
	text = App.info_plist({ ..Meta.resolve(Meta.none, "counter"), name: "Tom & Jerry" }, "counter", Bool.False)
	text.contains("<key>CFBundleIdentifier</key><string>com.example.counter</string>")
		and text.contains("<key>CFBundleName</key><string>Tom &amp; Jerry</string>")
		and text.contains("<key>CFBundleExecutable</key><string>counter</string>")
		and text.contains("<key>CFBundleShortVersionString</key><string>0.1</string>")
		and text.contains("<key>CFBundleVersion</key><string>0.1</string>")
		and text.contains("<key>LSMinimumSystemVersion</key><string>15.0</string>")
		and !text.contains("CFBundleIconFile")
		and !text.contains("NSHumanReadableCopyright")
}

## An app with an icon names it, `Contents/Resources/AppIcon.icns`; a
## copyright and a category are written when given.
expect {
	meta = { ..Meta.resolve(Meta.none, "about"), version: "1.2.0", build: "7", copyright: "© 2026 <Jane>", category: "public.app-category.utilities" }
	text = App.info_plist(meta, "about", Bool.True)
	text.contains("\t<key>NSHumanReadableCopyright</key><string>© 2026 &lt;Jane&gt;</string>\n\t<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>\n\t<key>CFBundleIconFile</key><string>AppIcon</string>\n</dict>")
		and text.contains("<key>CFBundleShortVersionString</key><string>1.2.0</string>")
		and text.contains("<key>CFBundleVersion</key><string>7</string>")
}

## `dev` runs `roc ../src/main.roc` from `.macos/`, so Roc's `.zig-cache/`
## lands there, and points the app at its `assets/` unless `ROC_ASSETS` is
## set.
expect [App.dev_run("src/main.roc", Bool.False, []), App.dev_run("src/main.roc", Bool.True, [])] == [{ dir: ".macos", args: ["../src/main.roc"], env: [("ROC_ASSETS", "../assets")] }, { dir: ".macos", args: ["../src/main.roc"], env: [] }]

## Preserve the declaration in the pure arguments and put compiler flags
## before the app entry in dev, since arguments after it reach the app.
expect {
	header = "# platform \"ignore this\"\napp [main!] {\n pkg: \"../logic/main.roc\",\n ui: platform\n \"../current/main.roc\",\n}\n"
	next = ReplacePlatform("/checkout/candidate/main.roc")
	expected = ["--replace-dep", "../current/main.roc", "/checkout/candidate/main.roc"]
	App.platform_source(header) == Ok("../current/main.roc")
		and App.replace_args({ header, override: next }) == Ok(expected)
		and App.replace_args({ header: "", override: DefaultPlatform }) == Ok([])
		and App.replace_args({ header: "app [main!] { pkg: \"../logic/main.roc\" }", override: next }) == Err(NoPlatformInHeader)
		and App.dev_run("src/main.roc", Bool.False, expected).args == expected.append("../src/main.roc")
}
