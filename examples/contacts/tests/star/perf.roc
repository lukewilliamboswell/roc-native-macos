## Measure parser, search, worker transport and sorting growth.
## See correctness.roc for invariants over generated contacts.
app [target] {
	engine: "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.10.0/engine-DEgjeYswFwzf74NtPnnwgoTVc2rToDkrsjxUhHRS5nAF.tar.zst",
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import engine.Engine exposing [Table]
import engine.WireCodec
import logic.Book
import logic.Cards
import logic.Contact
import logic.Search
import logic.VCard
import star.Bench
import star.Star

## Setup runs outside measurement. Filtering visits every contact to count
## the matches, and sorting starts with a table in keyed, unordered form.
target = Star.suite([
	Bench.workload({
		name: "open contact card",
		cases: [1, 2, 4, 8, 16, 32, 64],
		setup: open_cards,
		run: |cards| cards.step(Open(64)),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "vCard parse",
		cases: [1024, 4096, 16384, 65536, 262144, 1048576],
		setup: vcard_bytes,
		run: VCard.parse,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "contact search",
		cases: [250, 500, 1000, 2000, 4000, 8000, 16000],
		setup: sample,
		run: filter,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "contact batch round trip",
		cases: [250, 500, 1000, 2000, 4000, 8000, 16000],
		setup: |count| Contact.Batch.of(sample(count)),
		run: wire_round_trip,
		max_growth: Linear,
	}),
	Bench.in_place({
		name: "apply 1 change",
		cases: [250, 500, 1000, 2000, 4000, 8000, 16000],
		setup: selected_keys,
		update: |picked| Book.apply_change(picked, 0, Removed),
		max_growth: Logarithmic,
	}),
	Bench.workload({
		name: "select all shown",
		cases: [250, 500, 1000, 2000, 4000, 8000, 16000],
		setup: |count| Book.from_contacts(sample(count)).table(),
		run: |contacts| Book.select_all_shown(contacts, "LISBON"),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "sectioned",
		cases: [250, 500, 1000, 2000, 4000, 8000, 16000],
		setup: |count| Book.from_contacts(sample(count)).sorted().map(|row| Book.sort_key(row.id, row.contact)),
		run: Book.sectioned,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "book sort",
		cases: [250, 500, 1000, 2000, 4000, 8000, 16000],
		setup: |count| Book.from_contacts(sample(count)),
		run: Book.sorted,
		max_growth: NLogN,
	}),
	Bench.workload({
		name: "sorted by company",
		cases: [250, 500, 1000, 2000, 4000, 8000, 16000],
		setup: sort_sample,
		run: |book| book.sorted_by({ column: Company, direction: Ascending }),
		max_growth: NLogN,
	}),
	Bench.workload({
		name: "sorted by city",
		cases: [250, 500, 1000, 2000, 4000, 8000, 16000],
		setup: sort_sample,
		run: |book| book.sorted_by({ column: City, direction: Descending }),
		max_growth: NLogN,
	}),
])

## Achieve the exact target size with a line between complete cards.
vcard_bytes : U64 -> List(U8)
vcard_bytes = |size| {
	card = VCard.render(sample(1))
	cards = List.repeat(card, size // card.len()).fold([], |out, bytes| out.concat(bytes))
	cards.concat(List.repeat('\n', size - cards.len()))
}

## Make a mixed directory with duplicate name parts and searchable fields.
sample : U64 -> List(Contact)
sample = |count|
	(0.U64).until(count).map(
		|index|
			Contact.validate({
				..Contact.blank,
				name: "Alma ${index.to_str()} Ruiz ${((index * 307) % count).to_str()}",
				company: "Juniper Press",
				city: if (index % 2 == 0) "Lisbon" else "Dublin",
				note: "Workshop schedule arrives on Friday.",
			}) ?? crash "The sample name is required.",
	).collect()

## Fill a selection table so the measured removal updates an existing key.
selected_keys : U64 -> Book.Selection
selected_keys = |count| {
	rows = (0.U64).until(count).map(|key| { key, row: {} }).collect()
	Table.from_list(rows) ?? crash "Sample selection IDs repeat."
}

expect [250, 16000].all(
	|count| {
		changed = Book.apply_change(selected_keys(count), 0, Removed)
		contacts = Book.from_contacts(sample(count)).table()
		selected = Book.select_all_shown(contacts, "LISBON")
		changed.len() == count - 1 and !changed.contains(0) and changed.contains(count - 1)
			and selected.len() == count // 2 and selected.contains(0) and !selected.contains(1)
	},
)

## Mix primary values independently of the stable keys, with repeated
## companies and cities to exercise the tie break as the directory grows.
sort_sample : U64 -> Book
sort_sample = |count|
	Book.from_contacts(
		(0.U64).until(count).map(
			|index| {
				company = (index * 307) % (count // 3)
				city = (index * 193) % (count // 5)
				Contact.validate({ ..Contact.blank, name: "Alma Ruiz", company: "Company ${company.to_str()}", city: "City ${city.to_str()}" }) ?? crash "The sample name is required."
			},
		).collect(),
	)

expect [250, 16000].all(
	|count| {
		book = sort_sample(count)
		book.sorted_by({ column: Company, direction: Ascending }).len() == count
			and book.sorted_by({ column: City, direction: Descending }).len() == count
	},
)

## Exercise the same ASCII-folded predicate used by the app's table.
filter : List(Contact) -> List(Contact)
filter = |contacts| contacts.keep_if(Search.matcher("LISBON"))

## The parser cases span the intended byte sizes and keep all the cards.
expect [1024, 4096, 16384, 65536, 262144, 1048576].all(
	|size| {
		bytes = vcard_bytes(size)
		cards = VCard.parse(bytes) ?? []
		bytes.len() == size and cards.len() == size // VCard.render(sample(1)).len()
	},
)

## The smallest and largest sort and search cases visit the full input.
expect [250, 16000].all(
	|count| {
		contacts = sample(count)
		filter(contacts).len() == count // 2 and Book.from_contacts(contacts).sorted().len() == count
	},
)

## Measure encoding and decoding across the worker's wire representation.
wire_round_trip : Contact.Batch -> Try(List(Contact), WireCodec.Error)
wire_round_trip = |batch| WireCodec.decode(WireCodec.encode(batch)).map_ok(Contact.Batch.contacts)

## Both ends of the transport workload keep every contact and name part.
expect [250, 16000].all(
	|count| {
		cards = sample(count)
		wire_round_trip(Contact.Batch.of(cards)) == Ok(cards)
	},
)

## Populate the same list that the app uses. Measure inserting one more
## card after checking whether its key already has a window.
open_cards : U64 -> Cards
open_cards = |count| {
	ids : List(U64)
	ids = (0.U64).until(count).collect()
	ids.fold(Cards.empty, |cards, id| cards.step(Open(id)))
}

## All workload cases open a fresh window over the existing cards.
expect [1, 2, 4, 8, 16, 32, 64].all(
	|count| {
		cards = open_cards(count)
		opened = cards.step(Open(64))
		opened.keys() == cards.keys().append(Contact(64)) and opened.front() == Front(Contact(64))
	},
)
