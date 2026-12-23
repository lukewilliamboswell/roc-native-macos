## Say what the page asks of the book, and when. One job has the open database
## at a time, so everything that a person does meanwhile waits here, in order,
## and the answer of that job starts the next one. Read Book for the statements
## and src/Shelf.roc for the job.
import Book

## `db` is the open database. This module never looks into it, so its tests
## use a number.
Desk(db) := {
	place : [Closed, Here(db), Away],
	job : Job(db),
	jobs : U64,
	wanted : Asked,
	answered : Asked,
	shown : Shown,
	gestures : List(Gesture),
	writes : List(Write),
	next : U64,
	is_numbered : Bool,
	presses : U64,
	importing : Bool,
	is_stale : Bool,

	## Whether nobody made a gesture since the app opened this book. Until its rows
	## are read the first person is to be selected, and a gesture ends that for good.
	is_untouched : Bool,
	trouble : Trouble,

	## Whether nobody knows if the people of a lost `DropLeft` were deleted.
	is_unsure : Bool,
	exports : List(Export),
	exporting : [NoExport, Export({ number : U64, kind : Export })],
}.{

	## A file of the whole book, for a person to save.
	Export : [VCardFile, CsvFile]

	## The number makes two requests for the same thing two jobs.
	Job(open) : [NoJob, Job({ number : U64, request : Request(open) })]

	Window : { start : U64, count : U64 }

	## What decides which rows and which suggestions an answer brings.
	Asked : { question : Book.Question, window : Window, typing : Str }

	## A request holds all the gestures that wait, and the edits that `batch`
	## gives. `renew` asks for `shown` again although the question
	## is the same. `selects_first` asks to select the first person.
	Request(open) : { book : [Closed, Open(open)], asked : Asked, shown : Shown, renew : Bool, selects_first : Bool, gestures : List(Gesture), writes : List(Write) }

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

		## Every selected person, and those that the question shows.
		chosen : U64,
		card : [Nobody, One(Book.Row), Several(U64)],
		suggested : List(Str),
	}

	## A selection, in the order in which the person made it. Places mean people
	## only in one version of `shown`. The job says how many it made, and those are
	## never sent again. One that failed half-way can be made again from its start.
	##
	## `Leave` is a press of Delete. The job writes down who was selected in that
	## version, because the page does not hold them all. `cards` are open.
	Gesture : [
		One({ id : U64, change : [Replaced, Added, Removed] }),
		Places({ version : U64, change : [Replaced(List(Window)), Changed({ added : List(Window), removed : List(Window) })] }),
		NoOne,
		Open(U64),
		Leave({ version : U64, press : U64, cards : List(U64) }),
	]

	## An edit. A job can end after it wrote and before it answered, so its edits
	## are sent again, and leave what they left the first time. `DropLeft` deletes
	## the people of a `Leave`. `seen` are those of them that the page showed.
	Write : [Put(Book.Row), Drop(U64), DropLeft({ press : U64, seen : List(U64) })]

	Trouble : [Fine, NotKept(Str), NotRead(Str), Damaged]

	Problem : [Damaged, Why(Str)]

	## What the gestures of a request came to: how many were made, the cards to
	## show, the open cards whose person is deleted, and whether one meant a
	## version that is gone, so that nothing was done for it.
	Made : { count : U64, opened : List(Book.Row), closed : List(U64), missed : Bool }

	## `ran` says whether all the gestures of the request were made, `kept` whether
	## its edits are in the book and `shown` whether the rows were read. Each can
	## fail without the others. New people get ids from `free` on.
	Answer(open) : { db : open, free : U64, made : Made, ran : Try({}, Problem), kept : Try({}, Problem), shown : Try(Shown, Problem) }

	## The first rows, just enough for the opening height, so they show at once. The
	## list then asks for those around them.
	first_window : Window
	first_window = { start: 0, count: 24 }

	nothing : Shown
	nothing = { is_ready: Bool.False, question: Book.everyone, version: 0, rows: 0, people: 0, total: 0, start: 0, lines: [], chosen: 0, card: Nobody, suggested: [] }

	## A desk that opens the book with its first job.
	opening : () -> Desk(db)
	opening = || {
		asked = { question: Book.everyone, window: Desk.first_window, typing: "" }
		Desk.{
			place: Closed,
			job: NoJob,
			jobs: 0,
			wanted: asked,
			answered: asked,
			shown: Desk.nothing,
			gestures: [],
			writes: [],
			next: 0,
			is_numbered: Bool.False,
			presses: 0,
			importing: Bool.False,
			is_stale: Bool.True,
			is_untouched: Bool.True,
			trouble: Fine,
			is_unsure: Bool.False,
			exports: [],
			exporting: NoExport,
		}.go()
	}

	job : Desk(db) -> Job(db)
	job = |desk| desk.job

	## What the last answer said, with the edits that wait laid over it. A person
	## who waits to be deleted keeps the row, because places mean rows.
	shown : Desk(db) -> Shown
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
	opened : Desk(db), Answer(db) -> List(Book.Row)
	opened = |desk, { made, .. }| made.opened.keep_oks(|row| desk.latest(row))

	## The page as the person sees it, to keep when the job made the gestures and
	## could not read the rows. The marks are right. The card is of the selection
	## before, so there is none, and no Delete, until the rows are read.
	as_seen : Desk(db) -> Shown
	as_seen = |desk| {
		marks = desk.marked()
		seen = desk.shown()
		{
			..seen,
			card: if (desk.gestures.is_empty()) seen.card else Nobody,
			lines: seen.lines.map(
				|line| match line {
					Person(person) => Person({ ..person, chosen: marks.contains(person.id) })
					Letter(_) => line
				},
			),
		}
	}

	## A row of the book as the edits that wait make it.
	latest : Desk(db), Book.Row -> Try(Book.Row, [Gone])
	latest = |desk, row| desk.writes.fold(
		Ok(row),
		|now, write| match write {
			Put(edit) if edit.id == row.id => Ok(edit)
			Drop(id) if id == row.id => Err(Gone)
			DropLeft({ seen, .. }) if seen.contains(row.id) => Err(Gone)
			_ => now
		},
	)

	wanted : Desk(db) -> Asked
	wanted = |desk| desk.wanted

	trouble : Desk(db) -> Trouble
	trouble = |desk| desk.trouble

	## Whether a deletion was lost with its job, and the person has not asked for
	## the rows since. Only the person ends this, so it is not missed.
	is_unsure : Desk(db) -> Bool
	is_unsure = |desk| desk.is_unsure

	## The edits that are not in the book yet.
	waiting : Desk(db) -> U64
	waiting = |desk| desk.writes.len()

	edits : Desk(db) -> List(Write)
	edits = |desk| desk.writes

	## The gestures that no job has answered yet.
	gestures : Desk(db) -> List(Gesture)
	gestures = |desk| desk.gestures

	is_importing : Desk(db) -> Bool
	is_importing = |desk| desk.importing

	## A new search starts at its first rows. The list goes there when they arrive.
	search : Desk(db), Str -> Desk(db)
	search = |desk, text| {
		asked = desk.wanted
		question = asked.question
		{ ..desk, wanted: { ..asked, question: { ..question, search: text }, window: Desk.first_window } }.go()
	}

	sort : Desk(db), Book.Order, Bool -> Desk(db)
	sort = |desk, order, grouped| {
		asked = desk.wanted
		question = asked.question
		{ ..desk, wanted: { ..asked, question: { ..question, order, grouped } } }.go()
	}

	scroll : Desk(db), Window -> Desk(db)
	scroll = |desk, window| {
		asked = desk.wanted
		{ ..desk, wanted: { ..asked, window } }.go()
	}

	type_tag : Desk(db), Str -> Desk(db)
	type_tag = |desk, typing| {
		asked = desk.wanted
		{ ..desk, wanted: { ..asked, typing } }.go()
	}

	gesture : Desk(db), Gesture -> Desk(db)
	gesture = |desk, made| { ..desk, is_untouched: Bool.False, gestures: desk.gestures.append(made) }.go()

	## Whether the ids of the book are known, which the first answer says.
	is_numbered : Desk(db) -> Bool
	is_numbered = |desk| desk.is_numbered

	## Keep a person, and select them. The id of a new one is made here, before
	## the job runs, so an edit that is sent twice makes one person. Until the
	## first answer the ids count from 0, and `answer` moves them to its own.
	put : Desk(db), [New, Known(U64)], (U64 -> Book.Row) -> Desk(db)
	put = |desk, key, row| {
		(id, next) = match key {
			New => (desk.next, desk.next + 1)
			Known(known) => (known, desk.next)
		}
		{ ..desk, next, is_untouched: Bool.False, writes: desk.writes.append(Put(row(id))), gestures: desk.gestures.append(One({ id, change: Replaced })) }.go()
	}

	drop : Desk(db), U64 -> Desk(db)
	drop = |desk, id| { ..desk, writes: desk.writes.append(Drop(id)) }.go()

	## Delete the people who are selected in the rows that the page shows now. The
	## job writes them down before any later gesture.
	drop_chosen : Desk(db), List(U64) -> Desk(db)
	drop_chosen = |desk, cards| {
		press = desk.presses + 1
		seen = match desk.shown.card {
			# The card can be of somebody whom the page has no row for.
			One({ id, .. }) if desk.gestures.is_empty() => desk.marked().append(id)
			_ => desk.marked()
		}
		{
			..desk,
			presses: press,
			is_untouched: Bool.False,
			gestures: desk.gestures.append(Leave({ version: desk.shown.version, press, cards })),
			writes: desk.writes.append(DropLeft({ press, seen })),
		}.go()
	}

	## An import writes on a connection of its own, and SQLite has one writer. So
	## edits wait until it ends. It gets ids that no new contact has: a file has
	## fewer cards than bytes. The desk must be numbered.
	import_from : Desk(db), U64 -> (Desk(db), U64)
	import_from = |desk, bytes| ({ ..desk, importing: Bool.True, next: desk.next + bytes }, desk.next)

	## Import the same file with the same ids once more, when nobody knows whether
	## the first job wrote it.
	import_again : Desk(db) -> Desk(db)
	import_again = |desk| { ..desk, importing: Bool.True }

	import_over : Desk(db) -> Desk(db)
	import_over = |desk| { ..desk, importing: Bool.False, is_stale: Bool.True }.go()

	## Ask again after a failure.
	again : Desk(db) -> Desk(db)
	again = |desk| { ..desk, is_stale: Bool.True, is_unsure: Bool.False }.go()

	## Begin with another book, and leave the damaged one where it is. The edits
	## that wait go into the new one.
	start_over : Desk(db) -> Desk(db)
	start_over = |desk| { ..desk, place: Closed, trouble: Fine, is_unsure: Bool.False, is_stale: Bool.True, is_untouched: desk.gestures.is_empty(), shown: Desk.nothing }.go()

	## Take an answer, and send what came up meanwhile. A failure waits for the
	## person: the same request would only fail again. When its gestures were about
	## rows before those on the page, the page can't tell who is selected now, so it
	## shows no rows until they are read.
	answer : Desk(db), Answer(db) -> Desk(db)
	answer = |desk, { db, free, made, ran, kept, shown: read }| match desk.job {
		NoJob => desk
		Job({ request, .. }) => {
			back = {
				..desk,
				place: Here(db),
				job: NoJob,
				gestures: desk.gestures.drop_first(made.count),
				writes: if (kept.is_ok()) desk.writes.drop_first(request.writes.len()) else desk.writes,
			}.number(free)
			match (ran, kept, read) {
				(Err(Damaged), _, _) | (_, Err(Damaged), _) | (_, _, Err(Damaged)) => back.lost(Damaged)
				(_, _, Ok(now)) => {
					settled = {
						..back,
						shown: now,
						answered: request.asked,
						trouble: match kept {
							Err(Why(why)) => NotKept(why)
							_ => Fine
						},
					}
					if (settled.is_due(kept.is_ok())) settled.go() else settled.export_next()
				}
				(_, _, Err(Why(why))) => {
					version = desk.shown.version
					is_unclear = desk.gestures.take_first(made.count).any(|each| is_of_other(each, version))
					{ ..back, shown: if (is_unclear) { ..Desk.nothing, version } else desk.as_seen(), is_stale: Bool.True, trouble: NotRead(why) }
				}
			}
		}
	}

	## Take the first id for a new person. What waits until then can only be about
	## people that the person made meanwhile, because no others were shown.
	number : Desk(db), U64 -> Desk(db)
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
					One({ id, change }) => One({ id: id + free, change })
					Open(id) => Open(id + free)
					_ => made
				},
			),
		}
	}

	## The job ended without giving the database back, so the next one opens it
	## again. The edits are here, but the selection was on that connection, and
	## the job can have deleted people. So the page shows no rows until they are
	## read again, a delete of the selected people is not sent again, and the
	## person is told.
	lost : Desk(db), Problem -> Desk(db)
	lost = |desk, why| {
		writes = desk.writes.drop_if(is_drop_left)
		{
			..desk,
			place: Closed,
			job: NoJob,
			writes,
			gestures: desk.gestures.keep_if(
				|made| match made {
					Open(_) => Bool.True
					_ => Bool.False
				},
			),
			shown: Desk.nothing,
			is_untouched: desk.is_untouched and !desk.shown.is_ready,
			is_stale: Bool.True,
			is_unsure: desk.is_unsure or writes.len() < desk.writes.len(),
			trouble: match why {
				Damaged => Damaged
				Why(text) => NotRead(text)
			},
		}
	}

	## Whether a job has something to do. Edits that failed do not count.
	is_due : Desk(db), Bool -> Bool
	is_due = |desk, writes_count| desk.is_stale
		or desk.wanted != desk.answered
		or (desk.is_numbered and !desk.gestures.is_empty())
		or (writes_count and !desk.batch().is_empty())

	## The edits that the next job can write. A delete of the selected people
	## goes by itself: after a lost job it is not sent again, so no edit that was
	## made before it may be either.
	batch : Desk(db) -> List(Write)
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
	export : Desk(db), Export -> Desk(db)
	export = |desk, kind| { ..desk, exports: desk.exports.append(kind) }.export_next()

	export_over : Desk(db) -> Desk(db)
	export_over = |desk| { ..desk, exporting: NoExport }.export_next()

	exporting : Desk(db) -> [NoExport, Export({ number : U64, kind : Export })]
	exporting = |desk| desk.exporting

	export_next : Desk(db) -> Desk(db)
	export_next = |desk| match desk.exports {
		[kind, .. as rest] if desk.exporting == NoExport and desk.writes.is_empty() and desk.shown.is_ready => { ..desk, exports: rest, jobs: desk.jobs + 1, exporting: Export({ number: desk.jobs + 1, kind }) }
		_ => desk
	}

	## Send everything that waits, unless a job has the database.
	go : Desk(db) -> Desk(db)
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
			gestures: if (desk.is_numbered) desk.gestures else [],
			writes: desk.batch(),
		}
		{ ..desk, is_stale: Bool.False, place: Away, jobs: desk.jobs + 1, job: Job({ number: desk.jobs + 1, request }) }
	}

	## The people on this page who are selected, with the gestures that no job has
	## answered yet. So a click shows at once.
	marked : Desk(db) -> List(U64)
	marked = |desk| {
		{ lines, start, version, .. } = desk.shown
		rows = lines.map_with_index(
			|line, index| match line {
				Person({ id, chosen, .. }) => { id: Ok(id), place: start + index, on: chosen }
				Letter(_) => { id: Err(Heading), place: start + index, on: Bool.False }
			},
		)
		desk.gestures
			.fold(
				rows,
				|before, made| match made {
					One({ id, change }) => before.map(
						|row| if row.id == Ok(id) {
							{ ..row, on: change != Removed }
						} else if change == Replaced {
							{ ..row, on: Bool.False }
						} else {
							row
						},
					)
					Places({ change: Replaced(places), version: of }) => before.map(|row| { ..row, on: of == version and within(places, row.place) })
					Places({ change: Changed({ added, removed }), version: of }) if of == version => before.map(|row| { ..row, on: within(added, row.place) or (row.on and !within(removed, row.place)) })
					NoOne | Leave(_) => before.map(|row| { ..row, on: Bool.False })
					_ => before
				},
			)
			.fold(
				[],
				|ids, { id, on, .. }| match id {
					Ok(person) if on => ids.append(person)
					_ => ids
				},
			)
	}
}

within : List(Desk.Window), U64 -> Bool
within = |windows, place| windows.any(|{ start, count }| place >= start and place < start + count)

is_drop_left : Desk.Write -> Bool
is_drop_left = |write| match write {
	DropLeft(_) => Bool.True
	_ => Bool.False
}

## Whether a gesture means places in rows that are not those of `shown`.
is_of_other : Desk.Gesture, U64 -> Bool
is_of_other = |made, shown| match made {
	Places({ version, .. }) | Leave({ version, .. }) => version != shown
	_ => Bool.False
}

is_leave : Desk.Gesture -> Bool
is_leave = |made| match made {
	Leave(_) => Bool.True
	_ => Bool.False
}

## A row of the directory after one more edit.
over_line : Book.Line, Desk.Write -> Book.Line
over_line = |line, write| match (line, write) {
	(Person(person), Put({ id, contact })) if id == person.id => Person({ ..person, name: contact.name, company: contact.company, city: contact.city, email: contact.email, going: Bool.False })
	(Person(person), Drop(id)) if id == person.id => Person({ ..person, going: Bool.True })
	(Person(person), DropLeft({ seen, .. })) if seen.contains(person.id) => Person({ ..person, going: Bool.True })
	_ => line
}
