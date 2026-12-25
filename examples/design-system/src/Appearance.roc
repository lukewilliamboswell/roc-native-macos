import pf.Engine exposing [Elem, Signal]
import pf.SystemFacts
import pf.Ui
import Samples
import State
import Theme

## The material, the title bar and the size limits of a window, tried on a second
## window, and what the person has set for the whole system.
Appearance := [].{

	view : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	view = || Samples.page([
		|theme| Samples.columns(theme, [[Samples.group(theme, 0, "A window to try", |own| [settings(own), saving(own)])], [Samples.group(theme, 1, "Settings of the system", |own| [facts(own)])]]),
	])

	settings : Theme -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	settings = |theme| {
		now = State.cells.preview.signal()
		change = |f| Engine.handle(|key| [State.cells.preview.update(|look| f(look, key))])
		Ui.form_grid(
			{ row_spacing: theme.space.rows },
			[
				Ui.form_row([
					Samples.label(theme, "Background"),
					Ui.dropdown(
						now.map(|{ background, .. }| Ui.encode_window_background(background)),
						{
							label: "Background",
							size: theme.control.size,
							bezel: theme.control.menu,
							choices: Engine.const(backgrounds.map(|(label, background)| { key: Ui.encode_window_background(background), label })),
							on_change: change(|look, key| { ..look, background: Ui.decode_window_background(key) ?? look.background }),
						},
					),
				]),
				Ui.form_row([
					Samples.label(theme, "Title bar"),
					Ui.radio_group(
						now.map(|{ title_bar, .. }| Ui.encode_window_title_bar(title_bar)),
						{
							label: "Title bar",
							size: theme.control.size,
							tint: theme.control.bezel,
							choices: Engine.const([("Standard", Standard), ("Transparent", Transparent), ("Over the content", OverContent)].map(|(label, title_bar)| { key: Ui.encode_window_title_bar(title_bar), label })),
							on_change: change(|look, key| { ..look, title_bar: Ui.decode_window_title_bar(key) ?? look.title_bar }),
						},
					),
				]),
				Ui.form_row([
					Samples.label(theme, "Size"),
					Ui.segmented(
						now.map(|{ limits, .. }| State.limits_word(limits)),
						{
							label: "Size",
							size: theme.control.size,
							tint: theme.control.bezel,
							choices: Engine.const([{ key: "compact", label: "Compact" }, { key: "standard", label: "Standard" }, { key: "any", label: "Any" }]),
							on_change: change(|look, key| { ..look, limits: State.limits_from(key) ?? look.limits }),
						},
					),
				]),
			],
		)
	}

	## What is saved comes back at the next launch, and with Revert.
	saving : Theme -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	saving = |theme| {
		now = State.cells.preview.signal()
		saved = State.cells.saved_preview.signal()
		is_changed = now.map2(saved, |look, kept| look != kept)
		Ui.hstack(
			{},
			[
				Engine.when(
					State.cells.is_preview_open.signal(),
					|| Ui.button("Close Window", { bezel: theme.control.button, size: theme.control.size, on_press: Engine.handle(|_| [State.cells.is_preview_open.set(Bool.False)]) }),
					|| Ui.button("Open Window", { bezel: theme.control.button, size: theme.control.size, on_press: Engine.handle(|_| [State.cells.is_preview_open.set(Bool.True)]) }),
				),
				Ui.spacer(),
				Ui.button("Save", { bezel: theme.control.button, size: theme.control.size, on_press: Engine.handle_by(now, |look, _| [State.cells.saved_preview.set(look)]), enabled: is_changed }),
				Ui.button("Revert", { bezel: theme.control.button, size: theme.control.size, on_press: Engine.handle_by(saved, |kept, _| [State.cells.preview.set(kept)]), enabled: is_changed }),
				Ui.button("Reset", { bezel: theme.control.button, size: theme.control.size, on_press: Engine.handle(|_| [State.cells.preview.set(State.usual_preview)]), enabled: now.map(|look| look != State.usual_preview) }),
			],
		)
	}

	## They change while the app runs. AppKit's own controls follow them by themselves.
	facts : Theme -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	facts = |theme| {
		line = |title, says| Ui.form_row([Samples.label(theme, title), Ui.text(State.cells.facts.signal().map(says), theme.type.quiet)])
		Ui.form_grid(
			{ row_spacing: theme.space.details },
			[
				line("Appearance", |{ scheme, .. }| if (scheme == Dark) "Dark" else "Light"),
				line("Contrast", |{ contrast, .. }| if (contrast == Increased) "Increased" else "Standard"),
				line("Motion", |{ motion, .. }| if (motion == Reduced) "Reduced" else "Full"),
				line("Transparency", |{ transparency, .. }| if (transparency == Reduced) "Reduced" else "Full"),
				line("Colours", |{ colors, .. }| if (colors == Inverted) "Inverted" else "Normal"),
			],
		)
	}

	## The second window. It has the scheme of the gallery and the look that is
	## chosen here.
	window : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	window = || {
		look = State.cells.preview.signal()
		limits = look.map(|now| now.limits)
		close = Engine.handle(|_| [State.cells.is_preview_open.set(Bool.False)])
		Ui.window(
			{
				title: Engine.const(Title("Preview")),
				startup: { size: Size({ width: 560, height: 420 }) },
				appearance: look.map2(State.cells.scheme.signal(), |{ background, title_bar, .. }, scheme| Ui.WindowAppearance.{ scheme, background, title_bar }),
				min_size: limits.map(|now| bounds(now).min),
				max_size: limits.map(|now| bounds(now).max),
				on_state_change: Handle(Engine.handle(|presented| [State.cells.preview_state.set(presented)])),
				close: Handle(close),
			},
			Ui.vstack(
				{ padding: All(40), align: Leading, width: Fill, height: Fill },
				[
					Samples.text("Harbour", |theme| { ..theme.type.title, color: theme.type.name.color }),
					Samples.text("The background and the title bar are the ones that you choose in the gallery.", |theme| { ..theme.type.body, overflow: Wrap, width: Fill }),
					Samples.text(
						State.cells.preview_state.signal().map2(
							limits,
							|presented, now| {
								size = size_text(now)
								match presented {
									Zoomed => "Zoomed. ${size}"
									FullScreen => "Full screen. ${size}"
									_ => size
								}
							},
						),
						|theme| theme.type.quiet,
					),
				],
			),
		)
	}
}

backgrounds : List((Str, Ui.WindowBackground))
backgrounds = [
	("Opaque", Opaque),
	("Paper", Solid(Adaptive({ light: 0xfaf3e3, dark: 0x2a2118 }))),
	("Under the window", Material(UnderWindowBackground)),
	("Content", Material(ContentBackground)),
	("Sidebar", Material(Sidebar)),
	("Header", Material(HeaderView)),
	("Heads-up display", Material(HudWindow)),
]

## The smallest and the largest size, in points. The window and its text read the same numbers.
sizes : State.Limits -> [Any, Between({ least : (U32, U32), most : (U32, U32) })]
sizes = |limits| match limits {
	Compact => Between({ least: (520, 420), most: (820, 640) })
	Standard => Between({ least: (720, 520), most: (1280, 900) })
	AnySize => Any
}

bounds : State.Limits -> { min : Ui.WindowBounds, max : Ui.WindowBounds }
bounds = |limits| {
	size = |(width, height)| Constrained({ width: Points(width), height: Points(height) })
	match sizes(limits) {
		Between({ least, most }) => { min: size(least), max: size(most) }
		Any => { min: Unbounded, max: Unbounded }
	}
}

size_text : State.Limits -> Str
size_text = |limits| {
	size = |(width, height)| "${width.to_str()} × ${height.to_str()}"
	match sizes(limits) {
		Between({ least, most }) => "${size(least)} to ${size(most)} points"
		Any => "Any size"
	}
}
