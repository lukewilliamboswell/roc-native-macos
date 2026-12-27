import cli.Env
import cli.Path
import cli.Stdout
import App
import Bundle
import Command
import Meta
import PlatformOverride
import Workflow

## Create an app in DIR (by default, the current directory). The starter
## is a music player with a logic package, suites, an icon and specs.
## With --simple, write the counter example and its specs.
Init :: [].{

	## What `init` writes: a file's path in the app and its text or bytes.
	Step : { path : Str, contents : [Text(Str), Bytes(List(U8))] }

	## Every file `init` writes for the app whose name is `name`.
	## The app's root module names the chosen platform.
	plan : Str, Str, Str, Command.Template -> List(Step)
	plan = |name, reference, workflow, template| {
		files = match template {
			Starter => Bundle.starter
			Simple => Bundle.simple
		}
		scaffold = files.map(
			|file|
				match file.contents {
					Text(text) if file.path == App.nested_entry => { path: file.path, contents: Text(Init.with_platform(text, reference)) }
					Text(text) => { path: file.path, contents: Text(text) }
					Bytes(bytes) => { path: file.path, contents: Bytes(bytes) }
				},
		)
		scaffold.concat([
			{ path: Meta.file, contents: Text(Meta.starter(name)) },
			{ path: ".gitignore", contents: Text(gitignore) },
			{ path: Workflow.path, contents: Text(workflow) },
		])
	}

	## Create the app after checking that every destination is free.
	run! : Command.Initialized => Try({}, _)
	run! = |{ dir, override, template }| {
		location = if (dir == ".") Env.cwd!()?.display() else dir.drop_suffix("/")
		reference = Init.platform_reference!(dir, override)?
		steps = Init.plan(App.app_name(App.last_part(location)), reference, Workflow.text!()?, template)
		for step in steps {
			target = Init.place(dir, step.path)
			if Path.exists!(Path.utf8(target))? {
				return Err(InitWouldOverwrite(target))
			}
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
			}
		}
		Stdout.line!(Init.summary(dir, template))?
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
	summary : Str, Command.Template -> Str
	summary = |dir, template| {
		next = if (dir == ".") "  ${Command.tool_name} run" else "  cd ${dir}\n  ${Command.tool_name} run"
		(made, listing, other) = match template {
			Starter => (
				"a music player to build on",
				[
					"  src/         the app: its program, store, window, panels, widgets and a worker",
					"  logic/       its logic (lyrics, the queue, presets), pure Roc with its expect tests",
					"  assets/      its images; assets/icon.png is its icon",
					"  config/      its build variants, with release selected by default",
					"  tests/       specs of what it does (tests/specs/, which `${Command.tool_name} test` checks),",
					"               the files they use (tests/fixtures/) and roc-star suites for the",
					"               logic (tests/star/, which `${Command.tool_name} star` runs)",
				],
				"For a smaller start, `${Command.tool_name} init --simple DIR` writes a counter in one file.",
			)
			Simple => (
				"a counter to build on",
				[
					"  src/         the app, src/main.roc: a tally with buttons and shortcuts",
					"  assets/      assets/icon.png is its icon",
					"  tests/       specs of what it does (tests/specs/, which `${Command.tool_name} test` checks)",
				],
				"For a larger start, `${Command.tool_name} init DIR` writes a music player with a logic package and roc-star suites.",
			)
		}
		lines = ["Created an app on roc-native-macos ${Bundle.version}, ${made}:", ""]
			.concat(listing)
			.concat([
				"  README.md    what the app does and where to start changing it",
				"  macos.json   its name, bundle identifier and version",
				"  .gitignore   keeps build output out of version control",
				"  .github/     a workflow that tests and packages it when you push a tag such as v1.0.0",
				"",
				"Next, run the app (on a Mac; `build` and `package` work anywhere):",
				"",
				next,
				"",
				"While you edit it, `${Command.tool_name} dev` runs it with hot reloading.",
				"",
				other,
			])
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
	\\# Written by `${Command.tool_name}`: the build directory, the app and its zip,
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

## The scaffold is the project itself, with a workflow and no launcher.
expect {
	here = Init.plan("my-app", Bundle.platform_url, "", Starter).map(|step| step.path)
	!here.contains("macos.roc")
		and [
			"README.md",
			"src/main.roc",
			"logic/main.roc",
			"tests/specs/demo.scm",
			"tests/specs/keyboard.scm",
			"tests/star/correctness.roc",
			"tests/star/perf.roc",
			"assets/icon.png",
			".gitignore",
			"macos.json",
			".github/workflows/release.yml",
		].all(|path| here.contains(path))
		and Init.summary("my-app", Starter).contains("README.md")
		and Init.summary("my-app", Starter).contains("tests/star/")
}

## The app's root module names the release's platform; the suites keep
## roc-star's, and the icon is written as the bytes it is.
expect {
	steps = Init.plan("my-app", Bundle.platform_url, "", Starter)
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
	starter = Init.plan("my-app", Bundle.platform_url, "", Starter).keep_if(|step| step.path == "macos.json").first().map_ok(|step| step.contents)
	starter == Ok(Text(Meta.starter("my-app"))) and Meta.starter("my-app").contains("\"id\": \"com.example.my-app\"")
}

expect [Init.place("my-app/", "main.roc"), Init.place(".", "tests/specs/a.scm")] == ["my-app/main.roc", "tests/specs/a.scm"]

## Counter shares the starter's project files and rewrites its own entry.
expect {
	reference = "../../candidate/platform/main.roc"
	workflow = "the release workflow"
	steps = Init.plan("my-counter", reference, workflow, Simple)
	paths = steps.map(|step| step.path)
	entry = steps.keep_if(|step| step.path == "src/main.roc").first().map_ok(|step| step.contents)
	root = match entry {
		Ok(Text(source)) => source.contains("pf: platform \"${reference}\"") and source.contains("Engine.state(0.U64, view)")
		_ => Bool.False
	}
	root
		and paths.contains("tests/specs/increment.scm")
		and paths.contains("tests/specs/keyboard.scm")
		and steps.any(
			|step|
				match step.contents {
					Bytes(bytes) => step.path == "assets/icon.png" and bytes.take_first(4) == [0x89, 'P', 'N', 'G']
					_ => Bool.False
				},
		)
		and !paths.contains("logic/main.roc")
		and !paths.contains("macos.roc")
		and steps.contains({ path: ".gitignore", contents: Text(gitignore) })
		and steps.contains({ path: Meta.file, contents: Text(Meta.starter("my-counter")) })
		and steps.contains({ path: Workflow.path, contents: Text(workflow) })
}

## The generated checkout and release scaffolds both remove manual tags and
## the marks of the platform's workarounds.
expect [Starter, Simple].all(
	|template|
		Init.plan("example", Bundle.platform_url, "", template).all(
			|step|
				match step.contents {
					Text(text) if step.path.ends_with(".roc") => !text.contains("# tag::") and !text.contains("# end::") and !text.contains("# TODO(")
					_ => Bool.True
				},
		),
)
