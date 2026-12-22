import cli.Cmd
import cli.OsStr
import cli.Path
import Build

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

	## The plan for each subject, in the same order.
	plans! : List(Subject) => Try(List(Plan), Str)
	plans! = |subjects| {
		var $followed = Dict.empty()
		var $inputs = []
		for subject in subjects {
			(files, followed) = follow!(subject.roots, $followed)?
			$followed = followed
			$inputs = $inputs.append((subject, Set.from_list(files.concat(subject.files)).to_list().sort_with(Build.compare)))
		}
		digests = digests!(Set.from_list($inputs.map(|(_, files)| files).join()).to_list())?
		printed = Cmd.new("env").capture!() ? |_| "Could not read the environment."
		variables = Reuse.environment(printed)
		Ok(
			$inputs.map(
				|(subject, files)| {
					lines = files.map(|path| "${digests.get(path) ?? "missing"}  ${path}")
					{ name: subject.name, text: Str.join_with(subject.facts.concat(variables).concat(lines), "\n") }
				},
			),
		)
	}

	## Whether this exact plan passed before and its output, if it has one,
	## is still the file that run wrote.
	current! : Plan, Str => Bool
	current! = |plan, output| {
		found = Path.read_utf8!(record_path(plan.name)) ?? ""
		present = output.is_empty() or (Path.is_file!(Path.utf8(output)) ?? Bool.False)
		found.starts_with(plan.text) and present and recorded!(plan, output) == Ok(found)
	}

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
	record! = |subject, plan, output| {
		if Reuse.plans!([subject])? != [plan] {
			return Ok({})
		}
		text = recorded!(plan, output)?
		Path.create_all!(Path.utf8("build/reuse")) ? |_| "Could not create build/reuse."
		Path.write_utf8!(record_path(plan.name), text).map_err(|_| "Could not record ${plan.name}.")
	}

	## The compiler's version and the digest of the program itself.
	tool! : Str, List(Str) => Try(Str, Str)
	tool! = |program, version_args| {
		path = (Cmd.new("which").args([OsStr.from_str(program)]).capture!() ? |_| "Could not find ${program}.").trim()
		version = Cmd.new(OsStr.from_str(program)).args(version_args.map(OsStr.from_str)).capture!() ? |_| "Could not read the version of ${program}."
		digests = digests!([path])?
		Ok("tool ${program} ${digests.get(path) ?? ""} ${version.trim()}")
	}

	## The files git tracks, or would track, below these paths.
	sources! : List(Str) => Try(List(Str), Str)
	sources! = |paths| {
		listed = Cmd.new("git").args(["ls-files", "--cached", "--others", "--exclude-standard", "--"].concat(paths).map(OsStr.from_str)).capture!() ? |_| "Could not list the files below ${Str.join_with(paths, ", ")}."
		present!(listed.split_on("\n"))
	}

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
		).sort_with(Build.compare)

	## What one Roc source can name: the words of its imports, or of the
	## whole file when it is a package or platform root, and its quoted
	## paths. A name that matches no file beside the source is ignored, so
	## it is safe for this to list too much.
	references : Str -> { modules : List(Str), paths : List(Str) }
	references = |source| {
		lines = source.split_on("\n").map(Str.trim).drop_if(|line| line.is_empty() or line.starts_with("#"))
		first = lines.first() ?? ""
		root = first.starts_with("package") or first.starts_with("platform")
		named = lines.keep_if(|line| root or line.starts_with("import "))
		quoted = lines.keep_if(|line| line.contains("\""))
		{
			modules: named.map(Reuse.words).join().keep_if(|word| Reuse.capitalised(word)),
			paths: quoted.map(|line| line.split_on("\"")).join().keep_if(|part| part.contains(".") and !part.contains(" ") and !part.contains("://") and !part.contains("$")),
		}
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

recorded! : Reuse.Plan, Str => Try(Str, Str)
recorded! = |plan, output| {
	if output.is_empty() {
		return Ok(plan.text)
	}
	digest = digests!([output])?.get(output) ? |_| "${output} is missing."
	Ok("${plan.text}\noutput ${digest}")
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
follow! : List(Str), Dict(Str, List(Str)) => Try((List(Str), Dict(Str, List(Str))), Str)
follow! = |roots, known| {
	var $known = known
	var $seen = Set.empty()
	var $queue = roots
	while !$queue.is_empty() {
		path = $queue.last() ?? ""
		$queue = $queue.drop_last(1)
		if !$seen.contains(path) {
			$seen = $seen.insert(path)
			next = match $known.get(path) {
				Ok(found) => found
				Err(_) => {
					found = imports!(path)?
					$known = $known.insert(path, found)
					found
				}
			}
			$queue = $queue.concat(next)
		}
	}
	Ok(($seen.to_list(), $known))
}

imports! : Str => Try(List(Str), Str)
imports! = |path| {
	if !path.ends_with(".roc") {
		return Ok([])
	}
	source = Path.read_utf8!(Path.utf8(path)) ? |_| "Could not read ${path}."
	{ modules, paths } = Reuse.references(source)
	candidates = modules.map(|name| Reuse.beside(path, "${name}.roc")).concat(paths.map(|written| Reuse.beside(path, written)))
	found = present!(Set.from_list(candidates).to_list())?
	if path == "platform/main.roc" {
		# A fingerprint describes a host and is not linked.
		linked = Reuse.generated!("platform/targets")?.drop_if(|file| file.ends_with(".fingerprint"))
		Ok(found.concat(linked))
	} else {
		Ok(found)
	}
}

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

## An app's imports, its packages and the files it embeds are all inputs.
expect {
	source = "app [main] {\n\tpf: platform \"../../../platform/main.roc\",\n}\n\nimport pf.Ui\nimport Store exposing [Row]\nimport src/Tar\nimport \"../assets/a.txt\" as a : Str\n\nlabel = \"Version 1.2\"\n"
	Reuse.references(source) == { modules: ["Ui", "Store", "Row", "src/Tar", "Str"], paths: ["../../../platform/main.roc", "../assets/a.txt"] }
}

## A package root names its modules without importing them.
expect Reuse.references("## The tool.\npackage [\n\tMeta,\n\tSpec,\n] {}\n").modules == ["Meta", "Spec"]

expect Reuse.beside("examples/todos/src/main.roc", "../logic/main.roc") == "examples/todos/logic/main.roc"
expect Reuse.beside("scripts/star.roc", "src/Tar.roc") == "scripts/src/Tar.roc"
expect Reuse.beside("a.roc", "../../b.roc") == "../../b.roc"

## A compiler switch in the environment is an input. The lock marker is not.
expect Reuse.environment("PATH=/bin\nROC_MACOS_HOST_TEST_LOCK=1\nSDKROOT=/sdk\nROC_CACHE=1\n") == ["ROC_CACHE=1", "SDKROOT=/sdk"]
