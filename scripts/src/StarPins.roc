import Release

## Check the same headers that roc uses to resolve suite dependencies.
StarPins := [].{
	source : Str -> Str
	source = |text| Str.join_with(text.split_on("\n").drop_if(|line| line.trim().starts_with("#")), "\n")

	## The dev environment lists its bundles as quoted URLs. Ignore program
	## downloads and comments outside the package lists.
	pinned : Str -> Try(Str, [MissingOrAmbiguous])
	pinned = |blueprint| {
		var $stars = []
		for block in StarPins.source(blueprint).split_on("RocPackages([").drop_first(1) {
			entries = block.split_on("])").first() ?? ""
			for value in entries.split_on("\"") {
				if value.starts_with("https://github.com/lukewilliamboswell/roc-star/releases/download/") and value.ends_with(".tar.zst") {
					$stars = $stars.append(value)
				}
			}
		}
		match $stars {
			[url] => Ok(url)
			_ => Err(MissingOrAmbiguous)
		}
	}

	suite : Str -> Bool
	suite = |path|
		match path.split_on("/") {
			["tests", "star", _, "fixed.roc"] => Bool.True
			["tests", "star", _, name] | ["examples", _, "tests", "star", name] => name == "correctness.roc" or name == "perf.roc"
			_ => Bool.False
		}

	Suite : { name : Str, cwd : Str, dir : Str, files : List(Str) }

	## Every suite among the repository's files: a family of `tests/star/`, and
	## an example's own, which runs in the example's directory. `host` holds
	## stand-ins for the platform's effects. Any other folder needs properties,
	## growth ceilings only when its work can grow, and `fixed.roc` only for a
	## property that has the same work whatever its input is.
	suites : List(Str) -> Try(List(Suite), Str)
	suites = |paths| {
		var $found = []
		for path in paths {
			place = match path.split_on("/") {
				["tests", "star", "host", ..] => Err({})
				["tests", "star", family, file, ..] => Ok({ name: family, cwd: ".", dir: "tests/star/${family}", file })
				["examples", example, "tests", "star", file] => Ok({ name: example, cwd: "examples/${example}", dir: "tests/star", file })
				_ => Err({})
			}
			match place {
				Ok({ name, cwd, dir, file }) => {
					files = if (StarPins.suite(path)) [file] else []
					known = $found.find_first(|one| one.cwd == cwd and one.dir == dir)
					merged = match known {
						Ok(earlier) => { ..earlier, files: earlier.files.concat(files) }
						Err(_) => { name, cwd, dir, files }
					}
					$found = $found.drop_if(|one| one.cwd == cwd and one.dir == dir).append(merged)
				}
				Err(_) => {}
			}
		}
		for folder in $found {
			if !folder.files.contains("correctness.roc") {
				return Err("${if (folder.cwd == ".") "" else "${folder.cwd}/"}${folder.dir}/ has no correctness.roc, so none of it would run.")
			}
			if $found.count_if(|other| other.name == folder.name) > 1 {
				return Err("A family and an example are both named ${folder.name}, and they would share build/star/${folder.name}/.")
			}
		}
		if ($found.is_empty()) Err("No roc-star suite is in tests/star/ or examples/.") else Ok($found)
	}

	## How many fixed cases a roc-star report says it replayed.
	fixed_cases : Str -> Try(U64, [Unreadable])
	fixed_cases = |report| {
		parsed : Try({ examples : List({ name : Str }) }, _)
		parsed = Json.parse(report)
		parsed.map_ok(|{ examples }| examples.len()).map_err(|_| Unreadable)
	}

	matches : Str, Str -> Bool
	matches = |text, url| Release.platform_of(StarPins.source(text)) == Ok(url)
}

## Only the pinned platform in the actual app header counts.
expect {
	url = "https://github.com/lukewilliamboswell/roc-star/releases/download/example/A.tar.zst"
	pin = "RocPackages([\"${url}\"])"
	StarPins.pinned(pin) == Ok(url) and StarPins.pinned("${pin}\n${pin}") == Err(MissingOrAmbiguous)
		and StarPins.pinned("# ${pin}\nRocPackages([])") == Err(MissingOrAmbiguous)
		and StarPins.matches("app [target] { star: platform \"${url}\" }", url)
		and !StarPins.matches("# star: platform \"${url}\"\napp [target] { star: platform \"old\" }", url)
}

## Only a suite's roots name the runner. An example's suite has no fixed cases
## of its own, because its author's `macos.roc star` knows two roots.
expect StarPins.suite("tests/star/future/correctness.roc") and StarPins.suite("examples/music/tests/star/perf.roc") and !StarPins.suite("tests/star/host/Hosted.roc")
	and StarPins.suite("tests/star/ui/fixed.roc") and !StarPins.suite("examples/music/tests/star/fixed.roc")

expect StarPins.suites(["examples/todos/tests/star/correctness.roc", "tests/star/host/Hosted.roc", "tests/star/ui/correctness.roc", "tests/star/ui/perf.roc", "examples/todos/main.roc"])
	== Ok([
		{ name: "todos", cwd: "examples/todos", dir: "tests/star", files: ["correctness.roc"] },
		{ name: "ui", cwd: ".", dir: "tests/star/ui", files: ["correctness.roc", "perf.roc"] },
	])

## A folder that would run nothing, or would share another's output, is a mistake.
expect StarPins.suites(["tests/star/new/perf.roc"]) == Err("tests/star/new/ has no correctness.roc, so none of it would run.")
	and StarPins.suites(["tests/star/new/Model.roc"]) == Err("tests/star/new/ has no correctness.roc, so none of it would run.")
	and StarPins.suites(["tests/star/a/correctness.roc", "examples/a/tests/star/correctness.roc"]).is_err()
	and StarPins.suites([]).is_err()

expect StarPins.fixed_cases("{\"target\":\"a\",\"examples\":[{\"name\":\"empty\",\"outcome\":\"passed\"},{\"name\":\"long\"}]}") == Ok(2) and StarPins.fixed_cases("{\"examples\":[]}") == Ok(0) and StarPins.fixed_cases("{}") == Err(Unreadable)
