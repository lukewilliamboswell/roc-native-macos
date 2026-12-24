## Say what the page asks of the book, and when. One job has the open database
## at a time, so everything that a person does meanwhile waits here, in order,
## and the answer of that job starts the next one. Read Book for the statements
## and src/Shelf.roc for the job.
import Book

## `db` is the open database, `chosen` the selection of the list and `rows` some
## selected people. The app passes a `RowSet` and its `Rows`. This module never
## looks into them, so its tests use a number and lists of ids.
Desk(db, chosen, rows) := {
	place : [Closed, Here(db), Away],
	job : Job(db, chosen, rows),
	jobs : U64,
	wanted : Asked,
	answered : Asked,
	shown : Shown,
	chosen : chosen,
	gestures : List(Gesture(rows)),
	writes : List(Write(rows)),
	next : U64,
	is_numbered : Bool,
	presses : U64,
	importing : Bool,
	is_stale : Bool,

	## Whether nobody made a gesture since the app opened this book. Until its rows
	## are read the first person is to be selected, and a gesture ends that for good.
	is_untouched : Bool,
	trouble : Trouble,
	exports : List(Export),
	exporting : [NoExport, Export({ number : U64, kind : Export })],
}.{

	## A file of the whole book, for a person to save.
	Export : [VCardFile, CsvFile]

	## The number makes two requests for the same thing two jobs.
	Job(open, chosen, rows) : [NoJob, Job({ number : U64, request : Request(open, chosen, rows) })]

	Window : { start : U64, count : U64 }

	## What decides which rows, which card and which suggestions an answer brings.
	## `picks` counts the changes of the selection.
	Asked : { question : Book.Question, window : Window, typing : Str, picks : U64 }

	## A request holds the selection, all the gestures that wait, and the edits
	## that `batch` gives. `renew` asks for `shown` again although the question
	## is the same. `selects_first` asks to select the first person.
	Request(open, chosen, rows) : { book : [Closed, Open(open)], asked : Asked, shown : Shown, renew : Bool, selects_first : Bool, chosen : chosen, gestures : List(Gesture(rows)), writes : List(Write(rows)) }

	## What the last answer said. The next request sends it along without its
	## `lines`, so that a job counts again only what can have changed.
	Shown : {
		is_ready : Bool,
		question : Book.Question,
		version : U64,

		## Rows with headings, people among them, and people in the book.
		rows : U64,
		people : U64,
		total : U64,
		start : U64,
		lines : List(Book.Line),

		## The selected people whom the question shows, after so many picks.
		card : [Nobody, One(Book.Row), Several(U64)],
		picks : U64,
		suggested : List(Str),
	}

	## What a person did that asks the book, in order. The job says how many it
	## made, and those are not sent again unless the database is lost. One that
	## failed half-way can be made again from its start. `Leave` is a press of Delete.
	Gesture(rows) : [Open(U64), Leave(Leave(rows))]

	## The selected people at a press of Delete. The job writes down those of them
	## whom the search showed, and answers who they are. From then on the press means
	## these ids, however the book or the search changes. The page has taken `seen`
	## out of the selection, and `cards` are open.
	Leave(rows) : { press : U64, whom : [ShownBy(Str, rows), Found(rows)], seen : List(U64), cards : List(U64) }

	## An edit. A job can end after it wrote and before it answered, so its edits
	## are sent again, and leave what they left the first time. `DropLeft` deletes
	## the people of a `Leave`.
	Write(rows) : [Put(Book.Row), Drop(U64), DropLeft(Leave(rows))]

	Trouble : [Fine, NotKept(Str), NotRead(Str), Damaged]

	Problem : [Damaged, Why(Str)]

	## What the gestures of a request came to: how many were made, the cards to
	## show, the open cards whose person is deleted, and whom each press of Delete
	## means. `more` are those of them that the page did not know. `changed` says that a click on a row
	## that had not loaded came to nothing, because the rows are others now.
	Made(rows) : { count : U64, opened : List(Book.Row), closed : List(U64), left : List({ press : U64, found : rows, more : rows }), changed : Bool }

	## `ran` says whether all the gestures of the request were made, `kept` whether
	## its edits are in the book and `shown` whether the rows were read. Each can
	## fail without the others. New people get ids from `free` on. `chosen` is the
	## selection of the request, with the gestures of the list decided.
	Answer(open, chosen, rows) : { db : open, free : U64, chosen : chosen, made : Made(rows), ran : Try({}, Problem), kept : Try({}, Problem), shown : Try(Shown, Problem) }

	## The app's own choice of who is selected.
	Alone : [Nobody, Person(U64)]

	## The first rows, just enough for the opening height, so they show at once. The
	## list then asks for those around them.
	first_window : Window
	first_window = { start: 0, count: 24 }

	nothing : Shown
	nothing = { is_ready: Bool.False, question: Book.everyone, version: 0, rows: 0, people: 0, total: 0, start: 0, lines: [], card: Nobody, picks: 0, suggested: [] }

	## A desk that opens the book with its first job.
	opening : chosen -> Desk(db, chosen, rows)
	opening = |nobody| {
		asked = { question: Book.everyone, window: Desk.first_window, typing: "", picks: 0 }
		Desk.{
			place: Closed,
			job: NoJob,
			jobs: 0,
			wanted: asked,
			answered: asked,
			shown: Desk.nothing,
			chosen: nobody,
			gestures: [],
			writes: [],
			next: 0,
			is_numbered: Bool.False,
			presses: 0,
			importing: Bool.False,
			is_stale: Bool.True,
			is_untouched: Bool.True,
			trouble: Fine,
			exports: [],
			exporting: NoExport,
		}.go()
	}

	job : Desk(db, chosen, rows) -> Job(db, chosen, rows)
	job = |desk| desk.job

	## Who is selected, also the people whom a search hides.
	chosen : Desk(db, chosen, rows) -> chosen
	chosen = |desk| desk.chosen

	## What the last answer said, with the edits that wait laid over it. A person
	## who waits to be deleted keeps the row, because places mean rows.
	shown : Desk(db, chosen, rows) -> Shown
	shown = |desk| {
		leaves = desk.gestures.any(is_leave)
		if desk.writes.is_empty() and !leaves {
			desk.shown
		} else {
			{
				..desk.shown,
				lines: desk.shown.lines.map(|line| desk.writes.fold(line, over_line)),
				card: match desk.shown.card {
					_ if leaves => Nobody
					One(row) => desk.latest(row).map_ok(|now| One(now)) ?? Nobody
					other => other
				},
			}
		}
	}

	## The cards that an answer opens. The job read them before it wrote, so the
	## edits that waited until this answer are laid over them too.
	opened : Desk(db, chosen, rows), Answer(db, chosen, rows) -> List(Book.Row)
	opened = |desk, { made, .. }| made.opened.keep_oks(|row| desk.latest(row))

	## The page as the person sees it, to keep when the rows could not be read. If
	## the card is of an earlier selection there is none, and no Delete, until the
	## rows are read.
	as_seen : Desk(db, chosen, rows) -> Shown
	as_seen = |desk| {
		seen = desk.shown()
		{ ..seen, card: if (desk.wanted.picks == seen.picks and desk.gestures.is_empty()) seen.card else Nobody }
	}

	## A row of the book as the edits that wait make it.
	latest : Desk(db, chosen, rows), Book.Row -> Try(Book.Row, [Gone])
	latest = |desk, row| desk.writes.fold(
		Ok(row),
		|now, write| match write {
			Put(edit) if edit.id == row.id => Ok(edit)
			Drop(id) if id == row.id => Err(Gone)
			DropLeft({ seen, .. }) if seen.contains(row.id) => Err(Gone)
			_ => now
		},
	)

	wanted : Desk(db, chosen, rows) -> Asked
	wanted = |desk| desk.wanted

	trouble : Desk(db, chosen, rows) -> Trouble
	trouble = |desk| desk.trouble

	## The edits that are not in the book yet.
	waiting : Desk(db, chosen, rows) -> U64
	waiting = |desk| desk.writes.len()

	edits : Desk(db, chosen, rows) -> List(Write(rows))
	edits = |desk| desk.writes

	## The gestures that no job has answered yet.
	gestures : Desk(db, chosen, rows) -> List(Gesture(rows))
	gestures = |desk| desk.gestures

	is_importing : Desk(db, chosen, rows) -> Bool
	is_importing = |desk| desk.importing

	## A new search starts at its first rows. The list goes there when they arrive.
	search : Desk(db, chosen, rows), Str -> Desk(db, chosen, rows)
	search = |desk, text| {
		asked = desk.wanted
		question = asked.question
		{ ..desk, wanted: { ..asked, question: { ..question, search: text }, window: Desk.first_window } }.go()
	}

	sort : Desk(db, chosen, rows), Book.Order, Bool -> Desk(db, chosen, rows)
	sort = |desk, order, grouped| {
		asked = desk.wanted
		question = asked.question
		{ ..desk, wanted: { ..asked, question: { ..question, order, grouped } } }.go()
	}

	scroll : Desk(db, chosen, rows), Window -> Desk(db, chosen, rows)
	scroll = |desk, window| {
		asked = desk.wanted
		{ ..desk, wanted: { ..asked, window } }.go()
	}

	type_tag : Desk(db, chosen, rows), Str -> Desk(db, chosen, rows)
	type_tag = |desk, typing| {
		asked = desk.wanted
		{ ..desk, wanted: { ..asked, typing } }.go()
	}

	## Take a new selection. The next job reads the card of whoever is selected then,
	## and those of the people to open.
	choose : Desk(db, chosen, rows), chosen, List(U64) -> Desk(db, chosen, rows)
	choose = |desk, now, opens| { ..desk.picked(now), gestures: desk.gestures.concat(opens.map(|id| Open(id))) }.go()

	## Whether a person on the page waits to be deleted.
	is_going : Desk(db, chosen, rows), U64 -> Bool
	is_going = |desk, person| desk.shown().lines.any(
		|line| match line {
			Person({ id, going, .. }) => going and id == person
			Letter(_) => Bool.False
		},
	)

	picked : Desk(db, chosen, rows), chosen -> Desk(db, chosen, rows)
	picked = |desk, now| {
		asked = desk.wanted
		{ ..desk, is_untouched: Bool.False, chosen: now, wanted: { ..asked, picks: asked.picks + 1 } }
	}

	## Open the card of a person. The job reads it, because a row has only part of it.
	open : Desk(db, chosen, rows), U64 -> Desk(db, chosen, rows)
	open = |desk, id| { ..desk, is_untouched: Bool.False, gestures: desk.gestures.append(Open(id)) }.go()

	## Whether the ids of the book are known, which the first answer says.
	is_numbered : Desk(db, chosen, rows) -> Bool
	is_numbered = |desk| desk.is_numbered

	## Keep a person, and select them. The id of a new one is made here, before
	## the job runs, so an edit that is sent twice makes one person. Until the
	## first answer the ids count from 0, and `answer` moves them to its own.
	put : Desk(db, chosen, rows), [New, Known(U64)], (U64 -> Book.Row), (chosen, Alone -> chosen) -> Desk(db, chosen, rows)
	put = |desk, key, row, alone| {
		(id, next) = match key {
			New => (desk.next, desk.next + 1)
			Known(known) => (known, desk.next)
		}
		{ ..desk.picked(alone(desk.chosen, Person(id))), next, writes: desk.writes.append(Put(row(id))) }.go()
	}

	## Delete one person, who is not selected any more. `without` takes them out.
	drop : Desk(db, chosen, rows), U64, (chosen, List(U64) -> chosen) -> Desk(db, chosen, rows)
	drop = |desk, id, without| { ..desk.picked(without(desk.chosen, [id])), writes: desk.writes.append(Drop(id)) }.go()

	## Delete the selected people whom the page's search shows. The job finds them,
	## because the page does not have all rows. Those whom it knows are not selected
	## any more, so that a later click on one of them stands. `holds` says whether a
	## person is one of `these`.
	drop_chosen : Desk(db, chosen, rows), { these : rows, holds : U64 -> Bool, cards : List(U64) }, (chosen, List(U64) -> chosen) -> Desk(db, chosen, rows)
	drop_chosen = |desk, { these, holds, cards }, without| {
		press = desk.presses + 1
		lines = desk.shown.lines.keep_oks(
			|line| match line {
				Person({ id, .. }) => Ok(id)
				Letter(_) => Err(Heading)
			},
		)
		text = desk.shown.question.search
		# The job can't find people by an edit that is not in the book yet.
		edited = desk.writes.keep_oks(
			|write| match write {
				Put({ id, contact }) if Book.finds(text, contact) => Ok(id)
				_ => Err(NotFound)
			},
		)
		# The card can be of somebody whom the page has no row for.
		people = match desk.shown.card {
			One({ id, .. }) => lines.append(id)
			_ => lines
		}
		seen = people.concat(edited).keep_if(holds)
		leave = { press, whom: ShownBy(text, these), seen, cards }
		{ ..desk.picked(without(desk.chosen, seen)), presses: press, gestures: desk.gestures.append(Leave(leave)), writes: desk.writes.append(DropLeft(leave)) }.go()
	}

	## An import writes on a connection of its own, and SQLite has one writer. So
	## edits wait until it ends. It gets ids that no new contact has: a file has
	## fewer cards than bytes. The desk must be numbered.
	import_from : Desk(db, chosen, rows), U64 -> (Desk(db, chosen, rows), U64)
	import_from = |desk, bytes| ({ ..desk, importing: Bool.True, next: desk.next + bytes }, desk.next)

	## Import the same file with the same ids once more, when nobody knows whether
	## the first job wrote it.
	import_again : Desk(db, chosen, rows) -> Desk(db, chosen, rows)
	import_again = |desk| { ..desk, importing: Bool.True }

	import_over : Desk(db, chosen, rows) -> Desk(db, chosen, rows)
	import_over = |desk| { ..desk, importing: Bool.False, is_stale: Bool.True }.go()

	## Ask again after a failure.
	again : Desk(db, chosen, rows) -> Desk(db, chosen, rows)
	again = |desk| { ..desk, is_stale: Bool.True }.go()

	## Begin with another book, and leave the damaged one where it is. The edits
	## that wait go into the new one, and nobody else is there to be selected.
	start_over : Desk(db, chosen, rows), (chosen, Alone -> chosen) -> Desk(db, chosen, rows)
	start_over = |desk, alone| {
		who = desk.last_put()
		{ ..desk.picked(alone(desk.chosen, who)), place: Closed, trouble: Fine, is_stale: Bool.True, is_untouched: who == Nobody, shown: desk.no_rows() }.go()
	}

	## The person of the last edit, if that kept one.
	last_put : Desk(db, chosen, rows) -> Alone
	last_put = |desk| match desk.writes.last() {
		Ok(Put({ id, .. })) => Person(id)
		_ => Nobody
	}

	## No rows, and a version that no later rows have. A gesture can still mean rows
	## of the versions before.
	no_rows : Desk(db, chosen, rows) -> Shown
	no_rows = |desk| { ..Desk.nothing, version: desk.shown.version }

	## Take an answer, and send what came up meanwhile. A failure waits for the
	## person: the same request would only fail again. `settle` gives the selection
	## that is here what the job made of it, takes out those who are left, and then
	## selects one person alone.
	answer : Desk(db, chosen, rows), Answer(db, chosen, rows), (chosen, { answer : chosen, left : List(rows), alone : [Same, Alone(U64)] } -> chosen) -> Desk(db, chosen, rows)
	answer = |desk, { db, free, chosen: decided, made, ran, kept, shown: read }, settle| match desk.job {
		NoJob => desk
		Job({ request, .. }) => {
			numbered = {
				..desk,
				place: Here(db),
				job: NoJob,
				gestures: desk.gestures.drop_first(made.count),
				writes: if (kept.is_ok()) desk.writes.drop_first(request.writes.len()) else desk.writes,
			}.number(free)
			alone = match (numbered.last_put(), read) {
				# The first answer gave this person another id.
				(Person(id), _) if !desk.is_numbered => Alone(id)
				# The job selected the first person too.
				(_, Ok(now)) if request.selects_first and desk.is_untouched => first_of(now.lines)
				_ => Same
			}
			back = { ..numbered, chosen: settle(desk.chosen, { answer: decided, left: made.left.map(|{ more, .. }| more), alone }), writes: numbered.writes.map(|write| known_by(write, made.left)) }
			match (ran, kept, read) {
				(Err(Damaged), _, _) | (_, Err(Damaged), _) | (_, _, Err(Damaged)) => back.lost(Damaged)
				(_, _, Ok(now)) => {
					settled = {
						..back,
						# Until this answer a new person had the id of somebody else.
						shown: if (desk.is_numbered or request.selects_first) now else { ..now, card: Nobody },
						answered: request.asked,
						trouble: match kept {
							Err(Why(why)) => NotKept(why)
							_ => Fine
						},
					}
					if (settled.is_due(kept.is_ok())) settled.go() else settled.export_next()
				}
				(_, _, Err(Why(why))) => { ..back, shown: desk.as_seen(), is_stale: Bool.True, trouble: NotRead(why) }
			}
		}
	}

	## Take the first id for a new person. What waits until then can only be about
	## people that the person made meanwhile, because no others were shown.
	number : Desk(db, chosen, rows), U64 -> Desk(db, chosen, rows)
	number = |desk, free| if desk.is_numbered {
		desk
	} else {
		{
			..desk,
			is_numbered: Bool.True,
			next: desk.next + free,
			writes: desk.writes.map(
				|write| match write {
					Put({ id, contact }) => Put({ id: id + free, contact })
					Drop(id) => Drop(id + free)
					DropLeft(left) => DropLeft(left)
				},
			),
			gestures: desk.gestures.map(
				|made| match made {
					Open(id) => Open(id + free)
					Leave(_) => made
				},
			),
		}
	}

	## The job ended without giving the database back, so the next one opens it
	## again. The edits are here, and the selection. The job can have deleted people,
	## so the page shows no rows until they are read again. Whom a press of Delete
	## means was written down on that connection, so the job finds them once more.
	lost : Desk(db, chosen, rows), Problem -> Desk(db, chosen, rows)
	lost = |desk, why| {
		opens = desk.gestures.keep_if(
			|made| match made {
				Open(_) => Bool.True
				Leave(_) => Bool.False
			},
		)
		{
			..desk,
			place: Closed,
			job: NoJob,
			gestures: desk.writes.fold(
				opens,
				|made, write| match write {
					DropLeft(leave) => made.append(Leave(leave))
					_ => made
				},
			),
			shown: desk.no_rows(),
			is_untouched: desk.is_untouched and !desk.shown.is_ready,
			is_stale: Bool.True,
			trouble: match why {
				Damaged => Damaged
				Why(text) => NotRead(text)
			},
		}
	}

	## Whether a job has something to do. Edits that failed do not count.
	is_due : Desk(db, chosen, rows), Bool -> Bool
	is_due = |desk, writes_count| desk.is_stale
		or desk.wanted != desk.answered
		or (desk.is_numbered and !desk.gestures.is_empty())
		or (writes_count and !desk.batch().is_empty())

	## The edits that the next job can write. A delete of the selected people
	## goes by itself, because the job writes down whom it means before the edits.
	batch : Desk(db, chosen, rows) -> List(Write(rows))
	batch = |desk| if desk.importing or !desk.is_numbered {
		[]
	} else {
		match desk.writes {
			[DropLeft(left), ..] => [DropLeft(left)]
			_ => desk.writes.take_first(desk.writes.find_first_index(is_drop_left) ?? desk.writes.len())
		}
	}

	## An export reads the file on a connection of its own, so it waits until
	## every edit made before it is there.
	export : Desk(db, chosen, rows), Export -> Desk(db, chosen, rows)
	export = |desk, kind| { ..desk, exports: desk.exports.append(kind) }.export_next()

	export_over : Desk(db, chosen, rows) -> Desk(db, chosen, rows)
	export_over = |desk| { ..desk, exporting: NoExport }.export_next()

	exporting : Desk(db, chosen, rows) -> [NoExport, Export({ number : U64, kind : Export })]
	exporting = |desk| desk.exporting

	export_next : Desk(db, chosen, rows) -> Desk(db, chosen, rows)
	export_next = |desk| match desk.exports {
		[kind, .. as rest] if desk.exporting == NoExport and desk.writes.is_empty() and desk.shown.is_ready => { ..desk, exports: rest, jobs: desk.jobs + 1, exporting: Export({ number: desk.jobs + 1, kind }) }
		_ => desk
	}

	## Send everything that waits, unless a job has the database.
	go : Desk(db, chosen, rows) -> Desk(db, chosen, rows)
	go = |desk| {
		book = match desk.place {
			Away => return desk
			Closed if desk.trouble == Damaged => return desk
			Closed => Closed
			Here(db) => Open(db)
		}
		if !desk.is_due(Bool.True) {
			return desk
		}
		request = {
			book,
			asked: desk.wanted,
			shown: { ..desk.shown, lines: [], suggested: [] },
			renew: desk.is_stale,
			selects_first: desk.is_untouched and !desk.shown.is_ready,
			chosen: desk.chosen,
			gestures: if (desk.is_numbered) desk.gestures else [],
			writes: desk.batch(),
		}
		{ ..desk, is_stale: Bool.False, place: Away, jobs: desk.jobs + 1, job: Job({ number: desk.jobs + 1, request }) }
	}
}

first_of : List(Book.Line) -> [Same, Alone(U64)]
first_of = |lines| lines.fold_until(
	Same,
	|none, line| match line {
		Person({ id, .. }) => Break(Alone(id))
		Letter(_) => Continue(none)
	},
)

known_by : Desk.Write(rows), List({ press : U64, found : rows, more : rows }) -> Desk.Write(rows)
known_by = |write, left| match write {
	DropLeft(leave) => match left.find_first(|{ press, .. }| press == leave.press) {
		Ok({ found, .. }) => DropLeft({ ..leave, whom: Found(found) })
		Err(NotFound) => write
	}
	_ => write
}

is_drop_left : Desk.Write(rows) -> Bool
is_drop_left = |write| match write {
	DropLeft(_) => Bool.True
	_ => Bool.False
}

is_leave : Desk.Gesture(rows) -> Bool
is_leave = |made| match made {
	Leave(_) => Bool.True
	_ => Bool.False
}

## A row of the directory after one more edit.
over_line : Book.Line, Desk.Write(rows) -> Book.Line
over_line = |line, write| match (line, write) {
	(Person(person), Put({ id, contact })) if id == person.id => Person({ ..person, name: contact.name, company: contact.company, city: contact.city, email: contact.email, going: Bool.False })
	(Person(person), Drop(id)) if id == person.id => Person({ ..person, going: Bool.True })
	(Person(person), DropLeft({ seen, .. })) if seen.contains(person.id) => Person({ ..person, going: Bool.True })
	_ => line
}
