## Keep contacts under stable keys and serialize the local book.
## Read VCard for card encoding or src/main.roc's directory for the table.
import engine.Engine exposing [Table]
import Contact
import Search
import VCard

## The table holds committed cards under keys that stay stable through edits,
## filters and sorting, and the headings of the directory. A fresh card always
## advances the next key.
Book := { table : Table([Heading(Str), Contact(U64)], [Letter(Str), Person(Contact)]), next : U64 }.{

	## Pair a card with its stable key in the sorted view of the table.
	Row : { id : U64, contact : Contact }

	## A row of the directory: a person, or the heading over the people whose
	## family name starts with a letter. Each has its own kind of key.
	Line : [Letter(Str), Person(Contact)]

	LineKey : [Heading(Str), Contact(U64)]

	## What the directory shows: the matches of a search, in an order, and
	## with headings or without. `letters` are those of the people it shows,
	## so a heading goes when nobody is left under it.
	Query : { search : Str, order : Order, letters : List(Str) }

	## Use the first Unicode scalar of the same folded family name as the
	## directory sort. Missing family names form their own contiguous group.
	family_initial : Contact -> Str
	family_initial = |contact| {
		primary = searchable_name(contact.name_parts.family).to_utf8()
		match primary.first() {
			Err(_) => "No family name"
			Ok(c) if c >= 'a' and c <= 'z' => Str.from_utf8_lossy([c - 32])
			Ok(c) => {
				width = if (c < 128) 1 else if (c < 224) 2 else if (c < 240) 3 else 4
				Str.from_utf8_lossy(primary.take_first(width))
			}
		}
	}

	## The directory's row for a person, and its heading.
	lines_of : U64, Contact -> List({ key : LineKey, row : Line })
	lines_of = |id, contact| {
		letter = Book.family_initial(contact)
		[{ key: Contact(id), row: Person(contact) }, { key: Heading(letter), row: Letter(letter) }]
	}

	## Every person and every heading. A search, an order and the headings are
	## a query of this one table, so a person stays selected while a search
	## hides them. An edit leaves a heading without people, and the query
	## doesn't show it.
	Lines : Table(LineKey, Line)

	## The person of a key.
	person : Lines, U64 -> Try(Contact, [Missing])
	person = |lines, id| match lines.get(Contact(id)) {
		Ok(Person(contact)) => Ok(contact)
		_ => Err(Missing)
	}

	## Every person, without the headings.
	everyone : Lines -> List(Contact)
	everyone = |lines| lines.fold(
		List.with_capacity(lines.len()),
		|all, _, line| match line {
			Person(contact) => all.append(contact)
			Letter(_) => all
		},
	)

	## Put a person into the directory, and the heading if it lacks it.
	put_person : Lines, U64, Contact -> Lines
	put_person = |lines, id, contact| Book.lines_of(id, contact).fold(lines, |all, { key, row }| all.put(key, row))

	## Change the person of a key, who can come under another heading.
	edit_person : Lines, U64, (Contact -> Contact) -> Lines
	edit_person = |lines, id, change| Book.person(lines, id).map_ok(|contact| Book.put_person(lines, id, change(contact))) ?? lines

	remove_person : Lines, U64 -> Lines
	remove_person = |lines, id| lines.remove(Contact(id))

	## An import is one replacement of the table, which keeps all existing
	## keys, and the people who are selected stay selected. Building from a
	## single list keeps large imports from making a change record and copying
	## a shared table for each new row.
	append_people : Lines, U64, List(Contact) -> Lines
	append_people = |lines, next, contacts| {
		var $all = lines.fold(List.with_capacity(lines.len() + contacts.len() + Book.headings), |all, key, row| all.append({ key, row }))
		var $id = next
		for contact in contacts {
			$all = $all.append({ key: Contact($id), row: Person(contact) })
			$id = $id + 1
		}
		lines.replace_all(Book.with_headings($all) ?? crash "Contact IDs repeat.")
	}

	## Room for the headings of a directory, which has one for each letter.
	headings : U64
	headings = 32

	## A table of these rows, with the headings that its people still need.
	with_headings : List({ key : LineKey, row : Line }) -> Try(Lines, [DuplicateKey])
	with_headings = |rows| {
		(have, need) = rows.fold(
			(Set.empty(), Set.empty()),
			|(held, wanted), { row, .. }| match row {
				Letter(letter) => (held.insert(letter), wanted)
				Person(contact) => {
					letter = Book.family_initial(contact)
					(held, if (wanted.contains(letter)) wanted else wanted.insert(letter))
				}
			},
		)
		Table.from_list(need.to_list().drop_if(|letter| have.contains(letter)).fold(rows, |all, letter| all.append({ key: Heading(letter), row: Letter(letter) }))).map_err(|_| DuplicateKey)
	}

	is_heading : Line -> Bool
	is_heading = |line| match line {
		Letter(_) => Bool.True
		Person(_) => Bool.False
	}

	## The contacts among some keys of the directory.
	people : Iter(LineKey) -> List(U64)
	people = |keys| keys.fold(
		[],
		|ids, key| match key {
			Contact(id) => ids.append(id)
			Heading(_) => ids
		},
	)

	## How many of all the people match a search, and the letters of those in
	## order. `grouped` is whether the directory shows headings.
	Matches : { count : U64, total : U64, letters : List(Str) }

	matches : Lines, Str, Bool -> Matches
	matches = |lines, search, grouped| {
		keep = Search.matcher(search.trim())
		found = lines.fold(
			{ count: 0.U64, total: 0.U64, letters: Set.empty() },
			|{ count, total, letters }, _, line| match line {
				Person(contact) if keep(contact) => {
					letter = if (grouped) Book.family_initial(contact) else ""
					{ count: count + 1, total: total + 1, letters: if (!grouped or letters.contains(letter)) letters else letters.insert(letter) }
				}
				Person(_) => { count, total: total + 1, letters }
				Letter(_) => { count, total, letters }
			},
		)
		{ count: found.count, total: found.total, letters: found.letters.to_list().sort_with(|a, b| compare_bytes(a.to_utf8(), b.to_utf8())) }
	}

	## Show the matches in order, each heading before its people.
	plan : Query -> Engine.QueryPlan(LineKey, Line, SortKey)
	plan = |{ search, order, letters }| {
		keep = Search.matcher(search.trim())
		shown = Set.from_list(letters)
		grouped = !letters.is_empty()
		{
			keep: |_, line| match line {
				Letter(letter) => shown.contains(letter)
				Person(contact) => keep(contact)
			},
			sort: |key, line| match (key, line) {
				(Contact(id), Person(contact)) => {
					plain = Book.sort_key_by(order, id, contact)
					if (grouped) { ..plain, group: group_bytes(Book.family_initial(contact)) } else plain
				}
				(_, Letter(letter)) => SortKey.{ group: group_bytes(letter), heading: Bool.True, primary: [], given: [], id: 0, direction: order.direction }
				_ => crash "A heading has a person's key."
			},
		}
	}

	## Create a new book with no contacts and the first available key.
	empty : () -> Book
	empty = || Book.{ table: Table.empty({}), next: 0 }

	## The detail pane describes the selected contacts that match the search.
	Shown : [Nobody, Shown(Row), Several(U64)]

	## The first contact in the opening order of the directory.
	first : Book -> Try(U64, [NoContact])
	first = |book| {
		found = book.table.fold(
			[],
			|best, key, line| match (key, line) {
				(Contact(id), Person(contact)) => {
					order = Book.sort_key(id, contact)
					match best {
						[prev] if order.order_relative_to(prev.order) != Before => best
						_ => [{ key: id, order }]
					}
				}
				_ => best
			},
		)
		found.first().map_ok(|{ key, .. }| key).map_err(|_| NoContact)
	}

	## Assign an initial key per contact in the order they were received.
	from_contacts : List(Contact) -> Book
	from_contacts = |contacts| Book.{ table: Book.append_people(Table.empty({}), 0, contacts), next: contacts.len() }

	## Expose the committed table so the view can query it directly.
	table : Book -> Lines
	table = |book| book.table

	## Return the next available key, even if earlier keys have been deleted.
	next_id : Book -> U64
	next_id = |book| book.next

	## Insert a contact under the next key and advance it by one.
	add : Book, Contact -> Book
	add = |book, contact| Book.{ table: Book.put_person(book.table, book.next, contact), next: book.next + 1 }

	## Update the card at its existing key and preserve tags and an unchanged name.
	replace : Book, U64, Contact -> Book
	replace = |book, id, contact| Book.{ table: Book.edit_person(book.table, id, |prior| contact.with_prior_metadata(prior)), next: book.next }

	## Delete the card while reserving its key against reuse.
	remove : Book, U64 -> Book
	remove = |book, id| Book.{ table: Book.remove_person(book.table, id), next: book.next }

	## The directory supports name, company and city. Add a column's
	## text projection in sort_key_by when making another header sortable.
	Column : [Name, Company, City]

	Direction : [Ascending, Descending]

	Order : { column : Column, direction : Direction }

	## The opening order uses the same family and given parts the card exports.
	default_order : Order
	default_order = { column: Name, direction: Ascending }

	## Compare the letter if there are headings, with the heading first, then
	## folded text, then the given name when sorting by name, then the stable
	## ID. Descending reverses the whole order, including ties, but for the
	## heading. The text is held as bytes because a sort compares each key many
	## times.
	SortKey := { group : List(U8), heading : Bool, primary : List(U8), given : List(U8), id : U64, direction : Direction }.{

		is_eq : SortKey, SortKey -> Bool
		is_eq = |a, b| a.group == b.group and a.heading == b.heading and a.primary == b.primary and a.given == b.given and a.id == b.id and a.direction == b.direction

		order_relative_to : SortKey, SortKey -> [Before, Same, After]
		order_relative_to = |a, b| match (a.direction, b.direction) {
			(Ascending, Ascending) => compare_keys(a, b)
			(Descending, Descending) => compare_keys(b, a)
			(Ascending, Descending) => Before
			(Descending, Ascending) => After
		}
	}

	compare_keys : SortKey, SortKey -> [Before, Same, After]
	compare_keys = |a, b| match compare_bytes(a.group, b.group) {
		Same if a.heading != b.heading => if (a.heading == (a.direction == Ascending)) Before else After
		Same => match compare_bytes(a.primary, b.primary) {
			Same => match compare_bytes(a.given, b.given) {
				Same => a.id.order_relative_to(b.id)
				order => order
			}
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
		SortKey.{ group: [], heading: Bool.False, primary: primary.to_utf8(), given: given.to_utf8(), id, direction }
	}

	## Return the book in its opening order.
	sorted : Book -> List(Row)
	sorted = |book| book.sorted_by(Book.default_order)

	## Project each row once and sort the projected keys.
	sorted_by : Book, Order -> List(Row)
	sorted_by = |book, order|
		book.table
			.fold(
				[],
				|all, key, line| match (key, line) {
					(Contact(id), Person(contact)) => all.append({ key: Book.sort_key_by(order, id, contact), row: { id, contact } })
					_ => all
				},
			)
			.sort_by(|entry| entry.key)
			.map(|entry| entry.row)

	## The local snapshot stores its next key and the keys of the following
	## vCards in the same order. An empty book still has a next key.
	to_storage : Lines, U64 -> Str
	to_storage = |lines, next| {
		(keys, cards) = lines.fold(
			("", ""),
			|(ids, entries), key, line| match (key, line) {
				(Contact(id), Person(contact)) => {
					separated = if (ids.is_empty()) ids else ids.concat(",")
					(separated.concat(id.to_str()), VCard.append_card(entries, contact))
				}
				_ => (ids, entries)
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
		rows = Book.with_headings(List.map2(keys, cards, |id, contact| { key: Contact(id), row: Person(contact) })) ? |_| InvalidStorage
		Ok(Book.{ table: rows, next })
	}
}

## People without a family name come first, so their letter is no bytes.
group_bytes : Str -> List(U8)
group_bytes = |letter| if (letter == "No family name") [] else Search.fold_ascii(letter).to_utf8()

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
	Book.sorted(after) == Book.sorted(before) and after.next_id() == 2 and Book.person(after.add(ada).table(), 2) == Ok(ada)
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
		and Book.person(filled.table(), 3) == Ok(contact)
		and reopened_empty.sorted().is_empty()
		and Book.person(reopened_empty.add(contact).table(), 3) == Ok(contact)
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
	lines = Book.append_people(book.table(), book.next_id(), [contact, contact])
	Book.matches(lines, "", Bool.False).total == 3 and Book.person(lines, 0).is_err() and Book.person(lines, 1) == Ok(contact) and Book.person(lines, 3) == Ok(contact)
}

## An imported compound family name is ordered by the complete component.
expect {
	cards = VCard.parse("BEGIN:VCARD\nVERSION:3.0\nFN:Rene van der Harten\nN:van der Harten;Rene\nEND:VCARD\nBEGIN:VCARD\nVERSION:3.0\nFN:Lin Park\nEND:VCARD\n".to_utf8())?
	Book.from_contacts(cards).sorted().map(|row| row.contact.name) == ["Lin Park", "Rene van der Harten"]
}

## The opening selection agrees with the table order after a deletion.
expect {
	contacts = ["Paul Allen", "Amy Zimmer", "Anne Allen", "Paul Allen"].keep_oks(|name| Contact.validate({ ..Contact.blank, name }))
	Book.from_contacts(contacts).remove(2).first() == Ok(0) and Book.empty().first().is_err()
}

## The rows of the directory for a query, in its order.
shown_lines : Book.Lines, Str, Book.Order, Bool -> List(Str)
shown_lines = |contacts, search, order, grouped| {
	{ keep, sort } = Book.plan({ search, order, letters: Book.matches(contacts, search, grouped).letters })
	kept = contacts.to_list().keep_if(|{ key, row }| keep(key, row))
	kept.sort_by(|{ key, row }| sort(key, row)).map(
		|{ row, .. }| match row {
			Letter(letter) => letter
			Person(contact) => contact.name
		},
	)
}

## Each heading is before its people in both directions, repeated initials
## share one, and it is the complete leading Unicode scalar.
expect {
	cards = ["Lin 林", "Ada Bell", "Zoe Éta", "Bea brown", "Cher"].keep_oks(|name| Contact.validate({ ..Contact.blank, name }))
	contacts = Book.from_contacts(cards).table()
	down = shown_lines(contacts, "", Book.default_order, Bool.True)
	up = shown_lines(contacts, "", { column: Name, direction: Descending }, Bool.True)
	down == ["B", "Ada Bell", "Bea brown", "C", "Cher", "É", "Zoe Éta", "林", "Lin 林"]
		and up == ["林", "Lin 林", "É", "Zoe Éta", "C", "Cher", "B", "Bea brown", "Ada Bell"]
}

## A search shows the headings of its matches and no others, and none in an
## order without headings.
expect {
	cards = ["Ada Bell", "Lin Park", "Zoe Bell"].keep_oks(|name| Contact.validate({ ..Contact.blank, name }))
	contacts = Book.from_contacts(cards).table()
	shown_lines(contacts, "Park", Book.default_order, Bool.True) == ["P", "Lin Park"]
		and shown_lines(contacts, " BELL ", Book.default_order, Bool.False) == ["Ada Bell", "Zoe Bell"]
		and shown_lines(contacts, "no matches", Book.default_order, Bool.True).is_empty()
		and Book.matches(contacts, "bell", Bool.True) == { count: 2, total: 3, letters: ["B"] }
}

## A control character pasted into a field or a tag must not make the saved
## book unreadable at the next launch.
expect {
	pasted = "a\u(0001)\u(0008)b\u(007F)"
	contact = Contact.validate({ name: pasted, company: pasted, email: pasted, phone: pasted, city: pasted, note: pasted })?.with_tags([pasted])
	table = Book.from_contacts([contact]).table()
	Book.from_storage(Book.to_storage(table, 2)).map_ok(|book| Book.everyone(book.table())) == Ok([contact])
}
