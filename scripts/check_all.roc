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
import src/HostRecord
import src/HostTestLock
import src/Icon
import src/Jobs
import src/Manual
import src/Plans
import src/Programs
import src/StarPins
import src/Stops
import src/Upstream
import src/Spec
import src/SpecCase
import src/SpecFile
import src/SmokeBuild
import src/SpecRun
import src/SpecTurns
import src/Release
import src/Files
import src/Repo
import src/TestCost

## The `check` task, the pull-request gate: `blueprint run check` runs every
## stage, and `blueprint run check -- STAGE...` the named ones, in order.
## `check -- --smoke [STAGE...]` is a quick run that builds apps in the dev
## profile and leaves out the expensive work (`Repo.smoke_omits`), and
## `check -- --bench [STAGE...]` does only the expensive work of
## `Repo.bench_stages`. Both end by naming what they did not run. Every check
## runs each time: only the compilers keep what they built. A run ends with
## each stage's time.
##
## `--update` writes what a stage records, says so, and runs no more of the
## stage than writing takes, so it is not a check: `manual` and `tool` only
## generate their files, `matrix` builds each app once, and `examples`,
## `fixtures` and `bench` run their specs to record them.
##
## A run without the `build` stage runs nothing that an earlier run built:
## `test`, `examples`, `fixtures` and `bench` bring this Mac's host up to date
## and build what they run where a smoke run keeps its programs
## (`SmokeBuild`). `--link-inputs DIR` builds against candidate linker inputs.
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
##   (`Spec.parse`), on any system, demos (`(demo …)`) included, and none has
##   an allocation bound for a build that no check makes.
## - `manual`: the chapter table, chapter headers, included chapters, task
##   examples and manual links, the rows and totals of plans/README.md, and
##   example layout, platform feature coverage and the tables of docs/examples.adoc
##   (`manual --update` only writes the index includes, those totals and tables).
## - `glue`: the committed glue in host/ is what `glue/SwiftGlue.roc`
##   generates with the `roc` on PATH (`scripts/build.roc -- glue --check`).
## - `build`: `scripts/build.roc`, with the pinned release as `roc`: the host
##   (reused when its fingerprint matches), the linker inputs and every
##   example and fixture app.
## - `tool`: `cli/Bundle.roc` and `cli/Queries.roc` match what
##   `scripts/src/Release.roc` generates (`tool --update` only writes them), the shared modules under
##   `scripts/src/` match the tool's, no spec that `init` gives to a new
##   app expects the example's name, `roc test` on the tool, and the
##   tool's variant selection tests and Checksum bundle metadata.
## - `host-tests`: plain, Thread Sanitizer and Address Sanitizer builds of the Swift host unit tests, and the tests of the Zig worker runtime.
## - `test`: `roc test` on the platform root, each fixture app and each example (its
##   `src/main.roc`, which also runs its logic package's
##   `expect`s), plus negative checks for app declarations and host behavior.
## - `star`: check and test every pure suite, then run the seeded
##   campaigns and growth checks where roc-star supports them.
## Each spec stage saves one lossless capture per test for integrity,
## work budgets and model validation. Demos have no such capture.
## - `examples`: every example's specs (`examples/<name>/tests/specs/*.scm`
##   but its demos, or
##   only the examples `EXAMPLES="counter todos"` names; `METRICS=1` prints
##   what each measured instead of judging it); `examples --update`
##   rewrites dumps and lowers allocation bounds.
##   `REFRESH_EXAMPLE_SCREENSHOTS=1` also publishes each spec's readme.png
##   into docs/images/, after checking its PNG header and backing size. Then the
##   counter's increment spec twice against one SQLite capture path, checking
##   native work on the accepted run, and the
##   counter's first spec once more through Roc's run mode, `roc
##   src/main.roc`, which links the host with the compiler's own run shim
##   against the stubs, and must pass the same.
## - `fixtures`: the specs of test apps under tests/apps/, optionally
##   selected with FIXTURES and recorded with --update.
## - `bench`: the stress benches under `bench/`. Each spec runs at the three
##   sizes in its setup and leaves a recording of each, and growth.sql judges
##   how the counts of every step grow. No time is judged.
## - `models`: simulate each Quint model at seed 1, then replay generated
##   and saved traces against the Swift host and validate these same spec captures.
## - `matrix`: every build an author can ask `roc build` for. Each of
##   `Repo.matrix_apps` (the fixtures `tests/matrix/arith` and
##   `tests/apps/workers`) built with every `--opt` (`speed`, `size`, `dev`,
##   `interpreter`) and `--specialize` for this Mac's own target, each
##   build running the app's specs, but for the builds that a known defect
##   of Roc stops, which it lists as left out, then `arith` with every `--opt` but
##   `interpreter` (which builds only for the native target) for the other
##   Mac targets, `x64v1mac` among them: linked, and run too where this Mac
##   runs them (`x64v1mac` under Rosetta, or on an Intel Mac). Its programs
##   go to `build/matrix/`. Roc's code in each may use no thread-local storage and
##   no word below the red zone, because a job can go on on another thread. `matrix --update` builds only each app's first
##   build that runs and rewrites its dumps from it.
## - `bundle`: the platform bundle from the inputs `build` made, and an
##   author's first steps against it with the app tool: `init`,
##   `build`, `test` and `star --check` the starter app
##   (`scripts/bundle.roc --prebuilt --test`).
##
## The package compiler is the `roc` on PATH, pinned by Blueprint.
main! : List(OsStr) => Try({}, _)
main! = |raw_args| {
	{ link_inputs, args } = match Repo.link_inputs(raw_args.map(OsStr.display)) {
		Ok(found) => found
		Err(NoDirectory) => {
			note!("give --link-inputs the directory of a candidate")
			return Err(Exit(2))
		}
	}
	chosen = match Repo.selection(args) {
		Ok(selection) => selection
		Err(Unknown(name)) => {
			note!("unknown stage ${name}; the stages are ${Str.join_with(Repo.stages, ", ")}")
			return Err(Exit(2))
		}
		Err(NotInTier({ stage, tier })) => {
			note!("this kind of run does not have ${stage}; its stages are ${Str.join_with(Repo.stages_of(tier), ", ")}")
			return Err(Exit(2))
		}
		Err(TwoTiers) => {
			note!("give one of --smoke and --bench, or neither to run both parts")
			return Err(Exit(2))
		}
		Err(TierUpdate) => {
			note!("--update records full runs, so give it without --smoke and --bench")
			return Err(Exit(2))
		}
	}
	if chosen.tier == Smoke {
		note!("== SMOKE RUN: a quick check, not the gate")
	} else if chosen.tier == Bench {
		note!("== BENCH RUN: the expensive checks alone, not the gate")
	}
	colour = { out: colour!(1), err: colour!(2) }
	built = chosen.stages.contains("build")
	# Whose programs the specs run.
	programs = Repo.program_tier(chosen.tier, built)
	var $problems = []
	var $recorded = []
	var $writer_ns = 0.U64
	var $judged = []
	var $kept = []
	var $rises = []
	var $measured = Bool.False
	var $spent = []
	# Whether this run has built the plain test runner.
	var $tested = Bool.False
	var $unbuilt = Bool.False
	record = chosen.stages.any(|stage| ["examples", "fixtures", "bench"].contains(stage))
	if Repo.shares_programs(chosen.stages) {
		marker = "ROC_MACOS_CAPTURE_CHECK_LOCK"
		if (Env.var_str!(OsStr.from_str(marker)) ?? "") != "1" {
			return HostTestLock.locked!("scripts/check_all.roc", raw_args, "build/observatory.lock", marker)
		}
	}
	if record {
		CaptureRun.prepare!()?
	}
	# Each kind of run is compared with the earlier one of its kind.
	profile = match chosen.tier {
		Bench => "bench"
		_ => BuildProfile.name(Repo.profile)
	}
	set = CaptureTimes.nearest!(profile) ? |message| NoSets(message)
	tree = if (record) CaptureTimes.tree!() ? |message| NoTree(message) else ""
	for stage in chosen.stages {
		note!("== ${stage}")
		start = Monotonic.now!()
		skipped = $unbuilt and Repo.needs_build(chosen.tier).contains(stage)
		attempt = match stage {
			_ if skipped => Ok(CaptureRun.none(["SKIPPED because build failed"]))
			"test" => test!(chosen.tier, built, link_inputs).map_ok(CaptureRun.none)
			"examples" => app_specs!(Examples, chosen.tier, built, link_inputs, chosen.update, colour.out)
			"fixtures" => app_specs!(Fixtures, chosen.tier, built, link_inputs, chosen.update, colour.out)
			"bench" => bench!(chosen.tier, built, link_inputs, chosen.update, colour.out)
			"models" => models!(chosen.tier, if ($tested) ["--built"] else [], if ($unbuilt) Err(BuildFailed) else Ok($recorded.map(|item| item.capture_path))).map_ok(CaptureRun.none)
			_ => run_stage!(stage, chosen.tier, link_inputs, chosen.update, colour.out).map_ok(CaptureRun.none)
		}
		# A stage that cannot run is a failed stage, and the rest still run.
		batch = match attempt {
			Ok(finished) => finished
			Err(problem) => CaptureRun.none(["could not finish: ${Str.inspect(problem)}"])
		}
		if stage == "build" {
			$unbuilt = !batch.problems.is_empty()
		}
		if stage == "host-tests" {
			$tested = batch.problems.is_empty() and host_sanitizers(chosen.tier).contains("none")
		}
		if stage == "star" and chosen.tier == Full {
			$measured = batch.problems.is_empty()
		}
		recorded = batch.ran
		$kept = $kept.concat(batch.kept)
		# A spec that failed stopped early, so its times say nothing more.
		finished = recorded.drop_if(|run| batch.problems.any(|problem| problem.contains("${run.example.split_on("/").last() ?? ""}/${run.spec}: ")))
		judged = judge_times!(programs, set, finished)?
		# Queries for individual workloads use these same recordings.
		# Diagnose an incomplete recording before querying its measurements.
		extra = if (chosen.update or judged.any(|item| !CaptureTimes.is_whole(item))) [] else check_workloads!(recorded)?
		$judged = $judged.concat(judged)
		{ sure, rises } = CaptureTimes.failures(judged, { accepted: set.accepted, update: chosen.update })
		$rises = $rises.concat(rises)
		cost = CaptureRun.costs!(recorded, if (stage == "bench") Unlimited else Limited(TestCost.spec))
		$writer_ns = $writer_ns + cost.writer_ns
		found = batch.problems.concat(cost.problems).concat(extra).concat(sure).concat(rises)
		$recorded = $recorded.concat(recorded)
		result = Repo.paint(if (skipped) "SKIPPED" else if (found.is_empty()) "passed" else "failed", colour.out)
		ms = Monotonic.elapsed!(start).to_millis()
		$spent = $spent.append({ stage, ms })
		note!("== ${stage}: ${result} in ${Repo.millis(ms)}")
		$problems = $problems.concat(found.map(|problem| "${stage}: ${problem}"))
	}
	lowered = if (chosen.update) CaptureTimes.lower!($kept, $judged)? else []
	for file in lowered {
		note!("SAVE ${file}, with lower bounds")
	}
	slack = if (chosen.update) [] else CaptureTimes.loose($kept, $judged)
	if record {
		note!("Observatory: ${$recorded.len().to_str()} specs, ${($writer_ns // 1_000_000).to_str()} ms of writer work.")
		CaptureTimes.print!(set, $judged, slack)?
		misplaced = CaptureRun.inventory!($recorded)?
		$problems = $problems.concat(misplaced)
		if $measured {
			$problems = $problems.concat(CaptureRun.allocations!($recorded)?)
		}
	}
	# `captures` keeps only a whole run.
	filtered = (Env.var_str!("EXAMPLES") ?? "") != "" or (Env.var_str!("FIXTURES") ?? "") != ""
	if record and !filtered and !chosen.update and Repo.stages_of(chosen.tier).keep_if(|stage| ["examples", "fixtures", "bench"].contains(stage)).all(|stage| chosen.stages.contains(stage)) {
		same = CaptureTimes.tree!() == Ok(tree)
		ended = if ($problems.is_empty()) Passed else if ($problems.len() == $rises.len()) Rose else Failed
		text = CaptureTimes.run_text({ profile, tree: if (same) tree else "", ended, rises: $rises, runs: $recorded })
		Path.write_utf8!(Path.utf8("build/observatory.run"), text)?
	}
	print_times!($spent)
	name = match chosen.tier {
		_ if chosen.update => "update"
		Smoke => "smoke check"
		Bench => "bench check"
		Full => "check"
	}
	if chosen.update {
		note!("\nNot a check: this run recorded with --update. Run it without --update to check.")
	}
	if chosen.tier != Full {
		note!("\nNot the gate. This run left out:\n  ${Str.join_with(Repo.not_run(chosen.tier, chosen.stages), "\n  ")}\nRun `blueprint run check` for the gate.\n")
	}
	loose = match slack.len() {
		0 => ""
		1 => ", with 1 loose bound to lower"
		count => ", with ${count.to_str()} loose bounds to lower"
	}
	if $problems.is_empty() {
		note!("${name}: ${Repo.paint("passed", colour.out)} (${Str.join_with(chosen.stages, ", ")})${loose}")
		Ok({})
	} else {
		warn!("\n${Repo.paint("Failed", colour.err)}")
		for problem in $problems {
			warn!("  ${problem}")
		}
		warn!("${name}: ${Repo.paint("failed", colour.err)} with ${$problems.len().to_str()} problems${loose}")
		Err(Exit(1))
	}
}

## Judge each recording. A spec runs again, once, only when all that fails it
## is a wait of which its recording saw too little to tell the cause. If the
## second one cannot tell either, the spec fails.
judge_times! : Repo.Tier, CaptureTimes.Kept, List(SpecCase.Recording) => Try(List(CaptureTimes.Judged), _)
judge_times! = |tier, set, runs| {
	var $all = []
	for (run, said) in runs.map2(CaptureTimes.judgements!(runs)?, |run, said| (run, said)) {
		first = CaptureTimes.judge!(set, run, said)?
		judged = if first.unsure {
			path = SpecCase.keep_first!(run, Unsure)?
			match record_again!(tier, run)? {
				Ok({}) => match CaptureTimes.judgements!([run])? {
					[again] => {
						second = CaptureTimes.judge!(set, run, again)?
						{ ..second, first: first.problems.map(|text| "${text}, in ${path}") }
					}
					_ => first
				}
				Err(problem) => { ..first, broken: ["it failed when it ran again: ${problem}"] }
			}
		} else {
			first
		}
		$all = $all.append(judged)
	}
	Ok($all)
}

record_again! : Repo.Tier, SpecCase.Recording => Try(Try({}, Str), _)
record_again! = |tier, run| {
	note!("Recording ${CaptureTimes.shown(run)} again")
	SpecCase.clear!(run.example, run.spec)?
	problems = if run.spec.contains("/config-") {
		builder_variants!(Bool.False)?.problems
	} else {
		match run_spec!(run.example, run.spec, tier, Built)? {
			Ok(_) => []
			Err(problem) => [problem]
		}
	}
	Ok(if (problems.is_empty()) Ok({}) else Err(Str.join_with(problems, "\n  ")))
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

## The host test builds of a run.
host_sanitizers : Repo.Tier -> List(Str)
host_sanitizers = |tier| match tier {
	Smoke => ["none"]
	Bench => ["thread", "address"]
	Full => ["none", "thread", "address"]
}

## Search and replay the models, and in the full gate judge its recordings
## by them. `runner` says whether this run has built the plain test runner.
models! : Repo.Tier, List(Str), Try(List(Str), [BuildFailed]) => Try(List(Str), _)
models! = |tier, runner, recordings| {
	counts = if (tier == Smoke) ["--max-samples=20", "--n-traces=10", "--max-steps=20"] else []
	replay = run!("roc-stable", ["scripts/models.roc", "--", "--seed=1"].concat(counts).concat(runner))?
	match recordings {
		_ if tier != Full => Ok(replay)
		Ok(paths) => Ok(replay.concat(run!("roc-stable", ["scripts/models.roc", "--", "check-captures", "--recorded"].concat(paths))?))
		Err(BuildFailed) => Ok(replay.append("capture validation: SKIPPED because build failed"))
	}
}

run_stage! : Str, Repo.Tier, Str, Bool, Bool => Try(List(Str), _)
run_stage! = |stage, tier, link_inputs, update, colour|
	match stage {
		"pins" => pins!()
		"engine" => {
			# A git hook sets these for this checkout. The engine's own commit
			# must be read all the same.
			listed = Cmd.new("git").args(["rev-parse", "--path-format=absolute", "--git-dir", "--git-path", "index", "--show-toplevel"].map(OsStr.from_str)).capture!()?
			match listed.trim().split_on("\n") {
				[git_dir, index, top] => {
					command = Cmd.new("roc-stable").args(["scripts/build.roc", "--", "engine", "--check"].map(OsStr.from_str))
						.env("GIT_DIR", OsStr.from_str(git_dir)).env("GIT_INDEX_FILE", OsStr.from_str(index)).env("GIT_WORK_TREE", OsStr.from_str(top))
					run_with!(command, "roc-stable scripts/build.roc -- engine --check, as in a git hook")
				}
				_ => Ok(["git did not name this checkout's directory, index and root"])
			}
		}
		"fmt" => fmt!(colour)
		"tool" => if (update) update_tool!() else tool!()
		"scripts" => scripts!()
		"specs" => specs!()
		"manual" =>
			if update {
				Ok(update_manual!()?.concat(example_tables!(Bool.True)?))
			} else {
				problems = manual!()?.concat(plans!()?).concat(example_tables!(Bool.False)?).concat(run!("python3", ["-B", "tests/tool/manual.py"])?)
				# The renderer would name the same faults again.
				if (problems.is_empty()) render_manual!() else Ok(problems)
			}
		"glue" => run!("roc-stable", ["scripts/build.roc", "--", "glue", "--check"])
		"build" => if (tier == Full) build!(link_inputs) else dev_build!(link_inputs)
		"host-tests" => {
			clear_slowest!()?
			var $problems = []
			for sanitizer in host_sanitizers(tier) {
				$problems = $problems.concat(run!("roc-stable", ["scripts/host_tests.roc", "--", "--sanitize", sanitizer])?)
			}
			if tier != Smoke {
				$problems = $problems.concat(run!("roc-stable", ["scripts/host_tests.roc", "--", "--bench"])?)
			}
			Ok($problems)
		}
		"star" => run!(
			"roc-stable",
			["scripts/star.roc", "--", "test"].concat(
				match tier {
					Smoke => ["--smoke"]
					Bench => ["--bench"]
					Full => []
				},
			),
		)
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
	# Each reads the whole checkout on one core, so they all run at once. The pin
	# walker also sees ignored files. Skip build products and local worktrees.
	policies = [
		Jobs.step("roc-policy", ["check", "--root", "."]),
		Jobs.step("roc-policy", ["check-pins", "--root", ".", "--exclude", "build/**", "--exclude", ".claude/**", "--exclude", "**/.macos/**"]),
		Jobs.step("python3", ["tests/tool/host_timings.py"]),
		Jobs.step("python3", ["tests/tool/roc_code.py"]),
	]
	var $problems = Jobs.problems!(policies.len(), policies.map(|step| { name: step.shown, steps: [step] })) ? |problem| PoliciesStopped(problem)
	for path in Repo.stray_pins {
		if Path.exists!(Path.utf8(path))? {
			$problems = $problems.append("${path} pins a compiler; only the scripts under scripts/ may")
		}
	}
	var $roots = []
	for path in tracked!(["examples", Repo.fixture_apps, Repo.matrix_fixtures, "tests/star", "tests/switch", "bench"])?.keep_if(|path| path.ends_with(".roc")) {
		$roots = $roots.append({ path, source: Path.read_utf8!(Path.utf8(path))? })
	}
	$problems = $problems.concat(
		Repo.package_pin_problems({
			main_root: Path.read_utf8!(Path.utf8("platform/main.roc"))?,
			deps: Cmd.new("roc-stable").args(["deps", "platform/main.roc"].map(OsStr.from_str)).capture!()?,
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
			source = Path.read_utf8!(Path.utf8("UPSTREAM_COMPILER_BUGS.md"))?
			$problems = $problems.concat(Upstream.problems({ source, listing, roc }))
			known = Upstream.sections(source).map(|section| section.name)
			for { name, broken, .. } in Repo.matrix_apps {
				for { bug, .. } in broken.drop_if(|build| known.contains(build.bug)) {
					$problems = $problems.append("scripts/src/Repo.roc: the matrix leaves out builds of ${name} for `${bug}`, and UPSTREAM_COMPILER_BUGS.md has no section of that name.")
				}
			}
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
	sources = tracked!(["platform", "glue", "examples", "bench", "cli", "tests/star", "tests/switch", "tests/tool", Repo.fixture_apps, Repo.matrix_fixtures])?.keep_if(|path| path.ends_with(".roc"))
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

## Write a generated file unless it is current already, and say which.
regenerate! : Str, Str => Try({}, _)
regenerate! = |path, text| {
	if Path.read_utf8!(Path.utf8(path)) == Ok(text) {
		note!("${path} is already current")
	} else {
		Path.write_utf8!(Path.utf8(path), text)?
		note!("wrote ${path}")
	}
	Ok({})
}

## `cli/Bundle.roc`, from the tracked files of the scaffolds' examples.
bundle_module! : () => Try(Str, _)
bundle_module! = || Ok(Release.development_bundle(tracked!(Release.template_dirs)?))

## Generate the tool's embedded modules, and nothing else.
update_tool! : () => Try(List(Str), _)
update_tool! = || {
	regenerate!("cli/Bundle.roc", bundle_module!()?)?
	regenerate!("cli/Queries.roc", Release.query_module(capture_schema!()?, query_sources!()?))?
	Ok([])
}

## Check the generated tool modules, the shared sources and the tool tests.
tool! : () => Try(List(Str), _)
tool! = || {
	var $problems = []
	if Path.read_utf8!(Path.utf8("cli/Bundle.roc"))? != bundle_module!()? {
		$problems = $problems.append("cli/Bundle.roc is not what scripts/src/Release.roc generates for this checkout (a file of ${Str.join_with(Release.template_dirs, " or ")} may have been added, removed or changed): run `blueprint run check -- tool --update` and review the diff")
	}
	files = tracked!(Release.template_dirs)?
	for example in Release.template_dirs {
		for path in files.keep_if(|file| file.starts_with("${example}/") and file.ends_with(".scm")) {
			match Release.names_own_app(example, Path.read_utf8!(Path.utf8(path))?) {
				Ok(line) => {
					$problems = $problems.append("${path}:${line.to_str()}: the spec expects the example's own name, but `init` gives this spec to an app with another name. Write `_` there.")
				}
				Err(NoLine) => {}
			}
		}
	}
	if Path.read_utf8!(Path.utf8("cli/Queries.roc")) != Ok(Release.query_module(capture_schema!()?, query_sources!()?)) {
		$problems = $problems.append("cli/Queries.roc differs from observatory/queries/ or the schema version in host/observe/ObserveSchema.swift: run `blueprint run check -- tool --update` and review the diff")
	}
	if Path.read_utf8!(Path.utf8("cli/HostName.roc"))? != Path.read_utf8!(Path.utf8("platform/HostName.roc"))? {
		$problems = $problems.append("cli/HostName.roc differs from platform/HostName.roc, which it must copy byte for byte: change platform/HostName.roc, then copy it over")
	}
	for name in Repo.shared_modules {
		if Path.read_utf8!(Path.utf8("cli/${name}"))? != Path.read_utf8!(Path.utf8("scripts/src/${name}"))? {
			$problems = $problems.append("scripts/src/${name} differs from cli/${name}, which it must copy byte for byte: change cli/${name}, then copy it over")
		}
	}
	$problems = $problems.concat(run!("roc", ["test", "cli/main.roc"])?)
	launcher = "build/tool-tests/macos"
	unbuilt = Programs.build!("roc", 1, [{ entry: "cli/main.roc", output: launcher, flags: BuildProfile.flags(Dev) }]) ? |problem| BuildFailed(problem)
	if !unbuilt.is_empty() {
		return Ok($problems.concat(unbuilt))
	}
	# Every test in this folder takes the compiled tool as its argument.
	launched = tracked!(["tests/tool/launcher"])?.keep_if(|path| path.ends_with(".py"))
	if launched.is_empty() {
		return Ok($problems.append("tests/tool/launcher/ holds no test of the compiled tool."))
	}
	for path in launched {
		$problems = $problems.concat(run!("python3", [path, launcher])?)
	}
	Ok($problems)
}

## The version the recorder writes into a capture. The tool reads no other.
capture_schema! : () => Try(Str, _)
capture_schema! = || {
	path = "host/observe/ObserveSchema.swift"
	marker = "    static let version = \""
	line = Path.read_utf8!(Path.utf8(path))?.split_on("\n").find_first(|text| text.starts_with(marker))
	match line {
		Ok(text) => Ok(text.drop_prefix(marker).drop_suffix("\""))
		Err(_) => Err(Failed("${path} names no schema version"))
	}
}

query_sources! : () => Try(List({ filename : Str, sql : Str }), _)
query_sources! = || {
	var $files = []
	for path in tracked!(["observatory/queries"])?.keep_if(|path| path.ends_with(".sql")) {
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
				parsed = Spec.parse(source)
				for step in parsed.map_ok(|spec| spec.steps) ?? [] {
					match step.op {
						ExpectAllocationsAtMost({ speed: AtMost(_, pos), .. }) | ExpectAllocatedBytesAtMost({ speed: AtMost(_, pos), .. }) => {
							$problems = $problems.append("${path}:${pos.line.to_str()}: no check runs this spec in a speed build, so nothing judges this bound. Write `:dev N` with what a dev build measured.")
						}
						_ => {}
					}
				}
				for { fix, pos, .. } in parsed.map_ok(|spec| spec.limits) ?? [] {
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
## AsciiDoc it accepts and how much fits in a PDF.
render_manual! : () => Try(List(Str), _)
render_manual! = || run!("python3", ["-I", "scripts/docs.py", "--output-directory", "build/manual"])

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

## Write the totals of plans/README.md from its rows, and the chapter includes
## of `docs/index.adoc` from the chapter table and the chapters present. Without the table or the marker there is nothing
## to write, and the check says why.
update_manual! : () => Try(List(Str), _)
update_manual! = || {
	plans = Path.utf8(Plans.readme)
	if Path.exists!(plans)? {
		regenerate!(Plans.readme, Plans.update(Path.read_utf8!(plans)?))?
	}
	paths = tracked!([])?.keep_if(Manual.is_chapter)
	var $present = []
	for path in paths {
		if Path.exists!(Path.utf8(path))? {
			$present = $present.append(path)
		}
	}
	table = Manual.read_table(Path.read_utf8!(Path.utf8("docs/conventions.adoc"))?)
	if !table.problems.is_empty() {
		return Ok(table.problems)
	}
	index = Path.read_utf8!(Path.utf8("docs/index.adoc"))?
	match Manual.update_index(table.rows, { present: $present, index }) {
		Err(MissingIncludesMarker) => manual!()
		Ok(generated) => {
			regenerate!("docs/index.adoc", generated)?
			Ok([])
		}
	}
}

## Check the list of planned work against the plan files. When the last plan
## has landed there is no list.
plans! : () => Try(List(Str), _)
plans! = || {
	files = Files.sources!(["plans"]) ? |problem| NoList(problem)
	if files.is_empty() {
		return Ok([])
	}
	text = Path.read_utf8!(Path.utf8(Plans.readme)) ? |_| NoList("${Plans.readme} is missing or is not UTF-8.")
	Ok(Plans.check({ text, files: files.keep_if(|path| path.ends_with(".md")) }))
}

## Check the manual using repository text and the same view of files as fmt.
manual! : () => Try(List(Str), _)
manual! = || {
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
	Ok(Manual.check({ files: $files, evidence, stages: Repo.stages, tracked_specs: $tracked_specs }))
}

build! : Str => Try(List(Str), _)
build! = |link_inputs| run_with!(Cmd.new("roc-stable").args(["scripts/build.roc", "--"].concat(Repo.link_args(link_inputs)).map(OsStr.from_str)).env("ROC", "roc"), "scripts/build.roc")

## The platform and every app in the dev profile, without the bundles.
dev_build! : Str => Try(List(Str), _)
dev_build! = |link_inputs| {
	problems = SmokeBuild.apps!(link_inputs, apps!()?.map(|(parent, found)| { dir: "${parent}/${found.name}", entry: found.entry }))?
	clear_leftovers!()?
	Ok(problems)
}

## Remove the programs of apps and stops that the checkout no longer has.
## Every other program is an input of a later smoke run.
clear_leftovers! : () => Try({}, _)
clear_leftovers! = || {
	stops = Stops.programs(Smoke).map(|stop| stop.output)
	for file in Files.generated!("build/smoke") ? |problem| NoList(problem) {
		match smoke_file(file, stops) {
			ProgramOf(source) => if !(Path.is_file!(Path.utf8(source)) ?? Bool.False) {
				Path.delete!(Path.utf8(file))?
			}
			Leftover => Path.delete!(Path.utf8(file))?
			Wanted | Elsewhere => {}
		}
	}
	Ok({})
}

## What a listed file is. Only one plainly below `build/smoke/` can be a
## leftover: a name that holds a line break is listed as two other paths.
smoke_file : Str, List(Str) -> [Wanted, ProgramOf(Str), Leftover, Elsewhere]
smoke_file = |file, stops| {
	parts = file.split_on("/")
	if !file.starts_with("build/smoke/") or parts.any(|part| ["", ".", ".."].contains(part)) {
		return Elsewhere
	}
	own = Repo.app_program(Smoke, Str.join_with(parts.drop_first(2).drop_last(1), "/"), "src/main.roc")
	if (stops.contains(file)) Wanted else if (own.output == file) ProgramOf(own.entry) else Leftover
}

expect {
	stops = ["build/smoke/stop-grid"]
	own = Repo.app_program(Smoke, "examples/counter", "src/main.roc")
	smoke_file("build/smoke/stop-grid", stops) == Wanted
		and smoke_file(own.output, stops) == ProgramOf(own.entry)
		and smoke_file("build/smoke/examples/counter/old-name", stops) == Leftover
		and ["examples/counter/src/main.roc", "build/smoke/../host.a", "build/smoke//x", "/etc/hosts", "build/smokes/x", ""].all(|file| smoke_file(file, stops) == Elsewhere)
}

apps! : () => Try(List((Str, { name : Str, entry : Str })), _)
apps! = || {
	fixtures = Release.fixtures(tracked!([Repo.fixture_apps])?)
	Ok(examples_found!()?.map(|app_entry| ("examples", app_entry)).concat(fixtures.map(|app_entry| (Repo.fixture_apps, app_entry))))
}

programs! : List(Programs.Program) => Try(List(Str), _)
programs! = |wanted| Programs.apps!("roc", Jobs.machine!().heavy, wanted).map_err(|problem| BuildFailed(problem))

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
	for script in tracked!(["scripts/*.roc"])?.drop_if(|path| path.starts_with("scripts/src/")) {
		$problems = $problems.concat(run!("roc-stable", ["test", script])?)
	}
	$problems = $problems.concat(CaptureFixtures.run!(capture_schema!()?)?).concat(SpecTurns.run!()?)
	$problems = $problems.concat(HostRecord.check!("build/host-record-check") ? |problem| BuildFailed(problem))
	$problems = $problems.concat(run!("python3", ["tests/release/archive_inventory.py"])?)
	$problems = $problems.concat(grant_entry_points!()?)
	var $maps = []
	for path in tracked!(["host"])?.keep_if(HostModules.is_module_map) {
		$maps = $maps.append({ path, source: Path.read_utf8!(Path.utf8(path))? })
	}
	Ok($problems.concat(HostModules.module_map_problems(HostModules.clang, $maps)))
}

## A smoke run's sign that a service is about to be linked into every app:
## who names the entry points that platform/main.roc grants them through.
grant_entry_points! : () => Try(List(Str), _)
grant_entry_points! = || {
	named = Cmd.new("git").args(["grep", "-n", HostModules.grant_prefix, "--", "host", ":!host/tests", ":!host/roc_swift_abi.h"].map(OsStr.from_str)).stdin(Null).run!()?
	if named.status != Exited(0) {
		return Ok(["git grep found no ${HostModules.grant_prefix} under host/: ${Str.from_utf8_lossy(named.stderr_bytes)}"])
	}
	main = Path.read_utf8!(Path.utf8("platform/main.roc"))?
	Ok(HostModules.grant_problems(HostModules.host, main, Str.from_utf8_lossy(named.stdout_bytes)))
}

test! : Repo.Tier, Bool, Str => Try(List(Str), _)
test! = |tier, built, link_inputs| {
	if !built {
		# The stops build their own programs, and link them with this host.
		unbuilt = SmokeBuild.apps!(link_inputs, [])?
		if !unbuilt.is_empty() {
			return Ok(unbuilt)
		}
	}
	declared = { name: "platform", steps: [Jobs.roc_test("platform/main.roc")] }
	var $problems = Jobs.problems!(1, [declared]) ? |problem| TestsStopped(problem)
	$problems = $problems.concat(declaration_checks!(Repo.program_tier(tier, built))?)
	var $tests = []
	var $selections = []
	for (parent, app_entry) in apps!()? {
		dir = "${parent}/${app_entry.name}"
		path = "${dir}/${app_entry.entry}"
		$selections = $selections.append(VariantFiles.select_in!(dir, TestCmd, DefaultVariant)?)
		$tests = $tests.append({ name: path, steps: [Jobs.roc_test(path)] })
	}
	failed = Jobs.problems!(Jobs.machine!().light, $tests) ? |problem| TestsStopped(problem)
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
	# Cases that drive an app's own entry use the program the build stage made.
	for fixture in Stops.fixtures {
		selection = VariantFiles.select_in!("${Repo.fixture_apps}/${fixture}", BuildCmd, DefaultVariant)?
		VariantFiles.verify!(selection)?
	}
	Ok($problems.concat(Stops.run!(tier) ? |problem| StopsStopped(problem)))
}

## An app's program as an author ships it, for a check that judges what ships.
## A dev program keeps all of the host, whatever the app grants.
shipped! : Str => Try({ program : Str, problems : List(Str) }, _)
shipped! = |dir| {
	selection = VariantFiles.select_in!(dir, BuildCmd, DefaultVariant)?
	program = "build/shipped/${dir}/${Repo.app_binary(dir.split_on("/").last() ?? "")}"
	problems = programs!([{ entry: "${dir}/src/main.roc", output: program, flags: BuildProfile.flags(Speed) }])?
	VariantFiles.verify!(selection)?
	Ok({ program, problems })
}

## Counter grants no optional services. Inspect the program it ships as, so
## an accidental reference from any always-linked file fails the gate.
check_counter_symbols! : () => Try(List(Str), _)
check_counter_symbols! = || {
	made = shipped!("examples/counter")?
	if !made.problems.is_empty() {
		return Ok(made.problems)
	}
	output = Cmd.new("nm").args(["-U", "-j", made.program].map(OsStr.from_str)).stdin(Null).run!()?
	if output.status != Exited(0) {
		return Ok(["nm failed inspecting Counter: ${Str.from_utf8_lossy(output.stderr_bytes)}"])
	}
	Ok(HostModules.service_problems(HostModules.host, "Counter", Str.from_utf8_lossy(output.stdout_bytes).split_on("\n")))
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
	# A query can break while every capture stays good.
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
	# Hovers and their timers fill all three, whichever size ran.
	for run in runs.keep_if(|run| run.example == "bench/app" and SpecFile.source_file(run.spec) == "tests/specs/grid.scm").take_first(1) {
		work_queries!(run.capture_path)?
	}
	if runs.any(|run| run.example == "bench/waits") {
		$problems = $problems.concat(capture_waits_work!(cwd)?).concat(capture_held_memory!(cwd)?)
	}
	Ok($problems)
}

## The benches under `bench/`: build each one, then run its specs. A spec
## with `sizes` runs once at each, and the tool judges how its counts grow
## from one recording to the next.
bench! : Repo.Tier, Bool, Str, Bool, Bool => Try(CaptureRun.Stage, _)
bench! = |tier, built, link_inputs, update, colour| {
	dirs = tracked!(["bench"])?.keep_if(|path| path.ends_with("/src/main.roc")).map(|path| path.drop_suffix("/src/main.roc"))
	root = Env.cwd!().map_ok(|cwd| cwd.display()) ?? "."
	place = Repo.program_tier(tier, built)
	# No `build` stage makes the benches, only what they link.
	unbuilt = if built {
		programs!(dirs.map(|dir| Repo.app_program(place, dir, "src/main.roc")))?
	} else {
		SmokeBuild.apps!(link_inputs, dirs.map(|dir| { dir, entry: "src/main.roc" }))?
	}
	if !unbuilt.is_empty() {
		return Ok(CaptureRun.none(unbuilt))
	}
	names! = |dir| SpecFile.names(names_in!("${dir}/${Repo.specs}")).map(|file| "${Repo.specs}/${file}")
	var $specs = []
	for dir in dirs {
		$specs = $specs.concat(SpecRun.tests!(dir, names!(dir)).map(|spec| { dir, spec }))
	}
	var $problems = []
	metrics = measuring!()
	runs = $specs.map(|{ dir, spec }| spec_case(dir, spec, place, if (update) Update else Built, metrics))
	done = SpecCase.run_all!(Jobs.machine!().light, runs, colour)?
	$problems = done.problems
	if tier == Full and !update {
		$problems = $problems.concat(check_sentry!(place, "bench/app", "sentry/wasteful", Bool.True)?)
		$problems = $problems.concat(allocation_rates!(place)?)
		made = built_app!(place, "bench/app")?
		timings = made.env.append(Spec.no_printers).fold(Cmd.new("python3").args(["tests/tool/host_timings.py", "--bench", made.program].map(OsStr.from_str)), |command, (name, value)| command.env(OsStr.from_str(name), OsStr.from_str(value)))
		$problems = $problems.concat(run_with!(timings, "python3 tests/tool/host_timings.py --bench")?)
	}
	Ok({ problems: $problems, ran: $specs.map(|{ dir, spec }| SpecCase.metadata(root, dir, spec)), kept: done.kept })
}

## Eight jobs, each on a worker of its own, at each rate the recorder can
## sample allocations. The default rate must lose nothing and estimate the
## live heap within a tenth, and a lossless recording of every call must
## hold every call.
allocation_rates! : Repo.Tier => Try(List(Str), _)
allocation_rates! = |place| {
	root = Env.cwd!()?.display()
	dir = "${root}/bench/app"
	made = built_app!(place, "bench/app")?
	jobs = "WITH jobs AS (SELECT j.id, j.thread_id, a.allocs+a.reallocs+a.frees AS calls, a.allocs, a.frees, a.allocated_bytes-a.released_bytes AS live FROM worker_jobs AS j JOIN alloc_totals AS a ON a.thread_id=j.thread_id AND a.turn_id=j.id WHERE j.task='bench/app/churn' AND j.outcome='ok')"
	churned = "(SELECT COUNT(DISTINCT thread_id)=8 AND MIN(allocs)>=500 AND MIN(frees)>=500 FROM jobs) AND EXISTS (SELECT 1 FROM allocations)"
	estimated = "(SELECT SUM(a.weight*a.bytes-a.prior_weight*COALESCE(a.prior_bytes,0)) FROM jobs AS j JOIN allocations AS a ON a.thread_id=j.thread_id AND a.turn_id=j.id)"
	cases = [
		{ detail: "full", rate: "64", holds: "NOT EXISTS (SELECT 1 FROM gaps) AND ${estimated} BETWEEN 0.9*(SELECT SUM(live) FROM jobs) AND 1.1*(SELECT SUM(live) FROM jobs)" },
		{ detail: "full,sample=1", rate: "1", holds: "1" },
		{ detail: "full,lossless,sample=1", rate: "1", holds: "NOT EXISTS (SELECT 1 FROM jobs AS j WHERE j.calls<>(SELECT COUNT(*) FROM allocations AS a WHERE a.thread_id=j.thread_id AND a.turn_id=j.id))" },
	]
	var $problems = []
	for { detail, rate, holds } in cases {
		path = "${root}/build/jobs-allocations-${Random.seed_u64!()?.to_str()}.db"
		run = SpecRun.run!({ program: made.program, dir, spec: "tests/specs/jobs@8.scm", update: Bool.False, bounds: Judged, metrics: Bool.False, failure_shot: NoFailureShot, args: [], env: made.env.append(("ROC_HOST_OBSERVE", "${detail},to=${path}")) })?
		read = allocation_query!(path, "${jobs} SELECT ${churned}, ${holds}, (SELECT value FROM metadata WHERE key='alloc_sample_rate');")?
		if run.outcome == Passed and read == "1|1|${rate}\n" {
			allocation_pass!(path, "eight jobs recorded their allocations with ${detail}")?
		} else {
			$problems = $problems.append("the jobs' allocations did not add up with ${detail} in ${path}: ${Str.inspect(run.outcome)}, ${Str.inspect(read)}")
		}
	}
	Ok($problems)
}

## The examples: every directory under `examples/` with a `src/main.roc`,
## and that entry.
examples_found! : () => Try(List({ name : Str, entry : Str }), _)
examples_found! = || Ok(Release.examples(tracked!(["examples"])?))

## Check the layout of every example and what of the platform they use, and check or
## write the tables that the manual has of it. This reads source only.
example_tables! : Bool => Try(List(Str), _)
example_tables! = |update| {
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
		return Ok($problems)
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
		Err(problem) => return Ok([problem])
	}
	if update {
		regenerate!("docs/examples.adoc", rendered_table)?
	} else if rendered_table != manual {
		return Ok(["Update the generated example tables with `blueprint run check -- manual --update`."])
	}
	Ok([])
}

## The same driver and recording rules apply to shipped examples and
## checkout-only fixtures. Only the counter also exercises Roc run mode.
app_specs! : [Examples, Fixtures], Repo.Tier, Bool, Str, Bool, Bool => Try(CaptureRun.Stage, _)
app_specs! = |kind, tier, built, link_inputs, update, colour| {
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
	selected = apps.keep_if(|found| only.is_empty() or only.contains(found.name))
	if !built {
		unbuilt = SmokeBuild.apps!(link_inputs, selected.map(|found| { dir: "${parent}/${found.name}", entry: found.entry }))?
		if !unbuilt.is_empty() {
			return Ok(CaptureRun.none(unbuilt))
		}
	}
	place = Repo.program_tier(tier, built)
	cwd = Env.cwd!()?.display()
	var $cases = []
	var $problems = []
	var $ran = []
	for example in selected.map(|found| found.name) {
		dir = "${parent}/${example}"
		specs = SpecRun.tests!(dir, SpecFile.names(names_in!("${dir}/${Repo.specs}")).map(|file| "${Repo.specs}/${file}")).map(|name| { example, name, parent })
		if specs.is_empty() {
			$problems = $problems.append("Add a test spec under ${dir}/${Repo.specs}/ before running this app in the gate.")
		}
		$cases = $cases.concat(specs.drop_if(|case| case.example == "builders" and case.name == "tests/specs/config-release.scm"))
	}
	note!("Running ${$cases.len().to_str()} specs${if (update) ", rewriting their dumps and allocation bounds" else ""}")
	metrics = measuring!()
	runs = $cases.map(|{ example, name, .. }| spec_case("${parent}/${example}", name, place, if (update) Update else Built, metrics))
	$ran = runs.map(|{ dir, spec, .. }| SpecCase.metadata(cwd, dir, spec))
	done = SpecCase.run_all!(Jobs.machine!().light, runs, colour)?
	$problems = $problems.concat(done.problems)
	# Roc's run mode, which `roc build` never exercises: a run shim import
	# the stubs lack fails this link.
	if kind == Examples and tier == Full and !update and (only.is_empty() or only.contains("counter")) {
		$problems = $problems.concat(check_counter_symbols!()?)
		$problems = $problems.concat(capture_counter!(place)?)
		$problems = $problems.concat(check_sentry!(place, "examples/counter", "increment", Bool.False)?)
		$problems = $problems.concat(capture_counter_allocations!(place)?)
		$problems = $problems.concat(run!("python3", ["tests/tool/counter_demo.py"])?)
		match $cases.find_first(|case| case.example == "counter") {
			Ok(spec) => {
				$problems = $problems.concat(run_mode!("examples/counter", spec.name, place)?)
			}
			Err(_) => {
				$problems = $problems.append("the counter has no spec to run through `roc src/main.roc`")
			}
		}
	}
	if kind == Examples and tier == Full and !update and (only.is_empty() or only.contains("media-player")) {
		root = Env.cwd!()?.display()
		dir = "${root}/examples/media-player"
		made = built_app!(place, "examples/media-player")?
		skipped = command!(made).cwd(Path.utf8(dir)).timeout(Duration.seconds(10)).args(["--spec", "."]).env("ROC_AV_TIMING", "0").stdin(Bytes("roc-spec 1\n1\trequire-av-timing\n".to_utf8())).run!()?
		if skipped.status != Exited(0) or Str.from_utf8_lossy(skipped.stdout_bytes) != "@1 skip ROC_AV_TIMING is not 1\n@done\n" {
			$problems = $problems.append("a skipped spec did not flush @1 skip and @done and exit 0")
		}
	}
	if kind == Fixtures and !update and names.contains("files") and (only.is_empty() or only.contains("files")) {
		$problems = $problems.concat(spec_stdin!(place)?)
	}
	if kind == Fixtures and tier == Full and !update and names.contains("surface") and (only.is_empty() or only.contains("surface")) {
		$problems = $problems.concat(capture_surface_frames!(place)?)
	}
	# Run mode generates Roc's code in memory, so a stop finds it another way.
	if kind == Fixtures and !update and names.contains("worker-waits") and (only.is_empty() or only.contains("worker-waits")) {
		$problems = $problems.concat(run_mode!("${Repo.fixture_apps}/worker-waits", "tests/specs/endless.scm", place)?)
		# The full gate judges the program an author ships.
		dir = "${Repo.fixture_apps}/worker-waits"
		judged = if tier == Full {
			shipped!(dir)?
		} else {
			{ program: Repo.app_program(place, dir, "src/main.roc").output, problems: [] }
		}
		$problems = $problems.concat(if (judged.problems.is_empty()) check_code_sections!(judged.program)? else judged.problems)
	}
	# The bare program must have the same menu name through both spec runners.
	if kind == Fixtures and !update and names.contains("menus") and (only.is_empty() or only.contains("menus")) {
		dir = Path.utf8("${Repo.fixture_apps}/menus")
		command = Cmd.new("roc").cwd(dir).args(["${cwd}/cli/main.roc", "test", "--skip-expects", "menu-bar"].map(OsStr.from_str))
		$problems = $problems.concat(run_with!(command, "roc run macos test menu-bar")?)
	}
	if kind == Fixtures and (only.is_empty() or only.contains("builders")) {
		checked = builder_variants!(update)?
		$problems = $problems.concat(checked.problems)
		$ran = $ran.concat(checked.ran)
	}
	Ok({ problems: $problems, ran: $ran, kept: done.kept })
}

## Run the same measured Counter spec as the tool. Its first metric follows
## the first click and uses the mark immediately before it.
## The fixture drives the clock, so this requires neither a display refresh
## nor a Metal device. An explicit Metal request can fall back to Core Graphics.
capture_surface_frames! : Repo.Tier => Try(List(Str), _)
capture_surface_frames! = |place| {
	root = Env.cwd!()?.display()
	dir = "${root}/tests/apps/surface"
	made = built_app!(place, "tests/apps/surface")?
	query = Path.read_utf8!(Path.utf8("observatory/queries/frames.sql"))?
	for name in ["bands", "bands-metal"] {
		spec = "tests/specs/${name}.scm"
		nonce = Random.seed_u64!()?.to_str()
		path = "${root}/build/${name}-frames-${nonce}.db"
		env = made.env.concat([("ROC_HOST_OBSERVE", "standard,lossless,to=${path}"), ("ROC_SURFACE_RENDERER", "cg")])
		run = SpecRun.run!({ program: made.program, dir, spec, update: Bool.False, bounds: Judged, metrics: Bool.False, failure_shot: NoFailureShot, args: [], env })?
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

capture_counter_allocations! : Repo.Tier => Try(List(Str), _)
capture_counter_allocations! = |place| {
	capture = allocation_capture!(place, "examples/counter", "work", Bool.True, [("ROC_POISON", "1")])?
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
			"SELECT EXISTS(SELECT 1 FROM thread_samples AS s JOIN threads AS t ON s.thread_id=t.id WHERE t.name GLOB 'roc-worker-*' GROUP BY t.id HAVING COUNT(*)>=2 AND MAX(s.user_ns+s.kernel_ns)>MIN(s.user_ns+s.kernel_ns));",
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

## Compare the recordings of bench/waits at its sizes (bench/waits/README.adoc).
capture_waits_work! : Str => Try(List(Str), _)
capture_waits_work! = |root| {
	var $problems = []
	for { name, runs } in [
		{ name: "waits", runs: [16, 64, 256] },
		{ name: "holds", runs: [16, 64, 256] },
		{ name: "stops", runs: [8, 32, 128] },
	] {
		var $found = []
		for jobs in runs {
			shown = "bench/waits ${name}-${jobs.to_str()}"
			path = SpecCase.metadata(root, "bench/waits", "tests/specs/${name}-${jobs.to_str()}.scm").capture_path
			sql = Str.join_with(
				[
					"SELECT (SELECT COUNT(DISTINCT thread_id) FROM spans WHERE span='roc-work'),",
					"(SELECT SUM(stop_tries) FROM worker_jobs WHERE cancel_requested_ns IS NOT NULL),",
					"(SELECT COALESCE(SUM(stop_tries), 0) FROM worker_jobs WHERE task='bench/waits/endless'),",
					# The first try comes 1 ms after the stop at the earliest, and
					# the others 10 ms apart (host/zig/src/timers.zig). A job that
					# waited may have one more, on its way to a thread.
					"(SELECT COUNT(*) FROM worker_jobs WHERE cancel_requested_ns IS NOT NULL AND stop_tries > (cancel_done_ns - cancel_requested_ns + 9000000) / 10000000 + (task<>'bench/waits/endless')),",
					"(SELECT SUM(alloc_calls) FROM turns), (SELECT SUM(command_bytes) FROM turns),",
					"(SELECT SUM(alloc_bytes) / COUNT(*) FROM turns WHERE kind='effect-answer'),",
					"(SELECT group_concat(DISTINCT alloc_calls || ' allocations, ' || alloc_bytes || ' bytes, ' || waits || ' waits') FROM worker_jobs WHERE outcome='ok' AND task='bench/waits/nap');",
				],
				" ",
			)
			read = allocation_query!(path, sql)?
			match read.trim().split_on("|") {
				[threads, tries, signals, hurried, allocations, command_bytes, answer_bytes, job] => {
					run = {
						jobs,
						job,
						signals: U64.from_str(signals) ?? 0,
						allocations: U64.from_str(allocations) ?? 0,
						command_bytes: U64.from_str(command_bytes) ?? 0,
						answer_bytes: U64.from_str(answer_bytes) ?? 0,
					}
					if hurried != "0" {
						$problems = $problems.append("${shown}: ${hurried} stops tried to interrupt their jobs more often than the time they took allows")
					}
					# Only a signal ends a job that computes, and an eighth of the
					# jobs of `stops` do.
					computing = if (name == "stops") jobs // 8 else 0
					if run.signals < computing {
						$problems = $problems.append("${shown}: ${signals} signals stopped ${computing.to_str()} jobs that compute")
					}
					if !job.ends_with(" 4 waits") or job.contains(" waits,") {
						$problems = $problems.append("${shown}: equal jobs did not do equal work: ${job}")
					}
					note!("${shown}: ${threads} threads, ${tries} tries to stop, ${signals} of them for jobs that compute, ${allocations} allocations and ${command_bytes} command bytes of the page, ${answer_bytes} bytes for each answer; a job: ${job}")
					$found = $found.append(run)
				}
				_ => return Ok(["${shown} did not record its jobs in ${path}: ${Str.inspect(read)}"])
			}
		}
		match $found {
			[small, medium, large] => {
				if small.job != medium.job or medium.job != large.job {
					$problems = $problems.append("bench/waits ${name}: a job's work depends on how many there are: ${small.job}; ${medium.job}; ${large.job}")
				}
				# No answer may copy what the engine holds for every request. It
				# copies the path to its own request in an index, which gets two
				# steps longer when four times as many wait.
				if medium.answer_bytes > small.answer_bytes + 256 or large.answer_bytes > medium.answer_bytes + 256 {
					$problems = $problems.append("bench/waits ${name}: an answer allocates more the more jobs wait: ${small.answer_bytes.to_str()}, ${medium.answer_bytes.to_str()}, ${large.answer_bytes.to_str()} bytes")
				}
				for { what, a, b, c } in [
					{ what: "allocations", a: small.allocations, b: medium.allocations, c: large.allocations },
					{ what: "command bytes", a: small.command_bytes, b: medium.command_bytes, c: large.command_bytes },
				] {
					# What each added job costs may rise by 15%.
					first = (b.max(a) - a) * (large.jobs - medium.jobs)
					second = (c.max(b) - b) * (medium.jobs - small.jobs)
					if 100 * second > 115 * first + 100 * (large.jobs - medium.jobs) * 8 {
						$problems = $problems.append("bench/waits ${name}: the page's ${what} grow faster than the jobs: ${a.to_str()}, ${b.to_str()}, ${c.to_str()}")
					}
				}
			}
			_ => {}
		}
	}
	Ok($problems)
}

## No start takes a task above the pool's limit, so the jobs of bench/waits that read at
## once, or that compute with a list, hold one for each place, however many there are. A
## job that computes tells the recorder of its memory only as it ends, so this adds the
## peaks of the jobs that were there at the same time.
capture_held_memory! : Str => Try(List(Str), _)
capture_held_memory! = |root| {
	var $problems = []
	for { name, task, what } in [{ name: "reads", task: "read", what: "read" }, { name: "keeps", task: "keep", what: "keep a list" }] {
		var $peaks = []
		for jobs in ["16", "64", "256"] {
			path = SpecCase.metadata(root, "bench/waits", "tests/specs/${name}-${jobs}.scm").capture_path
			held = allocation_query!(
				path,
				"SELECT COALESCE(MAX(held), 0) FROM (SELECT (SELECT SUM(b.peak_bytes) FROM worker_jobs AS b WHERE b.task=a.task AND b.started_ns<=a.started_ns AND b.ended_ns>a.started_ns) AS held FROM worker_jobs AS a WHERE a.task='bench/waits/${task}' AND a.started_ns IS NOT NULL);",
			)?
			match U64.from_str(held.trim()) {
				Ok(bytes) if bytes > 0 => {
					$peaks = $peaks.append(bytes)
				}
				_ => return Ok(["bench/waits ${name}-${jobs} did not record the memory of its jobs in ${path}: ${Str.inspect(held)}"])
			}
		}
		shown = Str.join_with($peaks.map(U64.to_str), ", ")
		note!("bench/waits ${name}: at most ${shown} bytes held at once by 16, 64 and 256 jobs")
		least = $peaks.first() ?? 0
		if $peaks.any(|peak| 2 * peak > 3 * least) {
			$problems = $problems.append("bench/waits ${name}: the memory held at once grows with the jobs that ${what}: ${shown} bytes")
		}
	}
	Ok($problems)
}

## A stop takes `__TEXT,__text` of an optimized app for Roc's code
## (docs/architecture-services.adoc, "Stopping a job"), so nothing of the host
## may be linked there.
check_code_sections! : Str => Try(List(Str), _)
check_code_sections! = |program| {
	lines! = |args| {
		output = Cmd.new("nm").args(args.map(OsStr.from_str)).stdin(Null).run!()?
		Ok(Str.from_utf8_lossy(output.stdout_bytes).split_on("\n"))
	}
	target = if (intel!()) "x64mac" else "arm64mac"
	host = Set.from_list(lines!(["-gUj", "platform/targets/${target}/libhost.a"])?)
	var $apart = 0
	var $mixed = []
	for line in lines!(["-mU", program])? {
		symbol = line.split_on(" ").last() ?? ""
		if host.contains(symbol) {
			if line.contains("(__TEXT,__host)") {
				$apart = $apart + 1
			} else if line.contains("(__TEXT,__text)") {
				$mixed = $mixed.append(symbol)
			}
		}
	}
	if $apart == 0 {
		Ok(["${program} shows no host code in __TEXT,__host"])
	} else if $mixed.is_empty() {
		Ok([])
	} else {
		Ok(["${program} has host code beside Roc's, so a stop could jump out of it: ${Str.join_with($mixed.take_first(5), ", ")}"])
	}
}

allocation_capture! : Repo.Tier, Str, Str, Bool, List((Str, Str)) => Try({ path : Str, outcome : SpecRun.Outcome }, _)
allocation_capture! = |place, app_path, name, metrics, env| {
	root = Env.cwd!()?.display()
	dir = "${root}/${app_path}"
	made = built_app!(place, app_path)?
	nonce = Random.seed_u64!()?.to_str()
	path = "${root}/build/${name}-allocations-${nonce}.db"
	spec = "tests/specs/${name}.scm"
	run = SpecRun.run!({ program: made.program, dir, spec, update: Bool.False, bounds: Judged, metrics, failure_shot: NoFailureShot, args: [], env: env.concat(made.env).append(("ROC_HOST_OBSERVE", "summary,lossless,to=${path}")) })?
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
check_sentry! : Repo.Tier, Str, Str, Bool => Try(List(Str), _)
check_sentry! = |place, app_path, spec, expensive| {
	root = Env.cwd!()?.display()
	dir = "${root}/${app_path}"
	made = built_app!(place, app_path)?
	program = Repo.app_binary(app_path.split_on("/").last() ?? "")
	text = Path.read_utf8!(Path.utf8("${dir}/tests/specs/${spec}.scm"))?
	steps = match Spec.parse(text) {
		Ok(parsed) => Spec.lower(parsed)
		Err(error) => return Ok(["could not parse ${spec} for the sentry: ${error.message}"])
	}
	nonce = Random.seed_u64!()?.to_str()
	work = Path.utf8("${root}/build/sentry-${nonce}")
	Path.create_all!(work)?
	run = command!(made).cwd(work).args(["--spec", dir].map(OsStr.from_str)).timeout(Duration.seconds(20)).stdin(Bytes(steps.to_utf8()))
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
			"SELECT COUNT(*) FROM findings WHERE kind!='per-node';",
			"PRAGMA foreign_key_check;",
		],
		"\n",
	)
	count = if (expensive) "1" else "0"
	read = allocation_query!(path, sql)?
	if read != "complete\n${count}\n${count}\n0\n" {
		return Ok(["unexpected budget findings for ${program} in ${path}: ${Str.inspect(read)}"])
	}
	Path.delete_all!(work)?
	note!("PASS ${program} recorded ${count} per-node budget findings")
	Ok([])
}

## Record the actual increment spec and read it with an external SQLite
## client, including the path used by an independent run after shutdown.
capture_counter! : Repo.Tier => Try(List(Str), _)
capture_counter! = |place| {
	root = Env.cwd!()?.display()
	dir = "${root}/examples/counter"
	made = built_app!(place, "examples/counter")?
	text = Path.read_utf8!(Path.utf8("${dir}/tests/specs/increment.scm"))?
	steps = match Spec.parse(text) {
		Ok(parsed) => Spec.lower(parsed)
		Err(problem) => return Ok(["could not parse the counter capture spec: ${problem.message}"])
	}
	nonce = Random.seed_u64!()?.to_str()
	path = "${root}/build/counter-${nonce}.db"
	program = command!(made).cwd(Path.utf8(dir)).args(["--spec", "."]).timeout(Duration.seconds(20)).stdin(Bytes(steps.to_utf8()))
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
	$problems = $problems.concat(check_signposts!(made, dir, steps, "${root}/build/signposts-${nonce}")?)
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
check_signposts! : BuiltApp, Str, Str, Str => Try(List(Str), _)
check_signposts! = |made, dir, steps, scratch| {
	work = Path.utf8(scratch)
	Path.create_all!(work)?
	program = command!(made).cwd(work).args(["--spec", dir].map(OsStr.from_str)).timeout(Duration.seconds(20)).stdin(Bytes(steps.to_utf8()))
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
			"growth.sql" => Str.join_with(["medium", "large"].map(|name| "ATTACH '${capture.replace_each("'", "''")}' AS ${name};\n"), "")
			"transition_at.sql" => ".parameter set @seq 10\n"
			_ => ""
		}
		# The file with the targets makes a table, and reports nothing.
		limits = if (["findings.sql", "rises.sql"].contains(filename)) "${Path.read_utf8!(Path.utf8("observatory/queries/targets.sql"))?}\n" else ""
		# Read the setup and report in one batch. Discard the settings
		# messages so the report begins with its own header.
		script = ".output /dev/null\n.dbconfig dqs_dml off\n.dbconfig dqs_ddl off\n.output\n${limits}${setup}${sql}"
		args = ["-init", "/dev/null", "-batch", "-bail", "-readonly", "-header", "-ascii", capture]
		output = Cmd.new("sqlite3").args(args.map(OsStr.from_str)).stdin(Bytes(script.to_utf8())).run!()?
		report = Str.from_utf8_lossy(output.stdout_bytes)
		detail = Str.from_utf8_lossy(output.stderr_bytes).trim()
		if output.status != Exited(0) or !detail.is_empty() {
			$problems = $problems.append("observatory query ${filename} failed against ${capture} (sqlite3 ${Str.inspect(output.status)}): ${detail}")
		}
		evidence = match filename {
			"targets.sql" => Err(Fine)
			# These rows are rules that failed, and there must be none.
			"checks.sql" => if (report.is_empty()) Err(Fine) else Ok("a check that failed")
			_ => evidence_problem(report)
		}
		match evidence {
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
			"targets.sql" => "findings"
			"checks.sql" => "--judge"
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
builder_variants! : Bool => Try(CaptureRun.Stage, _)
builder_variants! = |update| {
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
		args = ["${root}/cli/main.roc", "test", "--config", variant, "--specs", specs, "--profile", BuildProfile.name(Repo.profile), "--skip-expects", name]
		if update {
			# The app tool separates editing from recording. Update first,
			# then verify each new dump in the usual recorded run.
			edited = run_with!(command.args(args.append("--update").map(OsStr.from_str)), "roc run macos test --config ${variant} --update ${name}")?
			$problems = $problems.concat(edited)
		}
		outcome = run_with!(command.args(args.append("--observe").map(OsStr.from_str)), "roc run macos test --config ${variant} ${name}")
		match outcome {
			Ok(problems) => {
				$problems = $problems.concat(problems)
				if problems.is_empty() {
					metadata = SpecCase.metadata(root, dir.display(), "${specs}/${name}.scm")
					$ran = $ran.append(metadata)
					SpecCase.copy_closed!(dir.join(".macos/specs/${name}/observatory.db"), metadata.capture_path)?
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
	Ok({ problems: $problems, ran: $ran, kept: [] })
}

## The real program reads a bounded pipe, resolves its fixtures relative to
## --spec DIR, and makes the same observation from both launch directories.
spec_stdin! : Repo.Tier => Try(List(Str), _)
spec_stdin! = |tier| {
	root = Env.cwd!()?.display()
	dir = "${root}/${Repo.fixture_apps}/files"
	made = built_app!(tier, "${Repo.fixture_apps}/files")?
	text = Path.read_utf8!(Path.utf8("${dir}/tests/specs/inspect.scm"))?
	steps = match Spec.parse(text) {
		Ok(parsed) => Spec.lower(parsed)
		Err(problem) => return Ok(["files fixture spec stdin could not be checked: ${problem.message}"])
	}
	command = command!(made).timeout(Duration.seconds(10))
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
## is where a library call the catalog does not own fails. A build that a known
## defect of the compiler stops is left out and listed at the end. With `update`,
## only each app's first build that runs is made, to rewrite its specs'
## dumps.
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
	Path.create_all!(Path.utf8("build/matrix"))?
	planned = Repo.matrix_apps.map(|subject| (subject, Repo.matrix_plan(subject, machine, update)))
	total = planned.fold(0, |sum, (_, { made, .. })| sum + made.len())
	left_out = planned.join_map(|(subject, plan)| plan.left_out.map(|{ build, bug }| "${subject.name} ${Str.join_with(Repo.matrix_flags(build), " ")}: Roc can't build it. See `${bug}` in UPSTREAM_COMPILER_BUGS.md."))
	note!("Building ${Repo.matrix_apps.len().to_str()} apps ${total.to_str()} ways")
	start = Monotonic.now!()
	var $index = 0
	var $problems = []
	for (subject, { made, .. }) in planned {
		dir = "${root}/${subject.dir}"
		for build in made {
			$index = $index + 1
			flags = Repo.matrix_flags(build)
			program = "${root}/build/matrix/${Repo.matrix_name(subject.name, build)}"
			shown = "${subject.name} ${Str.join_with(flags, " ")}"
			build_start = Monotonic.now!()
			compiled : Try({}, Str)
			compiled = match Cmd.new("roc").args(["build", "src/main.roc", "--output=${program}"].concat(flags).map(OsStr.from_str)).cwd(Path.utf8(dir)).stdin(Null).timeout(Duration.seconds(Repo.matrix_build_ends_after_s)).run!() {
				Ok({ status: Exited(0), .. }) => Ok({})
				Ok(built) => Err("roc build ${Str.join_with(flags, " ")} failed (${Str.inspect(built.status)}):\n${Str.from_utf8_lossy(built.stdout_bytes)}${Str.from_utf8_lossy(built.stderr_bytes)}")
				Err(CmdErr(TimedOut(built))) => Err("roc build ${Str.join_with(flags, " ")} of ${subject.dir} did not end within ${Repo.matrix_build_ends_after_s.to_str()} seconds, so it was stopped. It printed:\n${Str.from_utf8_lossy(built.stdout_bytes)}${Str.from_utf8_lossy(built.stderr_bytes)}")
				Err(error) => return Err(error)
			}
			if compiled.is_ok() {
				Programs.stamp!(program) ? |problem| BuildFailed(problem)
			}
			# A job can give way at any instruction of Roc's code.
			movable = if (compiled.is_ok()) run!("python3", ["tests/tool/roc_code.py", program])? else []
			outcome = if compiled.is_err() {
				compiled.map_ok(|_| "")
			} else if !movable.is_empty() {
				Err(Str.join_with(movable, "\n  "))
			} else if build.run {
				var $failed = []
				var $recorded = Bool.False
				for spec in subject.specs {
					{ outcome: result, .. } = SpecRun.run!({ program, dir, spec, update, bounds: Judged, metrics: Bool.False, failure_shot: NoFailureShot, args: [], env: [] })?
					match result {
						Failed(problems) => {
							$failed = $failed.append("${spec}: ${Str.join_with(problems, "\n  ")}")
						}
						Updated => {
							$recorded = Bool.True
						}
						NotRun(why) => note!("  NOT RUN ${dir}/${spec}: ${why}")
						_ => {}
					}
				}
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
	note!("Summary: ${(total - $problems.len()).to_str()} of ${total.to_str()} builds passed in ${Repo.millis(Monotonic.elapsed!(start).to_millis())}, and ${left_out.len().to_str()} were left out")
	for build in left_out {
		note!("  LEFT OUT ${build}")
	}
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
run_spec! : Str, Str, Repo.Tier, [Built, Update, RunMode] => Try(SpecCase.Verdict, _)
run_spec! = |dir, spec, tier, how|
	SpecCase.run!(spec_case(dir, spec, tier, how, measuring!()))

spec_case : Str, Str, Repo.Tier, [Built, Update, RunMode], Bool -> SpecCase.Run
spec_case = |dir, spec, tier, how, metrics|
	{ dir, spec, program: Repo.app_program(tier, dir, "src/main.roc").output, bounds: Spec.bounds(Repo.profile), metrics, how }

## An app's program in `place`, and what it needs to find its assets there.
BuiltApp : { program : Str, env : List((Str, Str)) }

built_app! : Repo.Tier, Str => Try(BuiltApp, _)
built_app! = |place, dir| {
	root = Env.cwd!()?.display()
	path = Repo.app_program(place, dir, "src/main.roc").output
	Ok({ program: "${root}/${path}", env: SpecCase.assets!(root, dir, path) })
}

## A command that runs a built app.
command! : BuiltApp => Cmd.Command
command! = |made| made.env.append(Spec.no_printers).fold(Cmd.new(OsStr.from_str(made.program)), |command, (name, value)| command.env(OsStr.from_str(name), OsStr.from_str(value)))

## Run a spec through `roc src/main.roc`.
run_mode! : Str, Str, Repo.Tier => Try(List(Str), _)
run_mode! = |dir, spec, tier| {
	shown = "${dir.split_on("/").last() ?? dir}/${spec} via roc src/main.roc"
	start = Monotonic.now!()
	outcome = run_spec!(dir, spec, tier, RunMode)?
	label = if (outcome.is_ok()) "PASS" else "FAIL"
	note!(Repo.progress({ index: 1, total: 1, name: shown, outcome: Repo.paint(label, colour!(1)), ms: Monotonic.elapsed!(start).to_millis() }))
	match outcome {
		Ok(_) => Ok([])
		Err(problem) => Ok(["${shown}: ${problem}"])
	}
}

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
