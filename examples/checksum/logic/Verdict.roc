## Say what a result means, for the window and for the report.
import parser.CSV

## What came of one file.
Verdict := [Reading, Stopped, Waiting, Matches, Different, Absent, Unclear, Missing, Unseen, Failed(Str)].{
	is_eq : _
	encoder_for : _
	parser_for : _

	## A file that was checked, or one that the list names and the folder lacks. A digest
	## is text here, because rows cross from a job to the page.
	Row : { id : U64, is_in_folder : Bool, name : Str, size : U64, verdict : Verdict, digest : Str, expected : Str }

	## The counts are disjoint. `reading` has no digest yet, and `waiting` has one and
	## nothing to compare it with. The list names `missing` and `unseen`, which have no
	## file. `version` goes up with each change in a round.
	Totals : { version : U64, left_out : U64, missing : U64, unseen : U64, matches : U64, different : U64, absent : U64, unclear : U64, reading : U64, waiting : U64, failed : U64 }

	nothing : Totals
	nothing = { version: 0, left_out: 0, missing: 0, unseen: 0, matches: 0, different: 0, absent: 0, unclear: 0, reading: 0, waiting: 0, failed: 0 }

	files : Totals -> U64
	files = |totals| totals.matches + totals.different + totals.absent + totals.unclear + totals.reading + totals.waiting + totals.failed

	## How many rows a person has to look at.
	problems : Totals -> U64
	problems = |totals| totals.different + totals.absent + totals.unclear + totals.failed + totals.missing + totals.unseen

	## The line under the results names each count that isn't 0. `is_checking` tells a file
	## whose turn is still to come from one that nobody will check.
	## `write` writes a count.
	summary : Totals, Bool, (U64 -> Str) -> Str
	summary = |totals, is_checking, write| {
		one_or_more = |count, one, more| (count, if (count == 1) one else more)
		found = [
			one_or_more(totals.matches, "matches", "match"),
			one_or_more(totals.different, "does not match", "do not match"),
			(totals.absent, "not in the list"),
			(totals.unclear, "listed with different digests"),
			(totals.missing, "missing"),
			(totals.failed + totals.unseen, "could not be checked"),
			one_or_more(totals.waiting, "waits for a digest", "wait for a digest"),
			(totals.reading, if (is_checking) "to check" else "not checked"),
		].keep_if(|(count, _)| count > 0)
		if (found.is_empty()) "No files" else Str.join_with(found.map(|(count, text)| "${write(count)} ${text}"), ", ")
	}

	## A row that waits for its digest says so only while a job is there to compute it.
	seen : Row, Bool -> Row
	seen = |row, is_checking| if (row.verdict == Reading and !is_checking) { ..row, verdict: Stopped } else row

	from_word : Str, Str -> Verdict
	from_word = |word, problem| match word {
		"reading" => Reading
		"waiting" => Waiting
		"matches" => Matches
		"different" => Different
		"absent" => Absent
		"unclear" => Unclear
		"missing" => Missing
		"unseen" => Unseen
		"failed" => Failed(problem)
		_ => crash "Unknown verdict: ${word}"
	}

	label : Verdict -> Str
	label = |verdict| match verdict {
		Reading => "Checking…"
		Stopped => "Not checked"
		Waiting => "Waiting for a digest"
		Matches => "Matches"
		Different => "Does not match"
		Absent => "Not in the list"
		Unclear => "Listed with different digests"
		Missing => "Missing"
		Unseen => "Could not be checked"
		Failed(problem) => problem
	}

	symbol : Verdict -> Str
	symbol = |verdict| match verdict {
		Reading => "…"
		Stopped => "!"
		Waiting => "—"
		Matches => "✓"
		Different => "≠"
		Absent | Unclear => "?"
		Missing | Unseen | Failed(_) => "!"
	}

	## The digest. A mismatch has two lines that mark the first digit that differs.
	digest_lines : Row -> Str
	digest_lines = |{ verdict, digest, expected, .. }| match verdict {
		Different => {
			at = first_diff(digest, expected)
			"Received  ${marked(digest, at)}\nExpected  ${marked(expected, at)}"
		}
		Reading => "Computing SHA-256…"
		Stopped => "The check ended before its turn."
		Failed(_) => "It was not compared."
		Missing | Unseen => "Expected  ${expected}"
		_ => digest
	}

	report_header : List(Str)
	report_header = ["File", "Bytes", "Verdict", "SHA-256", "Expected"]

	report_line : Row -> List(Str)
	report_line = |{ name, size, verdict, digest, expected, .. }| [name, if (verdict == Missing or verdict == Unseen) "" else size.to_str(), Verdict.label(verdict), digest, if (verdict == Unclear) "" else expected]

	## Quote spreadsheet formulas before the CSV package handles separators, newlines and
	## quotes. Apply this rule to every column.
	safe_cell : Str -> Str
	safe_cell = |text|
		if (["=", "+", "-", "@", "\t", "\r"].any(|prefix| text.starts_with(prefix))) "'${text}" else text

	to_csv : List(List(Str)) -> Try(List(U8), [CannotEncode])
	to_csv = |lines| CSV.encode(CSV.{ records: lines.map(|line| line.map(|cell| Verdict.safe_cell(cell).to_utf8())) }, {}).map_err(|_| CannotEncode)
}

## Both are 64 hex digits, so a position in the bytes is a digit.
first_diff : Str, Str -> U64
first_diff = |a, b| List.map2(a.to_utf8(), b.to_utf8(), |x, y| x != y).find_first_index(|differs| differs) ?? 0

marked : Str, U64 -> Str
marked = |digest, index| {
	bytes = digest.to_utf8()
	part = |start, len| Str.from_utf8(bytes.sublist({ start, len })) ?? ""
	"${part(0, index)}[${part(index, 1)}]${part(index + 1, bytes.len())}"
}

expect {
	a = Str.repeat("a", 64)
	marked(a, 0).starts_with("[a]a") and marked(a, 63).ends_with("a[a]") and first_diff(a, "${Str.repeat("a", 63)}b") == 63 and first_diff(a, "b${Str.repeat("a", 63)}") == 0
}

## Each potentially active prefix is quoted before CSV encoding.
expect ["=", "+", "-", "@", "\t", "\r"].all(|prefix| Verdict.safe_cell("${prefix}entry") == "'${prefix}entry") and Verdict.safe_cell("a=b") == "a=b"

## Compare exact exported bytes for a name with commas, quotes and a line break. The
## untrusted message column receives the same treatment.
expect {
	hex = Str.repeat("a", 64)
	row = { id: 1, is_in_folder: Bool.False, name: "=a,\"b\"\n2", size: 8, verdict: Matches, digest: hex, expected: hex }
	rows = [row, { ..row, name: "two", size: 2, verdict: Failed("+failed"), digest: "" }, { ..row, name: "three", size: 0, verdict: Missing, digest: "" }]
	Verdict.to_csv([Verdict.report_header].concat(rows.map(Verdict.report_line))) == Ok("File,Bytes,Verdict,SHA-256,Expected\r\n\"'=a,\"\"b\"\"\n2\",8,Matches,${hex},${hex}\r\ntwo,2,'+failed,,${hex}\r\nthree,,Missing,,${hex}\r\n".to_utf8())
}

## A good release reads as good, and a check that was cut short doesn't.
expect {
	text = |totals| Verdict.summary(totals, Bool.False, U64.to_str)
	nothing = Verdict.nothing
	text(nothing) == "No files" and
		text({ ..nothing, matches: 3 }) == "3 match" and
			text({ ..nothing, matches: 1, different: 2, missing: 1, failed: 1, unseen: 1 }) == "1 matches, 2 do not match, 1 missing, 2 could not be checked" and
				text({ ..nothing, different: 1, reading: 4 }) == "1 does not match, 4 not checked" and
					Verdict.summary({ ..nothing, reading: 4 }, Bool.True, U64.to_str) == "4 to check"
}
