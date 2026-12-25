import pf.Engine exposing [Elem]
import pf.Ui
import Samples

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
			Samples.group("On or off", [switches(sample)]),
			Samples.group("One of several", [choices(sample)]),
			Samples.group("A colour of the app’s own", [tinted(sample)]),
			Samples.group("A value in a range", [ranges(sample)]),
			Samples.group("How much there is", [levels(sample)]),
		]),
	)

	## The first checkbox stands for the three below it. It shows a dash while only
	## some of them are on.
	switches : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	switches = |sample| {
		now = sample.signal()
		part = |title, checked, set| Ui.checkbox(Engine.const(title), { checked: now.map(checked), on_change: sample.set_value(set), enabled: Samples.enabled() })
		Ui.vstack(
			{ spacing: 6, align: Leading },
			[
				Ui.aggregate_checkbox(
					"Helpers on the canvas",
					{
						state: now.map(|{ grid, guides, rulers, .. }| Ui.check_state([grid, guides, rulers])),
						on_change: sample.set_value(|held, on| { ..held, grid: on, guides: on, rulers: on }),
						enabled: Samples.enabled(),
					},
				),
				Ui.vstack(
					{ spacing: 6, align: Leading, padding: Each({ top: 0, leading: 20, bottom: 0, trailing: 0 }) },
					[
						part("Grid", |{ grid, .. }| grid, |held, grid| { ..held, grid }),
						part("Guides", |{ guides, .. }| guides, |held, guides| { ..held, guides }),
						part("Rulers", |{ rulers, .. }| rulers, |held, rulers| { ..held, rulers }),
					],
				),
				Ui.toggle_switch("Snap to the grid", { checked: now.map(|{ snaps, .. }| snaps), on_change: sample.set_value(|held, snaps| { ..held, snaps }), label_placement: Leading, enabled: Samples.enabled() }),
			],
		)
	}

	choices : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	choices = |sample| {
		now = sample.signal()
		Ui.form_grid(
			{ row_spacing: 12 },
			[
				Ui.form_row([
					Ui.text("Align", {}),
					Ui.radio_group(now.map(|{ align, .. }| align), { label: "Align", choices: Engine.const(Ui.choices(["Leading", "Centre", "Trailing"])), direction: Horizontal, on_change: sample.set_value(|held, align| { ..held, align }), enabled: Samples.enabled() }),
				]),
				Ui.form_row([
					Ui.text("View", {}),
					Ui.segmented(now.map(|{ view: shown, .. }| shown), { label: "View", choices: Engine.const(Ui.choices(["Canvas", "Outline", "Preview"])), on_change: sample.set_value(|held, shown| { ..held, view: shown }), enabled: Samples.enabled() }),
				]),
				Ui.form_row([
					Ui.text("Units", {}),
					Ui.dropdown(now.map(|{ unit, .. }| unit), { label: "Units", choices: Engine.const(Ui.choices(["Points", "Pixels", "Millimetres", "Inches"])), on_change: sample.set_value(|held, unit| { ..held, unit }), enabled: Samples.enabled() }),
				]),
			],
		)
	}

	## Only what is on has the colour, and the titles stay as they are. A dropdown
	## without a bezel has it on its title and its arrows.
	tinted : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	tinted = |sample| {
		now = sample.signal()
		Ui.hstack(
			{ spacing: 24 },
			[
				Ui.checkbox("Print a proof", { checked: now.map(|{ proof, .. }| proof), on_change: sample.set_value(|held, proof| { ..held, proof }), tint: Tinted(Purple), enabled: Samples.enabled() }),
				Ui.radio_group(now.map(|{ paper, .. }| paper), { label: "Paper", choices: Engine.const(Ui.choices(["A4", "Letter"])), direction: Horizontal, on_change: sample.set_value(|held, paper| { ..held, paper }), tint: Tinted(Purple), enabled: Samples.enabled() }),
				Ui.dropdown(now.map(|{ tray, .. }| tray), { label: "Tray", choices: Engine.const(Ui.choices(["Upper tray", "Lower tray"])), on_change: sample.set_value(|held, tray| { ..held, tray }), bezel: Borderless, tint: Tinted(Purple), enabled: Samples.enabled() }),
			],
		)
	}

	## The marks of the second slider are the only values that it takes.
	ranges : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	ranges = |sample| {
		now = sample.signal()
		Ui.form_grid(
			{ columns: [Trailing, Leading, Leading], row_spacing: 12 },
			[
				Ui.form_row([
					Ui.text("Opacity", {}),
					Ui.slider(now.map(|{ opacity, .. }| opacity), { label: "Opacity", range: Engine.const({ min: 0, max: 100 }), spoken: now.map(|{ opacity, .. }| percent(opacity)), on_input: sample.set_value(|held, opacity| { ..held, opacity }), enabled: Samples.enabled() }),
					Ui.text(now.map(|{ opacity, .. }| percent(opacity)), { digits: Monospaced }),
				]),
				Ui.form_row([
					Ui.text("Zoom", {}),
					Ui.slider(now.map(|{ zoom, .. }| zoom), { label: "Zoom", range: Engine.const({ min: 50, max: 250 }), ticks: StopAtTicks(5), spoken: now.map(|{ zoom, .. }| percent(zoom)), on_input: sample.set_value(|held, zoom| { ..held, zoom }), enabled: Samples.enabled() }),
					Ui.text(now.map(|{ zoom, .. }| percent(zoom)), { digits: Monospaced }),
				]),
				Ui.form_row([
					Ui.text("Copies", {}),
					Ui.stepper(now.map(|{ copies, .. }| copies), { label: "Copies", range: Engine.const({ min: 1, max: 9 }), on_change: sample.set_value(|held, copies| { ..held, copies }), enabled: Samples.enabled() }),
					Ui.text(now.map(|{ copies, .. }| copies.to_str()), { digits: Monospaced }),
				]),
			],
		)
	}

	## The first two follow the number of copies. A person can set the stars.
	levels : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	levels = |sample| {
		now = sample.signal()
		copies = now.map(|{ copies: count, .. }| count)
		Ui.form_grid(
			{ row_spacing: 12 },
			[
				Ui.form_row([
					Ui.text("Ink for the copies", {}),
					Ui.level_indicator(copies, { label: "Ink for the copies", range: Engine.const({ min: 0, max: 9 }), warning: Engine.const(From(6)), critical: Engine.const(From(8)), enabled: Samples.enabled(), width: Fixed(220) }),
				]),
				Ui.form_row([
					Ui.text("Sheets in the tray", {}),
					Ui.level_indicator(copies.map(|count| 9 - count), { label: "Sheets in the tray", range: Engine.const({ min: 0, max: 9 }), style: DiscreteCapacity, enabled: Samples.enabled(), width: Fixed(220) }),
				]),
				Ui.form_row([
					Ui.text("Rating", {}),
					Ui.level_indicator(now.map(|{ stars, .. }| stars), { label: "Rating", range: Engine.const({ min: 0, max: 5 }), style: Rating, on_change: Handled(sample.set_value(|held, stars| { ..held, stars })), enabled: Samples.enabled() }),
				]),
			],
		)
	}
}

percent : I64 -> Str
percent = |value| "${value.to_str()}%"
