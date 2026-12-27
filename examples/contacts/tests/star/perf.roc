## Measure how parsing and reading rows grow.
## See correctness.roc for invariants over generated contacts.
app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Book
import logic.Cards
import logic.Contact
import logic.VCard
import star.Bench
import star.Star

## Setup runs outside measurement. SQLite searches and sorts the book, so only
## what the jobs do in Roc is here.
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
		name: "rows to contacts",
		cases: [250, 500, 1000, 2000, 4000, 8000, 16000],
		setup: |count| rows(count).map(read_back),
		run: |cells| cells.keep_oks(Book.from_cells),
		max_growth: Linear,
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

## A query reads `Book.columns`, and not the last two, which only sort the book.
read_back = |row| Book.to_cells(row).take_first(9)

rows : U64 -> List(Book.Row)
rows = |count| sample(count).map_with_index(|contact, id| { id, contact })

## Both ends of the rows workload keep every contact.
expect [250, 16000].all(|count| rows(count).map(read_back).keep_oks(Book.from_cells) == rows(count))

## The parser cases span the intended byte sizes and keep all the cards.
expect [1024, 4096, 16384, 65536, 262144, 1048576].all(
	|size| {
		bytes = vcard_bytes(size)
		cards = VCard.parse(bytes) ?? []
		bytes.len() == size and cards.len() == size // VCard.render(sample(1)).len()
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
