## Keep contacts and selection under stable keys and serialize the local book.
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

	## A section heading occupies a row in the same stream as the people.
	Line : [Letter(Str), Person(U64)]

	## Use the first Unicode scalar of the same folded family name as the
	## directory sort. Missing family names form their own contiguous group.
	family_initial : SortKey -> Str
	family_initial = |key| {
		match key.primary.first() {
			Err(_) => "No family name"
			Ok(c) if c >= 'a' and c <= 'z' => Str.from_utf8_lossy([c - 32])
			Ok(c) => {
				width = if (c < 128) 1 else if (c < 224) 2 else if (c < 240) 3 else 4
				Str.from_utf8_lossy(key.primary.take_first(width))
			}
		}
	}

	## Pass the matching contacts in ascending or descending family-name
	## order. The first person in each run supplies its heading.
	sectioned : List(SortKey) -> List(Line)
	sectioned = |rows| {
		var $lines = List.with_capacity(rows.len() + 26)
		var $last = ""
		for row in rows {
			letter = Book.family_initial(row)
			if letter != $last {
				$lines = $lines.append(Letter(letter))
				$last = letter
			}
			$lines = $lines.append(Person(row.id))
		}
		$lines
	}

	## The directory holds only keys and headings. The committed cards stay
	## in their own table for search, selection, editing, storage and export.
	directory : Table(U64, Contact), Str, Order, Bool -> Table(U64, Line)
	directory = |contacts, search, order, grouped| {
		keep = Search.matcher(search.trim())
		keys = contacts.fold(
			List.with_capacity(contacts.len()),
			|all, id, contact| if (keep(contact)) all.append(Book.sort_key_by(order, id, contact)) else all,
		).sort_by(|key| key)
		lines = if (grouped) Book.sectioned(keys) else keys.map(|key| Person(key.id))
		# Preserve the contact keys for the keyed selection. Give each
		# heading a key the book does not use, even after a sparse import.
		var $candidate = contacts.len()
		var $entries = List.with_capacity(lines.len())
		for row in lines {
			key = match row {
				Person(id) => id
				Letter(_) => {
					while contacts.contains($candidate) {
						$candidate = $candidate + 1
					}
					$candidate = $candidate + 1
					$candidate - 1
				}
			}
			$entries = $entries.append({ key, row })
		}
		Table.from_list($entries) ?? crash "Directory keys repeat."
	}

	## Create a new book with no contacts and the first available key.
	empty : () -> Book
	empty = || Book.{ table: Table.empty({}), next: 0 }

	## Selection persists by key through filtering and sorting.
	Selection : Table(U64, {})

	SelectChange : [Replaced, Added, Removed]

	## The detail pane describes the selected contacts that match the search.
	Shown : [Nobody, Shown(Row), Several(U64)]

	## Apply the typed row event. Keyed changes preserve the table's history.
	apply_change : Selection, U64, SelectChange -> Selection
	apply_change = |selected, id, change| match change {
		Replaced => Book.select_one(id)
		Added => selected.insert(id, {})
		Removed => selected.remove(id)
	}

	## Apply a gesture over several rows. A section heading has a key that no
	## contact uses, so it never joins.
	apply_range : Selection, Table(U64, Contact), [Replaced(List(U64)), Changed({ added : List(U64), removed : List(U64) })] -> Selection
	apply_range = |selected, contacts, change| match change {
		Replaced(keys) => Book.select_keys(keys.keep_if(|id| contacts.contains(id)))
		Changed({ added, removed }) => {
			new = added.keep_if(|id| contacts.contains(id) and !selected.contains(id))
			# A few keys are written one by one. From about a quarter of the
			# selection it costs less to build the table again in one pass.
			if (new.len() + removed.len()) * 4 < selected.len() {
				new.fold(removed.fold(selected, |kept, id| kept.remove(id)), |kept, id| kept.insert(id, {}))
			} else {
				gone = Book.select_keys(removed)
				held = selected.to_list().map(|{ key, .. }| key)
				Book.select_keys((if (removed.is_empty()) held else held.drop_if(|id| gone.contains(id))).concat(new))
			}
		}
	}

	select_keys : List(U64) -> Selection
	select_keys = |keys| Table.from_list(keys.map(|key| { key, row: {} })) ?? crash "Selected contact IDs repeat."

	select_one : U64 -> Selection
	select_one = |id| Table.empty({}).insert(id, {})

	## Select every matching key independently of the list's mounted window.
	select_all_shown : Table(U64, Contact), Str -> Selection
	select_all_shown = |contacts, search| {
		keep = Search.matcher(search.trim())
		Book.select_keys(contacts.fold([], |all, key, contact| if (keep(contact)) all.append(key) else all))
	}

	## Browse only the matching selection while retaining other selected keys.
	shown : Table(U64, Contact), Selection, Str -> Shown
	shown = |contacts, selected, search| {
		# Every selected key belongs to the book. Without a filter, the table
		# count gives the summary directly, even for a large selection.
		if search.trim().is_empty() and selected.len() > 1 {
			return Several(selected.len())
		}
		fold_shown(
			contacts,
			selected,
			search,
			Nobody,
			|shown_so_far, id, contact| match shown_so_far {
				Nobody => Shown({ id, contact })
				Shown(_) => Several(2)
				Several(count) => Several(count + 1)
			},
		)
	}

	## Delete only the selected keys that the current search lets the user see.
	selected_ids_shown : Table(U64, Contact), Selection, Str -> List(U64)
	selected_ids_shown = |contacts, selected, search| fold_shown(contacts, selected, search, [], |keys, id, _| keys.append(id))

	fold_shown : Table(U64, Contact), Selection, Str, a, (a, U64, Contact -> a) -> a
	fold_shown = |contacts, selected, search, initial, step| {
		keep = Search.matcher(search.trim())
		selected.fold(
			initial,
			|found, id, _| match contacts.get(id) {
				Ok(contact) if keep(contact) => step(found, id, contact)
				_ => found
			},
		)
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
			Ok(entry) => Book.select_one(entry.key)
			Err(_) => Table.empty({})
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
		var $rows = held.fold(List.with_capacity(held.len() + contacts.len()), |all, key, row| all.append({ key, row }))
		var $key = next
		for row in contacts {
			$rows = $rows.append({ key: $key, row })
			$key = $key + 1
		}
		Table.from_list($rows) ?? crash "Contact IDs repeat."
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
	## The text is held as bytes because a sort compares each key many times.
	SortKey := { primary : List(U8), given : List(U8), id : U64, direction : Direction }.{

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
	compare_keys = |a, b| match compare_bytes(a.primary, b.primary) {
		Same => match compare_bytes(a.given, b.given) {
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
		SortKey.{ primary: primary.to_utf8(), given: given.to_utf8(), id, direction }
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
		(keys, cards) = held.fold(
			("", ""),
			|(ids, entries), id, contact| {
				separated = if (ids.is_empty()) ids else ids.concat(",")
				(separated.concat(id.to_str()), VCard.append_card(entries, contact))
			},
		)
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

## The opening selection agrees with the table order after a deletion.
expect {
	contacts = ["Paul Allen", "Amy Zimmer", "Anne Allen", "Paul Allen"].keep_oks(|name| Contact.validate({ ..Contact.blank, name }))
	book = Book.from_contacts(contacts).remove(2)
	selected = book.first_selection()
	selected.len() == 1 and selected.contains(0) and Book.empty().first_selection().len() == 0
}

## Filtering can hide a selection. Only matching keys enter a bulk delete.
expect {
	contacts = ["Ada Bell", "Lin Park", "Zoe Bell"].keep_oks(|name| Contact.validate({ ..Contact.blank, name }))
	table = Book.from_contacts(contacts).table()
	all = Book.select_all_shown(table, "")
	bells = Book.select_all_shown(table, " BELL ")
	Book.shown(table, all, "Bell") == Several(2)
		and Book.shown(table, bells, "Park") == Nobody
		and Book.selected_ids_shown(table, all, "Bell").sort_by(|id| id) == [0, 2]
		and bells.len() == 2 and bells.contains(0) and bells.contains(2)
}

## Preserve repeated family initials and the complete leading Unicode scalar.
expect {
	cards = ["Ada Bell", "Bea brown", "Lin 林", "Zoe Éta"].keep_oks(|name| Contact.validate({ ..Contact.blank, name }))
	rows = Book.from_contacts(cards).sorted()
	match Book.sectioned(rows.map(|row| Book.sort_key(row.id, row.contact))) {
		[Letter("B"), Person(a), Person(b), Letter("É"), Person(c), Letter("林"), Person(d)] => [a, b, c, d] == rows.map(|row| row.id)
		_ => Bool.False
	}
}

expect Book.sectioned([]) == []

## A heading must not borrow a hidden contact’s key, even after a deletion.
expect {
	cards = ["Ada Bell", "Bea Brown", "Lin Park", "Zoe Young"].keep_oks(|name| Contact.validate({ ..Contact.blank, name }))
	book = Book.from_contacts(cards).remove(1)
	lines = Book.directory(book.table(), "Park", Book.default_order, Bool.True)
	lines.len() == 2 and lines.get(2) == Ok(Person(2))
		and !lines.contains(0) and !lines.contains(3)
		and lines.fold(Bool.False, |found, _, row| found or row == Letter("P"))
		and Book.directory(book.table(), "no matches", Book.default_order, Bool.True).len() == 0
}

## A control character pasted into a field or a tag must not make the saved
## book unreadable at the next launch.
expect {
	pasted = "a\u(0001)\u(0008)b\u(007F)"
	contact = Contact.validate({ name: pasted, company: pasted, email: pasted, phone: pasted, city: pasted, note: pasted })?.with_tags([pasted])
	table = Book.from_contacts([contact]).table()
	Book.from_storage(Book.to_storage(table, 2)).map_ok(|book| book.table().fold([], |all, _, held| all.append(held))) == Ok([contact])
}
