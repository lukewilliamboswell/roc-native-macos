import logic.Tokens as TokenRows
import pf.Engine exposing [Elem, Signal, Table]
import pf.Ui
import Samples
import State
import Theme

## The colours and text styles that the system has, in a table that a person can
## search and sort, the designs of its font and the looks of a symbol, and the four
## sizes of a control side by side.
Tokens := [].{

	## The names of `Ui.Color` and `Ui.TextStyle`, with what each is for.
	tokens : List(TokenRows.Token(State.Look))
	tokens = [
		color("Label", "Text and symbols", Label),
		color("SecondaryLabel", "Text that explains other text", SecondaryLabel),
		color("TertiaryLabel", "Text that is dimmed", TertiaryLabel),
		color("QuaternaryLabel", "Marks behind text", QuaternaryLabel),
		color("PlaceholderText", "The hint in an empty field", PlaceholderText),
		color("Accent", "What the person’s own accent colour marks", Accent),
		color("Link", "Text that opens something", Link),
		color("Separator", "Lines between areas", Separator),
		color("WindowBackground", "The back of a window", WindowBackground),
		color("ControlBackground", "The back of a list or a group", ControlBackground),
		color("UnderPageBackground", "What lies behind a document", UnderPageBackground),
		color("TextBackground", "The back of text that can be edited", TextBackground),
		color("SelectedContentBackground", "The back of a selected row", SelectedContentBackground),
		color("Red", "Errors, and what deletes something", Red),
		color("Orange", "Warnings", Orange),
		color("Yellow", "Something to look at", Yellow),
		color("Green", "Success, and what is on", Green),
		color("Mint", "Tells one series from another", Mint),
		color("Teal", "Tells one series from another", Teal),
		color("Cyan", "Tells one series from another", Cyan),
		color("Blue", "Tells one series from another", Blue),
		color("Indigo", "Tells one series from another", Indigo),
		color("Purple", "Tells one series from another", Purple),
		color("Pink", "Tells one series from another", Pink),
		color("Brown", "Tells one series from another", Brown),
		color("Gray", "What is off or not known", Gray),
		style("LargeTitle", "The title of an empty or first window", LargeTitle),
		style("Title1", "The title of a page", Title1),
		style("Title2", "The title of a part of a page", Title2),
		style("Title3", "The title of a group", Title3),
		style("Headline", "The name of an item with text below it", Headline),
		style("Subheadline", "A line under a headline", Subheadline),
		style("Body", "Text to read", Body),
		style("Callout", "A remark beside the text", Callout),
		style("Footnote", "A note under the text", Footnote),
		style("Caption1", "The label of a picture or a chart", Caption1),
		style("Caption2", "The smallest label", Caption2),
	]

	table : Table(U64, State.Token)
	table = Table.from_list(TokenRows.rows(tokens)) ?? crash "The keys of the tokens are their places in the list."

	view : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	view = || Ui.vstack_s(
		State.cells.theme.signal().map(|name| Ui.VStackProps.{ spacing: Theme.named(name).space.groups, align: Fill, width: Fill }),
		[
			finder(),
			Samples.themed(|theme| Samples.group(theme, 0, "The font and the symbols of the system", |own| [looks(own)])),
			Engine.state(
				{ name: "Harbour", unit: "Points", is_shared: Bool.True, done: 3 },
				|sample| Samples.themed(|theme| Samples.group(theme, 1, "The four sizes of a control", |own| [sizes(own, sample)])),
			),
		],
	)

	## The search field and the table under it. The headings leave with their last
	## row, so the question says which sections have one.
	finder : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	finder = || {
		question = { rows: State.cells.tokens.rows.signal(), search: State.cells.token_search.signal(), sort: State.cells.token_sort.signal() }.Signal.map(
			|{ rows, search, sort }| TokenRows.question(rows.to_list(), search, order_of(sort)),
		)
		Ui.vstack(
			{ align: Fill, width: Fill },
			[
				Ui.hstack(
					{},
					[
						Samples.themed(|theme| Samples.field_on_ground(theme, |border| Ui.search_field(State.cells.token_search.signal(), { label: "Search tokens", size: theme.control.size, placeholder: "Name or use", on_input: Engine.handle(|typed| [State.cells.token_search.set(typed)]), border, width: Fixed(260) }))),
						Engine.when(question.map(|{ present, .. }| present.is_empty()), || Samples.text(State.cells.token_search.signal().map(|typed| "No token matches “${typed.trim()}”."), |theme| theme.type.quiet), Ui.empty),
						Ui.spacer(),
						Samples.themed(|theme| Ui.status_text(State.cells.said.signal(), { text: theme.type.said })),
					],
				),
				Engine.selected_in(State.cells.tokens, { query: question, plan }, |{ only, .. }| copy_name(only)),
				Samples.themed(
					|theme| Samples.framed(
						theme,
						Ui.table_list(
							{
								label: "Tokens",
								selection_shape: theme.rows.selection,
								border: theme.rows.border,
								background: theme.rows.background,
								grid: theme.rows.grid,
								tint: theme.rows.tint,
								min_row_height: theme.rows.least_height,
								columns: Columns([
									{ key: "name", heading: "Name", width: Points(190), sort: Sortable },
									{ key: "sample", heading: "Sample", width: Points(70) },
									{ key: "use", heading: "Use", width: Fill, min_width: 60, sort: Sortable },
								]),
								sort: State.cells.token_sort.signal(),
								on_sort: Handled(Engine.handle(|asked| [State.cells.token_sort.set(asked)])),
								filter: State.cells.token_search.signal(),
								width: Fill,
								height: Fixed(320),
							},
							SelectOne({ table: State.cells.tokens }),
							{
								query: question.lift(),
								plan,
							},
							|_, held| token_row(theme, held.signal()),
						),
					),
				),
			],
		)
	}

	## Which rows a question shows, and in which order.
	plan = |asked| { keep: |_, row| TokenRows.is_shown(asked, row), sort: |_, row| TokenRows.place(asked, row) }

	## Edit > Copy takes the name of the selected token, to paste it into the code.
	copy_name : Signal(ctx, [One(U64), NotOne]) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	copy_name = |only| Ui.edit_command(
		Copy,
		{
			enabled: only.map(|found| found != NotOne),
			on_run: Engine.handle_by(
				{ only, rows: State.cells.tokens.rows.signal() }.Signal.map(|at| at),
				|at, _| match at.only {
					One(key) => match at.rows.get(key) {
						Ok(Item({ name, .. })) => [State.cells.copying.post(name)]
						_ => []
					}
					NotOne => []
				},
			),
		},
	)

	## An item has a view for each column. The heading of a section has only the
	## first, because it spans them all.
	token_row : Theme, Signal(ctx, State.Token) -> Ui.TableRow(ctx)
	token_row = |theme, row| {
		text = |heading, item| row.map(
			|shown| match shown {
				Heading(section) => heading(section)
				Item(token) => item(token)
			},
		)
		look = text(|_| Err(NoSample), |token| Ok(token.look))
		Ui.table_row(
			{
				kind: row.map(
					|shown| match shown {
						Heading(_) => SectionHeader
						Item(_) => Item
					},
				),
			},
			[
				Ui.text_s(text(TokenRows.title, |token| token.name), look.map(|shown| if (shown == Err(NoSample)) theme.rows.type.heading else {})),
				Engine.switch(
					look.map(
						|shown| match shown {
							Ok(Fill(_)) => Filled
							Ok(Style(_)) => Written
							Err(NoSample) => NoSample
						},
					),
					[Filled, Written, NoSample],
					|drawn| match drawn {
						Filled => Samples.swatch(
							theme,
							look.map(
								|shown| match shown {
									Ok(Fill(fill)) => fill
									_ => Clear
								},
							),
							{ width: 64, height: 16 },
						)
						Written => Ui.text_s(
							"Harbour",
							look.map(
								|shown| match shown {
									Ok(Style(chosen)) => { style: chosen }
									_ => {}
								},
							),
						)
						NoSample => Ui.empty()
					},
				),
				Engine.when(look.map(|shown| shown != Err(NoSample)), || Ui.text(text(|_| "", |token| token.use), theme.rows.type.quiet), Ui.empty),
			],
		)
	}

	## The font in its four designs, with digits that keep still in a stopwatch, and
	## a symbol in each way to colour it and in some weights.
	looks : Theme -> Elem(ctx)
	looks = |theme| {
		designs = [("Proportional", Proportional), ("Rounded", Rounded), ("Serif", Serif), ("Monospaced", Monospaced)]
		row = |title, samples| Ui.form_row([Ui.vstack({ padding: Each({ top: 3 }) }, [Ui.text(Engine.const(title), theme.type.quiet)]), Ui.grid({ columns: AutoFill({ min_width: 112 }) }, samples)])
		symbol = |name, title, props| Ui.hstack({}, [Ui.image(name, { ..props, style: Title2 }), Samples.label(theme, title)])
		Ui.form_grid(
			{ columns: [Trailing, Fill], row_spacing: 8, column_spacing: 20, baseline: Unaligned, width: Fill },
			[
				row("Designs", designs.map(|(name, design)| Ui.text(Engine.const(name), { ..theme.type.sample, design }))),
				row("Still digits", designs.map(|(_, design)| Ui.text("01:11.47", { ..theme.type.sample, design, digits: Monospaced }))),
				row(
					"Colours",
					[
						("One colour", Ui.ImageProps.{ color: Orange }),
						("Shades", { color: Orange, rendering: Hierarchical }),
						("Two colours", { color: Label, rendering: TwoColors(Orange) }),
						("Its own", { rendering: Multicolor }),
					].map(|(title, props)| symbol("exclamationmark.triangle.fill", title, props)),
				),
				row(
					"Weights",
					[("Light", Light), ("Regular", Regular), ("Semibold", Semibold), ("Heavy", Heavy)].map(|(title, weight)| symbol("star", title, Ui.ImageProps.{ weight })),
				),
			],
		)
	}

	Sample : { name : Str, unit : Str, is_shared : Bool, done : U64 }

	## The same five controls in each size, one size a column, which a narrow window has room for too.
	## They share one state, so a change in one column shows how the other sizes draw it. AppKit has no
	## tint for a switch or a progress bar, so a theme with a colour of its own has a checkbox and a slider there.
	sizes : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	sizes = |theme, sample| {
		now = sample.signal()
		enabled = Samples.enabled()
		share = sample.set_value(|held, is_shared| { ..held, is_shared })
		wide_row = |control| Ui.form_row([("Mini", Mini), ("Small", Small), ("Regular", Regular), ("Large", Large)].map(|(title, size)| control(title, size)))
		row = |control| wide_row(|title, size| Ui.hstack({}, [control(title, size)]))
		Ui.form_grid(
			{ columns: [Fill, Fill, Fill, Fill], row_spacing: theme.space.rows, column_spacing: theme.space.controls, width: Fill },
			[
				row(|title, _| Samples.beside(Engine.const(title), theme.type.quiet)),
				row(|_, size| Ui.button("Advance", { bezel: theme.control.button, on_press: sample.update(|held| { ..held, done: if (held.done == 10) 0 else held.done + 1 }), size, enabled })),
				wide_row(|title, size| Samples.field(theme, |border| Ui.text_field(now.map(|held| held.name), { label: Engine.const("${title} name"), on_input: sample.set_value(|held, name| { ..held, name }), size, border, enabled, width: Fill }))),
				row(|title, size| Ui.dropdown(now.map(|held| held.unit), { label: Engine.const("${title} unit"), choices: Engine.const(Ui.choices(["Points", "Pixels", "Percent"])), on_change: sample.set_value(|held, unit| { ..held, unit }), size, bezel: theme.control.menu, enabled })),
				row(
					|title, size| match theme.control.setting {
						Switch => Ui.toggle_switch(Engine.const("${title} shared"), { checked: now.map(|held| held.is_shared), on_change: share, size, enabled })
						Checkbox => Ui.checkbox(Engine.const("${title} shared"), { checked: now.map(|held| held.is_shared), on_change: share, size, enabled, tint: theme.control.bezel, title_display: Hidden })
					},
				),
				wide_row(
					|title, size| match theme.control.tint {
						Standard => Ui.progress_bar(now.map(|held| Determinate({ completed: held.done, total: 10 })), { label: Engine.const("${title} progress"), size, width: Fill })
						tint => Ui.slider(now.map(|held| held.done.to_i64_try() ?? 0), { label: Engine.const("${title} progress"), range: Engine.const({ min: 0, max: 10 }), on_input: sample.set_value(|held, done| { ..held, done: done.to_u64_try() ?? 0 }), size, tint, enabled, width: Fill })
					},
				),
			],
		)
	}
}

color : Str, Str, Ui.Color -> TokenRows.Token(State.Look)
color = |name, use, fill| { section: Colors, name, use, look: Fill(fill) }

style : Str, Str, Ui.TextStyle -> TokenRows.Token(State.Look)
style = |name, use, chosen| { section: TextStyles, name, use, look: Style(chosen) }

order_of : Ui.ColumnSort -> TokenRows.Order
order_of = |sort| {
	column = |key| if (key == "name") Name else Use
	match sort {
		Unsorted => AsListed
		Ascending(key) => By(column(key), Ascending)
		Descending(key) => By(column(key), Descending)
	}
}
