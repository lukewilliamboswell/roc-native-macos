import cli.Cmd
import cli.OsStr
import cli.Path

## Reuse a result while everything that went into it is unchanged. A record
## under `build/reuse/` holds the exact text that identified a passing run:
## the tools, the options, the environment and the digest of each input file.
## Only a pass is recorded, and only when the inputs are the same after the
## run as before it. Delete `build/reuse/` to run everything again.
Reuse := [].{

	## What a result depends on. `roots` are Roc files, whose imports are
	## followed. `files` are read by something else. `facts` are the
	## options and tool versions.
	Subject : { name : Str, roots : List(Str), files : List(Str), facts : List(Str) }

	Plan : { name : Str, text : Str }

	## What to record once a result has passed: its plan and its output.
	Pass : { subject : Subject, plan : Plan, output : Str }

	## What one Roc source leads to: the files whose own imports count too,
	## the files it names from the checkout's root, and a line for each path
	## that led to no file, so that a file appearing there is a change.
	Reach : { follow : List(Str), read : List(Str), missing : List(Str) }

	## The plan for each subject, in the same order.
	plans! : List(Subject) => Try(List(Plan), Str)
	plans! = |subjects| {
		var $followed = Dict.empty()
		var $tracked = []
		if subjects.any(|subject| !subject.roots.is_empty()) {
			$tracked = Reuse.sources!(["."])?
		}
		var $inputs = []
		for subject in subjects {
			{ files, missing, known } = follow!(subject.roots, $tracked, $followed)?
			$followed = known
			$inputs = $inputs.append((subject, Set.from_list(files.concat(subject.files)).to_list().sort_with(compare), missing))
		}
		digests = Reuse.digests!(Set.from_list($inputs.map(|(_, files, _)| files).join()).to_list())?
		printed = Cmd.new("env").capture!() ? |_| "Could not read the environment."
		variables = Reuse.environment(printed)
		Ok(
			$inputs.map(
				|(subject, files, missing)| {
					lines = files.map(|path| "${digests.get(path) ?? "missing"}  ${path}")
					{ name: subject.name, text: Str.join_with(subject.facts.concat(variables).concat(lines).concat(missing), "\n") }
				},
			),
		)
	}

	## Whether this exact plan passed before and its output, if it has one,
	## is still the file that run wrote.
	current! : Plan, Str => Bool
	current! = |plan, output| Reuse.current_all!([(plan, output)]) == [Bool.True]

	## The same for many at once, in the same order.
	current_all! : List((Plan, Str)) => List(Bool)
	current_all! = |wanted| {
		var $found = []
		for (plan, output) in wanted {
			$found = $found.append((plan, output, Reuse.recorded!(plan.name) ?? ""))
		}
		# Only an unchanged plan needs the digest of its output.
		digests = output_digests!($found.keep_if(|(plan, _, text)| text.starts_with(plan.text)).map(|(_, output, _)| output)) ?? Dict.empty()
		$found.map(|(plan, output, text)| !text.is_empty() and with_output(plan, output, digests) == Ok(text))
	}

	## The text of a recorded result, which begins with its facts.
	recorded! : Str => Try(Str, Str)
	recorded! = |name| Path.read_utf8!(record_path(name)).map_err(|_| "${name} has no recorded result.")

	## Forget a result before producing it again, so an interrupted or
	## failed run leaves nothing to reuse.
	forget! : Plan => Try({}, Str)
	forget! = |plan| {
		path = record_path(plan.name)
		if Path.exists!(path) ?? Bool.False {
			Path.delete!(path).map_err(|_| "Could not remove ${path.display()}.")
		} else {
			Ok({})
		}
	}

	## Record a pass, unless an input changed while it ran.
	record! : Subject, Plan, Str => Try({}, Str)
	record! = |subject, plan, output| Reuse.record_all!([{ subject, plan, output }])

	record_all! : List(Pass) => Try({}, Str)
	record_all! = |passes| {
		if passes.is_empty() {
			return Ok({})
		}
		again = Reuse.plans!(passes.map(|{ subject, .. }| subject))?
		same = List.map2(passes, again, |pass, plan| (pass, pass.plan == plan)).keep_if(|(_, unchanged)| unchanged).map(|(pass, _)| pass)
		digests = output_digests!(same.map(|{ output, .. }| output))?
		Path.create_all!(Path.utf8("build/reuse")) ? |_| "Could not create build/reuse."
		for { plan, output, .. } in same {
			text = with_output(plan, output, digests)?
			Path.write_utf8!(record_path(plan.name), text) ? |_| "Could not record ${plan.name}."
		}
		Ok({})
	}

	## The compiler's version and the digest of the program itself.
	tool! : Str, List(Str) => Try(Str, Str)
	tool! = |program, version_args| {
		path = (Cmd.new("which").args([OsStr.from_str(program)]).capture!() ? |_| "Could not find ${program}.").trim()
		version = Cmd.new(OsStr.from_str(program)).args(version_args.map(OsStr.from_str)).capture!() ? |_| "Could not read the version of ${program}."
		digests = Reuse.digests!([path])?
		Ok("tool ${program} ${digests.get(path) ?? ""} ${version.trim()}")
	}

	## The SHA-256 of each file, many to one `shasum`.
	digests! : List(Str) => Try(Dict(Str, Str), Str)
	digests! = |paths| {
		var $digests = Dict.empty()
		var $rest = paths
		while !$rest.is_empty() {
			batch = $rest.take_first(500)
			$rest = $rest.drop_first(500)
			printed = Cmd.new("shasum").args(["-a", "256", "--"].concat(batch).map(OsStr.from_str)).capture!() ? |_| "Could not take the digests of ${batch.first() ?? ""} and ${(batch.len() - 1).to_str()} others."
			for line in printed.split_on("\n") {
				match line.split_first("  ") {
					Ok({ before, after }) => {
						$digests = $digests.insert(after, before)
					}
					Err(_) => {}
				}
			}
		}
		Ok($digests)
	}

	## The files git tracks, or would track, below these paths.
	sources! : List(Str) => Try(List(Str), Str)
	sources! = |paths| {
		listed = Cmd.new("git").args(["ls-files", "--cached", "--others", "--exclude-standard", "--"].concat(paths).map(OsStr.from_str)).capture!() ? |_| "Could not list the files below ${Str.join_with(paths, ", ")}."
		present!(listed.split_on("\n"))
	}

	## The SHA-256 digest of each file that exists.
	file_digests! : List(Str) => Try(Dict(Str, Str), Str)
	file_digests! = |paths| digests!(present!(paths)?)

	## Every file below a directory of generated inputs, or none when it is absent.
	generated! : Str => Try(List(Str), Str)
	generated! = |dir| {
		if !(Path.is_dir!(Path.utf8(dir)) ?? Bool.False) {
			return Ok([])
		}
		listed = Cmd.new("find").args([dir, "-type", "f"].map(OsStr.from_str)).capture!() ? |_| "Could not list the files below ${dir}."
		present!(listed.split_on("\n"))
	}

	## The variables that can change what a build or a run does. The
	## harness's own lock markers cannot.
	environment : Str -> List(Str)
	environment = |printed|
		printed.split_on("\n").keep_if(
			|line| {
				name = line.split_on("=").first() ?? ""
				(name.starts_with("ROC_") and !name.starts_with("ROC_MACOS_"))
					or name.starts_with("QUINT_")
					or name.starts_with("SWIFT_")
					or ["DEVELOPER_DIR", "SDKROOT", "TOOLCHAINS", "MACOSX_DEPLOYMENT_TARGET", "CPATH", "C_INCLUDE_PATH", "LIBRARY_PATH", "NODE_OPTIONS"].contains(name)
			},
		).sort_with(compare)

	## What one Roc source can name: the words of its imports, or of the
	## whole file when it is a package or platform root, and its quoted
	## paths. It is safe for this to list too much. `patterns` are paths
	## that the source completes as it runs, with `*` for each such part.
	references : Str -> { modules : List(Str), paths : List(Str), patterns : List(Str) }
	references = |source| {
		lines = source.split_on("\n").map(Str.trim).drop_if(|line| line.is_empty() or line.starts_with("#"))
		first = lines.first() ?? ""
		root = first.starts_with("package") or first.starts_with("platform")
		named = lines.keep_if(|line| root or line.starts_with("import "))
		quoted = lines.keep_if(|line| line.contains("\""))
		written = quoted.map(|line| line.split_on("\"")).join().keep_if(|part| part.contains(".") and !part.contains(" ") and !part.contains("://") and !part.contains("\\") and !part.contains("<"))
		{
			modules: named.map(Reuse.words).join().keep_if(|word| Reuse.capitalised(word)),
			paths: written.drop_if(|part| part.contains("$")),
			patterns: written.keep_if(|part| part.contains("/") and part.contains("\${")).map(Reuse.pattern),
		}
	}

	## `queries/${name}.sql` as `queries/*.sql`.
	pattern : Str -> Str
	pattern = |part| {
		pieces = part.split_on("\${")
		rest = pieces.drop_first(1).map(
			|piece| match piece.split_first("}") {
				Ok({ after, .. }) => "*${after}"
				Err(_) => "*"
			},
		)
		Str.join_with(pieces.take_first(1).concat(rest), "")
	}

	## Whether a path has a pattern's directory, beginning and end. The
	## directory must be written out, or the pattern says too little.
	matches : Str, Str -> Bool
	matches = |wanted, path| {
		pieces = wanted.split_on("*")
		start = pieces.first() ?? ""
		end = pieces.last() ?? ""
		start.contains("/") and path.starts_with(start) and path.ends_with(end) and path.count_utf8_bytes() >= start.count_utf8_bytes() + end.count_utf8_bytes()
	}

	words : Str -> List(Str)
	words = |line| {
		spaced = [".", ",", "[", "]", "{", "}", "(", ")", ":", "\t"].fold(line, |text, mark| text.replace_each(mark, " "))
		spaced.split_on(" ").drop_if(Str.is_empty)
	}

	capitalised : Str -> Bool
	capitalised = |word| {
		name = word.split_on("/").last() ?? ""
		match name.to_utf8() {
			[byte, ..] => byte >= 'A' and byte <= 'Z'
			[] => Bool.False
		}
	}

	## A path written in a file, from the checkout's root.
	beside : Str, Str -> Str
	beside = |file, written| {
		if written.starts_with("/") {
			return written
		}
		dir = file.split_on("/").drop_last(1)
		parts = written.split_on("/").fold(
			dir,
			|kept, part| match part {
				"." | "" => kept
				".." => match kept.last() {
					Ok(name) if name != ".." => kept.drop_last(1)
					_ => kept.append("..")
				}
				_ => kept.append(part)
			},
		)
		Str.join_with(parts, "/")
	}
}

record_path : Str -> Path.Path
record_path = |name| Path.utf8("build/reuse/${name.replace_each("/", "+")}.txt")

## What a passing run records. An output that is a database includes the log
## beside it, unless the log is empty, as a reader leaves it.
with_output : Reuse.Plan, Str, Dict(Str, Str) -> Try(Str, Str)
with_output = |plan, output, digests| {
	if output.is_empty() {
		return Ok(plan.text)
	}
	digest = digests.get(output) ? |_| "${output} is missing."
	log = digests.get("${output}-wal") ?? empty_digest
	Ok("${plan.text}\noutput ${digest}${if (log == empty_digest) "" else " ${log}"}")
}

empty_digest = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

output_digests! : List(Str) => Try(Dict(Str, Str), Str)
output_digests! = |outputs| {
	logs = outputs.keep_if(|path| path.ends_with(".db")).map(|path| "${path}-wal")
	Reuse.digests!(present!(outputs.concat(logs))?)
}

present! : List(Str) => Try(List(Str), Str)
present! = |paths| {
	var $found = []
	for path in paths {
		if !path.is_empty() and (Path.is_file!(Path.utf8(path)) ?? Bool.False) {
			$found = $found.append(path)
		}
	}
	Ok($found)
}

## Follow imports from each root. A file is read once however many subjects
## reach it. A platform also links everything under its `targets/`.
follow! : List(Str), List(Str), Dict(Str, Reuse.Reach) => Try({ files : List(Str), missing : List(Str), known : Dict(Str, Reuse.Reach) }, Str)
follow! = |roots, tracked, known| {
	var $known = known
	var $seen = Set.empty()
	var $read = []
	var $missing = []
	var $queue = roots
	while !$queue.is_empty() {
		path = $queue.last() ?? ""
		$queue = $queue.drop_last(1)
		if !$seen.contains(path) {
			$seen = $seen.insert(path)
			next = match $known.get(path) {
				Ok(found) => found
				Err(_) => {
					found = reach!(path, tracked)?
					$known = $known.insert(path, found)
					found
				}
			}
			$queue = $queue.concat(next.follow)
			$read = $read.concat(next.read)
			$missing = $missing.concat(next.missing)
		}
	}
	Ok({ files: $seen.to_list().concat($read), missing: Set.from_list($missing).to_list().sort_with(compare), known: $known })
}

## A path beside the source is a module, a package or an embedded file. One
## from the checkout's root is a file that a script reads. Files under
## `build/` are results, which a subject names itself.
reach! : Str, List(Str) => Try(Reuse.Reach, Str)
reach! = |path, tracked| {
	if !path.ends_with(".roc") {
		return Ok({ follow: [], read: [], missing: [] })
	}
	source = Path.read_utf8!(Path.utf8(path)) ? |_| "Could not read ${path}."
	{ modules, paths, patterns } = Reuse.references(source)
	written = Set.from_list(paths).to_list().map(|text| { text, near: Reuse.beside(path, text) })
	beside = present!(Set.from_list(modules.map(|name| Reuse.beside(path, "${name}.roc")).concat(written.map(|{ near, .. }| near))).to_list())?
	rest = written.drop_if(|{ near, text }| beside.contains(near) or !text.contains("/") or text.starts_with("build/"))
	named = present!(rest.map(|{ text, .. }| text))?
	matched = patterns.map(|wanted| { wanted, files: tracked.keep_if(|file| Reuse.matches(wanted, file)) })
	missing = rest.drop_if(|{ text, .. }| named.contains(text)).map(|{ text, .. }| "missing ${text} named in ${path}")
		.concat(matched.keep_if(|{ files, .. }| files.is_empty()).map(|{ wanted, .. }| "no file for ${wanted} named in ${path}"))
	linked = if path == "platform/main.roc" {
		# A fingerprint describes a host and is not linked.
		Reuse.generated!("platform/targets")?.drop_if(|file| file.ends_with(".fingerprint"))
	} else {
		[]
	}
	Ok({ follow: beside.concat(linked), read: named.concat(matched.map(|{ files, .. }| files).join()), missing })
}

compare : Str, Str -> [Before, Same, After]
compare = |a, b| compare_bytes(a.to_utf8(), b.to_utf8())

compare_bytes : List(U8), List(U8) -> [Before, Same, After]
compare_bytes = |a, b|
	match (a, b) {
		([], []) => Same
		([], _) => Before
		(_, []) => After
		([x, .. as xs], [y, .. as ys]) => if (x < y) Before else if (x > y) After else compare_bytes(xs, ys)
	}

## The paths below name no real file, or it would count as one that this
## module reads.
##
## An app's imports, its packages and the files it embeds are all inputs.
expect {
	source = "app [main] {\n\tpf: platform \"../../../deck/main.roc\",\n}\n\nimport pf.Ui\nimport Store exposing [Row]\nimport src/Tar\nimport \"../assets/a.txt\" as a : Str\n\nlabel = \"Version 1.2\"\n"
	Reuse.references(source) == { modules: ["Ui", "Store", "Row", "src/Tar", "Str"], paths: ["../../../deck/main.roc", "../assets/a.txt"], patterns: [] }
}

## A path from the checkout's root counts, whole or completed as it runs.
expect {
	{ paths, patterns, .. } = Reuse.references("read!(\"notes/queries/gate.sql\")\nread!(\"notes/queries/\${name}.sql\")\n")
	paths == ["notes/queries/gate.sql"] and patterns == ["notes/queries/*.sql"]
}

expect Reuse.matches("notes/queries/*.sql", "notes/queries/frames.sql") and !Reuse.matches("notes/queries/*.sql", "notes/a.md") and !Reuse.matches("*/main.roc", "demo/main.roc")

## A package root names its modules without importing them.
expect Reuse.references("## The tool.\npackage [\n\tMeta,\n\tSpec,\n] {}\n").modules == ["Meta", "Spec"]

expect Reuse.beside("demo/src/main.roc", "../logic/main.roc") == "demo/logic/main.roc"
expect Reuse.beside("demo/star.roc", "src/Tar.roc") == "demo/src/Tar.roc"
expect Reuse.beside("a.roc", "../../b.roc") == "../../b.roc"

## A compiler switch in the environment is an input. The lock marker is not.
expect Reuse.environment("PATH=/bin\nROC_MACOS_HOST_TEST_LOCK=1\nSDKROOT=/sdk\nROC_CACHE=1\n") == ["ROC_CACHE=1", "SDKROOT=/sdk"]
