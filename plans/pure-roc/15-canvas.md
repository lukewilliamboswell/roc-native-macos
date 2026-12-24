---
title: Add Canvas for layered, zoomable, pickable drawings in world coordinates
area: pure-roc
kind: feature
size: L
depends_on: ["Compose a surface from layers that each have a view transform", "Reach a surface's pickable marks from the keyboard and VoiceOver", "Add dashes, joins, caps, even-odd fills and clips to surface marks", "Show the value under the pointer in a chart", "Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites", "Port Radix, Evidence, Reports, MarkIds and Geometry", "Show a Viz.Plan on a surface with Viz.view", "Find, highlight and hide the marks of a large drawing"]
needs_roc_signals_release: no
touches: [platform/Canvas.roc, platform/main.roc, platform/test.roc, tests/star/canvas, docs/data.adoc, docs/ui.adoc, docs/visualize.adoc, docs/architecture-media.adoc, docs/search-config.tsv, tests/apps/viz]
---

An app can draw data in its own coordinates, in columns, and let the user pan, zoom, brush a rectangle, or lasso a region: a scatter of ten thousand points in dollars and days, or a map in longitude and latitude. `Canvas` is the module `Charts` and `GeoMap` are written against in `roc-native-windows`, where it is a facade over a retained scene in the host (`roc-native-windows/platform/Canvas.roc:31-53`). Here it is pure Roc over `Ui.layered_surface`. In a job, it turns columns into marks and a drawing. On the page, it turns world coordinates into a view transform and gestures into a viewport. The columns never reach the page. No Swift is added by this issue.

**What is taken over, and what is new.** The names of the layers, the columns and their channels, and the arithmetic of viewports, fits and zoom limits come from `roc-native-windows`. New here are the lowering of columns to an `Iter` of marks in a job, the viewport that the app owns, the gestures of a trackpad, and the brush and lasso as layers of the page's own. The Windows module hands all four to its host, so its code for them has nothing to give.

## Proposed API

```roc
Canvas := [].{
	## The view types are `Geometry`'s (`roc-native-windows/platform/Geometry.roc:18`, `:281-307`).
	WorldRect : Geometry.WorldRect       # { x : F32, y : F32, w : F32, h : F32 }
	Viewport : Geometry.Viewport         # { tx : F32, ty : F32, scale_x : F32, scale_y : F32 }
	Fit : Geometry.CanvasFit             # [Contain, Cover, Fill, NoFit]
	YAxis : Geometry.CanvasYAxis         # [YDown, YUp]

	## A value for every mark of a layer: the layer's default, one value
	## for all, or a column with one value per mark.
	Channel(a) : [Default, Same(a), PerMark(List(a))]

	## What a mark is painted with: nothing, a `Ui.Color`, or a `Viz.Ink`
	## through the canvas's palette.
	Paint : [NoPaint, Color(Ui.Color), Ink(Viz.Ink)]

	PenStyle := {
		join : Ui.Join ?? RoundJoin,
		cap : Ui.Cap ?? RoundCap,
		dash : Ui.Dash ?? Solid,
		scaling : Ui.Scaling ?? Constant,
	}

	## Sizes are points on screen at every zoom. `scaling: WithScene` makes
	## them world units.
	SymbolMarks := { x : List(F32), y : List(F32), size : Channel(F32) ?? Default, kind : Channel(Ui.SymbolKind) ?? Default, scaling : Ui.Scaling ?? Constant }
	LabelMarks := { x : List(F32), y : List(F32), text : List(Str), size : Channel(F32) ?? Default, anchor : Channel(Ui.TextAnchor) ?? Default, turn : Channel(F32) ?? Default, scaling : Ui.Scaling ?? Constant }

	Columns : [
		Shapes(Geometry),
		Rects({ x : List(F32), y : Channel(F32), w : Channel(F32), h : Channel(F32) }),
		Lines({ x : List(F32), y : List(F32), runs : List(U32) }),
		Symbols(SymbolMarks),
		Labels(LabelMarks),
	]

	## The data of one layer, as a job has it.
	LayerData := {
		columns : Columns,
		fill : Channel(Paint) ?? Default,
		stroke : Channel(Paint) ?? Default,
		stroke_width : Channel(F32) ?? Default,
		opacity : Channel(F32) ?? Default,
		pen : PenStyle ?? {},
		fill_rule : [NonZero, EvenOdd] ?? NonZero,
		clip : [Unclipped, ClipTo(WorldRect)] ?? Unclipped,
		pick : [NotPickable, Pick(Ui.PickHit)] ?? NotPickable,
		ids : [ByPosition, Ids(List(U32))] ?? ByPosition,
		names : [Unnamed, Named(List(Str))] ?? Unnamed,
		palette : Viz.Palette ?? Viz.default_palette,
	}

	## The marks of a layer, one after another. A job gives them to
	## `Drawing.from_marks!`. A page may use them for a few marks of its own.
	marks : LayerData -> Iter(Ui.Mark)

	## The ids of the marks whose anchor is inside a polygon, for a job that
	## answers a lasso or a brush.
	inside : LayerData, List({ x : F64, y : F64 }) -> List(U32)

	Layer(ctx) := {
		key : Str,
		scene : Signal(ctx, Ui.Scene),
		space : [World, Screen] ?? World,
		highlight : Signal(ctx, Ui.Highlight) ?? Engine.const({}),
		## The keys of the parts to leave out, such as a chart's series.
		hidden : Signal(ctx, List(Str)) ?? Engine.const([]),
		visibility : Signal(ctx, [Shown, Hidden]) ?? Engine.const(Shown),
	}

	AxisLock : [Both, Horizontal, Vertical]
	PanBounds : [Unbounded, ClampToWorld, PaddedWorld({ x : F32, y : F32 })]
	ZoomLimits := { min : F32, max : F32 }
	BrushAxis : [BrushXY, BrushX, BrushY]
	BrushPhase : [Began, Changed, Ended, Cancelled]

	BrushEvent := { phase : BrushPhase, world : WorldRect, screen : Ui.Rect }
	LassoEvent := { phase : BrushPhase, polygon : List({ x : F64, y : F64 }) }
	HoverEvent : [Outside, Over({ world : { x : F64, y : F64 }, screen : Ui.Point })]
	MarkEvent := { layer : Str, id : U32, change : Ui.MarkChange, world : { x : F64, y : F64 }, screen : Ui.Point }

	ViewState := {
		world : WorldRect,
		viewport : Viewport,
		size : { width : F32, height : F32 },
		fit : Fit,
		y_axis : YAxis,
	}

	ScaleBarProps := { max_width : F32 ?? 120, unit_label : Str ?? "", margin : F32 ?? 16, ink : Viz.Ink ?? Axis }
	HudCorner : [TopLeading, TopTrailing, BottomLeading, BottomTrailing]
	HudProps := { corner : HudCorner ?? TopTrailing, padding : F32 ?? 12 }

	CanvasProps(ctx) := {
		label : Str,
		world : Signal(ctx, WorldRect),
		fit : Fit ?? Contain,
		y_axis : YAxis ?? YDown,
		interaction : [ReadOnly, Interactive(InteractionProps(ctx))] ?? ReadOnly,
		reference : [Unreferenced, Reference(Str)] ?? Unreferenced,
		width : Ui.Length ?? Fill,
		height : Ui.Length ?? Fixed(320),
	}

	## The app owns the viewport: gestures call `on_viewport` with the next
	## one, already held to `zoom` and `pan`, and the app stores it.
	InteractionProps(ctx) := {
		viewport : Signal(ctx, Viewport),
		on_viewport : HandlerOf(ctx, Viewport),
		zoom : [NoZoom, Zoom(ZoomLimits)] ?? NoZoom,
		zoom_axis : AxisLock ?? Both,
		pan : [NoPan, Pan(PanBounds)] ?? NoPan,
		pan_axis : AxisLock ?? Both,
		drag : [DragPan, DragBrush(BrushAxis), DragLasso] ?? DragPan,
		shift_drag : [NoShiftBrush, ShiftBrush(BrushAxis)] ?? NoShiftBrush,
		option_drag : [NoLasso, Lasso] ?? NoLasso,
		on_brush : [Ignored, Handled(HandlerOf(ctx, BrushEvent))] ?? Ignored,
		on_lasso : [Ignored, Handled(HandlerOf(ctx, LassoEvent))] ?? Ignored,
		on_mark : [Ignored, Handled(HandlerOf(ctx, MarkEvent))] ?? Ignored,
		## Where the pointer is, at most once for each refresh of the display.
		on_hover : [Ignored, Handled(HandlerOf(ctx, HoverEvent))] ?? Ignored,
		## The zoom in steps of a factor of the square root of 2, for work that
		## depends on the zoom, such as which labels fit.
		on_zoom_step : [Ignored, Handled(HandlerOf(ctx, I64))] ?? Ignored,
	}

	view : CanvasProps(ctx), List(Layer(ctx)) -> Elem(ctx)

	## Pure steps an app's menu commands and tests can call.
	zoom_about : Viewport, { factor : F64, at : Ui.Point, limits : ZoomLimits } -> Viewport
	pan_by : Viewport, { dx : F64, dy : F64, bounds : PanBounds } -> Viewport
	to_world : ViewState, Ui.Point -> { x : F64, y : F64 }
	scale_bar : ViewState, ScaleBarProps -> List(Ui.Mark)
	hud : HudProps, { content : Elem(ctx), overlay : Elem(ctx) } -> Elem(ctx)
}
```

```roc
# In a job:
orders = Canvas.marks({ columns: Symbols({ x, y }), fill: PerMark(colors), pick: Pick(Painted), names: Named(labels) })
Ok({ drawing: Drawing.from_marks!(orders)?, world })

# On the page:
Canvas.view(
	{ label: "Orders by value and age", world, interaction: Interactive({ viewport, on_viewport: set_viewport, zoom: Zoom({ min: 1, max: 64 }), pan: Pan(ClampToWorld) }) },
	[{ key: "orders", scene: cells.orders.signal() }],
)
```

The five column kinds, `Channel`, `Viewport`, `WorldRect`, `fit`, and `y_axis` keep `roc-native-windows` names and semantics, so `Charts` and `GeoMap` port against them. What differs, and why:

- A layer's data and a layer on screen are two types. In `roc-native-windows` a layer's columns are signals on the page, and the host takes them as buffers. Here the columns are plain lists in a job, and the page has a drawing. A small layer of the page's own, such as a crosshair, is `Marks`.
- `LassoEvent` has no ids. The page has no columns to test, so at `Ended` the app asks a job, which calls `Canvas.inside`.
- Units: positions are world units. Symbol, text and pen sizes are points on screen, and stay so at any zoom, because the host draws them with `Constant` scaling. A zoom sends no scene.

- The viewport is the app's. `roc-native-windows` previews a gesture in its host and reports begin, update, and end for the app to commit (`roc-native-windows/platform/Canvas.roc:654-660`). Here every gesture step is one `on_viewport` call with the next viewport, and nothing is previewed, so there is one copy of the view.
- Handlers take decoded values. `roc-native-windows` handlers take `Try(Event, DecodeError)` (`roc-native-windows/platform/Canvas.roc:655-690`); here the payload is decoded once inside `Ui` and a bad payload crashes naming the decoder.
- `Paint` has `Ink` where `roc-native-windows` has `Token(Str)`.
- Dashes live on `PenStyle`; `dash_palette` and `dash_index` columns go, since they existed only to index a host buffer.
- `alt_lasso` is `option_drag`, the Mac's name for the key. `wheel : WheelMode` and `inertia : Bool` go: a two-finger trackpad scroll (`unit: Points`) pans, a mouse wheel (`unit: Lines`) zooms about the pointer, a pinch zooms, and momentum arrives from macOS as further scroll events.
- `Shapes` takes a `Geometry` value, in the job. `roc-native-windows` takes a `GeometrySource`, which can also name a geometry asset the host loads (`roc-native-windows/platform/Primitive.roc:1637-1644`); here the job reads the file and calls `Geometry.from_bytes`.
- `hud` takes `{ content, overlay }` in a record so two `Elem(ctx)` arguments cannot be swapped, wrapping `Ui.overlay`.
- `Images` layers, `preserve_color_in_high_contrast`, `on_buffer_error`, `CanvasCache`, and `ViewportMotion` are not ported. `Images` waits for "Show an image from a file handle or from the app's own pixels"; the rest describe the Windows renderer.
- `export`, `copy_picture`, `data_table`, and `with_table` land in "Pair a canvas with a data table, and copy or export it".

### Column mismatches, degenerate bounds, and surface limits

For any layer, the active mark count is the `min` length across all geometry columns and all `PerMark` paint, stroke, and opacity columns, drawing the common prefix and never crashing or zero-padding missing geometry. If `Ids` is present and shorter than that count, the layer truncates to `Ids.len()` so every pickable mark keeps an explicit id; if `Ids` is longer, trailing ids are ignored. If `Named` is shorter, trailing marks remain `Unnamed`; if `Named` is longer, extra names are ignored.

If `WorldRect` has `w <= 0`, `h <= 0`, or non-finite fields (`NaN`, `Inf`), `Canvas` clamps to `{ x: finite_or_0(x), y: finite_or_0(y), w: max(1, w), h: max(1, h) }` before computing `Geometry.viewport_for_bounds` or `to_world` so neither divides by zero. Non-finite coordinates, sizes, or stroke widths in mark columns skip the individual mark. Non-finite `dx`/`dy` or non-positive/non-finite `factor` in `pan_by`/`zoom_about` are ignored, and `ZoomLimits` clamps `min` to `> 0` and `max >= min`.

`Ui.layered_surface` allows at most `16` layers per surface (`Canvas` reserves `1` `OnSurface` layer whenever brush or lasso interaction is enabled, leaving up to `15` user layers, or `16` when drag brush/lasso is disabled; exceeding `16` triggers the host's fatal scene error), and `65,536` points for the page's own marks and `1,048,576` in each drawing from a job. Named marks have no limit of their own: VoiceOver and the keyboard reach all of them.

### Brush and zoom for a chart

A brushed range of a chart zooms to it: `step_brush`, `viewport_for_brush`, `viewport_for_brush_clamped` and `clamp_viewport_zoom` of `roc-native-windows/platform/ChartCore.roc` come with this plan. `Charts.Props` gains `range : [WholeRange, Controlled({ value, on_change })]`. The view moves at once, and when the brush ends the app's job reduces the samples of that range. The history of `plans/pure-roc/16-charts.md` has the details.

## Host work

One thing: `Press` of a surface gains `modifiers : { alt : Bool, shift : Bool, meta : Bool }`, the keys that were down at the press and hold for the whole drag, and the step `drag` takes `:shift`, `:opt` and `:cmd`. The choice of `shift_drag` or `option_drag` rests on them. A press with Control opens the context menu, so there is no `ctrl`. `Canvas.on_hover` rests on the `on_hover` that a surface has from "Show the value under the pointer in a chart". `Canvas.marks` runs in the job, and `Canvas.view` builds a `Ui.layered_surface`:

- `Canvas.marks` walks the columns once: a `Rects` layer of `n` rows gives `n` fills and strokes, each in a `Ui.Pick` group when the layer is pickable. It builds no list of marks. It and `Canvas.inside` use fused `.iter()` pipelines (up to 16 fused ops, backed by `Iter.custom` with `Ok(exact_count)` when the active mark count is known) instead of chained allocating `List.map`/`List.keep_if` calls.
- `World` layers share one `view` signal, computed from `world`, `fit`, `y_axis`, the viewport, and the surface's size by `Geometry.viewport_for_bounds`. `Contain` uses the surface's `Fit` space; `Cover`, `Fill`, and `NoFit` read the surface's size via `on_size` of `Ui.surface`, kept in `Engine.state`.
- `Screen` layers are `OnSurface`.
- Strokes on a `World` layer use `Constant` scaling by default (`PenStyle`), keeping lines 1.5 points wide at any zoom.
- Scroll, pinch, and drag events from the surface route through `pan_by` and `zoom_about` to `on_viewport`. A brush or lasso in progress is local state drawn on the reserved `OnSurface` layer as one keyed mark. A lasso skips points less than 2 points from the last, and at 512 vertices drops every second one, so a long drag never grows a step's cost and emitted as `Began`, `Changed`, `Ended`, or `Cancelled`.
- `scale_bar` emits marks for a `Screen` layer; `hud` wraps `Ui.overlay` at the requested `HudCorner`.

## Modelling

Quint: this issue adds no host state. The viewport, brush, and lasso live in Roc, and the host machines underneath are already modelled: `models/surface_pick.qnt` for picking and focus, `models/surface_layers.qnt` for what a view change redraws, and the pointer model for capture. One witness is added to `models/surface_layers.qnt`, `panRedrawsInSceneLayersTest`: a `viewChanged` on every `InScene` layer at once followed by one `frameDrawn`, which is what a pan does. That model is replay-only, and `host/tests/SurfaceLayersModelTests.swift` gains the case.

roc-star: a new family `tests/star/canvas/`. The gesture logic is a state machine in Roc and checked with `Model`.

`correctness.roc`:

- A `Model` machine of the viewport with events `scrolled(dx, dy)`, `pinched(factor, at)`, `dragged(dx, dy)`, `reset`, and `resized(w, h)`. Rules: zoom stays inside `[min, max]`; the view never leaves `PanBounds`; `reset` gives `Viewport.rest`; a locked axis never changes; non-finite inputs leave the viewport unchanged.
- `zoom_about` keeps the world point under `at` fixed within 0.001 points whenever no limit clamps it.
- `to_world` inverts the view transform: mapping a world point to the surface and back returns it for each `fit` and both `y_axis` values (and never returns `NaN` for `w <= 0`/`h <= 0` `WorldRect`s).
- A `Model` machine of one drag with events `pressed(modifiers)`, `moved`, `released`, `cancelled`, and `pinchedDuring`: one of pan, brush, or lasso is chosen at press and kept to the end; `Ended` reports the rectangle of the last `Changed`; a brush rectangle has no negative side; `Cancelled` leaves the viewport as it was.
- Lasso membership agrees with a winding-number test written in the suite.
- Lowering: a layer of `n` marks yields `n` pick groups when pickable and none otherwise; mismatched `PerMark`, `Ids`, and `Named` lengths draw the common prefix cleanly without crashing; `Ids` values match reported mark event ids.

`perf.roc`: lowering each layer kind is `Linear` in marks for 64 to 16,384; the Roc cost of a viewport change is `Constant` in marks; `Canvas.inside` is `Linear` in marks for a fixed polygon, and the largest live allocation of `Canvas.marks` is `Constant`.

## Tests

`tests/apps/viz` shows a scatter with zoom, pan, and brush, and prints the viewport and the last event.

- `(wheel (surface "Scatter") 200 100 0 -40)` pans; the printed viewport's `ty` changes by 40 and a probed point moves 40 points.
- `(pinch (surface "Scatter") 200 100 200)` doubles the zoom and leaves the pixel at (200, 100) unchanged.
- A pinch past `max` stops at `max`.
- A shift-drag reports `Began`, `Changed`, and `Ended` with one rectangle in world units, and the brush rectangle is on screen between them.
- A click on a symbol reports its id from `Ids`.
- An option-drag reports one polygon at `Ended`, and the job's ids are highlighted. No job runs between.
- A symbol covers the same pixels before and after a pinch, and the pinch has `mark-decode` 0.
- The pointer over the scatter reports its world position, and `Outside` when it leaves.
- `y_axis: YUp` puts a larger `y` higher on screen.
- Degenerate `WorldRect` (`w: 0, h: 0`) and mismatched `PerMark`/`Ids` lengths render cleanly without crashing.

## Documentation

- `docs/data.adoc`, a new section "Canvas" (reference): world coordinates and fit, layer kinds and channels, column mismatch rules, interaction props, `scale_bar`, `hud`, and the limits of `16` layers and `65,536` points of the page's own.
- `docs/visualize.adoc` (how-to): `[#choose-surface-viz-canvas]` "Choose between a surface, `Viz.view` and `Canvas.view`", and `[#canvas-viewport-state]` "Keep a canvas's viewport in the app's state", with brush and lasso (`[specs=…]` and `include::` from Harbourline once Harbourline lands).
- `docs/architecture-media.adoc`, "Drawing surfaces" (explanation): why the viewport is Roc state and the host previews nothing, with a Mermaid state diagram of one drag: idle, panning, brushing, lassoing.
- `docs/ui.adoc`, "Drawing" (reference): a link to `Canvas`.
- `docs/search-config.tsv`: `term` rows for `Canvas` entries.
- Release note: "New module `Canvas`: columnar layers in world coordinates with pan, zoom, brush, lasso and picking."

## Examples

This ships with a fixture and no example screen of its own. `tests/apps/viz` gains a scatter with zoom, pan, and brush that prints the viewport and the last event.

Harbourline (`examples/business-dashboard`) is the first app on a canvas. Its Finance screen brushes a range of a chart, and its Territories screen with "Show a thematic map with GeoMap". Each writes the chart code of its screen into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds.

## Decisions

- **Keep `Canvas` columnar layers (`Channel`)**: `Charts` and `GeoMap` comprise 7,662 lines written against columnar channels, and `Same` avoids allocating per-mark copies of constant paints/sizes for 10,000+ mark layers.
- **Lower columns in a job and never on the page**: The page's cost for a layer is a handle, whatever its columns hold. The lowering is one function, so a small layer of the page's own can still use it.
- **Zoom on mouse wheel (`unit: Lines`), pan on trackpad scroll (`unit: Points`)**: Make device-distinguished wheel zoom the default so mouse users can zoom maps and plots naturally without holding modifier keys.
- **Keep `InteractionProps` `Controlled` (`viewport` + `on_viewport`)**: Leave optional `Local` viewport state as future work so there is one source of truth until a zero-state zoomable widget needs it.

## Performance

- **What can grow:** Marks per layer, layers, lasso vertices and gesture steps per second. A pan or zoom must not depend on the marks, a hover must not either, and one changed column must not rebuild other layers.
- **Record:** The `tests/apps/viz` scatter spec, and a scenario in `bench/app` with 1,000, 10,000 and 30,000 symbols that pans, hovers and changes one point. `tests/star/canvas/perf.roc` as the plan says.
- **Expected cost:** A pan or zoom step is one turn, one `view` attribute per `World` layer and no scene bytes: `command-bytes`, page allocations and `mark-decode` are `constant` at all three sizes, and `mark-draw` is off the main thread. A new point is one job that lowers its own layer, linear in that layer, and one answer that sets a handle. A brush step sends one mark. A lasso asks one job, at its end.
- **Look for:** Columns answered to the page beside the drawing. All layers built again when one changed. A job asked for each step of a zoom and not for each `on_zoom_step`. A lasso tested before `Ended`.
- **Queries:** `growth`, `turns` and `allocations` per gesture step, `syncs` for attributes, `workers` for the jobs, `idle_work` for pictures, `input_latency` for drags.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Canvas.roc` is exposed from `platform/main.roc` and `platform/test.roc` with all referenced types (`PenStyle`, `Columns`, `LayerData`, `SymbolMarks`, `LabelMarks`, `HoverEvent`, `AxisLock`, `PanBounds`, `ZoomLimits`, `BrushAxis`, `BrushPhase`, `BrushEvent`, `LassoEvent`, `MarkEvent`, `ViewState`, `ScaleBarProps`, `HudProps`) explicitly defined and `hud` taking `{ content, overlay }`.
- [ ] Mismatched `PerMark`/`Ids`/`Named` column lengths draw the common prefix cleanly; non-positive `WorldRect`s and non-finite coordinates/deltas clamp or skip without dividing by zero; surface caps (`16` layers incl. reserved brush/lasso layer, `65,536` points) are enforced.
- [ ] `models/surface_layers.qnt` includes `panRedrawsInSceneLayersTest` and passes `quint test` + `host/tests/SurfaceLayersModelTests.swift`.
- [ ] `tests/star/canvas/{correctness,perf}.roc` pass under `macos.roc star`, including viewport/drag `Model` machines, `to_world`/`zoom_about` invariants, column mismatch checks, `Linear` lowering, and `Constant` viewport-update cost.
- [ ] `tests/apps/viz` specs, `docs/data.adoc`, `docs/visualize.adoc`, `docs/architecture-media.adoc`, `docs/ui.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Canvas.roc`, `platform/Primitive.roc` (`:1397-1950`), `platform/Geometry.roc`, `docs/guide-graphics-charts-maps.adoc` ("Retained 2D canvases with `Canvas`", "Pan, zoom, and spatial selection", "HUD overlays, scale bar, and theme tokens"), `docs/spec-runner.adoc` (canvas steps).
- roc-star: `platform/Model.roc`.
