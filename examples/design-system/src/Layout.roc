import pf.Engine exposing [Elem]
import pf.Ui
import Samples

## The containers, each around something that it suits.
Layout := [].{

	## The open parts, and the settings that they hold.
	Sample : { is_open : Bool, page : Str, is_landscape : Bool, has_bleed : Bool }

	view : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	view = || Engine.state(
		{ is_open: Bool.False, page: "Page", is_landscape: Bool.False, has_bleed: Bool.True },
		|sample| Samples.page([
			Samples.group("Panes to divide", [panes()]),
			Samples.group("Settings", [settings(sample)]),
			Samples.group("Pages of the same kind", [pages(sample)]),
			Samples.group("What fits in the window", [flow(), swatches()]),
			Samples.group("Panels", [panels()]),
			Samples.group("Larger than its space", [drawing()]),
		]),
	)

	## Drag the line between the panes. Neither gets narrower than its content needs.
	panes : () -> Elem(ctx)
	panes = || Ui.split(
		{ opening_primary: 180, min_primary: 120, min_secondary: 200, height: Fixed(120) },
		{
			primary: Ui.vstack({ padding: All(12), align: Leading }, ["Cover", "Contents", "Harbour map"].map(|title| Ui.text(Engine.const(title), {}))),
			secondary: Ui.vstack({ padding: All(12), align: Fill, width: Fill }, [Ui.text("Cover", { style: Title3 }), Samples.note("The first page has the title and a picture of the harbour.")]),
		},
	)

	settings : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	settings = |sample| {
		now = sample.signal()
		Ui.vstack(
			{ align: Leading, spacing: 12 },
			[
				# The labels end on one line, and the controls start on the next.
				Ui.form_grid(
					{},
					[
						Ui.form_row([
							Ui.text("Direction", {}),
							Ui.radio_group(
								now.map(|{ is_landscape, .. }| if (is_landscape) "Landscape" else "Portrait"),
								{ label: "Direction", choices: Engine.const(Ui.choices(["Portrait", "Landscape"])), direction: Horizontal, on_change: sample.set_value(|held, key| { ..held, is_landscape: key == "Landscape" }), enabled: Samples.enabled() },
							),
						]),
						Ui.form_row([Ui.text("Size", {}), Ui.text(now.map(|{ is_landscape, .. }| if (is_landscape) "297 × 210 mm" else "210 × 297 mm"), { color: SecondaryLabel })]),
					],
				),
				# What it holds is made when it opens.
				Ui.disclosure(
					{ title: "For the printer", expanded: now.map(|{ is_open, .. }| is_open), on_toggle: sample.set_value(|held, is_open| { ..held, is_open }), enabled: Samples.enabled() },
					|| Ui.checkbox("Let pictures run over the edge", { checked: now.map(|{ has_bleed, .. }| has_bleed), on_change: sample.set_value(|held, has_bleed| { ..held, has_bleed }), enabled: Samples.enabled() }),
				),
			],
		)
	}

	pages : Engine.State(ctx, Sample) -> Elem(ctx)
	pages = |sample| Ui.tabs(
		sample.signal().map(|{ page, .. }| page),
		{
			label: "Parts of the document",
			choices: Ui.choices(["Page", "Text", "Export"]),
			on_change: sample.set_value(|held, page| { ..held, page }),
			page: |key| Samples.note(
				match key {
					"Text" => "Body text has 11 points, and 14 from line to line."
					"Export" => "A document for the web has pictures of 144 dots per inch."
					_ => "The margins are 18 mm wide on each side."
				},
			),
		},
	)

	## The words continue on the next line.
	flow : () -> Elem(ctx)
	flow = || Ui.wrap(
		{},
		["Brand", "Poster", "Print", "Website", "Photography", "Typography", "Wayfinding", "Exhibition", "Packaging"].map(
			|tag| Ui.box({ radius: 10, padding: Axes({ horizontal: 10, vertical: 3 }), border: Line({ color: Separator, width: 1 }) }, Ui.text(Engine.const(tag), {})),
		),
	)

	## As many columns as fit, all of the same width.
	swatches : () -> Elem(ctx)
	swatches = || Ui.grid(
		{ columns: AutoFill({ min_width: 110 }) },
		[("Red", Red), ("Orange", Orange), ("Yellow", Yellow), ("Green", Green), ("Teal", Teal), ("Blue", Blue), ("Purple", Purple), ("Pink", Pink)].map(
			|(title, fill)| Ui.vstack({ spacing: 4, align: Fill, width: Fill }, [Ui.box({ fill, width: Fill, height: Fixed(32) }, Ui.empty()), Ui.text(Engine.const(title), { style: Caption1, color: SecondaryLabel })]),
		),
	)

	## Most panels need no more than a fill and a line. A shadow lifts one off the page,
	## a line on one side marks it, and a gradient or a material sets it apart.
	panels : () -> Elem(ctx)
	panels = || {
		panel = |look, title, use| Ui.box(
			{ ..look, width: Fill, height: Fixed(84) },
			Ui.vstack({ spacing: 2, width: Fill }, [Ui.text(Engine.const(title), { style: Headline }), Ui.text(Engine.const(use), { style: Callout, overflow: Wrap, width: Fill })]),
		)
		Ui.vstack(
			{ spacing: 16, align: Fill, width: Fill },
			[
				Ui.grid(
					# A shadow takes no room, so the space around the panels leaves it some.
					{ columns: AutoFill({ min_width: 170 }), spacing_x: 16, spacing_y: 16, padding: All(8) },
					[
						panel({ fill: TextBackground, shadow: DropShadow({ blur: 10, down: 3 }) }, "Raised", "A card that can be picked up."),
						panel({ fill: TextBackground, border: Sides({ color: Orange, widths: { leading: 4 } }) }, "Marked", "A note to read first."),
						panel({ fill: Gradient({ colors: [Adaptive({ light: 0xd8ecff, dark: 0x123a5c }), Adaptive({ light: 0xf1e4ff, dark: 0x3c2358 })], direction: ToBottomTrailing }) }, "Coloured", "A welcome, once in a window."),
						panel({ fill: TextBackground, border: Line({ color: Separator, width: 1 }), opacity: 0.5 }, "Faded", "A draft that is not in use."),
						panel({ fill: Clear, radius: 0, border: Sides({ color: Separator, widths: { top: 1, bottom: 1 } }) }, "Ruled", "One part of a longer page."),
					],
				),
				# The material blurs the colours that it stands on.
				Ui.overlay(
					{ horizontal: Trailing, vertical: Center },
					Ui.box({ fill: Gradient({ colors: [Teal, Indigo, Pink], direction: ToTrailing }), width: Fill, height: Fixed(96) }, Ui.empty()),
					Ui.box({ fill: Material(Popover), shadow: DropShadow({}) }, Ui.text("A caption over a picture", {})),
				),
			],
		)
	}

	## The sheet is wider and higher than the area that shows it.
	drawing : () -> Elem(ctx)
	drawing = || {
		square = |row, column| Ui.box(
			{ fill: if ((row + column) % 2 == 0) ControlBackground else UnderPageBackground, radius: 0, padding: All(8), width: Fixed(120), height: Fixed(60) },
			Ui.text(Engine.const("${column.to_str()}, ${row.to_str()}"), { style: Caption1 }),
		)
		places : List(U64)
		places = [1, 2, 3, 4, 5, 6, 7, 8]
		Ui.scroll(
			{ axis: Both, height: Fixed(180), width: Fill },
			Ui.vstack({ spacing: 0 }, places.map(|row| Ui.hstack({ spacing: 0 }, places.map(|column| square(row, column))))),
		)
	}
}
