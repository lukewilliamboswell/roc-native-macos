## Combine host results with a pasted value or an indexed list. The UI
## and CSV share the same decision, including unreadable and unlisted files.
import Digest
import Sums
import parser.CSV

## Compare known digests and encode the displayed results as CSV.
Verdict := [].{

	## Only the digest enters the report. A pending read has no result yet.
	FileOutcome : [Pending, Hashed(Digest), ExceedsLimit, ReadError(Str)]

	## Resolve a single pasted digest or look up each basename in a sum list.
	Expected : [NoDigest, Pasted(Digest), Listed(Index)]

	## What a sum list says about each name that was looked for in it. A name
	## that is not here is still being looked for.
	Index : Dict(Str, Listing)

	Listing : [Published(Digest), Ambiguous, NotListed]

	## Add the names that were looked for, and what was found for them.
	learn : Index, List(Str), Sums.Found -> Index
	learn = |index, names, { digests, ambiguous }| {
		put = |all, at, listing| match names.get(at) {
			Ok(name) => all.insert(name, listing)
			Err(_) => all
		}
		missing = names.fold(index, |all, name| all.insert(name, NotListed))
		published = digests.fold(missing, |all, (at, digest)| put(all, at, Published(digest)))
		ambiguous.fold(published, |all, at| put(all, at, Ambiguous))
	}

	## A mismatch carries both digests and their first differing position.
	MatchState : [WaitingForExpected, Matches, Mismatch({ actual : Digest, expected : Digest, diff_at : U64 }), NotInList, Unclear, Unreadable(Str)]

	## A snapshot that does not retain a native file handle.
	Row : { name : Str, size : U64, outcome : FileOutcome }

	## Keep a read failure visible even if the expected value later changes.
	evaluate : Row, Expected -> MatchState
	evaluate = |row, source| match row.outcome {
		ExceedsLimit => Unreadable("File too large")
		ReadError(message) => Unreadable(message)
		Pending => WaitingForExpected
		Hashed(actual) => match source {
			NoDigest => WaitingForExpected
			Pasted(expected) => compare(actual, expected)
			Listed(index) => match index.get(row.name) {
				Ok(Published(expected)) => compare(actual, expected)
				Ok(NotListed) => NotInList
				Ok(Ambiguous) => Unclear
				Err(_) => WaitingForExpected
			}
		}
	}

	## Name every result in words. Pending means the host is still reading.
	label : FileOutcome, MatchState -> Str
	label = |outcome, state| match state {
		WaitingForExpected => if (outcome == Pending) "Checking…" else "Waiting for a digest"
		Matches => "Matches"
		Mismatch(_) => "Does not match"
		NotInList => "Not in the list"
		Unclear => "Listed with different digests"
		Unreadable(message) => message
	}

	## Counts are disjoint. The host is still reading a file under `reading`,
	## and one under `waiting` has a digest and nothing to compare it with.
	Counts : { matches : U64, different : U64, absent : U64, unclear : U64, reading : U64, waiting : U64, failed : U64 }

	no_files : Counts
	no_files = { matches: 0, different: 0, absent: 0, unclear: 0, reading: 0, waiting: 0, failed: 0 }

	## Add one file, so that a caller can go through its own collection.
	count : Counts, Row, Expected -> Counts
	count = |counts, row, source| match Verdict.evaluate(row, source) {
		Matches => { ..counts, matches: counts.matches + 1 }
		Mismatch(_) => { ..counts, different: counts.different + 1 }
		NotInList => { ..counts, absent: counts.absent + 1 }
		Unclear => { ..counts, unclear: counts.unclear + 1 }
		WaitingForExpected => if (row.outcome == Pending) { ..counts, reading: counts.reading + 1 } else { ..counts, waiting: counts.waiting + 1 }
		Unreadable(_) => { ..counts, failed: counts.failed + 1 }
	}

	## One file that the host was reading has its outcome.
	settled : Counts, Row, Expected -> Counts
	settled = |counts, row, source| Verdict.count({ ..counts, reading: counts.reading - 1 }, row, source)

	## How many files were counted, even when names repeat.
	files : Counts -> U64
	files = |counts| counts.matches + counts.different + counts.absent + counts.unclear + counts.reading + counts.waiting + counts.failed

	## Quote spreadsheet formulas before the CSV package handles separators,
	## newlines and quotes. Apply this rule to every column.
	safe_cell : Str -> Str
	safe_cell = |text|
		if (["=", "+", "-", "@", "\t", "\r"].any(|prefix| text.starts_with(prefix))) "'${text}" else text

	## Write one entry per file, with actual and expected values side by side.
	format_report : List(Row), Expected -> Try(List(U8), [CannotEncode])
	format_report = |rows, source| {
		header = ["File", "Bytes", "Verdict", "SHA-256", "Expected"]
		lines = rows.map(
			|row| {
				state = Verdict.evaluate(row, source)
				actual = match row.outcome {
					Hashed(digest) => digest.to_str()
					_ => ""
				}
				expected = match source {
					NoDigest => ""
					Pasted(digest) => digest.to_str()
					Listed(index) => match index.get(row.name) {
						Ok(Published(digest)) => digest.to_str()
						_ => ""
					}
				}
				[row.name, row.size.to_str(), Verdict.label(row.outcome, state), actual, expected]
			},
		)
		records = [header].concat(lines).map(|line| line.map(|cell| Verdict.safe_cell(cell).to_utf8()))
		CSV.encode(CSV.{ records }, {}).map_err(|_| CannotEncode)
	}
}

## Compute the differing digit once for the UI to highlight.
compare : Digest, Digest -> Verdict.MatchState
compare = |actual, expected| match actual.first_diff(expected) {
	Identical => Matches
	DiffersAt(diff_at) => Mismatch({ actual, expected, diff_at })
}

## Never treat a missing name as a mismatch or a missing digest as a match.
expect {
	digest = Digest.from_str(Str.repeat("a", 64))?
	other = Digest.from_str("b${Str.repeat("a", 63)}")?
	row = { name: "notes", size: 9, outcome: Hashed(digest) }
	source = Listed(Verdict.learn(Dict.empty(), ["other", "notes", "app"], { digests: [(1, digest)], ambiguous: [2] }))
	cases = [
		(row, source, Matches),
		(row, Pasted(other), Mismatch({ actual: digest, expected: other, diff_at: 0 })),
		(row, NoDigest, WaitingForExpected),
		({ ..row, outcome: Pending }, source, WaitingForExpected),
		({ ..row, outcome: ReadError("Could not be read") }, source, Unreadable("Could not be read")),
		({ ..row, name: "other" }, source, NotInList),
		({ ..row, name: "app" }, source, Unclear),
		({ ..row, name: "new" }, source, WaitingForExpected),
	]
	counts = cases.fold(Verdict.no_files, |all, (entry, expected, _)| Verdict.count(all, entry, expected))
	cases.all(|(entry, expected, state)| Verdict.evaluate(entry, expected) == state) and
		counts == { matches: 1, different: 1, absent: 1, unclear: 1, reading: 1, waiting: 2, failed: 1 } and Verdict.files(counts) == 8
}

## Files that finish one at a time give the count that counting them all does.
expect {
	digest = Digest.from_str(Str.repeat("a", 64))?
	other = Digest.from_str("b${Str.repeat("a", 63)}")?
	row = { name: "notes", size: 9, outcome: Hashed(digest) }
	rows = [row, { ..row, name: "absent" }, { ..row, outcome: Hashed(other) }, { ..row, outcome: ExceedsLimit }]
	[NoDigest, Pasted(digest), Listed(Verdict.learn(Dict.empty(), ["notes", "absent"], { digests: [(0, digest)], ambiguous: [] }))].all(
		|source| rows.fold({ ..Verdict.no_files, reading: rows.len() }, |counts, one| Verdict.settled(counts, one, source)) ==
			rows.fold(Verdict.no_files, |counts, one| Verdict.count(counts, one, source)),
	)
}

## Each potentially active prefix is quoted before CSV encoding.
expect ["=", "+", "-", "@", "\t", "\r"].all(|prefix| Verdict.safe_cell("${prefix}entry") == "'${prefix}entry") and Verdict.safe_cell("a=b") == "a=b"

## Compare exact exported bytes for a name with commas, quotes and a line
## break. The untrusted message column receives the same treatment.
expect {
	hex = Str.repeat("a", 64)
	digest = Digest.from_str(hex)?
	rows = [{ name: "=a,\"b\"\n2", size: 8, outcome: Hashed(digest) }, { name: "two", size: 2, outcome: ReadError("+failed") }]
	Verdict.format_report(rows, Pasted(digest)) == Ok("File,Bytes,Verdict,SHA-256,Expected\r\n\"'=a,\"\"b\"\"\n2\",8,Matches,${hex},${hex}\r\ntwo,2,'+failed,,${hex}\r\n".to_utf8())
}
