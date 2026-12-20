## Combine host results with a pasted value or an indexed list. The UI
## and CSV share the same decision, including unreadable and unlisted files.
import Digest
import parser.CSV

## Compare known digests and encode the displayed results as CSV.
Verdict := [].{

	## Only the digest enters the report. A pending read has no result yet.
	FileOutcome : [Pending, Hashed(Digest), ExceedsLimit, ReadError(Str)]

	## Resolve a single pasted digest or look up each basename in a sum list.
	Expected : [NoDigest, Pasted(Digest), Listed(Dict(Str, Digest))]

	## A mismatch carries both digests and their first differing position.
	MatchState : [WaitingForExpected, Matches, Mismatch({ actual : Digest, expected : Digest, diff_at : U64 }), NotInList, Unreadable(Str)]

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
				Ok(expected) => compare(actual, expected)
				Err(_) => NotInList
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
		Unreadable(message) => message
	}

	## Counts are disjoint, including files waiting for a read or an expectation.
	Counts : { matches : U64, different : U64, absent : U64, waiting : U64, failed : U64 }

	## Count every row once, even when names repeat.
	summary : List(MatchState) -> Counts
	summary = |states|
		states.fold(
			{ matches: 0, different: 0, absent: 0, waiting: 0, failed: 0 },
			|counts, state| match state {
				Matches => { ..counts, matches: counts.matches + 1 }
				Mismatch(_) => { ..counts, different: counts.different + 1 }
				NotInList => { ..counts, absent: counts.absent + 1 }
				WaitingForExpected => { ..counts, waiting: counts.waiting + 1 }
				Unreadable(_) => { ..counts, failed: counts.failed + 1 }
			},
		)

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
					Listed(index) => index.get(row.name).map_ok(Digest.to_str) ?? ""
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
	source = Listed(Dict.empty().insert("notes", digest))
	states = [
		Verdict.evaluate(row, source),
		Verdict.evaluate(row, Pasted(other)),
		Verdict.evaluate(row, NoDigest),
		Verdict.evaluate({ ..row, outcome: Pending }, source),
		Verdict.evaluate({ ..row, outcome: ReadError("Could not be read") }, source),
		Verdict.evaluate({ ..row, name: "another" }, source),
	]
	states == [Matches, Mismatch({ actual: digest, expected: other, diff_at: 0 }), WaitingForExpected, WaitingForExpected, Unreadable("Could not be read"), NotInList] and
		Verdict.summary(states) == { matches: 1, different: 1, absent: 1, waiting: 2, failed: 1 }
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
