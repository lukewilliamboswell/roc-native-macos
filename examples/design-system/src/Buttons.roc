import pf.Engine exposing [Elem]
import pf.Ui
import Samples
import State
import Theme

## The roles and the bezels of a button, and the menus that hold several actions.
Buttons := [].{

	## The last action, whether the help is open, and what the tinted controls show.
	Sample : { did : Str, is_help_open : Bool, span : Str, volume : I64 }

	view : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	view = || Engine.state(
		{ did: "Nothing yet", is_help_open: Bool.False, span: "Week", volume: 60 },
		|sample| Samples.page([
			|theme| Samples.columns(theme, [[Samples.group(theme, 0, "What a button does", |own| [roles(own, sample), Ui.status_text(sample.signal().map(|{ did, .. }| "Last action: ${did}"), { text: own.type.quiet })])], [Samples.group(theme, 1, "Help and links", |own| [help(own, sample)])]]),
			|theme| Samples.group(theme, 2, "How a button is drawn", |own| [bezels(own, sample)]),
			|theme| Samples.group(theme, 3, "A colour of the app’s own", |own| [tints(own, sample)]),
			|theme| Samples.group(theme, 4, "Several actions", |own| [menus(own, sample)]),
		]),
	)

	## Return presses the default button and Escape the one that cancels.
	roles : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	roles = |theme, sample| Ui.wrap(
		{ spacing_x: theme.space.controls, spacing_y: theme.space.controls, line_align: Center },
		[("Export", Default), ("Duplicate", Normal), ("Cancel", Cancel), ("Delete", Destructive)].map(
			|(title, role)| Ui.button(Engine.const(title), { role, bezel: if (role == Default) theme.control.main else theme.control.button, tint: if (role == Default) theme.control.bezel else Standard, size: theme.control.size, on_press: did(sample, title), enabled: Samples.enabled() }),
		),
	)

	## The bezels are on the first line, and the buttons with a symbol on the second.
	bezels : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	bezels = |theme, sample| {
		line = |buttons| Ui.wrap({ spacing_x: theme.space.controls, spacing_y: theme.space.controls, line_align: Center }, buttons)
		Ui.vstack(
			{ spacing: theme.space.controls, align: Fill, width: Fill },
			[
				line(
					[("Push", Push), ("Flexible push", FlexiblePush), ("Toolbar", Toolbar), ("Accessory bar", AccessoryBar), ("Badge", Badge), ("Small square", SmallSquare), ("Borderless", Borderless)].map(
						|(title, bezel)| Ui.button(Engine.const(title), { bezel, size: theme.control.size, on_press: did(sample, title), enabled: Samples.enabled() }),
					),
				),
				line([
					# A button without a title says its name in a tooltip.
					Ui.tooltip("Share", Ui.button("Share", { bezel: Circular, icon: Symbol("square.and.arrow.up"), title_display: Hidden, size: theme.control.size, on_press: did(sample, "Share"), enabled: Samples.enabled() })),
					Ui.button("Add Page", { bezel: theme.control.button, icon: Symbol("plus"), size: theme.control.size, on_press: did(sample, "Add Page"), enabled: Samples.enabled() }),
				]),
			],
		)
	}

	## The colour marks what belongs together here. AppKit writes a
	## white or a black title on it, and each control still says in words what it does.
	tints : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	tints = |theme, sample| {
		tint = Tinted(theme.palette.brand)
		bezel_tint = Tinted(theme.palette.brand_bezel)
		size = theme.control.size
		now = sample.signal()
		Ui.wrap(
			{ spacing_x: theme.space.controls, spacing_y: theme.space.controls, line_align: Center },
			[
				Ui.button("Publish", { bezel: theme.control.main, tint: bezel_tint, size, on_press: did(sample, "Publish"), enabled: Samples.enabled() }),
				Ui.button("Favourite", { tint, size, bezel: Borderless, icon: Symbol("star.fill"), on_press: did(sample, "Favourite"), enabled: Samples.enabled() }),
				Ui.segmented(now.map(|{ span, .. }| span), { label: "Span", tint: bezel_tint, size, choices: Engine.const(Ui.choices(["Day", "Week", "Month"])), on_change: sample.set_value(|held, span| { ..held, span }), enabled: Samples.enabled() }),
				Ui.slider(now.map(|{ volume, .. }| volume), { label: "Volume", tint, size, range: Engine.const({ min: 0, max: 100 }), on_input: sample.set_value(|held, volume| { ..held, volume }), enabled: Samples.enabled(), width: Fixed(140) }),
				Ui.level_indicator(now.map(|{ volume, .. }| volume), { label: "Loudness", tint, size, range: Engine.const({ min: 0, max: 100 }), enabled: Samples.enabled(), width: Fixed(100) }),
			],
		)
	}

	menus : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	menus = |theme, sample| {
		items = |titles| titles.map(|title| Ui.menu_action({ title: Engine.const(title), on_run: did(sample, title), enabled: Samples.enabled() }))
		Ui.wrap(
			{ spacing_x: theme.space.apart, spacing_y: theme.space.controls, line_align: Center },
			[
				Ui.menu_button("Export As", { items: items(["PNG Picture", "PDF Document"]).concat([Ui.menu_separator()]).concat(items(["SVG Drawing"])), bezel: theme.control.menu, size: theme.control.size, enabled: Samples.enabled() }),
				Ui.context_menu(
					items(["Open", "Rename", "Move to Bin"]),
					Samples.fading(theme.card, Ui.hstack({}, [Ui.image("doc.richtext", { color: theme.palette.symbol }), Samples.label(theme, "Harbour poster"), Ui.text("Control-click for its commands", { ..theme.type.quiet, squeeze: Yield })])),
				),
			],
		)
	}

	help : Theme, Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	help = |theme, sample| Ui.hstack(
		{ spacing: theme.space.apart },
		[
			Ui.popover(
				{
					label: "Help for exporting",
					background: theme.popover(),
					presentation: sample.signal().map(|{ is_help_open, .. }| if (is_help_open) Presented else Dismissed),
					on_dismiss: sample.update(|held| { ..held, is_help_open: Bool.False }),
					content: || Ui.vstack({ padding: All(16), width: Fixed(260) }, [Ui.text("A picture has the size of the page. A drawing stays sharp at any size.", { ..theme.type.body, overflow: Wrap, width: Fill })]),
				},
				Ui.button("Help for exporting", { bezel: Help, size: theme.control.size, on_press: sample.update(|held| { ..held, is_help_open: !held.is_help_open }), enabled: Samples.enabled() }),
			),
			Ui.link("See the system’s colours", { size: theme.control.size, tint: theme.control.tint, on_press: Engine.handle(|_| State.show(Tokens)), enabled: Samples.enabled() }),
		],
	)
}

did : Engine.State(ctx, Buttons.Sample), Str -> Engine.HandlerOf(ctx, p)
did = |sample, title| sample.update(|held| { ..held, did: title })
