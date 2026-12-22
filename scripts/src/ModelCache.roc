import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import Programs
import Reuse

## Reuse the search of a model that has not changed. An archive under the
## Git directory, which every worktree of the repository shares, holds the
## traces of one passing search. Its name is the digest of everything the
## search depended on: the model, the pinned Quint and evaluator, the
## commands and the environment. Only a complete search is saved, and it is
## renamed into place, so another worktree never sees part of one. Delete
## `quint-searches` in the Git directory to search every model again.
ModelCache := [].{

	## A cached search. `archive` exists once the search has passed.
	Search : { name : Str, subject : Reuse.Subject, plan : Reuse.Plan, archive : Str }

	## The search for each model with these commands, in the same order.
	searches! : List({ name : Str, commands : List(Str) }) => Try(List(Search), Str)
	searches! = |models| {
		git = Cmd.new("git").args(["rev-parse", "--path-format=absolute", "--git-common-dir"]).capture!() ? |_| "Could not find the Git directory."
		store = "${git.trim()}/quint-searches"
		Path.create_all!(Path.utf8(store)) ? |_| "Could not create ${store}."
		every = Reuse.sources!(["models/*.qnt"])?
		var $subjects = []
		for { name, commands } in models {
			file = "models/${name}.qnt"
			source = Path.read_utf8!(Path.utf8(file)) ? |_| "Could not read ${file}."
			# A model that imports another file depends on all of them.
			files = if (ModelCache.imports_files(source)) every else [file]
			$subjects = $subjects.append({ name: "search/${name}", roots: [], files: files.concat(["models/package.json", "models/package-lock.json", "models/evaluator.sha256"]), facts: commands })
		}
		plans = Reuse.plans!($subjects)?
		var $searches = []
		for ({ name, .. }, (subject, plan)) in List.map2(models, List.map2($subjects, plans, |a, b| (a, b)), |a, b| (a, b)) {
			$searches = $searches.append({ name, subject, plan, archive: "${store}/${digest!(plan.text)?}.tar.gz" })
		}
		Ok($searches)
	}

	imports_files : Str -> Bool
	imports_files = |source| source.split_on("\n").any(|line| line.contains(" from \""))

	## The full gate searches and replays every model whatever passed before.
	ignored! : () => Bool
	ignored! = || (Env.var_str!(OsStr.from_str(Programs.from_clean_variable)) ?? "") == "1"

	## Save the traces in `root/name`. A search whose inputs changed while it
	## ran has no single input to record it under.
	save! : Search, Str => Try({}, Str)
	save! = |{ name, subject, plan, archive }, root| {
		if Reuse.plans!([subject])? != [plan] {
			return Err("An input changed during the search of ${name}. Run it again.")
		}
		part = (Cmd.new("/usr/bin/mktemp").args([OsStr.from_str("${archive}.XXXXXXXX")]).capture!() ? |_| "Could not create a file beside ${archive}.").trim()
		tar!(["-czf", part, "-C", root, name], "Could not save the traces of ${name}.")?
		Path.rename!(Path.utf8(part), Path.utf8(archive)).map_err(|_| "Could not write ${archive}.")
	}

	restore! : Search, Str => Try({}, Str)
	restore! = |{ name, archive, .. }, root|
		tar!(["-xzf", archive, "-C", root], "Could not read the traces of ${name}. Delete ${archive} and run again.")

	## Everything the replay of one model depends on: its new and saved
	## traces, and what the Swift test runner is built from.
	replay! : Search, List(Str), List(Str) => Try(Reuse.Subject, Str)
	replay! = |{ name, archive, .. }, host, facts| {
		saved = Reuse.generated!("models/traces/${name}")?
		Ok({ name: "replay/${name}", roots: ["scripts/host_tests.roc"], files: host.concat(saved).append(archive), facts })
	}

	tools! : () => Try(List(Str), Str)
	tools! = || {
		xcode = Cmd.new("xcodebuild").args(["-version"]).capture!() ?? ""
		system = Cmd.new("sw_vers").args(["-buildVersion"]).capture!() ?? ""
		Ok([Reuse.tool!("swiftc", ["--version"])?, Reuse.tool!("zig", ["version"])?, "xcode ${xcode.trim()}", "macOS ${system.trim()}"])
	}
}

tar! : List(Str), Str => Try({}, Str)
tar! = |args, problem| {
	result = Cmd.new("/usr/bin/tar").args(args.map(OsStr.from_str)).run!() ? |_| problem
	if (result.status == Exited(0)) Ok({}) else Err(problem)
}

digest! : Str => Try(Str, Str)
digest! = |text| {
	result = Cmd.new("shasum").args(["-a", "256"]).stdin(Bytes(text.to_utf8())).run!() ? |_| "Could not start shasum."
	match Str.from_utf8_lossy(result.stdout_bytes).split_first(" ") {
		Ok({ before, .. }) if result.status == Exited(0) and before.count_utf8_bytes() == 64 => Ok(before)
		_ => Err("Could not take the digest of a search.")
	}
}

expect ModelCache.imports_files("  import a.*\n  import b as c from \"./b\"") and !ModelCache.imports_files("  import a.*\n")
