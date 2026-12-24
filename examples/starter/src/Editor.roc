import pf.Engine exposing [Elem, File, Signal]
import pf.Format
import pf.Ui
import pf.Worker
import logic.Library
import logic.Prefs
import logic.Preset
import Store
import Widgets

## Edit the preset drawn while the Editor panel is open. Controls go
## through `Store.edited`, and JSON text through `Store.edited_text`.
## Both validate before replacing the draft, so invalid text leaves the
## last valid picture visible.
##
## Extend layer kinds and mapping targets in `logic/Preset.roc`. The
## editor uses `Preset.kinds`, `Preset.features` and `Preset.properties`.
Editor := [].{

	view : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	view = || Engine.state(Keeping, Editor.panel)

	## Attach the question to the window so it works with the editor panel hidden.
	# tag::preset-close-alert[]
	leave_alert : Signal(ctx, Prefs.Choices) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	leave_alert = |prefs| {
		state = Store.cells.window.leave.signal()
		editor = Store.cells.presets.editor.signal()
		to_save = { state, editor, mine: Store.cells.presets.mine.signal(), prefs }.Signal.map(|x| x)
		Ui.alert(
			editor.map(|e| "Save changes to “${e.name}”?"),
			{
				presentation: state.map(|s| if (s == Asking) Presented else Dismissed),
				style: Warning,
				buttons: [
					{ title: "Save", role: Normal, on_press: Engine.handle_by(to_save, |x, _| Store.save_and_close(x)) },
					{ title: "Don't Save", role: Destructive, on_press: Engine.handle_by(state, |s, _| Store.answer_close(s, Discard)) },
					{ title: "Cancel", role: Cancel, on_press: Engine.handle_by(state, |s, _| Store.answer_close(s, Cancel)) },
				],
			},
		)
	}
	# end::preset-close-alert[]

	## Keep the saved identity and name fixed while asking the question.
	Deletion : [Keeping, Removing({ id : Str, name : Str })]

	panel : Engine.State(ctx, Deletion) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	panel = |deletion| {
		editor = Store.cells.presets.editor.signal()
		mine = Store.cells.presets.mine.signal()
		chosen = Store.cells.presets.chosen.signal()
		to_delete = deletion.signal()
		Ui.vstack(
			{ spacing: 10, align: Fill },
			[
				Ui.hstack(
					{ spacing: 8 },
					[
						Ui.text("Preset", { style: Headline }),
						Ui.text_field(editor.map(|e| e.name), { label: "Preset name", placeholder: "Name", on_input: Engine.handle_by(editor, Store.named_as), bezel: Rounded, width: Fill }),
						Ui.button("Save As", { on_press: Engine.handle_by({ mine, editor }.Signal.map(|x| x), |x, _| Store.saved(x.mine, x.editor)), role: Default }),
						Ui.button(
							"Delete…",
							{
								enabled: chosen.map(|id| !Library.is_builtin(id)),
								size: Small,
								on_press: deletion.update_by(
									{ mine, chosen }.Signal.map(|x| x),
									|_, x| match Library.find(x.mine, x.chosen) {
										Ok(preset) => Removing({ id: preset.id, name: preset.name })
										Err(_) => Keeping
									},
								),
							},
						),
						Ui.alert(
							to_delete.map(
								|question| match question {
									Keeping => ""
									Removing(preset) => "Delete “${preset.name}”?"
								},
							),
							{
								presentation: to_delete.map(|question| if (question == Keeping) Dismissed else Presented),
								detail: "You can't undo this.",
								style: Warning,
								buttons: [
									{ title: "Cancel", role: Cancel, on_press: deletion.update(|_| Keeping) },
									{
										title: "Delete",
										role: Destructive,
										on_press: Engine.handle_by(
											{ mine, to_delete }.Signal.map(|x| x),
											|x, _| match x.to_delete {
												Keeping => []
												Removing(preset) => Store.deleted(x.mine, preset.id)
											},
										).also(deletion.update(|_| Keeping)),
									},
								],
							},
						),
					],
				),
				Engine.when(
					editor.map(|e| !e.problems.is_empty()),
					|| Ui.text(Store.cells.presets.editor.signal().map(Editor.problems_text), { style: Callout, color: Red, overflow: Wrap, width: Fill }),
					|| Ui.empty(),
				),
				# A layer is edited by its position in the draft.
				Engine.each(
					editor.map(|e| e.draft.layers.map_with_index(|l, i| { index: i, layer: l })).map(Engine.Rows.by_position),
					|row| Ui.vstack({ align: Fill }, [Editor.layer(row.item())]),
				),
				Ui.hstack(
					{ spacing: 8 },
					[
						Editor.add_layer_menu(editor),
						Ui.spacer(),
						Ui.file_button("Import…", { on_files: Engine.handle(|received| Store.import_chosen(received.files)), filters: ["json"], icon: Symbol("square.and.arrow.down"), size: Small }),
						Ui.button("Export…", { on_press: Engine.handle_by({ exporting: Store.cells.presets.exporting.signal(), editor }.Signal.map(|x| x), |x, _| Store.export_asked(x.exporting, x.editor)), icon: Symbol("square.and.arrow.up"), size: Small }),
					],
				),
				Editor.feedback(),
				Editor.shaders(),
				Widgets.section(
					Engine.const("File"),
					|| Ui.text_area(Store.cells.presets.editor.signal().map(|e| e.text), { label: "Preset JSON", on_input: Engine.handle_by(Store.cells.presets.editor.signal(), Store.edited_text), design: Monospaced, height: AtLeast(140) }),
				),
			],
		)
	}

	## The problems, a line each: `layers[0].size must be between 0 and 1000`.
	problems_text : Store.Editor -> Str
	problems_text = |e| Str.join_with(e.problems.map(|p| "${p.field} ${p.problem}"), "\n")

	## The preset file keeps the same layer key after a label changes.
	layer_kinds : List(Ui.Choice)
	layer_kinds = Preset.kinds.map(|kind| { key: Preset.kind_key(kind), label: Preset.kind_name(kind) })

	# tag::add-layer-menu[]
	## Each choice adds a fresh layer, so the button keeps its title.
	add_layer_menu : Signal(ctx, Store.Editor) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	add_layer_menu = |editor|
		Ui.menu_button(
			"Add Layer",
			{
				items: Preset.kinds.map(
					|kind| Ui.menu_action({
						title: Engine.const(Preset.kind_name(kind)),
						on_run: Engine.handle_by(editor, |draft, _| Editor.layer_added(draft, kind)),
					}),
				),
			},
		)
	# end::add-layer-menu[]

	## Add a layer of the chosen kind on top.
	layer_added : Store.Editor, Preset.Kind -> List(Engine.Write(_))
	layer_added = |e, kind|
		if e.draft.layers.len() < Preset.most_layers {
			Store.edited(e, |d| { ..d, layers: d.layers.append(Preset.layer(kind)) })
		} else {
			[Store.cells.window.notice.set("A preset has at most ${Preset.most_layers.to_str()} layers.")]
		}

	## The draft with layer `index` changed.
	with_layer : Preset.Doc, U64, (Preset.Layer -> Preset.Layer) -> Preset.Doc
	with_layer = |d, index, change| { ..d, layers: d.layers.update(index, change) ?? d.layers }

	## Keep a slider value within the chosen property’s range.
	ranged : I64, Preset.Property -> I64
	ranged = |value, property| Editor.clamped(value, Preset.property_range(property))

	## What a layer's row knows: its place and the layer.
	LayerRow : { index : U64, layer : Preset.Layer }

	## A handler for a control of the layer in `row`: `change` makes the new
	## layer from the old one and what the control sent.
	on_layer : Signal(ctx, LayerRow), (Preset.Layer, payload -> Preset.Layer) -> Engine.HandlerOf(ctx, payload)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	on_layer = |row, change| Engine.handle_by({ r: row, e: Store.cells.presets.editor.signal() }.Signal.map(|x| x), |x, sent| Store.edited(x.e, |d| Editor.with_layer(d, x.r.index, |l| change(l, sent))))

	## One layer: its kind, palette, size, thickness and opacity, and its
	## mappings, in a section of its own that can be folded away. A list
	## row is one element, so its row wraps the section in a stack.
	layer : Signal(ctx, LayerRow) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	layer = |row|
		Widgets.section(
			row.map(|r| "Layer ${(r.index + 1).to_str()}"),
			|| {
				item = row.lift()
				held = item.map(|r| r.layer)
				Ui.vstack(
					{ spacing: 4, align: Fill, width: Fill },
					[
						Ui.hstack(
							{ spacing: 8 },
							[
								Ui.dropdown(held.map(|l| Preset.kind_key(l.kind)), { label: "Layer kind", choices: Engine.const(Editor.layer_kinds), on_change: Editor.on_layer(item, |l, key| { ..l, kind: Preset.kinds.find_first(|k| Preset.kind_key(k) == key) ?? l.kind }) }),
								Ui.dropdown(held.map(|l| Library.palette_name(l.colors)), { label: "Layer palette", choices: Engine.const(Ui.choices(Library.palettes.map(|p| p.name).append("Custom"))), on_change: Editor.on_layer(item, |l, name| { ..l, colors: (Library.palettes.find_first(|p| p.name == name) ?? { name, colors: l.colors }).colors }) }),
								Ui.spacer(),
								{
									remove_title = item.map(|r| "Remove Layer ${(r.index + 1).to_str()}")
									Ui.tooltip(
										remove_title,
										Ui.button(remove_title, { on_press: Engine.handle_by({ r: item, e: Store.cells.presets.editor.signal() }.Signal.map(|x| x), |x, _| Store.edited(x.e, |d| { ..d, layers: d.layers.drop_at(x.r.index) })), icon: Symbol("trash"), title_display: Hidden, bezel: Borderless }),
									)
								},
							],
						),
						Editor.layer_colors(item),
						Editor.property_slider("Size", held.map(|l| l.size), Size, Editor.on_layer(item, |l, value| { ..l, size: Editor.ranged(value, Size) })),
						Widgets.labelled_slider("Thickness", held.map(|l| l.thickness), Preset.thickness_range, Editor.on_layer(item, |l, value| { ..l, thickness: Editor.clamped(value, Preset.thickness_range) }), held.map(|l| l.thickness.to_str())),
						Editor.property_slider("Opacity", held.map(|l| l.opacity), Opacity, Editor.on_layer(item, |l, value| { ..l, opacity: Editor.ranged(value, Opacity) })),
						Editor.mappings(item),
					],
				)
			},
		)

	LayerColor : { layer : U64, index : U64, rgb : U32 }

	layer_colors : Signal(ctx, LayerRow) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	layer_colors = |item|
		Ui.hstack(
			{ spacing: 6 },
			[
				Ui.text("Colours", { color: SecondaryLabel }),
				Engine.each(
					item.map(|r| r.layer.colors.map_with_index(|c, index|
						{ layer: r.index, index, rgb: c.r.to_u32() * 0x10000 + c.g.to_u32() * 0x100 + c.b.to_u32() })).map(Engine.Rows.by_position),
					|row| Editor.layer_color(row.item()),
				),
			],
		)

	layer_color : Signal(ctx, LayerColor) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	layer_color = |item| {
		# tag::layer-color-well[]
		Ui.color_well(
			item.map(|c| c.rgb),
			{
				label: item.map(|c| "Layer ${(c.layer + 1).to_str()} colour ${(c.index + 1).to_str()}"),
				on_change: Engine.handle_by(
					{ color: item, editor: Store.cells.presets.editor.signal() }.Signal.map(|x| x),
					|x, rgb| Store.edited(
						x.editor,
						|doc| Editor.with_layer(
							doc,
							x.color.layer,
							|entry| {
								colors = entry.colors.update(x.color.index, |_| Editor.rgb_channels(rgb)) ?? entry.colors
								{ ..entry, colors }
							},
						),
					),
				),
			},
		)
		# end::layer-color-well[]
	}

	rgb_channels : U32 -> Preset.Color
	rgb_channels = |rgb| {
		r: (rgb // 0x10000).to_u8_wrap(),
		g: (rgb // 0x100).to_u8_wrap(),
		b: rgb.to_u8_wrap(),
	}

	property_slider : Str, Signal(ctx, I64), Preset.Property, Engine.HandlerOf(ctx, I64) -> Elem(ctx)
	property_slider = |label, value, property, on_input| Widgets.labelled_slider(label, value, Preset.property_range(property), on_input, value.map(|n| n.to_str()))

	## What a mapping's row knows: its layer's place, its own, and the mapping.
	MappingRow : { layer : U64, at : U64, mapping : Preset.Mapping }

	## A handler for a control of the mapping in `row`.
	on_mapping : Signal(ctx, MappingRow), (Preset.Mapping, I64 -> Preset.Mapping) -> Engine.HandlerOf(ctx, I64)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	on_mapping = |row, change| Engine.handle_by({ r: row, e: Store.cells.presets.editor.signal() }.Signal.map(|x| x), |x, sent| Store.edited(x.e, |d| Editor.with_layer(d, x.r.layer, |l| { ..l, mappings: l.mappings.update(x.r.at, |m| change(m, sent)) ?? l.mappings })))

	## A layer's mappings, each with its range, and a way to add one.
	mappings : Signal(ctx, LayerRow) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	mappings = |item|
		Ui.vstack(
			{ spacing: 4, align: Fill },
			[
				# The controls edit one mapping slot at a time.
				Engine.each(
					item.map(|r| r.layer.mappings.map_with_index(|m, i| { layer: r.index, at: i, mapping: m })).map(Engine.Rows.by_position),
					|r| Editor.mapping(r.item()),
				),
				Ui.dropdown(
					Engine.const("Add Mapping"),
					{
						label: "Add mapping",
						choices: Engine.const(Ui.choices(["Add Mapping"].concat(Editor.mapping_choices))),
						on_change: Editor.on_layer(item, Editor.mapping_added),
					},
				),
			],
		)

	## One mapping: what it maps, its range as two sliders, and Remove.
	mapping : Signal(ctx, MappingRow) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	mapping = |m|
		Ui.vstack(
			{ spacing: 2, align: Fill },
			[
				Ui.hstack(
					{},
					[
						Ui.text(m.map(|r| "${Preset.feature_name(r.mapping.feature)} → ${Preset.property_name(r.mapping.property)}, ${r.mapping.from.to_str()} to ${r.mapping.to.to_str()}"), { style: Caption1 }),
						Ui.spacer(),
						{
							remove_title = m.map(|r| "Remove Mapping ${(r.layer + 1).to_str()}.${(r.at + 1).to_str()}")
							Ui.tooltip(
								remove_title,
								Ui.button(
									remove_title,
									{ on_press: Engine.handle_by({ r: m, e: Store.cells.presets.editor.signal() }.Signal.map(|x| x), |x, _| Store.edited(x.e, |d| Editor.with_layer(d, x.r.layer, |l| { ..l, mappings: l.mappings.drop_at(x.r.at) }))), icon: Symbol("minus.circle"), title_display: Hidden, bezel: Borderless },
								),
							)
						},
					],
				),
				Widgets.labelled_slider("From", m.map(|r| r.mapping.from), Editor.mapping_range, Editor.on_mapping(m, |mp, value| { ..mp, from: Editor.ranged(value, mp.property) }), m.map(|r| r.mapping.from.to_str())),
				Widgets.labelled_slider("To", m.map(|r| r.mapping.to), Editor.mapping_range, Editor.on_mapping(m, |mp, value| { ..mp, to: Editor.ranged(value, mp.property) }), m.map(|r| r.mapping.to.to_str())),
			],
		)

	## The range a mapping's sliders cover: every property's, end to end. A
	## value is kept within its own property's range when it is set.
	mapping_range : { min : I64, max : I64 }
	mapping_range = { min: -180, max: 1000 }

	## The mappings Add Mapping offers: each of the level, bass, mids and
	## treble onto each property.
	mapping_choices : List(Str)
	mapping_choices = Editor.pairs.map(|(f, p)| Editor.pair_name(f, p))

	pairs : List((Preset.Feature, Preset.Property))
	pairs = [Level, Bass, Mids, Treble].join_map(|f| Preset.properties.map(|p| (f, p)))

	pair_name : Preset.Feature, Preset.Property -> Str
	pair_name = |f, p| "${Preset.feature_name(f)} → ${Preset.property_name(p)}"

	## A mapping chosen from Add Mapping, over the whole of its property's
	## range; a property mapped already is mapped afresh.
	mapping_added : Preset.Layer, Str -> Preset.Layer
	mapping_added = |l, choice|
		match Editor.pairs.find_first(|(f, p)| Editor.pair_name(f, p) == choice) {
			Ok((feature, property)) if l.mappings.len() < Preset.most_mappings or l.mappings.any(|m| m.property == property) => {
				range = Preset.property_range(property)
				{ ..l, mappings: l.mappings.drop_if(|m| m.property == property).append({ feature, property, from: range.min, to: range.max }) }
			}
			_ => l
		}

	## A number a feedback slider sent, kept within its range.
	clamped : I64, { min : I64, max : I64 } -> I64
	clamped = |value, range| value.max(range.min).min(range.max)

	## Feedback: on or off, its zoom and how long its trails last.
	## The draft's shaders: each param as a slider over its range, with what
	## it follows, then the warp's and the composite's source to edit. An
	## edit draws at once; a source that does not compile is named, with its
	## line, under the sources, and the surface keeps its last good one.
	shaders : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	shaders = || {
		editor = Store.cells.presets.editor.signal()
		Engine.when(
			editor.map(|e| e.draft.shaders != NoShaders),
			|| Ui.vstack(
				{ spacing: 6, align: Fill },
				[
					Ui.text("Shader params", { style: Subheadline, weight: Semibold }),
					# The shader parameters are addressed by slot.
					Engine.each(
						Store.cells.presets.editor.signal().map(|e| Editor.params_of(e.draft.shaders).map_with_index(|p, i| { index: i, param: p })).map(Engine.Rows.by_position),
						|row| Editor.param(row.item()),
					),
					Ui.vstack({ align: Fill }, [Widgets.section(Engine.const("Warp"), || Editor.source_area(Warp))]),
					Ui.vstack({ align: Fill }, [Widgets.section(Engine.const("Composite"), || Editor.source_area(Composite))]),
					Engine.when(
						Store.cells.picture.shader_status.signal().map(|s| Editor.failing(s) != ""),
						|| Ui.text(Store.cells.picture.shader_status.signal().map(Editor.failing), { style: Callout, color: Red, overflow: Wrap, width: Fill }),
						|| Ui.empty(),
					),
				],
			),
			|| Ui.empty(),
		)
	}

	## The params of a preset's shaders.
	params_of : Preset.Shaders -> List(Preset.Param)
	params_of = |s|
		match s {
			Shaders(stages) => stages.params
			NoShaders => []
		}

	## The shaders' compile errors, a line each, or nothing.
	failing : Ui.ShaderStatus -> Str
	failing = |status|
		match status {
			Failed(errors) => Str.join_with(errors.map(|e| "${Store.shader_place(e)}: ${e.message}"), "\n")
			_ => ""
		}

	## The draft with its shaders' stages changed; nothing without shaders.
	with_stages : Preset.Doc, (Preset.Stages -> Preset.Stages) -> Preset.Doc
	with_stages = |d, change|
		match d.shaders {
			Shaders(stages) => { ..d, shaders: Shaders(change(stages)) }
			NoShaders => d
		}

	## What a param's row knows: its place and the param.
	ParamRow : { index : U64, param : Preset.Param }

	## A handler for a control of the param in `row`.
	on_param : Signal(ctx, ParamRow), (Preset.Param, payload -> Preset.Param) -> Engine.HandlerOf(ctx, payload)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	on_param = |row, change| Engine.handle_by({ r: row, e: Store.cells.presets.editor.signal() }.Signal.map(|x| x), |x, sent| Store.edited(x.e, |d| Editor.with_stages(d, |s| { ..s, params: s.params.update(x.r.index, |p| change(p, sent)) ?? s.params })))

	## What a param may follow, as the editor offers it.
	follow_choices : List(Str)
	follow_choices = ["Fixed"].concat(Preset.features.map(Preset.feature_name))

	follow_name : [Fixed, Feature(Preset.Feature)] -> Str
	follow_name = |f|
		match f {
			Fixed => "Fixed"
			Feature(feature) => Preset.feature_name(feature)
		}

	## A param: its name and value, a slider over its range (in thousandths
	## of it), and what it follows; a param that follows the sound sweeps
	## its whole range, so its slider is off.
	param : Signal(ctx, ParamRow) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	param = |row| {
		held = row.map(|r| r.param)
		Ui.vstack(
			{ spacing: 2, align: Fill },
			[
				Ui.hstack(
					{ spacing: 8 },
					[
						Ui.text(held.map(|p| p.name), { style: Caption1, weight: Semibold, design: Monospaced }),
						Ui.text(held.map(|p| p.about), { style: Caption1, color: SecondaryLabel, squeeze: Yield, overflow: TruncateTail }),
						Ui.spacer(),
						Ui.dropdown(held.map(|p| Editor.follow_name(p.follows)), { label: held.map(|p| "${p.name} source"), choices: Engine.const(Ui.choices(Editor.follow_choices)), on_change: Editor.on_param(row, |p, chosen| { ..p, follows: Editor.follows_named(chosen) }), size: Small }),
					],
				),
				Ui.hstack(
					{ spacing: 8 },
					[
						Ui.slider(held.map(Editor.thousandths), { label: held.map(|p| "${p.name} value"), range: Engine.const({ min: 0, max: 1000 }), on_input: Editor.on_param(row, Editor.slid), enabled: held.map(|p| p.follows == Fixed), width: Fill }),
						Ui.text(held.map2(Store.cells.region.signal(), Editor.value_text), { style: Caption1, design: MonospacedDigits, width: Fixed(110) }),
					],
				),
			],
		)
	}

	follows_named : Str -> [Fixed, Feature(Preset.Feature)]
	follows_named = |name|
		match Preset.features.find_first(|f| Preset.feature_name(f) == name) {
			Ok(f) => Feature(f)
			Err(_) => Fixed
		}

	## Where a param's value stands in its range, in thousandths.
	thousandths : Preset.Param -> I64
	thousandths = |p| {
		span = p.high - p.low
		if (span <= 0) 0 else ((p.value - p.low) / span * 1000).round().to_i64_wrap()
	}

	## A slider's thousandths of a param's range, as its value.
	slid : Preset.Param, I64 -> Preset.Param
	slid = |p, value| {
		at = value.max(0).min(1000).to_dec()
		{ ..p, value: p.low + (p.high - p.low) * at / 1000 }
	}

	## A param's value as text, or what it follows over its range.
	value_text : Preset.Param, Format.Region -> Str
	value_text = |p, region| {
		number = |value| Format.decimal(value, UpTo(4), region)
		match p.follows {
			Fixed => number(p.value)
			Feature(_) => "${number(p.low)}–${number(p.high)}"
		}
	}

	## A stage's source, edited in place: an empty source is no stage.
	source_area : [Warp, Composite] -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	source_area = |stage| {
		read = |stages|
			match (stage, stages) {
				(Warp, { warp: Stage(text), .. }) => text
				(Composite, { composite: Stage(text), .. }) => text
				_ => ""
			}
		Ui.text_area(
			Store.cells.presets.editor.signal().map(
				|e|
					match e.draft.shaders {
						Shaders(stages) => read(stages)
						NoShaders => ""
					},
			),
			{
				label: Engine.const(if (stage == Warp) "Warp shader" else "Composite shader"),
				on_input: Engine.handle_by(
					Store.cells.presets.editor.signal(),
					|e, typed| {
						given = if (typed.trim().is_empty()) NoStage else Stage(typed)
						Store.edited(e, |d| Editor.with_stages(d, |s| if (stage == Warp) { ..s, warp: given } else { ..s, composite: given }))
					},
				),
				design: Monospaced,
				height: AtLeast(160),
			},
		)
	}

	feedback : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	feedback = || {
		editor = Store.cells.presets.editor.signal()
		held = editor.map(|e| e.draft.feedback)
		change = |f| Engine.handle_by(Store.cells.presets.editor.signal(), |e, value| Store.edited(e, |d| { ..d, feedback: f(d.feedback, value) }))
		Ui.vstack(
			{ spacing: 4, align: Fill },
			[
				Ui.checkbox("Feedback", { checked: held.map(|f| f.enabled), on_change: Engine.handle_by(editor, |e, on| Store.edited(e, |d| { ..d, feedback: { ..d.feedback, enabled: on } })) }),
				Engine.when(
					held.map(|f| f.enabled),
					|| Ui.vstack(
						{ spacing: 4, align: Fill },
						[
							Widgets.labelled_slider("Zoom ‰", Store.cells.presets.editor.signal().map(|e| e.draft.feedback.zoom), Preset.zoom_range, change(|f, value| { ..f, zoom: Editor.clamped(value, Preset.zoom_range) }), Store.cells.presets.editor.signal().map(|e| e.draft.feedback.zoom.to_str())),
							Widgets.labelled_slider("Half-life", Store.cells.presets.editor.signal().map(|e| e.draft.feedback.half_life_ms), Preset.half_life_range, change(|f, value| { ..f, half_life_ms: Editor.clamped(value, Preset.half_life_range) }), Store.cells.presets.editor.signal().map(|e| "${e.draft.feedback.half_life_ms.to_str()} ms")),
						],
					),
					|| Ui.empty(),
				),
			],
		)
	}

	## Read and check a preset file on a worker.
	load : Worker.Task(File, Preset.Doc, Store.ImportError)
	load = Worker.task({
		name: "app.example/import-preset",
		run!: |file| {
			text = file.contents_utf8!({ max_bytes: Store.most_preset_bytes }).map_err(|why| CannotRead(why))?
			Preset.decode(text).map_err(|problems| NeedsWork({ text, problems }))
		},
	})

	## The site that reads the file chosen with Import…. The handle goes
	## once the read is done.
	importing : () -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, _)]
	importing = ||
		Engine.watch_latest(
			Store.cells.presets.importing.signal(),
			|state|
				match state {
					ImportReading(file) => [Editor.load.ask(file)]
					NotImporting => []
				},
			Engine.react_by(
				{ mine: Store.cells.presets.mine.signal(), editor: Store.cells.presets.editor.signal() }.Signal.map(|x| x),
				|x, state, answer|
					match state {
						ImportReading(file) => Store.imported(x.mine, x.editor, file.name(), answer)
						NotImporting => []
					},
			),
		)
}

## A new bass-to-size mapping uses the full size range.
expect Editor.mapping_added(Preset.layer(Ring), "Bass → Size").mappings == [{ feature: Bass, property: Size, from: 0, to: 1000 }]

## An unknown mapping label leaves the layer alone.
expect Editor.mapping_added(Preset.layer(Ring), "Nonsense").mappings == []

## Clamp a numeric edit at either end of the property range.
expect Editor.ranged(5000, Opacity) == 100 and Editor.ranged(-5000, Rotation) == -180
