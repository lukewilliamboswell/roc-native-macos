## Keep committed contacts under stable keys and serialize the local book.
## Read VCard for card encoding or src/main.roc's directory for the table.
import engine.Engine exposing [Table]
import Contact
import Search
import VCard

## The table holds committed cards under keys that stay stable through edits,
## filters and sorting. A fresh card always advances the next key.
Book := { table : Table(U64, Contact), next : U64 }.{

	## Pair a card with its stable key in the sorted view of the table.
	Row : { id : U64, contact : Contact }

	## Create a new book with no contacts and the first available key.
	empty : () -> Book
	empty = || Book.{ table: Table.empty({}), next: 0 }

	## Keep selection by stable key through edits. A deleted key clears it.
	Selection : [Nobody, Picked(U64)]

	selection_after : Table(U64, Contact), Selection -> Selection
	selection_after = |book, selected| match selected {
		Picked(id) if book.contains(id) => selected
		_ => Nobody
	}

	## Choose the first contact in the same order as the directory.
	first_selection : Book -> Selection
	first_selection = |book| {
		first = book.table.fold(
			Err({}),
			|best, key, contact| {
				order = Book.sort_key(key, contact)
				match best {
					Ok(prev) if order.order_relative_to(prev.order) != Before => best
					_ => Ok({ key, order })
				}
			},
		)
		match first {
			Ok(entry) => Picked(entry.key)
			Err(_) => Nobody
		}
	}

	## Assign an initial key per contact in the order they were received.
	from_contacts : List(Contact) -> Book
	from_contacts = |contacts| Book.{ table: Table.from_list(contacts.map_with_index(|row, key| { key, row })) ?? crash "Contact IDs repeat.", next: contacts.len() }

	## Expose the committed table so the view can query it directly.
	table : Book -> Table(U64, Contact)
	table = |book| book.table

	## Return the next available key, even if earlier keys have been deleted.
	next_id : Book -> U64
	next_id = |book| book.next

	## Insert a contact under the next key and advance it by one.
	add : Book, Contact -> Book
	add = |book, contact| Book.{ table: book.table.insert(book.next, contact), next: book.next + 1 }

	## Update the card at its existing key and preserve tags and an unchanged name.
	replace : Book, U64, Contact -> Book
	replace = |book, id, contact| Book.{ table: book.table.update(id, |prior| contact.with_prior_metadata(prior)), next: book.next }

	## Delete the card while reserving its key against reuse.
	remove : Book, U64 -> Book
	remove = |book, id| Book.{ table: book.table.remove(id), next: book.next }

	## An import is one replacement of the table, preserving all existing
	## keys. Building from a single list keeps large imports from making
	## a change record and copying a shared table for each new row.
	append_rows : Table(U64, Contact), U64, List(Contact) -> Table(U64, Contact)
	append_rows = |held, next, contacts| {
		rows = held.fold([], |all, key, row| all.append({ key, row }))
		added = contacts.map_with_index(|row, index| { key: next + index, row })
		Table.from_list(rows.concat(added)) ?? crash "Contact IDs repeat."
	}

	## The directory supports name, company and city. Add a column's
	## text projection in sort_key_by when making another header sortable.
	Column : [Name, Company, City]

	Direction : [Ascending, Descending]

	Order : { column : Column, direction : Direction }

	## The opening order uses the same family and given parts the card exports.
	default_order : Order
	default_order = { column: Name, direction: Ascending }

	## Compare folded text, then the given name when sorting by name, then
	## the stable ID. Descending reverses the whole order, including ties.
	SortKey := { primary : Str, given : Str, id : U64, direction : Direction }.{

		is_eq : SortKey, SortKey -> Bool
		is_eq = |a, b| a.primary == b.primary and a.given == b.given and a.id == b.id and a.direction == b.direction

		order_relative_to : SortKey, SortKey -> [Before, Same, After]
		order_relative_to = |a, b| match (a.direction, b.direction) {
			(Ascending, Ascending) => compare_keys(a, b)
			(Descending, Descending) => compare_keys(b, a)
			(Ascending, Descending) => Before
			(Descending, Ascending) => After
		}
	}

	compare_keys : SortKey, SortKey -> [Before, Same, After]
	compare_keys = |a, b| match compare_bytes(a.primary.to_utf8(), b.primary.to_utf8()) {
		Same => match compare_bytes(a.given.to_utf8(), b.given.to_utf8()) {
			Same => a.id.order_relative_to(b.id)
			order => order
		}
		order => order
	}

	## Project a contact and its key into the opening order.
	sort_key : U64, Contact -> SortKey
	sort_key = |id, contact| Book.sort_key_by(Book.default_order, id, contact)

	## Share these keys between the table's query plan and whole-book sorting.
	sort_key_by : Order, U64, Contact -> SortKey
	sort_key_by = |{ column, direction }, id, contact| {
		(primary, given) = match column {
			Name => {
				{ family, given: given_parts, .. } = contact.name_parts
				(searchable_name(family), searchable_name(given_parts))
			}
			Company => (Search.fold_ascii(contact.company), "")
			City => (Search.fold_ascii(contact.city), "")
		}
		SortKey.{ primary, given, id, direction }
	}

	## Return the book in its opening order.
	sorted : Book -> List(Row)
	sorted = |book| book.sorted_by(Book.default_order)

	## Project each row once and sort the projected keys.
	sorted_by : Book, Order -> List(Row)
	sorted_by = |book, order|
		book.table
			.fold([], |all, id, contact| all.append({ key: Book.sort_key_by(order, id, contact), row: { id, contact } }))
			.sort_by(|entry| entry.key)
			.map(|entry| entry.row)

	## The local snapshot stores its next key and the keys of the following
	## vCards in the same order. An empty book still has a next key.
	to_storage : Table(U64, Contact), U64 -> Str
	to_storage = |held, next| {
		(ids, entries) = held.fold(([], []), |(keys, cards), id, contact| (keys.append(id.to_str()), cards.append(VCard.render_card(contact))))
		keys = Str.join_with(ids, ",")
		cards = Str.join_with(entries, "")
		"Contacts 1\n${next.to_str()}\n${keys}\n${cards}"
	}

	## Check that every card has a distinct key below the next available key.
	from_storage : Str -> Try(Book, [InvalidStorage])
	from_storage = |text| {
		header = "Contacts 1\n"
		if !text.starts_with(header) {
			return Err(InvalidStorage)
		}
		{ before: next_text, after: payload } = text.drop_prefix(header).split_first("\n") ? |_| InvalidStorage
		next = U64.from_str(next_text) ? |_| InvalidStorage
		{ before: id_text, after: card_text } = payload.split_first("\n") ? |_| InvalidStorage
		ids = if (id_text.is_empty()) [] else id_text.split_on(",")
		keys = ids.keep_oks(U64.from_str)
		cards = if (card_text.is_empty()) [] else VCard.parse(card_text.to_utf8()) ? |_| InvalidStorage
		if keys.len() != ids.len() or keys.len() != cards.len() or keys.any(|key| key >= next) {
			return Err(InvalidStorage)
		}
		rows = Table.from_list(List.map2(keys, cards, |key, row| { key, row })) ? |_| InvalidStorage
		Ok(Book.{ table: rows, next })
	}
}

## Fold the values of a name component for case-insensitive sorting.
searchable_name : List(Str) -> Str
searchable_name = |parts| match parts {
	[] => ""
	[value] => Search.fold_ascii(value)
	_ => Search.fold_ascii(Str.join_with(parts, " "))
}

## Order folded UTF-8 byte strings lexicographically, shorter prefixes first.
compare_bytes : List(U8), List(U8) -> [Before, Same, After]
compare_bytes = |a, b| {
	var $at = 0.U64
	while $at < a.len().min(b.len()) {
		x = a.get($at) ?? 0
		y = b.get($at) ?? 0
		if x != y {
			return x.order_relative_to(y)
		}
		$at = $at + 1
	}
	a.len().order_relative_to(b.len())
}

## Order by family and given name while keeping distinct IDs for equal names.
expect {
	contacts = ["Paul Allen", "Amy Zimmer", "Anne Allen", "Paul Allen"].keep_oks(|name| Contact.validate({ ..Contact.blank, name }))
	Book.sorted(Book.from_contacts(contacts)).map(|row| row.id) == [2, 0, 3, 1]
}

## Deleting leaves the other cards intact and never reuses an ID.
expect {
	ada = Contact.validate({ ..Contact.blank, name: "Ada Bell" })?
	before = Book.empty().add(ada)
	after = before.add(ada).remove(1)
	Book.sorted(after) == Book.sorted(before) and after.next_id() == 2 and after.add(ada).table().get(2) == Ok(ada)
}

## Reopening after deletion keeps both the surviving key and the next
## key, including when a book is reopened with no rows.
expect {
	contact = Contact.validate({ ..Contact.blank, name: "René Bell", note: "Call after 4, please." })?
	book = Book.empty().add(contact).add(contact).add(contact).remove(0).remove(2)
	restored = Book.from_storage(Book.to_storage(book.table(), book.next_id()))?
	filled = restored.add(contact)
	empty = restored.remove(1)
	reopened_empty = Book.from_storage(Book.to_storage(empty.table(), empty.next_id()))?
	restored.sorted() == [{ id: 1, contact }]
		and restored.next_id() == 3
		and filled.table().get(3) == Ok(contact)
		and reopened_empty.sorted().is_empty()
		and reopened_empty.add(contact).table().get(3) == Ok(contact)
}

## A snapshot with mismatched, duplicate or out-of-range keys is invalid.
expect {
	card = "BEGIN:VCARD\nVERSION:3.0\nFN:Alma Ruiz\nN:Ruiz;Alma;;;\nEND:VCARD\n"
	["Contacts 1\n1\n1\n${card}", "Contacts 1\n3\n1,1\n${card}${card}", "Contacts 1\n3\n\n${card}"].all(
		|text| Book.from_storage(text).is_err(),
	)
}

## A bulk import preserves existing keys, including gaps left by deletes.
expect {
	contact = Contact.validate({ ..Contact.blank, name: "Ada Bell" })?
	book = Book.empty().add(contact).add(contact).remove(0)
	rows = Book.append_rows(book.table(), book.next_id(), [contact, contact])
	rows.len() == 3 and !rows.contains(0) and rows.get(1) == Ok(contact) and rows.get(3) == Ok(contact)
}

## An imported compound family name is ordered by the complete component.
expect {
	cards = VCard.parse("BEGIN:VCARD\nVERSION:3.0\nFN:Rene van der Harten\nN:van der Harten;Rene\nEND:VCARD\nBEGIN:VCARD\nVERSION:3.0\nFN:Lin Park\nEND:VCARD\n".to_utf8())?
	Book.from_contacts(cards).sorted().map(|row| row.contact.name) == ["Lin Park", "Rene van der Harten"]
}

## The opening selection agrees with the table order, including missing IDs.
expect {
	contacts = ["Paul Allen", "Amy Zimmer", "Anne Allen"].keep_oks(|name| Contact.validate({ ..Contact.blank, name }))
	book = Book.from_contacts(contacts).remove(2)
	book.first_selection() == Picked(0)
		and Book.empty().first_selection() == Nobody
		and Book.selection_after(book.table(), Picked(0)) == Picked(0)
		and Book.selection_after(book.table(), Picked(2)) == Nobody
}
