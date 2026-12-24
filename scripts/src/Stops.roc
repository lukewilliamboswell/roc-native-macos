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
import Spec

## Apps that must stop, each with one exact sentence.
Stops := [].{

	fixtures : List(Str)
	fixtures = Set.from_list(cases.map(|{ fixture, .. }| fixture)).to_list()

	## Every program that the stops run, once each.
	programs : Repo.Tier -> List(Programs.Program)
	programs = |tier| unique(cases.map(|case| program(tier, case)))

	run! : Repo.Tier => Try(List(Str), Str)
	run! = |tier| {
		widths = Jobs.machine!()
		unbuilt = Programs.apps!("roc", widths.light, Stops.programs(tier))?
		if !unbuilt.is_empty() {
			return Ok(unbuilt)
		}
		root = (Env.cwd!() ? |_| "Could not read the current directory.").display()
		var $runs = []
		for case in cases {
			$runs = $runs.concat(runs!(root, case, program(tier, case).output)?)
		}
		# Most of a run is an app's launch, so several go at once.
		var $problems = []
		var $waiting = $runs
		while !$waiting.is_empty() {
			var $started = []
			for run in $waiting.take_first(widths.light) {
				$started = $started.append((run, start!(run)?))
			}
			$waiting = $waiting.drop_first(widths.light)
			for (run, child) in $started {
				$problems = $problems.concat(judge!(run, child)?)
			}
		}
		# A program that failed stays, to be run by hand.
		if $problems.is_empty() {
			for case in cases {
				if case.entry != own_entry {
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
		("http", "insecure-host", "src/main.roc", "0\tinfo-plist\t{}\n1\tfind\t1\tbutton\tFetch\n", Fatal("Grants.http lists http://printer.invalid, which macOS refuses in an app bundle. Add \"printer.invalid\" to insecure_http_hosts in macos.json.")),
		("grants", "files", "stops/files.roc", "1\tfind\t1\ttext\tGrant probe\n", Fatal("Ui.file_button needs Grants.files in the app's grants")),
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
		("windows", "nested-panes", "stops/nested-panes.roc", "1\tfind\t1\ttext\tNested\n", Fatal("Ui.panes must be the app's whole view or the one child of Ui.window")),
		("windows", "empty-pane", "stops/empty-pane.roc", "1\tfind\t1\ttext\tPage\n", Fatal("Ui.panes: the sidebar must hold one element, and has 0. Put a conditional inside a Ui.box")),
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
		parent = if (tier == Full) "build" else "build/smoke"
		{ entry: "${dir}/${entry}", output: "${parent}/check-${fixture}-${name}", flags: BuildProfile.flags(Repo.profile) }
	}
}

unique : List(Programs.Program) -> List(Programs.Program)
unique = |all| all.fold([], |kept, item| if (kept.any(|other| other.output == item.output)) kept else kept.append(item))

## One launch of a program and what it must print before it exits with 1.
Run : { name : Str, command : Cmd.Command, out : Str, err : [Exactly(Str), Around(Str)] }

runs! : Str, Case, Str => Try(List(Run), Str)
runs! = |root, { fixture, name, steps, expected, .. }, output| {
	command = Cmd.new(OsStr.from_str("${root}/${output}")).envs([Spec.no_printers].map(|(key, setting)| (OsStr.from_str(key), OsStr.from_str(setting))))
	stop = |out, err| [{ name: "${output} (${fixture}, ${name})", command: command.args(["--spec", "."]).stdin(Bytes("roc-spec 1\n${steps}".to_utf8())), out, err }]
	match expected {
		Fonts => font_runs!(root, command)
		Fatal(sentence) => Ok(stop("", Exactly("roc-native-macos: ${sentence}\n")))
		StepFailure(line) => Ok(stop("${line}\n", Exactly("")))
	}
}

## Each failing font spec runs in its own process and inspects the host diagnostic.
font_runs! : Str, Cmd.Command => Try(List(Run), Str)
font_runs! = |root, command| {
	dir = "${root}/${Repo.fixture_apps}/windows"
	assets = "${dir}/assets"
	regular = "${assets}/fonts/IBMPlexMono-Regular.otf"
	var $runs = []
	for (name, expected) in [
		("missing", Exactly("asset \"fonts/missing.ttf\" is not in the app's assets (${assets}). Put it in the app's assets/ directory, beside src/.\n")),
		# Core Text's explanation is localized.
		("corrupt", Around("cannot register font asset \"${assets}/fonts/corrupt.ttf\": ")),
		("family", Exactly("font asset \"${regular}\" has no regular face in family \"Imaginary Font\"; found (\"IBM Plex Mono\", regular)\n")),
		("face", Exactly("font asset \"${regular}\" has no bold face in family \"IBM Plex Mono\"; found (\"IBM Plex Mono\", regular)\n")),
	] {
		path = "${dir}/tests/stops/font-${name}.scm"
		source = Path.read_utf8!(Path.utf8(path)) ? |_| "Could not read ${path}."
		spec = Spec.parse(source) ? |{ message, .. }| "${path} could not be parsed: ${message}"
		err = match expected {
			Exactly(text) => Exactly("roc-native-macos: ${text}")
			Around(text) => Around("roc-native-macos: ${text}")
		}
		$runs = $runs.append({ name: path, command: command.args(["--spec", OsStr.from_str(dir)]).env("ROC_ASSETS", OsStr.from_str(assets)).stdin(Bytes(Spec.lower(spec).to_utf8())), out: "", err })
	}
	Ok($runs)
}

start! : Run => Try(Cmd.Child, Str)
start! = |{ name, command, .. }|
	command.timeout(Duration.seconds(20)).stdout(Capture).stderr(Capture).spawn!().map_err(|problem| "${name} did not start: ${Str.inspect(problem)}")

judge! : Run, Cmd.Child => Try(List(Str), Str)
judge! = |{ name, out, err, .. }, child| {
	result = child.wait!() ? |problem| "${name} did not stop: ${Str.inspect(problem)}"
	actual_out = Str.from_utf8_lossy(result.stdout_bytes)
	actual_err = Str.from_utf8_lossy(result.stderr_bytes)
	if result.status == Exited(1) and actual_out == out and says(err, actual_err) {
		Ok([])
	} else {
		Ok(["${name} should stop with ${Str.inspect(out)} and ${Str.inspect(err)}, saw ${Str.inspect(result.status)}:\n${actual_out}${actual_err}"])
	}
}

## Text around an explanation gives its start, and some explanation follows.
says : [Exactly(Str), Around(Str)], Str -> Bool
says = |expected, actual| match expected {
	Exactly(text) => actual == text
	Around(prefix) => actual.starts_with(prefix) and actual.ends_with("\n") and !actual.drop_prefix(prefix).trim().is_empty()
}

expect says(Exactly("a\n"), "a\n") and !says(Exactly("a\n"), "a: b\n") and says(Around("a: "), "a: b\n") and !says(Around("a: "), "a: \n") and !says(Around("a: "), "b\n")
expect Stops.programs(Smoke).all(|stop| stop.output.starts_with("build/smoke/"))
expect Set.from_list(cases.map(|{ fixture, name, .. }| "${fixture}-${name}")).len() == cases.len()
