import pf.Engine exposing [Elem]
import pf.Ui
import Samples
import Theme

## The containers, each around something that it suits.
Layout := [].{

	## The open parts, and the settings that they hold.
	Sample : { is_open : Bool, page : Str, is_landscape : Bool, has_bleed : Bool, part : Str, remark : Str }

	view : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	view = || Engine.state(
		{ is_open: Bool.False, page: "Page", is_landscape: Bool.False, has_bleed: Bool.True, part: "Contents", remark: "Move the harbour map to the middle, where the staples are." },
		|sample| Samples.page([
			|theme| Samples.group(theme, 0, "Panes to divide", |own| [panes(own)]),
			|theme| Samples.group(theme, 1, "Up to the edges of a panel", |own| [edges(own, sample)]),
			|theme| Samples.columns(theme, [[Samples.group(theme, 2, "Settings", |own| [settings(own, sample)])], [Samples.group(theme, 3, "Pages of the same kind", |own| [pages(own, sample)])]]),
			|theme| Samples.group(theme, 4, "What fits in the window", |own| [flow(own), swatches(own)]),
			|theme| Samples.group(theme, 5, "Panels", |own| [panels(own)]),
			|theme| Samples.group(theme, 6, "Larger than its space", |own| [drawing(own)]),
		]),
	)

	## Drag the line between the panes. Neither gets narrower than its content needs.
	panes : Theme -> Elem(ctx)
	panes = |theme| Ui.split(
		{ divider_tint: Engine.const(theme.divider), opening_primary: 180, min_primary: 120, min_secondary: 200, height: Fixed(120), remember: Remember("sample-panes") },
		{
			primary: Ui.vstack({ padding: All(12), align: Leading }, ["Cover", "Contents", "Harbour map"].map(|title| Samples.label(theme, title))),
			secondary: Ui.vstack({ padding: All(12), align: Fill, width: Fill }, [Ui.text("Cover", theme.type.subheading), Ui.text("The first page has the title and a picture of the harbour.", theme.type.note)]),
		},
	)

	## Each panel draws the only frame. What is in it reaches the edges, and the panel's
	## colour shows behind it.
	edges : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	edges = |theme, sample| {
		panel = |content| Ui.box(theme.panel(), content)
		parts = [{ title: "Cover", pages: "1" }, { title: "Contents", pages: "2" }, { title: "Harbour map", pages: "4 and 5" }, { title: "Tide tables", pages: "6 to 11" }]
		Ui.hstack(
			{ spacing: 12, distribution: FillEqually, width: Fill },
			[
				panel(
					Ui.list(
						{ label: "Parts", style: FullWidth, grid: { rows: Solid }, min_row_height: 34, tint: Tinted(theme.palette.brand_bezel), border: NoBorder, background: Clear, width: Fill, height: Fixed(136) },
						Engine.each(
							Engine.const(Engine.Rows.distinct(parts, |part| part.title)),
							|row| Ui.row(
								{
									selected: sample.lift_row().signal().map2(row.item(), |held, { title, .. }| if (held.part == title) Selected else Unselected),
									on_select: sample.lift_row().update_by(row.item(), |held, { title, .. }| { ..held, part: title }),
								},
								[Ui.text(row.item().map(|part| part.title), {}), Ui.spacer(), Ui.text(row.item().map(|part| part.pages), { ..theme.rows.type.quiet, digits: Monospaced })],
							),
						),
					),
				),
				panel(
					Ui.vstack(
						{ padding: Each({ top: 6, leading: 7, bottom: 6, trailing: 7 }), width: Fill },
						[
							Ui.text_area(
								sample.signal().map(|{ remark, .. }| remark),
								{ label: "Remarks", size: theme.control.size, color: theme.type.body.color, on_input: sample.set_value(|held, remark| { ..held, remark }), enabled: Samples.enabled(), border: NoBorder, background: Clear, tint: theme.control.tint, width: Fill, height: Fixed(124) },
							),
						],
					),
				),
			],
		)
	}

	settings : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	settings = |theme, sample| {
		now = sample.signal()
		Ui.vstack(
			{ align: Leading, spacing: theme.space.parts },
			[
				# The labels end on one line, and the controls start on the next.
				Ui.form_grid(
					{ row_spacing: theme.space.details },
					[
						Ui.form_row([
							Samples.control_label(theme, "Direction"),
							Ui.radio_group(
								now.map(|{ is_landscape, .. }| if (is_landscape) "Landscape" else "Portrait"),
								{ label: "Direction", size: theme.control.size, tint: theme.control.bezel, choices: Engine.const(Ui.choices(["Portrait", "Landscape"])), direction: Horizontal, on_change: sample.set_value(|held, key| { ..held, is_landscape: key == "Landscape" }), enabled: Samples.enabled() },
							),
						]),
						Ui.form_row([Samples.control_label(theme, "Size"), Samples.beside(now.map(|{ is_landscape, .. }| if (is_landscape) "297 × 210 mm" else "210 × 297 mm"), theme.type.quiet)]),
					],
				),
				# What it holds is made when it opens.
				Ui.disclosure(
					{ title: "For the printer", size: theme.control.size, tint: theme.control.tint, expanded: now.map(|{ is_open, .. }| is_open), on_toggle: sample.set_value(|held, is_open| { ..held, is_open }), enabled: Samples.enabled() },
					|| Ui.vstack({ padding: Each({ leading: 20 }) }, [Ui.checkbox("Let pictures run over the edge", { size: theme.control.size, tint: theme.control.bezel, checked: now.map(|{ has_bleed, .. }| has_bleed), on_change: sample.set_value(|held, has_bleed| { ..held, has_bleed }), enabled: Samples.enabled() })]),
				),
			],
		)
	}

	pages : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
	pages = |theme, sample| Ui.tabs(
		sample.signal().map(|{ page, .. }| page),
		{
			label: "Parts of the document",
			size: theme.control.size,
			tint: theme.control.bezel,
			choices: Ui.choices(["Page", "Text", "Export"]),
			on_change: sample.set_value(|held, page| { ..held, page }),
			page: |key| Ui.text(
				match key {
					"Text" => "Body text has 11 points, and 14 from line to line."
					"Export" => "A document for the web has pictures of 144 dots per inch."
					_ => "The margins are 18 mm wide on each side."
				},
				theme.type.note,
			),
		},
	)

	## The words continue on the next line.
	flow : Theme -> Elem(ctx)
	flow = |theme| Ui.wrap(
		{ spacing_x: theme.space.controls, spacing_y: theme.space.controls, line_align: Center },
		["Brand", "Poster", "Print", "Website", "Photography", "Typography", "Wayfinding", "Exhibition", "Packaging"].map(
			|tag| Ui.box(theme.tag, Samples.label(theme, tag)),
		),
	)

	## As many columns as fit, all of the same width.
	swatches : Theme -> Elem(ctx)
	swatches = |theme| Ui.grid(
		{ columns: AutoFill({ min_width: 110 }) },
		[("Red", Red), ("Orange", Orange), ("Yellow", Yellow), ("Green", Green), ("Teal", Teal), ("Blue", Blue), ("Purple", Purple), ("Pink", Pink)].map(
			|(title, fill)| Ui.vstack({ spacing: 4, align: Fill, width: Fill }, [Ui.box({ radius: theme.card.radius, fill: Solid(fill), width: Fill, height: Fixed(32) }, Ui.empty()), Ui.text(Engine.const(title), theme.type.caption)]),
		),
	)

	## Most panels need no more than a fill and a line. A shadow lifts one off the page,
	## a line on one side marks it, and a gradient or a material sets it apart.
	panels : Theme -> Elem(ctx)
	panels = |theme| {
		radius = theme.card.radius
		panel = |look, title, use| Ui.box(
			{ ..look, width: Fill, height: Fixed(84) },
			Ui.vstack({ spacing: 2, width: Fill }, [Ui.text(Engine.const(title), theme.type.name), Ui.text(Engine.const(use), { ..theme.type.body, overflow: Wrap, width: Fill })]),
		)
		Ui.vstack(
			{ spacing: theme.space.groups, align: Fill, width: Fill },
			[
				Ui.grid(
					# A shadow takes no room, so the space between the panels leaves it some.
					{ columns: AutoFill({ min_width: 170 }), spacing_x: 16, spacing_y: 16 },
					[
						panel({ radius, fill: Solid(theme.palette.raised), shadow: DropShadow({ blur: 10, down: 3 }) }, "Raised", "A card that can be picked up."),
						panel({ radius, fill: Solid(theme.palette.raised), border: Sides({ colors: All(Orange), widths: { leading: 4 } }) }, "Marked", "A note to read first."),
						panel({ radius, fill: Gradient({ colors: [Adaptive({ light: 0xd8ecff, dark: 0x123a5c }), Adaptive({ light: 0xf1e4ff, dark: 0x3c2358 })], direction: ToBottomTrailing }) }, "Coloured", "A welcome, once in a window."),
						panel({ radius, fill: Solid(theme.palette.raised), border: Line({ color: theme.palette.line, width: 1 }), opacity: 0.5 }, "Faded", "A draft that is not in use."),
						panel({ fill: Clear, radius: 0, border: Sides({ colors: All(theme.palette.line), widths: { top: 1, bottom: 1 } }) }, "Ruled", "One part of a longer page."),
					],
				),
				# The material blurs the colours that it stands on.
				Ui.overlay(
					{ horizontal: Trailing, vertical: Center },
					Ui.box({ radius, fill: Gradient({ colors: [Teal, Indigo, Pink], direction: ToTrailing }), width: Fill, height: Fixed(96) }, Ui.empty()),
					Ui.box({ radius, fill: Material(Popover), shadow: DropShadow({}) }, Ui.text("A caption over a picture", theme.type.body)),
				),
			],
		)
	}

	## The sheet is wider and higher than the area that shows it.
	drawing : Theme -> Elem(ctx)
	drawing = |theme| {
		square = |row, column| Ui.box(
			{ fill: Solid(if ((row + column) % 2 == 0) theme.palette.board.one else theme.palette.board.other), radius: 0, padding: All(8), width: Fixed(120), height: Fixed(60) },
			Ui.text(Engine.const("${column.to_str()}, ${row.to_str()}"), { ..theme.type.caption, color: Label }),
		)
		places : List(U64)
		places = [1, 2, 3, 4, 5, 6, 7, 8]
		Ui.scroll(
			{ axis: Both, height: Fixed(180), width: Fill },
			Ui.vstack({ spacing: 0 }, places.map(|row| Ui.hstack({ spacing: 0 }, places.map(|column| square(row, column))))),
		)
	}
}
