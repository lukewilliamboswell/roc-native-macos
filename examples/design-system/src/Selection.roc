import pf.Engine exposing [Elem]
import pf.Ui
import Samples
import Theme

## The settings of a drawing, each with the control that suits it.
Selection := [].{

	Sample : {
		grid : Bool,
		guides : Bool,
		rulers : Bool,
		snaps : Bool,
		align : Str,
		view : Str,
		unit : Str,
		opacity : I64,
		zoom : I64,
		copies : I64,
		stars : I64,
		proof : Bool,
		paper : Str,
		tray : Str,
	}

	view : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	view = || Engine.state(
		{ grid: Bool.True, guides: Bool.False, rulers: Bool.False, snaps: Bool.True, align: "Leading", view: "Canvas", unit: "Points", opacity: 80, zoom: 100, copies: 2, stars: 4, proof: Bool.True, paper: "A4", tray: "Upper tray" },
		|sample| Samples.page([
			|theme| Samples.columns(
				theme,
				[
					[
						Samples.group(theme, 0, "On or off", |own| [switches(own, sample)]),
						Samples.group(theme, 1, "A value in a range", |own| [ranges(own, sample)]),
					],
					[
						Samples.group(theme, 2, "One of several", |own| [choices(own, sample)]),
						Samples.group(theme, 3, "How much there is", |own| [levels(own, sample)]),
						Samples.group(theme, 4, "A colour of the app’s own", |own| [tinted(own, sample)]),
					],
				],
			),
		]),
	)

	## The first checkbox stands for the three below it. It shows a dash while only
	## some of them are on.
	switches : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	switches = |theme, sample| {
		now = sample.signal()
		part = |title, checked, set| Ui.checkbox(Engine.const(title), { size: theme.control.size, tint: theme.control.bezel, checked: now.map(checked), on_change: sample.set_value(set), enabled: Samples.enabled() })
		Ui.vstack(
			{ spacing: theme.space.lines, align: Leading },
			[
				Ui.aggregate_checkbox(
					"Helpers on the canvas",
					{
						size: theme.control.size,
						tint: theme.control.bezel,
						state: now.map(|{ grid, guides, rulers, .. }| Ui.check_state([grid, guides, rulers])),
						on_change: sample.set_value(|held, on| { ..held, grid: on, guides: on, rulers: on }),
						enabled: Samples.enabled(),
					},
				),
				Ui.vstack(
					{ spacing: theme.space.lines, align: Leading, padding: Each({ top: 0, leading: 20, bottom: 0, trailing: 0 }) },
					[
						part("Grid", |{ grid, .. }| grid, |held, grid| { ..held, grid }),
						part("Guides", |{ guides, .. }| guides, |held, guides| { ..held, guides }),
						part("Rulers", |{ rulers, .. }| rulers, |held, rulers| { ..held, rulers }),
					],
				),
				Ui.hstack({ align: FirstBaseline }, [Samples.control_label(theme, "Snap to the grid"), Ui.toggle_switch("Snap to the grid", { size: theme.control.size, checked: now.map(|{ snaps, .. }| snaps), on_change: sample.set_value(|held, snaps| { ..held, snaps }), enabled: Samples.enabled() })]),
			],
		)
	}

	choices : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	choices = |theme, sample| {
		now = sample.signal()
		Ui.form_grid(
			{ row_spacing: theme.space.rows },
			[
				Ui.form_row([
					Samples.control_label(theme, "Align"),
					Ui.radio_group(now.map(|{ align, .. }| align), { label: "Align", size: theme.control.size, tint: theme.control.bezel, choices: Engine.const(Ui.choices(["Leading", "Centre", "Trailing"])), direction: Horizontal, on_change: sample.set_value(|held, align| { ..held, align }), enabled: Samples.enabled() }),
				]),
				Ui.form_row([
					Samples.control_label(theme, "View"),
					Ui.segmented(now.map(|{ view: shown, .. }| shown), { label: "View", size: theme.control.size, tint: theme.control.bezel, choices: Engine.const(Ui.choices(["Canvas", "Outline", "Preview"])), on_change: sample.set_value(|held, shown| { ..held, view: shown }), enabled: Samples.enabled() }),
				]),
				Ui.form_row([
					Samples.control_label(theme, "Units"),
					Ui.dropdown(now.map(|{ unit, .. }| unit), { label: "Units", size: theme.control.size, bezel: theme.control.menu, choices: Engine.const(Ui.choices(["Points", "Pixels", "Millimetres", "Inches"])), on_change: sample.set_value(|held, unit| { ..held, unit }), enabled: Samples.enabled() }),
				]),
			],
		)
	}

	## Only what is on has the colour, and the titles stay as they are. A dropdown
	## without a bezel has it on its title and its arrows.
	tinted : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	tinted = |theme, sample| {
		now = sample.signal()
		size = theme.control.size
		tint = Tinted(theme.palette.brand_bezel)
		Ui.form_grid(
			{ row_spacing: theme.space.rows },
			[
				Ui.form_row([
					Samples.control_label(theme, "Paper"),
					Ui.radio_group(now.map(|{ paper, .. }| paper), { label: "Paper", choices: Engine.const(Ui.choices(["A4", "Letter"])), direction: Horizontal, on_change: sample.set_value(|held, paper| { ..held, paper }), size, tint, enabled: Samples.enabled() }),
				]),
				Ui.form_row([
					Samples.control_label(theme, "Tray"),
					Ui.dropdown(now.map(|{ tray, .. }| tray), { label: "Tray", choices: Engine.const(Ui.choices(["Upper tray", "Lower tray"])), on_change: sample.set_value(|held, tray| { ..held, tray }), bezel: Borderless, size, tint: Tinted(theme.palette.brand), enabled: Samples.enabled() }),
				]),
				Ui.form_row([
					Samples.control_label(theme, "Options"),
					Ui.checkbox("Print a proof", { checked: now.map(|{ proof, .. }| proof), on_change: sample.set_value(|held, proof| { ..held, proof }), size, tint, enabled: Samples.enabled() }),
				]),
			],
		)
	}

	## The marks of the second slider are the only values that it takes.
	ranges : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	ranges = |theme, sample| {
		now = sample.signal()
		Ui.form_grid(
			{ columns: [Trailing, Fill, Trailing], row_spacing: theme.space.rows, width: Fill },
			[
				Ui.form_row([
					Samples.control_label(theme, "Opacity"),
					Ui.slider(now.map(|{ opacity, .. }| opacity), { label: "Opacity", size: theme.control.size, tint: theme.control.tint, range: Engine.const({ min: 0, max: 100 }), spoken: now.map(|{ opacity, .. }| percent(opacity)), on_input: sample.set_value(|held, opacity| { ..held, opacity }), enabled: Samples.enabled(), width: Fill }),
					Samples.beside(now.map(|{ opacity, .. }| percent(opacity)), theme.type.number),
				]),
				Ui.form_row([
					Samples.control_label(theme, "Zoom"),
					Ui.slider(now.map(|{ zoom, .. }| zoom), { label: "Zoom", size: theme.control.size, tint: theme.control.tint, range: Engine.const({ min: 50, max: 250 }), ticks: StopAtTicks(5), spoken: now.map(|{ zoom, .. }| percent(zoom)), on_input: sample.set_value(|held, zoom| { ..held, zoom }), enabled: Samples.enabled(), width: Fill }),
					Samples.beside(now.map(|{ zoom, .. }| percent(zoom)), theme.type.number),
				]),
				Ui.form_row([
					Samples.control_label(theme, "Copies"),
					Ui.hstack({ width: Fill, spacing: theme.space.controls }, [Ui.stepper(now.map(|{ copies, .. }| copies), { label: "Copies", size: theme.control.size, range: Engine.const({ min: 1, max: 9 }), on_change: sample.set_value(|held, copies| { ..held, copies }), enabled: Samples.enabled() }), Samples.beside(now.map(|{ copies, .. }| copies.to_str()), theme.type.number), Ui.spacer()]),
					Ui.empty(),
				]),
			],
		)
	}

	## The first two follow the number of copies. A person can set the stars.
	levels : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	levels = |theme, sample| {
		now = sample.signal()
		copies = now.map(|{ copies: count, .. }| count)
		Ui.form_grid(
			{ columns: [Trailing, Fill], row_spacing: theme.space.rows, width: Fill },
			[
				Ui.form_row([
					Samples.control_label(theme, "Ink for the copies"),
					Ui.level_indicator(copies, { label: "Ink for the copies", size: theme.control.size, tint: theme.control.tint, range: Engine.const({ min: 0, max: 9 }), warning: Engine.const(From(6)), critical: Engine.const(From(8)), enabled: Samples.enabled(), width: Fill }),
				]),
				Ui.form_row([
					Samples.control_label(theme, "Sheets in the tray"),
					Ui.level_indicator(copies.map(|count| 9 - count), { label: "Sheets in the tray", size: theme.control.size, tint: theme.control.tint, range: Engine.const({ min: 0, max: 9 }), style: DiscreteCapacity, enabled: Samples.enabled(), width: Fill }),
				]),
				Ui.form_row([
					Samples.control_label(theme, "Rating"),
					Ui.level_indicator(now.map(|{ stars, .. }| stars), { label: "Rating", size: theme.control.size, tint: theme.control.tint, range: Engine.const({ min: 0, max: 5 }), style: Rating, on_change: Handled(sample.set_value(|held, stars| { ..held, stars })), enabled: Samples.enabled() }),
				]),
			],
		)
	}
}

percent : I64 -> Str
percent = |value| "${value.to_str()}%"
