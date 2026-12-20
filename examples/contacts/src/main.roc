# Use roc-parser's CSV encoder from the release tested with this app.
app [grants, main] {
	parser: "https://github.com/lukewilliamboswell/roc-parser/releases/download/6.0.0-rc.5/822J9njyNR1vgyX1KG4ck496dBx3AnLfvn2zHXn15Ksw.tar.zst",
	pf: platform "../../../platform/main.roc",
}

import pf.Engine exposing [Elem, File, Signal, State, Table]
import pf.Grants
import pf.Files
import pf.Worker
import Csv
import pf.Ui

grants = Grants.use([Grants.workers])

## Browse 10,000 generated contacts in a virtualized `Ui.table_list`.
## The search field filters the list's query. Selecting a row shows that
## contact in the detail pane.
main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store.with_initial(cells.contacts, generated(contact_count)), |_boot| view()).with_workers([export_csv.registration()])

contact_count : U64
contact_count = 10000

Contact : { name : Str, email : Str, city : Str, search : Str }

store = Engine.store(
	Contacts,
	{
		contacts: Engine.table(Table.empty({})),
		search: Engine.cell(""),
		selected: Engine.cell(Nobody),
		exporting: Engine.cell(Engine.outbox({})),
		saving: Engine.cell(Engine.outbox({})),
		notice: Engine.cell(""),
	}.Engine.Cells,
)

cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	contacts = cells.contacts.signal()
	shown = contacts.map2(cells.selected.signal(), picked)
	Ui.vstack(
		{ spacing: 12, align: Fill, padding: All(6), width: AtLeast(700) },
		[
			Ui.hstack(
				{ spacing: 10, align: Center },
				[
					Ui.text("Contacts", { style: Title2, weight: Semibold }),
					# tag::contact-search[]
					Ui.search_field(
						cells.search.signal(),
						{
							label: "Search contacts",
							placeholder: "Search names and cities",
							on_input: Engine.handle(|query| [cells.search.set(query)]),
							width: Fill,
						},
					),
					# end::contact-search[]
					Ui.text(contacts.map2(cells.search.signal(), matching), { style: Caption1, color: SecondaryLabel, design: MonospacedDigits }),
					Ui.button("Export CSV…", { on_press: Engine.handle(|_| [cells.exporting.update(|box| box.post(Export)), cells.notice.set("Preparing contacts.csv…")]) }),
				],
			),
			Engine.on_post_by(cells.exporting.signal(), contacts, |table, _| [export_csv.ask(csv_rows(table))], Engine.react(|_, answer| exported(answer))),
			Engine.on_post(cells.saving.signal(), |file| [Engine.command(File.save(file, {}))], Engine.ignore({})),
			Engine.when(cells.notice.signal().map(|value| !value.is_empty()), || Ui.text(cells.notice.signal(), { style: Caption1 }), || Ui.empty()),
			Ui.hstack(
				{ spacing: 16, align: Fill, width: Fill, height: Fill },
				[
					# AppKit creates views for rows near the visible area.
					Ui.table_list({ width: Fixed(300), opening_height: 400 }, cells.contacts, { query: cells.search.signal(), plan }, |key, contact| row(key, contact)),

					Ui.box(
						{ fill: TextBackground, padding: All(24), border: Line({ color: Separator, width: 1 }), radius: 14, width: Fill, height: Fill },
						Engine.when(
							shown.map(|s| s == Nobody),
							|| Ui.vstack(
								{ spacing: 6, align: Center, width: Fill },
								[
									Ui.image("person.crop.circle", { style: LargeTitle, scale: Large, color: TertiaryLabel }),
									Ui.text("Select a contact", { style: Headline, color: SecondaryLabel }),
								],
							),
							|| Ui.vstack(
								{ spacing: 10, align: Leading, width: Fill },
								[
									Ui.image("person.crop.circle.fill", { style: LargeTitle, scale: Large, color: Accent }),
									Ui.text(shown.map(|s| field(s, |c| c.name)), { style: Title1, weight: Semibold }),
									Ui.divider(),
									line("envelope", shown.map(|s| field(s, |c| c.email))),
									line("mappin.and.ellipse", shown.map(|s| field(s, |c| c.city))),
								],
							),
						),
					),
				],
			),
		],
	)
}

## Take the complete table when the user requests it, independent of the
## current search. Only plain values cross to the worker.
csv_rows : Table(U64, Contact) -> List(List(Str))
csv_rows = |table| table.fold([["Name", "Email", "City"]], |rows, _, contact| rows.append([contact.name, contact.email, contact.city]))

export_csv : Worker.Task(List(List(Str)), File, [CannotEncode, TooLarge])
export_csv = Worker.task({ name: "contacts/export-csv", run!: build_csv! })

build_csv! : List(List(Str)) => Try(File, [CannotEncode, TooLarge])
build_csv! = |rows| {
	bytes = Csv.encode(rows)?
	out = Files.build!({ name: "contacts.csv", mime: Mime("text/csv") })
	out.append!(bytes)?
	Ok(out.finish!())
}

exported : Try(File, _) -> List(Engine.Write(_))
exported = |answer|
	match answer {
		Ok(file) => [cells.saving.update(|box| box.post(file)), cells.notice.set("Prepared contacts.csv.")]
		Err(_) => [cells.notice.set("The contacts could not be exported.")]
	}

## Keep the header even for an empty address book and let CSV quote the data.
expect csv_rows(generated(0)) == [["Name", "Email", "City"]]
expect Csv.encode(csv_rows(generated(1))) == Ok("Name,Email,City\r\nAda A. Lovelace,ada.lovelace0@example.com,Amsterdam\r\n".to_utf8())

## One detail line: a symbol and its text.
line : Str, Signal(ctx, Str) -> Elem(ctx)
line = |symbol, value| Ui.hstack({ spacing: 8 }, [Ui.image(symbol, { color: SecondaryLabel }), Ui.text(value, { color: Label, overflow: Wrap, width: Fill })])

## One row: selecting it selects this contact.
row : Signal(r, U64), State(r, Contact) -> Elem(r)
	where [r.store : () -> Engine.Reach(r, _)]
row = |key, contact|
	Ui.row(
		{ on_select: Engine.handle_by(key, |id, _| [cells.selected.set(Picked(id))]), spacing: 10, padding: Axes({ horizontal: 6, vertical: 5 }) },
		[
			Ui.image("person.crop.circle.fill", { style: Title2, color: SecondaryLabel }),
			Ui.vstack(
				{ spacing: 1 },
				[
					Ui.text(contact.signal().map(|c| c.name), { style: Headline }),
					Ui.text(contact.signal().map(|c| "${c.email} · ${c.city}"), { style: Caption1, color: SecondaryLabel, squeeze: Yield }),
				],
			),
		],
	)

## The contact the selection names, while it is in the table.
Shown : [Nobody, Shown(Contact)]

picked : Table(U64, Contact), [Nobody, Picked(U64)] -> Shown
picked = |table, selected|
	match selected {
		Nobody => Nobody
		Picked(id) =>
			match table.get(id) {
				Ok(contact) => Shown(contact)
				Err(_) => Nobody
			}
	}

## One field of the shown contact, or nothing.
field : Shown, (Contact -> Str) -> Str
field = |shown, read|
	match shown {
		Shown(contact) => read(contact)
		Nobody => ""
	}

## Match against the combined name and city, ignoring ASCII case.
## Keep matches in ID order.
plan : Str -> Engine.QueryPlan(U64, Contact, U64)
plan = |query| {
	needle = lower(query.trim())
	{ keep: |_, contact| contact.search.contains(needle), sort: |key, _| key }
}

matching : Table(U64, Contact), Str -> Str
matching = |table, query| {
	needle = lower(query.trim())
	count = table.fold(0.U64, |n, _, contact| if (contact.search.contains(needle)) n + 1 else n)
	"${count.to_str()} of ${table.len().to_str()}"
}

## ASCII lower case.
lower : Str -> Str
lower = |text| Str.from_utf8(text.to_utf8().map(|b| if (b >= 65 and b <= 90) b + 32 else b)) ?? text

firsts : List(Str)
firsts = ["Ada", "Alan", "Barbara", "Claude", "Dennis", "Edsger", "Frances", "Grace", "Hedy", "Ivan", "Joan", "Ken", "Leslie", "Margaret", "Niklaus", "Ole", "Peter", "Radia", "Robin", "Shafi", "Tony", "Ursula", "Vint", "Whitfield", "Xavier", "Yukihiro", "Zuse"]

lasts : List(Str)
lasts = ["Lovelace", "Turing", "Liskov", "Shannon", "Ritchie", "Dijkstra", "Allen", "Hopper", "Lamarr", "Sutherland", "Clarke", "Thompson", "Lamport", "Hamilton", "Wirth", "Dahl", "Naur", "Perlman", "Milner", "Goldwasser", "Hoare", "Franklin", "Cerf", "Diffie", "Leroy", "Matsumoto", "Knuth", "Backus", "McCarthy", "Kay"]

cities : List(Str)
cities = ["Amsterdam", "Berlin", "Cambridge", "Dublin", "Edinburgh", "Helsinki", "Kyoto", "Lisbon", "Melbourne", "Oslo", "Paris", "Toronto", "Zurich"]

initials : List(Str)
initials = ["A", "B", "C", "D", "E", "F", "G", "H", "J", "K", "L", "M", "N", "P", "R", "S", "T", "W"]

## `count` contacts, a pure function of their ids.
generated : U64 -> Table(U64, Contact)
generated = |count| {
	var $table = Table.empty({})
	for id in 0..<count {
		$table = $table.insert(id, contact_of(id))
	}
	$table
}

contact_of : U64 -> Contact
contact_of = |id| {
	pick = |names, n| names.get(n % names.len()) ?? ""
	first = pick(firsts, id)
	last = pick(lasts, id // firsts.len())
	initial = pick(initials, id // (firsts.len() * lasts.len()))
	city = pick(cities, id // 7)
	name = "${first} ${initial}. ${last}"
	{ name, email: "${lower(first)}.${lower(last)}${id.to_str()}@example.com", city, search: lower("${name} ${city}") }
}

## Search normalizes ASCII case.
expect lower("Ada LOVELACE") == "ada lovelace"

## Generated IDs give reproducible contact names.
expect contact_of(28).name == "Alan A. Turing"

## Show both the number of matches and the table size.
expect matching(generated(30), "ada") == "2 of 30"

## The selected ID looks up the contact for the detail pane.
expect field(picked(generated(30), Picked(28)), |c| c.name) == "Alan A. Turing"
