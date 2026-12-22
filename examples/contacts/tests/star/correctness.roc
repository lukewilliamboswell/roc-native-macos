## Exercise contact logic on generated data. See perf.roc for growth
## bounds and the logic modules for fixed input and output checks.
app [target] {
	engine: "../../../../../wt-signals-view-keys/engine/main.roc",
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import engine.Engine exposing [Table]
import engine.WireCodec
import logic.Book
import logic.Cards
import logic.Contact
import logic.Search
import logic.Tags
import logic.VCard
import star.Fuzz
import star.Model
import star.Star

## Exercise the same pure modules the address book and its workers use.
target = Star.suite([parse_bytes, round_trip, batch_round_trip, search_narrows, book_order, book_comparison, selection_changes, tag_acceptance, sectioned, cards_explore, cards_walk])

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

## The worker transport preserves any UTF-8 fields, including embedded
## lengths, delimiters, newlines and nulls. Empty batches also travel.
batch_round_trip = Fuzz.target_with({
	name: "batch-round-trip",
	generator: Fuzz.list(Fuzz.str, 16),
	test: |names| {
		cards = names.map(
			|name| {
				card = card_for("${name}:\u(0000)")
				card.with_name_parts({ family: ["Family;${name}"], given: [], additional: [name, "A,B"], prefixes: ["Dr."], suffixes: ["🧭"] }).with_tags([name, "Book, club"])
			},
		)
		read : Try(Contact.Batch, WireCodec.Error)
		read = WireCodec.decode(WireCodec.encode(Contact.Batch.of(cards)))
		if (read.map_ok(Contact.Batch.contacts) == Ok(cards)) Fuzz.keep else crash "The worker transport changed or dropped a field."
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "two-cards", revision: "1", make: || ["7:🌿\n\u(0000)", "Alma:Ruiz"] }),
		Fuzz.example({ name: "empty", revision: "1", make: || [] }),
	],
})

## A contact always matches the ASCII-folded form of its own name.
## Every extension of a substring query keeps a subset of those matches.
search_narrows = Fuzz.target_with({
	name: "search-narrows",
	generator: { raw: Fuzz.str, query: Fuzz.str, suffix: Fuzz.str }.Fuzz,
	test: |{ raw, query, suffix }| {
		contact = card_for(raw)
		own = Search.is_match(contact, Search.fold_ascii(contact.name))
		narrows = !Search.is_match(contact, "${query}${suffix}") or Search.is_match(contact, query)
		if (own and narrows) Fuzz.keep else crash "Search did not match its name or a longer query broadened the result."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "ascii-case", revision: "1", make: || { raw: "ANA MARKU", query: "ana", suffix: " marku" } })],
})

## A filtered book in either name order has one nonempty heading per
## initial and the same people in the same order.
sectioned = Fuzz.target_with({
	name: "sectioned",
	generator: Fuzz.list(card_fields_generator, 32),
	test: |fields| {
		book = Book.from_contacts(fields.map(sortable_card))
		if [Ascending, Descending].all(|direction| sections_match(book.sorted_by({ column: Name, direction }))) {
			Fuzz.keep
		} else {
			crash "A section was empty or repeated, or a contact had the wrong heading or order."
		}
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "tied initials", revision: "1", make: || sort_fields })],
})

sections_match : List(Book.Row) -> Bool
sections_match = |rows| {
	var $people = []
	var $letters = []
	var $want_person = Bool.False
	for line in Book.sectioned(rows.map(|row| Book.sort_key(row.id, row.contact))) {
		match line {
			Letter(text) => {
				if $want_person or $letters.contains(text) {
					return Bool.False
				}
				$letters = $letters.append(text)
				$want_person = Bool.True
			}
			Person(person) => {
				row = rows.get($people.len()) ?? return Bool.False
				if $letters.last() != Ok(Book.family_initial(Book.sort_key(row.id, row.contact))) {
					return Bool.False
				}
				$people = $people.append(person)
				$want_person = Bool.False
			}
		}
	}
	!$want_person and $people == rows.map(|row| row.id)
}

## Every order preserves each keyed row and is idempotent. Adding then
## deleting another row leaves the ordered book intact.
book_order = Fuzz.target_with({
	name: "book-order",
	generator: Fuzz.list(card_fields_generator, 32),
	test: |fields| {
		cards = fields.map(sortable_card)
		book = Book.from_contacts(cards)
		original = cards.map_with_index(|contact, id| { id, contact })
		restored = book.add(card_for("Last Addition")).remove(book.next_id())
		if (orders.all(|order| book_order_holds(book, restored, original, order))) Fuzz.keep else crash "Book sorting changed a row, used the wrong order, or changed on another pass."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "field-ties", revision: "1", make: || sort_fields })],
})

book_order_holds : Book, Book, List(Book.Row), Book.Order -> Bool
book_order_holds = |book, restored, original, order| {
	rows = book.sorted_by(order)
	key = |row| Book.sort_key_by(order, row.id, row.contact)
	keys = rows.map(key)
	ordered = List.map2(keys.drop_last(1), keys.drop_first(1), |a, b| a.order_relative_to(b) == Before).all(|ok| ok)
	same_rows = rows.sort_by(|row| row.id) == original
	same_order = rows.sort_by(key) == rows
	same_rows and ordered and same_order and restored.sorted_by(order) == rows
}

## A sort key compares equal exactly when it is equal. Swapping operands
## reverses the comparison, and the strict ordering is transitive.
book_comparison = Fuzz.target_with({
	name: "book-comparison",
	generator: { a: card_fields_generator, b: card_fields_generator, c: card_fields_generator }.Fuzz,
	test: |{ a, b, c }| {
		if orders.all(|order| comparison_holds(keys_for(order, [a, b, c]))) {
			Fuzz.keep
		} else {
			crash "A book comparator violated equality, sign reversal or transitivity."
		}
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({
			name: "equal-fields",
			revision: "1",
			make: || {
				a = { name: "Ada Bell", company: "Acme", city: "Paris" }
				{ a, b: { name: "ADA BELL", company: "ACME", city: "PARIS" }, c: a }
			},
		}),
	],
})

keys_for : Book.Order, List(CardFields) -> List(Book.SortKey)
keys_for = |order, fields|
	fields.map_with_index(|field, id| Book.sort_key_by(order, id, sortable_card(field)))

comparison_holds : List(Book.SortKey) -> Bool
comparison_holds = |keys|
	keys.all(
		|a| keys.all(
			|b| {
				ab = a.order_relative_to(b)
				ba = b.order_relative_to(a)
				(ab == Same) == (a == b)
					and ba == (
						match ab {
							Before => After
							Same => Same
							After => Before
						}
					)
					and keys.all(|c| ab != Before or b.order_relative_to(c) != Before or a.order_relative_to(c) == Before)
			},
		),
	)

orders : List(Book.Order)
orders = [Name, Company, City].fold([], |all, column| all.append({ column, direction: Ascending }).append({ column, direction: Descending }))

CardFields : { name : Str, company : Str, city : Str }

card_fields_generator = { name: Fuzz.str, company: Fuzz.str, city: Fuzz.str }.Fuzz

sortable_card : CardFields -> Contact
sortable_card = |{ name, company, city }|
	Contact.validate({ ..Contact.blank, name: "Card ${name}", company, city }) ?? crash "The generated name is required."

sort_fields : List(CardFields)
sort_fields = [
	{ name: "Ada Bell", company: "Acme Parts", city: "Zurich" },
	{ name: "Zoe Young", company: "acme", city: "Paris" },
	{ name: "Lin YOUNG", company: "ACME", city: "PARIS" },
	{ name: "ADA BELL", company: "Nori Books", city: "" },
	{ name: "Lin YOUNG", company: "ACME", city: "PARIS" },
]

## Different fields and directions have different orders, including empty
## fields, prefixes, case-folded ties and two identical cards with distinct IDs.
expect {
	book = Book.from_contacts(sort_fields.map(sortable_card))
	orders.map(|order| book.sorted_by(order).map(|row| row.id)) == [
		[0, 3, 2, 4, 1],
		[1, 4, 2, 3, 0],
		[1, 2, 4, 0, 3],
		[3, 0, 4, 2, 1],
		[3, 1, 2, 4, 0],
		[0, 4, 2, 1, 3],
	]
}

## Generate a valid contact with the supplied text in its name and note.
card_for : Str -> Contact
card_for = |name| Contact.validate({ ..Contact.blank, name: "Card ${name}", company: "Juniper Press", city: "Lisbon", note: "Note ${name}" }) ?? crash "The generated name is required."

## Keep generated text within the control characters accepted by vCard.
vcard_text : Str -> Str
vcard_text = |text| Str.from_utf8(text.to_utf8().keep_if(|b| b == '\n' or b == '\t' or (b >= 32 and b != 127))) ?? ""

## Compare the keyed selection to a list after every generated row event.
selection_changes = Fuzz.target_with({
	name: "selection-changes",
	generator: Fuzz.list({ id: Fuzz.u64_in(0, 15), kind: Fuzz.u8_in(0, 2), rows: Fuzz.u8_in(1, 6) }.Fuzz, 96),
	test: |steps| {
		contacts = Book.from_contacts(List.repeat({ name: "Ada Bell", company: "", city: "" }, 16).map(sortable_card)).table()
		var $selected = Table.empty({})
		var $reference = []
		for { id, kind, rows } in steps {
			change = match kind {
				0 => Replaced
				1 => Added
				_ => Removed
			}
			if rows == 1 {
				$selected = Book.apply_change($selected, id, change)
				$reference = reference_change($reference, id, change)
			} else {
				# Keys past the last contact stand for section headings.
				keys = List.repeat(id, rows.to_u64()).map_with_index(|first, offset| first + offset)
				# A shorter range takes out the rows before the ones it adds.
				before = [id + 7, id + 8]
				gesture = match change {
					Replaced => Replaced(keys)
					Added => Changed({ added: keys, removed: before })
					Removed => Changed({ added: [], removed: keys })
				}
				$selected = Book.apply_range($selected, contacts, gesture)
				known = keys.keep_if(|key| key < 16)
				$reference = match change {
					Replaced => known
					Added => known.fold($reference.drop_if(|key| before.contains(key)), |held, key| reference_change(held, key, Added))
					Removed => $reference.drop_if(|key| keys.contains(key))
				}
			}
			if $selected.len() != $reference.len() or !$reference.all(|key| $selected.contains(key)) {
				crash "The keyed selection diverged from the list of selected contacts."
			}
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({
			name: "replace-add-remove",
			revision: "1",
			make: || [
				{ id: 1, kind: 0, rows: 1 },
				{ id: 2, kind: 1, rows: 1 },
				{ id: 2, kind: 1, rows: 1 },
				{ id: 3, kind: 2, rows: 1 },
				{ id: 1, kind: 2, rows: 1 },
				{ id: 3, kind: 0, rows: 1 },
				{ id: 3, kind: 2, rows: 1 },
				{ id: 2, kind: 1, rows: 6 },
				{ id: 4, kind: 1, rows: 6 },
				{ id: 14, kind: 1, rows: 4 },
				{ id: 0, kind: 2, rows: 5 },
				{ id: 13, kind: 0, rows: 6 },
			],
		}),
	],
})

reference_change : List(U64), U64, Book.SelectChange -> List(U64)
reference_change = |keys, id, change| match change {
	Replaced => [id]
	Added => if (keys.contains(id)) keys else keys.append(id)
	Removed => keys.drop_if(|key| key == id)
}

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
		Delete(0),
		Delete(1),
	],
	step: Cards.step,
	rules: [
		Model.always("each card has at most one window", |cards| Set.from_list(cards.keys()).len() == cards.keys().len()),
		Model.always(
			"the front card is open whenever there are cards",
			|cards| match cards.front() {
				NoCard => cards.keys().is_empty()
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
