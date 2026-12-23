## Run the statements of `logic/Book.roc` in worker jobs. The page keeps one
## open database and gives it to each job of `ask`, which gives it back. An
## import and an export have a connection of their own, so they hold nobody up.
import logic.Book
import logic.Contact
import logic.Desk
import logic.Tags
import logic.VCard
import Csv
import pf.Engine exposing [File]
import pf.Files
import pf.Sqlite
import pf.System
import pf.Worker
import "../assets/contacts.vcf" as seed_vcard : List(U8)

## The jobs, and what each takes and answers.
Shelf := [].{

	## The book's name, which changes when a person starts a new one beside a
	## damaged one.
	name_of : U64 -> Str
	name_of = |number| if (number <= 1) "book" else "book-${number.to_str()}"

	Failure : [Damaged, NotOpened(Str)]

	# tag::shelf-ask[]
	## Do what waits at the desk, and answer with the page of rows. The database
	## comes back in every answer, also when a statement failed: an `Err` would
	## close it, and the selection with it. So the answer has a result for each
	## part, and the page sends again only what did not happen.
	ask : Worker.Task({ name : Str, request : Desk.Request(Sqlite.Db) }, Desk.Answer(Sqlite.Db), Failure)
	ask = Worker.task({
		name: "contacts/ask",
		# A quit waits for the edits that it takes along, and for those that the
		# page sends with its answer.
		on_quit: Finish,
		run!: |{ name, request }| {
			db = match request.book {
				Open(open) => open
				Closed => open_book!(name)?
			}
			# The gestures come first: they are about the rows that the page had.
			# An edit can delete the people that a gesture names, so it waits for it.
			(made, ran) = make_gestures!(db, request.gestures)
			kept = match ran {
				Ok({}) => write_all!(db, request.writes).map_err(explain)
				Err(problem) => Err(problem)
			}
			shown = match ran {
				Ok({}) => look!(db, request).map_err(explain)
				Err(problem) => Err(problem)
			}
			Ok({ db, free: free_ids!(), made, ran, kept, shown })
		},
	})

	# end::shelf-ask[]

	## Keep import errors distinct so the page can offer the right next action.
	## After `NotSeen` nobody knows whether an earlier run kept the file. Each of
	## the others says that the book has nobody from it.
	ImportError : [InvalidUtf8, EmptyFile, NoValidCards, FileTooLarge, Unreadable, NotKept(Str), NotSeen(Str)]

	# tag::contact-import[]
	## Read the file a piece at a time and write its people in one transaction,
	## so that a bad card or a stop leaves none of them. After each piece the job
	## says how many bytes it is through. The people get the ids
	## from `first` on. A second run with that id finds what the first one kept.
	import_cards : Worker.Task({ name : Str, file : File, first : U64 }, U64, ImportError)
	import_cards = Worker.task({
		name: "contacts/import-vcard",
		on_quit: Finish,
		run!: |{ name, file, first }| {
			if file.size() > 268_435_456 {
				return Err(FileTooLarge)
			}
			db = open_book!(name) ? |_| NotSeen("The address book could not be opened.")
			match number!(db, Book.imported(first)) ? |problem| NotSeen(words(problem)) {
				[Int(people)] => Ok(people.to_u64_wrap())
				_ => db.transaction!(|open| import!(open, file, first)).map_err(
					|problem| match problem {
						Db(error) => NotKept(words(error))
						User(error) => error
					},
				)
			}
		},
	})

	# end::contact-import[]

	## Read the rows on another connection and append them to a file, at most 256
	## at a time. It sees the book as it is when it starts. A row that is no
	## contact is left out and counted.
	export_file : Worker.Task({ name : Str, kind : Desk.Export }, { file : File, left_out : U64 }, [CannotEncode, TooLarge, NotRead])
	export_file = Worker.task({
		name: "contacts/export",
		run!: |{ name, kind }| {
			db = open_book!(name) ? |_| NotRead
			out = match kind {
				VCardFile => Files.build!({ name: "contacts.vcf", mime: Mime("text/vcard") })
				CsvFile => Files.build!({ name: "contacts.csv", mime: Mime("text/csv") })
			}
			if kind == CsvFile {
				header = Csv.encode([["Name", "Email", "City"]])?
				out.append!(header)?
			}
			var $left_out = 0.U64
			for! piece in db.pieces({ sql: "SELECT ${Book.columns} FROM people ORDER BY id" }) {
				rows = (piece ? |_| NotRead).to_list()
				contacts = rows.keep_oks(Book.from_cells).map(|{ contact, .. }| contact)
				$left_out = $left_out + rows.len() - contacts.len()
				bytes = match kind {
					VCardFile => VCard.render(contacts)
					CsvFile => Csv.encode(contacts.map(|contact| [contact.name, contact.email, contact.city]))?
				}
				out.append!(bytes)?
			}
			Ok({ file: out.finish!(), left_out: $left_out })
		},
	})
}

import_piece : U64
import_piece = 262_144

import! : Sqlite.Db, File, U64 => Try(U64, Shelf.ImportError)
import! = |db, file, first| {
	count = read_cards!(db, file, first)?
	run!(db, Book.note_import(first, count)) ? |problem| NotKept(words(problem))
	Ok(count)
}

read_cards! : Sqlite.Db, File, U64 => Try(U64, Shelf.ImportError)
read_cards! = |db, file, first| {
	var $rest = []
	var $count = 0.U64
	for span in file.spans(import_piece) ?? [] {
		seen = $rest.len()
		piece = file.read!(span) ? |_| Unreadable
		{ cards, rest } = VCard.whole_cards($rest.concat(piece), seen)
		$rest = rest
		if !cards.is_empty() {
			$count = $count + write_cards!(db, cards, first + $count)?
		}
		Worker.report_progress!({ done: span.start + span.len, total: Known(file.size()) })
	}
	# The last card can end without a line break.
	last = write_cards!(db, $rest, first + $count)
	match last {
		Ok(more) => Ok($count + more)
		Err(EmptyFile) if $count > 0 => Ok($count)
		Err(problem) => Err(problem)
	}
}

write_cards! : Sqlite.Db, List(U8), U64 => Try(U64, Shelf.ImportError)
write_cards! = |db, bytes, first| {
	contacts = VCard.parse(bytes) ? |error| match error {
		InvalidUtf8 => InvalidUtf8
		EmptyInput => EmptyFile
		MalformedVCard(_) => NoValidCards
	}
	_ = db.execute_each!({ sql: Book.put, rows: rows_from(first, contacts) }) ? |problem| NotKept(words(problem))
	Ok(contacts.len())
}

## A random start for the ids of new people, far above those of the samples.
## Two copies of the app can have one book open, and neither knows the ids that
## the other gives out.
free_ids! : () => U64
free_ids! = || Book.first_id(System.draw_random_bytes!(7) ?? crash "A job can draw random bytes.")

## Open the book, and make its tables if it has none. The first book gets the
## sample contacts, and a new one beside a damaged one starts empty. Either all
## of that is kept or nothing.
open_book! : Str => Try(Sqlite.Db, Shelf.Failure)
open_book! = |text| {
	name = Sqlite.DbName.from_str(text) ? |_| NotOpened("Could not open the address book.")
	db = Sqlite.open_app_db!({ name: name }) ? |problem| match problem {
		Sql({ code, .. }) if is_damage(code) => Damaged
		_ => NotOpened("Could not open the address book.")
	}
	prepare_book!(db, if (text == Shelf.name_of(1)) VCard.parse(seed_vcard) ?? [] else []) ? |problem| match problem {
		Sql({ code, .. }) if is_damage(code) => Damaged
		NotPrepared({ error: { code, .. }, .. }) if is_damage(code) => Damaged
		_ => NotOpened(words(problem))
	}
	Ok(db)
}

## SQLITE_CORRUPT and SQLITE_NOTADB, also with the detail in the higher bits.
is_damage : I32 -> Bool
is_damage = |code| code % 256 == 11 or code % 256 == 26

prepare_book! : Sqlite.Db, List(Contact) => Try({}, Sqlite.QueryError)
prepare_book! = |db, samples| {
	version = db.query!({ sql: "PRAGMA user_version" })?
	if version.rows.to_list() == [[Int(0)]] {
		db.transaction!(
			|open| {
				for sql in Book.schema {
					_ = open.execute!({ sql: sql })?
				}
				_ = open.execute_each!({ sql: Book.put, rows: rows_from(1, samples) })?
				Ok({})
			},
		) ? |problem| match problem {
			Db(error) => error
			User(error) => error
		}
	}
	for sql in Book.temporary {
		_ = db.execute!({ sql: sql })?
	}
	Ok({})
}

rows_from : U64, List(Contact) -> Iter(List(Sqlite.Cell))
rows_from = |first, contacts| contacts.map_with_index(|contact, index| Book.to_cells({ id: first + index, contact })).iter()

run! : Sqlite.Db, Book.Statement => Try({}, Sqlite.QueryError)
run! = |db, { sql, params }| db.execute!({ sql, params }).map_ok(|_| {})

## Make the gestures in order, and say how many were made. They change only the
## tables of this connection. So they take no transaction, which would wait for
## an import, and an edit never waits for them. One that fails half-way leaves
## the rest to the next job, which makes it again from its start.
make_gestures! : Sqlite.Db, List(Desk.Gesture) => (Desk.Made, Try({}, Desk.Problem))
make_gestures! = |db, gestures| {
	var $made = { count: 0, opened: [], closed: [], missed: Bool.False }
	for gesture in gestures {
		match make_gesture!(db, gesture) {
			Ok({ opened, closed, missed }) => {
				$made = { count: $made.count + 1, opened: $made.opened.concat(opened), closed: $made.closed.concat(closed), missed: $made.missed or missed }
			}
			Err(problem) => return ($made, Err(explain(problem)))
		}
	}
	($made, Ok({}))
}

make_gesture! : Sqlite.Db, Desk.Gesture => Try({ opened : List(Book.Row), closed : List(U64), missed : Bool }, Sqlite.QueryError)
make_gesture! = |db, gesture| {
	nothing = { opened: [], closed: [], missed: Bool.False }
	if !has_version!(db, gesture)? {
		return Ok({ ..nothing, missed: Bool.True })
	}
	for statement in statements_of(gesture) {
		run!(db, statement)?
	}
	match gesture {
		Open(id) => {
			found = number!(db, { sql: "SELECT ${Book.columns} FROM people WHERE id = ?1", params: [Int(id.to_i64_wrap())] })?
			Ok({ ..nothing, opened: [found].keep_oks(Book.from_cells) })
		}
		Leave({ press, cards, .. }) => {
			var $closed = []
			for id in cards {
				found = number!(db, { sql: "SELECT 1 FROM leaving WHERE press = ?1 AND person = ?2", params: [Int(press.to_i64_wrap()), Int(id.to_i64_wrap())] })?
				if !found.is_empty() {
					$closed = $closed.append(id)
				}
			}
			Ok({ ..nothing, closed: $closed })
		}
		_ => Ok(nothing)
	}
}

has_version! : Sqlite.Db, Desk.Gesture => Try(Bool, Sqlite.QueryError)
has_version! = |db, gesture| match gesture {
	Places({ version, .. }) | Leave({ version, .. }) => {
		found = number!(db, { sql: "SELECT 1 FROM versions WHERE version = ?1", params: [Int(version.to_i64_wrap())] })?
		Ok(!found.is_empty())
	}
	_ => Ok(Bool.True)
}

statements_of : Desk.Gesture -> List(Book.Statement)
statements_of = |gesture| {
	no_one = { sql: "DELETE FROM chosen", params: [] }
	match gesture {
		One({ id, change: Removed }) => [{ sql: "DELETE FROM chosen WHERE person = ?1", params: [Int(id.to_i64_wrap())] }]
		One({ id, change }) => {
			one = { sql: "INSERT OR IGNORE INTO chosen VALUES (?1)", params: [Int(id.to_i64_wrap())] }
			if (change == Replaced) [no_one, one] else [one]
		}
		Places({ version, change: Replaced(places) }) => [no_one].concat(places.map(|place| Book.choose_places(version, place)))
		Places({ version, change: Changed({ added, removed }) }) => removed.map(|place| Book.drop_places(version, place)).concat(added.map(|place| Book.choose_places(version, place)))
		NoOne => [no_one]
		Leave({ version, press, .. }) => Book.leave(version, press)
		Open(_) => []
	}
}

## One transaction, so the disk is asked once for all the edits that waited.
write_all! : Sqlite.Db, List(Desk.Write) => Try({}, Sqlite.QueryError)
write_all! = |db, writes| {
	if writes.is_empty() {
		return Ok({})
	}
	db.transaction!(
		|open| {
			for statement in writes.map(written).join() {
				run!(open, statement)?
			}
			Ok({})
		},
	).map_err(
		|problem| match problem {
			Db(error) => error
			User(error) => error
		},
	)
}

written : Desk.Write -> List(Book.Statement)
written = |write| match write {
	Put(row) => [{ sql: Book.put, params: Book.to_cells(row) }]
	# They can stay in `chosen`, which counts only who is in the book. A later edit
	# that brings them back selects them, and its gesture was made before this.
	Drop(id) => [{ sql: "DELETE FROM people WHERE id = ?1", params: [Int(id.to_i64_wrap())] }]
	DropLeft({ press, .. }) => Book.drop_left(press)
}

number! : Sqlite.Db, Book.Statement => Try(List(Sqlite.Cell), Sqlite.QueryError)
number! = |db, { sql, params }| db.query!({ sql, params, max_rows: 1 }).map_ok(|found| found.rows.to_list().first() ?? [])

look! : Sqlite.Db, Desk.Request(Sqlite.Db) => Try(Desk.Shown, Sqlite.QueryError)
look! = |db, { asked: { question, window, typing }, shown: before, renew, selects_first, gestures, writes, .. }| {
	is_other = renew or question != before.question or !writes.is_empty()
	base = if (is_other) fill!(db, question, before)? else before
	# The first person is selected when the app opens the book, and never when it
	# opens it again: the page would show somebody that no one selected.
	if selects_first {
		run!(db, Book.choose_places(base.version, { start: 0, count: if (base.rows == 0 or question.grouped) 2 else 1 }))?
	}
	(chosen, card) = if (is_other or !gestures.is_empty()) count!(db, question)? else (before.chosen, before.card)
	start = window.start.min(base.rows - window.count.min(base.rows))
	page = Book.page(base.version, { start, count: window.count })
	found = db.query!({ sql: page.sql, params: page.params, max_rows: window.count.to_u32_wrap() })?
	lines = found.rows.to_list().keep_oks(Book.line_from_cells)
	suggested = if (typing.is_empty()) [] else suggest!(db, typing)?
	Ok({ ..base, is_ready: Bool.True, start, lines, chosen, card, suggested })
}

## Give the question a new version of `shown`, and forget all but the last one.
fill! : Sqlite.Db, Book.Question, Desk.Shown => Try(Desk.Shown, Sqlite.QueryError)
fill! = |db, question, before| {
	version = before.version + 1
	for sql in ["DELETE FROM shown WHERE version <> ?1", "DELETE FROM versions WHERE version <> ?1"] {
		run!(db, { sql, params: [Int(before.version.to_i64_wrap())] })?
	}
	var $counts = []
	for { sql, params } in Book.fill(question, version) {
		$counts = $counts.append(db.execute!({ sql, params })?.rows_affected)
	}
	run!(db, { sql: "INSERT INTO versions VALUES (?1)", params: [Int(version.to_i64_wrap())] })?
	total = match number!(db, { sql: "SELECT count(*) FROM people", params: [] })? {
		[Int(all)] => all.to_u64_wrap()
		_ => 0
	}
	Ok({ ..before, question, version, rows: $counts.sum(), people: $counts.first() ?? 0, total })
}

count! : Sqlite.Db, Book.Question => Try((U64, [Nobody, One(Book.Row), Several(U64)]), Sqlite.QueryError)
count! = |db, question| match number!(db, Book.count_chosen(question))? {
	[Int(all), Int(1), Int(id)] => {
		cells = number!(db, { sql: "SELECT ${Book.columns} FROM people WHERE id = ?1", params: [Int(id)] })?
		Ok((all.to_u64_wrap(), Book.from_cells(cells).map_ok(|row| One(row)) ?? Nobody))
	}
	[Int(all), Int(seen), _] if seen > 1 => Ok((all.to_u64_wrap(), Several(seen.to_u64_wrap())))
	[Int(all), ..] => Ok((all.to_u64_wrap(), Nobody))
	_ => Ok((0, Nobody))
}

## Tags of the book that begin with what is typed, in the order of the people.
suggest! : Sqlite.Db, Str => Try(List(Str), Sqlite.QueryError)
suggest! = |db, typing| {
	var $found = []
	for! row in db.rows({ sql: "SELECT tags FROM people WHERE tags <> '' ORDER BY id" }) {
		match row? {
			[Text(packed)] => {
				$found = Tags.accepted($found.concat(Tags.matching(Contact.unpack_list(packed) ?? [], typing)))
				if $found.len() == 10 {
					return Ok($found)
				}
			}
			_ => {}
		}
	}
	Ok($found)
}

## Say what a failure means for the person, and leave the detail to a trace. A
## damaged page of the file shows only when a statement reads it.
explain : Sqlite.QueryError -> Desk.Problem
explain = |problem| match problem {
	Sql({ code, .. }) if is_damage(code) => Damaged
	NotPrepared({ error: { code, .. }, .. }) if is_damage(code) => Damaged
	_ => Why(words(problem))
}

words : Sqlite.QueryError -> Str
words = |problem| match problem {
	Sql({ code, .. }) if code % 256 == 13 => "The disk is full."
	StillBusy(_) => "Another program is writing to the address book."
	_ => "The address book could not be read or written."
}
