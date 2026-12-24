## Say how the book is kept in SQLite: its tables, a contact as a row, and the
## statements for each question. This is the only module that knows. Read
## src/Shelf.roc for the jobs that run the statements, and Contact for the card.
import Contact

## The people are rows of one table, each under an id that is never changed.
## `shown` and `leaving` are temporary: they are on the one connection that
## the page keeps, so they last as long as it does.
##
## For another kind of record, change `Row`, `to_cells`, `from_cells`, the first
## table in `schema` and the words in `matches` and `order_by`.
Book := [].{

	Row : { id : U64, contact : Contact }

	## The cells of a statement, as `Sqlite.Cell` has them.
	Cell : [Null, Int(I64), Real(F64), Text(Str), Blob(List(U8))]

	Statement : { sql : Str, params : List(Cell) }

	Column : [Name, Company, City]

	Direction : [Ascending, Descending]

	Order : { column : Column, direction : Direction }

	default_order : Order
	default_order = { column: Name, direction: Ascending }

	## Everything that decides which rows the directory shows, and where.
	## `grouped` puts a heading over the people of each letter.
	Question : { search : Str, order : Order, grouped : Bool }

	everyone : Question
	everyone = { search: "", order: Book.default_order, grouped: Bool.False }

	## A row of the directory: a person, or the heading over the people whose
	## family name starts with a letter.
	Line : [Letter(Str), Person({ id : U64, name : Str, company : Str, city : Str, email : Str, going : Bool })]

	## Raise this with each change to the tables, and have `Shelf.roc` bring an
	## older book to it. `PRAGMA user_version` holds it.
	version : U64
	version = 1

	schema : List(Str)
	schema = [
		"CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL, company TEXT NOT NULL, email TEXT NOT NULL, phone TEXT NOT NULL, city TEXT NOT NULL, note TEXT NOT NULL, names TEXT NOT NULL, tags TEXT NOT NULL, family TEXT NOT NULL, given TEXT NOT NULL) STRICT",
		"CREATE INDEX people_by_name ON people (family, given)",
		"CREATE INDEX people_by_company ON people (company COLLATE NOCASE)",
		"CREATE INDEX people_by_city ON people (city COLLATE NOCASE)",
		"CREATE TABLE imports (first INTEGER PRIMARY KEY, people INTEGER NOT NULL) STRICT",
		"PRAGMA user_version = ${Book.version.to_str()}",
	]

	## `shown` has the order of the rows for a question, so any page of them is
	## found by place. Each change gives it a new version, and the one before
	## stays, because a person can select rows on it until the page has the new.
	## `picked` has the selected people for one question at a time, as runs of ids,
	## and `leaving` those that a press of Delete means, until they are deleted.
	## `versions` has those that `shown` holds, because one can have no rows.
	temporary : List(Str)
	temporary = [
		"CREATE TEMP TABLE shown (version INTEGER NOT NULL, place INTEGER NOT NULL, person INTEGER, letter TEXT, PRIMARY KEY (version, place)) WITHOUT ROWID",
		"CREATE TEMP TABLE versions (version INTEGER PRIMARY KEY)",
		"CREATE TEMP TABLE picked (first INTEGER PRIMARY KEY, last INTEGER NOT NULL)",
		"CREATE TEMP TABLE leaving (press INTEGER NOT NULL, person INTEGER NOT NULL, PRIMARY KEY (press, person)) WITHOUT ROWID",
	]

	## Write a person. Written twice, this leaves what one write leaves, so the
	## page can send an edit again when it does not know whether it was kept.
	put : Str
	put = "INSERT INTO people (id, name, company, email, phone, city, note, names, tags, family, given) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11) ON CONFLICT (id) DO UPDATE SET name = excluded.name, company = excluded.company, email = excluded.email, phone = excluded.phone, city = excluded.city, note = excluded.note, names = excluded.names, tags = excluded.tags, family = excluded.family, given = excluded.given"

	## Add a person of an import. A card that stayed open can have saved this person
	## into a new book before the import runs again there, and that edit stays.
	add : Str
	add = "INSERT INTO people (id, name, company, email, phone, city, note, names, tags, family, given) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11) ON CONFLICT (id) DO NOTHING"

	## The id from which a job numbers new people, made of seven random bytes. Two
	## copies of the app, or two jobs, number apart. It is above the ids of the
	## first contacts, never 0, and leaves SQLite's integers room to count on.
	first_id : List(U8) -> U64
	first_id = |bytes| 0x1_0000_0000 + bytes.fold(0.U64, |id, byte| id * 256 + byte.to_u64())

	## An import writes down its first id with its people. When it ends without an
	## answer the page asks again with the same id, and this says how many people
	## came with it. So nobody is added twice, or again after a deletion.
	imported : U64 -> Statement
	imported = |first| { sql: "SELECT people FROM imports WHERE first = ?1", params: [Int(first.to_i64_wrap())] }

	note_import : U64, U64 -> Statement
	note_import = |first, people| { sql: "INSERT INTO imports VALUES (?1, ?2)", params: [Int(first.to_i64_wrap()), Int(people.to_i64_wrap())] }

	## The columns that `from_cells` reads.
	columns : Str
	columns = "id, name, company, email, phone, city, note, names, tags"

	to_cells : Row -> List(Cell)
	to_cells = |{ id, contact }| {
		{ family, given, .. } = contact.name_parts
		[
			Int(id.to_i64_wrap()),
			Text(contact.name),
			Text(contact.company),
			Text(contact.email),
			Text(contact.phone),
			Text(contact.city),
			Text(contact.note),
			Text(contact.pack_name()),
			Text(Contact.pack_list(contact.tags)),
			Text(searchable_name(family)),
			Text(searchable_name(given)),
		]
	}

	from_cells : List(Cell) -> Try(Row, [NotAContact])
	from_cells = |cells| match cells {
		[Int(id), Text(name), Text(company), Text(email), Text(phone), Text(city), Text(note), Text(names), Text(tags)] => {
			parts = Contact.unpack_name(names) ? |_| NotAContact
			labels = Contact.unpack_list(tags) ? |_| NotAContact
			contact = Contact.validate_parts({ name, company, email, phone, city, note }, parts) ? |_| NotAContact
			Ok({ id: id.to_u64_wrap(), contact: if (labels.is_empty()) contact else contact.with_tags(labels) })
		}
		_ => Err(NotAContact)
	}

	## The first row is at place 0. A heading takes a place of its own.
	fill : Question, U64 -> List(Statement)
	fill = |{ search, order, grouped }, number| {
		by = order_by(order)
		way = direction_word(order.direction)
		(headings, letter) = if (grouped) (" + dense_rank() OVER (ORDER BY substr(family, 1, 1) ${way})", "substr(family, 1, 1)") else ("", "NULL")
		people = {
			sql: "INSERT INTO shown (version, place, person, letter) SELECT ?2, row_number() OVER (ORDER BY ${by}) - 1${headings}, id, ${letter} FROM people WHERE ${matches}",
			params: [Text(needle(search)), Int(number.to_i64_wrap())],
		}
		letters = {
			sql: "INSERT INTO shown (version, place, letter) SELECT version, min(place) - 1, letter FROM shown WHERE version = ?1 GROUP BY letter",
			params: [Int(number.to_i64_wrap())],
		}
		if (grouped) [people, letters] else [people]
	}

	## The rows of one version that are near those in sight.
	page : U64, { start : U64, count : U64 } -> Statement
	page = |number, { start, count }| {
		sql: "SELECT letter, id, name, company, city, email, EXISTS (SELECT 1 FROM leaving WHERE leaving.person = shown.person) FROM shown LEFT JOIN people ON id = shown.person WHERE version = ?1 AND place >= ?2 AND place < ?3 ORDER BY place",
		params: [Int(number.to_i64_wrap()), Int(start.to_i64_wrap()), Int((start + count).to_i64_wrap())],
	}

	line_from_cells : List(Cell) -> Try(Line, [NotALine])
	line_from_cells = |cells| match cells {
		[_, Int(id), Text(name), Text(company), Text(city), Text(email), Int(going)] => Ok(Person({ id: id.to_u64_wrap(), name, company, city, email, going: going != 0 }))
		[Text(letter), Null, ..] => Ok(Letter(heading(letter)))
		_ => Err(NotALine)
	}

	## The ids at some places of a version, to say which rows a gesture means. A
	## heading has none. The table is in this order, so no contact is read.
	people_at : U64, { start : U64, count : U64 } -> Statement
	people_at = |number, { start, count }| {
		sql: "SELECT person FROM shown WHERE version = ?1 AND place >= ?2 AND place < ?3 ORDER BY place",
		params: [Int(number.to_i64_wrap()), Int(start.to_i64_wrap()), Int((start + count).to_i64_wrap())],
	}

	first_person : U64 -> Statement
	first_person = |number| { sql: "SELECT person FROM shown WHERE version = ?1 AND person IS NOT NULL ORDER BY place LIMIT 1", params: [Int(number.to_i64_wrap())] }

	last_place : U64 -> Statement
	last_place = |number| { sql: "SELECT max(place) FROM shown WHERE version = ?1", params: [Int(number.to_i64_wrap())] }

	## Give the database selected people, as runs of ids that follow each other.
	pick : Str
	pick = "INSERT INTO picked VALUES (?1, ?2)"

	run_to_cells : { first : U64, count : U64 } -> List(Cell)
	run_to_cells = |{ first, count }| [Int(first.to_i64_wrap()), Int((first + count - 1).to_i64_wrap())]

	## How many of the picked people the question shows, and one of them.
	count_picked : Question -> Statement
	count_picked = |{ search, .. }| {
		sql: "SELECT count(*), min(id) FROM picked JOIN people ON id BETWEEN first AND last WHERE ${matches} AND id NOT IN (SELECT person FROM leaving)",
		params: [Text(needle(search))],
	}

	## Whether a search shows a person. `matches` is the same in SQL.
	finds : Str, Contact -> Bool
	finds = |search, { name, company, city, .. }| [name, company, city].any(|text| text.with_ascii_lowercased().contains(needle(search)))

	## Write down the picked people whom the search shows, for a later deletion.
	leave : U64, Str -> Statement
	leave = |press, search| {
		sql: "INSERT OR IGNORE INTO leaving SELECT ?2, id FROM picked JOIN people ON id BETWEEN first AND last WHERE ${matches}",
		params: [Text(needle(search)), Int(press.to_i64_wrap())],
	}

	## The same for one person by id. An edit that waits can have given them a name
	## that the search does not find, or they are not in the book yet.
	leave_one : Str
	leave_one = "INSERT OR IGNORE INTO leaving VALUES (?1, ?2)"

	left : U64 -> Statement
	left = |press| { sql: "SELECT person FROM leaving WHERE press = ?1", params: [Int(press.to_i64_wrap())] }

	## Delete the people of a press.
	drop_left : U64 -> List(Statement)
	drop_left = |press| [
		{ sql: "DELETE FROM people WHERE id IN (SELECT person FROM leaving WHERE press = ?1)", params: [Int(press.to_i64_wrap())] },
		{ sql: "DELETE FROM leaving WHERE press = ?1", params: [Int(press.to_i64_wrap())] },
	]
}

## Whether a person matches the text in ?1, which is folded already. `lower`
## folds ASCII letters and no others, as `Str.with_ascii_lowercased` does. A text in
## `instr` has no special characters, as one in a `LIKE` pattern has.
##
## This looks at every person. For notes or other long texts, make an FTS5 table
## and try it on the oldest macOS that your app supports.
matches : Str
matches = "(?1 = '' OR instr(lower(name), ?1) > 0 OR instr(lower(company), ?1) > 0 OR instr(lower(city), ?1) > 0)"

needle : Str -> Str
needle = |search| search.trim().with_ascii_lowercased()

## Equal texts stay in the order of their ids. SQLite compares the bytes of
## `family` and `given`, which are folded, and `NOCASE` folds ASCII letters.
order_by : Book.Order -> Str
order_by = |{ column, direction }| {
	way = direction_word(direction)
	match column {
		Name => "family ${way}, given ${way}, id ${way}"
		Company => "company COLLATE NOCASE ${way}, id ${way}"
		City => "city COLLATE NOCASE ${way}, id ${way}"
	}
}

direction_word : Book.Direction -> Str
direction_word = |direction| match direction {
	Ascending => "ASC"
	Descending => "DESC"
}

## People without a family name come first, under a heading of their own.
heading : Str -> Str
heading = |letter| match letter.to_utf8() {
	[] => "No family name"
	[c] if c >= 'a' and c <= 'z' => Str.from_utf8_lossy([c - 32])
	_ => letter
}

expect heading("") == "No family name" and heading("a") == "A" and heading("é") == "é" and heading("林") == "林"

## Fold the values of a name component for case-insensitive sorting.
searchable_name : List(Str) -> Str
searchable_name = |parts| Str.join_with(parts, " ").with_ascii_lowercased()

expect {
	contact = Contact.validate({ ..Contact.blank, name: "Rene van der Harten", note: "O'Neill\n\"quoted\"" })?.with_tags(["Family, friends", "Work"])
	cells = Book.to_cells({ id: 7, contact })
	Book.from_cells(cells.take_first(9)) == Ok({ id: 7, contact }) and cells.drop_first(9) == [Text("harten"), Text("rene van der")]
}

expect Book.line_from_cells([Text("l"), Null, Null, Null, Null, Null, Int(0)]) == Ok(Letter("L"))

## No bytes give 0 or an id that a sample has. Bytes that differ in any place
## give ids that differ, and the largest is still an INTEGER with room for people.
expect {
	zeros = List.repeat(0.U8, 7)
	most = Book.first_id(List.repeat(255.U8, 7))
	places = [0.U64, 1, 2, 3, 4, 5, 6].map(|at| Book.first_id(zeros.set(at, 1) ?? []))
	Book.first_id(zeros) > 200
		and Set.from_list(places.append(Book.first_id(zeros))).len() == 8
		and most + 0x1_0000_0000 < 0x7fff_ffff_ffff_ffff
}
