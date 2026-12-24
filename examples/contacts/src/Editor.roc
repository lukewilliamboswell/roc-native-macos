import logic.Cards
import logic.Contact
import logic.Desk
import logic.Book
import logic.Tags
import pf.App
import pf.Engine exposing [Elem, Signal]
import pf.Print
import pf.Ui
import Shelf
import State

## The cards that a person writes: a sheet for a new contact, and a window for
## each one that is being edited. All of them use `form`.
Editor := [].{

	# tag::contact-windows[]
	## The store owns the open keys. Engine.each keeps a surviving card window
	## mounted while other rows enter or leave. Its windows can also be tabs of
	## one, by the Window menu or by the person's setting.
	windows : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	windows = || {
		drafts = Engine.keyed_table(State.cells.drafts, |held| held ?? State.blank_form)
		Engine.each(
			State.cells.cards.signal().map(|cards| Engine.Rows.distinct(cards.keys().drop_if(|key| key == Blank), Cards.name)),
			|opened| card_window(opened.item(), drafts.select()),
		)
	}

	# end::contact-windows[]

	# tag::contact-sheet[]
	## A new contact is a sheet of the directory. What is typed in it lasts until
	## the person saves or cancels.
	sheet : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	sheet = || Ui.sheet(
		{
			presentation: State.cells.cards.signal().map(|cards| if (cards.keys().contains(Blank)) Presented else Dismissed),
			on_cancel: Engine.handle(|_| close_editor(Blank)),
			label: "New Contact",
		},
		Ui.vstack(
			{ padding: All(20), width: Fixed(440) },
			[form(Engine.const(Blank), State.cells.drafts.signal().map(|drafts| drafts.get(Cards.name(Blank)) ?? State.blank_form))],
		),
	)

	# end::contact-sheet[]

	## Bring the directory forward, with an empty sheet unless one is open. The name
	## comes first in it.
	new_contact : () -> Engine.HandlerOf(ctx, payload)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	new_contact = || Engine.handle_by(State.cells.cards.signal(), |cards, _| [State.cells.focusing.post("directory"), State.cells.focusing.post(field_name(Blank, "Name"))].concat(if (cards.keys().contains(Blank)) [] else open_editor(cards, Blank, State.blank_form)))

	## Copy the committed values only when the card first opens.
	edit_contact : Cards, Desk.Card -> List(Engine.Write(_))
	edit_contact = |cards, chosen| match chosen {
		One(found) => open_editor(cards, Contact(found.id), editor_of(found))
		_ => []
	}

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

	## A card on paper, with what is typed in it now. A field without text is left out.
	on_paper : State.Form -> State.Paper
	on_paper = |{ title, draft, tags, .. }| {
		name = if (draft.name.trim().is_empty()) title else draft.name
		fields = [("Company", draft.company), ("Email", draft.email), ("Phone", draft.phone), ("City", draft.city), ("Tags", Str.join_with(tags, ", ")), ("Note", draft.note)]
		{
			title: name,
			orientation: Portrait,
			notice: "",
			document: Print.of([Heading(name), Print.rows([{ heading: "", cell: |(label, _)| label }, { heading: "", cell: |(_, text)| text, share: 5 }], fields.drop_if(|(_, text)| text.is_empty()))]),
		}
	}

	close_deleted : U64 -> List(Engine.Write(_))
	close_deleted = |id| [
		State.cells.cards.update(|cards| cards.step(Delete(id))),
		State.cells.drafts.update(|table| table.remove(Cards.name(Contact(id)))),
		State.cells.desk.update(|desk| desk.type_tag("")),
	]

	## Ask about these cards before anything closes them.
	ask_first : List(Str) -> Engine.Write(_)
	ask_first = |names| State.cells.drafts.update(|drafts| names.fold(drafts, |asked, name| asked.update(name, |e| { ..e, asks: BeforeClose })))
}

## Close removes the row from the store so the host closes its window.
## Activation records the front card even when AppKit switched windows. A card
## with changes asks first, also when it is the quit that wants it closed.
card_window : Signal(ctx, Cards.Key), Signal(ctx, State.Form) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
card_window = |key, draft|
	Ui.window(
		{
			title: draft.map(|e| Title(e.title)),
			focus_name: Named(key.map(Cards.name)),
			edited: draft.map(State.is_changed),
			close: Handle(Engine.handle_by(at_card(key, draft), |(card_key, value), _| if (State.is_changed(value)) [update_editor(card_key, |e| { ..e, asks: BeforeClose })] else close_editor(card_key))),
			on_activate: Handle(Engine.handle_by(key, |card_key, _| [State.cells.cards.update(|cards| cards.step(Activate(card_key)))])),
		},
		Ui.vstack({ padding: All(12), width: AtLeast(420) }, [form(key, draft), changed_alert(key, draft), delete_alert(key, draft)]),
	)

at_card : Signal(ctx, Cards.Key), Signal(ctx, State.Form) -> Signal(ctx, (Cards.Key, State.Form))
at_card = |key, draft| key.map2(draft, |card_key, value| (card_key, value))

## A card with what the desk says when its button is pressed.
at_desk_and_card : Signal(ctx, Cards.Key), Signal(ctx, State.Form) -> Signal(ctx, { key : Cards.Key, value : State.Form, desk : State.People })
	where [ctx.store : () -> Engine.Reach(ctx, _)]
at_desk_and_card = |key, draft| at_card(key, draft).map2(State.cells.desk.signal(), |(card_key, value), desk| { key: card_key, value, desk })

## Each answer but Cancel closes the card, and a quit that asked then goes on.
changed_alert : Signal(ctx, Cards.Key), Signal(ctx, State.Form) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
changed_alert = |key, draft| {
	stay = |card_key| [update_editor(card_key, |e| { ..e, asks: Nothing })].concat(State.leave(App.cancel_quit()))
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
delete_alert : Signal(ctx, Cards.Key), Signal(ctx, State.Form) -> Elem(ctx)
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

# tag::contact-editor[]
## Submit the same draft from the Save button or Return.
form : Signal(ctx, Cards.Key), Signal(ctx, State.Form) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
form = |key, editing| {
	draft = editing.map(|e| e.draft)
	# Each refused Save has a new number, so VoiceOver hears of each.
	no_name : Signal(ctx, Ui.AnnouncementEvent)
	no_name = editing.map(|e| { seq: e.nameless_saves, text: if (e.nameless_saves == 0) "" else "Enter a name.", politeness: Polite })
	name_problem = no_name.map(|problem| problem.text)
	at = at_desk_and_card(key, editing)
	Ui.form(
		{ on_submit: Engine.handle_by(at, |{ key: current, value, desk }, _| save_contact(desk, current, value)), spacing: 7, align: Fill, width: Fill },
		[
			Ui.text(key.map(|current| if (current == Blank) "New Contact" else "Edit Contact"), { style: Title2, weight: Semibold }),
			# tag::contact-form[]
			Ui.form_grid(
				{ columns: [Trailing, Fill], width: Fill },
				[
					edit_field(key, "Name", draft.map(|d| d.name), |d, text| { ..d, name: text }, name_problem),
					# The announcement takes no space, so the message is below its field.
					Engine.when(editing.map(|e| e.nameless_saves > 0), || Ui.form_row([Ui.announce(no_name), Ui.text(name_problem, { style: Caption1, color: Red })]), || Ui.empty()),
					edit_field(key, "Company", draft.map(|d| d.company), |d, text| { ..d, company: text }, ""),
					edit_field(key, "Email", draft.map(|d| d.email), |d, text| { ..d, email: text }, ""),
					edit_field(key, "Phone", draft.map(|d| d.phone), |d, text| { ..d, phone: text }, ""),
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
								on_press: Engine.handle_by(at, |{ key: current, value, desk }, _| if (State.is_changed(value)) [update_editor(current, |e| { ..e, asks: BeforeDelete })] else delete_contact(desk, current)),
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

# tag::contact-tag-editor[]
## The editor holds imported categories exactly as read until the
## user changes the tags. Saving an unrelated edit keeps their spelling.
tag_editor : Signal(ctx, Cards.Key), Signal(ctx, State.Form) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
tag_editor = |key, editing| {
	# The answer can be to what was typed before, so look at the words again.
	known = State.shown().map(|{ suggested, .. }| suggested)
	Ui.token_field(
		editing.map(|e| e.tags),
		{
			label: "Tags",
			label_placement: Leading,
			width: Fill,
			on_change: Engine.handle_by(key, |current, asked| [update_editor(current, |e| { ..e, tags: Tags.accepted(asked), typing: "" })]),
			completions: Completing({
				matches: known.map2(editing.map(|e| e.typing), Tags.matching),
				on_typing: Engine.handle_by(key, |current, text| [update_editor(current, |e| { ..e, typing: text })].concat(State.at_desk(|desk| desk.type_tag(text)))),
			}),
		},
	)
}

# end::contact-tag-editor[]

# tag::contact-field[]
## Give each draft field a label and update only that field on input. What is wrong
## is the help of the field.
edit_field : Signal(ctx, Cards.Key), Str, Signal(ctx, Str), (Contact.Draft, Str -> Contact.Draft), Signal(ctx, Str) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
edit_field = |key, label, value, change, problem|
	Ui.form_row([
		Ui.text(Engine.const(label), { style: Caption1, color: SecondaryLabel }),
		Ui.tooltip(problem, Ui.text_field(value, { label: Engine.const(label), placeholder: Engine.const(label), bezel: Rounded, focus_name: Named(key.map(|card| field_name(card, label))), on_input: edit_value(key, change), width: Fill })),
	])

# end::contact-field[]

## Normalize pasted CRLF or CR and discard control characters that vCard
## text cannot store. Escapes preserve literal backslashes and newlines.
edit_value : Signal(ctx, Cards.Key), (Contact.Draft, Str -> Contact.Draft) -> Engine.Handler(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
edit_value = |key, change| Engine.handle_by(
	key,
	|current, text| {
		clean = text.replace_each("\r\n", "\n").replace_each("\r", "\n")
		kept = Str.from_utf8(clean.to_utf8().keep_if(|b| (b >= 32 and b != 127) or b == '\n' or b == '\t')) ?? ""
		# A message about the name goes when the name changes.
		[
			update_editor(
				current,
				|e| {
					draft = change(e.draft, kept)
					{ ..e, draft, nameless_saves: if (draft.name == e.draft.name) e.nameless_saves else 0 }
				},
			),
		]
	},
)

## A field event writes one editor's draft.
update_editor : Cards.Key, (State.Form -> State.Form) -> Engine.Write(_)
update_editor = |key, change| State.cells.drafts.update(|table| table.update(Cards.name(key), change))

editor_of : Book.Row -> State.Form
editor_of = |{ contact, .. }| { ..State.blank_form, title: contact.name, prior: Prior(contact), draft: contact.draft(), tags: contact.tags }

open_editor : Cards, Cards.Key, State.Form -> List(Engine.Write(_))
open_editor = |cards, key, draft| {
	name = Cards.name(key)
	if cards.keys().contains(key) {
		[State.cells.focusing.post(name)]
	} else {
		action = match key {
			Blank => New
			Contact(id) => Open(id)
		}
		[State.cells.cards.update(|open| open.step(action)), State.cells.drafts.update(|table| table.insert(name, draft))]
	}
}

## What a request for the focus calls a field. Several cards can be open.
field_name : Cards.Key, Str -> Str
field_name = |card, label| "${Cards.name(card)} ${label}"

## Discard the draft and its validation message when its window closes, and
## what was typed for a tag, which the desk would ask the book about.
close_editor : Cards.Key -> List(Engine.Write(_))
close_editor = |key| [
	State.cells.cards.update(|cards| cards.step(Close(key))),
	State.cells.drafts.update(|table| table.remove(Cards.name(key))),
	State.cells.desk.update(|desk| desk.type_tag("")),
]

# tag::contact-save[]
## Validate first, and go to the field that is wrong. The desk keeps the contact
## until the book has it, and gives a new one its id.
save_contact : State.People, Cards.Key, State.Form -> List(Engine.Write(_))
save_contact = |before, key, { prior, draft, tags, .. }| match Contact.validate(draft) {
	Err(MissingName) => [update_editor(key, |value| { ..value, nameless_saves: value.nameless_saves + 1 }), State.cells.focusing.post(field_name(key, "Name"))]
	Ok(valid) => {
		contact = match prior {
			NoPrior => valid.with_tags(tags)
			Prior(card) => valid.with_prior_metadata(card).with_tags(tags)
		}
		known = match key {
			Blank => New
			Contact(id) => Known(id)
		}
		close_editor(key).concat(State.edit(before, |desk| desk.put(known, |id| { id, contact }, State.alone)))
	}
}

# end::contact-save[]

## Delete a contact from its own card, and close that.
delete_contact : State.People, Cards.Key -> List(Engine.Write(_))
delete_contact = |before, key| match key {
	Contact(id) => Editor.close_deleted(id).concat(State.edit(before, |desk| desk.drop(Shelf.these([id]), State.without)))
	Blank => []
}
