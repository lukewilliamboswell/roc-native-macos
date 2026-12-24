## Say how the results are kept in SQLite: the tables, and the statement for each
## question. This is the only module that knows. Read src/Checks.roc for the jobs that
## run the statements, and Verdict for what a result means.
import Verdict

## The page can't hold the rows of a folder with 100,000 files, so the jobs share a
## database that goes with the app. No statement here goes through all rows or all of a
## list: each takes a range of ids, or finds what it wants in an index.
Results := [].{

	## The cells of a statement, as `Sqlite.Cell` has them.
	Cell : [Null, Int(I64), Real(F64), Text(Str), Blob(List(U8))]

	Statement : { sql : Str, params : List(Cell) }

	## Whose results they are. A page that starts again has another number, and Clear
	## raises `round`.
	Run : { page : U64, round : U64 }

	## The ids after `after`, up to `last`.
	Ids : { after : U64, last : U64 }

	## Places in the list, from 0.
	Rows : { start : U64, count : U64 }

	## What the list shows. A page of rows belongs to one question.
	Question : { round : U64, only_problems : Bool }

	schema : List(Str)
	schema = [
		# One row. `list` is the number of what the files are compared with, and `against`
		# is 'nothing', 'list' or the one digest that every file is compared with.
		"CREATE TABLE IF NOT EXISTS totals (page INTEGER NOT NULL, round INTEGER NOT NULL, list INTEGER NOT NULL DEFAULT 0, against TEXT NOT NULL DEFAULT 'nothing', walked INTEGER NOT NULL DEFAULT 0, version INTEGER NOT NULL DEFAULT 0, left_out INTEGER NOT NULL DEFAULT 0, missing INTEGER NOT NULL DEFAULT 0, unseen INTEGER NOT NULL DEFAULT 0, ${Str.join_with(counted.map(|name| "${name} INTEGER NOT NULL DEFAULT 0"), ", ")}) STRICT",
		# A file of the folder has its path in it for a name, and a dropped one its own name.
		"CREATE TABLE IF NOT EXISTS rows (id INTEGER PRIMARY KEY, folder INTEGER NOT NULL, name TEXT NOT NULL, size INTEGER NOT NULL, digest TEXT, problem TEXT, expected TEXT, verdict TEXT NOT NULL) STRICT",
		"CREATE INDEX IF NOT EXISTS rows_by_name ON rows (folder, name)",
		"CREATE INDEX IF NOT EXISTS problems ON rows (id) WHERE ${is_problem}",
		"CREATE TABLE IF NOT EXISTS listed (id INTEGER PRIMARY KEY, list INTEGER NOT NULL, path TEXT NOT NULL, base TEXT NOT NULL, digest TEXT NOT NULL) STRICT",
		"CREATE INDEX IF NOT EXISTS listed_by_path ON listed (list, path, digest)",
		"CREATE INDEX IF NOT EXISTS listed_by_base ON listed (list, base, digest)",
		# What the list names and the folder lacks, or has in a folder that can't be opened.
		"CREATE TABLE IF NOT EXISTS lacking (id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, digest TEXT NOT NULL, verdict TEXT NOT NULL) STRICT",
		# The lists at the top of the folder have no row. The path of a folder that can't be
		# opened ends with a slash here.
		"CREATE TABLE IF NOT EXISTS lists (path TEXT PRIMARY KEY) STRICT",
		"CREATE TABLE IF NOT EXISTS unopened (path TEXT PRIMARY KEY) STRICT",
		"CREATE VIEW IF NOT EXISTS judged AS SELECT id, expected, CASE WHEN problem IS NOT NULL THEN 'failed' WHEN digest IS NULL THEN 'reading' WHEN against = 'nothing' THEN 'waiting' WHEN expected IS NULL THEN 'absent' WHEN expected <> other THEN 'unclear' WHEN digest = expected THEN 'matches' ELSE 'different' END AS verdict FROM (SELECT rows.id, digest, problem, against, ${published("min")} AS expected, ${published("max")} AS other FROM rows, totals)",
	]

	## The round that the tables are of, and what to do to begin another one.
	held : Str
	held = "SELECT page, round, list FROM totals"

	begin : Run -> List(Statement)
	begin = |{ page: owner, round }| ["rows", "listed", "lacking", "lists", "unopened", "totals"].map(|table| plain("DELETE FROM ${table}")).append({ sql: "INSERT INTO totals (page, round) VALUES (?1, ?2)", params: [Results.whole(owner), Results.whole(round)] })

	## Whether a job of this run may write. Jobs of a round before Clear may not, and
	## neither may one whose list has been replaced. Jobs that only check files give 0.
	standing : List(List(Cell)), Run, U64 -> [Current, Later, Over]
	standing = |rows, run, number| match rows {
		[[owner, Int(round), Int(newest)]] if owner == Results.whole(run.page) =>
			if (round < run.round.to_i64_wrap()) Later else if (round > run.round.to_i64_wrap() or (number > 0 and newest > number.to_i64_wrap())) Over else Current
		_ => Later
	}

	## The last id of a table.
	last_id : [Rows, Listed] -> Str
	last_id = |table| "SELECT ifnull(max(id), 0) FROM ${if (table == Rows) "rows" else "listed"}"

	add : Str
	add = "INSERT INTO rows (id, folder, name, size, problem, verdict) VALUES (?1, ?2, ?3, ?4, ?5, iif(?5 IS NULL, 'reading', 'failed'))"

	settle : Str
	settle = "UPDATE rows SET digest = ?2, problem = ?3 WHERE id = ?1"

	## A folder in one that is there already is left out, so the path before a file's in
	## the order of the alphabet is that of its folder, if any is.
	set_aside : [List, Unopened] -> Str
	set_aside = |what| if (what == List) "INSERT INTO lists VALUES (?1)" else "INSERT INTO unopened SELECT ?1 WHERE NOT EXISTS (SELECT 1 FROM (SELECT path FROM unopened WHERE path <= ?1 ORDER BY path DESC LIMIT 1) WHERE substr(?1, 1, length(path)) = path)"

	list : Str
	list = "INSERT INTO listed (list, path, base, digest) VALUES (?1, ?2, ?3, ?4)"

	## Compare with something else from now on. Rows keep the verdict they have until
	## `judge` comes to them.
	compare_with : U64, Str -> List(Statement)
	compare_with = |number, against| [
		plain("DELETE FROM lacking"),
		{ sql: "UPDATE totals SET version = version + 1, list = ?1, against = ?2, missing = 0, unseen = 0", params: [Results.whole(number), Text(against)] },
	]

	## Remove some lines of earlier lists.
	forget : U64 -> Statement
	forget = |number| { sql: "DELETE FROM listed WHERE id IN (SELECT id FROM listed WHERE list < ?1 LIMIT 1024)", params: [Results.whole(number)] }

	# tag::judge-rows[]
	## Judge some rows. The totals lose the old verdicts and get the new ones, so they
	## always say what the rows say, and nothing is counted over again.
	judge : Ids -> List(Statement)
	judge = |range| [
		tally(range, "-"),
		{ sql: "UPDATE rows SET expected = judged.expected, verdict = judged.verdict FROM judged WHERE judged.id = rows.id AND rows.id > ?1 AND rows.id <= ?2", params: of_range(range) },
		tally(range, "+"),
	]

	# end::judge-rows[]

	## Count rows that have just come.
	count : Ids -> Statement
	count = |range| tally(range, "+")

	walked : Statement
	walked = plain("UPDATE totals SET walked = 1")

	leave_out : U64 -> Statement
	leave_out = |number| { sql: "UPDATE totals SET version = version + 1, left_out = left_out + ?1", params: [Results.whole(number)] }

	## Look for some lines of the list in the folder. Until all of it was read, any file can
	## still come, so this does nothing before. Two jobs may do the same lines.
	seek : Ids -> List(Statement)
	seek = |range| [
		{
			sql: "INSERT OR IGNORE INTO lacking (path, digest, verdict) SELECT path, digest, iif(substr(path, 1, length(above)) = above, 'unseen', 'missing') FROM (SELECT listed.id, path, digest, (SELECT unopened.path FROM unopened WHERE unopened.path <= listed.path ORDER BY unopened.path DESC LIMIT 1) AS above FROM listed, totals WHERE +listed.list = totals.list AND against = 'list' AND walked = 1 AND listed.id > ?1 AND listed.id <= ?2 AND NOT EXISTS (SELECT 1 FROM rows WHERE folder = 1 AND name = listed.path) AND NOT EXISTS (SELECT 1 FROM lists WHERE lists.path = listed.path)) ORDER BY id",
			params: of_range(range),
		},
		plain("UPDATE totals SET version = version + 1, missing = missing + ${newly("missing")}, unseen = unseen + ${newly("unseen")}"),
	]

	## The totals and some rows of a round, or no row at all when another round has begun.
	## One statement reads both, so they fit, and it keeps no job from writing.
	look : Run, Question, Rows -> Statement
	look = |{ page: owner, round }, { only_problems, .. }, { start, count: most }| {
		{ files, found } = if (only_problems) {
			files: problems,
			found: "rows.id IN (SELECT id FROM rows WHERE ${is_problem} ORDER BY id LIMIT ?4 OFFSET (SELECT first FROM at))",
		} else { files: "matches + reading + waiting + ${problems}", found: "rows.id > first AND rows.id <= first + ?4" }
		{
			sql: "WITH sums AS (SELECT *, ${files} AS files FROM totals WHERE page = ?1 AND round = ?2), at AS (SELECT *, max(0, min(?3, files + missing + unseen - ?4)) AS first FROM sums), shown AS (SELECT 0 AS part, ${row_columns} FROM at CROSS JOIN rows WHERE ${found} UNION ALL SELECT 1, ${lacking_columns} FROM at CROSS JOIN lacking WHERE id > first - files AND id <= first - files + ?4) SELECT first, version, left_out, missing, unseen, ${Str.join_with(counted.map(|name| "at.${name}"), ", ")}, ifnull(shown.id, 0), ifnull(folder, 0), ifnull(name, ''), ifnull(size, 0), ifnull(verdict, ''), ifnull(digest, ''), ifnull(expected, ''), ifnull(problem, '') FROM at LEFT JOIN shown ORDER BY part, shown.id",
			params: [Results.whole(owner), Results.whole(round), Results.whole(start), Results.whole(most)],
		}
	}

	## The totals, the place of the first row and the rows.
	page : List(List(Cell)) -> { totals : Verdict.Totals, start : U64, rows : List(Verdict.Row) }
	page = |rows| match rows {
		[[Int(start), .. as cells], ..] => { totals: totals_from_cells(cells), start: start.to_u64_wrap(), rows: rows.keep_oks(|one| Results.row(one.drop_first(12))) }
		_ => { totals: Verdict.nothing, start: 0, rows: [] }
	}

	## Every row, for the report. One statement reads them, so they are of one moment, and
	## there is none when another round has begun or a file has yet to be read.
	all : Run -> Statement
	all = |{ page: owner, round }| {
		sql: "SELECT id, folder, name, size, verdict, ifnull(digest, ''), ifnull(expected, ''), ifnull(problem, '') FROM (SELECT 0 AS part, ${row_columns} FROM rows UNION ALL SELECT 1, ${lacking_columns} FROM lacking) WHERE EXISTS (SELECT 1 FROM totals WHERE page = ?1 AND round = ?2 AND reading = 0) ORDER BY part, id",
		params: [Results.whole(owner), Results.whole(round)],
	}

	row : List(Cell) -> Try(Verdict.Row, [NotARow])
	row = |cells| match cells {
		[Int(id), Int(folder), Text(name), Int(size), Text(verdict), Text(digest), Text(expected), Text(problem)] if id > 0 =>
			Ok({ id: id.to_u64_wrap(), is_in_folder: folder == 1, name, size: size.to_u64_wrap(), verdict: Verdict.from_word(verdict, problem), digest, expected })
		_ => Err(NotARow)
	}

	whole : U64 -> Cell
	whole = |number| Int(number.to_i64_wrap())
}

counted : List(Str)
counted = ["matches", "different", "absent", "unclear", "reading", "waiting", "failed"]

## The verdicts that a person has to look at.
is_problem : Str
is_problem = "verdict IN ('different', 'absent', 'unclear', 'failed')"

problems : Str
problems = "different + absent + unclear + failed"

row_columns : Str
row_columns = "id, folder, name, size, verdict, digest, expected, problem"

lacking_columns : Str
lacking_columns = "id, 0, path, 0, lacking.verdict, NULL, lacking.digest, NULL"

## The digest of a file in the list. A list names a file of a folder by its path, and a
## dropped one by its name. Two digests for one name differ in `min` and `max`.
published : Str -> Str
published = |pick| {
	from_list = "SELECT ${pick}(digest) FROM listed WHERE listed.list = totals.list AND"
	"CASE WHEN against <> 'list' THEN against WHEN folder = 1 THEN (${from_list} path = name) ELSE (${from_list} base = name) END"
}

newly : Str -> Str
newly = |verdict| "(SELECT count(*) FROM lacking WHERE id > missing + unseen AND verdict = '${verdict}')"

tally : Results.Ids, Str -> Results.Statement
tally = |range, sign| {
	counts = counted.map(|name| "count(*) FILTER (WHERE verdict = '${name}') AS ${name}")
	{
		sql: "UPDATE totals SET version = version + 1, ${Str.join_with(counted.map(|name| "${name} = totals.${name} ${sign} new.${name}"), ", ")} FROM (SELECT ${Str.join_with(counts, ", ")} FROM rows WHERE id > ?1 AND id <= ?2) AS new",
		params: of_range(range),
	}
}

plain : Str -> Results.Statement
plain = |sql| { sql, params: [] }

of_range : Results.Ids -> List(Results.Cell)
of_range = |{ after, last }| [Results.whole(after), Results.whole(last)]

totals_from_cells : List(Results.Cell) -> Verdict.Totals
totals_from_cells = |cells| match cells {
	[Int(version), Int(left_out), Int(missing), Int(unseen), Int(matches), Int(different), Int(absent), Int(unclear), Int(reading), Int(waiting), Int(failed), ..] => {
		version: version.to_u64_wrap(),
		left_out: left_out.to_u64_wrap(),
		missing: missing.to_u64_wrap(),
		unseen: unseen.to_u64_wrap(),
		matches: matches.to_u64_wrap(),
		different: different.to_u64_wrap(),
		absent: absent.to_u64_wrap(),
		unclear: unclear.to_u64_wrap(),
		reading: reading.to_u64_wrap(),
		waiting: waiting.to_u64_wrap(),
		failed: failed.to_u64_wrap(),
	}
	_ => Verdict.nothing
}

## Clear, a page that starts again and another list take over. A late job doesn't.
expect {
	run = { page: 7, round: 2 }
	held = |page, round, list| [[Int(page), Int(round), Int(list)]]
	Results.standing([], run, 0) == Later and
		Results.standing(held(7, 1, 9), run, 3) == Later and
			Results.standing(held(7, 2, 9), run, 0) == Current and
				Results.standing(held(7, 2, 3), run, 3) == Current and
					Results.standing(held(7, 2, 4), run, 3) == Over and
						Results.standing(held(7, 3, 0), run, 0) == Over and
							Results.standing(held(6, 9, 0), run, 0) == Later
}
