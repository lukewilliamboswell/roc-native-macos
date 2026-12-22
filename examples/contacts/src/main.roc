## Browse, edit and exchange an address book. Start at main for the program,
## then read directory for the list, editor for the form and effect_sites
## for storage and worker jobs. The logic package holds the pure decisions.
app [grants, main] {
	logic: "../logic/main.roc",
	parser: "https://github.com/lukewilliamboswell/roc-parser/releases/download/6.0.0-rc.5/822J9njyNR1vgyX1KG4ck496dBx3AnLfvn2zHXn15Ksw.tar.zst",
	pf: platform "../../../platform/main.roc",
}

import logic.Book
import logic.Cards
import logic.Contact
import logic.Search
import logic.Tags
import logic.VCard
import pf.Engine exposing [Elem, File, Signal, State, Table]
import pf.Files
import pf.Grants
import pf.Ui
import pf.Worker
import Csv
import "../assets/contacts.vcf" as seed_vcard : List(U8)

## vCard and CSV work run in the app’s worker pool.
grants = Grants.use([Grants.workers])

## Import and export need workers. File selection and Save are user actions.
expect Grants.check(grants) == Ok({})

## Contacts keeps committed cards in a table. The view reads only the
## visible rows, and the selected keys drive the details and bulk actions.
## A form edits a draft. Workers read and write files while the page stays
## available to browse the book.
main : Engine.Program(_)
main = Engine.program_store({ storage_keys: ["contacts"] }, start, |_boot| view())
	.with_workers([import_book.registration(), export_book.registration(), export_csv.registration()])

## Each open window has a draft, with separate token typing and validation.
Editor : { title : Str, draft : Contact.Draft, tags : List(Str), typing : Str, name_error : Bool }

blank_editor : Editor
blank_editor = { title: "New Contact", draft: Contact.blank, tags: [], typing: "", name_error: Bool.False }

## Choose which format to build from the same address book.
Export : [VCardFile, CsvFile]

## Keep committed rows, draft text and effect queues in one app store.
## The header order lives beside search and selection, outside the table.
store = Engine.store(
	Contacts,
	{
		contacts: Engine.table(Table.empty({})),
		lines: Engine.table(Table.empty({})),
		next: Engine.cell(0.U64),
		search: Engine.cell(""),
		order: Engine.cell(Unsorted),
		selected: Engine.table(Table.empty({})),
		directory_open: Engine.cell(Bool.True),
		cards: Engine.cell(Cards.empty),
		drafts: Engine.table(Table.empty({})),
		raise_card: Engine.cell(Engine.outbox({})),
		importing: Engine.cell(Engine.outbox({})),
		import_busy: Engine.cell(Bool.False),
		exporting: Engine.cell(Engine.outbox({})),
		saving: Engine.cell(Engine.outbox({})),
		notice: Engine.cell(""),
	}.Engine.Cells,
)

# TODO(open-top-level)
## Views and handlers read and write the store through these references.
## Give every cell its type here. An empty list, outbox or tag leaves the
## type open, and Roc then builds the whole store again at each reference
## to `cells` instead of once at compile time.
cells : {
	contacts : Engine.Cell(_, Table(U64, Contact)),
	lines : Engine.Cell(_, Table(U64, Book.Line)),
	next : Engine.Cell(_, U64),
	search : Engine.Cell(_, Str),
	order : Engine.Cell(_, Ui.ColumnSort),
	selected : Engine.Cell(_, Book.Selection),
	directory_open : Engine.Cell(_, Bool),
	cards : Engine.Cell(_, Cards),
	drafts : Engine.Cell(_, Table(Str, Editor)),
	raise_card : Engine.Cell(_, Engine.Outbox(Str)),
	importing : Engine.Cell(_, Engine.Outbox(File)),
	import_busy : Engine.Cell(_, Bool),
	exporting : Engine.Cell(_, Engine.Outbox(Export)),
	saving : Engine.Cell(_, Engine.Outbox(File)),
	notice : Engine.Cell(_, Str),
}
cells = store.cells()

## A missing key seeds the book. An empty saved value means the user has
## removed every contact. A damaged saved value is surfaced on launch.
start : Engine.Boot -> Engine.Store(_, _)
start = |boot| {
	saved = match Engine.boot_storage(boot, "contacts") {
		Ok(text) => Book.from_storage(text)
		Err(_) => VCard.parse(seed_vcard).map_ok(Book.from_contacts).map_err(|_| InvalidStorage)
	}
	match saved {
		Ok(book) => store.with_initial(cells.contacts, book.table()).with_initial(cells.lines, Book.directory(book.table(), "", Book.default_order, Bool.False)).with_initial(cells.next, book.next_id()).with_initial(cells.selected, book.first_selection())
		Err(_) => store.with_initial(cells.notice, "Could not read the saved address book, so import a vCard backup.")
	}
}

# tag::contact-windows[]
## The store owns the open keys. Engine.each keeps a surviving card window
## mounted while other rows enter or leave.
view : () -> Elem(Engine.StoreRoot(_))
view = || {
	drafts = Engine.keyed_table(cells.drafts, |held| held ?? blank_editor)
	Ui.windows(
		[
			Engine.when(cells.directory_open.signal(), directory_window, Ui.empty),
			Engine.each(
				cells.cards.signal().map(|cards| Engine.Rows.distinct(cards.keys(), Cards.name)),
				|row| card_window(row.item(), drafts.select()),
			),
			Engine.on_post(cells.raise_card.signal(), |name| [Engine.command(Focus(name))], Engine.ignore({})),
		].concat(effect_sites(cells.contacts.signal())),
	)
}

## Close removes the row from the store so the host closes its window.
## Activation records the front card even when AppKit switched windows.
card_window : Signal(ctx, Cards.Key), Signal(ctx, Editor) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
card_window = |key, draft|
	Ui.window(
		{
			title: draft.map(|e| Title(e.title)),
			focus_name: Named(key.map(Cards.name)),
			close: Handle(Engine.handle_by(key, |card_key, _| close_editor(card_key))),
			on_activate: Handle(Engine.handle_by(key, |card_key, _| [cells.cards.update(|cards| cards.step(Activate(card_key)))])),
		},
		Ui.vstack({ padding: All(12), width: AtLeast(420) }, [editor(key, draft)]),
	)

# end::contact-windows[]

## The directory stays open while cards are being edited.
directory_window : () -> Elem(Engine.StoreRoot(_))
directory_window = ||
	Ui.window(
		{
			title: Engine.const(Title("Contacts")),
			close: Handle(Engine.handle_by(Engine.const({}), |_, _| [cells.directory_open.set(Bool.False)])),
		},
		directory_page(),
	)

## Lay out the search, table and preview while keeping file actions available.
directory_page : () -> Elem(Engine.StoreRoot(_))
directory_page = || {
	contacts = cells.contacts.signal()
	query = cells.search.signal()
	matches = contacts.map2(query, matched_count)
	shown = { contacts, selected: cells.selected.signal(), query }.Engine.Signal.map(
		|current| Book.shown(current.contacts, current.selected, current.query),
	)
	Ui.vstack(
		{ spacing: 12, align: Fill, padding: All(12), width: AtLeast(1020) },
		[
			Engine.state(0.U64, search_bar),
			Ui.hstack(
				{ spacing: 14, align: Fill, width: Fill, height: Fill },
				[
					directory(matches, query),
					card(shown),
				],
			),
			Ui.hstack(
				{ spacing: 8, align: Center },
				[
					Ui.drop_zone(
						{ on_drop: Engine.handle_by(cells.import_busy.signal(), receive), padding: Axes({ horizontal: 10, vertical: 6 }), width: Auto },
						Ui.text("Drop a vCard here", { style: Caption1, color: SecondaryLabel }),
					),
					Ui.file_button("Import…", { on_files: Engine.handle_by(cells.import_busy.signal(), receive), size: Small }),
					Ui.spacer(),
					Ui.button("Export vCard…", { on_press: Engine.handle(|_| request_export(VCardFile)), size: Small }),
					Ui.button("Export CSV…", { on_press: Engine.handle(|_| request_export(CsvFile)), size: Small }),
				],
			),
			Engine.when(cells.notice.signal().map(|text| !text.is_empty()), || Ui.text(cells.notice.signal(), { style: Caption1, overflow: Wrap, width: Fill }), || Ui.empty()),
			Ui.shortcut([Ui.command_key("n")], { on_key: new_contact() }),
		],
	)
}

## A search shortcut can run again even if the query has not changed.
## Keep the request counter local to the bar.
search_bar : Engine.State(ctx, U64) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
search_bar = |find| Ui.hstack(
	{ spacing: 12, align: Center },
	[
		Ui.text("Contacts", { style: Title2, weight: Semibold }),
		# tag::contact-search[]
		Ui.search_field(
			cells.search.signal(),
			{
				label: "Search contacts",
				focus_name: Named("search"),
				placeholder: "Name, company or city",
				on_input: Engine.handle(|typed| [cells.search.set(typed)]).also(refresh_directory()),
				width: Fill,
			},
		),
		# end::contact-search[]
		Ui.button("New Contact", { on_press: new_contact(), icon: Symbol("plus") }),
		Ui.shortcut([Ui.command_key("f")], { on_key: find.update(|n| n + 1) }),
		Engine.watch_changes(find.signal(), |_| [Engine.command(SelectText("search"))], Engine.ignore({})),
	],
)

## Read the new search, order and committed cards after their handler writes.
## Book.sectioned interleaves letters with people in a single windowed list.
## The opening order stays flat until someone explicitly sorts by Name.
directory_lines : () -> Signal(ctx, Table(U64, Book.Line))
	where [ctx.store : () -> Engine.Reach(ctx, _)]
directory_lines = || { contacts: cells.contacts.signal(), search: cells.search.signal(), order: cells.order.signal() }.Engine.Signal.map(
	|{ contacts, search, order }| {
		requested = directory_order(order)
		Book.directory(contacts, search, requested, order != Unsorted and requested.column == Name)
	},
)

refresh_directory : () -> Engine.HandlerOf(ctx, payload)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
refresh_directory = || Engine.handle_by(directory_lines(), |lines, _| [cells.lines.set(lines)])

## AppKit gives the table its visible range. Selection stays on the contact's key.
# tag::contact-directory[]
directory : Signal(Engine.StoreRoot(_), U64), Signal(Engine.StoreRoot(_), Str) -> Elem(Engine.StoreRoot(_))
directory = |matches, search| {
	order = cells.order.signal()
	people = Engine.keyed_table(
		cells.contacts,
		|held| match held {
			Ok(contact) => contact.draft()
			Err(_) => Contact.blank
		},
	)
	# tag::contact-selection[]
	selected = Engine.keyed_table(cells.selected, |held| if (held.is_ok()) Selected else Unselected)
	# end::contact-selection[]
	Ui.vstack(
		{ spacing: 6, align: Fill, width: Fixed(570), height: Fill },
		[
			Ui.text(matches.map2(cells.contacts.signal(), |count, rows| "${count.to_str()} of ${rows.len().to_str()}"), { style: Caption1, color: SecondaryLabel, design: MonospacedDigits }),
			Engine.when(
				matches.map(|count| count == 0),
				|| Ui.text(search.map(|text| if (text.trim().is_empty()) "No contacts yet" else "No contacts match “${text}”"), { style: Subheadline, color: SecondaryLabel, overflow: Wrap, width: Fill }),
				|| Ui.empty(),
			),
			Ui.table_list(
				{
					label: "Contacts",
					# New results start at the top. An edit or a new order keeps the place.
					filter: search,
					section_headers: Floating,
					width: Fill,
					opening_height: 405,
					# tag::contact-columns[]
					columns: Columns([
						{ key: "name", heading: "Name", width: 155, sort: Sortable },
						{ key: "company", heading: "Company", width: 125, sort: Sortable },
						{ key: "city", heading: "City", width: 95, sort: Sortable },
						{ key: "email", heading: "Email", width: 175 },
					]),
					column_order: Reorderable,
					# Save the user's column widths and order across launches.
					remember: Remember("contacts"),
					sort: order,
					on_sort: Handled(Engine.handle(|requested| [cells.order.set(requested)]).also(refresh_directory())),
					# end::contact-columns[]
					# tag::contact-range[]
					selection: Many({
						count: cells.selected.signal().map(|table| table.len()),
						# One event carries the keys of every row in a Shift-click.
						on_select_range: Engine.handle_by(
							cells.contacts.signal(),
							|contacts, change| [cells.selected.update(|table| Book.apply_range(table, contacts, change))],
						),
						on_select_all: Handled(Engine.handle_by(cells.contacts.signal().map2(search, |table, text| (table, text)), |(table, text), _| [cells.selected.set(Book.select_all_shown(table, text))])),
					}),
					# end::contact-range[]
					on_deselect: Handled(Engine.handle(|_| [cells.selected.set(Table.empty({}))])),
				},
				cells.lines,
				# Start with enough rows for the opening height and overscan.
				# AppKit adjusts the window as the user scrolls and resizes.
				{ query: Engine.const({}), plan, initial_rows: 64 },
				|key, line| row(selected.lift().select(), key, line, people.lift().select()),
			),
		],
	)
}

## Start in family-name order and show an arrow after a header is clicked.
directory_order : Ui.ColumnSort -> Book.Order
directory_order = |requested| match requested {
	Unsorted => Book.default_order
	Ascending(key) => { column: sort_column(key), direction: Ascending }
	Descending(key) => { column: sort_column(key), direction: Descending }
}

## Pair each sortable column key with its projection in Book.sort_key_by.
sort_column : Str -> Book.Column
sort_column = |key| match key {
	"name" => Name
	"company" => Company
	"city" => City
	_ => crash "Unknown Contacts sort column: ${key}"
}

## Ties retain insertion order, so the window follows Book.directory exactly.
plan : {} -> Engine.QueryPlan(U64, Book.Line, U64)
plan = |_| { keep: |_, _| Bool.True, sort: |_, _| 0 }

# end::contact-directory[]

## Count the matches for the summary without creating any row views.
matched_count : Table(U64, Contact), Str -> U64
matched_count = |table, query| {
	needle = query.trim()
	if needle.is_empty() {
		return table.len()
	}
	keep = Search.matcher(needle)
	table.fold(0.U64, |n, _, contact| if (keep(contact)) n + 1 else n)
}

## A letter has one child spanning all the columns. A person has one
## child per column, in declaration order even after the user moves one.
row : Signal(r, Ui.RowSelection), Signal(r, U64), State(r, Book.Line), Signal(r, Contact.Draft) -> Elem(r)
	where [r.store : () -> Engine.Reach(r, _)]
row = |selected, key, line, contact| {
	kind = line.signal().map(
		|entry| match entry {
			Letter(_) => SectionHeader
			Person(_) => Item
		},
	)
	item = kind.map(|value| value == Item)
	Ui.row(
		{
			kind,
			selected,
			on_select: Engine.handle_by(key, change_selection),
			on_activate: Handled(
				Engine.handle_by(
					{ id: key, contacts: cells.contacts.signal(), cards: cells.cards.signal() }.Engine.Signal,
					|{ id, contacts, cards }, _|
						edit_contact(cards, contacts.get(id).map_ok(|value| Shown({ id, contact: value })) ?? Nobody),
				),
			),
		},
		[
			Ui.text(
				line.signal().map2(
					contact,
					|entry, card_value| match entry {
						Letter(letter) => letter
						Person(_) => card_value.name
					},
				),
				{ style: Headline },
			),
			Engine.when(item, || Ui.text(contact.map(|c| c.company), { style: Caption1, color: SecondaryLabel, squeeze: Yield }), Ui.empty),
			Engine.when(item, || Ui.text(contact.map(|c| c.city), { style: Caption1, color: SecondaryLabel, squeeze: Yield }), Ui.empty),
			Engine.when(item, || Ui.text(contact.map(|c| c.email), { style: Caption1, color: SecondaryLabel, squeeze: Yield }), Ui.empty),
		],
	)
}

## Change a single key in the selection table for a click on its row.
change_selection : U64, Ui.SelectChange -> List(Engine.Write(_))
change_selection = |id, change| [cells.selected.update(|table| Book.apply_change(table, id, change))]

## Read a field when the card is present, including during a selection turn.
field : Book.Shown, (Contact -> Str) -> Str
field = |shown, read| match shown {
	Shown({ contact, .. }) => read(contact)
	_ => ""
}

## The preview always reads the committed selection from the shared table.
card : Signal(Engine.StoreRoot(_), Book.Shown) -> Elem(Engine.StoreRoot(_))
card = |shown|
	Ui.box(
		{ fill: TextBackground, padding: All(20), border: Line({ color: Separator, width: 1 }), radius: 12, width: Fill, height: Fill },
		Engine.when(
			shown.map(|s| s == Nobody),
			|| Ui.vstack(
				{ spacing: 8, align: Center, width: Fill },
				[
					Ui.image("person.crop.circle", { style: LargeTitle, scale: Large, color: TertiaryLabel }),
					Ui.text("No contact selected", { style: Headline, color: SecondaryLabel }),
				],
			),
			|| Engine.when(
				shown.map(
					|state| match state {
						Several(_) => Bool.True
						_ => Bool.False
					},
				),
				|| selection_summary(shown),
				|| detail(shown),
			),
		),
	)

## Show the committed card and expose actions for the selected key.
detail : Signal(Engine.StoreRoot(_), Book.Shown) -> Elem(Engine.StoreRoot(_))
detail = |shown|
	Ui.vstack(
		{ spacing: 11, align: Fill, width: Fill },
		[
			Ui.hstack(
				{ spacing: 10, align: Center },
				[
					Ui.image("person.crop.circle.fill", { style: LargeTitle, scale: Large, color: Accent }),
					Ui.text(shown.map(|s| field(s, |c| c.name)), { style: Title1, weight: Semibold, width: Fill, overflow: Wrap }),
				],
			),
			tag_chips(shown),
			Ui.divider(),
			detail_line("building.2", "Company", shown.map(|s| field(s, |c| c.company))),
			detail_line("envelope", "Email", shown.map(|s| field(s, |c| c.email))),
			detail_line("phone", "Phone", shown.map(|s| field(s, |c| c.phone))),
			detail_line("mappin.and.ellipse", "City", shown.map(|s| field(s, |c| c.city))),
			detail_line("note.text", "Note", shown.map(|s| field(s, |c| c.note))),
			Ui.spacer(),
			Ui.hstack(
				{ spacing: 8 },
				[
					Ui.button("Edit", { on_press: Engine.handle_by(cells.cards.signal().map2(shown, |cards, selection| (cards, selection)), |(cards, selection), _| edit_contact(cards, selection)) }),
					delete_button(),
				],
			),
		],
	)

## Multiple cards share a selection count and a single Delete action.
selection_summary : Signal(Engine.StoreRoot(_), Book.Shown) -> Elem(Engine.StoreRoot(_))
selection_summary = |shown| Ui.vstack(
	{ spacing: 11, align: Fill, width: Fill },
	[
		Ui.text(
			shown.map(
				|state| match state {
					Several(count) => "${count.to_str()} contacts selected"
					_ => ""
				},
			),
			{ style: Title2, weight: Semibold },
		),
		Ui.spacer(),
		delete_button(),
	],
)

## Read the current search as well as the selected keys before deleting.
delete_button : () -> Elem(Engine.StoreRoot(_))
delete_button = || {
	at = { contacts: cells.contacts.signal(), selected: cells.selected.signal(), search: cells.search.signal() }.Engine.Signal
	Ui.button("Delete", { on_press: Engine.handle_by(at, |{ contacts, selected, search }, _| delete_contacts(Book.selected_ids_shown(contacts, selected, search))).also(refresh_directory()) })
}

# tag::contact-tags[]
## Each category takes only its natural width. A narrow card gives the
## remaining tags another line, in the same reading order.
tag_chips : Signal(Engine.StoreRoot(_), Book.Shown) -> Elem(Engine.StoreRoot(_))
tag_chips = |shown| {
	tags = shown.map(
		|selection| match selection {
			Shown({ contact, .. }) => contact.tags
			_ => []
		},
	)
	Engine.when(
		tags.map(|items| !items.is_empty()),
		|| Ui.wrap(
			{ spacing_x: 6, spacing_y: 6 },
			[
				Engine.each(
					tags.map(Engine.Rows.by_position),
					|tag|
						Ui.box(
							{ fill: ControlBackground, radius: 10, padding: Axes({ horizontal: 10, vertical: 4 }) },
							Ui.text(tag.item(), { style: Caption1, weight: Medium }),
						),
				),
			],
		),
		|| Ui.empty(),
	)
}

# end::contact-tags[]

## The symbol identifies the field when the value alone is ambiguous.
## The portrait and the search field already have a name beside or on them.
detail_line : Str, Str, Signal(ctx, Str) -> Elem(ctx)
detail_line = |symbol, label, value|
	Engine.when(
		value.map(|text| !text.is_empty()),
		|| Ui.hstack({ spacing: 9 }, [Ui.image(symbol, { description: Described(label), color: SecondaryLabel }), Ui.text(value, { overflow: Wrap, width: Fill })]),
		|| Ui.empty(),
	)

# tag::contact-editor[]
## Submit the same draft from the Save button or Return.
editor : Signal(ctx, Cards.Key), Signal(ctx, Editor) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
editor = |key, editing| {
	draft = editing.map(|e| e.draft)
	at = { key, next: cells.next.signal(), editing }.Signal.map(|value| value)
	Ui.form(
		{ on_submit: Engine.handle_by(at, |{ key: current, next, editing: value }, _| save_contact(current, next, value)).also(refresh_directory()), spacing: 7, align: Fill, width: Fill },
		[
			Ui.text(key.map(|current| if (current == Blank) "New Contact" else "Edit Contact"), { style: Title2, weight: Semibold }),
			# tag::contact-form[]
			Ui.form_grid(
				{ columns: [Trailing, Fill], width: Fill },
				[
					edit_field(key, "Name", draft.map(|d| d.name), |d, text| { ..d, name: text }),
					Engine.when(editing.map(|e| e.name_error), || Ui.form_row([Ui.text("Enter a name.", { style: Caption1, color: Red })]), || Ui.empty()),
					edit_field(key, "Company", draft.map(|d| d.company), |d, text| { ..d, company: text }),
					edit_field(key, "Email", draft.map(|d| d.email), |d, text| { ..d, email: text }),
					edit_field(key, "Phone", draft.map(|d| d.phone), |d, text| { ..d, phone: text }),
					Ui.form_row([
						Ui.text("City", { style: Caption1, color: SecondaryLabel }),
						Ui.combo_box(
							draft.map(|d| d.city),
							{
								label: "City",
								suggestions: Engine.const(["Amsterdam", "Berlin", "Cambridge", "Dublin", "Edinburgh", "Helsinki", "Kyoto", "Lisbon", "Melbourne", "Montreal", "Oslo", "Paris", "Portland", "Toronto", "Vancouver", "Vienna", "Zurich"]),
								on_input: edit_value(key, |d, text| { ..d, city: text }),
								width: Fill,
							},
						),
					]),
					Ui.form_row([tag_editor(key, editing)]),
					Ui.form_row([
						Ui.vstack(
							{ spacing: 2, align: Fill, width: Fill },
							[
								Ui.text("Note", { style: Caption1, color: SecondaryLabel }),
								Ui.text_area(draft.map(|d| d.note), { label: "Contact notes", on_input: edit_value(key, |d, text| { ..d, note: text }), width: Fill, height: Fixed(65) }),
							],
						),
					]),
				],
			),
			# end::contact-form[]
			Ui.hstack(
				{ spacing: 8, width: Fill },
				[
					Ui.spacer(),
					Engine.when(
						key.map(|current| current != Blank),
						|| Ui.button(
							"Delete",
							{
								on_press: Engine.handle_by(
									key,
									|current, _| match current {
										Contact(id) => delete_contacts([id])
										Blank => []
									},
								).also(refresh_directory()),
							},
						),
						Ui.empty,
					),
					Ui.button("Cancel", { on_press: Engine.handle_by(key, |current, _| close_editor(current)) }),
					Ui.submit_button("Save", {}),
				],
			),
		],
	)
}

# end::contact-editor[]

## The editor holds imported categories exactly as read until the
## user changes the tags. Saving an unrelated edit keeps their spelling.
# tag::contact-tag-editor[]
tag_editor : Signal(ctx, Cards.Key), Signal(ctx, Editor) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
tag_editor = |key, editing| {
	known = cells.contacts.signal().map(|table| table.fold([], |tags, _, contact| tags.concat(contact.tags)))
	Ui.token_field(
		editing.map(|e| e.tags),
		{
			label: "Tags",
			label_placement: Leading,
			width: Fill,
			on_change: Engine.handle_by(key, |current, asked| [update_editor(current, |e| { ..e, tags: Tags.accepted(asked), typing: "" })]),
			completions: Completing({
				matches: known.map2(editing.map(|e| e.typing), Tags.matching),
				on_typing: Engine.handle_by(key, |current, text| [update_editor(current, |e| { ..e, typing: text })]),
			}),
		},
	)
}

# end::contact-tag-editor[]

## Give each draft field a label and update only that field on input.
edit_field : Signal(ctx, Cards.Key), Str, Signal(ctx, Str), (Contact.Draft, Str -> Contact.Draft) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
edit_field = |key, label, value, change|
	Ui.form_row([
		Ui.text(Engine.const(label), { style: Caption1, color: SecondaryLabel }),
		Ui.text_field(value, { label: Engine.const(label), placeholder: label, bezel: Rounded, on_input: edit_value(key, change), width: Fill }),
	])

## Normalize pasted CRLF or CR and discard control characters that vCard
## text cannot store. Escapes preserve literal backslashes and newlines.
edit_value : Signal(ctx, Cards.Key), (Contact.Draft, Str -> Contact.Draft) -> Engine.Handler(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
edit_value = |key, change| Engine.handle_by(
	key,
	|current, text| {
		clean = text.replace_each("\r\n", "\n").replace_each("\r", "\n")
		kept = Str.from_utf8(clean.to_utf8().keep_if(|b| (b >= 32 and b != 127) or b == '\n' or b == '\t')) ?? ""
		[update_editor(current, |e| { ..e, draft: change(e.draft, kept) })]
	},
)

## A field event writes one editor's draft.
update_editor : Cards.Key, (Editor -> Editor) -> Engine.Write(_)
update_editor = |key, change| cells.drafts.update(|table| table.update(Cards.name(key), change))

## Open the single blank card, or raise it with its draft intact.
new_contact : () -> Engine.HandlerOf(ctx, payload)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
new_contact = || Engine.handle_by(cells.cards.signal(), |cards, _| open_editor(cards, Blank, blank_editor))

## Copy the committed values only when the card first opens.
edit_contact : Cards, Book.Shown -> List(Engine.Write(_))
edit_contact = |cards, shown| match shown {
	Shown({ id, contact }) => open_editor(cards, Contact(id), { ..blank_editor, title: contact.name, draft: contact.draft(), tags: contact.tags })
	_ => []
}

open_editor : Cards, Cards.Key, Editor -> List(Engine.Write(_))
open_editor = |cards, key, draft| {
	name = Cards.name(key)
	if cards.keys().contains(key) {
		[cells.raise_card.update(|box| box.post(name))]
	} else {
		action = match key {
			Blank => New
			Contact(id) => Open(id)
		}
		[cells.cards.set(cards.step(action)), cells.drafts.update(|table| table.insert(name, draft))]
	}
}

## Discard the draft and its validation message when its window closes.
close_editor : Cards.Key -> List(Engine.Write(_))
close_editor = |key| [
	cells.cards.update(|cards| cards.step(Close(key))),
	cells.drafts.update(|table| table.remove(Cards.name(key))),
]

## Validate first, then allocate a key on create or update the existing key.
save_contact : Cards.Key, U64, Editor -> List(Engine.Write(_))
save_contact = |key, next, { draft, tags, .. }| match Contact.validate(draft) {
	Err(MissingName) => [update_editor(key, |value| { ..value, name_error: Bool.True })]
	Ok(contact) => match key {
		Blank => close_editor(key).concat([
			cells.contacts.update(|table| table.insert(next, contact.with_tags(tags))),
			cells.next.set(next + 1),
			cells.selected.set(Book.select_one(next)),
		])
		Contact(id) => close_editor(key).concat([cells.contacts.update(|table| table.update(id, |prior| contact.with_prior_metadata(prior).with_tags(tags))), cells.selected.set(Book.select_one(id))])
	}
}

## Remove the contacts, their selection and any open cards in one turn.
delete_contacts : List(U64) -> List(Engine.Write(_))
delete_contacts = |ids| [
	cells.contacts.update(|table| ids.fold(table, |remaining, id| remaining.remove(id))),
	cells.selected.update(|table| ids.fold(table, |remaining, id| remaining.remove(id))),
	cells.cards.update(|cards| ids.fold(cards, |remaining, id| remaining.step(Delete(id)))),
	cells.drafts.update(|table| ids.fold(table, |remaining, id| remaining.remove(Cards.name(Contact(id))))),
]

## Only a committed table change saves storage. Keep the effect sites
## mounted even when the directory closes ahead of an editor.
# tag::contact-worker-sites[]
effect_sites : Signal(Engine.StoreRoot(_), Table(U64, Contact)) -> List(Elem(Engine.StoreRoot(_)))
effect_sites = |contacts| [
	Engine.watch_changes(contacts.map2(cells.next.signal(), Book.to_storage), |text| [Engine.command(Engine.storage_set(Local, { key: "contacts", value: text }))], Engine.ignore({})),
	Engine.on_post(
		cells.importing.signal(),
		|file| [import_book.ask(file)],
		Engine.react_by(cells.next.signal(), |next, _, answer| imported(next, answer)).also(
			# A failed import changes no contact, so the directory stays as it is.
			Engine.react_by(directory_lines(), |lines, _, answer| if (answer.is_ok()) [cells.lines.set(lines)] else []),
		),
	),
	Engine.on_post_by(
		cells.exporting.signal(),
		contacts,
		|table, kind| match kind {
			VCardFile => [export_book.ask(export_cards(table)).map_err(|_| "The contacts could not be exported as vCard.")]
			CsvFile => [export_csv.ask(export_cards(table)).map_err(|_| "The contacts could not be exported as CSV.")]
		},
		Engine.react(|_, answer| exported(answer)),
	),
	Engine.on_post(cells.saving.signal(), |file| [Engine.command(File.save(file, {}))], Engine.ignore({})),
]

# end::contact-worker-sites[]

## Keep file errors distinct so the page can offer the right next action.
ImportError : [InvalidUtf8, EmptyFile, NoValidCards, FileTooLarge, Unreadable]

## Read the File in a worker, after checking the byte bound. A parse error
## returns no cards. The page never holds a partial import.
# tag::contact-import[]
import_book : Worker.Task(File, Contact.Batch, ImportError)
import_book = Worker.task({ name: "contacts/import-vcard", run!: read_book! })

## Bound the file before reading and translate parser errors for the page.
read_book! : File => Try(Contact.Batch, ImportError)
read_book! = |file| {
	if file.size() > 268_435_456 {
		return Err(FileTooLarge)
	}
	bytes = file.contents!() ? |_| Unreadable
	VCard.parse(bytes).map_ok(Contact.Batch.of).map_err(
		|error| match error {
			InvalidUtf8 => InvalidUtf8
			EmptyInput => EmptyFile
			MalformedVCard(_) => NoValidCards
		},
	)
}

# end::contact-import[]

## Send one picked or dropped file at a time to the import worker.
receive : Bool, Engine.Received -> List(Engine.Write(_))
receive = |busy, { files, refused }|
	if busy {
		[cells.notice.set("Wait for the current import to finish.")]
	} else if refused > 0 {
		[cells.notice.set("Could not import the file, so choose a readable vCard no larger than 256 MiB.")]
	} else {
		match files {
			[file] => [cells.importing.update(|box| box.post(file)), cells.import_busy.set(Bool.True), cells.notice.set("Importing vCard…")]
			[] => []
			_ => [cells.notice.set("Could not import multiple files at once, so choose one vCard.")]
		}
	}

## Append a successful batch using the next key when the worker answers.
imported : U64, Try(Contact.Batch, Worker.Error(ImportError)) -> List(Engine.Write(_))
imported = |next, answer| [cells.import_busy.set(Bool.False)].concat(
	match answer {
		Ok(batch) => {
			contacts = batch.contacts()
			[
				cells.contacts.update(|table| Book.append_rows(table, next, contacts)),
				cells.next.set(next + contacts.len()),
				cells.notice.set("Imported ${contacts.len().to_str()} contacts."),
			]
		}
		Err(error) => [cells.notice.set(import_problem(error))]
	},
)

## Turn each import failure into a sentence shown beside the file controls.
import_problem : Worker.Error(ImportError) -> Str
import_problem = |error| match error {
	Failed(InvalidUtf8) => "Could not import the file because it is not UTF-8."
	Failed(EmptyFile) => "Could not import the empty file, so choose a vCard with contacts."
	Failed(NoValidCards) => "Could not import the incomplete or invalid vCard 3.0 file."
	Failed(FileTooLarge) => "Could not import the file because it exceeds the 256 MiB limit."
	_ => "Could not import the file, so check that it is readable and try again."
}

## The worker builds a file and returns its handle for the page's Save
## panel. The same path still supports the CSV example.
export_book : Worker.Task(Contact.Batch, File, [TooLarge])
export_book = Worker.task({ name: "contacts/export-vcard", run!: build_book! })

## Write vCard chunks to a bounded file builder on the worker thread.
build_book! : Contact.Batch => Try(File, [TooLarge])
build_book! = |batch| {
	out = Files.build!({ name: "contacts.vcf", mime: Mime("text/vcard") })
	contacts = batch.contacts()
	var $at = 0.U64
	while $at < contacts.len() {
		chunk = contacts.sublist({ start: $at, len: export_batch_size.min(contacts.len() - $at) })
		out.append!(VCard.render(chunk))?
		$at = $at + chunk.len()
	}
	Ok(out.finish!())
}

## Pack the committed table so export includes cards outside the query.
export_cards : Table(U64, Contact) -> Contact.Batch
export_cards = |table| Contact.Batch.of(table.fold([], |all, _, contact| all.append(contact)))

## Choose the three columns shared with the CSV header.
csv_rows : List(Contact) -> List(List(Str))
csv_rows = |contacts| contacts.map(|contact| [contact.name, contact.email, contact.city])

## Register the CSV encoder as a separate worker task.
export_csv : Worker.Task(Contact.Batch, File, [CannotEncode, TooLarge])
export_csv = Worker.task({ name: "contacts/export-csv", run!: build_csv! })

## Write the CSV header once and append rows in bounded chunks.
build_csv! : Contact.Batch => Try(File, [CannotEncode, TooLarge])
build_csv! = |batch| {
	out = Files.build!({ name: "contacts.csv", mime: Mime("text/csv") })
	header = Csv.encode([["Name", "Email", "City"]])?
	out.append!(header)?
	contacts = batch.contacts()
	var $at = 0.U64
	while $at < contacts.len() {
		chunk = contacts.sublist({ start: $at, len: export_batch_size.min(contacts.len() - $at) })
		bytes = Csv.encode(csv_rows(chunk))?
		out.append!(bytes)?
		$at = $at + chunk.len()
	}
	Ok(out.finish!())
}

## Bound the number of cards encoded at once. The builder checks the
## output byte limit as each chunk is appended.
export_batch_size : U64
export_batch_size = 256

## Queue the chosen format and show that the export is in progress.
request_export : Export -> List(Engine.Write(_))
request_export = |kind| [cells.exporting.update(|box| box.post(kind)), cells.notice.set("Preparing export…")]

## Hand a built file to the page's save queue or show the build failure.
exported : Try(File, Str) -> List(Engine.Write(_))
exported = |answer| match answer {
	Ok(file) => [cells.saving.update(|box| box.post(file)), cells.notice.set("Prepared ${file.name()}.")]
	Err(message) => [cells.notice.set(message)]
}

## The bundled directory has 200 contacts with unique email addresses.
expect {
	contacts = VCard.parse(seed_vcard)?
	contacts.len() == 200 and contacts.fold(Set.empty(), |seen, contact| seen.insert(contact.email)).len() == contacts.len()
}
