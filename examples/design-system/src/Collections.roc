import logic.Catalog
import logic.Palette
import pf.Engine exposing [Elem, OrderedTable, Signal]
import pf.Ui
import Samples
import State
import Theme

## A palette that a person keeps, as a list or as tiles, and the controls of the
## gallery in a tree.
Collections := [].{

	view : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	view = || Ui.split(
		{ axis: Stacked, divider_tint: Samples.divider(), opening_primary: 300, min_primary: 200, min_secondary: 140, remember: Remember("collections") },
		{
			primary: Engine.selected_in_ordered(State.cells.colors, { query: Engine.const({}), keep: Collections.every_color }, |{ only, .. }| palette(only)),
			secondary: Engine.state({ closed: [], chosen: "" }, controls),
		},
	)

	## Both ways to show the palette have one selection, one order and one set of
	## commands, which this mounts beside them.
	palette : Signal(ctx, [One(U64), NotOne]) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	palette = |only| {
		colors = State.cells.colors.rows.signal()
		Ui.vstack(
			{ align: Fill, width: Fill, height: Fill, padding: Each({ bottom: 12 }) },
			[
				Samples.themed(
					|theme| Ui.hstack(
						{},
						[
							Ui.text("Your palette", theme.type.name),
							Ui.text(colors.map(|table| "${table.len().to_str()} of ${Palette.most.to_str()}"), { ..theme.type.quiet, digits: Monospaced }),
							Ui.status_text(State.cells.said.signal(), { text: theme.type.said }),
							Ui.spacer(),
							Ui.segmented(
								State.cells.layout.signal().map(|layout| if (layout == AsList) "List" else "Tiles"),
								{ label: "Show the palette as", size: theme.control.size, tint: theme.control.bezel, choices: Engine.const(Ui.choices(["List", "Tiles"])), on_change: Engine.handle(|key| [State.cells.layout.set(if (key == "List") AsList else AsTiles)]) },
							),
							Ui.button(
								"Add Colour",
								{ bezel: theme.control.button, icon: Symbol("plus"), size: theme.control.size, enabled: colors.map(|table| table.len() < Palette.most), on_press: Engine.handle_by({ colors, only }.Signal.map(|at| at), |at, _| add(at.colors, at.only)) },
							),
						],
					),
				),
				Ui.split(
					{ divider_tint: Samples.divider(), opening_primary: 420, min_primary: 200, min_secondary: 180, remember: Remember("palette") },
					{
						primary: Engine.when(colors.map(|table| table.len() == 0), nothing_yet, || Samples.themed(|theme| Samples.beside_divider(Samples.framed(theme, Engine.when(State.cells.layout.signal().map(|layout| layout == AsList), || rows(theme), || tiles(theme, only)))))),
						secondary: Ui.vstack({ align: Fill, width: Fill, height: Fill, padding: Each({ top: 8, leading: 16 }) }, [Engine.when(only.map(|found| found != NotOne), || details(only), || Samples.text("Select a colour to change it.", |theme| { ..theme.type.quiet, overflow: Wrap, width: Fill }))]),
					},
				),
				Ui.edit_command(Delete, { enabled: only.map(|found| found != NotOne), on_run: Engine.handle_by({ colors, only }.Signal.map(|at| at), |at, _| remove(at.colors, at.only)) }),
				Ui.edit_command(Copy, { enabled: only.map(|found| found != NotOne), on_run: Engine.handle_by({ colors, only }.Signal.map(|at| at), |at, _| copy(at.colors, at.only)) }),
				Engine.watch_latest(
					State.cells.history.signal().map2(colors, |{ is_picking, .. }, table| if (is_picking) Picking(table.to_list()) else NoPick),
					|now| match now {
						Picking(_) => [Engine.timer(700)]
						NoPick => []
					},
					Engine.react(|_, _| [State.cells.history.update(|history| history.settled())]),
				),
				history_command(Undo),
				history_command(Redo),
			],
		)
	}

	## The palette has no filter, so its list shows every colour.
	every_color : {} -> (U64, Palette.Color -> Bool)
	every_color = |_| |_, _| Bool.True

	## The menu of a row and the Palette menu have the same commands. Dragging a row
	## does the same as Move Up and Move Down.
	commands : Signal(ctx, [One(U64), NotOne]) -> List(Elem(ctx))
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	commands = |only| {
		at = { only, colors: State.cells.colors.rows.signal(), category: State.cells.category.signal() }.Signal.map(|now| now)
		command = |title, chord, can, change| Ui.menu_action({
			title,
			key: Key(chord),
			enabled: at.map(|now| now.category == Collections and can(now.colors, now.only)),
			on_run: Engine.handle_by(at, |now, _| change(now.colors, now.only)),
		})
		[
			command("Add Colour", Ui.command_key("n"), |held, _| held.len() < Palette.most, add),
			command("Move Up", Ui.command_key("ArrowUp").with_ctrl(), |held, chosen| beside(held, chosen, Up).is_ok(), |held, chosen| moved_by_one(held, chosen, Up)),
			command("Move Down", Ui.command_key("ArrowDown").with_ctrl(), |held, chosen| beside(held, chosen, Down).is_ok(), |held, chosen| moved_by_one(held, chosen, Down)),
		]
	}

	## Return on the selected row edits its name.
	rows : Theme -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	rows = |theme| Ui.ordered_list(
		{ label: "Palette", selection_shape: theme.rows.selection, border: theme.rows.border, background: theme.rows.background, grid: theme.rows.grid, tint: theme.rows.tint, min_row_height: theme.rows.least_height, width: Fill, height: Fill },
		SelectOne({
			table: State.cells.colors,
			on_move: Handled(Engine.handle_by(State.cells.colors.rows.signal(), |held, { keys, place }| keys.first().map_ok(|key| move(held, key, place)) ?? [])),
			menu: |keys| Collections.commands(keys.map(|chosen| if (chosen.len() == 1) chosen.first().map_ok(|key| One(key)) ?? NotOne else NotOne)),
		}),
		{ query: Engine.const({}), keep: Collections.every_color },
		|key, held| Ui.table_row(
			{ padding: theme.rows.padding },
			[
				swatch(theme, held.signal().map(|{ rgb, .. }| rgb), 18),
				Ui.editable_text(
					held.signal().map(|{ name, .. }| name),
					{ on_commit: Engine.handle_by({ key, colors: State.cells.colors.rows.signal() }.Signal.map(|at| at), |at, name| rename(at.colors, One(at.key), name)), squeeze: Yield },
				),
				Ui.text(held.signal().map(|{ rgb, .. }| Palette.web(rgb)), theme.rows.type.code),
			],
		),
	)

	## A palette is short, so it draws every tile.
	tiles : Theme, Signal(ctx, [One(U64), NotOne]) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	tiles = |theme, only| Ui.tiles(
		{ label: "Palette", selection_shape: theme.rows.selection, border: theme.rows.border, background: theme.rows.background, tint: theme.control.tint, tile_size: { width: 96, height: 80 }, padding: All(8), width: Fill, height: Fill, on_deselect: Handled(Engine.handle(|_| [State.cells.colors.selection.clear()])) },
		Engine.ordered_view(
			State.cells.colors.rows,
			{ window: Engine.const(Engine.every_row) },
			|key, held| Ui.tile(
				{
					selected: key.map2(only.lift_row(), |mine, chosen| if (chosen == One(mine)) Selected else Unselected),
					on_select: Engine.handle_by(key, |chosen, _| [State.cells.colors.selection.select([chosen])]),
				},
				[
					Ui.context_menu(
						Collections.commands(key.map(|mine| One(mine))),
						Ui.vstack(
							{ align: Center, width: Fill, height: Fill, padding: All(8), spacing: 6 },
							[
								swatch(theme, held.signal().map(|{ rgb, .. }| rgb), 40),
								Ui.text(held.signal().map(|{ name, .. }| name), theme.rows.type.caption),
							],
						),
					),
				],
			),
		),
	)

	nothing_yet : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	nothing_yet = || Samples.themed(
		|theme| Ui.vstack(
			{ align: Center, width: Fill, height: Fill, padding: All(24) },
			[
				Ui.image("paintpalette", { style: LargeTitle, color: theme.palette.secondary }),
				Ui.text("No colours yet", theme.type.name),
				Ui.text("Add a colour to try it on text and shapes.", { ..theme.type.quiet, overflow: Wrap }),
			],
		),
	)

	## The selected colour, on a light and a dark ground. The name can be edited here
	## too, because a tile has no room for that.
	details : Signal(ctx, [One(U64), NotOne]) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	details = |only| {
		at = { only, colors: State.cells.colors.rows.signal() }.Signal.map(|now| now)
		shown = at.map(
			|now| match now.only {
				One(key) => now.colors.get(key) ?? { name: "", rgb: 0 }
				NotOne => { name: "", rgb: 0 }
			},
		)
		rgb = shown.map(|color| color.rgb)
		ground = |title, back| Samples.themed(
			|theme| Ui.box(
				{ fill: Solid(Adaptive({ light: back, dark: back })), border: Line({ color: Separator, width: 1 }), radius: theme.corner(8), padding: All(12), width: Fill },
				Ui.vstack(
					{ spacing: 4 },
					[
						Ui.text_s(title, rgb.map(|ink| { style: Title2, color: Adaptive({ light: ink, dark: ink }) })),
						Ui.text_s(
							rgb.map(
								|ink| {
									ratio = Palette.contrast(ink, back)
									"${Palette.ratio_text(ratio)} to 1. ${Palette.verdict(ratio)}."
								},
							),
							Engine.const({ style: Caption1, color: Adaptive({ light: if (back == 0xFFFFFF) 0x4A4A4A else 0xD0D0D0, dark: if (back == 0xFFFFFF) 0x4A4A4A else 0xD0D0D0 }), overflow: Wrap, width: Fill }),
						),
					],
				),
			),
		)
		Ui.vstack(
			{ spacing: 12, align: Fill, width: Fill },
			[
				Ui.hstack(
					{},
					[
						Samples.themed(
							|theme| Ui.editable_text(
								shown.map(|color| color.name),
								{ on_commit: Engine.handle_by(at, |now, name| rename(now.colors, now.only, name)), style: Headline, color: Engine.const(theme.type.body.color) },
							),
						),
						Ui.color_well(rgb, { label: shown.map(|color| "Colour of ${color.name}"), on_change: Engine.handle_by(at, |now, picked| recolour(now.colors, now.only, picked)) }),
					],
				),
				ground("On white", 0xFFFFFF),
				ground("On black", 0x000000),
			],
		)
	}

	Tree : { closed : List(Catalog.Category), chosen : Str }

	## The controls of the gallery under their categories. Return or a double-click shows its category.
	controls : Engine.State(ctx, Tree) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	controls = |tree| Ui.vstack(
		{ align: Fill, width: Fill, height: Fill, padding: Each({ top: 12 }) },
		[
			Samples.text("Controls in this gallery", |theme| theme.type.name),
			Samples.themed(
				|theme| Samples.framed(
					theme,
					Ui.outline(
						{
							label: "Controls in this gallery",
							selection_shape: theme.rows.selection,
							border: theme.rows.border,
							background: theme.rows.background,
							grid: theme.rows.grid,
							tint: theme.rows.tint,
							min_row_height: theme.rows.least_height,
							columns: Columns([{ key: "control", heading: "Control", width: Points(172) }, { key: "builder", heading: "Builder", width: Points(124) }, { key: "use", heading: "When to use it", width: Fill, min_width: 72 }]),
							on_deselect: Handled(tree.update(|held| { ..held, chosen: "" })),
							width: Fill,
							height: Fill,
						},
						Engine.each(
							tree.signal().map(|{ closed, .. }| Engine.Rows.distinct(branches(closed), |line| line.id)),
							|held| {
								line = held.item()
								local = tree.lift_row()
								Ui.outline_row(
									{
										depth: line.map(|{ depth, .. }| depth),
										disclosure: line.map(|{ disclosure, .. }| disclosure),
										on_disclose: local.set_value_by(line, |now, { category, .. }, asked| { ..now, closed: if (asked == Collapse) now.closed.append(category) else now.closed.drop_if(|other| other == category) }),
										selected: local.signal().map2(line, |now, { id, .. }| if (now.chosen == id) Selected else Unselected),
										on_select: local.update_by(line, |now, { id, .. }| { ..now, chosen: id }),
										on_activate: Handled(Engine.handle_by(line, |{ category, .. }, _| State.show(category))),
									},
									[
										Ui.text(line.map(|{ name, .. }| name), {}),
										Ui.text(line.map(|{ builder, .. }| builder), theme.rows.type.code),
										Ui.text(line.map(|{ use, .. }| use), theme.rows.type.quiet),
									],
								)
							},
						),
					),
				),
			),
		],
	)
}

swatch : Theme, Signal(ctx, U32), U32 -> Elem(ctx)
swatch = |theme, rgb, side| Samples.swatch(theme, rgb.map(|ink| Adaptive({ light: ink, dark: ink })), { width: side, height: side })

Branch : { id : Str, category : Catalog.Category, depth : U32, disclosure : Ui.Disclosure, name : Str, builder : Str, use : Str }

## The rows that the tree shows, without those of a closed category.
branches : List(Catalog.Category) -> List(Branch)
branches = |closed| Catalog.entries.map(
	|{ category, title, summary, controls, .. }| {
		is_closed = closed.contains(category)
		top = { id: title, category, depth: 0, disclosure: if (is_closed) Collapsed else Expanded, name: title, builder: "", use: summary }
		[top].concat(if (is_closed) [] else controls.map(|{ name, builder, use }| { id: "${title}/${builder}", category, depth: 1, disclosure: Leaf, name, builder, use }))
	},
).join()

Held : OrderedTable(U64, Palette.Color)

## Every change goes through this, so that Undo can take it back. `says` replaces
## what was said about the last one.
did : Held, { what : Str, key : U64, says : Str }, Palette.Colors -> List(Engine.Write(_))
did = |before, { what, key, says }, after| if (after == before.to_list()) [] else [
	State.cells.history.update(|history| history.add({ what, key, colors: before.to_list() })),
	now_are(after),
	State.cells.said.set(says),
]

now_are : Palette.Colors -> Engine.Write(_)
now_are = |colors| State.cells.colors.rows.set(OrderedTable.from_list(colors) ?? crash "Each colour of a palette has a key of its own.")

## A new colour starts from the selected one, because a person often wants a shade
## of it.
add : Held, [One(U64), NotOne] -> List(Engine.Write(_))
add = |held, only| {
	like = match only {
		One(key) => held.get(key).map_ok(|{ rgb, .. }| rgb) ?? 0x0A84FF
		NotOne => 0x0A84FF
	}
	{ colors, key } = Palette.added(held.to_list(), like)
	did(held, { what: "Add Colour", key, says: "" }, colors).concat(chosen(key))
}

## Select a colour and scroll to it, so that a person sees what happened.
chosen : U64 -> List(Engine.Write(_))
chosen = |key| [State.cells.colors.selection.select([key]), State.cells.colors.selection.show(key)]

rename : Held, [One(U64), NotOne], Str -> List(Engine.Write(_))
rename = |held, only, name| match only {
	One(key) => did(held, { what: "Rename Colour", key, says: "" }, Palette.renamed(held.to_list(), key, name))
	NotOne => []
}

recolour : Held, [One(U64), NotOne], U32 -> List(Engine.Write(_))
recolour = |held, only, rgb| match only {
	One(key) => did(held, { what: "Change Colour", key, says: "" }, Palette.recoloured(held.to_list(), key, rgb))
	NotOne => []
}

## Other design tools take the six digits.
copy : Held, [One(U64), NotOne] -> List(Engine.Write(_))
copy = |held, only| match only {
	One(key) => held.get(key).map_ok(|{ rgb, .. }| [State.cells.copying.post(Palette.web(rgb))]) ?? []
	NotOne => []
}

## The next colour takes the selection, so that the keyboard can go on from there.
remove : Held, [One(U64), NotOne] -> List(Engine.Write(_))
remove = |held, only| match only {
	One(key) => {
		name = held.get(key).map_ok(|color| color.name) ?? ""
		left = held.to_list().drop_if(|color| color.key == key)
		next = match held.neighbours(key) {
			Ok({ after: Ok(other), .. }) => [other]
			Ok({ before: Ok(other), .. }) => [other]
			_ => []
		}
		did(held, { what: "Delete Colour", key, says: "Deleted ${name}, ${left.len().to_str()} left." }, left).append(State.cells.colors.selection.select(next))
	}
	NotOne => []
}

## Where a drag or a menu command puts a colour.
move : Held, U64, Engine.Place(U64) -> List(Engine.Write(_))
move = |held, key, place| did(held, { what: "Move Colour", key, says: "" }, held.move(key, place).to_list()).append(State.cells.colors.selection.show(key))

beside : Held, [One(U64), NotOne], [Up, Down] -> Try({ key : U64, place : Engine.Place(U64) }, [Nowhere])
beside = |held, only, way| match only {
	One(key) => {
		{ before, after } = held.neighbours(key) ? |_| Nowhere
		match way {
			Up => before.map_ok(|other| { key, place: Before(other) }).map_err(|_| Nowhere)
			Down => after.map_ok(|other| { key, place: After(other) }).map_err(|_| Nowhere)
		}
	}
	NotOne => Err(Nowhere)
}

moved_by_one : Held, [One(U64), NotOne], [Up, Down] -> List(Engine.Write(_))
moved_by_one = |held, only, way| beside(held, only, way).map_ok(|{ key, place }| move(held, key, place)) ?? []

## Undo and Redo of the Edit menu, with what they do in the title. The colour that
## came back, or that changed, is the selected one.
history_command : [Undo, Redo] -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, _), ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
history_command = |way| {
	(command, word) = match way {
		Undo => (Undo, "Undo")
		Redo => (Redo, "Redo")
	}
	what = State.cells.history.signal().map(|{ undo, redo, .. }| (if (way == Undo) undo else redo).last().map_ok(|step| step.what))
	Ui.edit_command(
		command,
		{
			enabled: what.map(|found| found.is_ok()),
			title: Titled(what.map(|found| found.map_ok(|name| "${word} ${name}") ?? word)),
			on_run: Engine.handle_by(
				{ history: State.cells.history.signal(), colors: State.cells.colors.rows.signal() }.Signal.map(|at| at),
				|{ history, colors }, _| match (if (way == Undo) history.undone(colors.to_list()) else history.redone(colors.to_list())) {
					Ok({ history: after, colors: back, key }) => [State.cells.history.set(after), now_are(back), State.cells.said.set("")]
						.concat(if (back.any(|color| color.key == key)) chosen(key) else [])
					Err(Nothing) => []
				},
			),
		},
	)
}
