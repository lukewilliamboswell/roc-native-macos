import logic.Book
import logic.Cards
import logic.Contact
import logic.Desk
import pf.Engine exposing [Elem, File, Signal]
import pf.Format
import pf.Files
import pf.RowSet
import pf.Ui
import Editor
import Shelf
import State

## The panes of the window: the companies in the sidebar, the people, and the card
## of the one who is selected. The book is in the database, so each pane shows what the last
## job answered, and `Desk` says what to ask for next.
Directory := [].{

	# tag::contact-sidebar[]
	## Everyone, and the largest companies. The job picks and counts them, so the page
	## has at most 100. They have a cell of their own, and `Engine.derive` lets only a
	## new total or another choice through. So the list does nothing when a person types.
	sidebar : Format.Region -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	sidebar = |region| Engine.derive(
		State.cells.desk.signal().map(
			|desk| {
				{ total, is_ready, .. } = desk.shown()
				{ chosen: desk.wanted().question.group, total, is_ready }
			},
		),
		|book| Ui.list(
			{ label: "Groups", style: SourceList, width: Fill, height: Fill },
			Engine.each(
				book.map2(State.cells.companies.signal(), groups).map(|found| Engine.Rows.distinct(found, |{ group, .. }| Str.inspect(group))),
				|line| {
					entry = line.item()
					Ui.row(
						{
							selected: entry.map(|{ is_chosen, .. }| if (is_chosen) Selected else Unselected),
							on_select: Engine.handle_by(entry, |{ group, .. }, _| State.at_desk(|desk| desk.show_group(group))),
						},
						[
							Ui.text(entry.map(|{ name, .. }| name), { width: Fill, squeeze: Yield }),
							Ui.text(entry.map(|{ people, .. }| Format.integer(people, region)), { color: SecondaryLabel, digits: Monospaced }),
						],
					)
				},
			),
		),
	)

	# end::contact-sidebar[]

	# tag::contact-directory[]
	## The list holds the rows near those in sight, and asks for others as the
	## person scrolls. The group, the search and the order decide which rows there are.
	table : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	table = || {
		page = State.shown()
		Ui.overlay(
			{ horizontal: Center, vertical: Center, height: Fill },
			# Derived apart, so that a typed letter looks at no row.
			Engine.derive(
				page.map(|{ question, version, rows, start: first, lines, .. }| { question, version, total: rows, start: first, rows: lines }),
				people_list,
			),
			Engine.when(page.map(|{ is_ready, people, .. }| is_ready and people == 0), || nobody(page.map(|{ question: { search, .. }, .. }| search)), Ui.empty),
		)
	}

	## What the middle of a list without rows says. The headings stay, so nothing
	## moves when somebody comes back.
	nobody : Signal(ctx, Str) -> Elem(ctx)
	nobody = |search| {
		message = |symbol, title, hint| Ui.vstack(
			{ spacing: 6, align: Center },
			[
				Ui.image(symbol, { style: LargeTitle, scale: Large, color: TertiaryLabel }),
				Ui.text(title, { style: Headline, color: SecondaryLabel, overflow: Wrap, align: Center }),
				Ui.text(hint, { style: Subheadline, color: SecondaryLabel, overflow: Wrap, align: Center }),
			],
		)
		Engine.when(
			search.map(|typed| typed.trim().is_empty()),
			|| message("person.2", "No contacts yet", "Add one with File > New Contact, or drop a vCard here."),
			|| message("magnifyingglass", search.map(|typed| "No contacts match “${typed.trim()}”"), "Check the spelling or try another search."),
		)
	}

	# end::contact-directory[]

	## The preview describes the selected people that the search lets the person
	## see. The job that answered counted them, and read the card if it is one.
	card : Format.Region -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	card = |region| {
		chosen = State.shown().map(|now| now.card)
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
					|| selection_summary(region, chosen),
					|| detail(chosen),
				),
			),
		)
	}

	## Ask before the selected people go that the page lets the person see. While a
	## click waits for its row, nobody knows whom the person means, so ask about no one.
	delete_chosen : () -> Engine.HandlerOf(ctx, payload)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	delete_chosen = || Engine.handle_by(
		State.cells.desk.signal(),
		|desk, _| match desk.chosen().rows() {
			Ok(rows) => ask_about(rows)
			Err(Waiting) => [State.cells.notice.set("The last click is not decided yet, so nobody was deleted. Try again in a moment.")]
			Err(RowsChanged) => [State.cells.notice.set("The contacts changed under the last click, so nobody was deleted. Select the contact again.")]
		},
	)

	# tag::contact-question[]
	## The one question before people go from the directory, however the person asked for
	## it. The desk holds whom it is about. Return chooses the first button.
	delete_alert : Format.Region -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	delete_alert = |region| {
		question = State.cells.desk.signal().map(|desk| desk.asking())
		Ui.alert(
			question.map(
				|asked| match asked {
					Delete({ count: 1, name, .. }) => "Delete “${name}”?"
					Delete({ count, .. }) => "Delete ${Format.integer(count, region)} contacts?"
					NoQuestion => ""
				},
			),
			{
				presentation: question.map(|asked| if (asked == NoQuestion) Dismissed else Presented),
				detail: Engine.const("You can’t undo this."),
				style: Warning,
				buttons: [
					{ title: "Cancel", role: Cancel, on_press: Engine.handle(|_| State.at_desk(|desk| desk.cancel())) },
					{ title: "Delete", role: Destructive, on_press: Engine.handle_by({ asked: question, drafts: State.cells.drafts.signal(), cards: State.cells.cards.signal() }.Engine.Signal, |{ asked, drafts, cards }, _| delete_people(asked, drafts, cards)) },
				],
			},
		)
	}

	# end::contact-question[]

	## What the job made of the selection, back on the page. What the person did
	## meanwhile stays.
	settled : Shelf.Chosen, { answer : Shelf.Chosen, alone : [Same, Alone(U64)] } -> Shelf.Chosen
	settled = |here, { answer, alone: who }| {
		set = here.answered(answer)
		match who {
			Alone(id) => State.alone(set, Person(id))
			Same => set
		}
	}

	## Who was opened with a double-click or Return. Somebody who waits to be deleted
	## has no card any more.
	opened_in : State.People, Shelf.Chosen -> List(U64)
	opened_in = |desk, set| set.opened().map(|{ row, .. }| row).drop_if(|id| desk.is_going(id))
}

groups : { chosen : Book.Group, total : U64, is_ready : Bool }, List(Book.Company) -> List({ group : Book.Group, name : Str, people : U64, is_chosen : Bool })
groups = |{ chosen, total, is_ready }, companies| {
	line = |group, name, people| { group, name, people, is_chosen: group == chosen }
	[line(Everyone, "All Contacts", total)]
		.concat((if (is_ready) companies else []).map(|{ name, people }| line(Company(Book.company_key(name)), name, people)))
}

people_list : Signal(ctx, Ui.ListPage(Book.Question, Book.Line)) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
people_list = |page| Ui.paged_list(
	{
		label: "Contacts",
		# From the answer, so the list goes to its top when the rows of a
		# new group or search arrive. An edit or a new order keeps the place.
		filter: page.map(|{ question: { group, search, .. }, .. }| "${Str.inspect(group)} ${search}"),
		section_headers: Floating,
		width: Fill,
		height: Fill,
		# tag::contact-columns[]
		columns: Columns([
			{ key: "name", heading: "Name", width: Points(155), sort: Sortable },
			{ key: "company", heading: "Company", width: Points(125), sort: Sortable },
			{ key: "city", heading: "City", width: Points(95), sort: Sortable },
			{ key: "email", heading: "Email", width: Fill, min_width: 175 },
		]),
		column_order: Reorderable,
		# Save the user's column widths and order across launches.
		remember: Remember("contacts"),
		sort: State.cells.order.signal(),
		on_sort: Handled(Engine.handle(|requested| [State.cells.order.set(requested)].concat(State.at_desk(|desk| desk.sort(directory_order(requested), is_grouped(requested)))))),
		# end::contact-columns[]
	},
	{
		page,
		key: line_key,
		on_window: Engine.handle(|asked| State.at_desk(|desk| desk.scroll(asked))),
		# The set takes each click and key press. Those about rows that the page
		# does not have wait in it for the next job.
		selection: SelectMany({
			chosen: State.cells.desk.signal().map(|desk| desk.chosen()),
			line: |line| match line {
				Person({ id, .. }) => Row(id)
				Letter(_) => Heading
			},
			on_gesture: Engine.handle(|gesture| State.at_desk(|desk| chosen_by(desk, gesture))),
			# tag::contact-drag[]
			# The file is made after the drop, by a job. The name has to be there
			# before, so it says nothing about who is in the file.
			drag_out: DragOut({
				name: Engine.const("Contacts.vcf"),
				on_drop: Engine.handle_by(State.cells.drops.signal(), |drops, { dragged, place }| dropped(drops, dragged, place)),
			}),
			# end::contact-drag[]
			# tag::contact-menu[]
			# A group or a search can hide selected people, whom Delete leaves alone. So the
			# title has no number, and the question has it.
			menu: |rows| [
				Ui.menu_action({
					title: "Delete",
					on_run: Engine.handle_by(rows, |these, _| ask_about(these)),
				}),
			],
			# end::contact-menu[]
		}),
	},
	row,
)

# tag::contact-drop[]
## Somebody waits for a vCard of the people who were selected when the drag
## began. The export waits at the desk for the edits before it. A search can hide
## some of the people, and the question leaves them out.
dropped : State.Drops, Try(RowSet.Dragged(Book.Question), [Waiting, RowsChanged]), Files.DropPlace -> List(Engine.Write(_))
dropped = |{ last, places }, dragged, place| match dragged {
	Ok({ rows, question }) => {
		number = last + 1
		[
			State.cells.drops.set({ last: number, places: places.append({ number, place }) }),
			State.cells.notice.set("Preparing export…"),
		].concat(State.at_desk(|desk| desk.export({ kind: VCardFile, whom: Some({ chosen: RowSet.none().only(rows), question }), goes_to: Drop(number) })))
	}
	Err(_) => [
		State.cells.dropping.post({ place, made: Err(NoFile), left_out: { contacts: 0, photos: 0 } }),
		State.cells.notice.set("The contacts changed while you dragged them, so there is no file. Drag them again."),
	]
}

# end::contact-drop[]

chosen_by : State.People, RowSet.Gesture(Book.Question) -> State.People
chosen_by = |desk, gesture| {
	now = desk.chosen().asked(gesture)
	desk.choose(now, Directory.opened_in(desk, now))
}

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
field : Desk.Card(File), (Contact -> Str) -> Str
field = |chosen, read| match chosen {
	One({ contact, .. }) => read(contact)
	_ => ""
}

## Show the committed card, with a button to edit it.
detail : Signal(ctx, Desk.Card(File)) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
detail = |chosen|
	Ui.vstack(
		{ spacing: 11, align: Fill, width: Fill },
		[
			Ui.hstack(
				{ spacing: 10, align: Center },
				[
					Editor.portrait(
						chosen.map(
							|selection| match selection {
								One({ photo, .. }) => photo
								_ => NoPhoto
							},
						),
						# The name is beside it.
						Engine.const(Decorative),
						Engine.handle_by(
							{ chosen, desk: State.cells.desk.signal() }.Engine.Signal,
							|at, why| photo_not_shown(at, why),
						),
					),
					Ui.text(chosen.map(|s| field(s, |c| c.name)), { style: Title1, weight: Semibold, width: Fill, overflow: Wrap }),
				],
			),
			tag_chips(chosen),
			Ui.divider(),
			# Each symbol is the label of its value. The grid gives all values one edge.
			Ui.form_grid(
				{ columns: [Center, Fill], column_spacing: 9, row_spacing: 11, width: Fill },
				[
					detail_line("building.2", "Company", chosen.map(|s| field(s, |c| c.company))),
					detail_line("envelope", "Email", chosen.map(|s| field(s, |c| c.email))),
					detail_line("phone", "Phone", chosen.map(|s| field(s, |c| c.phone))),
					detail_line("mappin.and.ellipse", "City", chosen.map(|s| field(s, |c| c.city))),
					detail_line("note.text", "Note", chosen.map(|s| field(s, |c| c.note))),
				],
			),
			Ui.spacer(),
			Ui.button("Edit", { on_press: Engine.handle_by(State.cells.cards.signal().map2(chosen, |cards, selection| (cards, selection)), |(cards, selection), _| Editor.edit_contact(cards, selection)) }),
		],
	)

## Say that the photo is not shown, and give the card the one back that it had if Save
## was faster than the look at the new one. A file that could not be read can still be a
## good photo that the book has already, as when the person ejected its disk after Save.
photo_not_shown : { chosen : Desk.Card(File), desk : State.People }, Ui.PictureFailure -> List(Engine.Write(_))
photo_not_shown = |{ chosen, desk }, why| match chosen {
	One({ id, contact, .. }) => match (why, desk.replaced_photo(id)) {
		(Unreadable, _) => [State.cells.notice.set("The photo of ${contact.name} could not be read.")]
		(_, Ok(before)) => {
			photo = match before {
				NoPhoto => NoPhoto
				Photo(file) => Photo(file)
			}
			[State.cells.notice.set("macOS can’t show the new photo of ${contact.name}, so it was not kept.")]
				.concat(State.edit(desk, |now| now.put(Known(id), { contact, photo }, State.alone)))
		}
		_ => [State.cells.notice.set("macOS can’t show the photo of ${contact.name}. Choose another one in the card.")]
	}
	_ => []
}

## Several cards share a count.
selection_summary : Format.Region, Signal(ctx, Desk.Card(File)) -> Elem(ctx)
selection_summary = |region, chosen| Ui.text(
	chosen.map(
		|state| match state {
			Several(count) => "${Format.integer(count, region)} contacts selected"
			_ => ""
		},
	),
	{ style: Title2, weight: Semibold },
)

## Ask about these people, except those that the group or the search hides.
ask_about : RowSet.Rows -> List(Engine.Write(_))
ask_about = |rows| State.at_desk(|desk| desk.ask_to_drop(RowSet.none().only(rows)))

## Delete the people of the question. Their cards close, unless somebody typed in one.
## Saving that one brings the person back.
delete_people = |asked, drafts, cards| match asked {
	NoQuestion => []
	Delete({ people, .. }) => {
		closed = cards.keys().keep_oks(
			|key| match key {
				Contact(id) if people.contains(id) and !(drafts.get(Cards.name(key)).map_ok(State.is_changed) ?? Bool.False) => Ok(id)
				_ => Err(Stays)
			},
		)
		closed.map(Editor.close_deleted).join().concat(State.at_desk(|desk| desk.confirm(State.without)))
	}
}

# tag::contact-tags[]
## Each category takes only its natural width. A narrow card gives the
## remaining tags another line, in the same reading order.
tag_chips : Signal(ctx, Desk.Card(File)) -> Elem(ctx)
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
		|| Ui.form_row([Ui.image(symbol, { description: Described(label), color: SecondaryLabel }), Ui.text(value, { overflow: Wrap, width: Fill })]),
		|| Ui.empty(),
	)
