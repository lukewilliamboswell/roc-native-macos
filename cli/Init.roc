import cli.Env
import cli.Path
import cli.Stdout
import App
import Bundle
import Meta
import PlatformOverride
import Workflow

## `init [DIR]`: create an app in `DIR` (by default, this directory): the
## starter example, a music player with a logic package, suites,
## an icon and specs. It writes only files that are not there yet, and
## copies this directory's `macos.roc` into a new directory so the app can
## run the tool from its own.
Init :: [].{

	## What `init` writes: a file's path in the app, and its text, its bytes
	## or the file it is copied from.
	Step : { path : Str, contents : [Text(Str), Bytes(List(U8)), CopyOf(Str)] }

	## Every file `init` writes into `dir`, for the app whose name is `name`.
	## The app's root module names the chosen platform.
	plan : Str, Str, Str -> List(Step)
	plan = |dir, name, reference| {
		tool = if (dir == ".") [] else [{ path: "macos.roc", contents: CopyOf("macos.roc") }]
		scaffold = Bundle.scaffold.map(
			|file|
				match file.contents {
					Text(text) if file.path == App.nested_entry => { path: file.path, contents: Text(Init.with_platform(text, reference)) }
					Text(text) => { path: file.path, contents: Text(text) }
					Bytes(bytes) => { path: file.path, contents: Bytes(bytes) }
				},
		)
		tool.concat(scaffold).concat([
			{ path: Meta.file, contents: Text(Meta.starter(name)) },
			{ path: ".gitignore", contents: Text(gitignore) },
			{ path: Workflow.path, contents: Text(Workflow.text) },
		])
	}

	## Create the app, after checking that no file it writes already exists
	## and, for a new directory, that there is a `macos.roc` here to copy.
	run! : { dir : Str, override : PlatformOverride.Choice } => Try({}, _)
	run! = |{ dir, override }| {
		location = if (dir == ".") Env.cwd!()?.display() else dir.drop_suffix("/")
		reference = Init.platform_reference!(dir, override)?
		steps = Init.plan(dir, App.app_name(App.last_part(location)), reference)
		for step in steps {
			target = Init.place(dir, step.path)
			if Path.exists!(Path.utf8(target))? {
				return Err(InitWouldOverwrite(target))
			}
		}
		if dir != "." and !(Path.exists!(Path.utf8("macos.roc"))?) {
			return Err(NoToolToCopy(dir))
		}
		for step in steps {
			target = Init.place(dir, step.path)
			parent = Str.join_with(target.split_on("/").drop_last(1), "/")
			if !parent.is_empty() {
				Path.create_all!(Path.utf8(parent))?
			}
			match step.contents {
				Text(text) => Path.write_utf8!(Path.utf8(target), text)?
				Bytes(bytes) => Path.write_bytes!(Path.utf8(target), bytes)?
				CopyOf(source) => Path.copy!(Path.utf8(source), Path.utf8(target))?
			}
		}
		Stdout.line!(Init.summary(dir))?
		Ok({})
	}

	## Roc requires a local header path relative to the module that names it.
	platform_reference! : Str, PlatformOverride.Choice => Try(Str, _)
	platform_reference! = |dir, override|
		match override {
			DefaultPlatform => Ok(Bundle.platform_url)
			ReplacePlatform(value) => {
				reference = if PlatformOverride.is_url(value) {
					value
				} else {
					directory = resolve_path!(Path.absolute!(Path.utf8(Init.place(dir, "src")))?)?
					target = resolve_path!(Path.absolute!(Path.utf8(value))?)?
					PlatformOverride.relative_path(directory.display(), target.display(), App.path_style(directory)) ? |_| NoRelativePlatform(value)
				}
				if (PlatformOverride.can_declare(reference)) Ok(reference) else Err(InvalidPlatformSource(value))
			}
		}

	## Where a file of the app goes when the app is created in `dir`.
	place : Str, Str -> Str
	place = |dir, path| if (dir == ".") path else "${dir.drop_suffix("/")}/${path}"

	## A `main.roc` naming `url` as its platform in place of whatever its
	## header named.
	with_platform : Str, Str -> Str
	with_platform = |source, url|
		match source.split_on("platform \"") {
			[before, rest, ..] =>
				match rest.split_on("\"") {
					[_, .. as after] => "${before}platform \"${url}\"${Str.join_with(after, "\"")}"
					_ => source
				}
			_ => source
		}

	## What `init` prints: what it made, and what to do next.
	summary : Str -> Str
	summary = |dir| {
		next = if (dir == ".") "  roc macos.roc run" else "  cd ${dir}\n  roc macos.roc run"
		lines = [
			"Created an app on roc-native-macos ${Bundle.version}, a music player to build on:",
			"",
			"  src/         the app: its program, store, window, panels, widgets and a worker",
			"  logic/       its logic (lyrics, the queue, presets), pure Roc with its expect tests",
			"  assets/      its images; assets/icon.png is its icon",
			"  config/      its build variants, with release selected by default",
			"  tests/       specs of what it does (tests/specs/, which `roc macos.roc test` checks),",
			"               the files they use (tests/fixtures/) and roc-star suites for the",
			"               logic (tests/star/, which `roc macos.roc star` runs)",
			"  macos.json   its name, bundle identifier and version",
			"  macos.roc    the tool, which builds, runs, tests and packages it",
			"  .gitignore   keeps build output out of version control",
			"  .github/     a workflow that tests and packages it when you push a tag such as v1.0.0",
			"",
			"Next, run the app (on a Mac; `build` and `package` work anywhere):",
			"",
			next,
			"",
			"While you edit it, `roc macos.roc dev` runs it with hot reloading.",
		]
		Str.join_with(lines, "\n")
	}
}

## Resolve existing ancestors through the filesystem. The scaffold and
## its src directory may not exist yet, so append their names afterwards.
resolve_path! : Path.Path => Try(Path.Path, _)
resolve_path! = |path|
	match Path.canonicalize!(path) {
		Ok(resolved) => Ok(resolved)
		Err(PathErr(NotFound, _)) as missing =>
			match (Path.parent(path), Path.filename(path)) {
				(Ok(parent), Ok(name)) => resolve_path!(parent).map_ok(|resolved| resolved.join(name.display()))
				_ => missing
			}
		Err(problem) => Err(problem)
	}

gitignore =
	\\# Written by `roc macos.roc`: the build directory, the app and its zip,
	\\# and roc-star's corpus and reports.
	\\/.macos/
	\\/*.app/
	\\/dist/
	\\/.roc-star/
	\\/config/selected/
	\\/config/.selected.*/
	\\# Written by Roc's watcher when you run `roc src/main.roc` yourself.
	\\/.zig-cache/
	\\

## The scaffold names the release's platform, not a path.
expect {
	source = "app [main] { pf: platform \"../../platform/main.roc\" }\n\nimport pf.Engine\n"
	Init.with_platform(source, "https://x/0.0.1/h.tar.zst") == "app [main] { pf: platform \"https://x/0.0.1/h.tar.zst\" }\n\nimport pf.Engine\n"
}

## A new directory gets a copy of the tool; this directory already has it.
## Every plan writes the app in src/, its logic package, suites, icon,
## specs and the `.gitignore`.
expect {
	new = Init.plan("my-app", "my-app", Bundle.platform_url).map(|step| step.path)
	here = Init.plan(".", "my-app", Bundle.platform_url).map(|step| step.path)
	new.first() == Ok("macos.roc")
		and new.drop_first(1) == here
		and ["src/main.roc", "logic/main.roc", "tests/star/correctness.roc", "tests/star/perf.roc", "assets/icon.png", ".gitignore", "macos.json", ".github/workflows/release.yml"].all(|path| here.contains(path))
		and here.any(|path| path.starts_with("tests/specs/") and path.ends_with(".scm"))
}

## The app's root module names the release's platform; the suites keep
## roc-star's, and the icon is written as the bytes it is.
expect {
	steps = Init.plan(".", "my-app", Bundle.platform_url)
	contents = |path| steps.keep_if(|step| step.path == path).first().map_ok(|step| step.contents)
	root = match contents("src/main.roc") {
		Ok(Text(text)) => text.contains("pf: platform \"${Bundle.platform_url}\"")
		_ => Bool.False
	}
	suite = match contents("tests/star/correctness.roc") {
		Ok(Text(text)) => text.contains("roc-star/releases/download/")
		_ => Bool.False
	}
	icon = match contents("assets/icon.png") {
		Ok(Bytes(bytes)) => bytes.take_first(4) == [0x89, 'P', 'N', 'G']
		_ => Bool.False
	}
	root and suite and icon
}

## The starter metadata names the app.
expect {
	starter = Init.plan(".", "my-app", Bundle.platform_url).keep_if(|step| step.path == "macos.json").first().map_ok(|step| step.contents)
	starter == Ok(Text(Meta.starter("my-app"))) and Meta.starter("my-app").contains("\"id\": \"com.example.my-app\"")
}

expect [Init.place("my-app/", "main.roc"), Init.place(".", "tests/specs/a.scm")] == ["my-app/main.roc", "tests/specs/a.scm"]

## The generated checkout and release scaffolds both remove manual tags.
expect Init.plan(".", "example", Bundle.platform_url).all(
	|step|
		match step.contents {
			Text(text) if step.path.ends_with(".roc") => !text.contains("# tag::") and !text.contains("# end::")
			_ => Bool.True
		},
)
