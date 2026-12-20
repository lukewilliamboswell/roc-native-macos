## Exercise contact logic on generated data. See perf.roc for growth
## bounds and the logic modules for fixed input and output checks.
app [target] {
	engine: "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.10.0/engine-DEgjeYswFwzf74NtPnnwgoTVc2rToDkrsjxUhHRS5nAF.tar.zst",
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import engine.WireCodec
import logic.Book
import logic.Contact
import logic.Search
import logic.VCard
import star.Fuzz
import star.Star

## Exercise the same pure modules the address book and its workers use.
target = Star.suite([parse_bytes, round_trip, batch_round_trip, search_narrows, book_order, selection_after_delete])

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

## The sort produces every original row exactly once under the same key.
## Adding then deleting another row leaves that ordered book intact.
book_order = Fuzz.target_with({
	name: "book-order",
	generator: Fuzz.list(Fuzz.str, 32),
	test: |names| {
		cards = names.map(card_for)
		book = Book.from_contacts(cards)
		rows = book.sorted()
		by_id = rows.sort_by(|row| row.id).map(|row| row.contact)
		keys = rows.map(|row| Book.sort_key(row.id, row.contact))
		ordered = List.map2(keys.drop_last(1), keys.drop_first(1), |a, b| a.order_relative_to(b) != After).all(|ok| ok)
		restored = book.add(card_for("Last Addition")).remove(book.next_id()).sorted() == rows
		if (by_id == cards and ordered and restored) Fuzz.keep else crash "Book rows were lost, duplicated, reordered or changed."
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "ties", revision: "1", make: || ["Alma Ruiz", "Alice Zheng", "Alma Ruiz", "Arden Brooks"] })],
})

## Generate a valid contact with the supplied text in its name and note.
card_for : Str -> Contact
card_for = |name| Contact.validate({ ..Contact.blank, name: "Card ${name}", company: "Juniper Press", city: "Lisbon", note: "Note ${name}" }) ?? crash "The generated name is required."

## Keep generated text within the control characters accepted by vCard.
vcard_text : Str -> Str
vcard_text = |text| Str.from_utf8(text.to_utf8().keep_if(|b| b == '\n' or b == '\t' or (b >= 32 and b != 127))) ?? ""

## Lookup preserves a living selection and clears a deleted or unknown key.
selection_after_delete = Fuzz.target_with({
	name: "selection-after-delete",
	generator: Fuzz.map2(Fuzz.list(Fuzz.str, 24), Fuzz.u64, |names, index| { names, index }),
	test: |{ names, index }| {
		book = Book.from_contacts(names.map(card_for))
		key = index % (names.len() + 1)
		selection = Picked(key)
		held = book.table()
		want = if (held.contains(key)) selection else Nobody
		removed = book.remove(key).table()
		if Book.selection_after(held, selection) != want or Book.selection_after(removed, selection) != Nobody or Book.selection_after(held, Nobody) != Nobody {
			crash "Selection after deletion did not follow the stable contact key."
		}
		Fuzz.keep
	},
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "removed", revision: "1", make: || { names: ["Ada Bell", "David Barnett"], index: 1 } }),
		Fuzz.example({ name: "empty", revision: "1", make: || { names: [], index: 0 } }),
	],
})
