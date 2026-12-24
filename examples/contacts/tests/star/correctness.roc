## Exercise contact logic on generated data. See perf.roc for growth
## bounds and the logic modules for fixed input and output checks.
app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Book
import logic.Cards
import logic.Contact
import logic.Desk
import logic.Tags
import logic.VCard
import star.Fuzz
import star.Model
import star.Star

## Exercise the same pure modules the address book and its workers use.
target = Star.suite([parse_bytes, pieces, round_trip, row_round_trip, tag_acceptance, cards_explore, cards_walk, desk_explore, desk_walk])

## Normalizing twice keeps the list and its order. Compare the number
## of distinct values independently of the editor's deduplication.
tag_acceptance = Fuzz.target_with({
	name: "accepted-tags",
	generator: Fuzz.list(Fuzz.str, 24),
	test: |asked| {
		tags = Tags.accepted(asked)
		clean = tags.all(|t| !t.is_empty() and t == t.trim().with_ascii_lowercased() and !t.contains("\n") and !t.contains("\r"))
		distinct = tags.fold(Set.empty(), |seen, tag| seen.insert(tag)).len() == tags.len()
		if (clean and distinct and tags.len() <= 10 and tags == Tags.accepted(tags)) Fuzz.keep else crash "Accepted tags are not stable, distinct, clean and bounded."
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "case-and-spaces", revision: "1", make: || [" Work ", "work", "Café", "東京", " ", "x\ny"] }),
		Fuzz.example({ name: "limit", revision: "1", make: || ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k"] }),
	],
})

## Broad byte mutation and valid, truncated and malformed seeds reach both
## the UTF-8 boundary and the card parser.
parse_bytes = Fuzz.target_with({
	name: "parse-bytes",
	generator: Fuzz.bytes,
	test: |bytes| match VCard.parse(bytes) {
		Ok(cards) =>
			if (cards.is_empty() or cards.any(|card| card.name.trim().is_empty())) crash "An accepted file must contain named cards." else Fuzz.keep
		Err(_) => Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "one-card", revision: "1", make: || "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Malka Levin\r\nEND:VCARD\r\n".to_utf8() }),
		Fuzz.example({ name: "truncated", revision: "1", make: || "BEGIN:VCARD\nVERSION:3.0\nFN:Half a card".to_utf8() }),
		Fuzz.example({ name: "invalid-utf8", revision: "1", make: || [0xff] }),
		Fuzz.example({ name: "unescaped-control", revision: "1", make: || "BEGIN:VCARD\nVERSION:3.0\nFN:One\u(0001)\nEND:VCARD".to_utf8() }),
	],
})

## Always inject all four escapes, and vary the UTF-8 strings around them
## so long generated fields exercise folding and unfolding as well.
round_trip = Fuzz.target_with({
	name: "round-trip",
	generator: Fuzz.list(Fuzz.str, 12),
	test: |names| {
		cards = (if (names.is_empty()) [""] else names).map(
			|name| {
				text = "${vcard_text(name)},;\\\n"
				card_for(text).with_tags(["Climbing", text])
			},
		)
		if (VCard.parse(VCard.render(cards)) == Ok(cards)) Fuzz.keep else crash "Fields changed after rendering and parsing."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "folded-utf8", revision: "1", make: || [Str.repeat("É🌿", 100), "Arden"] })],
})

## A file that is read in pieces gives the cards of the whole file, wherever a
## piece ends.
pieces = Fuzz.target_with({
	name: "pieces",
	generator: { names: Fuzz.list(Fuzz.str, 6), size: Fuzz.u64_in(1, 90) }.Fuzz,
	test: |{ names, size }| {
		cards = [""].concat(names).map(|name| card_for(vcard_text(name)))
		bytes = VCard.render(cards)
		var $rest = []
		var $out = []
		var $at = 0
		while $at < bytes.len() {
			seen = $rest.len()
			piece = bytes.sublist({ start: $at, len: size })
			{ cards: whole, rest } = VCard.whole_cards($rest.concat(piece), seen)
			$rest = rest
			if !whole.is_empty() {
				$out = $out.concat(VCard.parse(whole) ?? crash "A piece with whole cards was refused.")
			}
			$at = $at + size
		}
		if ($out == cards and $rest.all(|byte| byte == '\r' or byte == '\n')) Fuzz.keep else crash "A card was lost or changed at the end of a piece."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "one byte at a time", revision: "1", make: || { names: ["Ada", "Zoe"], size: 1 } })],
})

## A row of the book gives back the contact it was made from, whatever its
## text holds: quotes, NULs, line breaks and the lengths that pack its lists.
row_round_trip = Fuzz.target_with({
	name: "row-round-trip",
	generator: Fuzz.list(Fuzz.str, 16),
	test: |names| {
		rows = names.map_with_index(
			|name, id| {
				card = card_for("${name}:'\u(0000)")
				contact = card.with_name_parts({ family: ["Family;${name}"], given: [], additional: [name, "A,B"], prefixes: ["Dr."], suffixes: ["🧭"] }).with_tags([name, "Book, club"])
				{ id, contact }
			},
		)
		if (rows.all(|row| Book.from_cells(read_back(row)) == Ok(row))) Fuzz.keep else crash "A row changed or dropped a field."
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "two-cards", revision: "1", make: || ["7:🌿\n\u(0000)", "Alma's:Ruiz"] }),
	],
})

## A query reads `Book.columns`, and not the last two, which only sort the book.
read_back = |row| Book.to_cells(row).take_first(9)

## Generate a valid contact with the supplied text in its name and note.
card_for : Str -> Contact
card_for = |name| Contact.validate({ ..Contact.blank, name: "Card ${name}", company: "Juniper Press", city: "Lisbon", note: "Note ${name}" }) ?? crash "The generated name is required."

## Keep generated text within the control characters accepted by vCard.
vcard_text : Str -> Str
vcard_text = |text| Str.from_utf8(text.to_utf8().keep_if(|b| b == '\n' or b == '\t' or (b >= 32 and b != 127))) ?? ""

## Two committed contacts and a blank editor cover distinct windows,
## reopening, and notifications for windows removed earlier.
cards_machine : Model.Machine(Cards, Cards.Action)
cards_machine = {
	init: Cards.empty,
	enabled: |_| [
		Open(0),
		Open(1),
		New,
		Close(Contact(0)),
		Close(Contact(1)),
		Close(Blank),
		Activate(Contact(0)),
		Activate(Contact(1)),
		Activate(Blank),
		Leave,
		Delete(0),
		Delete(1),
	],
	step: Cards.step,
	rules: [
		Model.always("each card has at most one window", |cards| Set.from_list(cards.keys()).len() == cards.keys().len()),
		Model.always(
			"the front card is open",
			|cards| match cards.front() {
				NoCard => Bool.True
				Front(key) => cards.keys().contains(key)
			},
		),
		Model.step_always(
			"delete only closes the deleted contact",
			|{ before, event, after }| match event {
				Delete(id) => after.keys() == before.keys().drop_if(|key| key == Contact(id))
				_ => Bool.True
			},
		),
		Model.step_always(
			"close only removes its own window",
			|{ before, event, after }| match event {
				Close(asked) => after.keys() == before.keys().drop_if(|key| key == asked)
				_ => Bool.True
			},
		),
		Model.step_always(
			"opening or activating brings the card forward",
			|{ before, event, after }| match event {
				Open(id) => after.front() == Front(Contact(id))
				New => after.front() == Front(Blank)
				Activate(key) => after.keys() == before.keys() and after.front() == (if (before.keys().contains(key)) Front(key) else before.front())
				_ => Bool.True
			},
		),
		Model.step_sometimes(
			"closing the last card clears the front",
			|{ before, event, after }| match event {
				Close(_) => before.keys().len() == 1 and after.keys().is_empty() and after.front() == NoCard
				_ => Bool.False
			},
		),
	],
}

cards_explore = Model.explore_exact_target({
	name: "cards-explore",
	machine: cards_machine,
	depth: 8,
	show_state: Str.inspect,
	show_event: Str.inspect,
	paired_target_name: "cards-walk",
})

cards_walk = Model.walk_target({
	name: "cards-walk",
	machine: cards_machine,
	examples: [
		Model.walk_example(cards_machine, { name: "open-activate-close", revision: "1", trace: [Open(0), Open(1), Open(0), Activate(Contact(1)), Close(Contact(1)), Close(Contact(0))] }),
		Model.walk_example(cards_machine, { name: "new-delete-stale-activate", revision: "1", trace: [New, Open(0), Delete(0), Activate(Contact(0)), Close(Blank)] }),
	],
})

## The focused unit check visits every reachable opening and closing state.
expect Model.check(cards_machine, { depth: 8 }).verdict == Holds(Exhausted)

## The desk, a book of people, and what a person did with both. The jobs of
## src/Shelf.roc are played here with the tables of their connection, also
## those that fail half-way or never answer. `want`, `meant` and `allowed` come
## from what the person saw and pressed, and never from the desk.
##
## The selection is a list of ids here. What a `RowSet` does with a click that
## waits has its own tests, in tests/star/collections of the platform.
World := {
	desk : Plain,
	people : List(Named),
	added : List(U64),

	## A job sees the book as it was when it began.
	seen : { job : U64, people : List(Named) },
	tables : [Closed, Tables(List(Version))],

	## The book that all the edits would make if each ran once, in order.
	want : List(Named),

	## The people who are selected, those whom the person deleted, and those whom
	## each question that waits must be about, as the page showed them at the press.
	meant : List(U64),
	allowed : List(U64),
	asked : List(List(U64)),

	## New people who wait for the first id.
	early : List(Named),
	cards : List(Card),
	incoming : [NoImport, Running(U64), Unsure(U64)],
	edits : U64,
	life : [Runs, Quits, Ended],
}.{
	is_eq : World, World -> Bool
	is_eq = |a, b| Str.inspect(a) == Str.inspect(b)
}

Plain : Desk(U64, List(U64), U64)

Named : { id : U64, name : Str, company : Str, photo : Desk.Photo(U64) }

## A person of the desk. The photo is a number.
Card : Desk.Person(U64)

## The rows of one version, in a table of the connection.
Version : { version : U64, people : List(U64) }

## How far a job comes. `Halts` fails in the middle of its gestures. `Stalls`
## makes them all, and then neither writes nor reads.
Run : [Answers, FillsUp, ReadsNothing, Stalls, Halts, Breaks]

DeskEvent : [
	New,
	OpenCard,
	OpenRow(U64),
	SaveCard,
	Delete(U64),
	DeleteChosen,
	Confirm,
	Cancel,
	Click(U64),
	Toggle(U64),
	SelectAll,
	Search(Str),
	Group(Book.Group),
	ImportStarts,
	ImportEnds,
	ImportDies(Bool),
	ImportAgain,
	Job(Run),
	Dies(Bool),
	Again,
	StartOver,
	Export,
	Exported,
	Quit,
]

seeds : List(Named)
seeds = [{ id: 1, name: "ann", company: "x", photo: NoPhoto }, { id: 2, name: "bob", company: "x", photo: NoPhoto }, { id: 3, name: "cas", company: "", photo: Photo(0) }]

desk_machine : Model.Machine(World, DeskEvent)
desk_machine = {
	init: World.{
		desk: Desk.opening([]),
		people: seeds,
		added: [],
		seen: { job: 1, people: seeds },
		tables: Closed,
		want: seeds,
		meant: [],
		allowed: [],
		asked: [],
		early: [],
		cards: [],
		incoming: NoImport,
		edits: 0,
		life: Runs,
	},
	enabled: desk_events,
	step: desk_step,
	rules: [
		Model.always("the book and the edits that wait make the book of every edit", |world| !world.desk.is_numbered() or same(played(world.people, world.desk.edits()), world.want)),
		Model.step_always(
			"nobody leaves the book whom the person did not delete",
			|{ before, event, after }| event == StartOver or before.people.all(|{ id, .. }| after.people.any(|other| other.id == id) or after.allowed.contains(id)),
		),
		Model.always(
			"the marks are those of the person",
			|{ desk, meant, .. }| {
				lines = desk.shown().lines
				sorted : List(U64) -> List(U64)
				sorted = |ids| ids.drop_if(|id| is_going(lines, id)).sort_by(|id| id)
				sorted(desk.chosen()) == sorted(meant)
			},
		),
		Model.always(
			"a question is about the people whom the page showed as selected",
			|{ desk, asked, .. }| {
				sorted : List(U64) -> List(U64)
				sorted = |ids| ids.sort_by(|id| id)
				desk.questions.map(|{ people, count, name }| (sorted(people), count, name.is_empty())) == asked.take_first(desk.questions.len()).map(|people| (sorted(people), people.len(), people.len() > 1))
			},
		),
		Model.always(
			"the page shows the edits that wait",
			|{ desk, tables, want, .. }| {
				tables == Closed or desk.shown().lines.all(
					|line| match line {
						Person({ id, name, company, going, .. }) => match want.find_first(|person| person.id == id) {
							Ok(person) => !going and person.name == name and person.company == company
							Err(_) => going
						}
						Letter(_) => Bool.True
					},
				)
			},
		),
		Model.always(
			"a desk that does nothing shows the newest question and everything made",
			|{ desk, want, .. }| {
				shown = desk.shown()
				is_quiet = desk.job() == NoJob and desk.trouble() == Fine
				!is_quiet
					or (shown.question == desk.wanted().question
						and desk.gestures().is_empty()
						and (desk.is_importing() or (desk.waiting() == 0 and shown.lines.map(person_id) == found(want, shown.question).map(|id| Ok(id)))))
			},
		),
		Model.step_always(
			"the page leaves a company only when nobody of it is left",
			|{ before, event, after }| match (before.desk.wanted().question.group, after.desk.wanted().question.group) {
				(Company(key), Everyone) => event == Group(Everyone) or !after.people.any(|{ company, .. }| company == key)
				_ => Bool.True
			},
		),
		Model.step_sometimes(
			"the last person of a company takes the page to everyone",
			|{ before, event, after }| match event {
				Job(_) => before.desk.wanted().question.group != Everyone and after.desk.wanted().question.group == Everyone
				_ => Bool.False
			},
		),
		Model.step_always(
			"a job keeps the database until it ends",
			|{ before, event, after }| {
				ends = match event {
					Job(_) | Dies(_) => Bool.True
					_ => Bool.False
				}
				before.desk.job() == NoJob or ends or before.desk.job() == after.desk.job()
			},
		),
		Model.step_always(
			"an export begins when the edits made before it are in the book",
			|{ before, after, .. }| before.desk.exporting() == after.desk.exporting() or after.desk.exporting() == NoExport or after.desk.waiting() == 0,
		),
		Model.always("a quit ends only with every edit in the book", |{ life, people, want, .. }| life != Ended or same(people, want)),
		Model.step_always("the person is asked only about edits that failed", |{ before, after, .. }| !(before.life == Quits and after.life == Runs) or after.desk.trouble() != Fine),
		Model.step_sometimes("an edit that a dead job wrote is sent again", |{ before, event, after }| event == Dies(Bool.True) and before.desk.waiting() > 0 and after.desk.waiting() > 0),
		Model.step_sometimes(
			"a person selects somebody after Delete, before the question",
			|{ before, event, .. }| match event {
				Click(_) => before.desk.gestures().any(is_ask)
				_ => Bool.False
			},
		),
		Model.step_sometimes("a quit waits for an edit", |{ before, after, .. }| before.life == Quits and before.desk.waiting() > 0 and after.life == Ended),
	],
}

is_ask : Desk.Gesture(List(U64)) -> Bool
is_ask = |made| match made {
	Ask(_) => Bool.True
	Open(_) => Bool.False
}

person_id : Book.Line -> Try(U64, [Heading])
person_id = |line| match line {
	Person({ id, .. }) => Ok(id)
	Letter(_) => Err(Heading)
}

is_going : List(Book.Line), U64 -> Bool
is_going = |lines, wanted| lines.any(
	|line| match line {
		Person({ id, going, .. }) => going and id == wanted
		Letter(_) => Bool.False
	},
)

## The people on the page who do not wait to be deleted.
visible : World -> List(U64)
visible = |{ desk, .. }| {
	lines = desk.shown().lines
	lines.map(person_id).keep_oks(|id| id).keep_if(|id| !is_going(lines, id))
}

desk_events : World -> List(DeskEvent)
desk_events = |world| {
	desk = world.desk
	job : List(DeskEvent)
	job = if (desk.job() == NoJob) (if (desk.trouble() == Damaged) [StartOver] else [Again]) else [Job(Answers), Job(FillsUp), Job(ReadsNothing), Job(Stalls), Job(Halts), Job(Breaks), Dies(Bool.False), Dies(Bool.True)]
	imported : List(DeskEvent)
	imported = match world.incoming {
		Running(_) => [ImportEnds, ImportDies(Bool.False), ImportDies(Bool.True)]
		Unsure(_) => [ImportAgain]
		NoImport => if (desk.is_numbered()) [ImportStarts] else []
	}
	match world.life {
		Ended => []
		Quits => job.concat(imported)
		Runs => {
			people = visible(world)
			rows : List(DeskEvent)
			rows = people.map(|id| [OpenRow(id), Click(id), Toggle(id), Delete(id)]).join()
			page : List(DeskEvent)
			page = if (desk.shown().is_ready) [SelectAll, Export] else []
			# Both buttons are on the card.
			card : List(DeskEvent)
			card = if (desk.shown().card == Nobody) [] else [DeleteChosen, OpenCard]
			saves : List(DeskEvent)
			saves = if (world.cards.is_empty()) [] else [SaveCard]
			exports : List(DeskEvent)
			exports = if (desk.exporting() == NoExport) [] else [Exported]
			answers : List(DeskEvent)
			answers = if (desk.asking() == NoQuestion) [] else [Confirm, Cancel]
			job.concat(imported).concat(answers).concat(rows).concat(page).concat(card).concat(saves).concat(exports).concat([New, Search("a"), Search(""), Group(Company("x")), Group(Everyone), Quit])
		}
	}
}

desk_step : World, DeskEvent -> World
desk_step = |world, event| {
	desk = world.desk
	next = match event {
		New => {
			id = desk.next
			row = { id, name: "new ${world.edits.to_str()}", company: "", photo: NoPhoto }
			made = { ..world, desk: desk.put(New, { contact: card_of(row).contact, photo: Same }, alone), meant: [id], edits: world.edits + 1 }
			if (desk.is_numbered()) { ..made, want: world.want.append(row) } else { ..made, early: world.early.append(row) }
		}
		OpenCard => match desk.shown().card {
			One(row) => opened(world, [row])
			_ => world
		}
		OpenRow(id) => { ..world, desk: desk.open(id) }
		SaveCard => save_card(world)
		Delete(id) => without({ ..world, desk: desk.drop([id], take_out) }, [id])
		DeleteChosen => {
			edited = desk.edits().fold(
				[],
				|ids, edit| match edit {
					Put(row) if shows(desk.shown().question, named_edit(row)) => ids.append(row.id)
					_ => ids
				},
			)
			people = world.meant.keep_if(|id| visible(world).contains(id) or edited.contains(id))
			asking = desk.ask_to_drop(desk.chosen())
			if asking.gestures().len() + asking.questions.len() > desk.gestures().len() + desk.questions.len() {
				{ ..world, desk: asking, asked: world.asked.append(people) }
			} else {
				if (world.asked.contains(people)) world else crash "A press of Delete came to nothing."
			}
		}
		Confirm => {
			people = world.asked.first() ?? []
			kept = { ..world, desk: desk.confirm(take_out), asked: world.asked.drop_first(1), cards: world.cards.drop_if(|{ id, .. }| people.contains(id)) }
			without(kept, people)
		}
		Cancel => { ..world, desk: desk.cancel(), asked: world.asked.drop_first(1) }
		Click(id) => { ..world, desk: desk.choose([id], []), meant: [id] }
		Toggle(id) => {
			meant = if (world.meant.contains(id)) world.meant.drop_if(|other| other == id) else world.meant.append(id)
			{ ..world, desk: desk.choose(meant, []), meant }
		}
		SelectAll => {
			meant = visible(world)
			{ ..world, desk: desk.choose(meant, []), meant }
		}
		Search(text) => { ..world, desk: desk.search(text) }
		Group(group) => { ..world, desk: desk.show_group(group) }
		ImportStarts => {
			(waiting, first) = desk.import_from(2)
			{ ..world, desk: waiting, incoming: Running(first) }
		}
		ImportEnds => import_ends(world, Bool.True, Bool.True)
		ImportDies(wrote) => import_ends(world, wrote, Bool.False)
		ImportAgain => match world.incoming {
			Unsure(first) => { ..world, desk: desk.import_again(), incoming: Running(first) }
			_ => world
		}
		Job(how) => ran(world, how)
		Dies(wrote) => died(world, wrote)
		Again => { ..world, desk: desk.again() }
		StartOver => {
			started = desk.start_over(alone)
			{ ..world, desk: started, people: [], added: [], asked: [], want: played([], started.edits()), meant: started.chosen() }
		}
		Export => { ..world, desk: desk.export({ kind: CsvFile, whom: Everyone, goes_to: Panel }) }
		Exported => { ..world, desk: desk.export_over() }
		Quit => { ..world, life: Quits }
	}
	is_saving = next.desk.job() != NoJob or next.desk.is_importing()
	life = match next.life {
		Quits if !is_saving => if (next.desk.waiting() == 0) Ended else Runs
		other => other
	}
	seen = match next.desk.job() {
		Job({ number, .. }) if number != world.seen.job => { job: number, people: next.people }
		_ => next.seen
	}
	{ ..next, life, seen }
}

## The person deleted these.
without : World, List(U64) -> World
without = |world, people| {
	..world,
	want: world.want.drop_if(|{ id, .. }| people.contains(id)),
	meant: world.meant.drop_if(|id| people.contains(id)),
	allowed: world.allowed.concat(people),
}

## A person has one card at most.
opened : World, List(Card) -> World
opened = |world, rows| { ..world, cards: rows.fold(world.cards, |cards, row| if (cards.any(|{ id, .. }| id == row.id)) cards else cards.append(row)) }

## The person changes one field of the oldest card. The other one must stay
## what the last edit made it.
save_card : World -> World
save_card = |world| match world.cards {
	[{ id, contact, photo }, .. as rest] => {
		text = "a${world.edits.to_str()}"
		change = |person| if (world.edits % 2 == 0) { ..person, name: text } else { ..person, company: text, photo: Photo(world.edits) }
		card = change({ id, name: contact.name, company: contact.company, photo })
		new : [Same, NoPhoto, Photo(U64)]
		new = if (world.edits % 2 == 0) Same else Photo(world.edits)
		# Somebody who was deleted meanwhile comes back without the photo of before.
		back = if (new == Same) { ..card, photo: NoPhoto } else card
		want = if (world.want.any(|person| person.id == id)) world.want.map(|person| if (person.id == id) change(person) else person) else world.want.append(back)
		{ ..world, desk: world.desk.put(Known(id), { contact: card_of(card).contact, photo: new }, alone), want, cards: rest, meant: [id], edits: world.edits + 1 }
	}
	_ => world
}

## An import leaves a person who is there as the last edit made them.
add_to : List(Named), Named -> List(Named)
add_to = |people, row| if (people.any(|{ id, .. }| id == row.id)) people else people.append(row)

import_ends : World, Bool, Bool -> World
import_ends = |world, wrote, answers| match world.incoming {
	Running(first) => {
		is_new = wrote and !world.added.contains(first)
		row = { id: first, name: "imported a", company: "", photo: NoPhoto }
		# A deletion that waits takes them out of a new book as well.
		is_deleted = played([row], world.desk.edits()).all(|{ id, .. }| id != first)
		kept = if (is_new) { ..world, people: add_to(world.people, row), want: if (is_deleted) world.want else add_to(world.want, row), added: world.added.append(first) } else world
		{ ..kept, desk: world.desk.import_over(), incoming: if (answers) NoImport else Unsure(first) }
	}
	_ => world
}

## A job that gives the database back.
ran : World, Run -> World
ran = |world, how| match world.desk.job() {
	NoJob => world
	Job({ request, .. }) => {
		tables = match (world.tables, request.book) {
			(Tables(open), Open(_)) => open
			(_, Closed) => []
			_ => crash "The page sent a database that is closed."
		}
		most = if (how == Halts) request.gestures.len() // 2 else request.gestures.len()
		after = request.gestures.take_first(most).fold({ opened: [], asked: [] }, |before, gesture| make(before, gesture, world.seen.people))
		ends : Try({}, Desk.Problem)
		ends = if (how == Halts) Err(Why("The disk could not be read.")) else Ok({})
		keeps = how != Halts and how != Stalls and how != Breaks and (how != FillsUp or request.writes.is_empty())
		kept : Try({}, Desk.Problem)
		kept = if (keeps) Ok({}) else Err(if (how == Breaks) Damaged else Why("The disk is full."))
		people = if (keeps) played(world.people, request.writes) else world.people
		base = if (request.writes.is_empty()) world.seen.people else people
		looked = look(tables, base, request)
		reads = how == Answers or how == FillsUp
		answer = {
			db: 7,
			chosen: request.chosen,
			free: 100 * world.seen.job,
			made: { count: most, opened: after.opened, asked: after.asked, changed: Bool.False },
			ran: ends,
			kept,
			shown: if (reads) Ok(looked.shown) else Err(if (how == Breaks) Damaged else Why("Nothing was read.")),
			companies: Unchanged,
			said: [],
		}
		desk = world.desk.answer(answer, settled)
		first = 100 * world.seen.job
		numbered = if world.desk.is_numbered() {
			world
		} else {
			early = world.early.map_with_index(|person, index| { ..person, id: first + index })
			{ ..world, want: world.want.concat(early), early: [], meant: world.meant.map(|id| first + id) }
		}
		first_one = looked.shown.lines.map(person_id).keep_oks(|id| id).take_first(1)
		meant = if (reads and request.selects_first and world.desk.is_untouched) first_one else numbered.meant
		with_cards = opened(numbered, world.desk.opened(answer))
		{
			..with_cards,
			desk,
			people,
			# A question about nobody is none.
			asked: world.asked.take_first(world.desk.questions.len() + after.asked.len()).drop_if(List.is_empty).concat(world.asked.drop_first(world.desk.questions.len() + after.asked.len())),
			tables: if (how == Breaks) Closed else Tables(if (reads) looked.tables else tables),
			meant,
			want: if (how == Breaks) played(world.people, desk.edits()) else with_cards.want,
		}
	}
}

take_out : List(U64), List(U64) -> List(U64)
take_out = |ids, gone| ids.drop_if(|id| gone.contains(id))

alone : List(U64), Desk.Alone -> List(U64)
alone = |_, who| match who {
	Person(id) => [id]
	Nobody => []
}

settled : List(U64), { answer : List(U64), alone : [Same, Alone(U64)] } -> List(U64)
settled = |here, { alone: who, .. }| match who {
	Alone(id) => [id]
	Same => here
}

Making : { opened : List(Card), asked : List(Desk.Deletion(List(U64))) }

make : Making, Desk.Gesture(List(U64)), List(Named) -> Making
make = |before, gesture, people| match gesture {
	Open(id) => { ..before, opened: before.opened.concat(people.keep_if(|person| person.id == id).map(card_of)) }
	Ask({ question, chosen, seen }) => {
		shown = people.keep_if(|person| chosen.contains(person.id) and shows(question, person)).map(|{ id, .. }| id)
		people_asked = shown.concat(seen.drop_if(|id| shown.contains(id)))
		name = match people_asked {
			[only] => people.find_first(|{ id, .. }| id == only).map_ok(|person| person.name) ?? ""
			_ => ""
		}
		{ ..before, asked: before.asked.append({ people: people_asked, count: people_asked.len(), name }) }
	}
}

rows_of : List(Version), U64 -> Try(List(U64), [NotFound])
rows_of = |versions, wanted| versions.find_first(|{ version, .. }| version == wanted).map_ok(|{ people, .. }| people).map_err(|_| NotFound)

look : List(Version), List(Named), Desk.Request(U64, List(U64), U64) -> { tables : List(Version), shown : Desk.Shown(U64) }
look = |tables, people, request| {
	before = request.shown
	is_changed = request.renew or !request.writes.is_empty()
	asked = request.asked.question
	question = match asked.group {
		Company(key) if !people.any(|{ company, .. }| company == key) => { ..asked, group: Everyone }
		_ => asked
	}
	is_other = is_changed or question != before.question
	version = if (is_other) before.version + 1 else before.version
	rows = if (is_other) found(people, question) else rows_of(tables, version) ?? crash "The rows of the page are gone."
	versions = if (is_other) tables.keep_if(|kept| kept.version == before.version).append({ version, people: rows }) else tables
	chosen = if (request.selects_first) rows.take_first(1) else request.chosen
	there = rows.map(|id| people.find_first(|person| person.id == id)).keep_oks(|person| person)
	lines = there.map(|{ id, name, company, .. }| Person({ id, name, company, city: "", email: "", going: Bool.False }))
	card = match there.keep_if(|{ id, .. }| chosen.contains(id)) {
		[] => Nobody
		[one] => One(card_of(one))
		several => Several(several.len())
	}
	{
		tables: versions,
		shown: { ..before, is_ready: Bool.True, question, version, rows: rows.len(), people: rows.len(), total: people.len(), start: 0, lines, picks: request.asked.picks, card },
	}
}

found : List(Named), Book.Question -> List(U64)
found = |people, question| people.keep_if(|person| shows(question, person)).sort_by(|{ id, .. }| id).map(|{ id, .. }| id)

## The names of the model are in small letters.
shows : Book.Question, Named -> Bool
shows = |{ group, search, .. }, { name, company, .. }| name.contains(search) and (group == Everyone or group == Company(company))

named_edit : { id : U64, contact : Contact, photo : [Same, NoPhoto, Photo(U64)] } -> Named
named_edit = |{ id, contact, .. }| { id, name: contact.name, company: contact.company, photo: NoPhoto }

## A job that ends without the database, before or after it wrote.
died : World, Bool -> World
died = |world, wrote| match world.desk.job() {
	NoJob => world
	Job({ request, .. }) => {
		desk = world.desk.lost(Why("The address book closed."))
		people = if (wrote) played(world.people, request.writes) else world.people
		{ ..world, desk, people, tables: Closed }
	}
}

## What the edits make of a book.
played : List(Named), List(Desk.Write(List(U64), U64)) -> List(Named)
played = |people, writes| writes.fold(
	people,
	|all, edit| match edit {
		Put(row) => put_in(all, row)
		Drop(gone) => all.drop_if(|{ id, .. }| gone.contains(id))
	},
)

put_in : List(Named), { id : U64, contact : Contact, photo : [Same, NoPhoto, Photo(U64)] } -> List(Named)
put_in = |people, { id, contact, photo }| {
	now = match photo {
		Same => people.find_first(|person| person.id == id).map_ok(|person| person.photo) ?? NoPhoto
		NoPhoto => NoPhoto
		Photo(number) => Photo(number)
	}
	row = { id, name: contact.name, company: contact.company, photo: now }
	if (people.any(|person| person.id == id)) people.map(|person| if (person.id == id) row else person) else people.append(row)
}

same : List(Named), List(Named) -> Bool
same = |a, b| a.sort_by(|{ id, .. }| id) == b.sort_by(|{ id, .. }| id)

card_of : Named -> Card
card_of = |{ id, name, company, photo }| { id, photo, contact: Contact.validate({ ..Contact.blank, name, company }) ?? crash "The generated name is required." }

desk_explore = Model.explore_target({
	name: "desk-explore",
	machine: desk_machine,
	options: { depth: 4, key: Str.inspect, verify: NewStates },
	show_state: Str.inspect,
	show_event: Str.inspect,
	paired_target_name: "desk-walk",
})

desk_walk = Model.walk_target({
	name: "desk-walk",
	machine: desk_machine,
	examples: [
		Model.walk_example(desk_machine, { name: "a new contact before the first answer", revision: "2", trace: [New, New, Job(Answers), Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "an import ends while a job reads", revision: "2", trace: [Job(Answers), ImportStarts, Search("a"), ImportEnds, Job(Answers), Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a deletion whose rows are not read takes nobody selected later", revision: "2", trace: [Job(Answers), Click(2), Job(Answers), DeleteChosen, Click(3), Job(ReadsNothing), Confirm, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a deletion that was not written takes nobody selected later", revision: "2", trace: [Job(Answers), Click(2), Job(Answers), Search("a"), DeleteChosen, Click(3), Job(Answers), Job(Answers), Confirm, Job(Stalls), Again, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "the selection outlives a loss", revision: "2", trace: [Job(Answers), Click(2), Job(Answers), Search("a"), Dies(Bool.False), Again, Job(Answers), Click(3), Job(Answers), DeleteChosen, Job(Answers), Confirm, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "two edits of one person while the disk is full", revision: "1", trace: [Job(Answers), OpenCard, SaveCard, Job(FillsUp), OpenCard, SaveCard, Job(FillsUp), Again, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a card is opened from its row behind an edit", revision: "1", trace: [Job(Answers), OpenCard, Search("a"), SaveCard, OpenRow(1), Job(Answers), Job(Answers), SaveCard, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a job dies after a deletion", revision: "2", trace: [Job(Answers), DeleteChosen, Job(Answers), Confirm, New, Dies(Bool.True), Again, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a new contact is the only one selected when the first rows are read late", revision: "1", trace: [Job(ReadsNothing), New, Job(ReadsNothing), Again, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a deleted person does not come back when the connection is lost", revision: "1", trace: [Job(Answers), Delete(1), Job(ReadsNothing), Again, Dies(Bool.False), Again, Job(Stalls)] }),
		Model.walk_example(desk_machine, { name: "a save after a deletion selects the person who is back", revision: "1", trace: [Job(Answers), OpenCard, Search("a"), Delete(1), SaveCard, Job(Answers), Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a selection in the rows before is not shown as none", revision: "1", trace: [Job(Answers), Search("a"), SelectAll, Job(Answers), Job(ReadsNothing)] }),
		Model.walk_example(desk_machine, { name: "two questions, and a job that fails between them", revision: "1", trace: [Job(Answers), Click(2), Job(Answers), Click(3), DeleteChosen, Click(1), DeleteChosen, Job(Answers), Job(Halts), Again, Job(Answers), Cancel, Confirm, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a question about two people, one of them saved meanwhile", revision: "1", trace: [Job(Answers), OpenCard, Toggle(2), Job(Answers), DeleteChosen, SaveCard, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a question about one person whom an edit took out of the group", revision: "1", trace: [Job(Answers), OpenCard, New, Group(Company("x")), Job(Answers), Job(Answers), SaveCard, Job(FillsUp), Again, Job(ReadsNothing), DeleteChosen, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a quit with edits behind a search", revision: "1", trace: [Job(Answers), Search("a"), New, Delete(1), Quit, Job(Answers), Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a quit with a full disk", revision: "1", trace: [Job(Answers), New, Quit, Job(FillsUp), Again, Quit, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a quit whose deletion is lost", revision: "2", trace: [Job(Answers), Click(2), Job(Answers), Search("a"), DeleteChosen, Job(Answers), Job(Answers), Confirm, Quit, Dies(Bool.False), Search(""), Job(Answers), Again, Job(Answers), Quit] }),
		Model.walk_example(desk_machine, { name: "a book grows and is lost under a question", revision: "1", trace: [Job(Answers), ImportStarts, SelectAll, Job(Answers), DeleteChosen, Search("a"), Job(Answers), Job(Answers), ImportEnds, Dies(Bool.False), Again, Job(Answers), Confirm, Dies(Bool.False), Again, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "an edit of a person during an import, and then a question", revision: "1", trace: [Job(Answers), OpenCard, ImportStarts, SaveCard, Search("a"), Job(Answers), DeleteChosen, Job(Answers), Job(Answers), Cancel, DeleteChosen, Job(Answers), Confirm, ImportEnds, Job(Answers), Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "everybody selected in the rows before a search", revision: "2", trace: [Job(Answers), Search("a"), SelectAll, Job(Answers), DeleteChosen, Job(Answers), Job(Answers), Confirm, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "everybody selected in the rows before a search, after more jobs", revision: "2", trace: [Job(Answers), Search("a"), Job(Answers), Again, Job(Answers), Again, Job(Answers), Again, Job(Answers), Again, Job(Answers), Again, SelectAll, Job(Answers), DeleteChosen, Job(Answers), Job(Answers), Confirm] }),
		Model.walk_example(desk_machine, { name: "an import that was kept and not answered", revision: "1", trace: [Job(Answers), ImportStarts, ImportDies(Bool.True), Job(Answers), Delete(100), Job(Answers), ImportAgain, ImportEnds, Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "an import again into a new book keeps an edit", revision: "1", trace: [Job(Answers), ImportStarts, ImportDies(Bool.True), Job(Answers), OpenRow(100), Job(Answers), Search("a"), Job(Breaks), StartOver, SaveCard, ImportAgain, ImportEnds, Job(Answers), Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a company loses its last people", revision: "1", trace: [Job(Answers), Group(Company("x")), Job(Answers), Delete(1), Job(Answers), Delete(2), Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "everybody deleted in a company, and another group chosen first", revision: "2", trace: [Job(Answers), SelectAll, Group(Company("x")), Job(Answers), Job(Answers), DeleteChosen, Job(Answers), Confirm, Group(Everyone), Job(Answers)] }),
		Model.walk_example(desk_machine, { name: "a damaged page and a new book", revision: "1", trace: [Job(Answers), OpenCard, SaveCard, Job(Breaks), StartOver, Job(Answers)] }),
	],
})
