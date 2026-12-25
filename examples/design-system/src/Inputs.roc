import logic.Fields
import pf.Engine exposing [Elem]
import pf.Ui
import Samples
import State
import Theme

## The details of a project, with a field for each kind of text, date and time.
## The store holds them, so they are here again after a look at another category.
Inputs := [].{

	view : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	view = || Samples.page([
		|theme| Samples.group(theme, 0, "One line", |own| [lines(own)]),
		|theme| Samples.group(theme, 1, "Several words or lines", |own| [longer(own)]),
		|theme| Samples.columns(
			theme,
			[
				[
					Samples.group(theme, 2, "Dates and times", |own| [dates(own)]),
					Samples.group(theme, 3, "In colours of the app’s own", |own| [plain(own)]),
				],
				[Samples.group(theme, 4, "A day in the calendar", |own| [calendar(own)])],
			],
		),
	])

	## What is wrong stands beside the field, and changes as the person types.
	lines : Theme -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	lines = |theme| {
		now = State.cells.project.signal()
		about_name = now.map(|{ name, .. }| Fields.name_note(name))
		strength = now.map(|{ password, .. }| Fields.strength(password))
		Ui.form_grid(
			{ columns: [Trailing, Fill, Leading], row_spacing: theme.space.rows, width: Fill },
			[
				Ui.form_row([
					Samples.control_label(theme, "Project name"),
					Samples.field(theme, |border| Ui.text_field(now.map(|{ name, .. }| name), { label: "Project name", size: theme.control.size, border, tint: theme.control.tint, on_input: change(|held, name| { ..held, name }), enabled: Samples.enabled(), width: Fill })),
					Ui.text_s(
						about_name.map(
							|note| match note {
								Fine(text) => text
								Wrong(text) => text
							},
						),
						about_name.map(
							|note| match note {
								Fine(_) => theme.type.quiet
								Wrong(_) => { ..theme.type.quiet, color: theme.palette.danger }
							},
						),
					),
				]),
				Ui.form_row([
					Samples.control_label(theme, "Password"),
					Samples.field(theme, |border| Ui.secure_field(now.map(|{ password, .. }| password), { label: "Password", size: theme.control.size, border, tint: theme.control.tint, on_input: change(|held, password| { ..held, password }), enabled: Samples.enabled(), width: Fill })),
					Ui.hstack(
						{},
						[
							Ui.level_indicator(strength, { label: "Strength of the password", size: theme.control.size, tint: theme.control.tint, range: Engine.const({ min: 0, max: 4 }), style: DiscreteCapacity, enabled: Samples.enabled(), width: Fixed(80) }),
							Samples.beside(strength.map(Fields.strength_name), theme.type.quiet),
						],
					),
				]),
				Ui.form_row([
					Samples.control_label(theme, "Font"),
					Samples.field(theme, |border| Ui.combo_box(now.map(|{ font, .. }| font), { label: "Font", size: theme.control.size, border, tint: theme.control.tint, suggestions: Engine.const(["SF Pro", "SF Mono", "New York", "Avenir Next", "Georgia"]), on_input: change(|held, font| { ..held, font }), enabled: Samples.enabled(), width: Fill })),
					Ui.empty(),
				]),
			],
		)
	}

	## Without its bezel a field shows the box behind it, which gives it a colour, a
	## shape and room at its edges. Both colours have a form for light and for dark,
	## because AppKit draws the arrows for the appearance of the window.
	plain : Theme -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	plain = |theme| {
		now = State.cells.project.signal()
		size = theme.control.size
		Ui.vstack(
			{ spacing: theme.space.controls, align: Fill, width: Fill },
			[
				Samples.plain_field(theme, |border| Ui.text_field(now.map(|{ client, .. }| client), { label: "Client", placeholder: "Client", size, border, on_input: change(|held, client| { ..held, client }), enabled: Samples.enabled(), width: Fill })),
				Samples.plain_field(theme, |border| Ui.combo_box(now.map(|{ font, .. }| font), { label: "Font for the client", size, border, placeholder: "Font", suggestions: Engine.const(["SF Pro", "New York", "Georgia"]), on_input: change(|held, font| { ..held, font }), enabled: Samples.enabled(), width: Fill })),
			],
		)
	}

	## A comma or Return ends a tag. One that is there already goes away.
	longer : Theme -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	longer = |theme| {
		now = State.cells.project.signal()
		usual = ["Brand", "Poster", "Print", "Website"]
		Ui.form_grid(
			{ columns: [Trailing, Fill], row_spacing: theme.space.rows, width: Fill },
			[
				Ui.form_row([
					Samples.control_label(theme, "Tags"),
					Samples.field(
						theme,
						|border| Ui.token_field(
							now.map(|{ tags, .. }| tags),
							{
								label: "Tags",
								size: theme.control.size,
								border,
								style: theme.control.tokens,
								on_change: change(|held, tags| { ..held, tags: Fields.tags(tags) }),
								completions: Completing({
									matches: now.map(|{ typing, tags, .. }| usual.keep_if(|tag| !tags.contains(tag) and tag.with_ascii_lowercased().starts_with(typing.with_ascii_lowercased()))),
									on_typing: change(|held, typing| { ..held, typing }),
								}),
								enabled: Samples.enabled(),
							},
						),
					),
				]),
				Ui.form_row([
					Samples.control_label(theme, "Notes"),
					Samples.writing(theme, now.map(|{ notes, .. }| notes), { label: "Notes", on_input: change(|held, notes| { ..held, notes }) }),
				]),
			],
		)
	}

	dates : Theme -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	dates = |theme| {
		now = State.cells.project.signal()
		Ui.form_grid(
			{ row_spacing: theme.space.rows },
			[
				Ui.form_row([Samples.control_label(theme, "Launch"), Samples.field(theme, |border| day("Launch", FieldAndStepper, theme, border))]),
				Ui.form_row([Samples.control_label(theme, "Doors open"), Samples.field(theme, |border| Ui.time_picker(now.map(|{ time, .. }| time), { label: "Doors open", size: theme.control.size, border, on_change: change(|held, time| { ..held, time }), enabled: Samples.enabled() }))]),
			],
		)
	}

	## The same day as in the field.
	calendar : Theme -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	calendar = |theme| Ui.vstack({ align: Leading }, [day("Launch in the calendar", Calendar, theme, if (theme.field.every) theme.field.border else Bezel)])
}

day : Str, Ui.DatePickerStyle, Theme, Ui.FieldBorder -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
day = |label, style, theme, border| Ui.date_picker(
	State.cells.project.signal().map(|held| held.day),
	{ label: Engine.const(label), style, border, size: theme.control.size, min: Engine.const(Limit(State.launch)), on_change: change(|held, chosen| { ..held, day: chosen }), enabled: Samples.enabled() },
)

## Write what a control holds into the project.
change : (State.Project, value -> State.Project) -> Engine.HandlerOf(ctx, value)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
change = |write| Engine.handle(|value| [State.cells.project.update(|held| write(held, value))])
