## Browse, edit and exchange an address book. Start at main for the program,
## then read directory for the list, editor for the form and effect_sites
## for the jobs. The book is in SQLite: Shelf runs its statements, and the
## logic package holds the pure decisions.
app [grants, main] {
	logic: "../logic/main.roc",
	parser: "https://github.com/lukewilliamboswell/roc-parser/releases/download/8.0.0/QPjv6NUUjYwRwr35Xfj1pjfTLRMre7ZnWq2zyQpxs7M.tar.zst",
	pf: platform "../../../platform/main.roc",
}

import logic.Book
import logic.Cards
import logic.Contact
import logic.Desk
import logic.Tags
import pf.App
import pf.Engine exposing [Elem, File, Signal, Table]
import pf.Files
import pf.Grants
import pf.RowSet
import pf.Sqlite
import pf.Ui
import pf.Worker
import Shelf

## The book is a database of the app's own, which jobs in the worker pool use.
## A person gives the vCards to import, and says where to save an export.
grants = Grants.use([Grants.workers, Grants.sqlite, Grants.files])

expect Grants.check(grants) == Ok({})

## The committed cards stay in the database. The page holds the rows near those
## in sight and the card beside them, and `Desk` says what to ask for next.
## A form edits a draft. So the page stays quick however many people there are.
main : Engine.Program(_)
main = Engine.program_store({ storage_keys: ["book"] }, start, |_boot| view())
	.with_workers([Shelf.ask.registration(), Shelf.import_cards.registration(), Shelf.export_file.registration()])

## Each open window has a draft, with separate token typing and validation.
## An edit starts from the card as it was opened, which has the parts that the
## form does not show.
Editor : { title : Str, prior : [NoPrior, Prior(Contact)], draft : Contact.Draft, tags : List(Str), typing : Str, name_error : Bool, asks : [Nothing, BeforeClose, BeforeDelete] }

blank_editor : Editor
blank_editor = { title: "New Contact", prior: NoPrior, draft: Contact.blank, tags: [], typing: "", name_error: Bool.False, asks: Nothing }

## Whether closing the card would lose what the person typed.
is_changed : Editor -> Bool
is_changed = |{ prior, draft, tags, typing, .. }| {
	opened = match prior {
		NoPrior => { draft: Contact.blank, tags: [] }
		Prior(card) => { draft: card.draft(), tags: card.tags }
	}
	draft != opened.draft or tags != opened.tags or !typing.trim().is_empty()
}

## A tag that is only half typed counts. Typing a value back leaves nothing to
## lose.
expect {
	typed = { ..blank_editor, draft: { ..Contact.blank, city: "Oslo" } }
	!is_changed(blank_editor)
		and is_changed(typed)
		and is_changed({ ..blank_editor, typing: "fr" })
		and is_changed({ ..blank_editor, tags: ["Friend"] })
		and !is_changed({ ..typed, draft: { ..typed.draft, city: "" } })
}

## A file to import and the first id for its people.
Import : { file : File, first : U64 }

## Whether an import may have added people without saying so. While it runs again
## it is no question for the person, because the app waits for the job.
Outcome : [Known, Unsure(Import), AskedAgain(Import)]

is_unsure : Outcome -> Bool
is_unsure = |outcome| match outcome {
	Unsure(_) => Bool.True
	_ => Bool.False
}

## The desk with the database and the selection of this app.
People : Desk(Sqlite.Db, Shelf.Chosen, RowSet.Rows)

no_one : Shelf.Chosen
no_one = RowSet.none()

## Keep what the person sees and types in one app store. `desk` has the rows of
## the book, the questions and the edits that wait, and the open database.
store = Engine.store(
	Contacts,
	{
		desk: Engine.cell(Desk.opening(no_one)),
		book: Engine.cell(1.U64),
		order: Engine.cell(Unsorted),
		directory_open: Engine.cell(Bool.True),
		cards: Engine.cell(Cards.empty),
		drafts: Engine.table(Table.empty({})),
		raise_card: Engine.outbox_cell({}),
		importing: Engine.outbox_cell({}),
		read: Engine.cell(Idle),
		unsure: Engine.cell(Known),
		saving: Engine.outbox_cell({}),
		left_out: Engine.cell(0),
		leaving: Engine.cell(Dismissed),
		quitting: Engine.outbox_cell({}),
		notice: Engine.cell(""),
	}.Engine.Cells,
)

# TODO(open-top-level)
## Views and handlers read and write the store through these references.
## Give every cell its type here. An empty list, outbox or tag leaves the
## type open, and Roc then builds the whole store again at each reference
## to `cells` instead of once at compile time.
cells : {
	desk : Engine.Cell(_, People),
	book : Engine.Cell(_, U64),
	order : Engine.Cell(_, Ui.ColumnSort),
	directory_open : Engine.Cell(_, Bool),
	cards : Engine.Cell(_, Cards),
	drafts : Engine.Cell(_, Table(Str, Editor)),
	raise_card : Engine.OutboxCell(_, Str),
	importing : Engine.OutboxCell(_, Import),
	read : Engine.Cell(_, Ui.Progress),
	unsure : Engine.Cell(_, Outcome),
	saving : Engine.OutboxCell(_, File),
	left_out : Engine.Cell(_, U64),
	leaving : Engine.Cell(_, Ui.AlertPresentation),
	quitting : Engine.OutboxCell(_, Engine.Command),
	notice : Engine.Cell(_, Str),
}
cells = store.cells()

## The number of the book is 1 until a person starts a new one beside a
## damaged one.
start : Engine.Boot -> Engine.Store(_, _)
start = |boot| store.with_initial(cells.book, U64.from_str(Engine.boot_storage(boot, "book") ?? "") ?? 1).sending(senders())

## Change what the desk asks for or keeps.
at_desk : (People -> People) -> List(Engine.Write(_))
at_desk = |change| [cells.desk.update(change)]

## What the last answer said about the book.
shown : () -> Signal(ctx, Desk.Shown)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
shown = || cells.desk.signal().map(|desk| desk.shown())

# tag::contact-windows[]
## The store owns the open keys. Engine.each keeps a surviving card window
## mounted while other rows enter or leave. Its windows can also be tabs of
## one, by the Window menu or by the person's setting.
view : () -> Elem(Engine.StoreRoot(_))
view = || {
	drafts = Engine.keyed_table(cells.drafts, |held| held ?? blank_editor)
	Ui.windows(
		[
			Engine.when(cells.directory_open.signal(), directory_window, Ui.empty),
			Engine.each(
				cells.cards.signal().map(|cards| Engine.Rows.distinct(cards.keys(), Cards.name)),
				|opened| card_window(opened.item(), drafts.select()),
			),
		].concat(effect_sites()),
	)
}

## Close removes the row from the store so the host closes its window.
## Activation records the front card even when AppKit switched windows. A card
## with changes asks first, also when it is the quit that wants it closed.
card_window : Signal(ctx, Cards.Key), Signal(ctx, Editor) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
card_window = |key, draft|
	Ui.window(
		{
			title: draft.map(|e| Title(e.title)),
			focus_name: Named(key.map(Cards.name)),
			edited: draft.map(is_changed),
			close: Handle(Engine.handle_by(at_card(key, draft), |(card_key, value), _| if (is_changed(value)) [update_editor(card_key, |e| { ..e, asks: BeforeClose })] else close_editor(card_key))),
			on_activate: Handle(Engine.handle_by(key, |card_key, _| [cells.cards.update(|cards| cards.step(Activate(card_key)))])),
		},
		Ui.vstack({ padding: All(12), width: AtLeast(420) }, [editor(key, draft), changed_alert(key, draft), delete_alert(key, draft)]),
	)

# end::contact-windows[]

at_card : Signal(ctx, Cards.Key), Signal(ctx, Editor) -> Signal(ctx, (Cards.Key, Editor))
at_card = |key, draft| key.map2(draft, |card_key, value| (card_key, value))

## A card with what the desk says when its button is pressed.
at_desk_and_card : Signal(ctx, Cards.Key), Signal(ctx, Editor) -> Signal(ctx, { key : Cards.Key, value : Editor, desk : People })
	where [ctx.store : () -> Engine.Reach(ctx, _)]
at_desk_and_card = |key, draft| at_card(key, draft).map2(cells.desk.signal(), |(card_key, value), desk| { key: card_key, value, desk })

## Each answer but Cancel closes the card, and a quit that asked then goes on.
changed_alert : Signal(ctx, Cards.Key), Signal(ctx, Editor) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
changed_alert = |key, draft| {
	stay = |card_key| [update_editor(card_key, |e| { ..e, asks: Nothing })].concat(leave(App.cancel_quit()))
	Ui.alert(
		draft.map(|e| "Save the changes to “${e.title}”?"),
		{
			presentation: draft.map(|e| if (e.asks == BeforeClose) Presented else Dismissed),
			detail: Engine.const("If you don’t save, they are lost."),
			style: Warning,
			buttons: [
				# Without a name the card can't be saved, so it stays open and says so.
				{ title: "Save", role: Normal, on_press: Engine.handle_by(at_desk_and_card(key, draft), |{ key: card_key, value, desk }, _| save_contact(desk, card_key, value).concat(if (Contact.validate(value.draft).is_err()) stay(card_key) else [])) },
				{ title: "Don’t Save", role: Destructive, on_press: Engine.handle_by(key, |card_key, _| close_editor(card_key)) },
				{ title: "Cancel", role: Cancel, on_press: Engine.handle_by(key, |card_key, _| stay(card_key)) },
			],
		},
	)
}

## Delete also takes away text that nobody saved, so it asks first.
delete_alert : Signal(ctx, Cards.Key), Signal(ctx, Editor) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
delete_alert = |key, draft| Ui.alert(
	draft.map(|e| "Delete “${e.title}”?"),
	{
		presentation: draft.map(|e| if (e.asks == BeforeDelete) Presented else Dismissed),
		detail: Engine.const("The changes in this card are lost too."),
		style: Warning,
		buttons: [
			{ title: "Delete", role: Destructive, on_press: Engine.handle_by(at_desk_and_card(key, draft), |{ key: card_key, desk, .. }, _| delete_contact(desk, card_key)) },
			{ title: "Cancel", role: Cancel, on_press: Engine.handle_by(key, |card_key, _| [update_editor(card_key, |e| { ..e, asks: Nothing })]) },
		],
	},
)

## The directory stays open while cards are being edited. It opens again when an
## edit fails, to say so. An edit that waits for a job to end is no reason to ask.
##
## A quit asks the windows that are `edited`. This one is the last of them: what
## a card saves on the way can still fail, and the alert here is the one that can
## end the app. A close with open questions and changed cards takes the same way.
directory_window : () -> Elem(Engine.StoreRoot(_))
directory_window = ||
	Ui.window(
		{
			title: Engine.const(Title("Contacts")),
			edited: open_questions().map2(has_changes(), |questions, typed| !questions.is_empty() and !typed),
			close: Handle(
				Engine.handle_by(
					open_questions().map2(has_changes(), |questions, typed| { questions, typed }),
					|{ questions, typed }, _| if (questions.is_empty()) [cells.directory_open.set(Bool.False)] else if (typed) leave(App.quit()) else [cells.leaving.set(Presented)],
				),
			),
		},
		directory_page(),
	)

## The open cards with text that nobody saved.
changed_cards : Table(Str, Editor) -> List(Str)
changed_cards = |drafts| drafts.fold([], |names, name, card| if (is_changed(card)) names.append(name) else names)

has_changes : () -> Signal(ctx, Bool)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
has_changes = || cells.drafts.signal().map(|drafts| !changed_cards(drafts).is_empty())

## Whether edits wait that no job is going to save by itself.
has_failed : People -> Bool
has_failed = |desk| desk.waiting() > 0 and desk.trouble() != Fine

## What the person must read before the app may end: edits that failed, and an
## import of which nobody knows whether it happened.
open_questions : () -> Signal(ctx, List({ text : Str, detail : Str }))
	where [ctx.store : () -> Engine.Reach(ctx, _)]
open_questions = || cells.desk.signal().map2(
	cells.unsure.signal(),
	|desk, unsure| {
		(if (has_failed(desk)) [{ text: note_of(desk).text, detail: "If you quit now, the changes are lost." }] else []).concat(
			if (!is_unsure(unsure)) [] else [{ text: "The last import may be in the book or not.", detail: "Import Again adds nobody twice. After you quit, importing the file adds everybody once more." }],
		)
	},
)

leave : Engine.Command -> List(Engine.Write(_))
leave = |command| [cells.leaving.set(Dismissed), cells.quitting.post(command)]

## Shown when the person closes the directory or quits with open questions. Every
## card was asked by then. If somebody typed in one since, the app stays, and that
## card asks.
unsaved_alert : () -> Elem(Engine.StoreRoot(_))
unsaved_alert = || Ui.alert(
	open_questions().map(|questions| Str.join_with(questions.map(|{ text, .. }| text), " ")),
	{
		presentation: cells.leaving.signal(),
		detail: open_questions().map(|questions| Str.join_with(questions.map(|{ detail, .. }| detail), " ")),
		style: Warning,
		buttons: [
			{ title: "Don’t Quit", role: Cancel, on_press: Engine.handle(|_| leave(App.cancel_quit())) },
			{ title: "Quit Anyway", role: Destructive, on_press: Engine.handle_by(cells.drafts.signal(), |drafts, _| quit_anyway(changed_cards(drafts))) },
		],
	},
)

quit_anyway : List(Str) -> List(Engine.Write(_))
quit_anyway = |typed| if typed.is_empty() {
	leave(App.quit_now())
} else {
	ask = |table| typed.fold(table, |asked, name| asked.update(name, |e| { ..e, asks: BeforeClose }))
	leave(App.cancel_quit()).append(cells.drafts.update(ask))
}

## Lay out the search, table and preview while keeping file actions available.
directory_page : () -> Elem(Engine.StoreRoot(_))
directory_page = ||
	Ui.vstack(
		{ spacing: 12, align: Fill, padding: All(12), width: AtLeast(1020) },
		[
			Engine.state(0.U64, search_bar),
			Ui.hstack(
				{ spacing: 14, align: Fill, width: Fill, height: Fill },
				[
					directory(),
					selected_card(shown().map(|{ card, .. }| card)),
				],
			),
			Ui.hstack(
				{ spacing: 8, align: Center },
				[
					Ui.drop_zone(
						{ on_drop: Engine.handle_by(at_import(), receive), padding: Axes({ horizontal: 10, vertical: 6 }), width: Auto },
						Ui.text("Drop a vCard here", { style: Caption1, color: SecondaryLabel }),
					),
					Ui.file_button("Import…", { on_files: Engine.handle_by(at_import(), receive), filters: ["vcf"], size: Small }),
					Ui.spacer(),
					Ui.button("Export vCard…", { on_press: Engine.handle(|_| request_export(VCardFile)), size: Small }),
					Ui.button("Export CSV…", { on_press: Engine.handle(|_| request_export(CsvFile)), size: Small }),
				],
			),
			desk_notes(),
			unsaved_alert(),
			Engine.when(
				cells.notice.signal().map(|text| !text.is_empty()),
				|| Ui.hstack(
					{ spacing: 8, align: Center },
					[
						# tag::import-bar[]
						# Only this bar reads the cell, so a report draws nothing else.
						Engine.when(cells.read.signal().map(|read| read != Idle), || Ui.progress_bar(cells.read.signal(), { label: "Import", size: Small, width: Fixed(160) }), Ui.empty),
						# end::import-bar[]
						Ui.text(cells.notice.signal(), { style: Caption1, overflow: Wrap, width: Fill }),
						Engine.when(cells.unsure.signal().map(is_unsure), || Ui.button("Import Again", { on_press: Engine.handle_by(cells.unsure.signal(), |ended, _| import_again(ended)), size: Small }), Ui.empty),
					],
				),
				Ui.empty,
			),
			Ui.shortcut([Ui.command_key("n")], { on_key: new_contact() }),
		],
	)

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
			cells.desk.signal().map(|desk| desk.wanted().question.search),
			{
				label: "Search contacts",
				focus_name: Named("search"),
				placeholder: "Name, company or city",
				on_input: Engine.handle(|typed| at_desk(|desk| desk.search(typed))),
				width: Fill,
			},
		),
		# end::contact-search[]
		Ui.button("New Contact", { on_press: new_contact(), icon: Symbol("plus") }),
		Ui.shortcut([Ui.command_key("f")], { on_key: find.update(|n| n + 1) }),
		Engine.watch_changes(find.signal(), |_| [Engine.command(SelectText("search"))], Engine.ignore({})),
	],
)

chosen_by : People, RowSet.Gesture(Book.Question) -> People
chosen_by = |desk, gesture| {
	now = desk.chosen().asked(gesture)
	desk.choose(now, opened_in(desk, now))
}

## Who was opened with a double-click or Return. Somebody who waits to be deleted
## has no card any more.
opened_in : People, Shelf.Chosen -> List(U64)
opened_in = |desk, set| set.opened().map(|{ row, .. }| row).drop_if(|id| desk.is_going(id))

## The app's own choice of who is selected.
alone : Shelf.Chosen, Desk.Alone -> Shelf.Chosen
alone = |set, who| match who {
	Person(id) => set.only(RowSet.Rows.of([id]))
	Nobody => set.only(RowSet.Rows.of([]))
}

without : Shelf.Chosen, List(U64) -> Shelf.Chosen
without = |set, gone| set.without(RowSet.Rows.of(gone))

## What the job made of the selection, back on the page. What the person did
## meanwhile stays.
settled : Shelf.Chosen, { answer : Shelf.Chosen, left : List(RowSet.Rows), alone : [Same, Alone(U64)] } -> Shelf.Chosen
settled = |here, { answer, left, alone: who }| {
	set = left.fold(here.answered(answer), |before, rows| before.without(rows))
	match who {
		Alone(id) => alone(set, Person(id))
		Same => set
	}
}

## Say what waits and what failed. An edit stays at the desk until the book has
## it, so nothing is lost when the disk is full.
desk_notes : () -> Elem(Engine.StoreRoot(_))
desk_notes = || {
	note = cells.desk.signal().map(note_of)
	Engine.when(
		note.map(|{ text, .. }| !text.is_empty()),
		|| Ui.hstack(
			{ spacing: 8, align: Center },
			[
				Ui.text(note.map(|{ text, .. }| text), { style: Caption1, overflow: Wrap, width: Fill }),
				Engine.when(note.map(|{ offer, .. }| offer == Again), || Ui.button("Try Again", { on_press: Engine.handle(|_| at_desk(|desk| desk.again())), size: Small }), Ui.empty),
				Engine.when(note.map(|{ offer, .. }| offer == NewBook), || Ui.button("Start a New Address Book", { on_press: Engine.handle(|_| [cells.book.update(|number| number + 1)].concat(at_desk(|desk| desk.start_over(alone)))), size: Small }), Ui.empty),
			],
		),
		Ui.empty,
	)
}

note_of : People -> { text : Str, offer : [Nothing, Again, NewBook] }
note_of = |desk| {
	edits = if (desk.waiting() == 1) "1 change waits" else "${desk.waiting().to_str()} changes wait"
	match desk.trouble() {
		Damaged if desk.waiting() > 0 => { text: "The address book is damaged. ${edits} to be saved, and would go into a new one. The damaged file stays where it is.", offer: NewBook }
		Damaged => { text: "The address book is damaged. A new one leaves the damaged file where it is.", offer: NewBook }
		NotKept(why) => { text: "${why} ${edits} to be saved.", offer: Again }
		NotRead(why) if desk.waiting() > 0 => { text: "${why} ${edits} to be saved.", offer: Again }
		NotRead(why) => { text: "${why}", offer: Again }
		Fine if desk.is_importing() and desk.waiting() > 0 => { text: "${edits} for the import to end.", offer: Nothing }
		Fine => { text: "", offer: Nothing }
	}
}

## The list holds the rows near those in sight, and asks for others as the
## person scrolls. The book's own order and search decide which rows there are.
# tag::contact-directory[]
directory : () -> Elem(Engine.StoreRoot(_))
directory = || {
	page = shown()
	Ui.vstack(
		{ spacing: 6, align: Fill, width: Fixed(570), height: Fill },
		[
			Ui.text(page.map(|{ is_ready, people, total, .. }| if (is_ready) "${people.to_str()} of ${total.to_str()}" else ""), { style: Caption1, color: SecondaryLabel, design: MonospacedDigits }),
			Engine.when(
				page.map(|{ is_ready, people, .. }| is_ready and people == 0),
				|| Ui.text(page.map(|{ question: { search, .. }, .. }| if (search.trim().is_empty()) "No contacts yet" else "No contacts match “${search}”"), { style: Subheadline, color: SecondaryLabel, overflow: Wrap, width: Fill }),
				Ui.empty,
			),
			# Derived apart, so that a typed letter looks at no row.
			Engine.derive(
				page.map(|{ question, version, rows, start: first, lines, .. }| { question, version, total: rows, start: first, rows: lines }),
				people_list,
			),
		],
	)
}

people_list : Signal(ctx, Ui.ListPage(Book.Question, Book.Line)) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
people_list = |page| Ui.paged_list(
	{
		label: "Contacts",
		# From the answer, so the list goes to its top when the rows of a
		# new search arrive. An edit or a new order keeps the place.
		filter: page.map(|{ question, .. }| question.search),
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
		sort: cells.order.signal(),
		on_sort: Handled(Engine.handle(|requested| [cells.order.set(requested)].concat(at_desk(|desk| desk.sort(directory_order(requested), is_grouped(requested)))))),
		# end::contact-columns[]
	},
	{
		page,
		key: line_key,
		on_window: Engine.handle(|asked| at_desk(|desk| desk.scroll(asked))),
		# The set takes each click and key press. Those about rows that the page
		# does not have wait in it for the next job.
		selection: SelectMany({
			chosen: cells.desk.signal().map(|desk| desk.chosen()),
			line: |line| match line {
				Person({ id, .. }) => Row(id)
				Letter(_) => Heading
			},
			on_gesture: Engine.handle(|gesture| at_desk(|desk| chosen_by(desk, gesture))),
			# tag::contact-menu[]
			# A search can hide selected people, whom Delete leaves alone. So the
			# title has no number.
			menu: |rows| [
				Ui.menu_action({
					title: "Delete",
					on_run: Engine.handle_by(cells.cards.signal().lift().map2(rows, |cards, these| (cards, these)), |(cards, these), _| delete_people(cards, these)),
				}),
			],
			# end::contact-menu[]
		}),
	},
	row,
)

## A person keeps their row while the search and the order change.
line_key : Book.Line -> Str
line_key = |line| match line {
	Letter(letter) => "letter-${letter}"
	Person({ id, .. }) => id.to_str()
}

## Start in family-name order and show an arrow after a header is clicked.
directory_order : Ui.ColumnSort -> Book.Order
directory_order = |requested| match requested {
	Unsorted => Book.default_order
	Ascending(key) => { column: sort_column(key), direction: Ascending }
	Descending(key) => { column: sort_column(key), direction: Descending }
}

## The letters show once the person sorts by Name.
is_grouped : Ui.ColumnSort -> Bool
is_grouped = |requested| requested != Unsorted and directory_order(requested).column == Name

## Pair each sortable column key with its column in the book.
sort_column : Str -> Book.Column
sort_column = |key| match key {
	"name" => Name
	"company" => Company
	"city" => City
	_ => crash "Unknown Contacts sort column: ${key}"
}

# end::contact-directory[]

## A letter has one child spanning all the columns. A person has one
## child per column, in declaration order even after the user moves one.
row : Engine.RowRef(ctx, Book.Line) -> Ui.TableRow(Engine.Row(ctx, Book.Line))
	where [ctx.store : () -> Engine.Reach(ctx, _)]
row = |line| {
	person = line.item().map(
		|entry| match entry {
			Person(found) => { is_person: Bool.True, going: found.going, name: found.name, company: found.company, city: found.city, email: found.email }
			Letter(letter) => { is_person: Bool.False, going: Bool.False, name: letter, company: "", city: "", email: "" }
		},
	)
	is_person = person.map(|{ is_person: is, .. }| is)
	cell = |read| Engine.when(is_person, || Ui.text(person.map(read), { style: Caption1, color: SecondaryLabel, squeeze: Yield }), Ui.empty)
	Ui.table_row(
		{ kind: is_person.map(|is| if (is) Item else SectionHeader) },
		[
			# Somebody who waits to be deleted keeps the row until the book has it.
			Ui.text(person.map(|{ name, going, .. }| if (going) "${name} (deleting)" else name), { style: Headline }),
			cell(|{ company, .. }| company),
			cell(|{ city, .. }| city),
			cell(|{ email, .. }| email),
		],
	)
}

## Read a field when the card is present.
field : Shown, (Contact -> Str) -> Str
field = |chosen, read| match chosen {
	One({ contact, .. }) => read(contact)
	_ => ""
}

## The person beside the list, or how many are selected.
Shown : [Nobody, One(Book.Row), Several(U64)]

## The preview describes the selected people that the search lets the person
## see. The job that answered counted them, and read the card if it is one.
selected_card : Signal(ctx, Shown) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
selected_card = |chosen|
	Ui.box(
		{ fill: TextBackground, padding: All(20), border: Line({ color: Separator, width: 1 }), radius: 12, width: Fill, height: Fill },
		Engine.when(
			chosen.map(|s| s == Nobody),
			|| Ui.vstack(
				{ spacing: 8, align: Center, width: Fill },
				[
					Ui.image("person.crop.circle", { style: LargeTitle, scale: Large, color: TertiaryLabel }),
					Ui.text("No contact selected", { style: Headline, color: SecondaryLabel }),
				],
			),
			|| Engine.when(
				chosen.map(
					|state| match state {
						Several(_) => Bool.True
						_ => Bool.False
					},
				),
				|| selection_summary(chosen),
				|| detail(chosen),
			),
		),
	)

## Show the committed card and expose actions for the selected key.
detail : Signal(ctx, Shown) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
detail = |chosen|
	Ui.vstack(
		{ spacing: 11, align: Fill, width: Fill },
		[
			Ui.hstack(
				{ spacing: 10, align: Center },
				[
					Ui.image("person.crop.circle.fill", { style: LargeTitle, scale: Large, color: Accent }),
					Ui.text(chosen.map(|s| field(s, |c| c.name)), { style: Title1, weight: Semibold, width: Fill, overflow: Wrap }),
				],
			),
			tag_chips(chosen),
			Ui.divider(),
			detail_line("building.2", "Company", chosen.map(|s| field(s, |c| c.company))),
			detail_line("envelope", "Email", chosen.map(|s| field(s, |c| c.email))),
			detail_line("phone", "Phone", chosen.map(|s| field(s, |c| c.phone))),
			detail_line("mappin.and.ellipse", "City", chosen.map(|s| field(s, |c| c.city))),
			detail_line("note.text", "Note", chosen.map(|s| field(s, |c| c.note))),
			Ui.spacer(),
			Ui.hstack(
				{ spacing: 8 },
				[
					Ui.button("Edit", { on_press: Engine.handle_by(cells.cards.signal().map2(chosen, |cards, selection| (cards, selection)), |(cards, selection), _| edit_contact(cards, selection)) }),
					delete_button(),
				],
			),
		],
	)

## Multiple cards share a selection count and a single Delete action.
selection_summary : Signal(ctx, Shown) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
selection_summary = |chosen| Ui.vstack(
	{ spacing: 11, align: Fill, width: Fill },
	[
		Ui.text(
			chosen.map(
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

## Delete the selected people that the search lets the person see. While a click
## waits for its row, nobody knows whom the person means, so delete no one.
delete_button : () -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
delete_button = || Ui.button(
	"Delete",
	{
		on_press: Engine.handle_by(
			cells.cards.signal().map2(cells.desk.signal(), |cards, desk| (cards, desk)),
			|(cards, desk), _| match desk.chosen().rows() {
				Ok(rows) => delete_people(cards, rows)
				Err(Waiting) => [cells.notice.set("The last click is not decided yet, so nobody was deleted. Try again in a moment.")]
				Err(RowsChanged) => [cells.notice.set("The contacts changed under the last click, so nobody was deleted. Select the contact again.")]
			},
		),
	},
)

## Delete these people, except those that the search hides.
delete_people = |cards, rows| {
	these = no_one.only(rows)
	at_desk(|desk| desk.drop_chosen({ these: rows, holds: |id| these.contains(id), cards: open_people(cards) }, without))
}

## The people whose cards are open.
open_people : Cards -> List(U64)
open_people = |cards| cards.keys().fold(
	[],
	|ids, key| match key {
		Contact(id) => ids.append(id)
		Blank => ids
	},
)

# tag::contact-tags[]
## Each category takes only its natural width. A narrow card gives the
## remaining tags another line, in the same reading order.
tag_chips : Signal(ctx, Shown) -> Elem(ctx)
tag_chips = |chosen| {
	tags = chosen.map(
		|selection| match selection {
			One({ contact, .. }) => contact.tags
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
	at = at_desk_and_card(key, editing)
	Ui.form(
		{ on_submit: Engine.handle_by(at, |{ key: current, value, desk }, _| save_contact(desk, current, value)), spacing: 7, align: Fill, width: Fill },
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
								on_press: Engine.handle_by(at, |{ key: current, value, desk }, _| if (is_changed(value)) [update_editor(current, |e| { ..e, asks: BeforeDelete })] else delete_contact(desk, current)),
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
	# The answer can be to what was typed before, so look at the words again.
	known = shown().map(|{ suggested, .. }| suggested)
	Ui.token_field(
		editing.map(|e| e.tags),
		{
			label: "Tags",
			label_placement: Leading,
			width: Fill,
			on_change: Engine.handle_by(key, |current, asked| [update_editor(current, |e| { ..e, tags: Tags.accepted(asked), typing: "" })]),
			completions: Completing({
				matches: known.map2(editing.map(|e| e.typing), Tags.matching),
				on_typing: Engine.handle_by(key, |current, text| [update_editor(current, |e| { ..e, typing: text })].concat(at_desk(|desk| desk.type_tag(text)))),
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
		Ui.text_field(value, { label: Engine.const(label), placeholder: Engine.const(label), bezel: Rounded, on_input: edit_value(key, change), width: Fill }),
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
edit_contact : Cards, Shown -> List(Engine.Write(_))
edit_contact = |cards, chosen| match chosen {
	One(found) => open_editor(cards, Contact(found.id), editor_of(found))
	_ => []
}

editor_of : Book.Row -> Editor
editor_of = |{ contact, .. }| { ..blank_editor, title: contact.name, prior: Prior(contact), draft: contact.draft(), tags: contact.tags }

## Show the cards that one answer brings. Only the last card comes to the front,
## so that is the only one to raise.
show_found : Cards, List(Book.Row) -> List(List(Engine.Write(_)))
show_found = |cards, found| {
	is_open = |{ id, .. }| cards.keys().contains(Contact(id))
	raised = match found.last() {
		Ok(person) if is_open(person) => [open_editor(cards, Contact(person.id), editor_of(person))]
		_ => []
	}
	found.drop_if(is_open).map(|person| open_editor(cards, Contact(person.id), editor_of(person))).concat(raised)
}

open_editor : Cards, Cards.Key, Editor -> List(Engine.Write(_))
open_editor = |cards, key, draft| {
	name = Cards.name(key)
	if cards.keys().contains(key) {
		[cells.raise_card.post(name)]
	} else {
		action = match key {
			Blank => New
			Contact(id) => Open(id)
		}
		[cells.cards.update(|open| open.step(action)), cells.drafts.update(|table| table.insert(name, draft))]
	}
}

## Discard the draft and its validation message when its window closes, and
## what was typed for a tag, which the desk would ask the book about.
close_editor : Cards.Key -> List(Engine.Write(_))
close_editor = |key| [
	cells.cards.update(|cards| cards.step(Close(key))),
	cells.drafts.update(|table| table.remove(Cards.name(key))),
	cells.desk.update(|desk| desk.type_tag("")),
]

## Validate first. The desk keeps the contact until the book has it, and gives
## a new one its id.
save_contact : People, Cards.Key, Editor -> List(Engine.Write(_))
save_contact = |before, key, { prior, draft, tags, .. }| match Contact.validate(draft) {
	Err(MissingName) => [update_editor(key, |value| { ..value, name_error: Bool.True })]
	Ok(valid) => {
		contact = match prior {
			NoPrior => valid.with_tags(tags)
			Prior(card) => valid.with_prior_metadata(card).with_tags(tags)
		}
		known = match key {
			Blank => New
			Contact(id) => Known(id)
		}
		close_editor(key).concat(edit(before, |desk| desk.put(known, |id| { id, contact }, alone)))
	}
}

## Delete a contact from its own card, and close that.
delete_contact : People, Cards.Key -> List(Engine.Write(_))
delete_contact = |before, key| match key {
	Contact(id) => close_deleted(id).concat(edit(before, |desk| desk.drop(id, without)))
	Blank => []
}

## Make an edit. When no job can save it the directory opens in the same turn and
## says so, because the card that closes can be the last window.
edit : People, (People -> People) -> List(Engine.Write(_))
edit = |before, change| at_desk(change).concat(if (has_failed(change(before))) [cells.directory_open.set(Bool.True)] else [])

close_deleted : U64 -> List(Engine.Write(_))
close_deleted = |id| [
	cells.cards.update(|cards| cards.step(Delete(id))),
	cells.drafts.update(|table| table.remove(Cards.name(Contact(id)))),
	cells.desk.update(|desk| desk.type_tag("")),
]

## Keep the effect sites mounted even when the directory closes ahead of an
## editor. `ask` has the database while it runs, and its answer brings it back.
# tag::contact-worker-sites[]
effect_sites : () -> List(Elem(Engine.StoreRoot(_)))
effect_sites = || [
	# The jobs save what waits, and a quit waits for them. This is for what
	# failed or nobody knows, and for what is typed in an open card.
	Engine.guard_leave({ desk: cells.desk.signal(), questions: open_questions(), typed: has_changes() }.Engine.Signal.map(|{ desk, questions, typed }| desk.waiting() > 0 or !questions.is_empty() or typed)),
	Engine.watch_latest(
		{ job: cells.desk.signal().map(|desk| desk.job()), book: cells.book.signal() }.Engine.Signal,
		|{ job, book }| match job {
			NoJob => []
			Job({ request, .. }) => [Shelf.ask.ask({ name: Shelf.name_of(book), request })]
		},
		Engine.react_by({ cards: cells.cards.signal(), desk: cells.desk.signal(), drafts: cells.drafts.signal() }.Engine.Signal, |{ cards, desk, drafts }, _, result| answered(cards, desk, drafts, result)),
	),
	Engine.watch_changes(cells.book.signal(), |number| [Engine.command(Engine.storage_set(Local, { key: "book", value: number.to_str() }))], Engine.ignore({})),
	Engine.watch_latest(
		{ export: cells.desk.signal().map(|desk| desk.exporting()), book: cells.book.signal() }.Engine.Signal,
		|{ export, book }| match export {
			NoExport => []
			Export({ kind, .. }) => [Shelf.export_file.ask({ name: Shelf.name_of(book), kind })]
		},
		Engine.react(|_, answer| exported(answer)),
	),
]

# end::contact-worker-sites[]

# tag::contact-senders[]
## What sends each outbox, for as long as the app runs.
senders : () -> List(Engine.StoreSender(_))
senders = || [
	cells.raise_card.sent_by(Engine.on_post(|name| [Engine.command(Focus(name))], Engine.ignore({}))),
	cells.quitting.sent_by(Engine.on_post(|command| [Engine.command(command)], Engine.ignore({}))),
	# tag::import-site[]
	cells.importing.sent_by(
		Engine.on_post_by(
			cells.book.signal(),
			|book, { file, first }| [Shelf.import_cards.ask({ name: Shelf.name_of(book), file, first })],
			Engine.react(|asked, answer| imported(asked, answer))
				.with_progress({ every_ms: 100 }, Engine.react_progress(|_, { done, total, .. }| [cells.read.set(share_of(done, total))])),
		),
	),
	# end::import-site[]
	cells.saving.sent_by(
		Engine.on_post(
			|file| [Files.save_file(file, { suggested_name: file.name() })],
			Engine.react_by(cells.left_out.signal(), |left_out, _, answer| saved(left_out, answer)),
		),
	),
]

# end::contact-senders[]

## Take the rows and the database back, and send what came up meanwhile. A job
## that ended without the database has closed it, and the next one opens it.
## When something failed the directory says so, also if only cards were open.
##
## The card of a person who was deleted from the directory closes, unless
## somebody typed in it. Saving that one brings the person back.
answered : Cards, People, Table(Str, Editor), Try(Shelf.Answer, Worker.Error(Shelf.Failure)) -> List(Engine.Write(_))
answered = |cards, desk, drafts, result| {
	is_kept = |id| drafts.get(Cards.name(Contact(id))).map_ok(is_changed) ?? Bool.False
	(after, more) = match result {
		Ok(answer) => (
			# A double-click that the page could not decide opens its card now.
			opened_in(desk, answer.chosen).fold(desk.answer(answer, settled), |now, id| now.open(id)),
			show_found(cards, desk.opened(answer))
				.concat(answer.made.closed.drop_if(is_kept).map(close_deleted))
				.append(if (answer.made.changed) [cells.notice.set("The contacts changed, so the last click selected nobody. Select the contact again.")] else []),
		)
		Err(Failed(Damaged)) => (desk.lost(Damaged), [])
		Err(Failed(NotOpened(why))) => (desk.lost(Why(why)), [])
		Err(_) => (desk.lost(Why("The address book closed.")), [])
	}
	[cells.desk.set(after)]
		.concat(more.join())
		.concat(if (after.trouble() == Fine) [] else [cells.directory_open.set(Bool.True)])
}

at_import : () -> Signal(ctx, { desk : People, unsure : Outcome })
	where [ctx.store : () -> Engine.Reach(ctx, _)]
at_import = || cells.desk.signal().map2(cells.unsure.signal(), |desk, unsure| { desk, unsure })

## Send one picked or dropped file at a time to the import job. A stopped or
## failed import leaves the book as it was. While nobody knows how the last one
## ended there is no other: with the same file it would add everybody twice.
receive : { desk : People, unsure : Outcome }, Engine.Received -> List(Engine.Write(_))
receive = |{ desk, unsure }, { files, refused }|
	if !desk.is_numbered() {
		[cells.notice.set("The address book is still opening. Import the file again in a moment.")]
	} else if desk.is_importing() {
		[cells.notice.set("Wait for the current import to finish.")]
	} else if is_unsure(unsure) {
		[cells.notice.set("The last import may be in the book or not, so import it again first. Nobody is added twice.")]
	} else if refused > 0 {
		[cells.notice.set("Could not import the file, so choose a readable vCard no larger than 256 MiB.")]
	} else {
		match files {
			[file] => {
				(waiting, first) = desk.import_from(file.size())
				[cells.desk.set(waiting), cells.importing.post({ file, first }), cells.read.set(Indeterminate), cells.notice.set("Importing vCard…")]
			}
			[] => []
			_ => [cells.notice.set("Could not import multiple files at once, so choose one vCard.")]
		}
	}

## The rows are read again once, with all the new people. A job that ended
## without an answer can have kept them, so the page offers to ask again.
imported : Import, Try(U64, Worker.Error(Shelf.ImportError)) -> List(Engine.Write(_))
imported = |asked, answer| {
	# A job that did not look at the book leaves the question of an earlier one.
	(text, ended) = match answer {
		Ok(count) => (if (count == 1) "Imported 1 contact." else "Imported ${count.to_str()} contacts.", |_| Known)
		Err(Lost(_)) => ("The import stopped, and its contacts may be in the book or not. Import again to be sure. Nobody is added twice.", |_| Unsure(asked))
		Err(Failed(NotSeen(why))) => ("${why} Import again to be sure that the contacts are there. Nobody is added twice.", still_open)
		Err(Failed(error)) => (import_problem(Failed(error)), |_| Known)
		Err(error) => (import_problem(error), still_open)
	}
	at_desk(|desk| desk.import_over())
		.concat([cells.read.set(Idle), cells.notice.set(text), cells.unsure.update(ended)])
		.concat(if (answer.is_ok()) [] else [cells.directory_open.set(Bool.True)])
}

share_of : U64, [Known(U64), Unknown] -> Ui.Progress
share_of = |completed, whole| match whole {
	Known(total) => Determinate({ completed, total })
	Unknown => Indeterminate
}

still_open : Outcome -> Outcome
still_open = |before| match before {
	AskedAgain(asked) => Unsure(asked)
	_ => before
}

import_again : Outcome -> List(Engine.Write(_))
import_again = |ended| match ended {
	Unsure(asked) => at_desk(|desk| desk.import_again()).concat([cells.importing.post(asked), cells.unsure.set(AskedAgain(asked)), cells.read.set(Indeterminate), cells.notice.set("Importing vCard…")])
	_ => []
}

## Turn each import failure into a sentence shown beside the file controls.
import_problem : Worker.Error(Shelf.ImportError) -> Str
import_problem = |error| match error {
	Failed(InvalidUtf8) => "Could not import the file because it is not UTF-8."
	Failed(EmptyFile) => "Could not import the empty file, so choose a vCard with contacts."
	Failed(NoValidCards) => "Could not import the incomplete or invalid vCard 3.0 file."
	Failed(FileTooLarge) => "Could not import the file because it exceeds the 256 MiB limit."
	Failed(NotKept(why)) => "${why} Nothing was imported."
	_ => "Could not import the file, so check that it is readable and try again."
}

## Queue the chosen format and show that the export is in progress.
request_export : Desk.Export -> List(Engine.Write(_))
request_export = |kind| at_desk(|desk| desk.export(kind)).append(cells.notice.set("Preparing export…"))

## Hand a built file to the page's save queue or show the build failure.
exported : Try({ file : File, left_out : U64 }, Worker.Error([CannotEncode, TooLarge, NotRead])) -> List(Engine.Write(_))
exported = |answer| at_desk(|desk| desk.export_over()).concat(
	match answer {
		Ok({ file, left_out }) => [cells.saving.post(file), cells.left_out.set(left_out), cells.notice.set("")]
		Err(_) => [cells.notice.set("The contacts could not be exported.")]
	},
)

## Say whether the user's file was saved, and what to do if it was not.
saved : U64, Try(Files.SaveResult, Files.SaveError) -> List(Engine.Write(_))
saved = |left_out, answer| match answer {
	Ok(Saved(file)) if left_out == 1 => [cells.notice.set("Exported ${file.name()} without 1 contact that could not be read.")]
	Ok(Saved(file)) if left_out > 0 => [cells.notice.set("Exported ${file.name()} without ${left_out.to_str()} contacts that could not be read.")]
	Ok(Saved(file)) => [cells.notice.set("Exported ${file.name()}.")]
	Ok(Canceled) => []
	Err(DiskFull) => [cells.notice.set("The disk is full, so the contacts were not exported. Free some space and try again.")]
	Err(AccessDenied) => [cells.notice.set("Contacts may not write there, so nothing was exported. Choose another folder.")]
	Err(_) => [cells.notice.set("The contacts could not be written there. Try again or choose another folder.")]
}
