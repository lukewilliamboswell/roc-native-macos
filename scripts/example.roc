#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.Cmd
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import src/Meta
import src/Release

## The `example` task: start one example from the checkout as an app, with its
## name and icon in the Dock:
##
##     blueprint run example -- counter
##
## It first makes the linker inputs from this checkout's catalog, so it needs no
## linker-input release, and brings the platform's host for this Mac up to date
## with them (`scripts/build.roc -- --platform --native --link-inputs DIR`). Then
## the checkout's app tool takes over, as `dev --bundle` in the example's
## directory: it builds `.macos/dev/<name>.app` and starts it, and Command-R
## rebuilds and relaunches it. The tool runs with the `roc` on PATH, the release
## pinned by Blueprint. With no name, or a name that is not an example, it lists
## the examples.
main! : List(OsStr) => Try({}, _)
main! = |raw| {
	args = raw.map(OsStr.display).drop_if(|arg| arg == "--")
	examples = examples!()
	name = match args {
		[one] if examples.contains(one) => one
		[one] => {
			Stderr.line!("example: ${one} is not an example; the examples are ${Str.join_with(examples, ", ")}")?
			return Err(Exit(2))
		}
		_ => {
			Stderr.line!("example: name one example: blueprint run example -- NAME, where NAME is one of ${Str.join_with(examples, ", ")}")?
			return Err(Exit(2))
		}
	}
	inputs = "build/link-inputs-local"
	made = Cmd.new("roc-stable").args(["scripts/link_inputs.roc", "--", "build", inputs]).inherit_stdio().run!()?
	if made.status != Exited(0) {
		Stderr.line!("example: the linker inputs did not build")?
		return Err(Exit(1))
	}
	built = Cmd.new("roc-stable").args(["scripts/build.roc", "--", "--platform", "--native", "--link-inputs", inputs]).env("ROC", "roc").inherit_stdio().run!()?
	if built.status != Exited(0) {
		Stderr.line!("example: the platform did not build")?
		return Err(Exit(1))
	}
	directory = Path.utf8("examples/${name}")
	# A scaffold example gets its macos.json from `init` or a release.
	metadata = if Path.exists!(directory.join(Meta.file))? {
		[]
	} else {
		given = Release.scaffold_metadata(name)
		["--name", given.name, "--id", given.id]
	}
	Stdout.line!("example: dev --bundle in examples/${name}")?
	ran = Cmd.new("roc").args(["../../cli/main.roc", "--", "dev", "--bundle"].concat(metadata).map(OsStr.from_str)).cwd(directory).inherit_stdio().run!()?
	match ran.status {
		Exited(0) => Ok({})
		Exited(code) => Err(Exit(code))
		Signaled(signal) => Err(Exit(128 + signal))
	}
}

## Every directory under `examples/` with a `src/main.roc`, sorted.
examples! : () => List(Str)
examples! = || {
	names = match Path.list!(Path.utf8("examples")) {
		Ok(paths) => paths.keep_oks(|path| Path.filename(path).map_ok(Path.display))
		Err(_) => []
	}
	var $found = []
	for name in names {
		if Path.exists!(Path.utf8("examples/${name}/src/main.roc")) ?? Bool.False {
			$found = $found.append(name)
		}
	}
	$found.sort_with(compare)
}

## Byte order, for a stable listing.
compare : Str, Str -> [Before, Same, After]
compare = |a, b| {
	xs = a.to_utf8()
	ys = b.to_utf8()
	var $i = 0
	while $i < xs.len() and $i < ys.len() {
		x = xs.get($i) ?? 0
		y = ys.get($i) ?? 0
		if x < y {
			return Before
		}
		if x > y {
			return After
		}
		$i = $i + 1
	}
	if (xs.len() < ys.len()) Before else if (xs.len() > ys.len()) After else Same
}

expect compare("about", "arith") == Before and compare("todos", "counter") == After and compare("a", "a") == Same
