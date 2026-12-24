## Browse, edit and exchange an address book. Start at main for the program and
## its window, then read Directory for the panes, Editor for the form and
## effect_sites for the jobs. The book is in SQLite: Shelf runs its statements,
## and the logic package holds the pure decisions.
app [grants, main] {
	logic: "../logic/main.roc",
	parser: "https://github.com/lukewilliamboswell/roc-parser/releases/download/8.0.0/QPjv6NUUjYwRwr35Xfj1pjfTLRMre7ZnWq2zyQpxs7M.tar.zst",
	pf: platform "../../../platform/main.roc",
}
import logic.Cards
import logic.Desk
import pf.App
import pf.Engine exposing [Elem, File, Signal, Table]
import pf.Format
import pf.Files
import pf.Grants
import pf.RowSet
import pf.Print
import pf.Ui
import pf.Worker
import Directory
import Editor
import Shelf
import State

## The book is a database of the app's own, which jobs in the worker pool use.
## A person gives the vCards to import, says where to save an export, and prints
## through the panel of macOS.
grants = Grants.use([Grants.workers, Grants.sqlite, Grants.files, Grants.print])

expect Grants.check(grants) == Ok({})

## The committed cards stay in the database. The page holds the rows near those
## in sight and the card beside them, and `Desk` says what to ask for next.
## A form edits a draft. So the page stays quick however many people there are.
main : Engine.Program(_)
main = Engine.program_store({ storage_keys: ["book"] }, start, |boot| view(boot.region))
	.with_workers([Shelf.ask.registration(), Shelf.import_cards.registration(), Shelf.export_file.registration(), Shelf.drop_file.registration()])

## The number of the book is 1 until a person starts a new one beside a
## damaged one.
start : Engine.Boot -> Engine.Store(_, _)
start = |boot| State.store.with_initial(State.cells.book, U64.from_str(Engine.boot_storage(boot, "book") ?? "") ?? 1).sending(senders(boot.region))

view : Format.Region -> Elem(Engine.StoreRoot(_))
view = |region| Ui.windows(
	[
		# The directory has the whole menu bar. Without it, an open card can still be printed.
		Engine.when(State.cells.directory_open.signal(), || directory_window(region), || Ui.menu_bar({ file: [print_item()] }, [])),
		Editor.windows(),
	].concat(effect_sites()),
)

## The directory stays open while cards are being edited. It opens again when an
## edit fails, to say so. An edit that waits for a job to end is no reason to ask.
##
## A quit asks the windows that are `edited`. This one is the last of them: what
## a card saves on the way can still fail, and the alert here is the one that can
## end the app. A close with open questions and changed cards takes the same way.
directory_window : Format.Region -> Elem(Engine.StoreRoot(_))
directory_window = |region|
	Ui.window(
		{
			title: Engine.const(Title("Contacts")),
			focus_name: Named("directory"),
			on_activate: Handle(Engine.handle(|_| [State.cells.cards.update(|cards| cards.step(Leave))])),
			startup: { size: Size({ width: 1080, height: 620 }) },
			status_bar: StatusBar(status_bar(region)),
			edited: open_questions().map2(State.has_changes(), |questions, typed| !questions.is_empty() and !typed),
			close: Handle(
				Engine.handle_by(
					open_questions().map2(State.has_changes(), |questions, typed| { questions, typed }),
					|{ questions, typed }, _| if (questions.is_empty()) [State.cells.directory_open.set(Bool.False)] else if (typed) State.leave(App.quit()) else [State.cells.leaving.set(Presented)],
				),
			),
		},
		Ui.panes(
			{
				sidebar: Pane({ width: Between({ min: 180, max: 320 }) }, Directory.sidebar(region)),
				remember: Remember("contacts"),
			},
			content(region),
		),
	)

# tag::contact-content[]
## The people beside the card, under the toolbar. A vCard can be dropped anywhere
## on them. The menu bar has the commands too.
content : Format.Region -> Elem(Engine.StoreRoot(_))
content = |region|
	Ui.vstack(
		{ align: Fill },
		[
			Ui.toolbar(
				{},
				[
					Ui.toolbar_toggle_sidebar(),
					Ui.toolbar_sidebar_separator(),
					Ui.toolbar_button({ title: "New Contact", on_run: Editor.new_contact(), icon: Symbol("plus") }, { key: "new" }),
					Ui.toolbar_button({ title: "Delete", on_run: Directory.delete_chosen(), icon: Symbol("trash"), enabled: has_card() }, { key: "delete" }),
					Ui.toolbar_flexible_space(),
					# tag::contact-search[]
					Ui.toolbar_search(
						State.cells.desk.signal().map(|desk| desk.wanted().question.search),
						{
							label: "Search contacts",
							placeholder: "Name, company or city",
							on_input: Engine.handle(|typed| State.at_desk(|desk| desk.search(typed))),
						},
					),
					# end::contact-search[]
				],
			),
			Ui.menu_bar(
				{
					file: [
						Ui.menu_action({ title: "New Contact", on_run: Editor.new_contact(), key: Key(Ui.command_key("n")) }),
						Ui.menu_separator(),
						Ui.menu_action({
							title: "Import…",
							on_run: Engine.handle(|_| [State.cells.panel_open.set(Bool.True), State.cells.picking.post({})]),
							# One import at a time, and no second panel. A dropped file hears why it must wait.
							enabled: State.cells.desk.signal().map2(State.cells.panel_open.signal(), |desk, is_open| desk.is_numbered() and !desk.is_importing() and !is_open),
						}),
						Ui.menu_action({ title: "Export vCard…", on_run: Engine.handle(|_| request_export(VCardFile)) }),
						# What a drag of the selected people gives, for the keyboard.
						Ui.menu_action({ title: "Export Selected…", on_run: export_selected(), enabled: has_card() }),
						Ui.menu_action({ title: "Export CSV…", on_run: Engine.handle(|_| request_export(CsvFile)) }),
						Ui.menu_separator(),
						print_item(),
					],
				},
				[],
			),
			# The Delete key and Edit > Delete, only while this window is in front.
			Ui.edit_command(Delete, { on_run: Directory.delete_chosen(), enabled: has_card() }),
			Ui.drop_zone(
				{ on_drop: Engine.handle_by(at_import(), receive), padding: Zero, height: Fill },
				Ui.split(
					{ opening_primary: 560, min_primary: 300, min_secondary: 240, remember: Remember("contacts-card") },
					{ primary: Directory.table(), secondary: Directory.card(region) },
				),
			),
			desk_notes(),
			unsaved_alert(),
			Directory.delete_alert(region),
			Editor.sheet(),
		],
	)

# end::contact-content[]

# tag::contact-print[]
## Print the card in front as it is, or the list as the person sees it now. A list
## can be long, so a job describes it.
print_item : () -> Elem(Engine.StoreRoot(_))
print_item = || {
	at = State.cells.cards.signal().map2(State.cells.drafts.signal(), |cards, drafts| { target: cards.for_print(), drafts })
	Ui.menu_action({
		title: "Print…",
		key: Key(Ui.command_key("p")),
		enabled: at.map(|{ target, .. }| target != Nothing),
		on_run: Engine.handle_by(
			at,
			|{ target, drafts }, _| match target {
				Card(id) => drafts.get(Cards.name(Contact(id))).map_ok(|form| [State.print(Editor.on_paper(form))]) ?? []
				People => State.at_desk(|desk| desk.print())
				Nothing => []
			},
		),
	})
}

# end::contact-print[]

## Whether the page shows somebody who is selected.
has_card : () -> Signal(ctx, Bool)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
has_card = || State.shown().map(|{ card, .. }| card != Nobody)

## How many people the list has, and what the files came to.
status_bar : Format.Region -> Elem(Engine.StoreRoot(_))
status_bar = |region| Ui.hstack(
	{ spacing: 8, align: Center, width: Fill },
	[
		Ui.text(State.shown().map(|{ is_ready, people, total, .. }| if (is_ready) "${Format.integer(people, region)} of ${Format.integer(total, region)}" else ""), { style: Caption1, color: SecondaryLabel, design: MonospacedDigits }),
		# tag::import-bar[]
		# Only this bar reads the cell, so a report draws nothing else.
		Engine.when(State.cells.read.signal().map(|read| read != Idle), || Ui.progress_bar(State.cells.read.signal(), { label: "Import", size: Small, width: Fixed(160) }), Ui.empty),
		# end::import-bar[]
		Engine.when(
			{ desk: State.cells.desk.signal(), papers: State.cells.papers.signal(), now: State.cells.printing.signal() }.Engine.Signal.map(|{ desk, papers, now }| desk.is_printing() or papers.len() > State.on_the_way(papers, now).len()),
			|| Ui.hstack(
				{ spacing: 8, align: Center },
				[
					Ui.text("Preparing the pages…", { style: Caption1 }),
					Ui.button("Stop", { on_press: Engine.handle_by(State.cells.papers.signal().map2(State.cells.printing.signal(), |papers, now| (papers, now)), |(papers, now), _| stop_printing(papers, now)), size: Small }),
				],
			),
			Ui.empty,
		),
		# Nobody can take these pages back, so there is no Stop.
		Engine.when(State.cells.printing.signal().map(|now| now != NotYet), || Ui.text(State.cells.printing.signal().map(pages_text), { style: Caption1, design: MonospacedDigits }), Ui.empty),
		Ui.text(State.cells.notice.signal(), { style: Caption1, overflow: Wrap, width: Fill }),
		Engine.when(State.cells.unsure.signal().map(State.is_unsure), || Ui.button("Import Again", { on_press: Engine.handle_by(State.cells.unsure.signal(), |ended, _| import_again(ended)), size: Small }), Ui.empty),
	],
)

## Say what waits and what failed. An edit stays at the desk until the book has
## it, so nothing is lost when the disk is full.
desk_notes : () -> Elem(Engine.StoreRoot(_))
desk_notes = || {
	note = State.cells.desk.signal().map(note_of)
	Engine.when(
		note.map(|{ text, .. }| !text.is_empty()),
		|| Ui.hstack(
			{ spacing: 8, align: Center, padding: All(8) },
			[
				Ui.text(note.map(|{ text, .. }| text), { style: Caption1, overflow: Wrap, width: Fill }),
				Engine.when(note.map(|{ offer, .. }| offer == Again), || Ui.button("Try Again", { on_press: Engine.handle(|_| State.at_desk(|desk| desk.again())), size: Small }), Ui.empty),
				Engine.when(note.map(|{ offer, .. }| offer == NewBook), || Ui.button("Start a New Address Book", { on_press: Engine.handle(|_| [State.cells.book.update(|number| number + 1)].concat(State.at_desk(|desk| desk.start_over(State.alone)))), size: Small }), Ui.empty),
			],
		),
		Ui.empty,
	)
}

note_of : State.People -> { text : Str, offer : [Nothing, Again, NewBook] }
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

## What the person must read before the app may end: edits that failed, and an
## import of which nobody knows whether it happened.
open_questions : () -> Signal(ctx, List({ text : Str, detail : Str }))
	where [ctx.store : () -> Engine.Reach(ctx, _)]
open_questions = || State.cells.desk.signal().map2(
	State.cells.unsure.signal(),
	|desk, unsure| {
		(if (State.has_failed(desk)) [{ text: note_of(desk).text, detail: "If you quit now, the changes are lost." }] else []).concat(
			if (!State.is_unsure(unsure)) [] else [{ text: "The last import may be in the book or not.", detail: "Import Again adds nobody twice. After you quit, importing the file adds everybody once more." }],
		)
	},
)

## Shown when the person closes the directory or quits with open questions. Every
## card was asked by then. If somebody typed in one since, the app stays, and that
## card asks.
unsaved_alert : () -> Elem(Engine.StoreRoot(_))
unsaved_alert = || Ui.alert(
	open_questions().map(|questions| Str.join_with(questions.map(|{ text, .. }| text), " ")),
	{
		presentation: State.cells.leaving.signal(),
		detail: open_questions().map(|questions| Str.join_with(questions.map(|{ detail, .. }| detail), " ")),
		style: Warning,
		buttons: [
			{ title: "Don’t Quit", role: Cancel, on_press: Engine.handle(|_| State.leave(App.cancel_quit())) },
			{ title: "Quit Anyway", role: Destructive, on_press: Engine.handle_by(State.cells.drafts.signal(), |drafts, _| quit_anyway(State.changed_cards(drafts))) },
		],
	},
)

quit_anyway : List(Str) -> List(Engine.Write(_))
quit_anyway = |typed| if typed.is_empty() {
	State.leave(App.quit_now())
} else {
	State.leave(App.cancel_quit()).append(Editor.ask_first(typed))
}

# tag::contact-worker-sites[]
## Keep the effect sites mounted even when the directory closes ahead of an
## editor. `ask` has the database while it runs, and its answer brings it back.
effect_sites : () -> List(Elem(Engine.StoreRoot(_)))
effect_sites = || [
	# The jobs save what waits, and a quit waits for them. This is for what
	# failed or nobody knows, and for what is typed in an open card.
	Engine.guard_leave({ desk: State.cells.desk.signal(), questions: open_questions(), typed: State.has_changes() }.Engine.Signal.map(|{ desk, questions, typed }| desk.waiting() > 0 or !questions.is_empty() or typed)),
	Engine.watch_latest(
		{ job: State.cells.desk.signal().map(|desk| desk.job()), book: State.cells.book.signal() }.Engine.Signal,
		|{ job, book }| match job {
			NoJob => []
			Job({ request, .. }) => [Shelf.ask.ask({ name: Shelf.name_of(book), request })]
		},
		Engine.react_by(State.cells.cards.signal().map2(State.cells.desk.signal(), |cards, desk| (cards, desk)), |(cards, desk), _, result| answered(cards, desk, result)),
	),
	Engine.watch_changes(State.cells.book.signal(), |number| [Engine.command(Engine.storage_set(Local, { key: "book", value: number.to_str() }))], Engine.ignore({})),
	Engine.watch_latest(
		{ export: State.cells.desk.signal().map(|desk| desk.exporting()), book: State.cells.book.signal() }.Engine.Signal,
		|{ export, book }| match export {
			NoExport => []
			Export({ file, .. }) => {
				task = match file.goes_to {
					Panel => Shelf.export_file
					Drop(_) => Shelf.drop_file
				}
				[task.ask({ name: Shelf.name_of(book), export: file })]
			}
		},
		Engine.react_by(State.cells.drops.signal(), |drops, { export, .. }, answer| exported(drops, export, answer)),
	),
	# One print after the other. `Print.show` measures the document before its panel
	# opens, and Stop takes it out of `papers`, which cancels that. It says how far the
	# pages are once the person has pressed Print.
	# tag::print-site[]
	Engine.watch_latest(
		State.cells.papers.signal().map(|papers| papers.first()),
		|first| match first {
			Ok({ paper: { document, title, orientation, .. }, .. }) => [Print.show(document, { title, orientation })]
			Err(_) => []
		},
		Engine.react(|first, answer| printed(first.map_ok(|{ paper, .. }| paper.notice) ?? "", answer))
			.with_progress({ every_ms: 100 }, Engine.react_progress(|_, { done, total, .. }| [State.cells.printing.set(Page({ done, total }))])),
	),
	# end::print-site[]
]

# end::contact-worker-sites[]

# tag::contact-senders[]
## What sends each outbox, for as long as the app runs.
senders : Format.Region -> List(Engine.StoreSender(_))
senders = |region| [
	State.cells.focusing.sent_by(Engine.on_post(|name| [Engine.command(Focus(name))], Engine.ignore({}))),
	State.cells.quitting.sent_by(Engine.on_post(|command| [Engine.command(command)], Engine.ignore({}))),
	State.cells.picking.sent_by(
		Engine.on_post(
			|_| [Files.pick_files({ filters: ["vcf"] })],
			Engine.react_by(
				at_import(),
				|held, _, answer| [State.cells.panel_open.set(Bool.False)].concat(
					match answer {
						Ok(PickedFiles(received)) => receive(held, received)
						Ok(Canceled) => []
						Err(_) => [State.cells.notice.set("The panel could not open. Drop the vCard on the list instead.")]
					},
				),
			),
		),
	),
	# tag::import-site[]
	State.cells.importing.sent_by(
		Engine.on_post_by(
			State.cells.book.signal(),
			|book, { file, first }| [Shelf.import_cards.ask({ name: Shelf.name_of(book), file, first })],
			Engine.react(|asked, answer| imported(region, asked, answer))
				.with_progress({ every_ms: 100 }, Engine.react_progress(|_, { done, total, .. }| [State.cells.read.set(share_of(done, total))])),
		),
	),
	# end::import-site[]
	State.cells.saving.sent_by(
		Engine.on_post(
			|file| [Files.save_file(file, { suggested_name: file.name() })],
			Engine.react_by(State.cells.left_out.signal(), |left_out, _, answer| saved(left_out, answer)),
		),
	),
	State.cells.dropping.sent_by(Engine.on_post(|{ place, made, .. }| [Files.finish_drop(place, made)], Engine.react(dropped))),
]

# end::contact-senders[]

## Take the rows and the database back, and send what came up meanwhile. A job
## that ended without the database has closed it, and the next one opens it.
## When something failed the directory says so, also if only cards were open.
answered : Cards, State.People, Try(Shelf.Answer, Worker.Error(Shelf.Failure)) -> List(Engine.Write(_))
answered = |cards, desk, result| {
	(after, more) = match result {
		Ok(answer) => (
			# A double-click that the page could not decide opens its card now.
			Directory.opened_in(desk, answer.chosen).fold(desk.answer(answer, Directory.settled), |now, id| now.open(id)),
			Editor.show_found(cards, desk.opened(answer))
				.append(
					match answer.companies {
						These(all) => [State.cells.companies.set(all)]
						Unchanged => []
					},
				)
				.append(if (answer.said.is_empty()) [] else [State.cells.notice.set(Str.join_with(answer.said, " ")), State.cells.directory_open.set(Bool.True)])
				.append(if (answer.made.changed) [State.cells.notice.set("The contacts changed, so the last click selected nobody. Select the contact again.")] else []),
		)
		Err(Failed(Damaged)) => (desk.lost(Damaged), [])
		Err(Failed(NotOpened(why))) => (desk.lost(Why(why)), [])
		Err(_) => (desk.lost(Why("The address book closed.")), [])
	}
	[State.cells.desk.set(after)]
		.concat(more.join())
		.concat(if (after.trouble() == Fine) [] else [State.cells.directory_open.set(Bool.True)])
}

at_import : () -> Signal(ctx, { desk : State.People, unsure : State.Outcome })
	where [ctx.store : () -> Engine.Reach(ctx, _)]
at_import = || State.cells.desk.signal().map2(State.cells.unsure.signal(), |desk, unsure| { desk, unsure })

## Send one picked or dropped file at a time to the import job. A stopped or
## failed import leaves the book as it was. While nobody knows how the last one
## ended there is no other: with the same file it would add everybody twice.
receive : { desk : State.People, unsure : State.Outcome }, Engine.Received -> List(Engine.Write(_))
receive = |{ desk, unsure }, { files, refused, .. }|
	if !desk.is_numbered() {
		[State.cells.notice.set("The address book is still opening. Import the file again in a moment.")]
	} else if desk.is_importing() {
		[State.cells.notice.set("Wait for the current import to finish.")]
	} else if State.is_unsure(unsure) {
		[State.cells.notice.set("The last import may be in the book or not, so import it again first. Nobody is added twice.")]
	} else if refused > 0 {
		[State.cells.notice.set("Could not get or read the file. Choose a readable vCard no larger than 256 MiB.")]
	} else {
		match files {
			[file] => {
				(waiting, first) = desk.import_from(file.size())
				[State.cells.desk.set(waiting), State.cells.importing.post({ file, first }), State.cells.read.set(Indeterminate), State.cells.notice.set("Importing vCard…")]
			}
			[] => []
			_ => [State.cells.notice.set("Could not import multiple files at once, so choose one vCard.")]
		}
	}

## The rows are read again once, with all the new people. A job that ended
## without an answer can have kept them, so the page offers to ask again.
imported : Format.Region, State.Import, Try(U64, Worker.Error(Shelf.ImportError)) -> List(Engine.Write(_))
imported = |region, asked, answer| {
	# A job that did not look at the book leaves the question of an earlier one.
	(text, ended) = match answer {
		Ok(count) => (if (count == 1) "Imported 1 contact." else "Imported ${Format.integer(count, region)} contacts.", |_| Known)
		Err(Lost(_)) => ("The import stopped, and its contacts may be in the book or not. Import again to be sure. Nobody is added twice.", |_| Unsure(asked))
		Err(Failed(NotSeen(why))) => ("${why} Import again to be sure that the contacts are there. Nobody is added twice.", still_open)
		Err(Failed(error)) => (import_problem(Failed(error)), |_| Known)
		Err(error) => (import_problem(error), still_open)
	}
	State.at_desk(|desk| desk.import_over())
		.concat([State.cells.read.set(Idle), State.cells.notice.set(text), State.cells.unsure.update(ended)])
		.concat(if (answer.is_ok()) [] else [State.cells.directory_open.set(Bool.True)])
}

share_of : U64, [Known(U64), Unknown] -> Ui.Progress
share_of = |completed, whole| match whole {
	Known(total) => Determinate({ completed, total })
	Unknown => Indeterminate
}

still_open : State.Outcome -> State.Outcome
still_open = |before| match before {
	AskedAgain(asked) => Unsure(asked)
	_ => before
}

import_again : State.Outcome -> List(Engine.Write(_))
import_again = |ended| match ended {
	Unsure(asked) => State.at_desk(|desk| desk.import_again()).concat([State.cells.importing.post(asked), State.cells.unsure.set(AskedAgain(asked)), State.cells.read.set(Indeterminate), State.cells.notice.set("Importing vCard…")])
	_ => []
}

## Turn each import failure into a sentence shown in the status bar.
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
request_export : [VCardFile, CsvFile, Pages] -> List(Engine.Write(_))
request_export = |kind| start_export({ kind, whom: Everyone, goes_to: Panel })

start_export : Desk.Export(Shelf.Chosen) -> List(Engine.Write(_))
start_export = |export| State.at_desk(|desk| desk.export(export)).append(State.cells.notice.set("Preparing export…"))

export_selected : () -> Engine.HandlerOf(ctx, payload)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
export_selected = || Engine.handle_by(
	State.cells.desk.signal(),
	|desk, _| match desk.chosen().rows() {
		Ok(rows) => start_export({ kind: VCardFile, whom: Some({ chosen: RowSet.none().only(rows), question: desk.wanted().question }), goes_to: Panel })
		Err(_) => [State.cells.notice.set("The last click is not decided, so nobody was exported. Select the contacts again.")]
	},
)

## Hand on what the job made, or show the build failure.
exported : State.Drops, Desk.Exporting(Shelf.Chosen), Try(Shelf.Exported, Worker.Error(Shelf.ExportError)) -> List(Engine.Write(_))
exported = |drops, export, answer| State.at_desk(|desk| desk.export_over()).concat(
	match export {
		Export({ file: { kind: Pages, .. }, .. }) => on_paper(answer)
		_ => as_file(drops, export, answer)
	},
)

## Hand a document to the print panel. Who is missing on paper is said beside the
## panel, so the person can still cancel.
on_paper : Try(Shelf.Exported, Worker.Error(Shelf.ExportError)) -> List(Engine.Write(_))
on_paper = |answer| match answer {
	Ok({ made: Document(document), left_out: { contacts: left_out, .. } }) => {
		notice = if (left_out == 0) "" else if (left_out == 1) "The pages lack 1 contact that could not be read." else "The pages lack ${left_out.to_str()} contacts that could not be read."
		[
			State.print({ document, title: "Contacts", orientation: Landscape, notice }),
			State.cells.notice.update(|now| if (left_out == 0) now else notice),
		]
	}
	Err(Failed(TooLarge)) => not_printed(long_list)
	# The host could not write the document of the job.
	Err(Lost(Executor)) => not_printed(no_room)
	_ => not_printed(not_prepared)
}

long_list : Str
long_list = "The list is too long to print. Search for fewer people."

long_card : Str
long_card = "The card is too long to print. Shorten its note."

no_room : Str
no_room = "The pages could not be written, so nothing was printed. The disk may be full."

not_prepared : Str
not_prepared = "The pages could not be prepared, so nothing was printed."

no_print : Str
no_print = "macOS could not print. Try again or choose another printer."

## The directory comes forward and says so, also when a card was printed.
not_printed : Str -> List(Engine.Write(_))
not_printed = |why| [State.cells.notice.set(why), State.cells.directory_open.set(Bool.True), State.cells.focusing.post("directory")]

## Take away these notices of papers and what else is said of prints, but no other notice.
without_notices : List(Str) -> Engine.Write(_)
without_notices = |notices| State.cells.notice.update(|now| if (notices.concat([long_list, long_card, no_room, not_prepared, no_print]).contains(now)) "" else now)

## Stop ends every print that macOS does not have yet, and says no more about it.
stop_printing : List({ number : U64, paper : State.Paper }), State.Printing -> List(Engine.Write(_))
stop_printing = |papers, now| {
	kept = State.on_the_way(papers, now)
	still_true = kept.map(|{ paper, .. }| paper.notice)
	stopped = papers.drop_first(kept.len()).map(|{ paper, .. }| paper.notice).drop_if(|notice| still_true.contains(notice))
	State.at_desk(|desk| desk.stop_printing()).concat([State.cells.papers.set(kept), without_notices(stopped)])
}

pages_text : State.Printing -> Str
pages_text = |now| match now {
	NotYet => ""
	Page({ done, total: Known(all) }) => "Printing page ${done.to_str()} of ${all.to_str()}…"
	Page(_) => "Printing…"
}

expect pages_text(Page({ done: 0, total: Unknown })) == "Printing…"
expect pages_text(Page({ done: 3, total: Known(12) })) == "Printing page 3 of 12…"

## A print that went well, or that the person cancelled, takes only the notices of
## prints away.
printed : Str, Try(Print.Answer, Print.ShowError) -> List(Engine.Write(_))
printed = |notice, answer| [State.cells.papers.update(|waiting| waiting.drop_first(1)), State.cells.printing.set(NotYet)].concat(
	match answer {
		Ok(_) => [without_notices([notice])]
		Err(TooLarge) => not_printed(long_card)
		Err(_) => not_printed(no_print)
	},
)

## Hand a built file to the page's save queue or to the drop that waits for it, or
## show the build failure. Finder says nothing when there is no file, so the app
## does.
as_file : State.Drops, Desk.Exporting(Shelf.Chosen), Try(Shelf.Exported, Worker.Error(Shelf.ExportError)) -> List(Engine.Write(_))
as_file = |{ last, places }, export, answer| {
	(made, left_out, said) = match answer {
		Ok({ made: File(file), left_out: lost }) => (Ok(file), lost, "")
		Err(Failed(NobodyLeft)) => (Err(NoFile), { contacts: 0, photos: 0 }, "The selected contacts are no longer in the address book, so nothing was exported.")
		_ => (Err(NoFile), { contacts: 0, photos: 0 }, "The contacts could not be exported.")
	}
	handed_over = match export {
		Export({ file: { goes_to: Drop(number), .. }, .. }) => [
			State.cells.drops.set({ last, places: places.drop_if(|waiting| waiting.number == number) }),
		].concat(places.keep_if(|waiting| waiting.number == number).map(|{ place, .. }| State.cells.dropping.post({ place, made, left_out })))
		_ => match made {
			Ok(file) => [State.cells.saving.post(file), State.cells.left_out.set(left_out)]
			Err(NoFile) => []
		}
	}
	handed_over.append(State.cells.notice.set(said))
}

## People keep an export as a copy of the book, so it says what is not in it.
exported_text : Str, Desk.LeftOut -> Str
exported_text = |name, { contacts, photos }| {
	some = |count, thing| if (count == 0) [] else if (count == 1) ["1 ${thing}"] else ["${count.to_str()} ${thing}s"]
	unread = some(contacts, "contact").map(|text| "${text} that could not be read")
	lacks = some(photos, "photo").concat(unread)
	if (lacks.is_empty()) "Exported ${name}." else "Exported ${name} without ${Str.join_with(lacks, " and ")}."
}

expect exported_text("A.vcf", { contacts: 0, photos: 0 }) == "Exported A.vcf."
expect exported_text("A.vcf", { contacts: 1, photos: 0 }) == "Exported A.vcf without 1 contact that could not be read."
expect exported_text("A.vcf", { contacts: 2, photos: 1 }) == "Exported A.vcf without 1 photo and 2 contacts that could not be read."

## Say whether the dropped file is there. A failed export has said so already.
dropped : State.Dropped, Try({}, Files.FinishDropError) -> List(Engine.Write(_))
dropped = |{ made, left_out, .. }, answer| match (made, answer) {
	(Err(NoFile), _) => []
	(_, Ok({})) => [State.cells.notice.set(exported_text("Contacts.vcf", left_out))]
	(_, Err(DiskFull)) => [State.cells.notice.set("The disk is full, so the contacts were not exported. Free some space and try again.")]
	(_, Err(AccessDenied)) => [State.cells.notice.set("Contacts may not write there, so nothing was exported. Drop them in another folder.")]
	(_, Err(_)) => [State.cells.notice.set("The contacts could not be written there. Drop them in another folder.")]
}

## Say whether the user's file was saved, and what to do if it was not.
saved : Desk.LeftOut, Try(Files.SaveResult, Files.SaveError) -> List(Engine.Write(_))
saved = |left_out, answer| match answer {
	Ok(Saved(file)) => [State.cells.notice.set(exported_text(file.name(), left_out))]
	Ok(Canceled) => []
	Err(DiskFull) => [State.cells.notice.set("The disk is full, so the contacts were not exported. Free some space and try again.")]
	Err(AccessDenied) => [State.cells.notice.set("Contacts may not write there, so nothing was exported. Choose another folder.")]
	Err(_) => [State.cells.notice.set("The contacts could not be written there. Try again or choose another folder.")]
}
