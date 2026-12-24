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
import pf.Print
import pf.RowSet
import pf.Sqlite
import pf.System
import pf.Worker

## The jobs, and what each takes and answers.
Shelf := [].{

	## The book's name, which changes when a person starts a new one beside a
	## damaged one.
	name_of : U64 -> Str
	name_of = |number| if (number <= 1) "book" else "book-${number.to_str()}"

	Failure : [Damaged, NotOpened(Str)]

	## The largest photo of a card. A value in a database has at most 16 MiB.
	photo_limit : U64
	photo_limit = 15_728_640

	## The selection, as the list keeps it. A row's number is the person's id.
	Chosen : RowSet(Book.Question)

	## A set of people that waits for no click, such as those of a question.
	these : List(U64) -> Chosen
	these = |ids| RowSet.none().only(RowSet.Rows.of(ids))

	rows_of : Chosen -> RowSet.Rows
	rows_of = |chosen| chosen.rows() ?? RowSet.Rows.of([])

	Request : Desk.Request(Sqlite.Db, Chosen, File)

	Answer : Desk.Answer(Sqlite.Db, Chosen, File)

	# tag::shelf-ask[]
	## Do what waits at the desk, and answer with the page of rows. The database
	## comes back in every answer, also when a statement failed: an `Err` would
	## close it. So the answer has a result for each
	## part, and the page sends again only what did not happen.
	ask : Worker.Task({ name : Str, request : Request }, Answer, Failure)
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
			(chosen, changed, decided) = decide!(db, request.chosen)
			(made, ran) = match decided {
				Ok({}) => make_gestures!(db, request.gestures, changed)
				Err(problem) => (nothing_made(changed), Err(problem))
			}
			# A slow disk of the person must not hold a transaction open, so read their photos first.
			{ writes, said } = with_own_photos!(request.writes)
			kept = match ran {
				Ok({}) => write_all!(db, writes)
				Err(problem) => Err(problem)
			}
			looked = match ran {
				Ok({}) => look!(db, { ..request, chosen, writes }).map_err(explain)
				Err(problem) => Err(problem)
			}
			shown = looked.map_ok(|found| found.shown)
			companies = looked.map_ok(|found| found.companies) ?? Unchanged
			Ok({ db, free: free_ids!(), chosen, made, ran, kept, shown, companies, said })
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

	Export : { name : Str, export : Desk.Export(Chosen) }

	Exported : { made : [File(File), Document(Print.Document)], left_out : Desk.LeftOut }

	## `NobodyLeft`: the people of the export were deleted since.
	ExportError : [CannotEncode, TooLarge, NotRead, NobodyLeft]

	## Make a file that the person then saves, or a document for the print panel.
	export_file : Worker.Task(Export, Exported, ExportError)
	export_file = Worker.task({ name: "contacts/export", run!: export! })

	## Make a file that somebody waits for where the person dropped it, so a quit
	## waits too.
	drop_file : Worker.Task(Export, Exported, ExportError)
	drop_file = Worker.task({ name: "contacts/drop", on_quit: Finish, run!: export! })
}

# tag::contact-export[]
## Read the rows on another connection and append them to a file or a printed
## document, at most 256 at a time. It sees the book as it is when it starts. A row that is no
## contact is left out and counted.
export! : Shelf.Export => Try(Shelf.Exported, Shelf.ExportError)
export! = |{ name, export: { kind, whom, .. } }| {
	db = open_book!(name) ? |_| NotRead
	wanted = match whom {
		Everyone => { sql: "SELECT ${Book.columns} FROM people ORDER BY id", params: [] }
		Some({ chosen, question }) => {
			pick!(db, Shelf.rows_of(chosen)) ? |_| NotRead
			Book.cards_of_picked(question)
		}
		Found(question) => Book.found(question)
	}
	out = match kind {
		VCardFile => Cards(Files.build!({ name: "contacts.vcf", mime: Mime("text/vcard") }))
		CsvFile => {
			lines = Files.build!({ name: "contacts.csv", mime: Mime("text/csv") })
			lines.append!(Csv.encode([["Name", "Email", "City"]])?)?
			Lines(lines)
		}
		Pages => {
			pages = Print.build!({})
			# The headings stand there also when nobody is found.
			pages.append!([Heading("Contacts"), Print.rows(printed_columns, [])])?
			Paper(pages)
		}
	}
	var $read = 0.U64
	var $left_out = 0.U64
	for! piece in db.pieces({ sql: wanted.sql, params: wanted.params }) {
		rows = (piece ? |_| NotRead).to_list()
		contacts = rows.keep_oks(Book.from_cells).map(|{ contact, .. }| contact)
		$read = $read + rows.len()
		$left_out = $left_out + rows.len() - contacts.len()
		match out {
			Cards(file) => file.append!(VCard.render(contacts))?
			Lines(file) => file.append!(Csv.encode(contacts.map(|contact| [contact.name, contact.email, contact.city]))?)?
			Paper(pages) => pages.append!([Print.rows(printed_columns, contacts)])?
		}
	}
	# Some people were asked for, so a file with nobody would be a wrong one.
	match whom {
		Some(_) if $read == 0 => Err(NobodyLeft)
		Some(_) if $read == $left_out => Err(NotRead)
		_ => {
			made = match out {
				Cards(file) => File(file.finish!())
				Lines(file) => File(file.finish!())
				Paper(pages) => Document(pages.finish!())
			}
			# A vCard has none of the photos, and the person must hear of that.
			photos = match kind {
				VCardFile => match number!(db, Book.photos_among(wanted)) ? |_| NotRead {
					[Int(count)] => count.to_u64_wrap()
					_ => 0
				}
				_ => 0
			}
			Ok({ made, left_out: { contacts: $left_out, photos } })
		}
	}
}

# end::contact-export[]

printed_columns : List(Print.Column(Contact))
printed_columns = [
	{ heading: "Name", cell: |contact| contact.name, share: 3 },
	{ heading: "Company", cell: |contact| contact.company, share: 3 },
	{ heading: "City", cell: |contact| contact.city, share: 2 },
	{ heading: "Phone", cell: |contact| contact.phone, share: 2 },
	{ heading: "Email", cell: |contact| contact.email, share: 4 },
]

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
	_ = db.execute_each!({ sql: Book.add, rows: rows_from(first, contacts) }) ? |problem| NotKept(words(problem))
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
	prepare_book!(db, { with_samples: text == Shelf.name_of(1) })?
	Ok(db)
}

failure : Sqlite.QueryError -> Shelf.Failure
failure = |problem| match problem {
	Sql({ code, .. }) if is_damage(code) => Damaged
	NotPrepared({ error: { code, .. }, .. }) if is_damage(code) => Damaged
	_ => NotOpened(words(problem))
}

## SQLITE_CORRUPT and SQLITE_NOTADB, also with the detail in the higher bits.
is_damage : I32 -> Bool
is_damage = |code| code % 256 == 11 or code % 256 == 26

prepare_book! : Sqlite.Db, { with_samples : Bool } => Try({}, Shelf.Failure)
prepare_book! = |db, { with_samples }| {
	version = db.query!({ sql: "PRAGMA user_version" }) ? failure
	if version.rows.to_list() == [[Int(0)]] {
		# tag::sample-people[]
		# The app ships the samples in `assets/`. Open the file before the transaction,
		# which holds up every other job that writes.
		samples = if (with_samples) [Files.asset!("contacts.vcf") ? |_| no_samples] else []
		db.transaction!(
			|open| {
				for sql in Book.schema {
					_ = open.execute!({ sql: sql }) ? failure
				}
				for file in samples {
					_ = read_cards!(open, file, 1) ? |problem| match problem {
						NotKept(why) => NotOpened(why)
						_ => no_samples
					}
				}
				Ok({})
			},
		) ? |problem| match problem {
			Db(error) => failure(error)
			User(error) => error
		}
		# end::sample-people[]
	}
	if version.rows.to_list() == [[Int(1)]] {
		# Two copies of the app can open an old book, so look again in the transaction.
		db.transaction!(
			|open| {
				if number!(open, { sql: "PRAGMA user_version", params: [] })? == [Int(1)] {
					for sql in Book.photos {
						_ = open.execute!({ sql: sql })?
					}
				}
				Ok({})
			},
		) ? |problem| match problem {
			Db(error) => failure(error)
			User(error) => failure(error)
		}
	}
	for sql in Book.temporary {
		_ = db.execute!({ sql: sql }) ? failure
	}
	Ok({})
}

no_samples : Shelf.Failure
no_samples = NotOpened("The sample contacts could not be read.")

rows_from : U64, List(Contact) -> Iter(List(Sqlite.Cell))
rows_from = |first, contacts| contacts.map_with_index(|contact, index| Book.to_cells({ id: first + index, contact })).iter()

run! : Sqlite.Db, Book.Statement => Try({}, Sqlite.QueryError)
run! = |db, { sql, params }| db.execute!({ sql, params }).map_ok(|_| {})

# tag::contact-choice[]
## Decide the clicks and keys that the page could not, because they are about rows
## that it did not have. If the rows can't be read they wait for the next job.
decide! : Sqlite.Db, Shelf.Chosen => (Shelf.Chosen, Bool, Try({}, Desk.Problem))
decide! = |db, chosen| match chosen.applied!(|asked| lines!(db, asked)) {
	Ok(Applied(now)) => (now, Bool.False, Ok({}))
	Ok(RowsChanged(now)) => (now, Bool.True, Ok({}))
	Err(problem) => (chosen, Bool.False, Err(explain(problem)))
}

## Lines of the version that the person saw. A new connection does not have it, and
## then these are of a new version, with the book as it is now.
lines! : Sqlite.Db, RowSet.Reading(Book.Question) => Try(RowSet.Lines, Sqlite.QueryError)
lines! = |db, { question, version, start, count }| {
	found = number!(db, { sql: "SELECT 1 FROM versions WHERE version = ?1", params: [Int(version.to_i64_wrap())] })?
	number = if (found.is_empty()) fill_apart!(db, question)? else version
	total = match number!(db, Book.last_place(number))? {
		[Int(last)] => last.to_u64_wrap() + 1
		_ => 0
	}
	first = start.min(total)
	{ sql, params } = Book.people_at(number, { start: first, count: count.min(total - first) })
	var $lines = []
	for! piece in db.pieces({ sql, params }) {
		$lines = $lines.concat(
			piece?.to_list().map(
				|cells| match cells {
					[Int(id)] => Row(id.to_u64_wrap())
					_ => Heading
				},
			),
		)
	}
	Ok({ version: number, total, lines: $lines })
}

# end::contact-choice[]

## Fill a version that no page and no earlier job had, because a version stands for one
## order. The selection keeps places in it, and the book can change before the next loss.
## It lasts until the next `fill!`.
fill_apart! : Sqlite.Db, Book.Question => Try(U64, Sqlite.QueryError)
fill_apart! = |db, question| {
	version = free_ids!()
	run!(db, { sql: "DELETE FROM shown WHERE version NOT IN (SELECT version FROM versions)", params: [] })?
	for statement in Book.fill(question, version) {
		run!(db, statement)?
	}
	run!(db, { sql: "INSERT INTO versions VALUES (?1)", params: [Int(version.to_i64_wrap())] })?
	Ok(version)
}

nothing_made : Bool -> Desk.Made(Shelf.Chosen, File)
nothing_made = |changed| { count: 0, opened: [], asked: [], changed }

## Make the gestures in order, and say how many were made. They only read, so an edit
## that waits for an import doesn't hold them up. One that fails is for the next job.
make_gestures! : Sqlite.Db, List(Desk.Gesture(Shelf.Chosen)), Bool => (Desk.Made(Shelf.Chosen, File), Try({}, Desk.Problem))
make_gestures! = |db, gestures, changed| {
	var $made = nothing_made(changed)
	for gesture in gestures {
		match make_gesture!(db, gesture) {
			Ok({ opened, asked }) => {
				$made = { ..$made, count: $made.count + 1, opened: $made.opened.concat(opened), asked: $made.asked.concat(asked) }
			}
			Err(problem) => return ($made, Err(explain(problem)))
		}
	}
	($made, Ok({}))
}

make_gesture! : Sqlite.Db, Desk.Gesture(Shelf.Chosen) => Try({ opened : List(Desk.Person(File)), asked : List(Desk.Deletion(Shelf.Chosen)) }, Sqlite.QueryError)
make_gesture! = |db, gesture| match gesture {
	Open(id) => {
		found = person!(db, id)?
		photo = if (found.is_empty()) NoPhoto else photo!(db, id)?
		Ok({ opened: found.map(|{ contact, .. }| { id, contact, photo }), asked: [] })
	}
	Ask({ question, chosen, seen }) => {
		pick!(db, Shelf.rows_of(chosen))?
		{ sql, params } = Book.shown_of_picked(question)
		var $ids = seen
		for! piece in db.pieces({ sql, params }) {
			$ids = $ids.concat(
				piece?.to_list().keep_oks(
					|cells| match cells {
						[Int(id)] => Ok(id.to_u64_wrap())
						_ => Err(NoId)
					},
				),
			)
		}
		people = Shelf.these($ids)
		count = people.count()
		only = if (count == 1) person!(db, $ids.first() ?? 0)? else []
		name = only.first().map_ok(|{ contact, .. }| contact.name) ?? ""
		Ok({ opened: [], asked: [{ people, count, name }] })
	}
}

## The person with this id, if the book has them.
person! : Sqlite.Db, U64 => Try(List(Book.Row), Sqlite.QueryError)
person! = |db, id| {
	found = number!(db, { sql: "SELECT ${Book.columns} FROM people WHERE id = ?1", params: [Int(id.to_i64_wrap())] })?
	Ok([found].keep_oks(Book.from_cells))
}

## The photo of a person. Only an open card asks for it.
photo! : Sqlite.Db, U64 => Try(Desk.Photo(File), Sqlite.QueryError)
photo! = |db, id| match number!(db, Book.photo_of(id))? {
	[Blob(bytes)] => {
		match photo_file!(bytes) {
			Photo(file) => Ok(Photo(file))
			_ => Ok(NoPhoto)
		}
	}
	_ => Ok(NoPhoto)
}

## Give the database the selected people in place of those before. However many
## there are, people whose ids follow each other are one row.
pick! : Sqlite.Db, RowSet.Rows => Try({}, Sqlite.QueryError)
pick! = |db, rows| {
	run!(db, { sql: "DELETE FROM picked", params: [] })?
	db.execute_each!({ sql: Book.pick, rows: rows.runs().map(Book.run_to_cells).iter() }).map_ok(|_| {})
}

## The edits with a copy of each new photo that belongs to the app. After this nobody
## needs the person's file, which can be on a disk that they want to eject.
with_own_photos! : List(Desk.Write(Shelf.Chosen, File)) => { writes : List(Desk.Write(Shelf.Chosen, File)), said : List(Str) }
with_own_photos! = |writes| {
	var $own = []
	var $said = []
	for write in writes {
		match write {
			Put({ id, contact, photo: Photo(file) }) => match file.contents!({ max_bytes: Shelf.photo_limit }) {
				Ok(bytes) => {
					$own = $own.append(Put({ id, contact, photo: photo_file!(bytes) }))
				}
				Err(_) => {
					$own = $own.append(Put({ id, contact, photo: Same }))
					$said = $said.append("The new photo of ${contact.name} could not be read, so it was not saved.")
				}
			}
			_ => {
				$own = $own.append(write)
			}
		}
	}
	{ writes: $own, said: $said }
}

photo_file! : List(U8) => [Same, NoPhoto, Photo(File)]
photo_file! = |bytes| {
	builder = Files.build!({ name: "photo" })
	match builder.append!(bytes) {
		Ok({}) => Photo(builder.finish!())
		Err(TooLarge) => Same
	}
}

## One transaction, so the disk is asked once for all the edits that waited.
write_all! : Sqlite.Db, List(Desk.Write(Shelf.Chosen, File)) => Try({}, Desk.Problem)
write_all! = |db, writes| {
	if writes.is_empty() {
		return Ok({})
	}
	db.transaction!(
		|open| {
			for write in writes {
				match write {
					Put({ id, contact, photo }) => {
						run!(open, { sql: Book.put, params: Book.to_cells({ id, contact }) }).map_err(explain)?
						match photo {
							Same => {}
							NoPhoto => run!(open, Book.drop_photo(id)).map_err(explain)?
							Photo(file) => {
								bytes = file.contents!({ max_bytes: Shelf.photo_limit }) ? |_| Why("The photo of ${contact.name} could not be read.")
								run!(open, Book.put_photo(id, bytes)).map_err(explain)?
							}
						}
					}
					Drop(people) => {
						_ = open.execute_each!({ sql: Book.drop, rows: Shelf.rows_of(people).runs().map(Book.run_to_cells).iter() }) ? explain
					}
				}
			}
			Ok({})
		},
	).map_err(
		|problem| match problem {
			Db(error) => explain(error)
			User(error) => error
		},
	)
}

number! : Sqlite.Db, Book.Statement => Try(List(Sqlite.Cell), Sqlite.QueryError)
number! = |db, { sql, params }| db.query!({ sql, params, max_rows: 1 }).map_ok(|found| found.rows.to_list().first() ?? [])

look! : Sqlite.Db, Shelf.Request => Try({ shown : Desk.Shown(File), companies : Desk.Companies }, Sqlite.QueryError)
look! = |db, { asked: { question: asked, window, typing, picks }, shown: before, renew, selects_first, chosen, gestures, writes, .. }| {
	is_changed = renew or !writes.is_empty()
	question = { ..asked, group: still!(db, asked.group)? }
	# Another choice counts again too, because a small company stays only while it is chosen.
	companies = if (is_changed or question.group != before.question.group) These(companies!(db, question.group)?) else Unchanged
	is_other = is_changed or question != before.question
	base = if (is_other) fill!(db, question, before)? else before
	# The first person is selected when the app opens the book, and never when it
	# opens it again: the page would show somebody that no one selected. The page
	# does the same.
	now = if selects_first {
		match number!(db, Book.first_person(base.version))? {
			[Int(id)] => chosen.only(RowSet.Rows.of([id.to_u64_wrap()]))
			_ => chosen
		}
	} else {
		chosen
	}
	card = if is_other or picks != before.picks or !gestures.is_empty() {
		match card!(db, question, now)? {
			Alone({ id, contact }) => {
				held = held_photo({ before: if (renew) Nobody else before.card, writes }, id)
				photo = match held {
					Ok(here) => here
					Err(NotHeld) => photo!(db, id)?
				}
				One({ id, contact, photo })
			}
			Nobody => Nobody
			Several(count) => Several(count)
		}
	} else before.card
	start = window.start.min(base.rows - window.count.min(base.rows))
	page = Book.page(base.version, { start, count: window.count })
	found = db.query!({ sql: page.sql, params: page.params, max_rows: window.count.to_u32_wrap() })?
	lines = found.rows.to_list().keep_oks(Book.line_from_cells)
	suggested = if (typing.is_empty()) [] else suggest!(db, typing)?
	Ok({ shown: { ..base, is_ready: Bool.True, start, lines, card, picks, suggested }, companies })
}

## A chosen company of which nobody is left gives way to everyone.
still! : Sqlite.Db, Book.Group => Try(Book.Group, Sqlite.QueryError)
still! = |db, group| match group {
	Company(key) if number!(db, Book.anybody_in(key))?.is_empty() => Ok(Everyone)
	_ => Ok(group)
}

companies! : Sqlite.Db, Book.Group => Try(List(Book.Company), Sqlite.QueryError)
companies! = |db, group| {
	{ sql, params } = Book.companies(group)
	var $found = []
	for! piece in db.pieces({ sql, params }) {
		$found = $found.concat(piece?.to_list().keep_oks(Book.company_from_cells))
	}
	Ok($found)
}

## Give the question a new version of `shown`, and forget all but the last one.
fill! : Sqlite.Db, Book.Question, Desk.Shown(File) => Try(Desk.Shown(File), Sqlite.QueryError)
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

## The photo of a card as the page or an edit has it, so that a picture on the
## screen stays when the book is read again.
held_photo : { before : Desk.Card(File), writes : List(Desk.Write(Shelf.Chosen, File)) }, U64 -> Try(Desk.Photo(File), [NotHeld])
held_photo = |{ before, writes }, person| {
	from_card = match before {
		One({ id, photo, .. }) if id == person => Ok(photo)
		_ => Err(NotHeld)
	}
	writes.fold(
		from_card,
		|held, write| match write {
			Put({ id, photo: Photo(file), .. }) if id == person => Ok(Photo(file))
			Put({ id, photo: NoPhoto, .. }) if id == person => Ok(NoPhoto)
			Drop(people) if people.contains(person) => Err(NotHeld)
			_ => held
		},
	)
}

## The card of the only selected person whom the question shows, or how many of
## them there are.
card! : Sqlite.Db, Book.Question, Shelf.Chosen => Try([Nobody, Alone(Book.Row), Several(U64)], Sqlite.QueryError)
card! = |db, question, chosen| match chosen.rows() {
	Ok(rows) if chosen.count() > 0 => {
		pick!(db, rows)?
		match number!(db, Book.count_picked(question))? {
			[Int(1), Int(id)] => {
				cells = number!(db, { sql: "SELECT ${Book.columns} FROM people WHERE id = ?1", params: [Int(id)] })?
				Ok(Book.from_cells(cells).map_ok(|row| Alone(row)) ?? Nobody)
			}
			[Int(seen), _] if seen > 1 => Ok(Several(seen.to_u64_wrap()))
			_ => Ok(Nobody)
		}
	}
	_ => Ok(Nobody)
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
