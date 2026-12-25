import pf.Engine exposing [Elem]
import pf.Ui
import Samples
import State

## The roles and the bezels of a button, and the menus that hold several actions.
Buttons := [].{

	## The last action, whether the help is open, and what the tinted controls show.
	Sample : { did : Str, is_help_open : Bool, span : Str, volume : I64 }

	view : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	view = || Engine.state(
		{ did: "Nothing yet", is_help_open: Bool.False, span: "Week", volume: 60 },
		|sample| Samples.page([
			Samples.group("What a button does", [roles(sample), Ui.status_text(sample.signal().map(|{ did, .. }| "Last action: ${did}"), { text: { color: SecondaryLabel } })]),
			Samples.group("How a button is drawn", [bezels(sample)]),
			Samples.group("A colour of the app’s own", [tints(sample)]),
			Samples.group("Several actions", [menus(sample)]),
			Samples.group("Help and links", [help(sample)]),
		]),
	)

	## Return presses the default button and Escape the one that cancels.
	roles : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	roles = |sample| Ui.wrap(
		{},
		[("Export", Default), ("Duplicate", Normal), ("Cancel", Cancel), ("Delete", Destructive)].map(
			|(title, role)| Ui.button(Engine.const(title), { role, on_press: did(sample, title), enabled: Samples.enabled() }),
		),
	)

	bezels : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	bezels = |sample| Ui.wrap(
		{ spacing_x: 12, spacing_y: 12 },
		[("Push", Push), ("Flexible push", FlexiblePush), ("Toolbar", Toolbar), ("Accessory bar", AccessoryBar), ("Badge", Badge), ("Small square", SmallSquare), ("Borderless", Borderless)].map(
			|(title, bezel)| Ui.button(Engine.const(title), { bezel, on_press: did(sample, title), enabled: Samples.enabled() }),
		).concat([
			# A button without a title says its name in a tooltip.
			Ui.tooltip("Share", Ui.button("Share", { bezel: Circular, icon: Symbol("square.and.arrow.up"), title_display: Hidden, on_press: did(sample, "Share"), enabled: Samples.enabled() })),
			Ui.button("Add Page", { icon: Symbol("plus"), on_press: did(sample, "Add Page"), enabled: Samples.enabled() }),
		]),
	)

	## The colour marks what belongs together here. AppKit picks a title that can be
	## read on it, and each control still says in words what it does.
	tints : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	tints = |sample| {
		tint = Tinted(Purple)
		now = sample.signal()
		Ui.wrap(
			{ spacing_x: 12, spacing_y: 12 },
			[
				Ui.button("Publish", { tint, on_press: did(sample, "Publish"), enabled: Samples.enabled() }),
				Ui.button("Favourite", { tint, bezel: Borderless, icon: Symbol("star.fill"), on_press: did(sample, "Favourite"), enabled: Samples.enabled() }),
				Ui.segmented(now.map(|{ span, .. }| span), { label: "Span", tint, choices: Engine.const(Ui.choices(["Day", "Week", "Month"])), on_change: sample.set_value(|held, span| { ..held, span }), enabled: Samples.enabled() }),
				Ui.slider(now.map(|{ volume, .. }| volume), { label: "Volume", tint, range: Engine.const({ min: 0, max: 100 }), on_input: sample.set_value(|held, volume| { ..held, volume }), enabled: Samples.enabled(), width: Fixed(140) }),
				Ui.level_indicator(now.map(|{ volume, .. }| volume), { label: "Loudness", tint, range: Engine.const({ min: 0, max: 100 }), enabled: Samples.enabled(), width: Fixed(100) }),
			],
		)
	}

	menus : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	menus = |sample| {
		items = |titles| titles.map(|title| Ui.menu_action({ title: Engine.const(title), on_run: did(sample, title), enabled: Samples.enabled() }))
		Ui.hstack(
			{ spacing: 16 },
			[
				Ui.menu_button("Export As", { items: items(["PNG Picture", "PDF Document"]).concat([Ui.menu_separator()]).concat(items(["SVG Drawing"])), enabled: Samples.enabled() }),
				Ui.context_menu(
					items(["Open", "Rename", "Move to Bin"]),
					Ui.box({ border: Line({ color: Separator, width: 1 }) }, Ui.hstack({}, [Ui.image("doc.richtext", { color: Accent }), Ui.text("Harbour poster", {}), Ui.text("Control-click for its commands", { color: SecondaryLabel })])),
				),
			],
		)
	}

	help : Engine.State(ctx, Sample) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	help = |sample| Ui.hstack(
		{ spacing: 16 },
		[
			Ui.popover(
				{
					label: "Help for exporting",
					presentation: sample.signal().map(|{ is_help_open, .. }| if (is_help_open) Presented else Dismissed),
					on_dismiss: sample.update(|held| { ..held, is_help_open: Bool.False }),
					content: || Ui.vstack({ padding: All(16), width: Fixed(260) }, [Ui.text("A picture has the size of the page. A drawing stays sharp at any size.", { overflow: Wrap, width: Fill })]),
				},
				Ui.button("Help for exporting", { bezel: Help, on_press: sample.update(|held| { ..held, is_help_open: !held.is_help_open }), enabled: Samples.enabled() }),
			),
			Ui.link("See the system’s colours", { on_press: Engine.handle(|_| State.show(Tokens)), enabled: Samples.enabled() }),
		],
	)
}

did : Engine.State(ctx, Buttons.Sample), Str -> Engine.HandlerOf(ctx, p)
did = |sample, title| sample.update(|held| { ..held, did: title })
