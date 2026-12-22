import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stdout
import Spec
import SpecCase
import SpecRun

## What findings.sql says about each recording, and rises.sql against a
## recording of an earlier commit. The queries judge. This runs them, adds up
## their verdicts and prints them.
CaptureTimes := [].{

	## A row of rises.sql.
	Rise : { verdict : Str, change : Str, turn_id : Str, what : Str, text : Str }

	## The recordings of one commit and build profile. `accepted` is whether
	## this commit has kept its own set, which accepts the work that rose.
	Kept : { path : Str, commit : Str, found : Bool, accepted : Bool }
	Earlier : [NothingKept, New, NotComparable(Str), Compared(List(Rise))]

	## `broken` says why a recording could not be judged. `first` holds the
	## failures of a first recording when the spec passed on running again.
	Judged : { run : SpecCase.Recording, findings : List(SpecRun.Finding), earlier : Earlier, broken : List(Str), first : List(Str) }

	rises : Judged -> List(Rise)
	rises = |{ earlier, .. }| match earlier {
		Compared(rows) => rows
		_ => []
	}

	## The freezes that no limit accepts, and every time that rose. A freeze
	## that is not new still fails until a limit names its fix. gate.sql
	## fails the rows for native work.
	times : Judged -> List(Str)
	times = |judged|
		SpecRun.frozen(judged.findings).map(|item| item.text)
			.concat(CaptureTimes.rises(judged).keep_if(|rise| rise.verdict == "fails" and rise.change != "more work").map(|rise| rise.text))

	## The counts of work that rose.
	work : Judged -> List(Str)
	work = |judged| CaptureTimes.rises(judged).keep_if(|rise| rise.verdict == "fails" and rise.change == "more work").map(|rise| rise.text)

	furthest : Judged -> F64
	furthest = |item| item.findings.map(|finding| F64.from_str(finding.times) ?? 0).max() ?? 0

	shown : SpecCase.Recording -> Str
	shown = |run| "${run.example}/${run.spec}"

	## Whether two texts of a spec make the host do the same. What a spec
	## accepts in its recording changes nothing that it does.
	same_steps : Str, Str -> Bool
	same_steps = |a, b|
		match (Spec.parse(a), Spec.parse(b)) {
			(Ok(before), Ok(after)) => before.setup.sizes == after.setup.sizes and Spec.lower(before) == Spec.lower(after)
			_ => Bool.False
		}

	## The spec's file, whichever of its sizes this run had.
	source_path : SpecCase.Recording -> Str
	source_path = |run| "${run.example}/${SpecRun.source_file(run.spec)}"

	git! : List(Str) => Try(Str, Str)
	git! = |args| Cmd.new("git").args(args.map(OsStr.from_str)).capture!().map_ok(Str.trim).map_err(|_| "git ${Str.join_with(args, " ")} failed.")

	## The tree of every file git tracks or would track, as it is now. It
	## leaves the checkout's own index alone.
	tree! : () => Try(Str, Str)
	tree! = || {
		index = CaptureTimes.git!(["rev-parse", "--path-format=absolute", "--git-path", "index"])?
		copy = "${CaptureTimes.git!(["rev-parse", "--show-toplevel"])?}/build/observatory.index"
		Path.create_all!(Path.utf8("build")) ? |_| "Could not create build/."
		Path.copy!(Path.utf8(index), Path.utf8(copy)) ? |_| "Could not copy the git index."
		var $tree = ""
		for args in [["add", "--all"], ["write-tree"]] {
			$tree = Cmd.new("git").args(args.map(OsStr.from_str)).env("GIT_INDEX_FILE", OsStr.from_str(copy)).capture!() ? |_| "git ${Str.join_with(args, " ")} failed."
		}
		_ = Path.delete!(Path.utf8(copy))
		Ok($tree.trim())
	}

	## Every worktree shares the sets in the Git directory.
	set! : Str, Str => Try(Kept, Str)
	set! = |revision, profile| {
		sets = CaptureTimes.git!(["rev-parse", "--path-format=absolute", "--git-common-dir"])?
		commit = CaptureTimes.git!(["rev-parse", "--short=8", revision])?
		path = "${sets}/observatory-sets/${commit}-${profile}"
		Ok({ path, commit, found: Path.is_dir!(Path.utf8(path)) ?? Bool.False, accepted: Bool.False })
	}

	## The set of the nearest earlier commit that has one. A checkout with
	## changes comes after its commit, and one without them is its commit.
	nearest! : Str => Try(Kept, Str)
	nearest! = |profile| {
		here = CaptureTimes.set!("HEAD", profile)?
		clean = CaptureTimes.git!(["status", "--porcelain"])?.is_empty()
		skip = if (clean) "1" else "0"
		for commit in CaptureTimes.git!(["log", "-n", "500", "--skip=${skip}", "--abbrev=8", "--format=%h"])?.split_on("\n") {
			path = here.path.replace_each("/${here.commit}-", "/${commit}-")
			if !commit.is_empty() and (Path.is_dir!(Path.utf8(path)) ?? Bool.False) {
				return Ok({ path, commit, found: Bool.True, accepted: clean and here.found })
			}
		}
		Ok({ ..here, found: Bool.False })
	}

	in_set : Kept, SpecCase.Recording -> Str
	in_set = |set, run| "${set.path}/${run.capture_path.split_on("/").last() ?? ""}"

	## Compare a recording with the set's. An error means that nothing is
	## known, which is not the same as nothing having risen.
	compare! : Kept, SpecCase.Recording, Str => Try(Try(Earlier, Str), _)
	compare! = |set, run, source| {
		if !set.found {
			return Ok(Ok(NothingKept))
		}
		if !(Path.exists!(Path.utf8(CaptureTimes.in_set(set, run)))?) {
			return Ok(Ok(New))
		}
		# Opening a recording as immutable leaves no files beside it.
		before = "file:${CaptureTimes.in_set(set, run).replace_each("%", "%25").replace_each("?", "%3f").replace_each("#", "%23")}?immutable=1"
		match CaptureTimes.git!(["show", "${set.commit}:${CaptureTimes.source_path(run)}"]) {
			Ok(earlier) if CaptureTimes.same_steps(earlier, source) => {}
			Ok(_) => return Ok(Ok(NotComparable("the spec's steps changed")))
			Err(_) => return Ok(Ok(NotComparable("${set.commit} has no such spec")))
		}
		schema = "SELECT value FROM metadata WHERE key = 'schema_version';"
		match (SpecCase.query!(before, schema), SpecCase.query!(run.capture_path, schema)) {
			(Ok(a), Ok(b)) if a != b => return Ok(Ok(NotComparable("the capture schema changed")))
			_ => {}
		}
		sql = Path.read_utf8!(Path.utf8("observatory/queries/rises.sql"))?
		Ok(
			match SpecCase.query!(before, "ATTACH '${run.capture_path.replace_each("'", "''")}' AS other;\n${sql}") {
				Ok(rows) => CaptureTimes.compared(rows)
				Err(message) => Err("rises.sql failed (${message})")
			},
		)
	}

	## The rows of rises.sql, read with sqlite3 -tabs.
	compared : List(Str) -> Try(Earlier, Str)
	compared = |rows| {
		if rows.is_empty() {
			return Err("rises.sql returned nothing")
		}
		var $rises = []
		for row in rows {
			match row.split_on("\t") {
				[status, reason, ..] if status != "complete" => return Err("the evidence to compare is ${status} (${reason})")
				[_, _, "", ..] => {}
				[_, _, "not comparable", _, _, _, reason, _, _] => return Ok(NotComparable(reason))
				[_, _, verdict, change, place, turn_id, what, was, now] => {
					$rises = $rises.append({ verdict, change, turn_id, what, text: "${change} at ${place}: ${what}${if (was.is_empty()) "" else " ${was} -> ${now}"}" })
				}
				_ => return Err("rises.sql returned the row ${Str.inspect(row)}")
			}
		}
		Ok(Compared($rises))
	}

	judge! : Kept, SpecCase.Recording => Try(Judged, _)
	judge! = |set, run| {
		source = Path.read_utf8!(Path.utf8(CaptureTimes.source_path(run)))?
		sql = Path.read_utf8!(Path.utf8("observatory/queries/findings.sql"))?
		found = match SpecCase.query!(run.capture_path, sql) {
			Ok(rows) => SpecRun.findings(rows)
			Err(message) => Err("findings.sql failed (${message})")
		}
		earlier = CaptureTimes.compare!(set, run, source)?
		problem = |result| match result {
			Err(message) => ["${message}, so ${run.capture_path} was not judged"]
			Ok(_) => []
		}
		Ok({ run, findings: found ?? [], earlier: earlier ?? NotComparable("it could not be read"), broken: problem(found).concat(problem(earlier)), first: [] })
	}

	## CI has no kept set and a slower, shared Mac, so there times only warn.
	warns_only! : () => Bool
	warns_only! = || (Env.var_str!(OsStr.from_str("CI")) ?? "") != ""

	print! : Kept, List(Judged) => Try({}, _)
	print! = |set, judged| {
		more = |rows| if (rows.is_empty()) "" else " and ${rows.len().to_str()} more"
		named = |choose| judged.map(|item| choose(item).map(|text| "  ${CaptureTimes.shown(item.run)}${text}")).join()
		fresh = named(|item| if (item.earlier == New) [""] else [])
		unlike = named(
			|item| match item.earlier {
				NotComparable(reason) => [": ${reason}"]
				_ => []
			},
		)
		first_of = |texts| match texts {
			[first, .. as rest] => [": ${first}${more(rest)}"]
			[] => []
		}
		rises_of = |verdict| named(|item| first_of(CaptureTimes.rises(item).keep_if(|rise| rise.verdict == verdict).map(|rise| rise.text)))
		looks = judged.map(|item| CaptureTimes.rises(item).keep_if(|rise| rise.verdict == "look").map(|rise| (CaptureTimes.shown(item.run), rise))).join()
		# Most specs leave out the same counters, so each list prints once.
		unshared = looks.keep_if(|(_, rise)| rise.change == "other counters").map(|(_, rise)| rise.what)
		counters = unshared.fold([], |seen, what| if (seen.contains(what)) seen else seen.append(what))
			.map(|what| "  ${unshared.count_if(|other| other == what).to_str()} specs: ${what}")
		findings_of = |verdict| named(|item| item.findings.keep_if(|finding| finding.verdict == verdict).map(|finding| ": ${finding.text}"))
		worst_first = judged.sort_with(|a, b| if (CaptureTimes.furthest(a) > CaptureTimes.furthest(b)) Before else if (CaptureTimes.furthest(a) < CaptureTimes.furthest(b)) After else Same)
		missed = worst_first.map(|item| first_of(item.findings.keep_if(|finding| finding.kind != "limit").map(|finding| finding.text)).map(|text| "  ${CaptureTimes.shown(item.run)}${text}")).join()
		gone = CaptureTimes.gone!(set)?
		compared_count = judged.count_if(
			|item| match item.earlier {
				Compared(_) => Bool.True
				_ => Bool.False
			},
		)
		if set.found {
			Stdout.line!("Compared ${compared_count.to_str()} of ${judged.len().to_str()} specs with ${set.path}: ${fresh.len().to_str()} new, ${unlike.len().to_str()} not comparable, ${gone.len().to_str()} gone.")?
		} else {
			Stdout.line!("No earlier recordings to compare with, at ${set.path} or for an earlier commit.")?
		}
		for (title, lines) in [
			("Not comparable", unlike),
			("New, with no earlier recording", if (compared_count == 0) [] else fresh),
			("Gone", gone),
			("Over a time target (roc run macos observe CAPTURE findings)", missed),
			("Accepted by a limit in the spec, until its fix lands", findings_of("accepted")),
			("Risen since ${set.commit}${if (set.accepted) ", with more work accepted by this commit's own set" else ""} (roc run macos observe EARLIER compare CAPTURE)", rises_of("fails")),
			("As slow in ${set.commit}, and still to fix", rises_of("known")),
			("Requests answered in another order, or another number of jobs ran", looks.keep_if(|(_, rise)| rise.change != "other counters").map(|(name, rise)| "  ${name}: ${rise.text}")),
			("Counters that are not in both recordings, so not compared", counters),
			("Failed at first, then passed when it ran again", named(|item| item.first.map(|text| ": ${text}"))),
			("Fails on this Mac, and only warns on CI", named(|item| CaptureTimes.times(item).map(|text| ": ${text}"))),
			("No longer near a freeze, so remove the limit", findings_of("unneeded")),
		] {
			if !lines.is_empty() {
				Stdout.line!("${title}: ${lines.len().to_str()}\n${Str.join_with(lines, "\n")}")?
			}
		}
		Ok({})
	}

	## Each spec of the earlier commit that was recorded and no longer exists.
	gone! : Kept => Try(List(Str), _)
	gone! = |set| {
		var $gone = []
		if !set.found {
			return Ok([])
		}
		kept = (Path.list!(Path.utf8(set.path)) ?? []).map(|path| path.display().split_on("/").last() ?? "")
		stem = |name| SpecRun.source_file("${name.drop_suffix(".db")}.scm")
		for path in (CaptureTimes.git!(["ls-tree", "-r", "--name-only", set.commit, "--", "examples", "bench", "tests/apps"]) ?? "").split_on("\n").keep_if(|line| line.ends_with(".scm")) {
			if !(Path.exists!(Path.utf8(path))?) {
				match path.split_first("/tests/specs/") {
					Ok({ before, after }) if kept.any(|name| stem(name) == stem(SpecCase.capture(before, "tests/specs/${after}"))) => {
						$gone = $gone.append("  ${path}")
					}
					_ => {}
				}
			}
		}
		Ok($gone)
	}

	## What the last whole run recorded: the tree it ran on, how it ended and
	## the work that rose. `Rose` failed for that work and nothing else.
	Run : { profile : Str, tree : Str, ended : [Passed, Rose, Failed], rises : List(Str), runs : List(SpecCase.Recording) }

	run_text : Run -> Str
	run_text = |{ profile, tree, ended, rises: rose, runs }| {
		verdict = match ended {
			Passed => "passed"
			Rose => "rose"
			Failed => "failed"
		}
		Str.join_with(
			["${profile}\t${tree}\t${verdict}"]
				.concat(rose.map(|text| "rose\t${text.replace_each("\t", " ").replace_each("\n", " ")}"))
				.concat(runs.map(|item| "${item.example}\t${item.spec}\t${item.capture_path}")),
			"\n",
		)
	}

	read_run : Str -> Try(Run, [NoRun])
	read_run = |text| {
		(head, rows) = match text.split_on("\n") {
			[first, .. as rest] => (first, rest)
			_ => return Err(NoRun)
		}
		(profile, tree, ended) = match head.split_on("\t") {
			[named, id, "passed"] => (named, id, Passed)
			[named, id, "rose"] => (named, id, Rose)
			[named, id, "failed"] => (named, id, Failed)
			_ => return Err(NoRun)
		}
		var $rises = []
		var $runs = []
		for row in rows {
			match row.split_on("\t") {
				["rose", rise] => {
					$rises = $rises.append(rise)
				}
				[example, spec, capture_path] => {
					$runs = $runs.append({ example, spec, capture_path })
				}
				_ => return Err(NoRun)
			}
		}
		Ok({ profile, tree, ended, rises: $rises, runs: $runs })
	}

	## Whether a run's recordings may stand for a commit. `changes` is what
	## differs from the run's tree to the commit's. A run without the link
	## input lock built its own linker inputs, which no recording depends on.
	keepable : Run, List(Str) -> Try({}, Str)
	keepable = |{ ended, tree, .. }, changes| {
		others = changes.drop_if(|line| line.is_empty() or line == "A\tlink-inputs.lock.json")
		if ended == Failed {
			Err("The last run failed, so its recordings are not kept.")
		} else if tree.is_empty() {
			Err("Files changed during the last run, so its recordings are of no one tree.")
		} else if !others.is_empty() {
			Err("The last run was not of this commit's files: ${Str.join_with(others.take_first(5).map(|line| line.split_on("\t").last() ?? line), ", ")} differ.")
		} else {
			Ok({})
		}
	}

	## Keep these recordings as a new set. Each becomes one file.
	keep! : Kept, List(SpecCase.Recording) => Try({}, _)
	keep! = |set, runs| {
		next = { ..set, path: "${set.path}.next" }
		if Path.exists!(Path.utf8(next.path))? {
			Path.delete_all!(Path.utf8(next.path))?
		}
		Path.create_all!(Path.utf8(next.path))?
		for run in runs {
			_ = SpecCase.query!(run.capture_path, "VACUUM INTO '${CaptureTimes.in_set(next, run).replace_each("'", "''")}';") ? |message| KeepFailed(message)
		}
		Path.rename!(Path.utf8(next.path), Path.utf8(set.path))
	}
}

expect {
	freeze = { verdict: "fails", kind: "freeze", place: "event 7", turn_id: "9", measured: "whole turn", times: "12", text: "freeze" }
	work_row = { ..freeze, kind: "work" }
	rise = |verdict, change, turn_id, what| { verdict, change, turn_id, what, text: "${change} ${what}" }
	judged = |findings, rows| { run: { example: "a", spec: "b", capture_path: "" }, findings, earlier: Compared(rows), broken: [], first: [] }
	both = |findings, rows| (CaptureTimes.times(judged(findings, rows)), CaptureTimes.work(judged(findings, rows)))
	both([freeze, work_row, { ..freeze, verdict: "accepted" }, { ..freeze, verdict: "look", kind: "miss" }], []) == (["freeze"], [])
		and both([freeze], [rise("known", "still slow", "9", "whole turn")]) == (["freeze"], [])
		and both([], [rise("fails", "more work", "9", "allocations"), rise("fails", "new miss", "9", "whole turn"), rise("fails", "slower", "9", "main thread"), rise("look", "other order", "", "")]) == (["new miss whole turn", "slower main thread"], ["more work allocations"])
}
expect {
	row = |cells| Str.join_with(["complete", "ok"].concat(cells), "\t")
	CaptureTimes.compared([row(["", "", "", "", "", "", ""])]) == Ok(Compared([]))
		and CaptureTimes.compared([row(["fails", "more work", "event 1", "4", "allocations", "10", "40"])]) == Ok(Compared([{ verdict: "fails", change: "more work", turn_id: "4", what: "allocations", text: "more work at event 1: allocations 10 -> 40" }]))
		and CaptureTimes.compared([row(["not comparable", "", "", "", "event turns: 1 before, 2 after", "", ""])]) == Ok(NotComparable("event turns: 1 before, 2 after"))
		and [[], ["partial: 1 omitted\tbefore syncs=partial\t\t\t\t\t\t\t"], ["complete"]].all(|rows| CaptureTimes.compared(rows).is_err())
}
expect {
	run = { profile: "dev", tree: "abc", ended: Rose, rises: ["a/b: more work"], runs: [{ example: "a", spec: "b", capture_path: "c" }] }
	lock = "A\tlink-inputs.lock.json"
	CaptureTimes.read_run(CaptureTimes.run_text(run)) == Ok(run)
		and CaptureTimes.read_run("") == Err(NoRun)
		and CaptureTimes.keepable(run, [""]) == Ok({})
		and CaptureTimes.keepable({ ..run, ended: Passed }, [lock]) == Ok({})
		and CaptureTimes.keepable({ ..run, ended: Failed }, []).is_err()
		and CaptureTimes.keepable({ ..run, tree: "" }, []).is_err()
		and CaptureTimes.keepable(run, [lock, "M\thost/a.swift"]).is_err()
}
expect {
	spec = |rules, ms| "; why\n(test \"a\" ${rules}\n  ; note\n  (steps (wait ${ms})))\n"
	limits = "(limits (event 1 :whole-turn 20 :fix \"a.md\"))"
	CaptureTimes.same_steps(spec("", "1"), spec(limits, "1")) and !CaptureTimes.same_steps(spec("", "1"), spec("", "2"))
}
