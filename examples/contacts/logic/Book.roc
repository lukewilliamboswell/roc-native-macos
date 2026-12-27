## Say how the book is kept in SQLite: its tables, a contact as a row, and the
## statements for each question. This is the only module that knows. Read
## src/Shelf.roc for the jobs that run the statements, and Contact for the card.
import Contact

## The people are rows of one table, each under an id that is never changed.
## `shown` and `picked` are temporary: they are on the one connection that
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

	## What a person chooses in the sidebar. A company goes by its name in small
	## letters, as `company_key` gives it, because "ACME" and "Acme" are one group.
	Group : [Everyone, Company(Str)]

	company_key : Str -> Str
	company_key = |company| company.with_ascii_lowercased()

	## A company of the sidebar, as the book spells it, and how many people it has.
	Company : { name : Str, people : U64 }

	## Everything that decides which rows the directory shows, and where.
	## `grouped` puts a heading over the people of each letter.
	Question : { group : Group, search : Str, order : Order, grouped : Bool }

	everyone : Question
	everyone = { group: Everyone, search: "", order: Book.default_order, grouped: Bool.False }

	## A row of the directory: a person, or the heading over the people whose
	## family name starts with a letter.
	Line : [Letter(Str), Person({ id : U64, name : Str, company : Str, city : Str, email : Str, going : Bool })]

	## Raise this with each change to the tables, and have `Shelf.roc` bring an
	## older book to it. `PRAGMA user_version` holds it.
	version : U64
	version = 2

	schema : List(Str)
	schema = [
		"CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL, company TEXT NOT NULL, email TEXT NOT NULL, phone TEXT NOT NULL, city TEXT NOT NULL, note TEXT NOT NULL, names TEXT NOT NULL, tags TEXT NOT NULL, family TEXT NOT NULL, given TEXT NOT NULL) STRICT",
		"CREATE INDEX people_by_name ON people (family, given)",
		"CREATE INDEX people_by_company ON people (company COLLATE NOCASE)",
		"CREATE INDEX people_by_city ON people (city COLLATE NOCASE)",
		"CREATE TABLE imports (first INTEGER PRIMARY KEY, people INTEGER NOT NULL) STRICT",
	].concat(Book.photos)

	## The table that a book of version 1 does not have.
	photos : List(Str)
	photos = [
		"CREATE TABLE photos (person INTEGER PRIMARY KEY REFERENCES people (id) ON DELETE CASCADE, picture BLOB NOT NULL) STRICT",
		"PRAGMA user_version = ${Book.version.to_str()}",
	]

	## `shown` has the order of the rows for a question, so any page of them is
	## found by place. Each change gives it a new version, and the one before
	## stays, because a person can select rows on it until the page has the new.
	## `picked` has the selected people for one question at a time, as runs of ids.
	## `versions` has those that `shown` holds, because one can have no rows.
	temporary : List(Str)
	temporary = [
		"CREATE TEMP TABLE shown (version INTEGER NOT NULL, place INTEGER NOT NULL, person INTEGER, letter TEXT, PRIMARY KEY (version, place)) WITHOUT ROWID",
		"CREATE TEMP TABLE versions (version INTEGER PRIMARY KEY)",
		"CREATE TEMP TABLE picked (first INTEGER PRIMARY KEY, last INTEGER NOT NULL)",
	]

	## Write a person. Written twice, this leaves what one write leaves, so the
	## page can send an edit again when it does not know whether it was kept.
	put : Str
	put = "INSERT INTO people (id, name, company, email, phone, city, note, names, tags, family, given) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11) ON CONFLICT (id) DO UPDATE SET name = excluded.name, company = excluded.company, email = excluded.email, phone = excluded.phone, city = excluded.city, note = excluded.note, names = excluded.names, tags = excluded.tags, family = excluded.family, given = excluded.given"

	## Add a person of an import. A card that stayed open can have saved this person
	## into a new book before the import runs again there, and that edit stays.
	add : Str
	add = "INSERT INTO people (id, name, company, email, phone, city, note, names, tags, family, given) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11) ON CONFLICT (id) DO NOTHING"

	put_photo : U64, List(U8) -> Statement
	put_photo = |person, bytes| { sql: "INSERT INTO photos VALUES (?1, ?2) ON CONFLICT (person) DO UPDATE SET picture = excluded.picture", params: [Int(person.to_i64_wrap()), Blob(bytes)] }

	drop_photo : U64 -> Statement
	drop_photo = |person| { sql: "DELETE FROM photos WHERE person = ?1", params: [Int(person.to_i64_wrap())] }

	## How many of the people of a statement with `columns` have a photo.
	photos_among : Statement -> Statement
	photos_among = |{ sql, params }| { sql: "SELECT count(*) FROM photos WHERE person IN (SELECT id FROM (${sql}))", params }

	photo_of : U64 -> Statement
	photo_of = |person| { sql: "SELECT picture FROM photos WHERE person = ?1", params: [Int(person.to_i64_wrap())] }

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

	## Everybody whom a question shows, in its order, with all their columns.
	found : Question -> Statement
	found = |question| {
		sql: "SELECT ${Book.columns} FROM people WHERE ${matches(question.group)} ORDER BY ${order_by(question.order)}",
		params: sought(question),
	}

	## The first row is at place 0. A heading takes a place of its own.
	fill : Question, U64 -> List(Statement)
	fill = |question, number| {
		{ order, grouped, .. } = question
		by = order_by(order)
		way = direction_word(order.direction)
		(headings, letter) = if (grouped) (" + dense_rank() OVER (ORDER BY substr(family, 1, 1) ${way})", "substr(family, 1, 1)") else ("", "NULL")
		people = {
			sql: "INSERT INTO shown (version, place, person, letter) SELECT ?3, row_number() OVER (ORDER BY ${by}) - 1${headings}, id, ${letter} FROM people WHERE ${matches(question.group)}",
			params: sought(question).append(Int(number.to_i64_wrap())),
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
		sql: "SELECT letter, id, name, company, city, email FROM shown LEFT JOIN people ON id = shown.person WHERE version = ?1 AND place >= ?2 AND place < ?3 ORDER BY place",
		params: [Int(number.to_i64_wrap()), Int(start.to_i64_wrap()), Int((start + count).to_i64_wrap())],
	}

	line_from_cells : List(Cell) -> Try(Line, [NotALine])
	line_from_cells = |cells| match cells {
		[_, Int(id), Text(name), Text(company), Text(city), Text(email)] => Ok(Person({ id: id.to_u64_wrap(), name, company, city, email, going: Bool.False }))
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
	count_picked = |question| {
		sql: "SELECT count(*), min(id) FROM picked JOIN people ON id BETWEEN first AND last WHERE ${matches(question.group)}",
		params: sought(question),
	}

	## Whether a question shows a person. `matches` is the same in SQL.
	finds : Question, Contact -> Bool
	finds = |{ group, search, .. }, { name, company, city, .. }| {
		in_group = group == Everyone or group == Company(Book.company_key(company))
		in_group and [name, company, city].any(|text| text.with_ascii_lowercased().contains(needle(search)))
	}

	## The largest companies in the order of the alphabet, at most `most_companies`,
	## and always the chosen one. So the page holds no more however large the book is.
	companies : Group -> Statement
	companies = |group| {
		sql: "SELECT name, people FROM (SELECT min(company) AS name, count(*) AS people FROM people WHERE trim(company) <> '' GROUP BY company COLLATE NOCASE HAVING count(*) >= ?1 OR company = ?2 COLLATE NOCASE ORDER BY company = ?2 COLLATE NOCASE DESC, people DESC, name COLLATE NOCASE LIMIT ?3) ORDER BY name COLLATE NOCASE",
		params: [Int(Book.least_people.to_i64_wrap()), Text(chosen_company(group)), Int(Book.most_companies.to_i64_wrap())],
	}

	most_companies : U64
	most_companies = 100

	least_people : U64
	least_people = 3

	company_from_cells : List(Cell) -> Try(Company, [NotACompany])
	company_from_cells = |cells| match cells {
		[Text(name), Int(people)] => Ok({ name, people: people.to_u64_wrap() })
		_ => Err(NotACompany)
	}

	## Finds a row while a company has anybody.
	anybody_in : Str -> Statement
	anybody_in = |key| { sql: "SELECT 1 FROM people WHERE company = ?1 COLLATE NOCASE LIMIT 1", params: [Text(key)] }

	## The picked people whom the question shows.
	shown_of_picked : Question -> Statement
	shown_of_picked = |question| {
		sql: "SELECT id FROM picked JOIN people ON id BETWEEN first AND last WHERE ${matches(question.group)}",
		params: sought(question),
	}

	## The same people whole, for an export.
	cards_of_picked : Question -> Statement
	cards_of_picked = |question| {
		sql: "SELECT ${Book.columns} FROM picked JOIN people ON id BETWEEN first AND last WHERE ${matches(question.group)} ORDER BY id",
		params: sought(question),
	}

	## Delete the people of one run of ids.
	drop : Str
	drop = "DELETE FROM people WHERE id BETWEEN ?1 AND ?2"
}

## Whether a person matches the text in ?1, which is folded already, and is in the
## company in ?2. `sought` gives both. `lower`
## folds ASCII letters and no others, as `Str.with_ascii_lowercased` does. A text in
## `instr` has no special characters, as one in a `LIKE` pattern has.
##
## This looks at every person. For notes or other long texts, make an FTS5 table
## and try it on the oldest macOS that your app supports.
matches : Book.Group -> Str
matches = |group| {
	# So SQLite reads no more than the people of a chosen company.
	in_group = if (group == Everyone) "?2 = ''" else "company = ?2 COLLATE NOCASE"
	"${in_group} AND (?1 = '' OR instr(lower(name), ?1) > 0 OR instr(lower(company), ?1) > 0 OR instr(lower(city), ?1) > 0)"
}

sought : Book.Question -> List(Book.Cell)
sought = |{ group, search, .. }| [Text(needle(search)), Text(chosen_company(group))]

chosen_company : Book.Group -> Str
chosen_company = |group| match group {
	Everyone => ""
	Company(key) => key
}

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

expect Book.line_from_cells([Text("l"), Null, Null, Null, Null, Null]) == Ok(Letter("L"))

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
