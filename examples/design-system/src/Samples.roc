import logic.Catalog
import pf.Engine exposing [Elem, Signal]
import pf.Ui
import Banner
import State
import Theme

## The page that a category of samples stands on.
Samples := [].{

	## Whether the samples can be used. A setting in the inspector turns them off.
	enabled : () -> Signal(ctx, Bool)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	enabled = || State.cells.are_samples_on.signal()

	## A part of a page in the chosen theme. Another theme builds it anew, because a
	## control takes its size and its tint only once. Keep what the part shows in a
	## state around it.
	themed : (Theme -> Elem(ctx)) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	themed = |part| Engine.switch(State.cells.theme.signal(), Theme.names, |name| part(Theme.named(name)))

	## A text in one of the looks of the theme, which changes where it stands.
	text : Signal(ctx, Str), (Theme -> Ui.TextProps) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	text = |words, look| Ui.text_s(words, State.cells.theme.signal().map(|name| look(Theme.named(name))))

	## The colour of the divider in a split view that stays while the theme changes.
	divider : () -> Signal(ctx, Ui.Tint)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	divider = || State.cells.theme.signal().map(|name| Theme.named(name).divider)

	## A page that is a tool of its own. `Whole` fills the window.
	tool_page : [Flowing, Whole], Elem(ctx) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	tool_page = |part, content| {
		sheet = Ui.box_s(
			State.cells.theme.signal().map(
				|name| {
					box = Theme.named(name).sheet
					if (part == Whole) box else { ..box, height: Auto }
				},
			),
			content,
		)
		match part {
			Whole => Ui.vstack_s(State.cells.theme.signal().map(|name| { ..inset(Theme.named(name)), height: Fill }), [page_title(), sheet])
			Flowing => flowing([page_title(), sheet])
		}
	}

	## The title and the groups below each other. They scroll when the window is low, and
	## the title with them, so that nothing is ever cut off below it.
	page : List((Theme -> Elem(ctx))) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	page = |groups| flowing([page_title()].concat(groups.map(Samples.themed)))

	## Samples under a title. The place among the groups of the page chooses the colour,
	## in a theme that has several, and what is in the group gets the theme in that colour.
	group : Theme, U64, Str, (Theme -> List(Elem(ctx))) -> Elem(ctx)
	group = |whole, place, title, content| {
		theme = whole.at(place)
		heading = Ui.text(Engine.const(title), theme.type.heading)
		parts = Ui.vstack({ spacing: theme.space.parts, align: Fill, width: Fill }, content(theme))
		match theme.group {
			GroupBox => Ui.group_box({ title: Engine.const(title), width: Fill }, parts)
			Titled(box) => Ui.vstack({ spacing: theme.space.title, align: Fill, width: Fill }, [heading, Ui.box(box, parts)])
			Card(box) => Ui.box(box, Ui.vstack({ spacing: theme.space.parts, align: Fill, width: Fill }, [heading, parts]))
			Barred({ box, bar, inside }) => Ui.box(box, Ui.vstack({ spacing: 0, align: Fill, width: Fill }, [Ui.box(bar, heading), Ui.box(inside, parts)]))
		}
	}

	## Groups side by side, below each other in each column, for controls that need little
	## width. A narrow window has the columns below each other.
	columns : Theme, List(List(Elem(ctx))) -> Elem(ctx)
	columns = |theme, sides| Ui.grid(
		{ columns: AutoFill({ min_width: 320 }), spacing_x: theme.space.groups, spacing_y: theme.space.groups, width: Fill },
		sides.map(|groups| Ui.vstack({ spacing: theme.space.groups, align: Fill, width: Fill }, groups)),
	)

	## A field in the look of the theme. Without a bezel it stands in the theme’s box.
	field : Theme, (Ui.FieldBorder -> Elem(ctx)) -> Elem(ctx)
	field = |theme, draw| if (theme.field.every) Samples.plain_field(theme, draw) else draw(Bezel)

	plain_field : Theme, (Ui.FieldBorder -> Elem(ctx)) -> Elem(ctx)
	plain_field = |theme, draw| Ui.box(theme.field.box, draw(theme.field.border))

	## A field that stands on the ground of the window. In a theme with cards it is one of them.
	field_on_ground : Theme, (Ui.FieldBorder -> Elem(ctx)) -> Elem(ctx)
	field_on_ground = |theme, draw| match theme.group {
		Card({ fill, .. }) => Samples.field({ ..theme, field: { ..theme.field, box: { ..theme.field.box, fill } } }, draw)
		_ => Samples.field(theme, draw)
	}

	## Longer text in the look of the fields of the theme.
	writing : Theme, Signal(ctx, Str), { label : Str, on_input : Engine.Handler(ctx) } -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	writing = |theme, words, { label: name, on_input }| {
		area = |border, background| Ui.text_area(words, { label: Engine.const(name), size: theme.control.size, color: theme.type.body.color, border, background, tint: theme.control.tint, on_input, enabled: Samples.enabled() })
		if (theme.field.every) Ui.box(theme.field.box, area(NoBorder, Clear)) else area(Bezel, TextBackground)
	}

	## A list, an outline or tiles, in the frame that the theme has for them.
	framed : Theme, Elem(ctx) -> Elem(ctx)
	framed = |theme, content| match theme.rows.frame {
		Native => content
		Framed(box) => Ui.box(box, content)
	}

	## A frame stands clear of the divider of a split view, which is a line of its own.
	beside_divider : Elem(ctx) -> Elem(ctx)
	beside_divider = |content| Ui.vstack({ align: Fill, width: Fill, height: Fill, padding: Each({ trailing: 16 }) }, [content])

	## A setting that applies at once, in the way of the theme.
	setting : Theme, Str, { checked : Signal(ctx, Bool), enabled : Signal(ctx, Bool), on_change : Engine.HandlerOf(ctx, Bool) } -> Elem(ctx)
	setting = |theme, title, { checked, enabled: usable, on_change }| match theme.control.setting {
		Switch => Ui.toggle_switch(Engine.const(title), { checked, enabled: usable, size: theme.control.size, label_placement: Leading, on_change })
		Checkbox => Ui.checkbox(Engine.const(title), { checked, enabled: usable, size: theme.control.size, tint: theme.control.bezel, on_change })
	}

	## A sample of a colour. Between the colour and its edge is a ring, so that it stands out on
	## the page, on a selection in the same colour, and if it is as light or dark as the page.
	swatch : Theme, Signal(ctx, Ui.Color), { width : U32, height : U32 } -> Elem(ctx)
	swatch = |theme, fill, { width, height }| Ui.box(
		{ fill: Solid(TextBackground), border: Line({ color: Separator, width: 1 }), radius: theme.corner(5), padding: All(2), width: Fixed(width), height: Fixed(height) },
		Ui.box_s(fill.map(|now| { fill: Solid(now), radius: theme.corner(3), padding: Zero, width: Fill, height: Fill }), Ui.empty()),
	)

	## The name of a sample beside it, and a text that belongs to one. They fade with the sample.
	control_label : Theme, Str -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	control_label = |theme, words| Samples.beside(Engine.const(words), theme.type.body)

	beside : Signal(ctx, Str), Ui.TextProps -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	beside = |words, look| Ui.text_s(words, Samples.enabled().map(|on| if (on) look else { ..look, color: SecondaryLabel }))

	## A sample that has no look of its own for when it can't be used. It fades with the others.
	fading : Ui.BoxProps, Elem(ctx) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	fading = |look, content| Ui.box_s(Samples.enabled().map(|on| if (on) look else { ..look, opacity: 0.5 }), content)

	## The name of a part that is always there.
	label : Theme, Str -> Elem(ctx)
	label = |theme, title| Ui.text(Engine.const(title), theme.type.body)
}

## The room at the edges of the page and between its groups. It is inside of what scrolls,
## so that the shadow of a control at the edge is not cut off.
inset : Theme -> Ui.VStackProps
inset = |theme| {
	{ page: { top, sides, bottom }, groups, .. } = theme.space
	{ spacing: groups, align: Fill, width: Fill, padding: Each({ top, leading: sides, trailing: sides, bottom }) }
}

## A wide window has the page in its middle, no wider than two columns of groups need.
flowing : List(Elem(ctx)) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
flowing = |content| Ui.scroll(
	{ width: Fill, height: Fill },
	Ui.vstack({ align: Center, width: Fill }, [Ui.vstack_s(State.cells.theme.signal().map(|name| { ..inset(Theme.named(name)), width: FillAtMost(960) }), content)]),
)

## The name of the category, and what it is for.
page_title : () -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _)]
page_title = || {
	about = State.cells.category.signal().map(Catalog.about)
	Samples.themed(
		|theme| {
			words = Ui.box(
				theme.header,
				Ui.vstack(
					{ spacing: 4, align: Fill, width: Fill },
					[
						Ui.text(about.map(|{ title: name, .. }| name), theme.type.title),
						Ui.text(about.map(|{ summary, .. }| summary), theme.type.summary),
					],
				),
			)
			match theme.banner {
				NoBanner => words
				Banner(props) => Ui.overlay({ sized_by: Foreground, vertical: Fill, padding: Zero, width: Fill }, Banner.view(props), words)
			}
		},
	)
}
