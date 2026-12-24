## Manage independent card windows over one address book. A key identifies
## a committed contact, or the single blank editor used to create one.
Cards := {
	open : List(Cards.Key),
	front : Cards.Front,
}.{
	Key : [Contact(U64), Blank]
	Front : [NoCard, Front(Key)]
	Action : [Open(U64), Close(Key), Activate(Key), Leave, New, Delete(U64)]

	is_eq : Cards, Cards -> Bool
	is_eq = |Cards.(left), Cards.(right)| left == right

	to_hash : Cards, Hasher -> Hasher
	to_hash = |Cards.(state), hasher| state.to_hash(hasher)

	empty : Cards
	empty = { open: [], front: NoCard }

	## Keep declaration order so activation leaves the mounted rows in place.
	keys : Cards -> List(Key)
	keys = |Cards.({ open, .. })| open

	## The card in front, or none while the directory is. A card remains available
	## at the front when another card closes.
	front : Cards -> Front
	front = |Cards.({ front: current, .. })| current

	## Use the same stable name for the repeat key and the window reference.
	name : Key -> Str
	name = |key| match key {
		Contact(id) => "contact-${id.to_str()}"
		Blank => "new-contact"
	}

	## What Print… prints: the card in front, or the list. The sheet of a new contact
	## covers the list, and nothing can be printed over it.
	for_print : Cards -> [Card(U64), People, Nothing]
	for_print = |cards| match front(cards) {
		Front(Contact(id)) => Card(id)
		_ => if (keys(cards).contains(Blank)) Nothing else People
	}

	step : Cards, Action -> Cards
	step = |cards, action| match action {
		Open(id) => bring_forward(cards, Contact(id))
		New => bring_forward(cards, Blank)
		Close(key) => remove(cards, key)
		Delete(id) => remove(cards, Contact(id))
		Activate(key) if (keys(cards).contains(key)) => { open: keys(cards), front: Front(key) }
		Activate(_) => cards
		Leave => { open: keys(cards), front: NoCard }
	}

	bring_forward : Cards, Key -> Cards
	bring_forward = |cards, key| {
		open = keys(cards)
		{ open: if (open.contains(key)) open else open.append(key), front: Front(key) }
	}

	remove : Cards, Key -> Cards
	remove = |cards, key| {
		open = keys(cards).drop_if(|item| item == key)
		if front(cards) == Front(key) {
			{ open, front: open.last().map_ok(|key_at_front| Front(key_at_front)) ?? NoCard }
		} else {
			{ open, front: front(cards) }
		}
	}
}

## Reopening an existing contact moves it to the front without a duplicate.
expect {
	cards = Cards.empty.step(Open(7)).step(Open(4)).step(Open(7))
	cards.keys() == [Contact(7), Contact(4)] and cards.front() == Front(Contact(7))
}

## Closing the front selects a surviving card. Deleting that contact closes
## its card, and a late activation for it has no effect.
expect {
	cards = Cards.empty.step(Open(7)).step(New).step(Close(Blank))
	closed = cards.step(Delete(7)).step(Activate(Contact(7)))
	cards.front() == Front(Contact(7)) and closed.keys().is_empty() and closed.front() == NoCard
}

## Print… follows the window in front.
expect {
	cards = Cards.empty.step(Open(7))
	Cards.empty.for_print() == People
		and cards.for_print() == Card(7)
		and cards.step(Leave).for_print() == People
		and cards.step(Leave).step(New).for_print() == Nothing
		and cards.step(New).step(Activate(Contact(7))).for_print() == Card(7)
}
