import logic.Book
import logic.Cards
import logic.Contact
import logic.Desk
import pf.App
import pf.Engine exposing [File, Signal, Table]
import pf.Files
import pf.Print
import pf.RowSet
import pf.Sqlite
import pf.Ui
import Shelf

## What the window shows and what the person typed, in one store. Editor
## changes the cards, Directory the panes, and main what files and a quit bring.
State := [Contacts].{

	## Each open card has a form, with separate token typing and validation.
	## An edit starts from the card as it was opened, which has the parts that the
	## form does not show. `photo_before` is there again if macOS can't show `photo`.
	Form : { title : Str, prior : [NoPrior, Prior(Contact)], opened_photo : Desk.Photo(File), photo_before : Desk.Photo(File), draft : Contact.Draft, tags : List(Str), photo : Desk.Photo(File), photo_error : Str, typing : Str, nameless_saves : U64, asks : [Nothing, BeforeClose, BeforeDelete] }

	blank_form : Form
	blank_form = { title: "New Contact", prior: NoPrior, opened_photo: NoPhoto, photo_before: NoPhoto, draft: Contact.blank, tags: [], photo: NoPhoto, photo_error: "", typing: "", nameless_saves: 0, asks: Nothing }

	## Whether closing the card would lose what the person typed.
	is_changed : Form -> Bool
	is_changed = |{ prior, opened_photo, draft, tags, photo, typing, .. }| {
		opened = match prior {
			NoPrior => { draft: Contact.blank, tags: [] }
			Prior(card) => { draft: card.draft(), tags: card.tags }
		}
		draft != opened.draft or photo != opened_photo or tags != opened.tags or !typing.trim().is_empty()
	}

	## A file to import and the first id for its people.
	Import : { file : File, first : U64 }

	## What to print, and the notice that goes with it, if any.
	Paper : { document : Print.Document, title : Str, orientation : [Portrait, Landscape], notice : Str }

	## How far macOS is with the first of the papers. It is `NotYet` until the person
	## has pressed Print, and only until then can Stop take the paper back.
	Printing : [NotYet, Page({ done : U64, total : [Known(U64), Unknown] })]

	## Whether an import may have added people without saying so. While it runs again
	## it is no question for the person, because the app waits for the job.
	Outcome : [Known, Unsure(Import), AskedAgain(Import)]

	## The places where dragged people were dropped, until the export for each is
	## there. An export knows its place by the number.
	Drops : { last : U64, places : List({ number : U64, place : Files.DropPlace }) }

	## What a place gets, and how many people could not be read for it.
	Dropped : { place : Files.DropPlace, made : Try(File, [NoFile]), left_out : Desk.LeftOut }

	is_unsure : Outcome -> Bool
	is_unsure = |outcome| match outcome {
		Unsure(_) => Bool.True
		_ => Bool.False
	}

	## The desk with the database and the selection of this app.
	People : Desk(Sqlite.Db, Shelf.Chosen, File)

	## Keep what the person sees and types in one app store. `desk` has the rows of
	## the book, the questions and the edits that wait, and the open database.
	store = Engine.store(
		State.Contacts,
		{
			desk: Engine.cell(Desk.opening(RowSet.none())),
			book: Engine.cell(1.U64),
			companies: Engine.cell([]),
			order: Engine.cell(Unsorted),
			directory_open: Engine.cell(Bool.True),
			cards: Engine.cell(Cards.empty),
			drafts: Engine.table(Table.empty({})),
			focusing: Engine.outbox_cell({}),
			picking: Engine.outbox_cell({}),
			panel_open: Engine.cell(Bool.False),
			importing: Engine.outbox_cell({}),
			read: Engine.cell(Idle),
			unsure: Engine.cell(Known),
			saving: Engine.outbox_cell({}),
			left_out: Engine.cell({ contacts: 0, photos: 0 }),
			drops: Engine.cell({ last: 0, places: [] }),
			dropping: Engine.outbox_cell({}),
			papers: Engine.cell([]),
			printing: Engine.cell(NotYet),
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
		companies : Engine.Cell(_, List(Book.Company)),
		order : Engine.Cell(_, Ui.ColumnSort),
		directory_open : Engine.Cell(_, Bool),
		cards : Engine.Cell(_, Cards),
		drafts : Engine.Cell(_, Table(Str, Form)),
		focusing : Engine.OutboxCell(_, Str),
		picking : Engine.OutboxCell(_, {}),
		panel_open : Engine.Cell(_, Bool),
		importing : Engine.OutboxCell(_, Import),
		read : Engine.Cell(_, Ui.Progress),
		unsure : Engine.Cell(_, Outcome),
		saving : Engine.OutboxCell(_, File),
		left_out : Engine.Cell(_, Desk.LeftOut),
		drops : Engine.Cell(_, Drops),
		dropping : Engine.OutboxCell(_, Dropped),
		papers : Engine.Cell(_, List({ number : U64, paper : Paper })),
		printing : Engine.Cell(_, Printing),
		leaving : Engine.Cell(_, Ui.AlertPresentation),
		quitting : Engine.OutboxCell(_, Engine.Command),
		notice : Engine.Cell(_, Str),
	}
	cells = State.store.cells()

	## Change what the desk asks for or keeps.
	at_desk : (People -> People) -> List(Engine.Write(_))
	at_desk = |change| [State.cells.desk.update(change)]

	## Put a document behind those that wait for the print panel. The number tells two
	## prints of the same thing apart.
	print : Paper -> Engine.Write(_)
	print = |paper| State.cells.papers.update(|waiting| waiting.append({ number: waiting.last().map_ok(|{ number, .. }| number + 1) ?? 0, paper }))

	## The papers that Stop leaves, because their pages are on the way to the printer.
	on_the_way : List({ number : U64, paper : Paper }), Printing -> List({ number : U64, paper : Paper })
	on_the_way = |papers, now| match now {
		NotYet => []
		Page(_) => papers.take_first(1)
	}

	## What the last answer said about the book.
	shown : () -> Signal(ctx, Desk.Shown(File))
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	shown = || State.cells.desk.signal().map(|desk| desk.shown())

	## The open cards with text that nobody saved.
	changed_cards : Table(Str, Form) -> List(Str)
	changed_cards = |drafts| drafts.fold([], |names, name, card| if (State.is_changed(card)) names.append(name) else names)

	has_changes : () -> Signal(ctx, Bool)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	has_changes = || State.cells.drafts.signal().map(|drafts| !State.changed_cards(drafts).is_empty())

	## Whether edits wait that no job is going to save by itself.
	has_failed : People -> Bool
	has_failed = |desk| desk.waiting() > 0 and desk.trouble() != Fine

	## Make an edit. When no job can save it the directory opens in the same turn and
	## says so, because the card that closes can be the last window.
	edit : People, (People -> People) -> List(Engine.Write(_))
	edit = |before, change| State.at_desk(change).concat(if (State.has_failed(change(before))) [State.cells.directory_open.set(Bool.True)] else [])

	leave : Engine.Command -> List(Engine.Write(_))
	leave = |command| [State.cells.leaving.set(Dismissed), State.cells.quitting.post(command)]

	## The app's own choice of who is selected.
	alone : Shelf.Chosen, Desk.Alone -> Shelf.Chosen
	alone = |set, who| match who {
		Person(id) => set.only(RowSet.Rows.of([id]))
		Nobody => set.only(RowSet.Rows.of([]))
	}

	without : Shelf.Chosen, Shelf.Chosen -> Shelf.Chosen
	without = |set, gone| set.without(Shelf.rows_of(gone))
}

## A tag that is only half typed counts. Typing a value back leaves nothing to
## lose.
expect {
	typed = { ..State.blank_form, draft: { ..Contact.blank, city: "Oslo" } }
	!State.is_changed(State.blank_form)
		and State.is_changed(typed)
		and State.is_changed({ ..State.blank_form, typing: "fr" })
		and State.is_changed({ ..State.blank_form, tags: ["Friend"] })
		and !State.is_changed({ ..typed, draft: { ..typed.draft, city: "" } })
}
