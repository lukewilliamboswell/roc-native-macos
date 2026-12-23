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
import tool.VariantFiles
import src/Bundle
import src/Meta
import src/Repo
import src/Spec
import src/SpecFile
import src/SpecRun
import src/Tar
import src/Release

## The `release` task: the steps of `.github/workflows/release.yml` after the
## bundle exists. Each works on a release directory that holds the bundle,
## as `blueprint run bundle -- --output-dir DIR` writes it.
##
##     blueprint run release -- tool VERSION DIR          # DIR/macos-<version>-<hash>.tar.zst
##     blueprint run release -- tool VERSION DIR --base-url URL   # naming URL in place of the release's
##     blueprint run release -- archive VERSION DIR       # stage the examples and archive the fixtures
##     blueprint run release -- record VERSION DIR        # record the suite and zip the examples
##     blueprint run release -- test DIR [--require-fixtures] # build and run the archived apps against DIR's bundle
##     blueprint run release -- test DIR --binaries BIN   # run the archived apps' cases on prebuilt apps in BIN
##     blueprint run release -- notes VERSION DIR OUT     # the release notes, as Markdown, to OUT
##     blueprint run release -- bump VERSION [LATEST URL] # roc bump --expect against the latest final release
##     blueprint run release -- cross-run DIR CROSS TARGET   # test DIR's cases on every CROSS/cross-<system>/ app for TARGET
##     blueprint run release -- versions                  # the Swift, Zig and Roc toolchains
##
## `tool` stages the standalone app in `cli/` with a generated Bundle.roc
## naming the version, the platform URL and the tested Roc compiler. It
## tests and bundles the app with the starter and counter scaffolds as
## `macos-<version>-<hash>.tar.zst`. An author installs this bundle with Roc.
##
## `archive` stages the examples and archives the fixtures: every app with its header
## naming the bundle's release URL (`GITHUB_REPOSITORY`, the version and the
## bundle's file name), with their specs and the files those use.
##
## `record` judges portable specs against the staged examples and writes the final ZIP.
##
## `test` unpacks the examples and any fixtures archive, serves DIR on
## localhost in place of the release URL, builds every app with an empty
## package cache and runs every spec against it. Release jobs require the
## fixtures archive with `--require-fixtures`. It also
## takes an author's first steps with the installed tool: initialize an
## app, build and test it, check its roc-star examples and package it, then
## initialize and test the counter with init --simple. With
## `--binaries BIN` it builds nothing and runs the cases against `BIN/<example>`,
## apps cross-compiled on another system from the same archive and bundle,
## and against `BIN/<example>.app` where `roc run macos build` made one there.
## `cross-run` does that for each cross-compiling system's apps, with the
## programs built for TARGET, this Mac's own (`BIN/<TARGET>/<example>`),
## and the universal `BIN/<example>.app` for the starter and each app with
## assets. Fixture binaries and app bundles are under `fixtures/` within
## their corresponding example directories.
##
## `bump` checks that VERSION goes far enough past LATEST, the latest final
## release, whose platform bundle is at URL: `roc bump --old URL --expect
## VERSION platform/main.roc` when they share a breaking boundary. A first
## release, or one past the boundary, needs no comparison. For the dry-run
## version it reports the bump the change needs and fails nothing.
##
## `notes` renders `docs/releases/VERSION.adoc` (for the dry-run version, the
## highest version there) with the real URLs, then adds the compilers, the
## Swift and Zig toolchains and the SHA-256 of every published file in DIR.
## Published templates stay with their release. Render notes through 0.0.3
## at the corresponding tag, which supplies the original launcher URLs.
##
## The package compiler is the `roc` on PATH.
main! : List(OsStr) => Try({}, _)
main! = |raw_args| {
	args = raw_args.map(OsStr.display).drop_if(|arg| arg == "--")
	root = Env.cwd!()?.display()
	result = match args {
		["tool", version, dir] => tool!(root, version, absolute(root, dir), Err(ReleaseUrl))
		["tool", version, dir, "--base-url", url] => tool!(root, version, absolute(root, dir), Ok(url.drop_suffix("/")))
		["archive", version, dir] => archive!(root, version, absolute(root, dir))
		["record", version, dir] => record!(root, version, absolute(root, dir))
		["test", dir] => test!(root, absolute(root, dir), Err(NoBinaries), Bool.False, Bool.False)
		["test", dir, "--require-fixtures"] => test!(root, absolute(root, dir), Err(NoBinaries), Bool.True, Bool.False)
		["test", dir, "--nightly-report"] => test!(root, absolute(root, dir), Err(NoBinaries), Bool.False, Bool.True)
		["test", dir, "--binaries", bin] => test!(root, absolute(root, dir), Ok({ programs: absolute(root, bin), apps: absolute(root, bin), require_bundles: Bool.False }), Bool.False, Bool.False)
		["notes", version, dir, out] => notes!(version, absolute(root, dir), absolute(root, out))
		["bump", version] => bump!(version, "", "")
		["bump", version, latest, url] => bump!(version, latest, url)
		["cross-run", dir, cross, target] if cross_targets.contains(target) => cross_run!(root, absolute(root, dir), absolute(root, cross), target)
		["versions"] => versions!()
		_ => Err("usage: release tool VERSION DIR [--base-url URL] | archive VERSION DIR | record VERSION DIR | test DIR [--require-fixtures | --nightly-report | --binaries BIN] | notes VERSION DIR OUT | bump VERSION [LATEST URL] | cross-run DIR CROSS (arm64mac | x64mac) | versions")
	}
	match result {
		Ok({}) => Ok({})
		Err(problem) => {
			warn!("release: ${problem}")
			Err(Exit(1))
		}
	}
}

absolute : Str, Str -> Str
absolute = |root, path| if (path.starts_with("/")) path else "${root}/${path}"

## The one bundle in a release directory: its file name.
bundle_in! : Str => Try(Str, Str)
bundle_in! = |dir|
	Release.platform_bundle(names_in!(dir)?).map_err(|NotOne(count)| "${dir} holds ${count.to_str()} platform bundles (<hash>.tar.zst), not one")

## The tool bundle's file name in a release directory.
tool_in! : Str => Try(Str, Str)
tool_in! = |dir|
	Release.find_tool_bundle(names_in!(dir)?).map_err(|NotOne(count)| "${dir} holds ${count.to_str()} tool bundles (macos-*.tar.zst), not one: run `release -- tool` first")

## The file names in a directory, sorted.
names_in! : Str => Try(List(Str), Str)
names_in! = |dir| {
	entries = Path.list!(Path.utf8(dir)) ? |error| "could not list ${dir}: ${Str.inspect(error)}"
	Ok(entries.keep_oks(|path| Path.filename(path).map_ok(Path.display)).sort_with(Bundle.compare))
}

repository! : () => Str
repository! = || {
	found = Env.var_str!(OsStr.from_str("GITHUB_REPOSITORY")) ?? ""
	if (found.is_empty()) Release.repository else found
}

## Build the installable app bundle naming the platform bundle in `dir`.
tool! : Str, Str, Str, Try(Str, [ReleaseUrl]) => Try({}, Str)
tool! = |root, version, dir, base| {
	if !Release.version_ok(version) {
		return Err("${version} is not a release version (MAJOR.MINOR.PATCH, optionally -SUFFIX, no v)")
	}
	base_url = match base {
		Ok(url) => url
		Err(ReleaseUrl) => Release.download_root(repository!(), version)
	}
	bundle = bundle_in!(dir)?
	stage = "${root}/build/tool-stage"
	fresh!(stage) ? |error| "could not empty ${stage}: ${Str.inspect(error)}"
	# Every tool module but the checkout's Bundle.roc, which imports the
	# working tree; the release's is generated below.
	listed = capture!("git", ["ls-files", "--cached", "--others", "--exclude-standard", "--", "cli/*.roc"])?
	modules = listed.split_on("\n").keep_if(|line| !line.is_empty()).map(|path| path.drop_prefix("cli/")).drop_if(|name| name == "Bundle.roc" or name == "test.roc" or name == "development.roc")
	for name in modules {
		write!("${stage}/${name}", read!("cli/${name}")?)?
	}
	# Stage the templates byte for byte, including the starter icon.
	scaffold_files = tracked!(Release.template_dirs)?
	for file in Release.scaffold(scaffold_files) {
		copy!(file.source, "${stage}/${Release.staged(file)}")?
	}
	for notice in ["LICENSE", "THIRD_PARTY_LICENSES.md"] {
		write!("${stage}/${notice}", read!(notice)?)?
	}
	roc_version = capture!("roc", ["version"])?.trim().drop_prefix("Roc compiler version ")
	write!("${stage}/Bundle.roc", Release.release_bundle({ version, platform_url: "${base_url}/${bundle}", roc_version }, scaffold_files))?
	packed = "${root}/build/tool-bundle"
	fresh!(packed) ? |error| "could not empty ${packed}: ${Str.inspect(error)}"
	files = Release.tool_files(modules, scaffold_files)
	# The install limit counts the expanded tar stream, including the headers,
	# file padding and end marker. Reserve a long-name header when needed.
	var $expanded = 1024.U64
	for file in files {
		size = Path.size_in_bytes!(Path.utf8("${stage}/${file}")) ? |error| "could not size ${file}: ${Str.inspect(error)}"
		name_bytes = file.count_utf8_bytes() + 1
		long_header = if (name_bytes > 101) 512 + name_bytes + Tar.padding(name_bytes) else 0
		$expanded = $expanded + long_header + 512 + size + Tar.padding(size)
	}
	if $expanded >= 10 * 1024 * 1024 {
		return Err("the tool bundle would expand to ${$expanded.to_str()} bytes, so it exceeds the limit of less than 10 MiB for roc install")
	}
	note!("release: the tool bundle expands to at most ${$expanded.to_str()} bytes (limit 10 MiB)")
	step!(Cmd.new("roc").args(["test", "main.roc"]).cwd(Path.utf8(stage)), "roc test (the tool, with the release's Bundle.roc)")?
	step!(Cmd.new("roc").args(["bundle"].concat(files).concat(["--output-dir", packed]).map(OsStr.from_str)).cwd(Path.utf8(stage)), "roc bundle (the tool, ${files.len().to_str()} files)")?
	hashed = Release.platform_bundle(names_in!(packed)?) ? |NotOne(count)| "roc bundle wrote ${count.to_str()} hash-named .tar.zst files to ${packed}, not one"
	for old in names_in!(dir)?.keep_if(Release.is_tool_bundle) {
		Path.delete!(Path.utf8("${dir}/${old}")) ? |error| "could not replace ${dir}/${old}: ${Str.inspect(error)}"
	}
	tool = Release.tool_bundle(version, hashed)
	Path.copy!(Path.utf8("${packed}/${hashed}"), Path.utf8("${dir}/${tool}")) ? |error| "could not copy the tool's bundle to ${dir}: ${Str.inspect(error)}"
	note!("release: ${dir}/${tool}, the installed app tool naming ${base_url}/${bundle}")
	note!("Install with: roc install macos ${base_url}/${tool}")
	Ok({})
}

## Separate archives for the public examples and internal fixture apps.
archive! : Str, Str, Str => Try({}, Str)
archive! = |root, version, dir| {
	if !Release.version_ok(version) {
		return Err("${version} is not a release version (MAJOR.MINOR.PATCH, optionally -SUFFIX, no v)")
	}
	bundle = bundle_in!(dir)?
	url = "${Release.download_root(repository!(), version)}/${bundle}"
	stage = "${root}/build/app-archives"
	fresh!(stage) ? |error| "could not empty ${stage}: ${Str.inspect(error)}"
	example_files = tracked!(["examples"])?
	fixture_files = tracked!(["tests/apps"])?
	examples = Release.examples(example_files)
	fixtures = Release.fixtures(fixture_files)
	if fixtures.is_empty() {
		return Err("tests/apps holds no fixture apps to archive")
	}
	examples_name = Release.examples_name(version)
	var $rows = []
	tracked_examples = example_files.fold(Set.empty(), |files, path| files.insert(path))
	for project in examples {
		app_dir = "examples/${project.name}"
		intro = Repo.readme_intro(read!("${app_dir}/README.md")?)
		if intro.is_empty() {
			return Err("${app_dir}/README.md needs an introductory paragraph about the app")
		}
		$rows = $rows.append(Release.example_row(project.name, intro))
		if !tracked_examples.contains("${app_dir}/${Meta.file}") {
			write!("${stage}/${examples_name}/${app_dir}/${Meta.file}", Release.example_metadata(project.name, version))?
		}
	}

	example_entries = examples.map(|project| "examples/${project.name}/${project.entry}")
	stage_apps!("${stage}/${examples_name}", url, "../../../platform/main.roc", example_files, example_entries)?
	# This is the release selection plain `roc build` will see in the archive.
	for project in examples {
		_ = VariantFiles.select_in!("${stage}/${examples_name}/examples/${project.name}", BuildCmd, DefaultVariant) ? |error| "could not select release config for ${project.name}: ${Str.inspect(error)}"
	}
	fixtures_name = Release.fixtures_name(version)
	stage_apps!("${stage}/${fixtures_name}", url, "../../../../platform/main.roc", fixture_files, fixtures.map(|project| "tests/apps/${project.name}/${project.entry}"))?
	zip_apps!(stage, dir, fixtures_name, Bool.False)?
	write!("${stage}/${examples_name}/README.md", readme(version, url, $rows))
}

stage_apps! : Str, Str, Str, List(Str), List(Str) => Try({}, Str)
stage_apps! = |top, url, checkout_platform, files, entries| {
	for path in entries {
		source = read!(path)?
		released = Release.archive_main(source, checkout_platform, url) ? |_| "${path} does not name ${checkout_platform} as its platform"
		write!("${top}/${path}", released)?
	}
	# Copy modules, logic packages, assets, and tests byte for byte. Demos
	# are recordings and stay in the checkout.
	for path in files.drop_if(|path| entries.contains(path)) {
		if !(path.ends_with(".scm") and SpecRun.is_demo!(path)) {
			copy!(path, "${top}/${path}")?
		}
	}
	Ok({})
}

zip_apps! : Str, Str, Str, Bool => Try({}, Str)
zip_apps! = |stage, dir, name, suite_archive| {
	zip = "${dir}/${name}.zip"
	pending = "${dir}/.${name}.pending.zip"
	if Path.exists!(Path.utf8(pending)) ?? Bool.False {
		Path.delete!(Path.utf8(pending)) ? |error| "could not replace ${pending}: ${Str.inspect(error)}"
	}
	step!(Cmd.new("zip").args(["-q", "-r", "-D", "-X", OsStr.from_str(pending), OsStr.from_str(name)]).cwd(Path.utf8(stage)), "zip ${name}.zip")?
	if suite_archive {
		step!(Cmd.new("python3").args(["-I", "scripts/check_examples_zip.py", OsStr.from_str(pending), OsStr.from_str(name)]), "check ${name}.zip against the shared nightly archive rules")?
	}
	Path.rename!(Path.utf8(pending), Path.utf8(zip)) ? |error| "could not publish ${zip}: ${Str.inspect(error)}"
	note!("release: ${zip}")
	Ok({})
}

record! : Str, Str, Str => Try({}, Str)
record! = |root, version, dir| {
	if !Release.version_ok(version) {
		return Err("${version} is not a release version (MAJOR.MINOR.PATCH, optionally -SUFFIX, no v)")
	}
	name = Release.examples_name(version)
	stage = "${root}/build/app-archives"
	top = "${stage}/${name}"
	if !(Path.exists!(Path.utf8("${top}/README.md")) ?? Bool.False) {
		return Err("run release -- archive ${version} ${dir} before recording")
	}
	bundle = bundle_in!(dir)?
	_ = tool_in!(dir)?
	base = Release.download_root(repository!(), version)
	dependencies = names_in!(dir)?.keep_if(|file| file.ends_with(".tar.zst")).map(|file| "${base}/${file}")
	work = "${root}/build/release-record"
	fresh!(work) ? |error| "could not empty ${work}: ${Str.inspect(error)}"
	server = start_server!(dir)?
	result = match served!(server) {
		Ok(port) => record_apps!(top, work, version, dependencies, "${base}/${bundle}", "http://localhost:${port.to_str()}/${bundle}")
		Err(problem) => Err(problem)
	}
	server.kill!() ?? {}
	server.close!() ?? {}
	write!("${top}/spec.json", result?)?
	zip_apps!(stage, dir, name, Bool.True)
}

record_apps! : Str, Str, Str, List(Str), Str, Str => Try(Str, Str)
record_apps! = |top, work, version, dependencies, url, served| {
	cache = "${work}/cache"
	Path.create_all!(Path.utf8(cache)) ? |error| "could not create ${cache}: ${Str.inspect(error)}"
	var $apps = []
	for app_name in names_in!("${top}/examples")? {
		path = "examples/${app_name}/src/main.roc"
		source = read!("${top}/${path}")?
		if !source.contains("platform \"${url}\"") {
			return Err("${path} does not name ${url}; run release -- archive again")
		}
		app_dir = "${top}/examples/${app_name}"
		spec_dir = "${app_dir}/tests/specs"
		var $specs = []
		for name in SpecFile.names(names_in!(spec_dir) ?? []) {
			spec = "tests/specs/${name}"
			parsed = Spec.parse(read!("${app_dir}/${spec}")?) ? |problem| SpecFile.located("${path} [${name}]", problem)
			match Release.portable_case(path, spec, parsed) {
				Ok(portable) => {
					$specs = $specs.append({ name: name.drop_suffix(".scm"), portable })
				}
				Err(_) => {}
			}
		}
		if $specs.is_empty() {
			return Err(Release.describe_suite_error(EmptyCases(path)))
		}
		exe = "${work}/app"
		command = Cmd.new("roc-stable").args(["build", OsStr.from_str(path), "--no-cache", "--opt=dev", OsStr.from_str("--output=${exe}"), "--replace-dep", OsStr.from_str(url), OsStr.from_str(served)])
			.cwd(Path.utf8(top)).env("XDG_CACHE_HOME", OsStr.from_str(cache)).env("ROC_CACHE_DIR", OsStr.from_str(cache)).env("NO_COLOR", "1").timeout(Duration.seconds(300))
		step!(command, "roc-stable build ${path} --opt=dev")?
		var $cases = []
		for { name, portable } in $specs {
			$cases = $cases.append(record_case!(path, "${app_dir}/src", exe, name, portable)?)
		}
		$apps = $apps.append({ path, cases: $cases })
	}
	Release.suite({ release: version, dependencies, apps: $apps }).map_err(Release.describe_suite_error)
}

record_case! : Str, Str, Str, Str, Spec.Parsed => Try(Release.SuiteCase, Str)
record_case! = |path, cwd, exe, name, portable| {
	label = "${path} [${name}]"
	args = ["--spec", ".."]
	stdin = Spec.lower(portable)
	output = Cmd.new(OsStr.from_str(exe)).args(args.map(OsStr.from_str)).cwd(Path.utf8(cwd)).env("NO_COLOR", "1").stdin(Bytes(stdin.to_utf8())).timeout(Duration.seconds(300)).run!() ? |error| "${label} did not finish: ${Str.inspect(error)}"
	stdout = Str.from_utf8(output.stdout_bytes) ? |_| "${label} wrote non-UTF-8 stdout"
	stderr = Str.from_utf8(output.stderr_bytes) ? |_| "${label} wrote non-UTF-8 stderr"
	if output.status != Exited(0) {
		detail = stderr.trim().split_on("\n").first() ?? ""
		return Err("${label} failed (${Str.inspect(output.status)}) ${detail}".trim())
	}
	run = Spec.read_run(stdout)
	if run.skipped.is_ok() {
		return Err("${label} unexpectedly skipped")
	}
	judged = Spec.judge(portable, run, Reported(Dev))
	if !judged.problems.is_empty() {
		first = judged.problems.first() ? |_| "${label} failed judgment"
		return Err(SpecFile.located(label, first))
	}
	note!("release: recorded ${label}")
	Ok({ name, args, stdin, stdout, stderr, exit_code: 0 })
}

readme : Str, Str, List(Str) -> Str
readme = |version, url, rows|
	Str.join_with(
		[
			"# roc-native-macos ${version} examples",
			"",
			"These ${rows.len().to_str()} examples name the platform by its release URL:",
			"",
			"    ${url}",
			"",
			"Build one with a Roc compiler on any system; the app runs on Apple silicon",
			"and Intel Macs with macOS 15 or later. Install the tool using the command in",
			"the [release notes](${Str.join_with(url.split_on("/").drop_last(1), "/").replace_each("/download/", "/tag/")}),",
			"then build and start an example from its own directory:",
			"",
			"    cd examples/todos",
			"    roc run macos run",
			"",
			"`roc run macos build` builds a universal `.app` for both",
			"kinds of Mac, on any system. Without the tool, name the Mac to build for:",
			"",
			"    roc build src/main.roc --target=arm64mac   # Apple silicon",
			"    roc build src/main.roc --target=x64mac     # Intel",
			"",
			"Each example's `tests/specs/<name>.scm` holds a spec of what it does: steps that",
			"drive its controls and what it should then show. Run them from the",
			"example's directory:",
			"",
			"    roc run macos test",
			"",
			"A dump's window size is written `--- <size>`, and the example's directory",
			"`<app>`, where the dump shows the path.",
			"",
			"`spec.json` holds the portable cases replayed by the [nightly compatibility run](https://lukewilliamboswell.github.io/roc-native-macos/checking.html#specs).",
			"",
			"## Choose an example",
			"",
			"| Example | Purpose | Manual |",
			"| --- | --- | --- |",
		].concat(rows).append(""),
		"\n",
	)

App : { dir : Str, output : Str, name : Str }

Prebuilt : { programs : Str, apps : Str, require_bundles : Bool }

## Build every archived app against the served bundle and run its
## specs, or run them against prebuilt apps.
test! : Str, Str, Try(Prebuilt, [NoBinaries]), Bool, Bool => Try({}, Str)
test! = |root, dir, binaries, require_fixtures, nightly_report| {
	bundle = bundle_in!(dir)?
	names = names_in!(dir)?
	zips = names.keep_if(|name| name.starts_with("roc-native-macos-examples-") and name.ends_with(".zip"))
	zip = match zips {
		[one] => one
		_ => return Err("${dir} holds ${zips.len().to_str()} examples archives, not one")
	}
	version = zip.drop_prefix("roc-native-macos-examples-").drop_suffix(".zip")
	fixture_zip = "${Release.fixtures_name(version)}.zip"
	fixture_zips = names.keep_if(Release.is_fixtures_zip)
	has_fixtures = match fixture_zips {
		[one] if one == fixture_zip => Bool.True
		[] if !require_fixtures => Bool.False
		_ => return Err("${dir} must hold exactly one fixtures archive named ${fixture_zip}")
	}
	work = "${root}/build/release-test"
	fresh!(work) ? |error| "could not empty ${work}: ${Str.inspect(error)}"
	examples = unpack!(work, dir, zip, "examples", "")?
	fixtures = if (has_fixtures) unpack!(work, dir, fixture_zip, "tests/apps", "fixtures/")? else []
	archived = examples.concat(fixtures)
	{ programs, apps, require_bundles } = match binaries {
		Ok(given) => given
		Err(NoBinaries) => {
			tool = tool_in!(dir)?
			installable = tool.starts_with(Release.tool_prefix(version))
			if !installable and !nightly_report {
				return Err("${tool} is missing the installable tool's version prefix")
			}
			build_all!(work, dir, { bundle, tool, installable }, archived)?
			{ programs: "${work}/apps", apps: "${work}/apps", require_bundles: Bool.False }
		}
	}
	var $failed = []
	var $passed = 0.U64
	for project in archived {
		# The app's bare program, and the one inside its bundle when
		# `roc run macos build` made one there (the cross-compiling jobs do).
		in_app = "${apps}/${project.output}.app/Contents/MacOS/${project.name}"
		has_bundle = Path.exists!(Path.utf8(in_app)) ?? Bool.False
		asset_dir = "${project.dir}/assets"
		if require_bundles and !has_bundle {
			has_assets = Path.is_dir!(Path.utf8(asset_dir)) ? |error| "could not inspect ${asset_dir}: ${Str.inspect(error)}"
			if Release.cross_bundle_required(project.output, has_assets) {
				return Err("the expected universal bundle ${project.output}.app is missing its executable at ${in_app}")
			}
		}
		# A bare program finds its assets in the spec directory. A bundled
		# program uses its own copy in Contents/Resources.
		bundled = if (has_bundle) [{ exe: in_app, label: "${project.output}.app" }] else []
		cases = SpecRun.tests!(project.dir, SpecFile.names(names_in!("${project.dir}/tests/specs") ?? []).map(|file| "tests/specs/${file}"))
		if cases.is_empty() {
			$failed = $failed.append("${project.output} has no spec")
		}
		for { exe, label } in [{ exe: "${programs}/${project.output}", label: project.output }].concat(bundled) {
			for name in cases {
				match run_case!(project.dir, exe, name) {
					Ok({}) => {
						note!("release: PASS ${label}/${name}")
						$passed = $passed + 1
					}
					Err(problem) => {
						warn!("release: FAIL ${label}/${name}: ${problem}")
						$failed = $failed.append("${label}/${name}")
					}
				}
			}
		}
	}
	if $failed.is_empty() {
		note!("release: ${$passed.to_str()} specs passed against ${bundle}")
		Ok({})
	} else {
		Err("${$failed.len().to_str()} failed: ${Str.join_with($failed, ", ")}")
	}
}

unpack! : Str, Str, Str, Str, Str => Try(List(App), Str)
unpack! = |work, dir, zip, source, prefix| {
	step!(Cmd.new("unzip").args(["-q", OsStr.from_str("${dir}/${zip}"), "-d", OsStr.from_str(work)]), "unzip ${zip}")?
	top = "${work}/${zip.drop_suffix(".zip")}/${source}"
	names = names_in!(top)?
	if names.is_empty() {
		return Err("${zip} holds no apps under ${source}")
	}
	Ok(names.map(|name| { dir: "${top}/${name}", output: "${prefix}${name}", name }))
}

## Serve the release directory on localhost and build every archived app
## against it, with an empty package cache; then take an
## author's first steps with the installed tool.
build_all! : Str, Str, { bundle : Str, tool : Str, installable : Bool }, List(App) => Try({}, Str)
build_all! = |work, dir, { bundle, tool, installable }, apps| {
	server = start_server!(dir)?
	result = match served!(server) {
		Ok(port) => {
			served = "http://localhost:${port.to_str()}"
			match build_each!(work, "${served}/${bundle}", bundle, apps) {
				Ok({}) if installable => beginner!(work, served, { bundle, tool })
				Ok({}) => {
					note!("release: this historical release's tool predates roc install; the archived apps were built against its published platform")
					Ok({})
				}
				Err(problem) => Err(problem)
			}
		}
		Err(problem) => Err(problem)
	}
	server.kill!() ?? {}
	server.close!() ?? {}
	result
}

build_each! : Str, Str, Str, List(App) => Try({}, Str)
build_each! = |work, url, bundle, apps| {
	cache = "${work}/cache"
	Path.create_all!(Path.utf8(cache)) ? |error| "could not create ${cache}: ${Str.inspect(error)}"
	for project in apps {
		entry = "src/main.roc"
		source = read!("${project.dir}/${entry}")?
		declared = Release.declared_bundle(source, bundle) ? |_| "${project.dir}/${entry} does not name the release URL of ${bundle}"
		out = "${work}/apps/${project.output}"
		out_dir = Str.join_with(out.split_on("/").drop_last(1), "/")
		Path.create_all!(Path.utf8(out_dir)) ? |error| "could not create ${out_dir}: ${Str.inspect(error)}"
		args = ["build", entry, "--output=${out}", "--replace-dep", declared, url].concat(Repo.speed_flags)
		selection = VariantFiles.select_in!(project.dir, BuildCmd, DefaultVariant) ? |error| "could not select release config for ${project.output}: ${Str.inspect(error)}"
		compiled = step!(Cmd.new("roc").args(args.map(OsStr.from_str)).cwd(Path.utf8(project.dir)).env("XDG_CACHE_HOME", OsStr.from_str(cache)).env("ROC_CACHE_DIR", OsStr.from_str(cache)), "roc build ${project.output}/${entry} against ${url}")
		VariantFiles.verify!(selection) ? |_| "The config selection for ${project.output} changed during compilation."
		compiled?
	}
	Ok({})
}

## Install the served tool into an isolated store and drive an author's
## first app with an initially empty package cache.
beginner! : Str, Str, { bundle : Str, tool : Str } => Try({}, Str)
beginner! = |work, served, { bundle, tool }| {
	home = "${work}/beginner"
	cache = "${work}/beginner-cache"
	install = "${work}/beginner-install"
	Path.create_all!(Path.utf8(home)) ? |error| "could not create ${home}: ${Str.inspect(error)}"
	command = Cmd.new("roc").env("ROC_CACHE_DIR", OsStr.from_str(cache)).env("ROC_INSTALL_DIR", OsStr.from_str(install))
	tool_url = "${served}/${tool}"
	step!(command.args(["install", "macos", OsStr.from_str(tool_url)]).cwd(Path.utf8(home)), "roc install macos ${tool_url}")?
	tool_step! = |args, cwd| step!(command.args(["run", "macos"].concat(args).map(OsStr.from_str)).cwd(Path.utf8(cwd)), "roc run macos ${Str.join_with(args, " ")} (in ${cwd.drop_prefix("${work}/")})")
	tool_step!(["init", "my-app"], home)?
	app_dir = "${home}/my-app"
	use_served_platform! = |project| {
		entry = "${project}/src/main.roc"
		source = read!(entry)?
		write!(entry, Release.served_main(source, bundle, "${served}/${bundle}") ? |_| "init wrote a ${entry} that does not name the release URL of ${bundle}")
	}
	use_served_platform!(app_dir)?
	tool_step!(["build"], app_dir)?
	tool_step!(["test"], app_dir)?
	tool_step!(["star", "--check"], app_dir)?
	tool_step!(["ci", "package", "--version", "1.0.0"], app_dir)?
	if !(Path.exists!(Path.utf8("${app_dir}/my-app.app/Contents/Info.plist")) ?? Bool.False) {
		return Err("roc run macos build wrote no my-app.app/Contents/Info.plist")
	}
	if !(Path.exists!(Path.utf8("${app_dir}/dist/my-app-1.0.0.zip")) ?? Bool.False) {
		return Err("roc run macos ci package wrote no dist/my-app-1.0.0.zip")
	}
	tool_step!(["init", "my-counter", "--simple"], home)?
	counter_dir = "${home}/my-counter"
	use_served_platform!(counter_dir)?
	tool_step!(["test", "increment"], counter_dir)?
	note!("release: the installed tool created, built, tested and packaged the starter and created and tested the counter against ${bundle}")
	Ok({})
}

start_server! : Str => Try(Cmd.Child, Str)
start_server! = |dir|
	Cmd.new("python3")
		.args(["-I", "-u", "-c", OsStr.from_str(Bundle.serve_script), OsStr.from_str(dir)])
		.stdin(Null)
		.stdout(Pipe)
		.stderr(MergeWithStdout)
		.spawn!().map_err(|error| "could not start the local server: ${Str.inspect(error)}")

## The port Python's server reports, from its first line of output.
served! : Cmd.Child => Try(U16, Str)
served! = |server|
	match server.read!(Duration.seconds(10)) {
		Ok(Stdout(bytes)) => Bundle.served_port(Str.from_utf8_lossy(bytes)).map_err(|_| "the local server printed no port: ${Str.from_utf8_lossy(bytes)}")
		Ok(Stderr(bytes)) => Err("the local server failed: ${Str.from_utf8_lossy(bytes)}")
		Err(error) => Err("the local server did not start: ${Str.inspect(error)}")
	}

## One spec, `tests/specs/<name>` of the example in `app_dir`, run from that
## directory as `roc run macos test` and `blueprint run examples` run it.
run_case! : Str, Str, Str => Try({}, Str)
run_case! = |app_dir, exe, name| {
	if !(Path.exists!(Path.utf8(exe)) ?? Bool.False) {
		return Err("${exe} does not exist")
	}
	spec = name
	match SpecRun.run!({ program: exe, dir: app_dir, spec, update: Bool.False, bounds: Judged, metrics: Bool.False, failure_shot: NoFailureShot, args: [], env: [] }) {
		Ok({ outcome: Passed, .. }) | Ok({ outcome: Updated, .. }) | Ok({ outcome: Measured(_), .. }) => Ok({})
		Ok({ outcome: NotRun(why), .. }) => Stdout.line!("NOT RUN ${spec}: ${why}").map_err(|_| "could not print a result")
		Ok({ outcome: Failed(problems), .. }) => Err(Str.join_with(problems, "\n  "))
		Err(error) => Err("${exe} could not run ${spec}: ${Str.inspect(error)}")
	}
}

## The release notes: the authored notes with the real URLs, the compilers
## and toolchain that built and tested the release, and every file's SHA-256.
notes! : Str, Str, Str => Try({}, Str)
notes! = |version, dir, out| {
	if !Release.version_ok(version) {
		return Err("${version} is not a release version")
	}
	dry_run = version == Release.dry_run
	notes_version = if dry_run {
		Release.highest(names_in!("docs/releases")?) ? |_| "docs/releases/ holds no <version>.adoc notes"
	} else {
		version
	}
	source_path = "docs/releases/${notes_version}.adoc"
	if !(Path.exists!(Path.utf8(source_path)) ?? Bool.False) {
		return Err("write ${source_path} first: every release publishes its notes")
	}
	bundle = bundle_in!(dir)?
	root_url = Release.download_root(repository!(), version)
	tool = tool_in!(dir)?
	rendered = match Release.render_notes({ source: read!(source_path)?, version: notes_version, platform_url: "${root_url}/${bundle}", examples_url: "${root_url}/${Release.examples_name(version)}.zip", tool_url: "${root_url}/${tool}" }) {
		Ok(text) => text
		Err(WrongTitle(title)) => return Err("${source_path} must open with ${title}")
		Err(NoPlatformUrl) => return Err("${source_path} never writes {platform-url}, the URL an app's header names")
		Err(Unresolved(name)) => return Err("${source_path} writes {${name}}, which the release does not fill in")
		Err(UnclosedBlock) => return Err("${source_path} has a ---- block that is never closed")
	}
	var $sums = []
	for name in names_in!(dir)?.drop_if(Release.is_fixtures_zip) {
		digest = capture!("shasum", ["-a", "256", "${dir}/${name}"])?.split_on(" ").first() ?? ""
		$sums = $sums.append("${digest}  ${name}")
	}
	roc = capture!("roc", ["version"])?.trim()
	stable = capture!("roc-stable", ["version"])?.trim()
	zig = capture!("zig", ["version"])?.trim()
	swift = capture!("swiftc", ["--version"])?.split_on("\n").first() ?? ""
	xcode = Str.join_with(capture!("xcodebuild", ["-version"])?.trim().split_on("\n"), ", ")
	sums = Str.join_with($sums, "\n")
	prefix = if (dry_run) "Dry run (${version}): the notes for ${notes_version}, as a release of it would publish them.\n\n" else ""
	body =
		Str.join_with(
			[
				"${prefix}${rendered.trim()}",
				"",
				"## Compilers and toolchain",
				"",
				"- Platform, examples and bundle: `${roc}`",
				"- Repository scripts: `${stable}`",
				"- Swift host: `${swift.trim()}` (${xcode})",
				"- Worker runtime: Zig `${zig}`",
				"",
				"## Files",
				"",
				"The platform bundle, the examples archive and the tool bundle each",
				"have SBOM documents beside them, bound to their SHA-256: SPDX 3",
				"(`.spdx.json`), SPDX 2.3 (`.spdx-2.3.json`), CycloneDX (`.cdx.json`) and",
				"the evidence manifest (`.sbom-manifest.json`). Every file has a",
				"build-provenance attestation, also published as `<file>.intoto.jsonl`:",
				"`gh attestation verify <file> --repo ${repository!()}`.",
				"",
				"```text",
				sums,
				"```",
			],
			"\n",
		)
	write!(out, body)?
	note!("release: notes for ${notes_version} written to ${out}")
	Ok({})
}

## `roc bump` against the latest final release, as `Release.bump_plan` decides.
bump! : Str, Str, Str => Try({}, Str)
bump! = |version, latest, url| {
	if !Release.version_ok(version) {
		return Err("${version} is not a release version")
	}
	if !latest.is_empty() and !Release.version_ok(latest) {
		return Err("${latest} is not a release version")
	}
	compare = Cmd.new("roc").args(["bump", "--old", url, "platform/main.roc"].map(OsStr.from_str))
	if version == Release.dry_run {
		if latest.is_empty() {
			note!("release: no final release yet, so there is no API to compare with")
			return Ok({})
		}
		# A dry run chooses no version: report what the change needs.
		match step!(compare, "roc bump --old ${url} platform/main.roc") {
			Ok({}) => {}
			Err(problem) => warn!("release: the dry run could not compare the API with ${latest}: ${problem}")
		}
		return Ok({})
	}
	match Release.bump_plan(version, latest) {
		Ok(FirstRelease) => {
			note!("release: ${version} is the first release; there is no API to compare with")
			Ok({})
		}
		Ok(NewBoundary) => {
			note!("release: ${version} starts a new breaking boundary after ${latest}, which permits every API change")
			Ok({})
		}
		Ok(Compare) => step!(compare.args(["--expect", Release.number_part(version)].map(OsStr.from_str)), "roc bump --old ${url} --expect ${Release.number_part(version)} platform/main.roc")
		Err(NotAfter) => Err("${version} does not come after ${latest}, the latest release")
	}
}

## The systems the release cross-compiles the apps on.
cross_systems : List(Str)
cross_systems = ["x86_64-linux", "aarch64-linux", "x86_64-windows"]

## The Macs the cross-compiled programs are for: each system builds every
## app for both, and its `.app`s universal.
cross_targets : List(Str)
cross_targets = ["arm64mac", "x64mac"]

## Every spec against each system's cross-compiled apps for `target`, this
## Mac's own, which the artifact download leaves without their executable
## bits.
cross_run! : Str, Str, Str, Str => Try({}, Str)
cross_run! = |root, dir, cross, target| {
	for system in cross_systems {
		bin = "${cross}/cross-${system}"
		programs = "${bin}/${target}"
		note!("== apps cross-compiled on ${system}, for ${target}")
		for subdir in ["", "/fixtures"] {
			for name in names_in!("${programs}${subdir}")?.drop_if(|name| subdir.is_empty() and name == "fixtures") {
				path = "${programs}${subdir}/${name}"
				step!(Cmd.new("chmod").args(["+x", OsStr.from_str(path)]), "chmod +x ${path}")?
			}
			for name in names_in!("${bin}${subdir}")?.keep_if(|name| name.ends_with(".app")) {
				path = "${bin}${subdir}/${name}/Contents/MacOS/${name.drop_suffix(".app")}"
				step!(Cmd.new("chmod").args(["+x", OsStr.from_str(path)]), "chmod +x ${path}")?
			}
		}
		test!(root, dir, Ok({ programs, apps: bin, require_bundles: Bool.True }), Bool.True, Bool.False)?
	}
	Ok({})
}

## What builds and tests a release, as its log and notes record it.
versions! : () => Try({}, Str)
versions! = || {
	for (program, args) in [("roc", ["version"]), ("roc-stable", ["version"]), ("swiftc", ["--version"]), ("xcodebuild", ["-version"]), ("zig", ["version"])] {
		note!(capture!(program, args)?.trim())
	}
	Ok({})
}

## The files git tracks under the given paths.
tracked! : List(Str) => Try(List(Str), Str)
tracked! = |paths| {
	listed = capture!("git", ["ls-files", "--"].concat(paths))?
	Ok(listed.split_on("\n").keep_if(|line| !line.is_empty()))
}

capture! : Str, List(Str) => Try(Str, Str)
capture! = |program, args|
	Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)).capture!().map_err(|error| "${program} ${Str.join_with(args, " ")} failed: ${Str.inspect(error)}")

read! : Str => Try(Str, Str)
read! = |path| Path.read_utf8!(Path.utf8(path)).map_err(|error| "could not read ${path}: ${Str.inspect(error)}")

## Write a file, creating its directory.
write! : Str, Str => Try({}, Str)
write! = |path, text| {
	parent = Str.join_with(path.split_on("/").drop_last(1), "/")
	Path.create_all!(Path.utf8(parent)) ? |error| "could not create ${parent}: ${Str.inspect(error)}"
	Path.write_utf8!(Path.utf8(path), text).map_err(|error| "could not write ${path}: ${Str.inspect(error)}")
}

## Copy a file byte for byte, creating its directory.
copy! : Str, Str => Try({}, Str)
copy! = |source, target| {
	parent = Str.join_with(target.split_on("/").drop_last(1), "/")
	Path.create_all!(Path.utf8(parent)) ? |error| "could not create ${parent}: ${Str.inspect(error)}"
	Path.copy!(Path.utf8(source), Path.utf8(target)).map_err(|error| "could not copy ${source} to ${target}: ${Str.inspect(error)}")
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
step! : Cmd.Command, Str => Try({}, Str)
step! = |command, shown| {
	note!("RUN ${shown}")
	output = command.inherit_stdio().run!() ? |error| "${shown} did not run: ${Str.inspect(error)}"
	match output.status {
		Exited(0) => Ok({})
		_ => Err("${shown} failed: ${Str.inspect(output.status)}")
	}
}

note! : Str => {}
note! = |line| Stdout.line!(line) ?? {}

warn! : Str => {}
warn! = |line| Stderr.line!(line) ?? {}
