## Say what the page asks of the book, and when. One job has the open database
## at a time, so everything that a person does meanwhile waits here, in order,
## and the answer of that job starts the next one. Read Book for the statements
## and src/Shelf.roc for the job.
import Book
import Contact

## `db` is the open database and `chosen` a set of people, such as the selection of
## the list. The app has a `RowSet` for it. This module only asks whether somebody
## is in it, so its tests use a number and lists of ids. `photo` is a file in the app.
Desk(db, chosen, photo) := {
	place : [Closed, Here(db), Away],
	job : Job(db, chosen, photo),
	jobs : U64,
	wanted : Asked,
	answered : Asked,
	shown : Shown(photo),
	chosen : chosen,
	gestures : List(Gesture(chosen)),
	writes : List(Write(chosen, photo)),
	questions : List(Deletion(chosen)),
	next : U64,
	is_numbered : Bool,
	importing : Bool,
	is_stale : Bool,

	## Whether nobody made a gesture since the app opened this book. Until its rows
	## are read the first person is to be selected, and a gesture ends that for good.
	is_untouched : Bool,
	trouble : Trouble,
	exports : List(Export(chosen)),

	## The number of the job that makes the first of `exports`.
	exporting : [NoExport, Export(U64)],

	## The photo that the last edit took the place of, in case macOS can't show the new one.
	replaced : [NoCard, Card({ id : U64, photo : Photo(photo) })],
}.{

	## A file of the whole book, of those of some people whom a question shows, or
	## of everybody whom it shows, in its order. It goes to a save panel, or to the drop with
	## this number. `Pages` is a document, and goes to the print panel.
	Export(chosen) : { kind : [VCardFile, CsvFile, Pages], whom : [Everyone, Some({ chosen : chosen, question : Book.Question }), Found(Book.Question)], goes_to : [Panel, Drop(U64)] }

	## The people who could not be read for an export, and the photos that a vCard lacks.
	LeftOut : { contacts : U64, photos : U64 }

	Exporting(chosen) : [NoExport, Export({ number : U64, file : Export(chosen) })]

	## The number makes two requests for the same thing two jobs.
	Job(open, chosen, photo) : [NoJob, Job({ number : U64, request : Request(open, chosen, photo) })]

	Window : { start : U64, count : U64 }

	## What decides which rows, which card and which suggestions an answer brings.
	## `picks` counts the changes of the selection.
	Asked : { question : Book.Question, window : Window, typing : Str, picks : U64 }

	## A request holds the selection, all the gestures that wait, and the edits
	## that `batch` gives. `renew` asks for `shown` again although the question
	## is the same. `selects_first` asks to select the first person.
	Request(open, chosen, photo) : { book : [Closed, Open(open)], asked : Asked, shown : Shown(photo), renew : Bool, selects_first : Bool, chosen : chosen, gestures : List(Gesture(chosen)), writes : List(Write(chosen, photo)) }

	## What the last answer said. The next request sends it along without its
	## `lines`, so that a job counts again only what can have changed.
	Shown(photo) : {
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
		card : Card(photo),
		picks : U64,
		suggested : List(Str),
	}

	Photo(photo) : [NoPhoto, Photo(photo)]

	## A person with all that the card shows. The rows of the list have no photo.
	Person(photo) : { id : U64, contact : Contact, photo : Photo(photo) }

	## The person beside the list, or how many are selected.
	Card(photo) : [Nobody, One(Person(photo)), Several(U64)]

	## What a person did that asks the book, in order. The job says how many it
	## made, and those are not sent again. `Ask` is a press of Delete: the job finds
	## the people whom the page showed among `chosen`, and the page then asks about them.
	## The book doesn't have the edits that wait, so the page adds in `seen` whom it knows.
	Gesture(chosen) : [Open(U64), Ask({ question : Book.Question, chosen : chosen, seen : List(U64) })]

	## The people whom a question is about. They are written down when it opens, so an
	## import or another edit adds nobody. The name is of the only one.
	Deletion(chosen) : { people : chosen, count : U64, name : Str }

	## An edit. A job can end after it wrote and before it answered, so its edits
	## are sent again, and leave what they left the first time. `Same` leaves the photo.
	Write(chosen, photo) : [Put({ id : U64, contact : Contact, photo : [Same, NoPhoto, Photo(photo)] }), Drop(chosen)]

	Trouble : [Fine, NotKept(Str), NotRead(Str), Damaged]

	Problem : [Damaged, Why(Str)]

	## What the gestures of a request came to: how many were made, the cards to
	## show and whom each press of Delete means. `changed` says that a click on a row
	## that had not loaded came to nothing, because the rows are others now.
	Made(chosen, photo) : { count : U64, opened : List(Person(photo)), asked : List(Deletion(chosen)), changed : Bool }

	## `ran` says whether all the gestures of the request were made, `kept` whether
	## its edits are in the book and `shown` whether the rows were read. Each can
	## fail without the others. New people get ids from `free` on. `chosen` is the
	## selection of the request, with the gestures of the list decided. The desk leaves
	## the companies of the sidebar to the page, and what the person must read in `said`.
	Answer(open, chosen, photo) : { db : open, free : U64, chosen : chosen, made : Made(chosen, photo), ran : Try({}, Problem), kept : Try({}, Problem), shown : Try(Shown(photo), Problem), companies : Companies, said : List(Str) }

	Companies : [Unchanged, These(List(Book.Company))]

	## The app's own choice of who is selected.
	Alone : [Nobody, Person(U64)]

	## The first rows, just enough for the opening height, so they show at once. The
	## list then asks for those around them.
	first_window : Window
	first_window = { start: 0, count: 24 }

	nothing : {} -> Shown(photo)
	nothing = |{}| { is_ready: Bool.False, question: Book.everyone, version: 0, rows: 0, people: 0, total: 0, start: 0, lines: [], card: Nobody, picks: 0, suggested: [] }

	## A desk that opens the book with its first job.
	opening : chosen -> Desk(db, chosen, photo)
	opening = |nobody| {
		asked = { question: Book.everyone, window: Desk.first_window, typing: "", picks: 0 }
		Desk.{
			place: Closed,
			job: NoJob,
			jobs: 0,
			wanted: asked,
			answered: asked,
			shown: Desk.nothing({}),
			chosen: nobody,
			gestures: [],
			writes: [],
			questions: [],
			next: 0,
			is_numbered: Bool.False,
			importing: Bool.False,
			is_stale: Bool.True,
			is_untouched: Bool.True,
			trouble: Fine,
			exports: [],
			exporting: NoExport,
			replaced: NoCard,
		}.go()
	}

	job : Desk(db, chosen, photo) -> Job(db, chosen, photo)
	job = |desk| desk.job

	## Who is selected, also the people whom a search or a group hides.
	chosen : Desk(db, chosen, photo) -> chosen
	chosen = |desk| desk.chosen

	## What the last answer said, with the edits that wait laid over it. A person
	## who waits to be deleted keeps the row, because places mean rows.
	shown : Desk(db, chosen, photo) -> Shown(photo)
		where [chosen.contains : chosen, U64 -> Bool]
	shown = |desk| if desk.writes.is_empty() {
		desk.shown
	} else {
		{
			..desk.shown,
			lines: desk.shown.lines.map(|line| desk.writes.fold(line, over_line)),
			card: match desk.shown.card {
				One(row) => desk.latest(row).map_ok(|now| One(now)) ?? Nobody
				# The edit changed the selection, and no job has counted it again.
				Several(_) if desk.shown.picks != desk.wanted.picks => Nobody
				other => other
			},
		}
	}

	## The cards that an answer opens. The job read them before it wrote, so the
	## edits that waited until this answer are laid over them too.
	opened : Desk(db, chosen, photo), Answer(db, chosen, photo) -> List(Person(photo))
		where [chosen.contains : chosen, U64 -> Bool]
	opened = |desk, { made, .. }| made.opened.keep_oks(|row| desk.latest(row))

	## The page as the person sees it, to keep when the rows could not be read. If
	## the card is of an earlier selection there is none, and no Delete, until the
	## rows are read.
	as_seen : Desk(db, chosen, photo) -> Shown(photo)
		where [chosen.contains : chosen, U64 -> Bool]
	as_seen = |desk| {
		seen = desk.shown()
		{ ..seen, card: if (desk.wanted.picks == seen.picks) seen.card else Nobody }
	}

	## A person of the book as the edits that wait make them.
	latest : Desk(db, chosen, photo), Person(photo) -> Try(Person(photo), [Gone])
		where [chosen.contains : chosen, U64 -> Bool]
	latest = |desk, row| desk.writes.fold(
		Ok(row),
		|now, write| match write {
			Put(edit) if edit.id == row.id => Ok(after_edit(now, edit))
			Drop(people) if people.contains(row.id) => Err(Gone)
			_ => now
		},
	)

	wanted : Desk(db, chosen, photo) -> Asked
	wanted = |desk| desk.wanted

	trouble : Desk(db, chosen, photo) -> Trouble
	trouble = |desk| desk.trouble

	## The edits that are not in the book yet.
	waiting : Desk(db, chosen, photo) -> U64
	waiting = |desk| desk.writes.len()

	edits : Desk(db, chosen, photo) -> List(Write(chosen, photo))
	edits = |desk| desk.writes

	## The gestures that no job has answered yet.
	gestures : Desk(db, chosen, photo) -> List(Gesture(chosen))
	gestures = |desk| desk.gestures

	is_importing : Desk(db, chosen, photo) -> Bool
	is_importing = |desk| desk.importing

	## A new search starts at its first rows. The list goes there when they arrive.
	search : Desk(db, chosen, photo), Str -> Desk(db, chosen, photo)
	search = |desk, text| {
		asked = desk.wanted
		question = asked.question
		{ ..desk, wanted: { ..asked, question: { ..question, search: text }, window: Desk.first_window } }.go()
	}

	## Another group starts at its first rows too, and the search stays.
	show_group : Desk(db, chosen, photo), Book.Group -> Desk(db, chosen, photo)
	show_group = |desk, group| {
		asked = desk.wanted
		question = asked.question
		{ ..desk, wanted: { ..asked, question: { ..question, group }, window: Desk.first_window } }.go()
	}

	sort : Desk(db, chosen, photo), Book.Order, Bool -> Desk(db, chosen, photo)
	sort = |desk, order, grouped| {
		asked = desk.wanted
		question = asked.question
		{ ..desk, wanted: { ..asked, question: { ..question, order, grouped } } }.go()
	}

	scroll : Desk(db, chosen, photo), Window -> Desk(db, chosen, photo)
	scroll = |desk, window| {
		asked = desk.wanted
		{ ..desk, wanted: { ..asked, window } }.go()
	}

	type_tag : Desk(db, chosen, photo), Str -> Desk(db, chosen, photo)
	type_tag = |desk, typing| {
		asked = desk.wanted
		{ ..desk, wanted: { ..asked, typing } }.go()
	}

	## Take a new selection. The next job reads the card of whoever is selected then,
	## and those of the people to open.
	choose : Desk(db, chosen, photo), chosen, List(U64) -> Desk(db, chosen, photo)
	choose = |desk, now, opens| { ..desk.picked(now), gestures: desk.gestures.concat(opens.map(|id| Open(id))) }.go()

	## Whether a person on the page waits to be deleted.
	is_going : Desk(db, chosen, photo), U64 -> Bool
		where [chosen.contains : chosen, U64 -> Bool]
	is_going = |desk, person| desk.shown().lines.any(
		|line| match line {
			Person({ id, going, .. }) => going and id == person
			Letter(_) => Bool.False
		},
	)

	picked : Desk(db, chosen, photo), chosen -> Desk(db, chosen, photo)
	picked = |desk, now| {
		asked = desk.wanted
		{ ..desk, is_untouched: Bool.False, chosen: now, wanted: { ..asked, picks: asked.picks + 1 } }
	}

	## Open the card of a person. The job reads it, because a row has only part of it.
	open : Desk(db, chosen, photo), U64 -> Desk(db, chosen, photo)
	open = |desk, id| { ..desk, is_untouched: Bool.False, gestures: desk.gestures.append(Open(id)) }.go()

	## Whether the ids of the book are known, which the first answer says.
	is_numbered : Desk(db, chosen, photo) -> Bool
	is_numbered = |desk| desk.is_numbered

	## Keep a person, and select them. The id of a new one is made here, before
	## the job runs, so an edit that is sent twice makes one person. Until the
	## first answer the ids count from 0, and `answer` moves them to its own.
	put : Desk(db, chosen, photo), [New, Known(U64)], ({ contact : Contact, photo : [Same, NoPhoto, Photo(photo)] }), (chosen, Alone -> chosen) -> Desk(db, chosen, photo)
	put = |desk, key, card, alone| {
		(id, next) = match key {
			New => (desk.next, desk.next + 1)
			Known(known) => (known, desk.next)
		}
		{ ..desk.picked(alone(desk.chosen, Person(id))), next, replaced: NoCard, writes: desk.writes.append(Put({ id, contact: card.contact, photo: card.photo })) }.go()
	}

	## Remember the photo that this person had before the last `put`.
	replacing : Desk(db, chosen, photo), U64, Photo(photo) -> Desk(db, chosen, photo)
	replacing = |desk, id, before| { ..desk, replaced: Card({ id, photo: before }) }

	replaced_photo : Desk(db, chosen, photo), U64 -> Try(Photo(photo), [NoCard])
	replaced_photo = |desk, id| match desk.replaced {
		Card(before) if before.id == id => Ok(before.photo)
		_ => Err(NoCard)
	}

	## Delete these people, who are not selected any more. `without` takes them out.
	drop : Desk(db, chosen, photo), chosen, (chosen, chosen -> chosen) -> Desk(db, chosen, photo)
	drop = |desk, people, without| { ..desk.picked(without(desk.chosen, people)), writes: desk.writes.append(Drop(people)) }.go()

	## Ask before the people of `among` go whom the page's question shows. The job
	## finds them, because the page does not have all rows. A key that repeats asks once.
	ask_to_drop : Desk(db, chosen, photo), chosen -> Desk(db, chosen, photo)
		where [chosen.contains : chosen, U64 -> Bool, chosen.is_eq : chosen, chosen -> Bool]
	ask_to_drop = |desk, among| {
		question = desk.shown.question
		page = desk.shown()
		lines = page.lines.keep_oks(
			|line| match line {
				Person({ id, going, .. }) if !going => Ok(id)
				_ => Err(NotHere)
			},
		)
		edited = desk.writes.keep_oks(
			|write| match write {
				Put({ id, contact, .. }) if Book.finds(question, contact) => Ok(id)
				_ => Err(NotHere)
			},
		)
		# The card can be of somebody whom the page has no row for.
		people = match page.card {
			One({ id, .. }) => lines.append(id)
			_ => lines
		}
		# Somebody in two of these lists is still one person.
		seen = Set.from_list(people.concat(edited).keep_if(|id| among.contains(id))).to_list()
		ask = Ask({ question, chosen: among, seen })
		if (desk.gestures.contains(ask)) desk else { ..desk, is_untouched: Bool.False, gestures: desk.gestures.append(ask) }.go()
	}

	## The question to show, one at a time.
	asking : Desk(db, chosen, photo) -> [NoQuestion, Delete(Deletion(chosen))]
	asking = |desk| match desk.questions {
		[first, ..] => Delete(first)
		[] => NoQuestion
	}

	## Delete the people of the question, or leave them.
	confirm : Desk(db, chosen, photo), (chosen, chosen -> chosen) -> Desk(db, chosen, photo)
	confirm = |desk, without| match desk.questions {
		[{ people, .. }, .. as rest] => { ..desk, questions: rest }.drop(people, without)
		[] => desk
	}

	cancel : Desk(db, chosen, photo) -> Desk(db, chosen, photo)
	cancel = |desk| { ..desk, questions: desk.questions.drop_first(1) }

	## An import writes on a connection of its own, and SQLite has one writer. So
	## edits wait until it ends. It gets ids that no new contact has: a file has
	## fewer cards than bytes. The desk must be numbered.
	import_from : Desk(db, chosen, photo), U64 -> (Desk(db, chosen, photo), U64)
	import_from = |desk, bytes| ({ ..desk, importing: Bool.True, next: desk.next + bytes }, desk.next)

	## Import the same file with the same ids once more, when nobody knows whether
	## the first job wrote it.
	import_again : Desk(db, chosen, photo) -> Desk(db, chosen, photo)
	import_again = |desk| { ..desk, importing: Bool.True }

	import_over : Desk(db, chosen, photo) -> Desk(db, chosen, photo)
	import_over = |desk| { ..desk, importing: Bool.False, is_stale: Bool.True }.go()

	## Ask again after a failure.
	again : Desk(db, chosen, photo) -> Desk(db, chosen, photo)
	again = |desk| { ..desk, is_stale: Bool.True }.go()

	## Begin with another book, and leave the damaged one where it is. The edits
	## that wait go into the new one, and nobody else is there to be selected or
	## asked about.
	start_over : Desk(db, chosen, photo), (chosen, Alone -> chosen) -> Desk(db, chosen, photo)
	start_over = |desk, alone| {
		who = desk.last_put()
		{ ..desk.picked(alone(desk.chosen, who)), place: Closed, trouble: Fine, is_stale: Bool.True, is_untouched: who == Nobody, gestures: [], questions: [], shown: desk.no_rows() }.go()
	}

	## The person of the last edit, if that kept one.
	last_put : Desk(db, chosen, photo) -> Alone
	last_put = |desk| match desk.writes.last() {
		Ok(Put({ id, .. })) => Person(id)
		_ => Nobody
	}

	## No rows, and a version that no later rows have. A gesture can still mean rows
	## of the versions before.
	no_rows : Desk(db, chosen, photo) -> Shown(photo)
	no_rows = |desk| { ..Desk.nothing({}), version: desk.shown.version }

	## Take an answer, and send what came up meanwhile. A failure waits for the
	## person: the same request would only fail again. `settle` gives the selection
	## that is here what the job made of it, and then selects one person alone.
	answer : Desk(db, chosen, photo), Answer(db, chosen, photo), (chosen, { answer : chosen, alone : [Same, Alone(U64)] } -> chosen) -> Desk(db, chosen, photo)
		where [chosen.contains : chosen, U64 -> Bool]
	answer = |desk, { db, free, chosen: decided, made, ran, kept, shown: read, .. }, settle| match desk.job {
		NoJob => desk
		Job({ request, .. }) => {
			numbered = {
				..desk,
				place: Here(db),
				job: NoJob,
				gestures: desk.gestures.drop_first(made.count),
				questions: desk.questions.concat(made.asked.keep_if(|{ count, .. }| count > 0).map(|asked| { ..asked, name: desk.name_now(asked) })),
				writes: if (kept.is_ok()) desk.writes.drop_first(request.writes.len()) else desk.writes,
			}.number(free)
			alone = match (numbered.last_put(), read) {
				# The first answer gave this person another id.
				(Person(id), _) if !desk.is_numbered => Alone(id)
				# The job selected the first person too.
				(_, Ok(now)) if request.selects_first and desk.is_untouched => first_of(now.lines)
				_ => Same
			}
			back = { ..numbered, chosen: settle(desk.chosen, { answer: decided, alone }) }
			match (ran, kept, read) {
				(Err(Damaged), _, _) | (_, Err(Damaged), _) | (_, _, Err(Damaged)) => back.lost(Damaged)
				(_, _, Ok(now)) => {
					settled = {
						..back,
						# Until this answer a new person had the id of somebody else.
						shown: if (desk.is_numbered or request.selects_first) now else { ..now, card: Nobody },
						answered: { ..request.asked, question: now.question },
						wanted: desk.wanted_after(request.asked.question.group, now.question.group),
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

	## The name in a question, as the edits that wait make it. A question about
	## several people has none.
	name_now : Desk(db, chosen, photo), Deletion(chosen) -> Str
		where [chosen.contains : chosen, U64 -> Bool]
	name_now = |desk, { people, count, name }| desk.writes.fold(
		name,
		|now, write| match write {
			Put({ id, contact, .. }) if count == 1 and people.contains(id) => contact.name
			_ => now
		},
	)

	## The job leaves a company of which nobody is left. The page follows, unless the
	## person has chosen another group by now.
	wanted_after : Desk(db, chosen, photo), Book.Group, Book.Group -> Asked
	wanted_after = |desk, asked, read| {
		now = desk.wanted
		question = now.question
		if (question.group == asked) { ..now, question: { ..question, group: read } } else now
	}

	## Take the first id for a new person. What waits until then can only be about
	## people that the person made meanwhile, because no others were shown.
	number : Desk(db, chosen, photo), U64 -> Desk(db, chosen, photo)
	number = |desk, free| if desk.is_numbered {
		desk
	} else {
		{
			..desk,
			is_numbered: Bool.True,
			next: desk.next + free,
			writes: desk.writes.map(
				|write| match write {
					Put(edit) => Put({ ..edit, id: edit.id + free })
					Drop(_) => write
				},
			),
			gestures: desk.gestures.map(
				|made| match made {
					Open(id) => Open(id + free)
					Ask(_) => made
				},
			),
		}
	}

	## The job ended without giving the database back, so the next one opens it
	## again. The edits are here, and the selection. The job can have deleted people,
	## so the page shows no rows until they are read again.
	lost : Desk(db, chosen, photo), Problem -> Desk(db, chosen, photo)
	lost = |desk, why| {
		..desk,
		place: Closed,
		job: NoJob,
		shown: desk.no_rows(),
		is_untouched: desk.is_untouched and !desk.shown.is_ready,
		is_stale: Bool.True,
		trouble: match why {
			Damaged => Damaged
			Why(text) => NotRead(text)
		},
	}

	## Whether a job has something to do. Edits that failed do not count.
	is_due : Desk(db, chosen, photo), Bool -> Bool
	is_due = |desk, writes_count| desk.is_stale
		or desk.wanted != desk.answered
		or (desk.is_numbered and !desk.gestures.is_empty())
		or (writes_count and !desk.batch().is_empty())

	## The edits that the next job can write.
	batch : Desk(db, chosen, photo) -> List(Write(chosen, photo))
	batch = |desk| if (desk.importing or !desk.is_numbered) [] else desk.writes

	## An export reads the file on a connection of its own, so it waits until
	## every edit made before it is there.
	export : Desk(db, chosen, photo), Export(chosen) -> Desk(db, chosen, photo)
	export = |desk, file| { ..desk, exports: desk.exports.append(file) }.export_next()

	## Print the people that the person sees now, in that order.
	print : Desk(db, chosen, photo) -> Desk(db, chosen, photo)
	print = |desk| desk.export({ kind: Pages, whom: Found(desk.wanted.question), goes_to: Panel })

	## Whether the pages of a print are being prepared, or wait for that.
	is_printing : Desk(db, chosen, photo) -> Bool
	is_printing = |desk| desk.exports.any(is_paper)

	stop_printing : Desk(db, chosen, photo) -> Desk(db, chosen, photo)
	stop_printing = |desk| {
		running = match desk.exports {
			[first, ..] if is_paper(first) => NoExport
			_ => desk.exporting
		}
		{ ..desk, exporting: running, exports: desk.exports.drop_if(is_paper) }.export_next()
	}

	export_over : Desk(db, chosen, photo) -> Desk(db, chosen, photo)
	export_over = |desk| { ..desk, exporting: NoExport, exports: desk.exports.drop_first(1) }.export_next()

	exporting : Desk(db, chosen, photo) -> Exporting(chosen)
	exporting = |desk| match (desk.exporting, desk.exports) {
		(Export(running), [file, ..]) => Export({ number: running, file })
		_ => NoExport
	}

	export_next : Desk(db, chosen, photo) -> Desk(db, chosen, photo)
	export_next = |desk| match (desk.exporting, desk.exports) {
		(NoExport, [_, ..]) if desk.writes.is_empty() and desk.shown.is_ready => { ..desk, jobs: desk.jobs + 1, exporting: Export(desk.jobs + 1) }
		_ => desk
	}

	## Send everything that waits, unless a job has the database.
	go : Desk(db, chosen, photo) -> Desk(db, chosen, photo)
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

## A person after one more edit. Whoever was deleted before it is there again, without
## the photo.
after_edit : Try(Desk.Person(photo), [Gone]), { id : U64, contact : Contact, photo : [Same, NoPhoto, Photo(photo)] } -> Desk.Person(photo)
after_edit = |before, { id, contact, photo }| {
	id,
	contact,
	photo: match photo {
		Same => before.map_ok(|person| person.photo) ?? NoPhoto
		NoPhoto => NoPhoto
		Photo(new) => Photo(new)
	},
}

## A row of the directory after one more edit.
over_line : Book.Line, Desk.Write(chosen, photo) -> Book.Line
	where [chosen.contains : chosen, U64 -> Bool]
over_line = |line, write| match (line, write) {
	(Person(person), Put({ id, contact, .. })) if id == person.id => Person({ ..person, name: contact.name, company: contact.company, city: contact.city, email: contact.email, going: Bool.False })
	(Person(person), Drop(people)) if people.contains(person.id) => Person({ ..person, going: Bool.True })
	_ => line
}

is_paper : Desk.Export(chosen) -> Bool
is_paper = |{ kind, .. }| kind == Pages

## A print keeps the question of its moment, and Stop takes back every print but no file.
expect {
	file = { kind: CsvFile, whom: Everyone, goes_to: Panel }
	asked = Desk.opening(0.U64).search("bell").print().export(file).search("young")
	asked.exports == [{ kind: Pages, whom: Found({ ..Book.everyone, search: "bell" }), goes_to: Panel }, file]
		and asked.is_printing()
		and !asked.stop_printing().is_printing()
		and asked.stop_printing().exports == [file]
}

## The photo of before is there until the next edit, and only for its own person.
expect {
	contact = Contact.validate({ ..Contact.blank, name: "Ada Bell" }) ?? crash "a name is enough"
	alone : List(U64), Desk.Alone -> List(U64)
	alone = |_, _| []
	desk : Desk({}, List(U64), Str)
	desk = Desk.opening([])
	saved = desk.put(Known(1), { contact, photo: Photo("new") }, alone).replacing(1, Photo("old"))
	saved.replaced_photo(1) == Ok(Photo("old"))
		and saved.replaced_photo(2) == Err(NoCard)
		and saved.put(Known(2), { contact, photo: Same }, alone).replaced_photo(1) == Err(NoCard)
}

## An edit that leaves the photo keeps the one that waits to be saved. Whoever comes
## back after a deletion has none.
expect {
	contact = Contact.validate({ ..Contact.blank, name: "Ada" }) ?? crash "Ada has a name."
	before : Desk.Person(Str)
	before = { id: 1, contact, photo: Photo("old") }
	after = |edits| edits.fold(before, |person, photo| after_edit(Ok(person), { id: 1, contact, photo })).photo
	after([Same]) == Photo("old")
		and after([Photo("new"), Same]) == Photo("new")
		and after([NoPhoto, Same]) == NoPhoto
		and after_edit(Err(Gone), { id: 1, contact, photo: Same }).photo == NoPhoto
}
