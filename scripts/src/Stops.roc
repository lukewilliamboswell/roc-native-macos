import cli.Cmd
import cli.Duration
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stdout
import BuildProfile
import Jobs
import Programs
import Repo
import Reuse
import Spec

## Apps that must stop, each with one exact sentence. A smoke run keeps the
## result of a stop that passed, so it needs that program only once.
Stops := [].{

	fixtures : List(Str)
	fixtures = Set.from_list(cases.map(|{ fixture, .. }| fixture)).to_list()

	## Every program that the stops run, once each.
	programs : Repo.Tier -> List(Programs.Program)
	programs = |tier| unique(cases.map(|case| program(tier, case)))

	## The problems of the stops. The gate runs them all again.
	run! : Repo.Tier => Try(List(Str), Str)
	run! = |tier| {
		compiler = Reuse.tool!("roc", ["version"])?
		system = (Cmd.new("sw_vers").capture!() ? |_| "Could not read the version of macOS.").trim()
		var $subjects = []
		for case in cases {
			{ entry, flags, .. } = program(tier, case)
			dir = "${Repo.fixture_apps}/${case.fixture}"
			files = Reuse.sources!(["${dir}/assets", "${dir}/tests/stops"])?
			$subjects = $subjects.append({
				name: "stop/${case.fixture}-${case.name}",
				roots: [entry, "scripts/src/Stops.roc"],
				files,
				facts: [compiler, "roc build ${entry} ${Str.join_with(flags, " ")}", system],
			})
		}
		plans = Reuse.plans!($subjects)?
		current = if (tier == Smoke) Reuse.current_all!(plans.map(|plan| (plan, ""))) else plans.map(|_| Bool.False)
		all = List.map2(cases, List.map2($subjects, List.map2(plans, current, |plan, same| (plan, same)), |subject, (plan, same)| (subject, plan, same)), |case, (subject, plan, same)| { case, subject, plan, same })
		due = all.drop_if(|{ same, .. }| same)
		if due.len() < all.len() {
			Stdout.line!("REUSE ${(all.len() - due.len()).to_str()} of ${all.len().to_str()} stops whose inputs are unchanged") ? |_| "Could not print the reused stops."
		}
		for { plan, .. } in due {
			Reuse.forget!(plan)?
		}
		unbuilt = Programs.build!("roc", Jobs.machine!().heavy, unique(due.map(|{ case, .. }| program(tier, case))))?
		if !unbuilt.is_empty() {
			return Ok(unbuilt)
		}
		var $problems = []
		var $passes = []
		for { case, subject, plan, .. } in due {
			found = judge!(case, program(tier, case).output)?
			if found.is_empty() {
				$passes = $passes.append({ subject, plan, output: "" })
			}
			$problems = $problems.concat(found)
		}
		Reuse.record_all!($passes)?
		if tier == Smoke {
			# A stop's own program stays only when it failed.
			for { subject, case, .. } in due {
				if case.entry != own_entry and $passes.any(|pass| pass.subject.name == subject.name) {
					path = program(tier, case).output
					Path.delete!(Path.utf8(path)) ? |_| "Could not remove ${path}."
				}
			}
		}
		Ok($problems)
	}
}

## What an app prints before it stops. The font specs each run in their own
## process against one program.
Expected : [Fatal(Str), StepFailure(Str), Fonts]

Case : { fixture : Str, name : Str, entry : Str, steps : Str, expected : Expected }

own_entry = "src/main.roc"

cases : List(Case)
cases = {
	table = [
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
		("windows", "font", "stops/font.roc", "", Fonts),
	]
	table.map(|(fixture, name, entry, steps, expected)| { fixture, name, entry, steps, expected })
}

program : Repo.Tier, Case -> Programs.Program
program = |tier, { fixture, name, entry, .. }| {
	dir = "${Repo.fixture_apps}/${fixture}"
	if entry == own_entry {
		Repo.app_program(tier, dir, entry)
	} else {
		parent = if (tier == Smoke) "build/smoke" else "build"
		{ entry: "${dir}/${entry}", output: "${parent}/check-${fixture}-${name}", flags: BuildProfile.flags(Repo.profile(tier)) }
	}
}

unique : List(Programs.Program) -> List(Programs.Program)
unique = |all| all.fold([], |kept, item| if (kept.any(|other| other.output == item.output)) kept else kept.append(item))

judge! : Case, Str => Try(List(Str), Str)
judge! = |{ fixture, name, steps, expected, .. }, output| {
	root = (Env.cwd!() ? |_| "Could not read the current directory.").display()
	match expected {
		Fonts => font_stops!(root, output)
		Fatal(sentence) => stop!({ root, fixture, name, output, steps, out: "", err: "roc-native-macos: ${sentence}\n" })
		StepFailure(line) => stop!({ root, fixture, name, output, steps, out: "${line}\n", err: "" })
	}
}

stop! : { root : Str, fixture : Str, name : Str, output : Str, steps : Str, out : Str, err : Str } => Try(List(Str), Str)
stop! = |{ root, fixture, name, output, steps, out, err }| {
	input = "roc-spec 1\n${steps}"
	result = Cmd.new(OsStr.from_str("${root}/${output}")).args(["--spec", "."]).timeout(Duration.seconds(20)).stdin(Bytes(input.to_utf8())).run!() ? |problem| "${output} (${fixture}, ${name}) did not stop: ${Str.inspect(problem)}"
	actual_out = Str.from_utf8_lossy(result.stdout_bytes)
	actual_err = Str.from_utf8_lossy(result.stderr_bytes)
	if result.status == Exited(1) and actual_out == out and actual_err == err {
		Ok([])
	} else {
		Ok(["${output} (${fixture}, ${name}) should stop with ${Str.inspect(out.concat(err))}, saw ${Str.inspect(result.status)}:\n${actual_out}${actual_err}"])
	}
}

## Each failing font spec runs in its own process and inspects the host diagnostic.
font_stops! : Str, Str => Try(List(Str), Str)
font_stops! = |root, output| {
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
		source = Path.read_utf8!(Path.utf8(path)) ? |_| "Could not read ${path}."
		match Spec.parse(source) {
			Ok(spec) => {
				steps = Spec.lower(spec)
				result = Cmd.new(OsStr.from_str("${root}/${output}")).args(["--spec", OsStr.from_str(dir)]).env("ROC_ASSETS", OsStr.from_str(assets)).timeout(Duration.seconds(20)).stdin(Bytes(steps.to_utf8())).run!() ? |problem| "${path} did not stop: ${Str.inspect(problem)}"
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

expect Stops.programs(Smoke).all(|stop| stop.output.starts_with("build/smoke/"))
expect Set.from_list(cases.map(|{ fixture, name, .. }| "${fixture}-${name}")).len() == cases.len()
