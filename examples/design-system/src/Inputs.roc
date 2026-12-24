import logic.Fields
import pf.Engine exposing [Elem]
import pf.Ui
import Samples
import State

## The details of a project, with a field for each kind of text, date and time.
## The store holds them, so they are here again after a look at another category.
Inputs := [].{

	view : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	view = || Samples.page([
		Samples.group("One line", [lines()]),
		Samples.group("Several words or lines", [longer()]),
		Samples.group("Dates and times", [dates()]),
	])

	## What is wrong stands beside the field, and changes as the person types.
	lines : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	lines = || {
		now = State.cells.project.signal()
		about_name = now.map(|{ name, .. }| Fields.name_note(name))
		strength = now.map(|{ password, .. }| Fields.strength(password))
		Ui.form_grid(
			{ columns: [Trailing, Leading, Leading], row_spacing: 12 },
			[
				Ui.form_row([
					Ui.text("Project name", {}),
					Ui.text_field(now.map(|{ name, .. }| name), { label: "Project name", on_input: change(|held, name| { ..held, name }), enabled: Samples.enabled() }),
					Ui.text_s(
						about_name.map(
							|note| match note {
								Fine(text) => text
								Wrong(text) => text
							},
						),
						about_name.map(
							|note| match note {
								Fine(_) => { color: SecondaryLabel }
								Wrong(_) => { color: Red }
							},
						),
					),
				]),
				Ui.form_row([
					Ui.text("Password", {}),
					Ui.secure_field(now.map(|{ password, .. }| password), { label: "Password", on_input: change(|held, password| { ..held, password }), enabled: Samples.enabled() }),
					Ui.hstack(
						{},
						[
							Ui.level_indicator(strength, { label: "Strength of the password", range: Engine.const({ min: 0, max: 4 }), style: DiscreteCapacity, width: Fixed(80) }),
							Ui.text(strength.map(Fields.strength_name), { color: SecondaryLabel }),
						],
					),
				]),
				Ui.form_row([
					Ui.text("Font", {}),
					Ui.combo_box(now.map(|{ font, .. }| font), { label: "Font", suggestions: Engine.const(["SF Pro", "SF Mono", "New York", "Avenir Next", "Georgia"]), on_input: change(|held, font| { ..held, font }), enabled: Samples.enabled() }),
					Ui.empty(),
				]),
			],
		)
	}

	## A comma or Return ends a tag. One that is there already goes away.
	longer : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	longer = || {
		now = State.cells.project.signal()
		usual = ["Brand", "Poster", "Print", "Website"]
		Ui.form_grid(
			{ columns: [Trailing, Fill], row_spacing: 12, width: Fill },
			[
				Ui.form_row([
					Ui.text("Tags", {}),
					Ui.token_field(
						now.map(|{ tags, .. }| tags),
						{
							label: "Tags",
							on_change: change(|held, tags| { ..held, tags: Fields.tags(tags) }),
							completions: Completing({
								matches: now.map(|{ typing, tags, .. }| usual.keep_if(|tag| !tags.contains(tag) and tag.with_ascii_lowercased().starts_with(typing.with_ascii_lowercased()))),
								on_typing: change(|held, typing| { ..held, typing }),
							}),
							enabled: Samples.enabled(),
						},
					),
				]),
				Ui.form_row([
					Ui.text("Notes", {}),
					Ui.text_area(now.map(|{ notes, .. }| notes), { label: "Notes", on_input: change(|held, notes| { ..held, notes }), enabled: Samples.enabled() }),
				]),
			],
		)
	}

	## The field and the calendar show the same day.
	dates : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	dates = || {
		now = State.cells.project.signal()
		day = |label, style| Ui.date_picker(now.map(|held| held.day), { label: Engine.const(label), style, min: Engine.const(Limit(State.launch)), on_change: change(|held, chosen| { ..held, day: chosen }), enabled: Samples.enabled() })
		Ui.hstack(
			{ spacing: 24, align: Top },
			[
				Ui.form_grid(
					{ row_spacing: 12 },
					[
						Ui.form_row([Ui.text("Launch", {}), day("Launch", FieldAndStepper)]),
						Ui.form_row([Ui.text("Doors open", {}), Ui.time_picker(now.map(|{ time, .. }| time), { label: "Doors open", on_change: change(|held, time| { ..held, time }), enabled: Samples.enabled() })]),
					],
				),
				day("Launch in the calendar", Calendar),
			],
		)
	}
}

## Write what a control holds into the project.
change : (State.Project, value -> State.Project) -> Engine.HandlerOf(ctx, value)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
change = |write| Engine.handle(|value| [State.cells.project.update(|held| write(held, value))])
