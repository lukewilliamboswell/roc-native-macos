#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
	tool: "../cli/development.roc",
}

import cli.Cmd
import cli.Duration
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import tool.Stamp
import src/Build
import src/Bundle
import src/HostRecord
import src/Release
import src/Repo
import src/Spec
import src/SpecFile
import src/SpecRun
import src/TcpServer

## The `bundle` task: the platform bundle an app author's header names.
##
##     blueprint run bundle                              # build/platform/<hash>.tar.zst
##     blueprint run bundle -- --output-dir DIR          # somewhere else
##     blueprint run bundle -- --test                    # then create, build and test an app against it
##     blueprint run bundle -- --prebuilt                # bundle the inputs already built
##
## It builds the platform's native inputs (`scripts/build.roc -- --platform`)
## unless `--prebuilt`, stages the tracked `platform/*.roc` modules, the
## native hosts `targets/arm64mac/libhost.a` and `targets/x64mac/libhost.a`
## (Apple silicon and Intel), the generated linker stubs
## `targets/macos-sysroot/` and the licence notices under `build/`, and runs
## `roc bundle` there. The output directory then holds exactly one
## content-addressed `<hash>.tar.zst`.
##
## `--test` checks the bundle as an author would use it. It copies the
## bundle to `build/bundle-test/served/` and serves that on localhost (the
## compiler accepts `http` only for localhost), makes the installable app tool
## there naming the served URLs (`scripts/release.roc -- tool`), and then,
## with an empty Roc package cache, takes an author's first steps outside
## the checkout: `roc run macos init my-app`, which writes the starter app
## (`examples/media-player`, with `src/main.roc`), then `test --check`, `build`, `test` (its
## `expect`s and specs) and `star --check` (its declared examples) in
## `my-app/`. It writes the counter with `init --simple my-counter` and runs
## its specs with `test`. It packages the starter twice with `roc run macos ci package`, and
## checks that the two zips are
## the same bytes, hold the sealed bundle with each entry's Unix mode, and
## extract with `ditto` to an app whose seal verifies and whose program runs
## a spec. A copy with the development marker removed must ignore the spec.
## `actionlint`, when it is on PATH, lints the release
## workflow `init` wrote. Then it builds and
## tests an app with assets, `tests/apps/assets` with its `assets/` and
## specs, through the tool, checks that its bundle holds the assets
## and an icon made from `assets/icon.png`, and runs a case on the program
## inside the bundle, which must find its images in `Contents/Resources`.
## It also builds the unchanged Counter against the served bundle with
## `--platform`. Last, it runs the assets case under `roc run macos dev`
## with a relative local replacement, where the bare program must find
## its images in `assets/` of the app's directory. It also checks the
## native slice and bundle contents from `dev --bundle` and runs its spec.
## It packages `tests/apps/sandbox` for the App Sandbox and reads the
## entitlements of its signature.
##
## The package compiler is the `roc` on PATH.
main! : List(OsStr) => Try({}, _)
main! = |raw_args| {
	options = match Bundle.options(raw_args.map(OsStr.display)) {
		Ok(found) => found
		Err(Unknown(arg)) => {
			warn!("bundle: unknown option ${arg}; the options are --output-dir DIR, --prebuilt and --test")
			return Err(Exit(2))
		}
		Err(MissingValue(arg)) => {
			warn!("bundle: ${arg} needs a value")
			return Err(Exit(2))
		}
	}
	root = Env.cwd!()?.display()
	out = if (options.output_dir.starts_with("/")) options.output_dir else "${root}/${options.output_dir}"
	if !options.prebuilt {
		step!(Cmd.new("roc-stable").args(["scripts/build.roc", "--", "--platform"]).env("ROC", "roc"), "scripts/build.roc -- --platform")?
	}
	for input in Bundle.host_libraries.append(Bundle.sysroot) {
		if !(Path.exists!(Path.utf8("platform/${input}"))?) {
			warn!("bundle: platform/${input} is not built: run `blueprint run build` (or drop --prebuilt)")
			return Err(Exit(1))
		}
	}
	for target in Build.host_targets {
		library = "platform/${Build.host_library(target)}"
		recorded = HostRecord.read!({ library, record: "platform/${Build.host_fingerprint_file(target)}" })
		if recorded.is_empty() or Build.is_development(recorded) {
			what = if (recorded.is_empty()) "was left by a build that stopped" else "is a development build"
			warn!("bundle: ${library} ${what}: run `blueprint run build -- --platform` first")
			return Err(Exit(1))
		}
	}

	# Stage the platform with its notices, so `roc bundle` sees one tree.
	stage = "${root}/build/bundle-stage"
	fresh!(stage)?
	listed = Cmd.new("git").args(["ls-files", "--", "platform/*.roc"]).capture!()?
	modules = listed.split_on("\n").keep_if(|line| !line.is_empty()).map(|path| path.drop_prefix("platform/")).drop_if(|name| name == "test.roc")
	for name in modules {
		Path.copy!(Path.utf8("platform/${name}"), Path.utf8("${stage}/${name}"))?
	}
	for library in Bundle.host_libraries {
		Path.create_all!(Path.utf8("${stage}/${Str.join_with(library.split_on("/").drop_last(1), "/")}"))?
		Path.copy!(Path.utf8("platform/${library}"), Path.utf8("${stage}/${library}"))?
	}
	Path.copy_dir!(Path.utf8("platform/${Bundle.sysroot}"), Path.utf8("${stage}/${Bundle.sysroot}"))?
	for notice in Bundle.notices {
		Path.copy!(Path.utf8(notice), Path.utf8("${stage}/${notice}"))?
	}
	target_files = walk!(stage, "targets")?
	files = Bundle.files(modules, target_files)

	fresh!(out)?
	step!(Cmd.new("roc").args(["bundle"].concat(files).concat(["--output-dir", out]).map(OsStr.from_str)).cwd(Path.utf8(stage)), "roc bundle (${files.len().to_str()} files)")?
	files_out = Path.list!(Path.utf8(out))?.keep_oks(Path.filename).map(Path.display)
	bundle = match Release.platform_bundle(files_out) {
		Ok(name) => name
		Err(NotOne(count)) => {
			warn!("bundle: roc bundle wrote ${count.to_str()} hash-named .tar.zst files to ${out}, not one")
			return Err(Exit(1))
		}
	}
	digest = Cmd.new("shasum").args(["-a", "256", "${out}/${bundle}"]).capture!()?.split_on(" ").first() ?? ""
	size = Path.size_in_bytes!(Path.utf8("${out}/${bundle}"))?
	note!("bundle: ${out}/${bundle}")
	note!("bundle: ${size.to_str()} bytes, sha256 ${digest}")
	if options.test {
		consumer_test!(root, out, bundle)?
	}
	Ok({})
}

## Serve a copy of the bundle on localhost, make the installable app tool naming
## it there, and create, build, test and package an app with the tool.
consumer_test! : Str, Str, Str => Try({}, _)
consumer_test! = |root, out, bundle| {
	dir = "${root}/build/bundle-test"
	served_dir = "${dir}/served"
	fresh!(dir)?
	Path.create_all!(Path.utf8(served_dir))?
	Path.copy!(Path.utf8("${out}/${bundle}"), Path.utf8("${served_dir}/${bundle}"))?
	server = Cmd.new("python3")
		.args(["-I", "-u", "-c", OsStr.from_str(Bundle.serve_script), OsStr.from_str(served_dir)])
		.stdin(Null)
		.stdout(Pipe)
		.stderr(MergeWithStdout)
		.spawn!()?
	result = match served!(server) {
		Ok(port) =>
			match first_steps!(root, dir, "http://localhost:${port.to_str()}", bundle) {
				Ok({}) =>
					match package_app!(dir) {
						Ok({}) => {
							url = "http://localhost:${port.to_str()}/${bundle}"
							match assets_app!(root, dir, url) {
								Ok({}) => sandbox_app!(root, dir, url)
								Err(problem) => Err(problem)
							}
						}
						Err(problem) => Err(problem)
					}
				Err(problem) => Err(problem)
			}
		Err(problem) => Err(problem)
	}
	server.kill!() ?? {}
	server.close!() ?? {}
	match result {
		Ok({}) => {
			note!("bundle: the installed tool created, built, tested and packaged the starter app, created and tested the counter with init --simple, built unchanged Counter against the served bundle, and tested ${Bundle.assets_fixture} with its assets under build, dev and dev --bundle")
			Ok({})
		}
		Err(problem) => {
			warn!("bundle: ${problem}")
			Err(Exit(1))
		}
	}
}

## The port the server reports, from its first line of output.
served! : Cmd.Child => Try(U16, Str)
served! = |server|
	match server.read!(Duration.seconds(30)) {
		Ok(Stdout(bytes)) => Bundle.served_port(Str.from_utf8_lossy(bytes)).map_err(|_| "the local server printed no port: ${Str.from_utf8_lossy(bytes)}")
		Ok(Stderr(bytes)) => Err("the local server failed: ${Str.from_utf8_lossy(bytes)}")
		Err(error) => Err("the local server did not start: ${Str.inspect(error)}")
	}

## `roc run macos init my-app`, then the portable check, `build`, both test profiles and `star --check`
## followed by `init --simple my-counter` and `test` there, with the tool
## and platform fetched from `base_url`.
first_steps! : Str, Str, Str, Str => Try({}, Str)
first_steps! = |root, dir, base_url, bundle| {
	served_dir = "${dir}/served"
	step!(Cmd.new("roc-stable").args(["${root}/scripts/release.roc", "--", "tool", Bundle.test_version, served_dir, "--base-url", base_url].map(OsStr.from_str)), "scripts/release.roc -- tool ${Bundle.test_version} build/bundle-test/served --base-url ${base_url}") ? |_| "the tool bundle could not be made"
	files = Path.list!(Path.utf8(served_dir)) ? |_| "could not list the served release files"
	tool = Release.find_tool_bundle(files.keep_oks(Path.filename).map(Path.display)) ? |NotOne(count)| "the served directory contains ${count.to_str()} tool bundles, expected one"
	tool_url = "${base_url}/${tool}"
	step!(isolated_roc(dir).args(["install", "macos", OsStr.from_str(tool_url)]).cwd(Path.utf8(dir)), "roc install macos ${tool_url}") ? |_| "the served tool could not be installed"
	# The first init also proves the binary works with neither a project
	# launcher nor cached compiler artifacts. A production workflow must
	# contain its exact release URL once in each job.
	first = Bundle.first_steps.first() ? |_| "the consumer test plan is missing init"
	init = Cmd.new("roc")
		.env("ROC_CACHE_DIR", OsStr.from_str("${dir}/offline-cache"))
		.env("ROC_INSTALL_DIR", OsStr.from_str("${dir}/install"))
		.args(["run", "macos"].concat(first.args).map(OsStr.from_str))
		.cwd(Path.utf8("${dir}/${first.cwd}"))
	step!(init, "roc run macos init my-app") ? |_| "the installed tool could not initialize the starter"
	starter_readme = Path.read_utf8!(Path.utf8("${root}/examples/media-player/README.md")) ? |_| "the checkout has no readable Music README"
	app_readme = Path.read_utf8!(Path.utf8("${dir}/my-app/README.md")) ? |_| "init wrote no readable Music README"
	if app_readme != starter_readme {
		return Err("init wrote a Music README that differs from the scaffold")
	}
	workflow = Path.read_utf8!(Path.utf8("${dir}/my-app/.github/workflows/release.yml")) ? |_| "init wrote no release workflow"
	if workflow.split_on("\n").keep_if(|line| line.trim() == "run: roc install macos '${tool_url}'").len() != 3 {
		return Err("the generated release workflow did not install the exact tool bundle in each of its three jobs")
	}
	if Path.exists!(Path.utf8("${dir}/my-app/macos.roc")) ?? Bool.False {
		return Err("init wrote a per-app launcher")
	}
	for { args, cwd } in Bundle.first_steps.drop_first(1) {
		shown = "roc run macos ${Str.join_with(args, " ")} (in ${cwd}/)"
		step!(isolated_roc(dir).args(["run", "macos"].concat(args).map(OsStr.from_str)).cwd(Path.utf8("${dir}/${cwd}")), shown) ? |_| "${shown} failed against the bundle"
	}
	counter = "${dir}/my-counter"
	if !(Path.exists!(Path.utf8("${counter}/tests/specs/increment.scm")) ?? Bool.False) {
		return Err("init --simple did not write the counter specs")
	}
	counter_workflow = Path.read_utf8!(Path.utf8("${counter}/.github/workflows/release.yml")) ? |_| "init --simple wrote no release workflow"
	if counter_workflow != workflow {
		return Err("init --simple wrote a different release workflow from init")
	}
	if Path.exists!(Path.utf8("${counter}/macos.roc")) ?? Bool.False {
		return Err("init --simple wrote a per-app launcher")
	}
	observed_specs!(root, dir)?
	failure_screenshots!(dir)?
	alternate_specs!(dir)?
	counter_override!(root, dir, "${base_url}/${bundle}")
}

isolated_roc : Str -> Cmd.Command
isolated_roc = |dir|
	Cmd.new("roc").env("ROC_CACHE_DIR", OsStr.from_str("${dir}/cache")).env("ROC_INSTALL_DIR", OsStr.from_str("${dir}/install"))
		.envs([Spec.no_printers].map(|(key, setting)| (OsStr.from_str(key), OsStr.from_str(setting))))

## Counter's local declaration resolves to this deliberately broken
## platform. A successful build proves Roc loaded the served replacement.
counter_override! : Str, Str, Str => Try({}, Str)
counter_override! = |root, dir, url| {
	tree = "${dir}/counter-consumer"
	app_dir = "${tree}/examples/counter"
	entry = Path.utf8("${app_dir}/src/main.roc")
	for sub in ["examples/counter/src", "platform"] {
		Path.create_all!(Path.utf8("${tree}/${sub}")) ? |_| "could not create Counter's ${sub} directory"
	}
	source = Path.utf8("${root}/examples/counter/src/main.roc")
	Path.copy!(source, entry) ? |_| "could not copy Counter's source"
	Path.write_utf8!(Path.utf8("${tree}/platform/main.roc"), "This is not Counter's platform.") ? |_| "could not create the original platform for Counter"
	shown = "roc run macos build --platform ${url} (in counter/)"
	note!("RUN ${shown}")
	result = isolated_roc(dir)
		.args(["run", "macos", "build", "--platform", url].map(OsStr.from_str))
		.cwd(Path.utf8(app_dir))
		.run!() ? |_| "${shown} could not start"
	stderr = Str.from_utf8_lossy(result.stderr_bytes)
	if result.status != Exited(0) or !(stderr.starts_with("Using replacement platform \"${url}\".")) {
		return Err("${shown} did not build and report the replacement:\n${stderr}\n${Str.from_utf8_lossy(result.stdout_bytes)}")
	}
	original = Path.read_bytes!(source) ? |_| "could not read the original Counter source"
	after = Path.read_bytes!(entry) ? |_| "could not read Counter's built source"
	if original != after {
		return Err("${shown} changed Counter's src/main.roc")
	}
	note!(stderr.split_on("\n").first() ?? "")
	Ok({})
}

## Exercise the installed tool and inspect each spec's own capture.
observed_specs! : Str, Str => Try({}, Str)
observed_specs! = |root, dir| {
	app_dir = "${dir}/my-app"
	command = isolated_roc(dir).cwd(Path.utf8(app_dir))
	# An invalid inherited setting would fail the host if plain test leaked it.
	shown = "roc run macos test --skip-expects (with an inherited ROC_HOST_OBSERVE)"
	step!(command.env("ROC_HOST_OBSERVE", "invalid").args(["run", "macos", "test", "--skip-expects"]), shown) ? |_| "test did not clear the inherited recorder setting"

	shown_recording = "roc run macos test --observe=lossless"
	note!("RUN ${shown_recording}")
	recorded = command.args(["run", "macos", "test", "--observe=lossless"]).run!() ? |_| "${shown_recording} could not start"
	output = Str.from_utf8_lossy(recorded.stdout_bytes)
	if recorded.status != Exited(0) {
		return Err("${shown_recording} failed:\n${output}\n${Str.from_utf8_lossy(recorded.stderr_bytes)}")
	}
	specs_dir = "${app_dir}/tests/specs"
	paths = Path.list!(Path.utf8(specs_dir)) ? |_| "could not list the starter specs"
	specs = SpecFile.names(paths.keep_oks(Path.filename).map(Path.display))
	for file in specs {
		if !SpecRun.is_demo!("${specs_dir}/${file}") {
			name = file.drop_suffix(".scm")
			capture = "${app_dir}/.macos/specs/${name}/observatory.db"
			if !output.contains("PASS tests/specs/${file}\n  Observatory: ${capture}\n") {
				return Err("${shown_recording} did not report ${capture} below its spec")
			}
			check_observed!(capture, "wait\nstandard\ncomplete\n")?
		}
	}

	# The same run writes both a capture and a screenshot. An unobserved
	# rerun refreshes the PNG and leaves the previous capture intact.
	out = "${app_dir}/.macos/specs/default"
	shot = Path.utf8("${out}/readme.png")
	bytes = Path.read_bytes!(shot) ? |_| "observed default saved no screenshot"
	if bytes.take_first(8) != [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] or !output.contains("Screenshot: .macos/specs/default/readme.png") {
		return Err("observed default did not report its PNG alongside its capture")
	}
	step!(command.args(["run", "macos", "test", "--skip-expects", "default"]), "roc run macos test --skip-expects default") ? |_| "could not rerun default without recording"
	check_observed!("${out}/observatory.db", "wait\nstandard\ncomplete\n")?

	# The second recording must replace an earlier file and retain full detail.
	step!(command.args(["run", "macos", "test", "--metrics", "--skip-expects", "--observe=full,lossless", "presets"]), "roc run macos test --metrics --observe=full,lossless presets") ? |_| "test could not record a second run of presets"
	check_observed!("${app_dir}/.macos/specs/presets/observatory.db", "wait\nfull\ncomplete\n")?
	probe = Cmd.new("python3")
		.env("ROC_CACHE_DIR", OsStr.from_str("${dir}/cache"))
		.env("ROC_INSTALL_DIR", OsStr.from_str("${dir}/install"))
		.args(["${root}/tests/tool/spec_recording.py", app_dir, "roc", "run", "macos"].map(OsStr.from_str))
	step!(probe, "Exercise spec recording paths and overlapping runs") ? |_| "the spec recording regression check failed"
	record = Cmd.new("python3")
		.env("ROC_CACHE_DIR", OsStr.from_str("${dir}/cache"))
		.env("ROC_INSTALL_DIR", OsStr.from_str("${dir}/install"))
		.args(["${root}/tests/tool/demo_recording.py", app_dir, "roc", "run", "macos"].map(OsStr.from_str))
	step!(record, "Check demo recording with the installed tool").map_err(|_| "the demo recording regression check failed")
}

check_observed! : Str, Str => Try({}, Str)
check_observed! = |capture, expected| {
	sql = "SELECT value FROM metadata WHERE key IN ('pressure', 'detail', 'final_state') ORDER BY CASE key WHEN 'pressure' THEN 1 WHEN 'detail' THEN 2 ELSE 3 END;"
	read = Cmd.new("sqlite3").args(["-batch", "-bail", "-readonly", capture, sql].map(OsStr.from_str)).run!() ? |_| "could not read ${capture}"
	if read.status != Exited(0) or Str.from_utf8_lossy(read.stdout_bytes) != expected {
		return Err("unexpected recording metadata in ${capture}: ${Str.from_utf8_lossy(read.stdout_bytes)}${Str.from_utf8_lossy(read.stderr_bytes)}")
	}
	Ok({})
}

## Run a single spec out of a separate directory while keeping the app's cwd.
alternate_specs! : Str => Try({}, Str)
alternate_specs! = |dir| {
	app_dir = "${dir}/my-app"
	live = "${app_dir}/tests/live"
	spec = Path.utf8("${live}/presets.scm")
	Path.create_dir!(Path.utf8(live)) ? |_| "could not create tests/live"
	Path.copy!(Path.utf8("${app_dir}/tests/specs/presets.scm"), spec) ? |_| "could not copy the presets spec to tests/live"
	command = isolated_roc(dir).cwd(Path.utf8(app_dir))
	# An absolute directory also exercises the runner's use of the selected path.
	shown = "roc run macos test --specs ${live} --skip-expects"
	note!("RUN ${shown}")
	result = command.args(["run", "macos", "test", "--specs", OsStr.from_str(live), "--skip-expects"]).run!() ? |_| "${shown} could not start"
	output = Str.from_utf8_lossy(result.stdout_bytes)
	if result.status != Exited(0) or !output.contains("PASS ${live}/presets.scm") or !output.contains("All 1 passed.") or output.contains("Running the expect tests") {
		stderr = Str.from_utf8_lossy(result.stderr_bytes)
		return Err("${shown} failed to run only the alternate spec without expects:\n${output}\n${stderr}")
	}
	note!(output.trim())

	# A rejected name must prevent an earlier selection from updating its dump.
	pending = "(test \"update\" (steps (expect-dump _)))\n"
	Path.write_utf8!(spec, pending) ? |_| "could not write the alternate spec's update fixture"
	Path.write_utf8!(Path.utf8("${live}/demo.scm"), "(demo \"demo\" (steps (expect-dump _)))\n") ? |_| "could not write the alternate demo"
	for (names, message) in [
		(["presets", "absent", "presets.scm"], "test could not find \"absent\", \"presets.scm\" (available spec names without the .scm suffix are \"demo\", \"presets\")"),
		(["presets", "demo"], "Spec \"demo\" is a demo"),
	] {
		rejected = command.args(["run", "macos", "test", "--specs", "tests/live", "--update"].concat(names).map(OsStr.from_str)).run!() ? |_| "the rejected named update could not start"
		if rejected.status != Exited(2) or !Str.from_utf8_lossy(rejected.stderr_bytes).contains(message) or !rejected.stdout_bytes.is_empty() {
			return Err("test --update did not refuse the entire selection (${Str.join_with(names, ", ")}) before running expects or specs")
		}
	}
	after = Path.read_utf8!(spec) ? |_| "could not read the alternate spec after rejected updates"
	if after != pending {
		return Err("a rejected named update rewrote the alternate spec")
	}
	# A named portable check ignores an unselected malformed spec and skips expects.
	Path.write_utf8!(Path.utf8("${live}/invalid.scm"), "(test") ? |_| "could not write the invalid spec fixture"
	check = ["run", "macos", "test", "--check", "--specs", "tests/live", "--skip-expects"]
	selected = command.args(check.append("presets").map(OsStr.from_str)).run!() ? |_| "the named portable check could not start"
	stages = Str.from_utf8_lossy(selected.stdout_bytes).split_on("\n").keep_if(|line| line.starts_with("Checking") or line.starts_with("Running the expect tests") or line.starts_with("Parsing specs"))
	if selected.status != Exited(0) or stages != ["Checking the app's source: roc check src/main.roc", "Checking macos.json and the app icon.", "Parsing specs in \"tests/live\"."] {
		return Err("test --check did not run the selected portable stages: ${Str.inspect(stages)}\n${Str.from_utf8_lossy(selected.stderr_bytes)}")
	}
	all = command.args(check.map(OsStr.from_str)).run!() ? |_| "the directory-wide portable check could not start"
	if all.status != Exited(1) or !Str.from_utf8_lossy(all.stderr_bytes).contains("1 of 3 specs could not be parsed") {
		return Err("test --check did not read every spec in the alternate directory")
	}
	# Roc exits 2 for warnings alone, even when all expects pass.
	entry = Path.utf8("${app_dir}/src/main.roc")
	source = Path.read_utf8!(entry) ? |_| "could not read the starter source"
	Path.write_utf8!(entry, source.concat("\nexpect {\n\tunused_check_probe = 1\n\tBool.True\n}\n")) ? |_| "could not add a warning-only expect"
	warning_check = command.args(["run", "macos", "test", "--check"]).run!()
	Path.write_utf8!(entry, source) ? |_| "could not restore the starter source"
	warned = warning_check ? |_| "the warning-only portable check could not start"
	if warned.status != Exited(0) or !Str.from_utf8_lossy(warned.stderr_bytes).contains("unused_check_probe") {
		return Err("test --check did not pass and show the compiler's warning:\n${Str.from_utf8_lossy(warned.stderr_bytes)}")
	}
	Ok({})
}

## Exercise failures, skips and a passing capture in the same directory.
## The spec's final CR must survive the out setup line's LF separator.
failure_screenshots! : Str => Try({}, Str)
failure_screenshots! = |dir| {
	app_dir = "${dir}/my-app"
	name = "photo\r"
	file = "tests/specs/${name}.scm"
	spec = Path.utf8("${app_dir}/${file}")
	shots = ".macos/specs/${name}"
	image = "${shots}/failure.png"
	command = isolated_roc(dir).cwd(Path.utf8(app_dir)).env("ROC_SURFACE_RENDERER", "cg")
	mismatch = "(expect-visible (text \"Missing screenshot fixture\"))"
	named = "(screenshot \"pass\")"
	early = "(click (button \"Missing screenshot fixture\"))"
	for (steps, status, enabled) in [
		(mismatch, Exited(1), Bool.True),
		(early, Exited(1), Bool.False),
		(early, Exited(1), Bool.True),
		("${mismatch} (require-metal)", Exited(1), Bool.True),
		("(require-metal) ${mismatch}", Exited(0), Bool.True),
		(named, Exited(0), Bool.True),
	] {
		Path.write_utf8!(spec, "(test \"failure-shot\" (steps ${steps}))\n") ? |_| "could not write the failure screenshot spec"
		args = ["run", "macos", "test", "--skip-expects", name]
		selected = if (enabled) args.append("--screenshot-on-failure") else args
		result = command.args(selected.map(OsStr.from_str)).run!() ? |_| "test could not start for the failure screenshot spec"
		out = Str.from_utf8_lossy(result.stdout_bytes)
		png = Path.utf8("${app_dir}/${image}")
		if result.status != status {
			return Err("test --screenshot-on-failure gave ${Str.inspect(result.status)} for ${steps}:\n${out}\n${Str.from_utf8_lossy(result.stderr_bytes)}")
		}
		if status == Exited(1) and enabled {
			bytes = Path.read_bytes!(png) ? |_| "the failed spec saved no screenshot at ${image}"
			if bytes.take_first(8) != [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] or !out.contains("FAIL ${file}") or !out.contains("Screenshot: ${image}") {
				return Err("the failing spec did not report its PNG:\n${out}")
			}
			Path.copy!(png, Path.utf8("${app_dir}/${shots}/stale.png")) ? |_| "could not seed a stale screenshot"
		} else {
			stale = Path.exists!(Path.utf8("${app_dir}/${shots}/stale.png")) ? |_| "could not check for a stale screenshot"
			failure = Path.exists!(png) ? |_| "could not check whether the failure screenshot was removed"
			if stale or failure or out.contains("Screenshot: ${image}") {
				return Err("a run that should keep no failure screenshot left stale output:\n${out}")
			}
			if status == Exited(0) and !out.contains("PASS ${file}") {
				return Err("the spec did not report its pass:\n${out}")
			}
			if steps == named and !out.contains("Screenshot: ${shots}/pass.png") {
				return Err("the passing spec did not report its named screenshot:\n${out}")
			}
		}
	}
	Path.delete!(spec) ? |_| "could not remove the failure screenshot spec"
	Ok({})
}

## `roc run macos ci package` the app `init` made, twice, as the release
## workflow `init` wrote does for a pushed pre-release tag
## with no secrets: both zips must be the same bytes, hold exactly the entries
## `Bundle.package_entries` names with their modes, pass `unzip -t`, and
## extract with `ditto` (as Archive Utility does) to an app whose seal
## `codesign --verify --strict` accepts and whose program runs a
## spec, and whose Info.plist has the tag's version. The workflow is linted
## when actionlint is on PATH.
package_app! : Str => Try({}, Str)
package_app! = |dir| {
	app_dir = "${dir}/my-app"
	zip = "${app_dir}/${Bundle.package_zip}"
	shown = "roc run macos ${Str.join_with(Bundle.package_args, " ")} (in my-app/)"
	var $digests = []
	for _ in ["first", "second"] {
		command = Bundle.package_env.fold(
			isolated_roc(dir).args(["run", "macos"].concat(Bundle.package_args).map(OsStr.from_str)).cwd(Path.utf8(app_dir)),
			|cmd, (name, value)| cmd.env(OsStr.from_str(name), OsStr.from_str(value)),
		)
		step!(command, shown) ? |_| "${shown} failed against the bundle"
		digest = Cmd.new("shasum").args(["-a", "256", OsStr.from_str(zip)]).capture!() ? |_| "could not take the digest of ${zip}"
		$digests = $digests.append(digest.split_on(" ").first() ?? "")
	}
	match $digests {
		[a, b] if a == b => note!("bundle: packaged twice, the same zip both times: sha256 ${a}")
		_ => return Err("roc run macos package made different zips from the same app: ${Str.join_with($digests, " and ")}")
	}
	bytes = Path.read_bytes!(Path.utf8(zip)) ? |error| "could not read ${zip}: ${Str.inspect(error)}"
	entries = Bundle.zip_entries(bytes) ? |_| "${zip} is not a zip archive"
	if entries != Bundle.package_entries {
		listed = Str.join_with(entries.map(|e| "${e.name} ${e.mode.to_str()}"), ", ")
		return Err("${zip} holds other entries or modes than a sealed my-app.app should: ${listed}")
	}
	step!(Cmd.new("unzip").args(["-tq", OsStr.from_str(zip)]), "unzip -tq ${Bundle.package_zip}") ? |_| "unzip found ${zip} damaged"
	extracted = "${dir}/extracted"
	fresh!(extracted) ? |_| "could not empty ${extracted}"
	step!(Cmd.new("ditto").args(["-x", "-k", OsStr.from_str(zip), OsStr.from_str(extracted)]), "ditto -x -k ${Bundle.package_zip}") ? |_| "ditto could not extract ${zip}"
	extracted_app = "${extracted}/my-app.app"
	step!(Cmd.new("codesign").args(["--verify", "--strict", "--verbose=2", OsStr.from_str(extracted_app)]), "codesign --verify --strict the extracted my-app.app") ? |_| "the extracted my-app.app's seal does not verify"
	plist = Path.read_utf8!(Path.utf8("${extracted_app}/Contents/Info.plist")) ? |error| "could not read the extracted Info.plist: ${Str.inspect(error)}"
	for line in Bundle.package_plist {
		if !plist.contains(line) {
			return Err("the packaged my-app.app's Info.plist does not hold ${line}, for the tag v1.0.0-rc.1")
		}
	}
	spec = "tests/specs/${Bundle.package_case}.scm"
	note!("RUN the extracted my-app.app/Contents/MacOS/my-app with ${spec}")
	passes!({ program: "${extracted_app}/Contents/MacOS/my-app", dir: app_dir, spec, update: Bool.False, bounds: Judged, metrics: Bool.False, failure_shot: NoFailureShot, args: [], env: [] }, "the extracted my-app.app's program")?
	locked_app!({ dir, app_dir, extracted_app, plist, spec })?
	workflow = "${app_dir}/.github/workflows/release.yml"
	if Cmd.check_available!("actionlint") {
		step!(Cmd.new("actionlint").args([OsStr.from_str(workflow)]), "actionlint my-app/.github/workflows/release.yml") ? |_| "actionlint found problems in the workflow init writes"
	} else {
		note!("bundle: actionlint is not on PATH, so the workflow init writes was not linted")
	}
	Ok({})
}

## Remove the development marker from a copy, then try the same spec.
locked_app! : { dir : Str, app_dir : Str, extracted_app : Str, plist : Str, spec : Str } => Try({}, Str)
locked_app! = |{ dir, app_dir, extracted_app, plist, spec }| {
	marker = "\t<key>RocDevelopmentVariables</key><true/>\n"
	if plist.split_on(marker).len() != 2 {
		return Err("the ad hoc package does not have exactly one development marker")
	}
	locked = "${dir}/locked.app"
	Path.copy_dir!(Path.utf8(extracted_app), Path.utf8(locked)) ? |_| "could not copy the sealed app for the distribution check"
	Path.write_utf8!(Path.utf8("${locked}/Contents/Info.plist"), plist.replace_each(marker, "")) ? |_| "could not remove the development marker"
	source = Path.read_utf8!(Path.utf8("${app_dir}/${spec}")) ? |_| "could not read the distribution check's spec"
	parsed = Spec.parse(source) ? |_| "could not parse the distribution check's spec"
	probe =
		\\import subprocess
		\\import sys
		\\
		\\steps = sys.stdin.buffer.read()
		\\warning = b"roc-native-macos: ROC_SPEC is ignored in an app signed for distribution"
		\\try:
		\\    result = subprocess.run([sys.argv[1], "--spec", "."], input=steps, capture_output=True, timeout=10)
		\\except subprocess.TimeoutExpired as result:
		\\    if (result.stderr or b"").splitlines().count(warning) != 1 or b"@done" in (result.stdout or b""):
		\\        sys.exit(f"unexpected output from the locked app: {result.stderr!r} {result.stdout!r}")
		\\else:
		\\    sys.exit(f"the locked app exited {result.returncode}: {result.stderr!r} {result.stdout!r}")
	command = Cmd.new("python3")
		.args(["-I", "-c", probe, "${locked}/Contents/MacOS/my-app"].map(OsStr.from_str))
		.cwd(Path.utf8(app_dir))
		.env("ROC_SPEC", "")
		.stdin(Bytes(Spec.lower(parsed).to_utf8()))
		.timeout(Duration.seconds(15))
	note!("RUN the locked app with ROC_SPEC and --spec")
	result = command.run!() ? |error| "could not run the locked app check: ${Str.inspect(error)}"
	if result.status != Exited(0) {
		return Err("the locked app check failed: ${Str.from_utf8_lossy(result.stderr_bytes)}")
	}
	Ok({})
}

## A fixture app with assets, beside the tool: its sources name the served
## bundle. It has the one spec that is asked for.
copy_fixture! : { root : Str, dir : Str, url : Str, name : Str, spec : Str } => Try(Str, Str)
copy_fixture! = |{ root, dir, url, name, spec }| {
	app_dir = "${dir}/${name}"
	source = Path.read_utf8!(Path.utf8("${root}/${Repo.fixture_apps}/${name}/src/main.roc")) ? |error| "could not read ${Repo.fixture_apps}/${name}/src/main.roc: ${Str.inspect(error)}"
	served = Release.archive_main(source, "../../../../platform/main.roc", url) ? |_| "${Repo.fixture_apps}/${name}/src/main.roc does not name ../../../../platform/main.roc"
	for sub in ["tests/specs", "src"] {
		Path.create_all!(Path.utf8("${app_dir}/${sub}")) ? |error| "could not create ${app_dir}/${sub}: ${Str.inspect(error)}"
	}
	Path.write_utf8!(Path.utf8("${app_dir}/src/main.roc"), served) ? |error| "could not write ${app_dir}/src/main.roc: ${Str.inspect(error)}"
	Path.copy_dir!(Path.utf8("${root}/${Repo.fixture_apps}/${name}/assets"), Path.utf8("${app_dir}/assets")) ? |error| "could not copy ${Repo.fixture_apps}/${name}/assets: ${Str.inspect(error)}"
	Path.copy!(Path.utf8("${root}/${Repo.fixture_apps}/${name}/${spec}"), Path.utf8("${app_dir}/${spec}")) ? |error| "could not copy ${spec}: ${Str.inspect(error)}"
	Ok(app_dir)
}

## Package an app that asks for the App Sandbox, and read what its signature
## allows. The app does not start, because macOS then makes a container for it in
## the person's Library. On a Mac that is thrown away, `ROC_SANDBOX_START` runs its
## spec on the packaged program. Its fixtures are in the bundle, which the sandbox
## lets it read.
sandbox_app! : Str, Str, Str => Try({}, Str)
sandbox_app! = |root, dir, url| {
	name = "sandbox"
	spec = "tests/specs/places.scm"
	app_dir = copy_fixture!({ root, dir, url, name, spec })?
	Path.copy!(Path.utf8("${root}/${Repo.fixture_apps}/${name}/macos.json"), Path.utf8("${app_dir}/macos.json")) ? |error| "could not copy the sandbox app's macos.json: ${Str.inspect(error)}"
	machine = Cmd.new("uname").args(["-m"]).capture!() ? |_| "could not identify the Mac that packages the sandbox app"
	target = if (machine.trim() == "arm64") "arm64mac" else "x64mac"
	shown = "roc run macos package --profile dev --target ${target} (in ${name}/)"
	step!(isolated_roc(dir).args(["run", "macos", "package", "--profile", "dev", "--target", OsStr.from_str(target)]).cwd(Path.utf8(app_dir)), shown) ? |_| "${shown} failed against the bundle"
	bundle = "${app_dir}/Sandbox Check.app"
	step!(Cmd.new("codesign").args(["--verify", "--strict", "--verbose=2", OsStr.from_str(bundle)]), "codesign --verify --strict Sandbox Check.app") ? |_| "the sandbox app's seal does not verify"
	allowed = Cmd.new("codesign").args(["-d", "--entitlements", "-", "--xml", OsStr.from_str(bundle)]).capture!() ? |_| "could not read the sandbox app's entitlements"
	keys = ["com.apple.security.app-sandbox", "com.apple.security.files.user-selected.read-write", "com.apple.security.files.bookmarks.app-scope", "com.apple.security.network.client"]
	if allowed.split_on("<key>").len() != keys.len() + 1 or !keys.all(|key| allowed.contains("<key>${key}</key><true/>")) {
		return Err("the sandbox app is signed with other entitlements than ${Str.join_with(keys, ", ")}: ${allowed}")
	}
	match Env.var_str!("ROC_SANDBOX_START") ?? "" {
		"" => {
			note!("bundle: the sandbox app was signed and not started")
			return Ok({})
		}
		"true" => {}
		other => return Err("ROC_SANDBOX_START is ${Str.inspect(other)}, and only \"true\" starts the sandbox app")
	}
	note!("RUN Sandbox Check.app in the App Sandbox with ${spec}")
	run = { program: "${bundle}/Contents/MacOS/${name}", dir: "${bundle}/Contents/Resources", spec, update: Bool.False, bounds: Judged, metrics: Bool.False, failure_shot: NoFailureShot, args: [], env: [] }
	result = TcpServer.during!([{ dir: app_dir, spec }], || SpecRun.run_at!(run, Path.utf8("${app_dir}/${spec}")))
	match result {
		Ok({ outcome: NotRun(why), .. }) => Err("the app in the App Sandbox did not run ${spec}: ${why}")
		_ => judged!(run, result, "the app in the App Sandbox")
	}
}

## The repository's fixture with assets, as an author would have it beside
## the tool: `src/main.roc` naming the served bundle, `assets/` and
## `tests/specs/`.
## `roc run macos build` and `test` it, check the bundle it made, and run its
## spec on the program inside the bundle, then under `roc run macos dev`.
assets_app! : Str, Str, Str => Try({}, Str)
assets_app! = |root, dir, url| {
	name = Bundle.assets_fixture
	spec = "tests/specs/${Bundle.assets_case}.scm"
	app_dir = copy_fixture!({ root, dir, url, name, spec })?
	for command in ["build", "test"] {
		shown = "roc run macos ${command} (in ${name}/)"
		step!(isolated_roc(dir).args(["run", "macos", OsStr.from_str(command)]).cwd(Path.utf8(app_dir)), shown) ? |_| "${shown} failed against the bundle"
	}
	resources = "${app_dir}/${name}.app/Contents/Resources"
	for file in Bundle.assets_expected {
		if !(Path.exists!(Path.utf8("${resources}/${file}")) ?? Bool.False) {
			return Err("roc run macos build put no ${file} in ${name}.app/Contents/Resources")
		}
	}
	plist = Path.read_utf8!(Path.utf8("${app_dir}/${name}.app/Contents/Info.plist")) ? |error| "could not read ${name}.app's Info.plist: ${Str.inspect(error)}"
	if !plist.contains("<key>CFBundleIconFile</key><string>AppIcon</string>") {
		return Err("${name}.app's Info.plist names no icon")
	}
	stamped!("${app_dir}/${name}.app/Contents/MacOS/${name}", 2)?
	# The program inside the bundle, which has no assets/ beside it.
	note!("RUN ${name}.app/Contents/MacOS/${name} with ${spec}")
	passes!({ program: "${app_dir}/${name}.app/Contents/MacOS/${name}", dir: app_dir, spec, update: Bool.False, bounds: Judged, metrics: Bool.False, failure_shot: NoFailureShot, args: [], env: [] }, "${name}.app's own program")?
	# Give only the app's inner Roc invocation the host argument. The
	# published tool receives a local path relative to the app directory.
	shim_dir = "${app_dir}/.macos/spec-launcher"
	shim = "${shim_dir}/roc"
	compiler = Cmd.new("sh").args(["-c", "command -v roc"]).capture!() ? |error| "could not find Roc for the dev check: ${Str.inspect(error)}"
	path = Env.var_str!("PATH") ? |error| "could not read PATH for the dev check: ${Str.inspect(error)}"
	Path.create_all!(Path.utf8(shim_dir)) ? |error| "could not create ${shim_dir}: ${Str.inspect(error)}"
	launcher =
		\\#!/bin/sh
		\\case "$*" in
		\\  'run macos dev --observe=lossless --spec .')
		\\    exec "$SPEC_TEST_ROC" run macos dev --observe=lossless --platform ../../bundle-stage/main.roc ;;
		\\  '--replace-dep '*)
		\\    case "$PWD" in */.macos) ;; *) exit 2 ;; esac
		\\    test "$ROC_ASSETS" = ../assets || exit 2
		\\    test "$ROC_HOST_OBSERVE" = lossless,to=observatory/ || exit 2
		\\    test "$#" = 4 && test "$2" = "$SPEC_TEST_PLATFORM" && test "$4" = ../src/main.roc || exit 2
		\\    case "$3" in /*) ;; *) exit 2 ;; esac
		\\    test "$3" -ef "$SPEC_TEST_REPLACEMENT" || exit 2
		\\    exec "$SPEC_TEST_ROC" "$@" --spec . ;;
		\\  *)
		\\    printf 'Unexpected dev test arguments: %s\n' "$*" >&2
		\\    exit 2 ;;
		\\esac
	Path.write_utf8!(Path.utf8(shim), launcher.concat("\n")) ? |error| "could not write ${shim}: ${Str.inspect(error)}"
	step!(Cmd.new("chmod").args(["+x", OsStr.from_str(shim)]), "chmod +x ${shim}") ? |_| "could not make the dev test launcher executable"
	note!("RUN roc run macos dev --observe=lossless (in ${name}/) with ${spec}")
	passes!(
		{
			program: shim,
			dir: app_dir,
			spec,
			update: Bool.False,
			bounds: Judged,
			metrics: Bool.False,
			failure_shot: NoFailureShot,
			args: ["run", "macos", "dev", "--observe=lossless"],
			env: [("ROC_CACHE_DIR", "${dir}/cache"), ("ROC_INSTALL_DIR", "${dir}/install"), ("PATH", "${shim_dir}:${path}"), ("SPEC_TEST_ROC", compiler.trim()), ("SPEC_TEST_PLATFORM", url), ("SPEC_TEST_REPLACEMENT", "${root}/build/bundle-stage/main.roc")],
		},
		"roc run macos dev --observe=lossless (in ${name}/)",
	)?
	captures = Path.list!(Path.utf8("${app_dir}/.macos/observatory")) ? |_| "dev did not create its observatory directory"
	match captures.keep_if(|capture| capture.display().ends_with(".db")) {
		[capture] => check_observed!(capture.display(), "wait\nstandard\ncomplete\n")?
		_ => return Err("dev did not leave exactly one capture")
	}
	dev_bundle_app!(dir, app_dir, name, spec)
}

## Let the app reject a development setting at startup before AppKit opens
## a window. Then drive the same published executable through the spec.
dev_bundle_app! : Str, Str, Str, Str => Try({}, Str)
dev_bundle_app! = |dir, app_dir, name, spec| {
	note!("RUN roc run macos dev --bundle (in ${name}/)")
	ran = isolated_roc(dir)
		.args(["run", "macos", "dev", "--bundle", "--name", "Development Assets", "--version", "2.3.4"])
		.cwd(Path.utf8(app_dir))
		.env("ROC_HOST_OBSERVE", "invalid-dev-bundle-test-setting")
		.timeout(Duration.seconds(120))
		.run!() ? |error| "dev --bundle could not run: ${Str.inspect(error)}"
	diagnostic = Str.from_utf8_lossy(ran.stderr_bytes)
	if ran.status != Exited(1) or !diagnostic.contains("roc-native-macos: Use ROC_HOST_OBSERVE") {
		return Err("dev --bundle did not launch with development settings: ${diagnostic}")
	}
	bundle = "${app_dir}/.macos/dev/Development Assets.app"
	if !(Path.is_sym_link!(Path.utf8(bundle)) ?? Bool.False) {
		return Err("dev --bundle did not publish a link to the complete development bundle")
	}
	plist = Path.read_utf8!(Path.utf8("${bundle}/Contents/Info.plist")) ? |_| "dev --bundle wrote no Info.plist"
	if !plist.contains("<key>RocDevelopmentVariables</key><true/>") or !plist.contains("<key>CFBundleIconFile</key><string>AppIcon</string>") or !plist.contains("<key>CFBundleShortVersionString</key><string>2.3.4</string>") {
		return Err("dev --bundle did not write its development marker, icon or version into Info.plist")
	}
	for file in Bundle.assets_expected {
		if !(Path.is_file!(Path.utf8("${bundle}/Contents/Resources/${file}")) ?? Bool.False) {
			return Err("dev --bundle did not write ${file} into Contents/Resources")
		}
	}
	program = "${bundle}/Contents/MacOS/${name}"
	machine = Cmd.new("uname").args(["-m"]).capture!() ? |_| "could not identify the Mac running dev --bundle"
	slices = Cmd.new("lipo").args(["-archs", OsStr.from_str(program)]).capture!() ? |_| "could not read the development executable's slices"
	if slices.trim() != machine.trim() {
		return Err("dev --bundle built ${slices.trim()}, expected only ${machine.trim()}")
	}
	stamped!(program, 1)?
	run = { program, dir: app_dir, spec, update: Bool.False, bounds: Judged, metrics: Bool.False, failure_shot: NoFailureShot, args: [], env: [] }
	passes!(run, "the development bundle's program")?
	reload_spec = "tests/specs/dev-reload.scm"
	reload =
		\\(test "dev-reload"
		\\  (steps
		\\    (choose "Vector")
		\\    (reload)
		\\    (expect-tree (image "The chosen image") (asset-image icon.png :pixels 1024x1024 :width _ :height _ :label "The chosen image"))))
	Path.write_utf8!(Path.utf8("${app_dir}/${reload_spec}"), reload) ? |_| "could not write the development bundle reload spec"
	passes!({ ..run, spec: reload_spec }, "an in-process reload in the development bundle")
}

## Each slice of an app names the SDK version that the tool writes, which
## decides how AppKit and the Swift runtime treat it.
stamped! : Str, U64 => Try({}, Str)
stamped! = |program, slices| {
	shown = Cmd.new("vtool").args(["-show-build", OsStr.from_str(program)]).capture!() ? |_| "vtool could not read ${program}"
	found = shown.split_on("\n").map(Str.trim).keep_if(|line| line.starts_with("sdk "))
	if (found == List.repeat("sdk ${Stamp.sdk}", slices)) Ok({}) else Err("${program} should name the macOS ${Stamp.sdk} SDK in ${slices.to_str()} slices, and vtool printed ${Str.inspect(found)}")
}

## A spec run that must pass, or the reason it did not.
passes! : SpecRun.Run, Str => Try({}, Str)
passes! = |run, what| judged!(run, SpecRun.run!(run), what)

judged! : SpecRun.Run, Try(SpecRun.Result, _), Str => Try({}, Str)
judged! = |run, result, what|
	match result {
		Ok({ outcome: Passed, .. }) | Ok({ outcome: Updated, .. }) | Ok({ outcome: Measured(_), .. }) => Ok({})
		Ok({ outcome: NotRun(why), .. }) => Stdout.line!("NOT RUN ${run.spec}: ${why}").map_err(|_| "could not print a result")
		Ok({ outcome: Failed(problems), .. }) => Err("${what} did not pass ${run.spec}:\n  ${Str.join_with(problems, "\n  ")}")
		Err(error) => Err("${what} could not run ${run.spec}: ${Str.inspect(error)}")
	}

## Every file under `base/sub`, relative to `base`.
walk! : Str, Str => Try(List(Str), _)
walk! = |base, sub| {
	var $found = []
	for entry in Path.list!(Path.utf8("${base}/${sub}"))? {
		name = Path.filename(entry)?.display()
		relative = "${sub}/${name}"
		if Path.is_dir!(entry)? {
			$found = $found.concat(walk!(base, relative)?)
		} else {
			$found = $found.append(relative)
		}
	}
	Ok($found)
}

## Remove a directory and everything in it, then create it empty.
fresh! : Str => Try({}, _)
fresh! = |dir| {
	if Path.exists!(Path.utf8(dir))? {
		Path.delete_all!(Path.utf8(dir))?
	}
	Path.create_all!(Path.utf8(dir))
}

## Run a program with the terminal inherited; it must exit 0.
step! : Cmd.Command, Str => Try({}, _)
step! = |command, shown| {
	note!("RUN ${shown}")
	output = command.inherit_stdio().run!()?
	match output.status {
		Exited(0) => Ok({})
		_ => {
			warn!("bundle: ${shown} failed: ${Str.inspect(output.status)}")
			Err(Exit(1))
		}
	}
}

note! : Str => {}
note! = |line| Stdout.line!(line) ?? {}

warn! : Str => {}
warn! = |line| Stderr.line!(line) ?? {}
