#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import src/CaptureTimes

## The recordings of the last whole `check`, as a set in the Git directory.
##
##     blueprint run captures -- keep               # as the set of this commit
##     blueprint run captures -- compare [COMMIT]   # with the set of COMMIT
##
## `keep` refuses a run that failed or whose files are not the commit's. A run
## that failed only because counts of work rose is kept, which accepts them.
## `check` compares with the set of the nearest earlier commit. Compare with
## an older one now and then to see small rises add up.
main! : List(OsStr) => Try({}, _)
main! = |raw_args| {
	(keeping, revision) = match raw_args.map(OsStr.display).drop_if(|arg| arg == "--") {
		["keep"] => (Bool.True, "HEAD")
		["compare"] => (Bool.False, "")
		["compare", commit] => (Bool.False, commit)
		_ => return stop!("Use `captures -- keep` or `captures -- compare [COMMIT]`.")
	}
	run = CaptureTimes.read_run(Path.read_utf8!(Path.utf8("build/observatory.run")) ?? "") ?? { profile: "", tree: "", ended: Failed, rises: [], runs: [] }
	if run.runs.is_empty() {
		return stop!("Run `blueprint run check -- --smoke` first: the last run did not record every spec.")
	}
	if keeping {
		set = CaptureTimes.set!("HEAD", run.profile) ? |message| Failed(message)
		changes = if run.tree.is_empty() {
			[]
		} else {
			(CaptureTimes.git!(["diff-tree", "-r", "--name-status", run.tree, "HEAD^{tree}"]) ? |message| Failed(message)).split_on("\n")
		}
		match CaptureTimes.keepable(run, changes) {
			Err(problem) => return stop!("${problem} Commit, then run `blueprint run check -- --smoke`.")
			Ok({}) => {}
		}
		if set.found {
			return stop!("${set.path} already exists.")
		}
		CaptureTimes.keep!(set, run.runs)?
		Stdout.line!("Kept ${run.runs.len().to_str()} recordings in ${set.path}.")?
		if !run.rises.is_empty() {
			Stdout.line!("This accepts the work that rose: ${run.rises.len().to_str()}\n${Str.join_with(run.rises.map(|text| "  ${text}"), "\n")}")?
		}
		return Ok({})
	}
	set = (if (revision.is_empty()) CaptureTimes.nearest!(run.profile) else CaptureTimes.set!(revision, run.profile)) ? |message| Failed(message)
	var $judged = []
	for (item, said) in run.runs.map2(CaptureTimes.judgements!(run.runs)?, |item, said| (item, said)) {
		$judged = $judged.append(CaptureTimes.judge!(set, item, said)?)
	}
	CaptureTimes.print!(set, $judged, CaptureTimes.loose([], $judged))?
	unjudged = $judged.map(|item| CaptureTimes.unjudged(item).map(|text| "${CaptureTimes.shown(item.run)}: ${text}")).join()
	{ sure, .. } = CaptureTimes.failures($judged, { accepted: Bool.True, update: Bool.False })
	if !unjudged.is_empty() {
		stop!("Not judged:\n${Str.join_with(unjudged, "\n")}")
	} else if sure.is_empty() {
		Ok({})
	} else {
		stop!("${sure.len().to_str()} problems, listed under \"Fails\".")
	}
}

stop! : Str => Try({}, _)
stop! = |message| {
	Stderr.line!(message)?
	Err(Exit(2))
}
