#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
	tool: "../cli/development.roc",
}

import cli.Cmd
import cli.Duration
import cli.Env
import cli.Monotonic
import cli.OsStr
import cli.Path
import cli.Random
import cli.Stderr
import cli.Stdout
import tool.VariantFiles
import src/BuildProfile
import src/CaptureCheck
import src/CaptureFixtures
import src/CaptureRun
import src/CaptureTimes
import src/HostModules
import src/HostTestLock
import src/Icon
import src/Jobs
import src/Manual
import src/Programs
import src/StarPins
import src/Upstream
import src/Spec
import src/SpecCase
import src/SpecRun
import src/Release
import src/Reuse
import src/Repo

## The `check` task, the pull-request gate: `blueprint run check` runs every
## stage, and `blueprint run check -- STAGE...` the named ones, in order.
## `check -- --smoke [STAGE...]` is a quick run that builds apps in the dev
## profile, reduces or leaves out the long stages (`Repo.smoke_omits`), and
## ends by naming what it did not run. Both reuse a build or a deterministic
## campaign that passed with the same inputs (`src/Reuse.roc`), and end with
## each stage's time.
##
## - `pins`: only the scripts pin a compiler, and they pin `roc-stable`
##   (`roc-policy check` and `roc-policy check-pins` check the repository
##   policy, script shebangs, headers and package URLs). The `TODO(name)`
##   marks and the sections of UPSTREAM_COMPILER_BUGS.md agree.
## - `engine`: the Engine and Layout facades match the pinned roc-signals
##   engine and the macOS service modules
##   (`scripts/build.roc -- engine --check`).
## - `fmt`: `roc fmt --check` over the platform, glue, examples, fixture apps
##   (`tests/apps/`), matrix fixtures (`tests/matrix/`) and the app tool (`cli/`), and
##   `roc-stable fmt --check` over the scripts.
## - `scripts`: the scripts' `expect` tests.
## - `specs`: every spec in examples, bench harnesses and both fixture trees parses
##   (`Spec.parse`), on any system, demos (`(demo …)`) included.
## - `manual`: the chapter table, chapter headers, included chapters, task
##   examples and manual links (`manual --update` writes the index includes).
## - `glue`: the committed glue in host/ is what `glue/SwiftGlue.roc`
##   generates with the `roc` on PATH (`scripts/build.roc -- glue --check`).
## - `build`: `scripts/build.roc`, with the pinned release as `roc`: the host
##   (reused when its fingerprint matches), the linker inputs and every
##   example and fixture app.
## - `tool`: `cli/Bundle.roc` and `cli/Queries.roc` match what
##   `scripts/src/Release.roc` generates (`tool --update` writes them), the shared modules under
##   `scripts/src/` match the tool's, `roc test` on the tool, and the
##   tool's variant selection tests and Checksum bundle metadata.
## - `host-tests`: plain, Thread Sanitizer and Address Sanitizer builds of the Swift host unit tests.
## - `test`: `roc test` on the platform root, each fixture app and each example (its
##   `src/main.roc`, which also runs its logic package's
##   `expect`s), plus negative checks for app declarations and host behavior.
## - `star`: check and test every pure suite, then run the seeded
##   campaigns and growth checks where roc-star supports them.
## Each spec stage saves one lossless capture per test for integrity,
## work budgets and model validation. Demos have no such capture.
## - `examples`: example layout, platform feature coverage, the manual tables,
##   and every example's specs (`examples/<name>/tests/specs/*.scm`
##   but its demos, or
##   only the examples `EXAMPLES="counter todos"` names; `METRICS=1` prints
##   what each measured instead of judging it); `examples --update`
##   updates the tables, rewrites dumps and lowers allocation bounds.
##   `REFRESH_EXAMPLE_SCREENSHOTS=1` also publishes each spec's readme.png
##   into docs/images/, after checking its PNG header and backing size. Then the
##   counter's increment spec twice against one SQLite capture path, checking
##   native work on the accepted run, and the
##   counter's first spec once more through Roc's run mode, `roc
##   src/main.roc`, which links the host with the compiler's own run shim
##   against the stubs, and must pass the same.
## - `fixtures`: the specs of test apps under tests/apps/, optionally
##   selected with FIXTURES and recorded with --update.
## - `bench`: every harness under `bench/` (`bench/<name>/run.sh --smoke`),
##   built and run at a token size, so it never goes stale, then its specs
##   (`bench/<name>/tests/specs/*.scm`): the work a turn does, counted, at two
##   sizes. The rows selection counts must also match across both sizes in
##   a capture. The grid hovers must skip layout. Timings are only reported.
## - `models`: simulate each Quint model at seed 1, then replay generated
##   and saved traces against the Swift host and validate these same spec captures.
## - `matrix`: every build an author can ask `roc build` for. Each of
##   `Repo.matrix_apps` (the fixtures `tests/matrix/arith` and
##   `tests/apps/workers`) built with every `--opt` (`speed`, `size`, `dev`,
##   `interpreter`) and `--specialize` for this Mac's own target, each
##   build running the app's specs, then `arith` with every `--opt` but
##   `interpreter` (which builds only for the native target) for the other
##   Mac targets, `x64v1mac` among them: linked, and run too where this Mac
##   runs them (`x64v1mac` under Rosetta, or on an Intel Mac). Its programs
##   go to `build/matrix/`. `matrix --update` rewrites the apps' dumps from
##   each one's first build that runs.
## - `bundle`: the platform bundle from the inputs `build` made, and an
##   author's first steps against it with the app tool: `init`,
##   `build`, `test` and `star --check` the starter app
##   (`scripts/bundle.roc --prebuilt --test`).
##
## The package compiler is the `roc` on PATH, pinned by Blueprint.
main! : List(OsStr) => Try({}, _)
main! = |raw_args| {
	args = raw_args.map(OsStr.display)
	chosen = match Repo.selection(args) {
		Ok(selection) => selection
		Err(Unknown(name)) => {
			note!("unknown stage ${name}; the stages are ${Str.join_with(Repo.stages, ", ")}")
			return Err(Exit(2))
		}
		Err(NotInSmoke(name)) => {
			note!("--smoke does not run ${name}; its stages are ${Str.join_with(Repo.smoke_stages, ", ")}")
			return Err(Exit(2))
		}
		Err(SmokeUpdate) => {
			note!("--update records full runs, so give it without --smoke")
			return Err(Exit(2))
		}
	}
	if chosen.tier == Smoke {
		note!("== SMOKE RUN: a quick check, not the gate")
	}
	colour = { out: colour!(1), err: colour!(2) }
	var $problems = []
	var $recorded = []
	var $summary = CaptureRun.empty
	var $judged = []
	var $rises = []
	var $measured = Bool.False
	var $spent = []
	var $unbuilt = Bool.False
	var $passes = []
	record = chosen.stages.any(|stage| ["examples", "fixtures", "bench"].contains(stage))
	if record {
		marker = "ROC_MACOS_CAPTURE_CHECK_LOCK"
		if (Env.var_str!(OsStr.from_str(marker)) ?? "") != "1" {
			return HostTestLock.locked!("scripts/check_all.roc", raw_args, "build/observatory.lock", marker)
		}
	}
	kept = if (record) CaptureRun.prepare!(keep(chosen.tier))? else []
	profile = BuildProfile.name(Repo.profile(chosen.tier))
	set = CaptureTimes.nearest!(profile) ? |message| NoSets(message)
	tree = if (record) CaptureTimes.tree!() ? |message| NoTree(message) else ""
	for stage in chosen.stages {
		note!("== ${stage}")
		start = Monotonic.now!()
		skipped = $unbuilt and Repo.needs_build(chosen.tier).contains(stage)
		attempt = match stage {
			_ if skipped => Ok(CaptureRun.none(["SKIPPED because build failed"]))
			"examples" => examples!(chosen.tier, chosen.update, colour.out)
			"fixtures" => app_specs!(Fixtures, chosen.tier, chosen.update, colour.out)
			"bench" => bench!(chosen.tier, chosen.update)
			_ => run_stage!(stage, chosen.tier, chosen.update, colour.out, if ($unbuilt) Err(BuildFailed) else Ok($recorded.map(|item| item.capture_path))).map_ok(CaptureRun.none)
		}
		# A stage that cannot run is a failed stage, and the rest still run.
		batch = match attempt {
			Ok(finished) => finished
			Err(problem) => CaptureRun.none(["could not finish: ${Str.inspect(problem)}"])
		}
		if stage == "build" {
			$unbuilt = !batch.problems.is_empty()
		}
		if stage == "star" and chosen.tier == Full {
			$measured = batch.problems.is_empty()
		}
		recorded = batch.ran.concat(batch.reused)
		checked = CaptureRun.check!(recorded)?
		# Queries for individual workloads use these same recordings.
		# Diagnose an incomplete recording before querying its measurements.
		extra = if checked.problems.is_empty() and !chosen.update {
			check_workloads!(recorded)?
		} else {
			[]
		}
		# A spec that failed stopped early, so its times say nothing more.
		finished = recorded.drop_if(|run| batch.problems.any(|problem| problem.contains("${run.example.split_on("/").last() ?? ""}/${run.spec}: ")))
		judged = if (chosen.update) [] else judge_times!(chosen.tier, set, finished)?
		$judged = $judged.concat(judged)
		each = |texts| judged.map(|item| texts(item).map(|text| "${CaptureTimes.shown(item.run)}: ${text}")).join()
		rises = if (set.accepted) [] else each(CaptureTimes.work)
		$rises = $rises.concat(rises)
		late = if (CaptureTimes.warns_only!()) [] else each(CaptureTimes.times)
		found = batch.problems.concat(checked.problems).concat(extra).concat(each(|item| item.broken)).concat(late).concat(rises)
		$summary = CaptureRun.merge($summary, checked)
		$recorded = $recorded.concat(recorded)
		result = Repo.paint(if (skipped) "SKIPPED" else if (found.is_empty()) "passed" else "failed", colour.out)
		ms = Monotonic.elapsed!(start).to_millis()
		$spent = $spent.append({ stage, ms })
		note!("== ${stage}: ${result} in ${Repo.millis(ms)}")
		$problems = $problems.concat(found.map(|problem| "${stage}: ${problem}"))
		if found.is_empty() {
			# A freeze that comes and goes is reported again on the next run.
			unsteady = judged.keep_if(|item| !item.first.is_empty()).map(|item| CaptureRun.result_name(item.run.example, item.run.spec))
			$passes = $passes.concat(batch.passes.drop_if(|pass| unsteady.contains(pass.plan.name)))
		}
	}
	if record {
		note!("Observatory: ${$recorded.len().to_str()} specs, ${($summary.writer_ns // 1_000_000).to_str()} ms of writer work, ${$summary.check_ms.to_str()} ms checking captures.")
		CaptureTimes.print!(set, $judged)?
		misplaced = CaptureRun.inventory!($recorded, kept)?
		$problems = $problems.concat(misplaced)
		if misplaced.is_empty() {
			Reuse.record_all!($passes) ? |problem| CannotRecord(problem)
		}
		if $measured {
			$problems = $problems.concat(CaptureRun.allocations!($recorded)?)
		}
	}
	# `captures` keeps only a whole run.
	filtered = (Env.var_str!("EXAMPLES") ?? "") != "" or (Env.var_str!("FIXTURES") ?? "") != ""
	if !filtered and !chosen.update and ["examples", "fixtures", "bench"].all(|stage| chosen.stages.contains(stage)) {
		same = CaptureTimes.tree!() == Ok(tree)
		ended = if ($problems.is_empty()) Passed else if ($problems.len() == $rises.len()) Rose else Failed
		text = CaptureTimes.run_text({ profile, tree: if (same) tree else "", ended, rises: $rises, runs: $recorded })
		Path.write_utf8!(Path.utf8("build/observatory.run"), text)?
	}
	print_times!($spent)
	name = if (chosen.tier == Smoke) "smoke check" else "check"
	if chosen.tier == Smoke {
		note!("\nSMOKE RUN, not the gate. It did not run:\n  ${Str.join_with(Repo.not_run(Smoke, chosen.stages), "\n  ")}\nRun `blueprint run check` for the gate.\n")
	}
	if $problems.is_empty() {
		note!("${name}: ${Repo.paint("passed", colour.out)} (${Str.join_with(chosen.stages, ", ")})")
		Ok({})
	} else {
		warn!("\n${Repo.paint("Failed", colour.err)}")
		for problem in $problems {
			warn!("  ${problem}")
		}
		warn!("${name}: ${Repo.paint("failed", colour.err)} with ${$problems.len().to_str()} problems")
		Err(Exit(1))
	}
}

## Judge each recording. A time that fails must repeat when the spec runs on
## its own, twice at most, because a busy Mac makes any turn slower. The first
## recording is kept and its failures are printed even when a later one
## passes. Counts repeat, so a rise in work alone runs nothing again.
judge_times! : Repo.Tier, CaptureTimes.Kept, List(SpecCase.Recording) => Try(List(CaptureTimes.Judged), _)
judge_times! = |tier, set, runs| {
	var $all = []
	for run in runs {
		first = CaptureTimes.judge!(set, run)?
		failed = CaptureTimes.times(first)
		var $judged = first
		if !failed.is_empty() and !CaptureTimes.warns_only!() {
			path = CaptureRun.keep_first!(run)?
			var $left = 2
			while $left > 0 and $judged.broken.is_empty() and !CaptureTimes.times($judged).is_empty() {
				$left = $left - 1
				again = record_again!(tier, run)?
				$judged = match again {
					Ok({}) => CaptureTimes.judge!(set, run)?
					Err(problem) => { ..$judged, broken: ["it failed when it ran again: ${problem}"] }
				}
			}
			if CaptureTimes.times($judged).is_empty() {
				$judged = { ..$judged, first: failed.map(|text| "${text}, in ${path}") }
			}
		}
		$all = $all.append($judged)
	}
	Ok($all)
}

record_again! : Repo.Tier, SpecCase.Recording => Try(Try({}, Str), _)
record_again! = |tier, run| {
	note!("Recording ${CaptureTimes.shown(run)} again")
	CaptureRun.clear!(run.example, run.spec)?
	problems = if run.spec.contains("/config-") {
		builder_variants!(tier, Bool.False)?.problems
	} else {
		match run_spec!(run.example, run.spec, tier, Built)? {
			Ok(_) => []
			Err(problem) => [problem]
		}
	}
	all = problems.concat(CaptureRun.check!([run])?.problems)
	Ok(if (all.is_empty()) Ok({}) else Err(Str.join_with(all, "\n  ")))
}

## Each stage's time, then the slowest host suites when they ran. The
## runner leaves its own list, one for each build.
print_times! : List({ stage : Str, ms : U64 }) => {}
print_times! = |spent| {
	note!("\nTime by stage\n${Str.join_with(Repo.times(spent), "\n")}")
	if spent.any(|{ stage, .. }| stage == "host-tests") {
		for build in ["plain", "tsan", "asan"] {
			path = Path.utf8("build/host-tests/${build}/runner-slowest.txt")
			suites = (Path.read_utf8!(path) ?? "").split_on("\n").keep_oks(|line| line.split_first("\t"))
			if !suites.is_empty() {
				note!("Slowest host suites (${build}): ${Str.join_with(suites.map(|{ before, after }| "${after} ${Repo.minutes(U64.from_str(before) ?? 0)}"), ", ")}")
			}
		}
	}
}

## Whether to colour what is written to file descriptor `fd` (1 or 2).
## Colour is an aid, never the only signal: the word is always printed, and
## it is left plain when `NO_COLOR` is set or nobody is watching a terminal.
colour! : U8 => Bool
colour! = |fd| {
	no_colour = match Env.var_str!(OsStr.from_str("NO_COLOR")) {
		Ok(value) => !value.is_empty()
		Err(_) => Bool.False
	}
	if no_colour {
		Bool.False
	} else {
		# `test` inherits this script's descriptors, and -t asks whether one is a terminal.
		match Cmd.new("test").args(["-t", OsStr.from_str(fd.to_str())]).inherit_stdio().run!() {
			Ok(output) => output.status == Exited(0)
			Err(_) => Bool.False
		}
	}
}

run_stage! : Str, Repo.Tier, Bool, Bool, Try(List(Str), [BuildFailed]) => Try(List(Str), _)
run_stage! = |stage, tier, update, colour, recordings|
	match stage {
		"pins" => pins!()
		"engine" => run!("roc-stable", ["scripts/build.roc", "--", "engine", "--check"])
		"fmt" => fmt!(colour)
		"tool" => tool!(update)
		"scripts" => scripts!()
		"specs" => specs!()
		"manual" => {
			problems = manual!(update)?.concat(run!("python3", ["-B", "tests/tool/manual.py"])?)
			# The renderer would name the same faults again.
			if (problems.is_empty() and !update) render_manual!(tier) else Ok(problems)
		}
		"glue" => run!("roc-stable", ["scripts/build.roc", "--", "glue", "--check"])
		"build" => if (tier == Smoke) smoke_build!() else build!()
		"host-tests" => {
			clear_slowest!()?
			swift_tests!(tier, ["scripts/host_tests.roc", "--"].concat(if (tier == Smoke) ["--sanitize", "none"] else []))
		}
		"models" if tier == Smoke => run!("roc-stable", ["scripts/models.roc", "--", "--seed=1", "--max-samples=20", "--n-traces=10", "--max-steps=20"])
		"models" => {
			replay = swift_tests!(tier, ["scripts/models.roc", "--", "--seed=1"])?
			match recordings {
				Ok(paths) => {
					captures = swift_tests!(tier, ["scripts/models.roc", "--", "check-captures", "--recorded"].concat(paths))?
					Ok(replay.concat(captures))
				}
				Err(BuildFailed) => Ok(replay.append("capture validation: SKIPPED because build failed"))
			}
		}
		"test" => test!(tier)
		"star" => run!("roc-stable", ["scripts/star.roc", "--", "test"].concat(if (tier == Smoke) ["--smoke"] else []))
		"matrix" => matrix!(update, colour)
		"bundle" => run!("roc-stable", ["scripts/bundle.roc", "--", "--prebuilt", "--test"])
		_ => Ok(["no such stage"])
	}

## The files git tracks or would track (untracked files .gitignore does not
## exclude), under the given paths.
tracked! : List(Str) => Try(List(Str), _)
tracked! = |paths| {
	listed = Cmd.new("git").args(["ls-files", "--cached", "--others", "--exclude-standard", "--"].concat(paths).map(OsStr.from_str)).capture!()?
	Ok(listed.split_on("\n").keep_if(|line| !line.is_empty()))
}

## The compiler pins, as `repository_policy` in Blueprint.roc states them:
## roc-policy checks every Roc header, and no file outside the scripts names
## a compiler for the whole repository.
pins! : () => Try(List(Str), _)
pins! = || {
	var $problems = run!("roc-policy", ["check", "--root", "."])?
	$problems = $problems.concat(run!("python3", ["tests/tool/host_timings.py"])?)
	# The pin walker also sees ignored files. Skip build products and local worktrees.
	$problems = $problems.concat(run!("roc-policy", ["check-pins", "--root", ".", "--exclude", "build/**", "--exclude", ".claude/**"])?)
	for path in Repo.stray_pins {
		if Path.exists!(Path.utf8(path))? {
			$problems = $problems.append("${path} pins a compiler; only the scripts under scripts/ may")
		}
	}
	var $roots = []
	for path in tracked!(["examples", Repo.fixture_apps, Repo.matrix_fixtures, "tests/star", "bench"])?.keep_if(|path| path.ends_with(".roc")) {
		$roots = $roots.append({ path, source: Path.read_utf8!(Path.utf8(path))? })
	}
	$problems = $problems.concat(
		Repo.package_pin_problems({
			main_root: Path.read_utf8!(Path.utf8("platform/main.roc"))?,
			test_root: Path.read_utf8!(Path.utf8("platform/test.roc"))?,
			apps: $roots,
			licenses: Path.read_utf8!(Path.utf8("THIRD_PARTY_LICENSES.md"))?,
			sbom: Path.read_utf8!(Path.utf8("sbom/composition.json"))?,
			docs: Path.read_utf8!(Path.utf8("docs/develop.adoc"))?,
		}),
	)
	match Upstream.pinned(Path.read_utf8!(Path.utf8("Blueprint.roc"))?) {
		Err(_) => {
			$problems = $problems.append("Blueprint.roc has no `tooling = { compiler: \"...\" }` line to read the Roc version from.")
		}
		Ok(roc) => {
			listing = Cmd.new("git").args(["grep", "--untracked", "-niI", "todo"].map(OsStr.from_str)).capture!()?
			$problems = $problems.concat(Upstream.problems({ source: Path.read_utf8!(Path.utf8("UPSTREAM_COMPILER_BUGS.md"))?, listing, roc }))
		}
	}
	match StarPins.pinned(Path.read_utf8!(Path.utf8("Blueprint.roc"))?) {
		Err(_) => {
			$problems = $problems.append("Pin exactly one roc-star platform in Blueprint.roc's RocPackages.")
		}
		Ok(url) => {
			for path in tracked!(["tests/star", "examples"])?.keep_if(StarPins.suite) {
				if !StarPins.matches(Path.read_utf8!(Path.utf8(path))?, url) {
					$problems = $problems.append("${path} must name the roc-star platform in Blueprint.roc (${url}).")
				}
			}
		}
	}
	Ok($problems)
}

fmt! : Bool => Try(List(Str), _)
fmt! = |colour| {
	sources = tracked!(["platform", "glue", "examples", "bench", "cli", "tests/star", "tests/tool", Repo.fixture_apps, Repo.matrix_fixtures])?.keep_if(|path| path.ends_with(".roc"))
	var $checked = []
	for path in sources {
		match Repo.fmt_skip(path) {
			Ok(reason) => note!(" ${Repo.paint("SKIP", colour)} ${path}: ${reason}")
			Err(Checked) => {
				$checked = $checked.append(path)
			}
		}
	}
	sources_fmt = run!("roc", ["fmt", "--check"].concat($checked))?
	scripts = run!("roc-stable", ["fmt", "--check"].concat(tracked!(["scripts"])?.keep_if(|path| path.ends_with(".roc"))))?
	note!("${$checked.len().to_str()} of ${sources.len().to_str()} platform, glue, example, fixture and tool sources checked")
	Ok(sources_fmt.concat(scripts))
}

## Check the generated tool modules, the shared sources and the tool tests.
tool! : Bool => Try(List(Str), _)
tool! = |update| {
	var $problems = []
	files = tracked!(Release.template_dirs)?
	generated = Release.development_bundle(files)
	if update {
		Path.write_utf8!(Path.utf8("cli/Bundle.roc"), generated)?
		note!("wrote cli/Bundle.roc")
	} else if Path.read_utf8!(Path.utf8("cli/Bundle.roc"))? != generated {
		$problems = $problems.append("cli/Bundle.roc is not what scripts/src/Release.roc generates for this checkout (a file of ${Str.join_with(Release.template_dirs, " or ")} may have been added, removed or changed): run `blueprint run check -- tool --update` and review the diff")
	}
	queries = Release.query_module(query_sources!()?)
	if update {
		Path.write_utf8!(Path.utf8("cli/Queries.roc"), queries)?
		note!("wrote cli/Queries.roc")
	} else if Path.read_utf8!(Path.utf8("cli/Queries.roc")) != Ok(queries) {
		$problems = $problems.append("cli/Queries.roc differs from observatory/queries/: run `blueprint run check -- tool --update` and review the diff")
	}
	for name in Repo.shared_modules {
		if Path.read_utf8!(Path.utf8("cli/${name}"))? != Path.read_utf8!(Path.utf8("scripts/src/${name}"))? {
			$problems = $problems.append("scripts/src/${name} differs from cli/${name}, which it must copy byte for byte: change cli/${name}, then copy it over")
		}
	}
	$problems = $problems.concat(run!("roc", ["test", "cli/main.roc"])?)
	launcher = "build/tool-tests/macos"
	unbuilt = programs!([{ entry: "cli/main.roc", output: launcher, flags: BuildProfile.flags(Dev) }])?
	if !unbuilt.is_empty() {
		return Ok($problems.concat(unbuilt))
	}
	for name in ["variants", "dev_bundle", "platform_override"] {
		$problems = $problems.concat(run!("python3", ["tests/tool/${name}.py", launcher])?)
	}
	Ok($problems)
}

query_sources! : () => Try(List({ filename : Str, sql : Str }), _)
query_sources! = || {
	var $files = []
	for path in tracked!(["observatory/queries"])?.keep_if(|path| path.ends_with(".sql") and path != "observatory/queries/gate.sql") {
		sql = Path.read_utf8!(Path.utf8(path))?
		$files = $files.append({ filename: path.drop_prefix("observatory/queries/"), sql })
	}
	Ok($files)
}

## Every spec in examples, bench harnesses, fixture apps and matrix fixtures parses, with
## its problem at its file, line and column when it does not.
specs! : () => Try(List(Str), _)
specs! = || {
	found = tracked!(["examples", "bench", Repo.fixture_apps, Repo.matrix_fixtures])?.keep_if(|path| path.ends_with(".scm"))
	var $problems = []
	for path in found {
		match SpecRun.check!(".", path) {
			Ok({}) => {
				source = Path.read_utf8!(Path.utf8(path))?
				for { fix, pos, .. } in Spec.parse(source).map_ok(|parsed| parsed.limits) ?? [] {
					if !fix_exists!(fix)? {
						$problems = $problems.append("${path}:${pos.line.to_str()}: the limit names ${fix}, which is not an issue, a file in plans/ or a section of UPSTREAM_COMPILER_BUGS.md here. Remove the limit if its fix has landed.")
					}
				}
			}
			Err(problem) => {
				$problems = $problems.append(problem)
			}
		}
	}
	note!("${found.len().to_str()} specs parsed")
	Ok($problems)
}

## Build both editions of the manual, because only the renderer knows which
## AsciiDoc it accepts and how much fits in a PDF. A smoke run keeps a build
## that passed with the same chapters, the files they include and renderer.
render_manual! : Repo.Tier => Try(List(Str), _)
render_manual! = |tier| {
	docs = tracked!(["docs"])?
	var $files = ["scripts/docs.py"]
	for path in docs {
		if Path.is_file!(Path.utf8(path)) ?? Bool.False {
			$files = $files.append(path)
			if path.ends_with(".adoc") {
				$files = $files.concat(Manual.included(Path.read_utf8!(Path.utf8(path))?))
			}
		}
	}
	renderer = Reuse.tool!("roc-docs", ["--help"]) ? |problem| NoRenderer(problem)
	args = ["-I", "scripts/docs.py", "--output-directory", "build/manual"]
	work = {
		subject: { name: "manual", roots: [], files: $files, facts: [renderer, "python3 ${Str.join_with(args, " ")}"] },
		output: "build/manual/roc-native-macos-contributors.pdf",
		steps: [Jobs.step("python3", args)],
	}
	Programs.run!(keep(tier), 1, [work]).map_err(|problem| ManualStopped(problem))
}

## Whether what a limit waits for is still to be done. A plan leaves with the
## change that carries it out, and so must the limits that name it.
fix_exists! : Str => Try(Bool, _)
fix_exists! = |fix|
	match fix.split_first("#") {
		Ok({ before: "UPSTREAM_COMPILER_BUGS.md", after }) => {
			Ok(CaptureCheck.has_section(Path.read_utf8!(Path.utf8("UPSTREAM_COMPILER_BUGS.md"))?, after))
		}
		Ok({ before, .. }) => Ok(!before.ends_with(".md"))
		Err(_) => Ok(fix.starts_with("plans/") and !fix.contains("..") and Path.is_file!(Path.utf8(fix)) ?? Bool.False)
	}

## Check the manual using repository text and the same view of files as fmt.
manual! : Bool => Try(List(Str), _)
manual! = |update| {
	var $files = []
	for path in tracked!([])? {
		local = Path.utf8(path)
		if Path.exists!(local)? {
			bytes = Path.read_bytes!(local)?
			match Str.from_utf8(bytes) {
				Ok(text) => {
					$files = $files.append({ path, text })
				}
				Err(_) => {
					if Manual.is_chapter(path) or path == "docs/index.adoc" {
						return Ok(["${path} needs valid UTF-8."])
					}
				}
			}
		}
	}
	# A chapter can be new to the checkout, but its evidence must be tracked.
	indexed = Cmd.new("git").args(["ls-files", "--cached", "-z", "--", "examples", "tests/apps"]).capture!()?
	var $tracked_specs = []
	for path in indexed.split_on("\u(0000)").keep_if(|path| path.ends_with(".scm")) {
		if Path.is_file!(Path.utf8(path)) ?? Bool.False {
			$tracked_specs = $tracked_specs.append(path)
		}
	}
	evidence = Cmd.new("python3").args(["-I", "scripts/docs.py", "--evidence"]).capture!()?
	input = { files: $files, evidence, stages: Repo.stages, tracked_specs: $tracked_specs }
	if !update {
		return Ok(Manual.check(input))
	}
	table = Manual.read_table(Manual.content($files, "docs/conventions.adoc"))
	if !table.problems.is_empty() {
		return Ok(table.problems)
	}
	present = $files.map(|file| file.path).keep_if(Manual.is_chapter)
	index = Manual.content($files, "docs/index.adoc")
	match Manual.update_index(table.rows, { present, index }) {
		Err(MissingIncludesMarker) => Ok(Manual.check(input))
		Ok(generated) => {
			if generated != index {
				Path.write_utf8!(Path.utf8("docs/index.adoc"), generated)?
				note!("wrote docs/index.adoc")
			}
			Ok(Manual.check({ ..input, files: $files.map(|file| if (file.path == "docs/index.adoc") { ..file, text: generated } else file) }))
		}
	}
}

build! : () => Try(List(Str), _)
build! = || run_with!(Cmd.new("roc-stable").args(["scripts/build.roc"]).env("ROC", "roc").env(OsStr.from_str(Programs.from_clean_variable), "1"), "scripts/build.roc")

## The platform and every app in the dev profile, without the bundles.
smoke_build! : () => Try(List(Str), _)
smoke_build! = || {
	unmade = run_with!(Cmd.new("roc-stable").args(["scripts/build.roc", "--", "--platform", "--native"]).env("ROC", "roc"), "scripts/build.roc -- --platform --native")?
	if !unmade.is_empty() {
		return Ok(unmade)
	}
	var $programs = []
	var $selections = []
	for (parent, found) in apps!()? {
		dir = "${parent}/${found.name}"
		$selections = $selections.append(VariantFiles.select_in!(dir, BuildCmd, DefaultVariant)?)
		$programs = $programs.append(app_program(Smoke, dir, found.entry))
	}
	problems = programs!($programs)?
	for selection in $selections {
		VariantFiles.verify!(selection)?
	}
	Ok(problems)
}

apps! : () => Try(List((Str, { name : Str, entry : Str })), _)
apps! = || {
	fixtures = Release.fixtures(tracked!([Repo.fixture_apps])?)
	Ok(examples_found!()?.map(|app_entry| ("examples", app_entry)).concat(fixtures.map(|app_entry| (Repo.fixture_apps, app_entry))))
}

## An app's own program: the shipped build beside its sources, or a smoke
## run's, kept apart so that neither tier can test the other's.
app_program : Repo.Tier, Str, Str -> Programs.Program
app_program = |tier, dir, entry| {
	binary = Repo.app_binary(dir.split_on("/").last() ?? "")
	folder = if (tier == Smoke) "build/smoke/${dir}" else dir
	{ entry: "${dir}/${entry}", output: "${folder}/${binary}", flags: BuildProfile.flags(Repo.profile(tier)) }
}

## The gate runs every check again. A smoke run keeps one that passed.
keep : Repo.Tier -> Programs.Keep
keep = |tier| if (tier == Smoke) Reuse else Rerun

## The specs a run must perform, the recordings of those it need not, and
## what to record when they pass. A smoke run leaves out a spec that passed
## with the same program, files, runner and system and still has the
## recording it made. A run that only measures judges nothing, so it neither
## uses nor leaves a result.
due_specs! : Repo.Tier, List({ dir : Str, spec : Str }) => Try({ due : List({ dir : Str, spec : Str }), reused : List(SpecCase.Recording), passes : List(Reuse.Pass) }, _)
due_specs! = |tier, specs| {
	if tier == Full or measuring!() {
		for { dir, spec } in specs {
			CaptureRun.clear!(dir, spec)?
		}
		return Ok({ due: specs, reused: [], passes: [] })
	}
	root = Env.cwd!()?.display()
	system = Cmd.new("sw_vers").capture!()?.trim()
	var $files = Dict.empty()
	var $subjects = []
	for { dir, spec } in specs {
		files = match $files.get(dir) {
			Ok(found) => found
			Err(_) => {
				listed = tracked!([dir])?.keep_if(|path| !path.ends_with(".roc") and !path.ends_with(".md"))
				$files = $files.insert(dir, listed)
				listed
			}
		}
		$subjects = $subjects.append({
			name: CaptureRun.result_name(dir, spec),
			roots: ["scripts/src/SpecCase.roc"],
			files: files.append(app_program(tier, dir, "src/main.roc").output),
			facts: ["spec ${dir}/${spec}", "bounds ${Str.inspect(Spec.bounds(Repo.profile(tier)))}", system, "refresh ${Env.var_str!(OsStr.from_str("REFRESH_EXAMPLE_SCREENSHOTS")) ?? ""}"],
		})
	}
	plans = Reuse.plans!($subjects) ? |problem| NoFingerprints(problem)
	passes = List.map2(
		specs,
		List.map2($subjects, plans, |subject, plan| (subject, plan)),
		|{ dir, spec }, (subject, plan)| { subject, plan, output: "${SpecCase.directory}/${SpecCase.capture(dir, spec)}" },
	)
	current = Reuse.current_all!(passes.map(|{ plan, output, .. }| (plan, output)))
	var $due = []
	var $reused = []
	var $passes = []
	for ({ dir, spec }, (pass, same)) in List.map2(specs, List.map2(passes, current, |a, b| (a, b)), |a, b| (a, b)) {
		if same {
			$reused = $reused.append(SpecCase.metadata(root, dir, spec))
		} else {
			Reuse.forget!(pass.plan) ? |problem| CannotForget(problem)
			CaptureRun.clear!(dir, spec)?
			$due = $due.append({ dir, spec })
			$passes = $passes.append(pass)
		}
	}
	if !$reused.is_empty() {
		note!("REUSE ${$reused.len().to_str()} of ${specs.len().to_str()} specs that passed with the same files")
	}
	Ok({ due: $due, reused: $reused, passes: $passes })
}

programs! : List(Programs.Program) => Try(List(Str), _)
programs! = |wanted| Programs.build!("roc", Jobs.machine!().heavy, wanted).map_err(|problem| BuildFailed(problem))

## The gate's Swift tests come from a clean compile or from a runner that
## was compiled from clean with the same inputs.
swift_tests! : Repo.Tier, List(Str) => Try(List(Str), _)
swift_tests! = |tier, args| {
	command = Cmd.new("roc-stable").args(args.map(OsStr.from_str))
	run_with!(if (tier == Full) command.env(OsStr.from_str(Programs.from_clean_variable), "1") else command, Str.join_with(["roc-stable"].concat(args.take_first(4)), " "))
}

## A summary must not show suites from an earlier run.
clear_slowest! : () => Try({}, _)
clear_slowest! = || {
	for build in ["plain", "tsan", "asan"] {
		path = Path.utf8("build/host-tests/${build}/runner-slowest.txt")
		if Path.exists!(path)? {
			Path.delete!(path)?
		}
	}
	Ok({})
}

## The `expect`s of every script, and so of every module under scripts/src,
## and the C modules on disk against the list that the host is compiled with.
scripts! : () => Try(List(Str), _)
scripts! = || {
	var $problems = []
	for script in Repo.scripts {
		$problems = $problems.concat(run!("roc-stable", ["test", script])?)
	}
	$problems = $problems.concat(CaptureFixtures.run!()?)
	$problems = $problems.concat(run!("python3", ["tests/release/archive_inventory.py"])?)
	var $maps = []
	for path in tracked!(["host"])?.keep_if(HostModules.is_module_map) {
		$maps = $maps.append({ path, source: Path.read_utf8!(Path.utf8(path))? })
	}
	Ok($problems.concat(HostModules.module_map_problems(HostModules.clang, $maps)))
}

test! : Repo.Tier => Try(List(Str), _)
test! = |tier| {
	var $problems = run!("roc", ["test", "platform/main.roc"])?
	$problems = $problems.concat(declaration_checks!(tier)?)
	compiler = Reuse.tool!("roc", ["version"]) ? |problem| NoCompiler(problem)
	var $tests = []
	var $selections = []
	for (parent, app_entry) in apps!()? {
		dir = "${parent}/${app_entry.name}"
		path = "${dir}/${app_entry.entry}"
		$selections = $selections.append(VariantFiles.select_in!(dir, TestCmd, DefaultVariant)?)
		$tests = $tests.append({
			subject: { name: "test/${dir}", roots: [path], files: [], facts: [compiler] },
			output: "",
			steps: [Jobs.step("roc", ["test", path])],
		})
	}
	failed = Programs.run!(keep(tier), Jobs.machine!().light, $tests) ? |problem| TestsStopped(problem)
	for selection in $selections {
		VariantFiles.verify!(selection)?
	}
	Ok($problems.concat(failed))
}

## The control shares its program with each rejected declaration. A
## missing dependency or compiler crash must not count as a rejection.
declaration_checks! : Repo.Tier => Try(List(Str), _)
declaration_checks! = |tier| {
	dir = "${Repo.fixture_apps}/grants"
	var $problems = run!("roc", ["check", "${dir}/src/main.roc"])?
	for name in ["config", "grant", "closure", "unwrap", "missing"] {
		path = "${dir}/forged/${name}.roc"
		result = Cmd.new("roc").args(["check", path].map(OsStr.from_str)).stdin(Null).run!()?
		detail = Str.from_utf8_lossy(result.stdout_bytes).concat(Str.from_utf8_lossy(result.stderr_bytes))
		expected = if (name == "missing") "missing platform required definition" else "type mismatch"
		if result.status != Exited(1) or !detail.contains(expected) or !detail.contains("grant") {
			$problems = $problems.append("${path} should fail roc check with a grant diagnostic, saw ${Str.inspect(result.status)}:\n${detail}")
		}
	}
	root = Env.cwd!()?.display()
	cases = [
		("grants", "workers", "stops/workers.roc", "1\tfind\t1\ttext\tGrant probe\n", Fatal("the app declares worker tasks, which need Grants.workers in its grants")),
		("grants", "audio", "stops/audio.roc", "1\tclick\t1\tbutton\tStop\n", Fatal("Audio.send needs Grants.audio in the app's grants")),
		("builders", "unsupported", "stops/unsupported.roc", "1\tfind\t1\ttext\tUnsupported\n", Fatal("unsupported media query \"(min-width: 600px)\", supported queries are (prefers-color-scheme: dark), (prefers-color-scheme: light), (prefers-contrast: more), (prefers-contrast: no-preference), (prefers-reduced-motion: reduce), (prefers-reduced-motion: no-preference), (prefers-reduced-transparency: reduce), (prefers-reduced-transparency: no-preference), (inverted-colors: inverted), (inverted-colors: none)")),
		("menus", "empty-toolbar-key", "stops/empty-toolbar-key.roc", "1\tfind\t1\ttext\tToolbar\n", Fatal("ui-toolbar-item requires a non-empty key")),
		("menus", "duplicate-toolbar-key", "stops/duplicate-toolbar-key.roc", "1\tfind\t1\ttext\tToolbar\n", Fatal("ui-toolbar: duplicate key \"new\"")),
		("menus", "two-toolbars", "stops/two-toolbars.roc", "1\tfind\t1\ttext\tToolbar\n", Fatal("a window cannot mount more than one ui-toolbar")),
		("windows", "owner-under-sheet", "src/main.roc", "1\tclick\t1\tbutton\tNew Contact…\n2\tclick\t1\tbutton\tNew Contact…\n", StepFailure("@2 fail the window is under a sheet: \"New Contact\"")),
		("windows", "multi-missing-close", "stops/multi-missing-close.roc", "1\twindow\n", Fatal("Each Ui.window inside Ui.windows must handle close")),
		("windows", "multi-view-child", "stops/multi-view-child.roc", "1\twindow\n", Fatal("Ui.windows accepts only windows and app-level declarations")),
		("windows", "multi-nested-window", "stops/multi-nested-window.roc", "1\twindow\n", Fatal("Ui.window cannot be nested inside another window or sheet")),
		("windows", "multi-empty", "stops/multi-empty.roc", "1\twindow\n", Fatal("Ui.windows must open at least one window at launch")),
		("windows", "multi-switch-mode", "src/main.roc", "0\tlocal-storage\twindow-start\tswitch-mode\n1\tclick\t1\tbutton\tSwitch mode\n", Fatal("The window mode cannot change after launch")),
		("windows", "multi-dump", "src/main.roc", "0\tlocal-storage\twindow-start\tmulti\n1\tdump\n", StepFailure("@1 fail expect-dump needs exactly one open window; use expect-tree with a window locator")),
		("windows", "multi-locator", "src/main.roc", "0\tlocal-storage\twindow-start\tmulti\n1\tclick\t1\tbutton\tAdd\n", StepFailure("@1 fail found 2 of (button \"Add\"), looking for a button; a step acts on exactly one\n|want Add")),
		("windows", "multi-title", "src/main.roc", "0\tlocal-storage\twindow-start\tsame-title\n1\tclose-window\t1\twindow\tFirst\n", StepFailure("@1 fail found 2 of (window \"First\"), looking for a window; a step acts on exactly one\n|want First")),
		("windows", "nested-sheet", "stops/nested-sheet.roc", "1\tfind\t1\ttext\tInner content\n", Fatal("Ui.sheet cannot contain another Ui.sheet")),
		("windows", "bad-scheme", "stops/bad-scheme.roc", "1\tfind\t1\ttext\tAppearance\n", Fatal("ui-window: invalid scheme \"midnight\"")),
		("windows", "bad-title-bar", "stops/bad-title-bar.roc", "1\tfind\t1\ttext\tAppearance\n", Fatal("ui-window: invalid title-bar \"hidden\"")),
		("windows", "bad-background", "stops/bad-background.roc", "1\tfind\t1\ttext\tAppearance\n", Fatal("ui-window: invalid background \"blur\"")),
		("windows", "empty-frame", "stops/empty-frame.roc", "1\tfind\t1\ttext\tFrame\n", Fatal("Ui.window: frame name must not be empty")),
		("windows", "nul-frame", "stops/nul-frame.roc", "1\tfind\t1\ttext\tFrame\n", Fatal("Ui.window: frame name must not contain NUL")),
		("windows", "duplicate-frame", "stops/duplicate-frame.roc", "1\tfind\t1\ttext\tFirst\n", Fatal("Ui.window: frame name \"main\" is already in use")),
		("windows", "fixed-full-screen", "stops/fixed-full-screen.roc", "1\tfind\t1\ttext\tFixed\n", Fatal("a FixedSize window cannot open in FullScreen")),
		("windows", "duplicate-dock-tile", "stops/duplicate-dock-tile.roc", "1\tfind\t1\ttext\tDock tile\n", Fatal("an app mounts at most one Ui.dock_tile")),
		("windows", "bad-dock-badge", "stops/bad-dock-badge.roc", "1\tfind\t1\ttext\tDock tile\n", Fatal("ui-dock-tile: invalid badge \"no-prefix\"")),
		("windows", "bad-dock-progress", "stops/bad-dock-progress.roc", "1\tfind\t1\ttext\tDock tile\n", Fatal("ui-dock-tile: invalid progress \"determinate 3 1\"")),
		("builders", "list-section-select", "src/main.roc", "0\tlocal-storage\tgallery-page\tlist-sections\n1\tselect\t1\tlist-row\tLong section\n", StepFailure("@1 fail section headers cannot be selected")),
		("builders", "list-section-count", "stops/list-section-count.roc", "1\tfind\t1\ttext\tFirst heading\n", Fatal("ui-list 1: expected 1 element child in its section header, got 2")),
		("builders", "list-column-count", "stops/list-column-count.roc", "1\tfind\t1\ttext\tToo few cells\n", Fatal("ui-list 1: expected 2 element children in its row, got 1")),
		("builders", "outline-depth", "stops/outline-depth.roc", "1\tfind\t1\ttext\tSkipped depth\n", Fatal("ui-outline 1: row 1 has invalid depth \"2\"")),
	]
	# Cases that drive an app's own entry use the program the build stage made.
	for fixture in Set.from_list(cases.map(|(fixture, _, _, _, _)| fixture)).to_list() {
		selection = VariantFiles.select_in!("${Repo.fixture_apps}/${fixture}", BuildCmd, DefaultVariant)?
		VariantFiles.verify!(selection)?
	}
	font = stop_program(tier, "windows", "font", "stops/font.roc")
	wanted = cases.map(|(fixture, name, entry, _, _)| stop_program(tier, fixture, name, entry)).append(font)
	unique = wanted.fold([], |kept, item| if (kept.any(|other| other.output == item.output)) kept else kept.append(item))
	unbuilt = programs!(unique)?
	if !unbuilt.is_empty() {
		return Ok($problems.concat(unbuilt))
	}
	for (fixture, name, entry, steps, expected) in cases {
		{ entry: path, output, .. } = stop_program(tier, fixture, name, entry)
		{
			input = "roc-spec 1\n${steps}"
			result = Cmd.new(OsStr.from_str("${root}/${output}")).args(["--spec", "."]).timeout(Duration.seconds(20)).stdin(Bytes(input.to_utf8())).run!()?
			(out, err) = match expected {
				Fatal(sentence) => ("", "roc-native-macos: ${sentence}\n")
				StepFailure(line) => ("${line}\n", "")
			}
			actual_out = Str.from_utf8_lossy(result.stdout_bytes)
			actual_err = Str.from_utf8_lossy(result.stderr_bytes)
			if result.status != Exited(1) or actual_out != out or actual_err != err {
				$problems = $problems.append("${path} (${name}) should stop with ${Str.inspect(out.concat(err))}, saw ${Str.inspect(result.status)}:\n${actual_out}${actual_err}")
			}
		}
	}
	Ok($problems.concat(font_stops!(root, "${root}/${font.output}")?))
}

stop_program : Repo.Tier, Str, Str, Str -> Programs.Program
stop_program = |tier, fixture, name, entry| {
	dir = "${Repo.fixture_apps}/${fixture}"
	if entry == "src/main.roc" {
		app_program(tier, dir, entry)
	} else {
		parent = if (tier == Smoke) "build/smoke" else "build"
		{ entry: "${dir}/${entry}", output: "${parent}/check-${fixture}-${name}", flags: BuildProfile.flags(Repo.profile(tier)) }
	}
}

## Each failing font spec runs in its own process and inspects the host diagnostic.
font_stops! : Str, Str => Try(List(Str), _)
font_stops! = |root, stop| {
	dir = "${root}/${Repo.fixture_apps}/windows"
	var $problems = []
	assets = "${dir}/assets"
	regular = "${assets}/fonts/IBMPlexMono-Regular.otf"
	for (name, expected) in [
		("missing", "asset \"fonts/missing.ttf\" is not in the app's assets (${assets}). Put it in the app's assets/ directory, beside src/."),
		("corrupt", "cannot register font asset \"${assets}/fonts/corrupt.ttf\": "),
		("family", "font asset \"${regular}\" has no regular face in family \"Imaginary Font\"; found (\"IBM Plex Mono\", regular)"),
		("face", "font asset \"${regular}\" has no bold face in family \"IBM Plex Mono\"; found (\"IBM Plex Mono\", regular)"),
	] {
		path = "${dir}/tests/stops/font-${name}.scm"
		source = Path.read_utf8!(Path.utf8(path))?
		match Spec.parse(source) {
			Ok(spec) => {
				steps = Spec.lower(spec)
				result = Cmd.new(OsStr.from_str(stop)).args(["--spec", OsStr.from_str(dir)]).env("ROC_ASSETS", OsStr.from_str(assets)).timeout(Duration.seconds(20)).stdin(Bytes(steps.to_utf8())).run!()?
				stderr = Str.from_utf8_lossy(result.stderr_bytes)
				prefix = "roc-native-macos: ${expected}"
				matches = if name == "corrupt" {
					# Core Text's explanation is localized.
					stderr.starts_with(prefix) and stderr.ends_with("\n") and !stderr.drop_prefix(prefix).trim().is_empty()
				} else {
					stderr == "${prefix}\n"
				}
				if result.status != Exited(1) or !matches or !result.stdout_bytes.is_empty() {
					$problems = $problems.append("${path} should stop with ${Str.inspect(expected)}, saw ${Str.inspect(result.status)}:\n${stderr}")
				}
			}
			Err({ message, .. }) => {
				$problems = $problems.append("${path} could not be parsed: ${message}")
			}

		}
	}
	Ok($problems)
}

## Counter grants no optional services. Inspect the linked executable so
## an accidental reference from any always-linked file fails the gate.
check_counter_symbols! : () => Try(List(Str), _)
check_counter_symbols! = || {
	output = Cmd.new("nm").args(["-U", "examples/counter/counter"]).stdin(Null).run!()?
	if output.status != Exited(0) {
		return Ok(["nm failed inspecting Counter: ${Str.from_utf8_lossy(output.stderr_bytes)}"])
	}
	symbols = Str.from_utf8_lossy(output.stdout_bytes)
	var $problems = []
	for name in ["HttpTransport", "HttpService", "HttpHandler", "AudioService", "Workers", "WorkPool", "WorkHandler", "RocHosted", "_zl_", "roc_engine_ask", "roc_engine_forget", "roc_engine_prepare", "roc_engine_work", "roc_grant_register_"] {
		if symbols.contains(name) {
			$problems = $problems.append("Counter links ${name} despite declaring Grants.none")
		}
	}
	if !symbols.contains("SpecSteps") {
		$problems = $problems.append("Counter no longer links the core spec driver")
	}
	Ok($problems)
}

## Each workload requires a specific app or benchmark, so use the
## recordings selected by EXAMPLES, FIXTURES and the requested stages.
check_workloads! : List(SpecCase.Recording) => Try(List(Str), _)
check_workloads! = |runs| {
	if runs.is_empty() {
		return Ok([])
	}
	cwd = Env.cwd!()?.display()
	var $problems = []
	# A query can break while every capture stays good, so read them on every
	# run, whether the spec ran now or its capture was reused.
	if runs.any(|run| run.example == "examples/counter") {
		capture = SpecCase.metadata(cwd, "examples/counter", "tests/specs/increment.scm").capture_path
		$problems = $problems.concat(check_capture_queries!(capture)?)
		$problems = $problems.concat(run!("python3", ["tests/tool/observe_queries.py", capture])?)
		$problems = $problems.concat(check_tool_queries!(capture)?)
	}
	if runs.any(|run| run.example == "tests/apps/http") {
		$problems = $problems.concat(capture_http_answer!(cwd)?)
	}
	if runs.any(|run| run.example == "tests/apps/workers") {
		$problems = $problems.concat(capture_worker_allocations!(cwd)?)
		$problems = $problems.concat(capture_worker_samples!(cwd)?)
		capture = SpecCase.metadata(cwd, "tests/apps/workers", "tests/specs/cancel.scm").capture_path
		$problems = $problems.concat(check_capture_queries!(capture)?)
		$problems = $problems.concat(run!("python3", ["tests/tool/observe_queries.py", "--workers", capture])?)
	}
	if runs.any(|run| run.example == "bench/rows") {
		$problems = $problems.concat(capture_rows_allocations!(cwd)?)
	}
	if runs.any(|run| run.example == "bench/grid") {
		$problems = $problems.concat(capture_grid_work!(cwd)?)
	}
	Ok($problems)
}

## Every harness under `bench/`: built and run at a token size with
## `run.sh --smoke`, which fails unless the run does what it measures, and
## then its specs against the program `run.sh` built, each of which counts
## the work a turn does (`expect-metric-delta-at-most`) with the same bounds
## at a small size and a large one.
bench! : Repo.Tier, Bool => Try(CaptureRun.Stage, _)
bench! = |tier, update| {
	harnesses = tracked!(["bench"])?.keep_if(|path| path.ends_with("/run.sh"))
	root = Env.cwd!().map_ok(|cwd| cwd.display()) ?? "."
	var $problems = []
	var $ran = []
	if tier == Smoke {
		unbuilt = programs!(harnesses.map(|script| app_program(Smoke, script.drop_suffix("/run.sh"), "src/main.roc")))?
		if !unbuilt.is_empty() {
			return Ok(CaptureRun.none(unbuilt))
		}
	}
	names! = |dir| SpecRun.names(names_in!("${dir}/${Repo.specs}")).map(|file| "${Repo.specs}/${file}")
	var $specs = []
	for script in harnesses {
		dir = script.drop_suffix("/run.sh")
		$specs = $specs.concat(SpecRun.tests!(dir, names!(dir)).map(|spec| { dir, spec }))
	}
	{ due, reused, passes } = due_specs!(tier, $specs)?
	for script in harnesses {
		if tier == Full {
			$problems = $problems.concat(run_with!(Cmd.new("bash").args([script, "--smoke"].map(OsStr.from_str)).env("ROC", "roc"), "${script} --smoke")?)
		}
		dir = script.drop_suffix("/run.sh")
		for { spec, .. } in due.keep_if(|item| item.dir == dir) {
			$ran = $ran.append(SpecCase.metadata(root, dir, spec))
			match run_spec!(dir, spec, tier, if (update) Update else Built)? {
				Ok(Passed) => note!("PASS ${dir}/${spec}")
				Ok(Recorded) => note!("SAVE ${dir}/${spec}")
				Err(problem) => {
					note!("FAIL ${dir}/${spec}")
					$problems = $problems.append("${dir}/${spec}: ${problem}")
				}
			}
		}
	}
	if tier == Full and !update {
		$problems = $problems.concat(check_sentry!("bench/rows", "rows", "sentry/budget", Bool.True)?)
		$problems = $problems.concat(run!("python3", ["tests/tool/host_timings.py", "--grid"])?)
		$problems = $problems.concat(run!("python3", ["tests/tool/host_timings.py", "--rows"])?)
	}
	Ok({ problems: $problems, ran: $ran, reused, passes })
}

## The examples: every directory under `examples/` with a `src/main.roc`,
## and that entry.
examples_found! : () => Try(List({ name : Str, entry : Str }), _)
examples_found! = || Ok(Release.examples(tracked!(["examples"])?))

## Check the whole collection before running any selected specs.
examples! : Repo.Tier, Bool, Bool => Try(CaptureRun.Stage, _)
examples! = |tier, update, colour| {
	paths = tracked!(["examples", Repo.fixture_apps])?
	names = Release.examples(paths).map(|found| found.name)
	example_names = names.fold(Set.empty(), |set, name| set.insert(name))
	fixture_names = Release.fixtures(paths).fold(Set.empty(), |set, found| set.insert(found.name))
	var $files = Dict.empty()
	var $example_sources = []
	var $fixture_sources = []
	for path in paths {
		rel = path.drop_prefix("examples/").drop_prefix("${Repo.fixture_apps}/")
		match rel.split_on("/") {
			[owner, .. as parts] => {
				local = Str.join_with(parts, "/")
				src = local.starts_with("src/") and Repo.source_file(local)
				if path.starts_with("examples/") and example_names.contains(owner) and Repo.example_file(local) and Path.exists!(Path.utf8(path))? {
					bytes = Path.read_bytes!(Path.utf8(path))?
					$files = $files.insert(owner, ($files.get(owner) ?? Dict.empty()).insert(local, bytes))
					if src {
						$example_sources = $example_sources.append({ owner, text: Str.from_utf8(bytes) ?? "" })
					}
				} else if path.starts_with("${Repo.fixture_apps}/") and fixture_names.contains(owner) and src and Path.exists!(Path.utf8(path))? {
					$fixture_sources = $fixture_sources.append({ owner, text: Path.read_utf8!(Path.utf8(path))? })
				}
			}
			_ => {}
		}
	}
	var $problems = []
	for name in names {
		found = Repo.example_problems({ name, files: $files.get(name) ?? Dict.empty() })
		$problems = $problems.concat(Repo.example_gate_problems(name, found, Repo.examples_below_bar))
	}
	for name in Repo.examples_below_bar.drop_if(|name| names.contains(name)) {
		$problems = $problems.append("Remove the missing example ${name} from Repo.examples_below_bar.")
	}
	var $modules = []
	for owner in Repo.coverage_modules {
		text = Path.read_utf8!(Path.utf8("platform/${owner}.roc"))?
		$modules = $modules.append({ owner, text })
	}
	covered = Repo.coverage({ modules: $modules, examples: $example_sources, fixtures: $fixture_sources, fixture_only: Repo.fixture_only })
	$problems = $problems.concat(covered.problems)
	if !$problems.is_empty() {
		return Ok(CaptureRun.none($problems))
	}
	path = Path.utf8("docs/examples.adoc")
	manual = Path.read_utf8!(path)?
	uses_table = Repo.example_table(manual, names, covered.uses)
	rendered = match uses_table {
		Ok(table) => Repo.fixture_table(table, Repo.fixture_only)
		Err(problem) => Err(problem)
	}
	rendered_table = match rendered {
		Ok(table) => table
		Err(problem) => return Ok(CaptureRun.none([problem]))
	}
	if rendered_table != manual {
		if !update {
			return Ok(CaptureRun.none(["Update the generated example tables with `blueprint run examples -- --update`."]))
		}
		Path.write_utf8!(path, rendered_table)?
		note!("wrote docs/examples.adoc")
	}
	app_specs!(Examples, tier, update, colour)
}

## The same driver and recording rules apply to shipped examples and
## checkout-only fixtures. Only the counter also exercises Roc run mode.
app_specs! : [Examples, Fixtures], Repo.Tier, Bool, Bool => Try(CaptureRun.Stage, _)
app_specs! = |kind, tier, update, colour| {
	(parent, variable, apps) = match kind {
		Examples => ("examples", "EXAMPLES", examples_found!()?)
		Fixtures => (Repo.fixture_apps, "FIXTURES", Release.fixtures(tracked!([Repo.fixture_apps])?))
	}
	names = apps.map(|entry| entry.name)
	only = (Env.var_str!(OsStr.from_str(variable)) ?? "").split_on(" ").keep_if(|name| !name.is_empty())
	for selected in only {
		if !names.contains(selected) {
			return Ok(CaptureRun.none(["Unknown app ${Str.inspect(selected)} in ${variable}, which selects from ${Str.join_with(names, ", ")}."]))
		}
	}
	if names.is_empty() {
		return Ok(CaptureRun.none(["No apps with src/main.roc were found under ${parent}."]))
	}
	cwd = Env.cwd!()?.display()
	var $cases = []
	var $problems = []
	var $ran = []
	var $reused = []
	var $passes = []
	for example in names.keep_if(|name| only.is_empty() or only.contains(name)) {
		dir = "${parent}/${example}"
		specs = SpecRun.tests!(dir, SpecRun.names(names_in!("${dir}/${Repo.specs}")).map(|file| "${Repo.specs}/${file}")).map(|name| { example, name, parent })
		if specs.is_empty() {
			$problems = $problems.append("Add a test spec under ${dir}/${Repo.specs}/ before running this app in the gate.")
		}
		$cases = $cases.concat(specs.drop_if(|case| case.example == "builders" and case.name == "tests/specs/config-release.scm"))
	}
	if !update {
		{ due, reused, passes } = due_specs!(tier, $cases.map(|case| { dir: "${case.parent}/${case.example}", spec: case.name }))?
		$cases = $cases.keep_if(|case| due.contains({ dir: "${case.parent}/${case.example}", spec: case.name }))
		$reused = reused
		$passes = passes
	}
	note!("Running ${$cases.len().to_str()} specs${if (update) ", rewriting their dumps and allocation bounds" else ""}")
	start = Monotonic.now!()
	var $index = 0
	var $passed = 0
	for case in $cases {
		$index = $index + 1
		case_start = Monotonic.now!()
		shown = "${case.example}/${case.name}"
		dir = "${case.parent}/${case.example}"
		$ran = $ran.append(SpecCase.metadata(cwd, dir, case.name))
		outcome = run_spec!(dir, case.name, tier, if (update) Update else Built)?
		ms = Monotonic.elapsed!(case_start).to_millis()
		label = match outcome {
			Ok(Passed) => "PASS"
			Ok(Recorded) => "SAVE"
			Err(_) => "FAIL"
		}
		note!(Repo.progress({ index: $index, total: $cases.len(), name: shown, outcome: Repo.paint(label, colour), ms }))
		match outcome {
			Ok(_) => {
				$passed = $passed + 1
			}
			Err(problem) => {
				$problems = $problems.append("${shown}: ${problem}")
			}
		}
	}
	note!("Summary: ${$passed.to_str()} passed, ${($cases.len() - $passed).to_str()} failed in ${Repo.millis(Monotonic.elapsed!(start).to_millis())}")
	# Roc's run mode, which `roc build` never exercises: a run shim import
	# the stubs lack fails this link.
	if kind == Examples and tier == Full and !update and (only.is_empty() or only.contains("counter")) {
		$problems = $problems.concat(check_counter_symbols!()?)
		$problems = $problems.concat(capture_counter!()?)
		$problems = $problems.concat(check_sentry!("examples/counter", "counter", "increment", Bool.False)?)
		$problems = $problems.concat(capture_counter_allocations!()?)
		$problems = $problems.concat(run!("python3", ["tests/tool/counter_demo.py"])?)
		match $cases.find_first(|case| case.example == "counter") {
			Ok(spec) => {
				run_start = Monotonic.now!()
				outcome = run_spec!("examples/counter", spec.name, tier, RunMode)?
				label = if (outcome.is_ok()) "PASS" else "FAIL"
				note!(Repo.progress({ index: 1, total: 1, name: "counter/${spec.name} via roc src/main.roc", outcome: Repo.paint(label, colour), ms: Monotonic.elapsed!(run_start).to_millis() }))
				match outcome {
					Ok(_) => {}
					Err(problem) => {
						$problems = $problems.append("counter/${spec.name} via `roc src/main.roc`: ${problem}")
					}
				}
			}
			Err(_) => {
				$problems = $problems.append("the counter has no spec to run through `roc src/main.roc`")
			}
		}
	}
	if kind == Examples and tier == Full and !update and only.is_empty() {
		$problems = $problems.concat(capture_surface_frames!()?)
	}
	if kind == Examples and tier == Full and !update and (only.is_empty() or only.contains("starter")) {
		root = Env.cwd!()?.display()
		dir = "${root}/examples/starter"
		skipped = Cmd.new(OsStr.from_str("${dir}/starter")).cwd(Path.utf8(dir)).timeout(Duration.seconds(10)).args(["--spec", "."]).env("ROC_AV_TIMING", "0").stdin(Bytes("roc-spec 1\n1\trequire-av-timing\n".to_utf8())).run!()?
		if skipped.status != Exited(0) or Str.from_utf8_lossy(skipped.stdout_bytes) != "@1 skip ROC_AV_TIMING is not 1\n@done\n" {
			$problems = $problems.append("a skipped spec did not flush @1 skip and @done and exit 0")
		}
	}
	if kind == Fixtures and !update and names.contains("files") and (only.is_empty() or only.contains("files")) {
		$problems = $problems.concat(spec_stdin!(tier)?)
	}
	# The bare program must have the same menu name through both spec runners.
	if kind == Fixtures and !update and names.contains("menus") and (only.is_empty() or only.contains("menus")) {
		dir = Path.utf8("${Repo.fixture_apps}/menus")
		command = Cmd.new("roc").cwd(dir).args(["${cwd}/cli/main.roc", "test", "--skip-expects", "menu-bar"].map(OsStr.from_str))
		$problems = $problems.concat(run_with!(command, "roc run macos test menu-bar")?)
	}
	if kind == Fixtures and (only.is_empty() or only.contains("builders")) {
		checked = builder_variants!(tier, update)?
		$problems = $problems.concat(checked.problems)
		$ran = $ran.concat(checked.ran)
	}
	Ok({ problems: $problems, ran: $ran, reused: $reused, passes: $passes })
}

## Run the same measured Counter spec as the tool. Its first metric follows
## the first click and uses the mark immediately before it.
## The fixture drives the clock, so this requires neither a display refresh
## nor a Metal device. An explicit Metal request can fall back to Core Graphics.
capture_surface_frames! : () => Try(List(Str), _)
capture_surface_frames! = || {
	root = Env.cwd!()?.display()
	dir = "${root}/tests/apps/surface"
	query = Path.read_utf8!(Path.utf8("observatory/queries/frames.sql"))?
	for name in ["bands", "bands-metal"] {
		spec = "tests/specs/${name}.scm"
		nonce = Random.seed_u64!()?.to_str()
		path = "${root}/build/${name}-frames-${nonce}.db"
		env = [("ROC_HOST_OBSERVE", "standard,lossless,to=${path}"), ("ROC_SURFACE_RENDERER", "cg")]
		run = SpecRun.run!({ program: "${dir}/surface", dir, spec, update: Bool.False, bounds: Judged, metrics: Bool.False, failure_shot: NoFailureShot, args: [], env })?
		if run.outcome != Passed or !run.stderr.contains("\n  frames ") {
			return Ok(["Surface ${name} failed to record a frame summary in ${path}: ${Str.inspect(run.outcome)}"])
		}
		# Each spec steps once at 100 ms and again at 200 ms.
		rows = allocation_query!(
			path,
			Str.join_with(
				[
					"SELECT COUNT(*)=2 AND COUNT(DISTINCT f.tick_id)=2 AND MIN(refresh_ns)=100000000 AND MAX(refresh_ns)=200000000 AND MIN(draw_ns)>=0 FROM surface_frames f JOIN ticks t ON t.id=f.tick_id WHERE t.kind='paint' AND t.paint_ns=t.end_ns-t.start_ns AND t.paint_ns>0;",
					"SELECT COUNT(*)=2 AND COUNT(DISTINCT surface_id)=1 FROM surface_frames;",
					"SELECT COUNT(*)=0 FROM surface_frames WHERE (renderer='core-graphics' AND (gpu_ns IS NOT NULL OR presented_ns IS NOT NULL)) OR gpu_ns<=0;",
					"SELECT COUNT(*)=2 FROM measurement_status WHERE family IN ('paint','surface_frames') AND status='complete';",
					"SELECT status FROM measurement_status WHERE family='audio_clicks';",
					"SELECT COUNT(*)=0 FROM gaps;",
					if (name == "bands") "SELECT COUNT(*)=2 FROM surface_frames WHERE renderer='core-graphics';" else "SELECT 1;",
				],
				"\n",
			),
		)?
		if rows != "1\n1\n1\n1\nnot_recorded\n1\n1\n" {
			return Ok(["Surface ${name} did not record one row per stepped paint in ${path}: ${Str.inspect(rows)}"])
		}
		_ = allocation_query!(path, ".dbconfig dqs_dml off\n.dbconfig dqs_ddl off\n${query}")?
		allocation_pass!(path, "Surface ${name} recorded both stepped frames and ran the frames query")?
	}
	Ok([])
}

capture_counter_allocations! : () => Try(List(Str), _)
capture_counter_allocations! = || {
	capture = allocation_capture!("examples/counter", "counter", "work", Bool.True, [("ROC_POISON", "1")])?
	metrics = match capture.outcome {
		Measured(lines) => (lines.find_first(|line| line.contains(": allocations ")) ?? "").split_on(": allocations ").last() ?? ""
		_ => return Ok(["Counter work did not print metrics for ${capture.path}."])
	}
	expected = metrics.split_on(", ").first() ?? ""
	if !U64.from_str(expected).is_ok() or expected == "0" {
		return Ok(["Counter work printed an invalid allocation delta ${Str.inspect(expected)}."])
	}
	sql = "SELECT t.alloc_calls,a.allocs, a.class_64+a.class_1k+a.class_64k+a.class_1m+a.class_large=a.allocs+a.reallocs, t.alloc_bytes=a.allocated_bytes FROM turns t JOIN threads h ON t.thread_id=h.id JOIN alloc_totals a ON a.thread_id=h.id AND a.turn_id=t.id WHERE h.role='ui' AND t.kind='event' ORDER BY t.start_ns LIMIT 1; SELECT value FROM metadata WHERE key='poison';"
	read = allocation_query!(capture.path, sql)?
	if read != "${expected}|${expected}|1|1\n1\n" {
		return Ok(["Counter work measured ${expected} allocations in the spec but read ${Str.inspect(read)} from ${capture.path}."])
	}
	sql_work = Str.join_with(
		[
			"SELECT COUNT(*), COUNT(CASE WHEN step_text='mount' AND line=0 AND col=0 THEN 1 END),",
			"COUNT(CASE WHEN line>0 AND col>0 AND step_text LIKE '(click %' THEN 1 END),",
			"COUNT(CASE WHEN passed IS NULL AND peak_rss_bytes>0 AND end_ns>=start_ns THEN 1 END)",
			"FROM spec_steps WHERE spec_file='tests/specs/work.scm' AND test_name='work';",
			"SELECT COUNT(*), COUNT(CASE WHEN phase='engine' AND duration_ns>0 THEN 1 END)",
			"FROM spec_step_spans;",
			"SELECT COUNT(*) FROM spec_step_work w JOIN spec_steps s ON s.id=w.step_id",
			"WHERE s.line>0 AND w.op='roc-turn' AND w.count=1;",
			"PRAGMA foreign_key_check;",
		],
		"\n",
	)
	work = allocation_query!(capture.path, sql_work)?
	if work != "3|1|2|3\n9|3\n2\n" {
		return Ok(["Counter did not capture mount and both click expectations in ${capture.path}: ${Str.inspect(work)}"])
	}
	query = Path.read_utf8!(Path.utf8("observatory/queries/spec_steps.sql"))?
	_ = allocation_query!(capture.path, ".dbconfig dqs_dml off\n.dbconfig dqs_ddl off\n${query}")?
	allocation_pass!(capture.path, "Counter heap metrics and native step work agree with the capture")?
	Ok([])
}

## Held HTTP answers still pass through the same requested and delivered
## turns as a live transfer, without a network connection.
capture_http_answer! : Str => Try(List(Str), _)
capture_http_answer! = |root| {
	path = SpecCase.metadata(root, "tests/apps/http", "tests/specs/answer.scm").capture_path
	sql = Str.join_with(
		[
			"SELECT COUNT(*) FROM effects WHERE kind=1 AND event='requested';",
			"SELECT COUNT(*) FROM effects q JOIN effects c USING(effect_id) JOIN effects d USING(effect_id) JOIN turns a ON a.id=q.turn_id JOIN turns b ON b.id=d.turn_id WHERE q.kind=1 AND q.event='requested' AND c.event='completed' AND c.outcome='ok' AND d.event='delivered' AND q.id<c.id AND c.id<d.id AND a.id<>b.id AND b.handler=q.effect_id;",
			"SELECT SUM(effects_started)>0 AND SUM(effects_completed)>0 FROM ticks;",
			"SELECT COUNT(*) FROM gaps;",
		],
		"\n",
	)
	read = allocation_query!(path, sql)?
	if read != "1\n1\n1\n0\n" {
		return Ok(["The held HTTP answer did not join its request to the reply turn in ${path}: ${Str.inspect(read)}"])
	}
	work_queries!(path)?
	note!("PASS HTTP Fetch recorded one effect across distinct turns")
	Ok([])
}

work_queries! : Str => Try({}, _)
work_queries! = |path| {
	for name in ["effects", "syncs", "workers"] {
		query = Path.read_utf8!(Path.utf8("observatory/queries/${name}.sql"))?
		_ = allocation_query!(path, ".dbconfig dqs_dml off\n.dbconfig dqs_ddl off\n${query}")?
	}
	Ok({})
}

capture_grid_work! : Str => Try(List(Str), _)
capture_grid_work! = |root| {
	path = SpecCase.metadata(root, "bench/grid", "tests/specs/grid-60.scm").capture_path
	sql = Str.join_with(
		[
			"WITH hovers AS (SELECT s.id FROM syncs s WHERE s.is_mount=0 AND EXISTS (SELECT 1 FROM turns t WHERE t.tick_id=s.tick_id AND t.kind='event'))",
			"SELECT COUNT(*), COUNT(a.sync_id), COUNT(l.sync_id) FROM hovers h",
			"LEFT JOIN sync_work a ON a.sync_id=h.id AND a.op='attr-apply'",
			"LEFT JOIN sync_work l ON l.sync_id=h.id AND l.op='layout-pass';",
			"SELECT status FROM measurement_status WHERE family='sync_work';",
			"PRAGMA foreign_key_check;",
		],
		"\n",
	)
	read = allocation_query!(path, sql)?
	if read != "3|3|0\ncomplete\n" {
		return Ok(["Grid-60 did not record three hover syncs applying attributes without layout in ${path}: ${Str.inspect(read)}"])
	}
	work = allocation_query!(path, "SELECT COUNT(*) FROM spec_steps s JOIN spec_step_work w ON w.step_id=s.id WHERE s.test_name='grid-60' AND s.expectation='(expect-work (layout-pass = 0))' AND w.op='attr-apply' AND w.count>0 AND NOT EXISTS (SELECT 1 FROM spec_step_work l WHERE l.step_id=s.id AND l.op='layout-pass');")?
	if work != "1\n" {
		return Ok(["Grid-60 did not capture the hover's measured step in ${path}: ${Str.inspect(work)}"])
	}
	work_queries!(path)?
	note!("PASS Grid-60 recorded native attribute work without hover layout")
	Ok([])
}

capture_worker_allocations! : Str => Try(List(Str), _)
capture_worker_allocations! = |root| {
	path = SpecCase.metadata(root, "tests/apps/workers", "tests/specs/crash.scm").capture_path
	sql = "SELECT COUNT(*)>0 FROM arena_released r JOIN logs l ON l.turn_id=r.job_id AND l.thread_id=r.thread_id JOIN alloc_totals a ON a.thread_id=r.thread_id AND a.turn_id=r.job_id WHERE l.kind='crashed' AND a.allocs+a.reallocs>0 AND r.blocks>0 AND r.usable_bytes>0; SELECT status FROM measurement_status WHERE family='arena_released';"
	read = allocation_query!(path, sql)?
	if read != "1\ncomplete\n" {
		return Ok(["The crashing job did not record allocation totals and its discarded arena in ${path}: ${Str.inspect(read)}"])
	}
	jobs = allocation_query!(path, "SELECT COUNT(*)>0 FROM worker_jobs j JOIN threads t ON t.id=j.thread_id JOIN arena_released r ON j.id=r.job_id AND j.thread_id=r.thread_id WHERE j.outcome='lost-crash' AND t.name GLOB 'roc-worker-*' AND j.ended_ns>=j.started_ns AND j.started_ns>=j.queued_ns AND j.run_ns>0; SELECT COUNT(*) FROM gaps;")?
	if jobs != "1\n0\n" {
		return Ok(["The crashing job did not join its worker thread and arena without gaps in ${path}: ${Str.inspect(jobs)}"])
	}
	work_queries!(path)?
	note!("PASS Worker crash recorded its job, allocations and discarded arena")
	Ok([])
}

capture_worker_samples! : Str => Try(List(Str), _)
capture_worker_samples! = |root| {
	path = SpecCase.metadata(root, "tests/apps/workers", "tests/specs/draw.scm").capture_path
	sql = Str.join_with(
		[
			"SELECT COUNT(*)>=2 AND MIN(recorder_bytes)>0 AND MIN(working_set)>0 AND MIN(private_bytes)>0 FROM samples;",
			"SELECT EXISTS(SELECT 1 FROM thread_samples AS s JOIN threads AS t ON s.thread_id=t.id WHERE t.name='roc-worker-1' GROUP BY t.id HAVING COUNT(*)>=2 AND MAX(s.user_ns+s.kernel_ns)>MIN(s.user_ns+s.kernel_ns));",
			"SELECT COUNT(*)=0 FROM thread_samples AS cpu JOIN threads AS t ON cpu.thread_id=t.id JOIN samples AS s ON s.id=cpu.sample_id WHERE s.ts_ns<t.started_ns OR s.ts_ns>t.exited_ns;",
			"SELECT COUNT(*)=2 FROM measurement_status WHERE family IN ('samples','thread_samples') AND status='complete';",
		],
		"\n",
	)
	read = allocation_query!(path, sql)?
	if read != "1\n1\n1\n1\n" {
		return Ok(["Workers draw did not record complete process samples and rising CPU time in ${path}: ${Str.inspect(read)}"])
	}
	for name in ["resources", "workers"] {
		query = Path.read_utf8!(Path.utf8("observatory/queries/${name}.sql"))?
		_ = allocation_query!(path, ".dbconfig dqs_dml off\n.dbconfig dqs_ddl off\n${query}")?
	}
	note!("PASS Worker draw recorded memory and rising thread CPU time")
	Ok([])
}

capture_rows_allocations! : Str => Try(List(Str), _)
capture_rows_allocations! = |root| {
	var $results = []
	for name in ["rows-2000", "rows-200000"] {
		path = SpecCase.metadata(root, "bench/rows", "tests/specs/${name}.scm").capture_path
		sql = "SELECT alloc_calls FROM turns WHERE kind='event' ORDER BY start_ns DESC LIMIT 1;"
		read = allocation_query!(path, sql)?
		result = read.trim()
		if !U64.from_str(result).is_ok() or result == "0" {
			return Ok(["${name} selection did not report allocations in ${path}: ${Str.inspect(read)}"])
		}
		$results = $results.append((path, result))
	}
	match $results {
		[(_, first), (_, second)] if first == second => {
			note!("PASS Rows selection at 2,000 rows allocated ${first} blocks")
			note!("PASS Rows selection at 200,000 rows allocated ${second} blocks")
			Ok([])
		}
		_ => Ok(["Rows selection did not allocate the same number of blocks at both sizes: ${Str.inspect($results)}"])
	}
}

allocation_capture! : Str, Str, Str, Bool, List((Str, Str)) => Try({ path : Str, outcome : SpecRun.Outcome }, _)
allocation_capture! = |app_path, binary, name, metrics, env| {
	root = Env.cwd!()?.display()
	dir = "${root}/${app_path}"
	nonce = Random.seed_u64!()?.to_str()
	path = "${root}/build/${name}-allocations-${nonce}.db"
	spec = "tests/specs/${name}.scm"
	run = SpecRun.run!({ program: "${dir}/${binary}", dir, spec, update: Bool.False, bounds: Judged, metrics, failure_shot: NoFailureShot, args: [], env: env.append(("ROC_HOST_OBSERVE", "summary,lossless,to=${path}")) })?
	SpecCase.check_peak!(path, run.stderr) ? |message| AllocationQueryFailed(message)
	Ok({ path, outcome: run.outcome })
}

allocation_query! : Str, Str => Try(Str, _)
allocation_query! = |path, sql| {
	read = Cmd.new("sqlite3").args(["-batch", "-bail", "-readonly", path].map(OsStr.from_str)).stdin(Bytes(sql.to_utf8())).run!() ? |error| AllocationQueryFailed(Str.inspect(error))
	if read.status != Exited(0) {
		return Err(AllocationQueryFailed("Could not query measurements in ${path}: ${Str.from_utf8_lossy(read.stderr_bytes)}"))
	}
	Ok(Str.from_utf8_lossy(read.stdout_bytes))
}

allocation_pass! : Str, Str => Try({}, _)
allocation_pass! = |path, message| {
	for suffix in ["-shm", "-wal", ""] {
		file = Path.utf8("${path}${suffix}")
		if Path.exists!(file)? {
			Path.delete!(file)?
		}
	}
	note!("PASS ${message}")
	Ok({})
}

## A repeated write to the same label counts as one changed node. Drive
## the real bench in both modes, then compare it with an ordinary app.
check_sentry! : Str, Str, Str, Bool => Try(List(Str), _)
check_sentry! = |app_path, program, spec, expensive| {
	root = Env.cwd!()?.display()
	dir = "${root}/${app_path}"
	text = Path.read_utf8!(Path.utf8("${dir}/tests/specs/${spec}.scm"))?
	steps = match Spec.parse(text) {
		Ok(parsed) => Spec.lower(parsed)
		Err(error) => return Ok(["could not parse ${spec} for the sentry: ${error.message}"])
	}
	nonce = Random.seed_u64!()?.to_str()
	work = Path.utf8("${root}/build/sentry-${nonce}")
	Path.create_all!(work)?
	run = Cmd.new(OsStr.from_str("${dir}/${program}")).cwd(work).args(["--spec", dir].map(OsStr.from_str)).timeout(Duration.seconds(20)).stdin(Bytes(steps.to_utf8()))
	if expensive {
		alone = run.env("ROC_HOST_OBSERVE", "sentry,to=none").run!()?
		report = Str.from_utf8_lossy(alone.stderr_bytes)
		if alone.status != Exited(0) or !Str.from_utf8_lossy(alone.stdout_bytes).ends_with("@done\n") or !report.contains("budget: sync ") or !report.contains("attr-apply 320 (allowed 256)") or report.contains("observatory capture") or !Path.list!(work)?.is_empty() {
			return Ok(["${program} did not report the excessive attribute writes without a file: ${report}"])
		}
	}
	path = "${work.display()}/capture.db"
	paired = run.env("ROC_HOST_OBSERVE", OsStr.from_str("sentry,to=${path}")).run!()?
	report = Str.from_utf8_lossy(paired.stderr_bytes)
	if paired.status != Exited(0) or !Str.from_utf8_lossy(paired.stdout_bytes).ends_with("@done\n") or !report.contains("  sentry        ") {
		return Ok(["${program}'s budget capture failed: ${report}"])
	}
	sql = Str.join_with(
		[
			"SELECT status FROM measurement_status WHERE family='findings';",
			"SELECT COUNT(*) FROM findings WHERE kind='per-node';",
			"SELECT COUNT(*) FROM findings f JOIN syncs s ON f.sync_id=s.id WHERE f.kind='per-node' AND f.op='attr-apply' AND f.value=320 AND f.per_node=256 AND s.changed=16 AND s.is_mount=0;",
			# Validate duration findings against the recorded time, which can vary with machine load.
			"SELECT COUNT(*) FROM syncs s WHERE (s.is_mount=0 AND s.end_ns-s.start_ns>16000000) != (SELECT COUNT(*) FROM findings f WHERE f.sync_id=s.id AND f.kind='slow' AND f.value=s.end_ns-s.start_ns);",
			"SELECT COUNT(*) FROM findings WHERE kind NOT IN ('per-node','slow');",
			"PRAGMA foreign_key_check;",
		],
		"\n",
	)
	count = if (expensive) "1" else "0"
	read = allocation_query!(path, sql)?
	if read != "complete\n${count}\n${count}\n0\n0\n" {
		return Ok(["unexpected budget findings for ${program} in ${path}: ${Str.inspect(read)}"])
	}
	Path.delete_all!(work)?
	note!("PASS ${program} recorded ${count} per-node budget findings")
	Ok([])
}

## Record the actual increment spec and read it with an external SQLite
## client, including the path used by an independent run after shutdown.
capture_counter! : () => Try(List(Str), _)
capture_counter! = || {
	root = Env.cwd!()?.display()
	dir = "${root}/examples/counter"
	text = Path.read_utf8!(Path.utf8("${dir}/tests/specs/increment.scm"))?
	steps = match Spec.parse(text) {
		Ok(parsed) => Spec.lower(parsed)
		Err(problem) => return Ok(["could not parse the counter capture spec: ${problem.message}"])
	}
	nonce = Random.seed_u64!()?.to_str()
	path = "${root}/build/counter-${nonce}.db"
	program = Cmd.new(OsStr.from_str("${dir}/counter")).cwd(Path.utf8(dir)).args(["--spec", "."]).timeout(Duration.seconds(20)).stdin(Bytes(steps.to_utf8()))
	observe = program.env("ROC_HOST_OBSERVE", OsStr.from_str("lossless,to=${path}"))
	first = observe.run!()?
	if first.status != Exited(0) or !Str.from_utf8_lossy(first.stdout_bytes).ends_with("@done\n") {
		return Ok(["the counter's lossless capture failed: ${Str.from_utf8_lossy(first.stderr_bytes)}"])
	}
	refused = observe.run!()?
	expected = "roc-native-macos: Could not create a new observatory capture at ${path} in an existing directory.\n"
	var $problems = []
	if refused.status != Exited(1) or !refused.stdout_bytes.is_empty() or Str.from_utf8_lossy(refused.stderr_bytes) != expected {
		$problems = $problems.append("the counter did not refuse an existing capture with one diagnostic: ${Str.from_utf8_lossy(refused.stderr_bytes)}")
	}
	sql = Str.join_with(
		[
			"PRAGMA quick_check;",
			"PRAGMA foreign_key_check;",
			"SELECT value FROM metadata WHERE key='final_state';",
			"SELECT value FROM metadata WHERE key='pressure';",
			"SELECT COUNT(*) FROM turns WHERE kind='mount';",
			"SELECT COUNT(*) FROM turns WHERE kind='event';",
			"SELECT COUNT(*) FROM syncs WHERE is_mount=1;",
			"SELECT COUNT(*) FROM syncs WHERE is_mount=0;",
			"SELECT COUNT(*) FROM gaps;",
			"SELECT EXISTS(SELECT 1 FROM ticks WHERE kind='poll');",
			"SELECT EXISTS(SELECT 1 FROM ticks WHERE kind='deliver');",
			"SELECT COUNT(*) FROM ticks AS t WHERE kind='deliver' AND (SELECT COUNT(*) FROM ticks AS p WHERE p.kind='poll' AND p.thread_id=t.thread_id AND p.run_loop_id=t.run_loop_id AND p.start_ns<=t.start_ns AND p.end_ns>=t.end_ns)<>1;",
			"SELECT COUNT(*) FROM input;",
			"SELECT COUNT(*) FROM turns;",
			"SELECT status FROM measurement_status WHERE family='sync_work';",
			"SELECT COUNT(*) FROM sync_work w JOIN syncs s ON s.id=w.sync_id WHERE s.is_mount=1 AND w.op IN ('view-create','layout-pass');",
			"SELECT COUNT(*) FROM sync_work w JOIN syncs s ON s.id=w.sync_id WHERE s.is_mount=0 AND w.op='roc-turn' AND w.count=1;",
			"SELECT COUNT(*) FROM sync_work w JOIN syncs s ON s.id=w.sync_id WHERE s.is_mount=0 AND w.op IN ('view-create','window-resize');",
		],
		"\n",
	)
	read = Cmd.new("sqlite3").args(["-batch", "-bail", "-readonly", path, sql].map(OsStr.from_str)).run!()?
	report = Str.from_utf8_lossy(first.stderr_bytes)
	turn_counts = report.split_on("\n").keep_if(|line| line.starts_with("  turn ")).map(|line| line.drop_prefix("  turn ").trim().split_on(" ").first() ?? "")
	count = turn_counts.first() ?? ""
	if turn_counts.len() != 1 or !U64.from_str(count).is_ok() or !report.contains("\n  status        complete\n") or !report.contains("\n  sync ") or !report.contains("\n  slowest sync  ") or !report.ends_with("  Run `roc run macos observe CAPTURE` to read it.\n") {
		$problems = $problems.append("the counter's exit summary was incomplete: ${report}")
	}
	if read.status != Exited(0) or Str.from_utf8_lossy(read.stdout_bytes) != "ok\ncomplete\nwait\n1\n4\n1\n4\n0\n1\n1\n0\n0\n${count}\ncomplete\n2\n4\n0\n" {
		$problems = $problems.append("unexpected counter capture ${path}: ${Str.from_utf8_lossy(read.stdout_bytes)}${Str.from_utf8_lossy(read.stderr_bytes)}")
	}
	$problems = $problems.concat(check_signposts!(dir, steps, "${root}/build/signposts-${nonce}")?)
	if $problems.is_empty() {
		for suffix in ["-shm", "-wal", ""] {
			file = Path.utf8("${path}${suffix}")
			if Path.exists!(file)? {
				Path.delete!(file)?
			}
		}
		note!("PASS counter observatory capture and refusal to overwrite it")
	}
	Ok($problems)
}

## A real spec must complete with both sinks, or with just Instruments.
## Give the fileless run its own empty cwd to catch even a literal "none".
check_signposts! : Str, Str, Str => Try(List(Str), _)
check_signposts! = |dir, steps, scratch| {
	work = Path.utf8(scratch)
	Path.create_all!(work)?
	program = Cmd.new(OsStr.from_str("${dir}/counter")).cwd(work).args(["--spec", dir].map(OsStr.from_str)).timeout(Duration.seconds(20)).stdin(Bytes(steps.to_utf8()))
	alone = program.env("ROC_HOST_OBSERVE", "signposts,to=none").run!()?
	if alone.status != Exited(0) or !Str.from_utf8_lossy(alone.stdout_bytes).ends_with("@done\n") or Str.from_utf8_lossy(alone.stderr_bytes).contains("observatory") or !Path.list!(work)?.is_empty() {
		return Ok(["the fileless signpost run failed or recorded a capture: ${Str.from_utf8_lossy(alone.stderr_bytes)}"])
	}
	path = "${scratch}/paired.db"
	paired = program.env("ROC_HOST_OBSERVE", OsStr.from_str("signposts,to=${path}")).run!()?
	if paired.status != Exited(0) or !Str.from_utf8_lossy(paired.stdout_bytes).ends_with("@done\n") {
		return Ok(["the counter's paired signpost run failed: ${Str.from_utf8_lossy(paired.stderr_bytes)}"])
	}
	sql = "SELECT value FROM metadata WHERE key='final_state'; SELECT count(*) FROM turns WHERE kind='event';"
	read = Cmd.new("sqlite3").args(["-batch", "-bail", "-readonly", path, sql].map(OsStr.from_str)).run!()?
	if read.status != Exited(0) or Str.from_utf8_lossy(read.stdout_bytes) != "complete\n4\n" {
		return Ok(["unexpected signpost capture ${path}: ${Str.from_utf8_lossy(read.stdout_bytes)}${Str.from_utf8_lossy(read.stderr_bytes)}"])
	}
	Path.delete_all!(work)?
	note!("PASS counter signposts with and without an observatory capture")
	Ok([])
}

## Why a report does not say how complete its evidence is. Every statement
## begins with a header that has both evidence columns, and every row fills
## them. The report is in sqlite3's -ascii form, so that a value with a line
## break or a bar stays one cell.
evidence_problem : Str -> Try(Str, [Fine])
evidence_problem = |report| {
	var $status = Err(NoHeader)
	var $reason = Err(NoHeader)
	for row in report.split_on("\u(1e)").drop_if(Str.is_empty) {
		cells = row.split_on("\u(1f)")
		if cells.contains("evidence_status") or cells.contains("evidence_reason") {
			$status = cells.find_first_index(|cell| cell == "evidence_status")
			$reason = cells.find_first_index(|cell| cell == "evidence_reason")
		} else {
			match ($status, $reason) {
				(Ok(a), Ok(b)) => {
					if (cells.get(a) ?? "").is_empty() or (cells.get(b) ?? "").is_empty() {
						return Ok("a row with empty evidence_status or evidence_reason")
					}
				}
				_ => return Ok("no evidence_status and evidence_reason columns")
			}
		}
	}
	match ($status, $reason) {
		(Ok(_), Ok(_)) => Err(Fine)
		_ => Ok("no evidence_status and evidence_reason columns")
	}
}

expect {
	report = |rows| Str.join_with(rows.map(|cells| Str.join_with(cells, "\u(1f)")), "\u(1e)")
	header = ["metric", "evidence_status", "evidence_reason"]
	evidence_problem(report([header, ["a", "complete", "one\ntwo|three"], ["evidence_status", "evidence_reason"], ["complete", "ok"]])) == Err(Fine)
		and evidence_problem(report([header])) == Err(Fine)
		and [
			[],
			[["metric", "stat"], header],
			[["evidence_status", "count"], ["complete", "1"]],
			[["metric", "no_evidence_status", "evidence_reason"], ["a", "b", "c"]],
			[header, ["a", "", "ok"]],
			[header, ["a", "complete", ""]],
		].all(|rows| evidence_problem(report(rows)) != Err(Fine))
}

## Run every query of the pack on a capture, with the capture as the other
## side where a query compares two. Any message on stderr fails, because a
## report that stops part way can look complete.
check_capture_queries! : Str => Try(List(Str), _)
check_capture_queries! = |capture| {
	files = query_sources!()?
	counted = SpecCase.query!(capture, "SELECT COUNT(*) FROM turns;")
	turn_count = match counted {
		Ok([count]) => count
		_ => return Ok(["could not count the turns of ${capture}: ${Str.inspect(counted)}"])
	}
	var $problems = []
	for { filename, sql } in files {
		setup = match filename {
			"compare.sql" | "rises.sql" => "ATTACH '${capture.replace_each("'", "''")}' AS other;\n"
			"transition_at.sql" => ".parameter set @seq 10\n"
			_ => ""
		}
		# Read the setup and report in one batch. Discard the settings
		# messages so the report begins with its own header.
		script = ".output /dev/null\n.dbconfig dqs_dml off\n.dbconfig dqs_ddl off\n.output\n${setup}${sql}"
		args = ["-init", "/dev/null", "-batch", "-bail", "-readonly", "-header", "-ascii", capture]
		output = Cmd.new("sqlite3").args(args.map(OsStr.from_str)).stdin(Bytes(script.to_utf8())).run!()?
		report = Str.from_utf8_lossy(output.stdout_bytes)
		detail = Str.from_utf8_lossy(output.stderr_bytes).trim()
		if output.status != Exited(0) or !detail.is_empty() {
			$problems = $problems.append("observatory query ${filename} failed against ${capture} (sqlite3 ${Str.inspect(output.status)}): ${detail}")
		}
		match evidence_problem(report) {
			Ok(problem) => {
				$problems = $problems.append("observatory query ${filename} gave ${problem} against ${capture}")
			}
			Err(Fine) => {}
		}
		same_turns = |row| match row.split_on("\u(1f)") {
			["turn", "count", "complete", .. as rest] => rest.take_last(4) == [turn_count, turn_count, "0.0", "0.0"]
			_ => Bool.False
		}
		if filename == "compare.sql" and !report.split_on("\u(1e)").any(same_turns) {
			$problems = $problems.append("observatory query ${filename} did not report ${turn_count} turns on each side with zero change against ${capture}")
		}
	}
	if $problems.is_empty() {
		note!("PASS ${files.len().to_str()} observatory queries on ${capture.split_on("/").last() ?? capture}, with double-quoted string literals disabled")
	}
	Ok($problems)
}

## `check_capture_queries!` reads the SQL sources. The app tool reads the
## copies embedded in it, and must write the same bytes.
check_tool_queries! : Str => Try(List(Str), _)
check_tool_queries! = |capture| {
	files = query_sources!()?
	var $problems = []
	root = Env.cwd!()?.display()
	work = Path.utf8("${root}/build/query-pack")
	Path.create_all!(work)?
	listing = Cmd.new("roc").cwd(work).args(["${root}/cli/main.roc", "--", "observe", "--list"].map(OsStr.from_str)).run!()?
	listed = Str.from_utf8_lossy(listing.stdout_bytes).split_on("\n").map(|line| line.split_on(" ").first() ?? "")
	for { filename, .. } in files {
		name = match filename {
			"transition_at.sql" => "--seq"
			"rises.sql" => "compare"
			_ => filename.drop_suffix(".sql")
		}
		if listing.status != Exited(0) or !listed.contains(name) {
			$problems = $problems.append("observe --list did not include ${name}")
		}
	}
	for name in ["turns", "input_latency"] {
		reading = Cmd.new("roc").cwd(work).args(["${root}/cli/main.roc", "--", "observe", capture, name].map(OsStr.from_str)).run!()?
		if reading.status != Exited(0) or !Str.from_utf8_lossy(reading.stdout_bytes).contains("evidence_status") {
			$problems = $problems.append("the app tool could not read ${name} from Counter's capture: ${Str.from_utf8_lossy(reading.stderr_bytes)}")
		}
	}
	for { filename, sql } in files {
		if Path.read_utf8!(work.join(".macos/observatory/queries/${filename}")) != Ok(sql) {
			$problems = $problems.append("the app tool materialized different SQL for ${filename}")
		}
	}
	Ok($problems)
}

## Exercise config selection from the app tool through compilation and each
## spec. The dev fixture's ignored local file is copied from its template.
builder_variants! : Repo.Tier, Bool => Try(CaptureRun.Stage, _)
builder_variants! = |tier, update| {
	root = Env.cwd!()?.display()
	dir = Path.utf8("${Repo.fixture_apps}/builders")
	local = dir.join("config/dev/local.txt")
	created = !Path.exists!(local)?
	if created {
		Path.copy!(dir.join("config/dev/local.example.txt"), local)?
	}
	command = Cmd.new("roc").cwd(dir)
	var $problems = []
	var $ran = []
	for (variant, specs, name) in [("dev", "tests/specs/dev", "config-dev"), ("release", "tests/specs", "config-release")] {
		args = ["${root}/cli/main.roc", "test", "--config", variant, "--specs", specs, "--profile", BuildProfile.name(Repo.profile(tier)), "--skip-expects", name]
		if update {
			# The app tool separates editing from recording. Update first,
			# then verify each new dump in the usual recorded run.
			edited = run_with!(command.args(args.append("--update").map(OsStr.from_str)), "roc run macos test --config ${variant} --update ${name}")?
			$problems = $problems.concat(edited)
		}
		outcome = run_with!(command.args(args.append("--observe=lossless,sentry").map(OsStr.from_str)), "roc run macos test --config ${variant} ${name}")
		match outcome {
			Ok(problems) => {
				$problems = $problems.concat(problems)
				if problems.is_empty() {
					metadata = SpecCase.metadata(root, dir.display(), "${specs}/${name}.scm")
					$ran = $ran.append(metadata)
					CaptureRun.copy_closed!(dir.join(".macos/specs/${name}/observatory.db"), metadata.capture_path)?
				}
			}
			Err(error) => {
				$problems = $problems.append("could not start the tool for builders: ${Str.inspect(error)}")
			}
		}
	}
	if created {
		Path.delete!(local)?
	}
	Ok({ problems: $problems, ran: $ran, reused: [], passes: [] })
}

## The real program reads a bounded pipe, resolves its fixtures relative to
## --spec DIR, and makes the same observation from both launch directories.
spec_stdin! : Repo.Tier => Try(List(Str), _)
spec_stdin! = |tier| {
	root = Env.cwd!()?.display()
	dir = "${root}/${Repo.fixture_apps}/files"
	stdin_program = "${root}/${app_program(tier, "${Repo.fixture_apps}/files", "src/main.roc").output}"
	text = Path.read_utf8!(Path.utf8("${dir}/tests/specs/inspect.scm"))?
	steps = match Spec.parse(text) {
		Ok(parsed) => Spec.lower(parsed)
		Err(problem) => return Ok(["files fixture spec stdin could not be checked: ${problem.message}"])
	}
	command = Cmd.new(OsStr.from_str(stdin_program)).timeout(Duration.seconds(10))
	from_root = command.cwd(Path.utf8(dir)).args(["--spec", "."]).stdin(Bytes(steps.to_utf8())).run!()?
	from_src = command.cwd(Path.utf8("${dir}/src")).args(["--spec", ".."]).stdin(Bytes(steps.to_utf8())).run!()?
	stdout = Str.from_utf8_lossy(from_root.stdout_bytes)
	var $problems = []
	if from_root.status != Exited(0) or from_src.status != Exited(0) or from_root.stdout_bytes != from_src.stdout_bytes or !stdout.ends_with("@done\n") or !stdout.contains("file://<app>/tests/fixtures/hello.txt") or !stdout.contains("|(window :width _ :height _") {
		$problems = $problems.append("files fixture --spec . and --spec .. did not produce identical normalized observations and exit 0")
	}
	in_root = command.cwd(Path.utf8(dir))
	failed = in_root.args(["--spec", "."]).stdin(Bytes("roc-spec 1\n1\tclick\t1\tbutton\tnonexistent\n".to_utf8())).run!()?
	failure = Str.from_utf8_lossy(failed.stdout_bytes)
	if failed.status != Exited(1) or !failure.starts_with("@1 fail ") or failure.contains("@done") {
		$problems = $problems.append("a failed spec step did not flush @1 fail and exit 1")
	}
	screenshot_command = in_root.args(["--spec", "."])
	without_output = screenshot_command.stdin(Bytes("roc-spec 1\n1\tscreenshot\tmissing\n".to_utf8())).run!()?
	if without_output.status != Exited(1) or Str.from_utf8_lossy(without_output.stdout_bytes) != "@1 fail screenshot requires an output directory\n" {
		$problems = $problems.append("a screenshot without out setup did not fail the step")
	}
	blocked = "roc-spec 1\n0\tout\ttests/fixtures/hello.txt\n"
	explicit = screenshot_command.stdin(Bytes(blocked.concat("1\tscreenshot\tblocked\n").to_utf8())).run!()?
	if explicit.status != Exited(1) or !Str.from_utf8_lossy(explicit.stdout_bytes).starts_with("@1 fail ") {
		$problems = $problems.append("a screenshot that cannot create its output directory did not fail the step")
	}
	fail_blocked = screenshot_command.stdin(Bytes(blocked.concat("0\tfailure-shot\n1\tclick\t1\tbutton\tnonexistent\n").to_utf8())).run!()?
	if fail_blocked.status != failed.status or fail_blocked.stdout_bytes != failed.stdout_bytes or !Str.from_utf8_lossy(fail_blocked.stderr_bytes).contains("warning: could not save failure screenshot:") {
		$problems = $problems.append("a failure screenshot write error changed the original failure or did not warn")
	}

	missing = in_root.args(["--spec", "."]).stdin(Bytes("roc-spec 1\n1\trequire-av-timing\n".to_utf8())).run!()?
	if missing.status != Exited(1) or Str.from_utf8_lossy(missing.stdout_bytes) != "@1 fail require-av-timing needs Grants.audio in the app's grants\n" {
		$problems = $problems.append("a spec step needing an ungranted service did not name its grant")
	}
	limit = 1_048_576
	header = "roc-spec 1\n"
	at_limit = header.concat(Str.repeat("\n", limit - header.count_utf8_bytes()))
	accepted = in_root.args(["--spec", "."]).stdin(Bytes(at_limit.to_utf8())).run!()?
	if accepted.status != Exited(0) or Str.from_utf8_lossy(accepted.stdout_bytes) != "@done\n" {
		$problems = $problems.append("a valid spec at the 1 MiB limit did not complete")
	}
	invalid = [
		{ args: ["--spec"], bytes: [], message: "the program takes no arguments or exactly --spec DIR" },
		{ args: ["--spec", ""], bytes: [], message: "the program takes no arguments or exactly --spec DIR" },
		{ args: ["--spec", ".", "--spec", "."], bytes: [], message: "the program takes no arguments or exactly --spec DIR" },
		{ args: ["--unknown"], bytes: [], message: "the program takes no arguments or exactly --spec DIR" },
		{ args: ["--spec", "missing-directory"], bytes: [], message: "could not enter the spec directory" },
		{ args: ["--spec", "."], bytes: [], message: "standard input contains no spec steps" },
		{ args: ["--spec", "."], bytes: [255], message: "spec input must be valid UTF-8" },
		{ args: ["--spec", "."], bytes: at_limit.concat("\n").to_utf8(), message: "spec input exceeds 1 MiB" },
	]
	for { args, bytes, message } in invalid {
		output = in_root.args(args.map(OsStr.from_str)).stdin(Bytes(bytes)).run!()?
		if output.status != Exited(1) or !output.stdout_bytes.is_empty() or !Str.from_utf8_lossy(output.stderr_bytes).starts_with("roc-native-macos: ${message}") {
			$problems = $problems.append("invalid spec launch did not exit 1 and report ${Str.inspect(message)}")
		}
	}
	note!(if ($problems.is_empty()) "PASS host spec stdin and exit status" else "FAIL host spec stdin and exit status")
	Ok($problems)
}

## Every build an app author can ask `roc build` for: each of
## `Repo.matrix_apps` built with every `--opt` and `--specialize` for every
## Mac target, or for this Mac's own (`Repo.matrix`), into `build/matrix/`.
## A build for a target this Mac runs (natively, or `x64v1mac` under
## Rosetta) also runs the app's specs; the others are linked only. A link
## is where a library call the catalog does not own fails. With `update`,
## an app's first build that runs rewrites its specs' dumps, and every
## later build is judged against them.
matrix! : Bool, Bool => Try(List(Str), _)
matrix! = |update, colour| {
	root = Env.cwd!()?.display()
	intel = intel!()
	# Rosetta runs x86-64 programs on Apple silicon when it is installed.
	rosetta = !intel and match Cmd.new("arch").args(["-x86_64", "/usr/bin/true"]).stdin(Null).run!() {
		Ok(output) => output.status == Exited(0)
		Err(_) => Bool.False
	}
	machine = Repo.matrix_runs({ intel, rosetta })
	builds = Repo.matrix(machine)
	native = machine.native
	Path.create_all!(Path.utf8("build/matrix"))?
	planned = Repo.matrix_apps.map(|subject| (subject, if (subject.every_target) builds else builds.keep_if(|build| build.target == native)))
	total = planned.fold(0, |sum, (_, each)| sum + each.len())
	note!("Building ${Repo.matrix_apps.len().to_str()} apps ${total.to_str()} ways")
	start = Monotonic.now!()
	var $index = 0
	var $problems = []
	for (subject, each) in planned {
		dir = "${root}/${subject.dir}"
		var $recording = update
		for build in each {
			$index = $index + 1
			flags = Repo.matrix_flags(build)
			program = "${root}/build/matrix/${Repo.matrix_name(subject.name, build)}"
			shown = "${subject.name} ${Str.join_with(flags, " ")}"
			build_start = Monotonic.now!()
			built = Cmd.new("roc").args(["build", "src/main.roc", "--output=${program}"].concat(flags).map(OsStr.from_str)).cwd(Path.utf8(dir)).stdin(Null).run!()?
			outcome = if built.status != Exited(0) {
				Err("roc build ${Str.join_with(flags, " ")} failed (${Str.inspect(built.status)}):\n${Str.from_utf8_lossy(built.stdout_bytes)}${Str.from_utf8_lossy(built.stderr_bytes)}")
			} else if build.run {
				var $failed = []
				var $recorded = Bool.False
				for spec in subject.specs {
					{ outcome: result, .. } = SpecRun.run!({ program, dir, spec, update: $recording, bounds: Judged, metrics: Bool.False, failure_shot: NoFailureShot, args: [], env: [] })?
					match result {
						Failed(problems) => {
							$failed = $failed.append("${spec}: ${Str.join_with(problems, "\n  ")}")
						}
						Updated => {
							$recorded = Bool.True
						}
						_ => {}
					}
				}
				$recording = Bool.False
				if ($failed.is_empty()) Ok(if ($recorded) "SAVE" else "PASS") else Err(Str.join_with($failed, "\n  "))
			} else {
				Ok("LINK")
			}
			label = match outcome {
				Ok(word) => word
				Err(_) => "FAIL"
			}
			note!(Repo.progress({ index: $index, total, name: shown, outcome: Repo.paint(label, colour), ms: Monotonic.elapsed!(build_start).to_millis() }))
			match outcome {
				Ok(_) => {}
				Err(problem) => {
					$problems = $problems.append("${shown}: ${problem}")
				}
			}
		}
	}
	note!("Summary: ${(total - $problems.len()).to_str()} of ${total.to_str()} builds passed in ${Repo.millis(Monotonic.elapsed!(start).to_millis())}")
	Ok($problems)
}

## Whether this is an Intel Mac.
intel! : () => Bool
intel! = || (Cmd.new("uname").args(["-m"]).capture!() ?? "").trim() == "x86_64"

## Whether `METRICS=1` asks the examples and bench stages to print what each
## spec measured, without judging it (`roc run macos test --metrics`).
measuring! : () => Bool
measuring! = || (Env.var_str!(OsStr.from_str("METRICS")) ?? "") == "1"

## The file names in a directory, or none when there is no such directory.
names_in! : Str => List(Str)
names_in! = |dir|
	if Path.is_dir!(Path.utf8(dir)) ?? Bool.False {
		(Path.list!(Path.utf8(dir)) ?? []).keep_oks(|path| Path.filename(path).map_ok(Path.display))
	} else {
		[]
	}

## One spec against the tier's program.
run_spec! : Str, Str, Repo.Tier, [Built, Update, RunMode] => Try(Try([Passed, Recorded], Str), _)
run_spec! = |dir, spec, tier, how|
	SpecCase.run!({ dir, spec, program: app_program(tier, dir, "src/main.roc").output, bounds: Spec.bounds(Repo.profile(tier)), metrics: measuring!(), how })

## Run a program with the terminal inherited; a non-zero exit is a problem.
run! : Str, List(Str) => Try(List(Str), _)
run! = |program, args| run_with!(Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)), Str.join_with([program].concat(args.take_first(4)), " "))

run_with! : Cmd.Command, Str => Try(List(Str), _)
run_with! = |command, shown| {
	note!("RUN ${shown}")
	output = command.inherit_stdio().run!()?
	match output.status {
		Exited(0) => Ok([])
		Exited(code) => Ok(["${shown} exited with ${code.to_str()}"])
		Signaled(signal) => Ok(["${shown} ended by signal ${signal.to_str()}"])
	}
}

compare_str : Str, Str -> [Before, Same, After]
compare_str = |a, b| compare_bytes(a.to_utf8(), b.to_utf8())

compare_bytes : List(U8), List(U8) -> [Before, Same, After]
compare_bytes = |a, b|
	match (a, b) {
		([], []) => Same
		([], _) => Before
		(_, []) => After
		([x, .. as xs], [y, .. as ys]) => if (x < y) Before else if (x > y) After else compare_bytes(xs, ys)
	}

note! : Str => {}
note! = |line| Stdout.line!(line) ?? {}

warn! : Str => {}
warn! = |line| Stderr.line!(line) ?? {}
