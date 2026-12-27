app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem]
import pf.Grants
import pf.Print
import pf.Ui

grants = Grants.use([Grants.print])

## Each button prints a document. The last text of the window is the latest answer.
main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store.sending([printing]), |_boot| view())

## What to print: the title and the document.
Order : { title : Str, document : Print.Document }

store = Engine.store(
	Printing,
	{
		orders: Engine.outbox_cell({}),
		answer: Engine.cell("Nothing asked"),
		has_card: Engine.cell(Bool.False),
		asked: Engine.cell(0.U64),
	}.Engine.Cells,
)

# TODO(open-top-level)
cells : {
	orders : Engine.OutboxCell(_, Order),
	answer : Engine.Cell(_, Str),
	has_card : Engine.Cell(_, Bool),
	asked : Engine.Cell(_, U64),
}
cells = store.cells()

# tag::print-sender[]
printing : Engine.StoreSender(_)
printing = cells.orders.sent_by(
	Engine.on_post(
		|{ title, document }| [Print.show(document, { title, orientation: Portrait })],
		Engine.react(
			|{ title, .. }, answer| match answer {
				Ok(Printed) => [cells.answer.set("Printed ${title}")]
				Ok(Canceled) => [cells.answer.set("Canceled ${title}")]
				Err(TooLarge) => [cells.answer.set("${title} is too long to print.")]
				Err(NotPrinted) => [cells.answer.set("macOS could not print ${title}.")]
				Err(why) => [cells.answer.set("${title} was not printed: ${Str.inspect(why)}")]
			},
		),
	),
)

# end::print-sender[]

# tag::print-card[]
card : Print.Document
card = Print.of([
	Heading("Ada Lovelace"),
	Text("Mathematician.\nWrites about the Analytical Engine."),
	Print.rows([{ heading: "What", cell: |(what, _)| what }, { heading: "Where", cell: |(_, place)| place, share: 2 }], [("Home", "London"), ("Work", "Marylebone")]),
])

# end::print-card[]

## Three hundred people take several pages, and their headings stand on each.
people : Print.Document
people = {
	columns : List(Print.Column(U64))
	columns = [{ heading: "Name", cell: |n| "Person ${n.to_str()}" }, { heading: "Number", cell: |n| n.to_str(), align: Trailing }]
	numbers : List(U64)
	numbers = List.repeat({}, 300).map_with_index(|_, index| index + 1)
	Print.of([Heading("People"), Print.rows(columns, numbers), PageBreak, Text("That was everyone.")])
}

## A row of 60 lines is taller than a page.
tall : Print.Document
tall = {
	lines = List.repeat({}, 60).map_with_index(|_, index| "line ${(index + 1).to_str()}")
	Print.of([Print.rows([{ heading: "Note", cell: |text| text }], [Str.join_with(lines, "\n"), "after"])])
}

nobody : List(Str)
nobody = []

orders : List(Order)
orders = [
	{ title: "Card", document: card },
	{ title: "People", document: people },
	{ title: "Tall", document: tall },
	{ title: "Nothing", document: Print.of([]) },
	{ title: "Nobody", document: Print.of([Print.rows([{ heading: "Name", cell: |name| name }], nobody)]) },
	{ title: "Word", document: Print.of([Print.rows([{ heading: "Word", cell: |text| text }, { heading: "Beside", cell: |_| "beside" }], [Str.repeat("abcdefghij", 40)]), Text("after")]) },
	{ title: "Hebrew", document: Print.of([Text("שלום עולם")]) },
	{ title: "Emoji", document: Print.of([Text("👩‍👩‍👧 family")]) },
	{ title: "Everything", document: Print.of([Text(Str.repeat("a", 300_000))]) },
]

view : () -> Elem(Engine.StoreRoot(_))
view = || Ui.vstack(
	{ spacing: 10, padding: All(12) },
	[
		Ui.menu_bar({ file: [Ui.menu_action({ title: "Print…", key: Key(Ui.command_key("p")), on_run: Engine.does([cells.orders.post({ title: "Card", document: card })]) })] }, []),
		Ui.vstack({}, orders.map(|order| Ui.button(Engine.const(order.title), { on_press: Engine.does([cells.orders.post(order)]) }))),
		Ui.button("Two at Once", { on_press: Engine.does([cells.orders.post({ title: "First", document: card }), cells.orders.post({ title: "Second", document: tall })]) }),
		Ui.button("Show Card", { on_press: Engine.handle(|_| [cells.has_card.update(|shown| !shown)]) }),
		Engine.when(cells.has_card.signal(), shown_card, || Ui.empty()),
		Ui.text(cells.answer.signal(), {}),
	],
)

## It asks by itself, so nobody gets the answer once it is gone.
shown_card : () -> Elem(Engine.StoreRoot(_))
shown_card = || Ui.vstack(
	{},
	[
		Ui.button("Print Wide", { on_press: Engine.handle(|_| [cells.asked.update(|n| n + 1), cells.has_card.set(Bool.True)]) }),
		Engine.watch_changes(
			cells.asked.signal(),
			|_| [Print.show(card, { title: "Wide", orientation: Landscape })],
			Engine.react(|_, answer| [cells.answer.set("Wide: ${Str.inspect(answer)}")]),
		),
	],
)
