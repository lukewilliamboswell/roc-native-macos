---
title: Add Canvas for layered, zoomable, pickable drawings in world coordinates
area: pure-roc
kind: feature
size: L
depends_on: ["Compose a surface from layers that each have a view transform", "Report which mark of a surface the pointer is over", "Reach a surface's pickable marks from the keyboard and VoiceOver", "Add dashes, joins, caps, even-odd fills and clips to surface marks", "Draw text on a drawing surface", "Deliver pointer events on a drawing surface", "Report scroll and pinch gestures on a drawing surface", "Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites", "Port Radix, FixedPoint, Evidence, Reports, MarkIds and Geometry", "Port the Viz plan model, ChartCore and SVG export"]
needs_roc_signals_release: no
touches: [platform/Canvas.roc, platform/main.roc, platform/test.roc, tests/star/canvas, docs/data.adoc, docs/ui.adoc, docs/visualize.adoc, docs/architecture-media.adoc, tests/apps/viz]
---

An app can draw data in its own coordinates, in columns, and let the user pan, zoom, brush a rectangle or lasso a region: a scatter of ten thousand points in dollars and days, or a map in longitude and latitude. `Canvas` is the module `Charts` and `GeoMap` are written against on Windows, where it is a facade over a retained scene in the host (`platform/Canvas.roc:31-53` there). Here it is pure Roc over `Ui.layered_surface`: it turns columns into scenes, world coordinates into a view transform, and gestures into a viewport. No Swift is added by this issue.

## Proposed API

```roc
Canvas := [].{
	## The view types are `Geometry`'s, as on Windows
	## (`platform/Geometry.roc:18`, `:281-307` there).
	WorldRect : Geometry.WorldRect       # { x, y, w, h : F32 }
	Viewport : Geometry.Viewport         # { tx, ty, scale_x, scale_y : F32 }
	Fit : Geometry.CanvasFit             # [Contain, Cover, Fill, NoFit]
	YAxis : Geometry.CanvasYAxis         # [YDown, YUp]

	## A value for every mark of a layer: the layer's default, one value
	## for all, or a column with one value per mark.
	Channel(ctx, a) : [Default, Same(Signal(ctx, a)), PerMark(Signal(ctx, List(a)))]

	## What a mark is painted with: nothing, a `Ui.Color`, or a `Viz.Ink`
	## through the canvas's palette.
	Paint : [NoPaint, Color(Ui.Color), Ink(Viz.Ink)]

	LayerKind(ctx) : [
		Shapes(Signal(ctx, Geometry)),
		Rects({ x : Signal(ctx, List(F32)), y : Channel(ctx, F32), w : Channel(ctx, F32), h : Channel(ctx, F32) }),
		Lines({ x : Signal(ctx, List(F32)), y : Signal(ctx, List(F32)), runs : Signal(ctx, List(U32)) }),
		Symbols(SymbolMarks(ctx)),
		Labels(LabelMarks(ctx)),
	]

	Layer(ctx) := {
		key : Str,
		kind : LayerKind(ctx),
		fill : Channel(ctx, Paint) ?? Default,
		stroke : Channel(ctx, Paint) ?? Default,
		stroke_width : Channel(ctx, F32) ?? Default,
		opacity : Channel(ctx, F32) ?? Default,
		pen : PenStyle ?? {},
		fill_rule : [NonZero, EvenOdd] ?? NonZero,
		clip : [Unclipped, ClipTo(Signal(ctx, WorldRect))] ?? Unclipped,
		space : [World, Screen] ?? World,
		pick : [NotPickable, Pick(Ui.PickHit)] ?? NotPickable,
		ids : [ByPosition, Ids(Signal(ctx, List(U32)))] ?? ByPosition,
		names : [Unnamed, Named(Signal(ctx, List(Str)))] ?? Unnamed,
		visibility : Signal(ctx, [Shown, Hidden]) ?? Engine.const(Shown),
	}

	CanvasProps(ctx) := {
		label : Str,
		world : Signal(ctx, WorldRect),
		fit : Fit ?? Contain,
		y_axis : YAxis ?? YDown,
		interaction : [ReadOnly, Interactive(InteractionProps(ctx))] ?? ReadOnly,
		palette : Viz.Palette ?? Viz.default_palette,
		reference : [Unreferenced, Reference(Str)] ?? Unreferenced,
		width : Ui.Length ?? Fill,
		height : Ui.Length ?? Fixed(320),
	}

	## The app owns the viewport: gestures call `on_viewport` with the next
	## one, already held to `zoom` and `pan`, and the app stores it.
	InteractionProps(ctx) := {
		viewport : Signal(ctx, Viewport),
		on_viewport : HandlerOf(ctx, Viewport),
		zoom : [NoZoom, Zoom({ min : F32, max : F32 })] ?? NoZoom,
		zoom_axis : AxisLock ?? Both,
		pan : [NoPan, Pan(PanBounds)] ?? NoPan,
		pan_axis : AxisLock ?? Both,
		drag : [DragPan, DragBrush(BrushAxis), DragLasso] ?? DragPan,
		shift_drag : [NoShiftBrush, ShiftBrush(BrushAxis)] ?? NoShiftBrush,
		option_drag : [NoLasso, Lasso] ?? NoLasso,
		on_brush : [Ignored, Handled(HandlerOf(ctx, BrushEvent))] ?? Ignored,
		on_lasso : [Ignored, Handled(HandlerOf(ctx, LassoEvent))] ?? Ignored,
		on_mark : [Ignored, Handled(HandlerOf(ctx, MarkEvent))] ?? Ignored,
	}

	view : CanvasProps(ctx), List(Layer(ctx)) -> Elem(ctx)

	## Pure steps an app's menu commands and tests can call.
	zoom_about : Viewport, { factor : F64, at : Ui.Point, limits : ZoomLimits } -> Viewport
	pan_by : Viewport, { dx : F64, dy : F64, bounds : PanBounds } -> Viewport
	to_world : ViewState, Ui.Point -> { x : F64, y : F64 }
	scale_bar : ViewState, ScaleBarProps -> List(Ui.Mark)
	hud : HudProps, Elem(ctx), Elem(ctx) -> Elem(ctx)
}
```

```roc
Canvas.view(
	{ label: "Orders by value and age", world, interaction: Interactive({ viewport, on_viewport: set_viewport, zoom: Zoom({ min: 1, max: 64 }), pan: Pan(ClampToWorld) }) },
	[{ key: "orders", kind: Symbols({ x, y, size: Same(Engine.const(6)) }), fill: PerMark(colors), pick: Pick(Painted), names: Named(labels) }],
)
```

`Canvas.view(props, layers)`, the five layer kinds, `Channel`, `Viewport`, `WorldRect`, `fit` and `y_axis` keep Windows' names and meaning, so `Charts` and `GeoMap` port against them. What differs, and why:

- The viewport is the app's. Windows previews a gesture in its host and reports begin, update and end for the app to commit (`platform/Canvas.roc:654-660` there). Here every gesture step is one `on_viewport` call with the next viewport, and nothing is previewed, so there is one copy of the view.
- Handlers take decoded values. Windows handlers take `Try(Event, DecodeError)` (`platform/Canvas.roc:655-690` there); here the payload is decoded once inside `Ui` and a bad one is a crash that names it.
- `Paint` has `Ink` where Windows has `Token(Str)`.
- Dashes are on the layer's pen; the `dash_palette` and `dash_index` columns go, since they exist to index a buffer.
- `alt_lasso` is `option_drag`, the Mac's name for the key. `wheel : WheelMode` and `inertia : Bool` go: a two-finger scroll pans, a pinch zooms, and momentum arrives from the system as more scroll events.
- `Shapes` takes a `Geometry` value. Windows takes a `GeometrySource`, which can also name a geometry asset the host loads (`platform/Primitive.roc:1637-1644` there); here an app reads the file and calls `Geometry.from_bytes`.
- `Images` layers, `preserve_color_in_high_contrast`, `on_buffer_error`, `CanvasCache` and `ViewportMotion` are not ported. The first waits for "Show an image from a file handle or from the app's own pixels"; the rest describe the Windows renderer.
- `export_png`, `copy_button`, `data_table` and `with_table` are in "Pair a canvas with a data table, and copy or export it".

## Host work

None. `Canvas.view` builds a `Ui.layered_surface`:

- Each layer's columns are combined into one signal with the record builder and mapped to a scene: a `Rects` layer of n rows gives n fills and strokes, each in a pick group when the layer is pickable.
- `World` layers share one `view` signal, computed from `world`, `fit`, `y_axis`, the viewport and the surface's size by `Geometry.viewport_for_bounds`. `Contain` uses the surface's `Fit` space. `Cover`, `Fill` and `NoFit` need the surface's size, which `Engine.on_size` reports (`platform/Engine.roc:997`) and `Canvas` keeps with `Engine.state`.
- `Screen` layers are `OnSurface`.
- Strokes on a `World` layer use `Constant` scaling by default, so a line stays 1.5 points wide at any zoom, as Windows' `stroke_scaling: Screen` does.
- Scroll, pinch and drag events from the surface go through `pan_by` and `zoom_about` to `on_viewport`. A brush or lasso in progress is local state, drawn on an `OnSurface` layer `Canvas` adds, and reported as `Began`, `Changed`, `Ended` or `Cancelled`.
- `scale_bar` is marks an author puts on a `Screen` layer. `hud` is `Ui.overlay` with a corner (`platform/Ui.roc:1010`).

The surface's limits apply: 16 layers, of which `Canvas` uses one for the brush; 65,536 points a frame; 1,024 named marks for VoiceOver.

## Modelling

Quint: this issue adds no state to the host. The viewport, the brush and the lasso live in Roc, and the host machines underneath are already modelled: `models/surface_pick.qnt` for picking and focus, `models/surface_layers.qnt` for what a view change redraws, and the pointer model of "Deliver pointer events on a drawing surface" for capture. One witness is added to `surface_layers.qnt`, `panRedrawsInSceneLayersTest`: a `viewChanged` on every `InScene` layer at once followed by one `frameDrawn`, which is what a pan does. That model is replay only, and `host/tests/SurfaceLayersModelTests.swift` gains the case.

roc-star: a new family `tests/star/canvas/`. The gesture logic is a state machine in Roc, so it is checked with `Model`.

`correctness.roc`:

- A `Model` machine of the viewport with events `scrolled(dx, dy)`, `pinched(factor, at)`, `dragged(dx, dy)`, `reset` and `resized(w, h)`. Rules: the zoom is always inside `[min, max]`; the view never leaves `PanBounds`; `reset` gives `Viewport.rest`; a locked axis never changes.
- `zoom_about` keeps the world point under `at` where it is, within a thousandth of a point, whenever no limit clamps it.
- `to_world` inverts the view transform: mapping a world point to the surface and back returns it, for each `fit` and both `y_axis` values.
- A `Model` machine of one drag with events `pressed(modifiers)`, `moved`, `released`, `cancelled` and `pinchedDuring`: exactly one of pan, brush or lasso is chosen at the press and kept to the end; `Ended` reports the rectangle of the last `Changed`; a brush rectangle has no negative side; `Cancelled` leaves the viewport as it was.
- Lasso membership agrees with a winding-number test written in the suite.
- Lowering: a layer of n marks yields n pick groups when pickable and none otherwise; a `PerMark` column shorter than the positions draws the common prefix and never crashes; ids given by `Ids` are the ids events report.

`perf.roc`: lowering each layer kind is `Linear` in marks for 64 to 16,384; the Roc cost of a viewport change is `Constant` in marks; a lasso membership test is `Linear` in marks for a fixed polygon.

## Tests

`tests/apps/viz` shows a scatter with zoom, pan and brush, and prints the viewport and the last event.

- `(wheel (surface "Scatter") 200 100 0 -40)` pans; the printed viewport's `ty` changes by 40 and a probed point moves 40 points.
- `(pinch (surface "Scatter") 200 100 2)` doubles the zoom and leaves the pixel at (200, 100) unchanged.
- A pinch past `max` stops at `max`.
- A shift-drag reports `Began`, `Changed` and `Ended` with one rectangle in world units, and the brush rectangle is on screen between them.
- A click on a symbol reports its id from `Ids`.
- `y_axis: YUp` puts a larger `y` higher on screen.

## Documentation

- `docs/data.adoc`, a new section "Canvas" (reference): world coordinates and fit, layer kinds and channels, the interaction props, the scale bar and the limits.
- `docs/visualize.adoc` (how-to): "Choose between a surface, `Viz.view` and `Canvas.view`", and "Keep a canvas's viewport in the app's state", with brush and lasso.
- `docs/architecture-media.adoc`, "Drawing surfaces" (explanation): why the viewport is Roc state and the host previews nothing, with a Mermaid state diagram of one drag: idle, panning, brushing, lassoing.
- `docs/ui.adoc`, "Drawing" (reference): a link to `Canvas`.
- Release note: "New module `Canvas`: columnar layers in world coordinates with pan, zoom, brush, lasso and picking."

## Examples

This ships with a fixture and no example screen of its own. `tests/apps/viz` gains a scatter with zoom, pan and brush that prints the viewport and the last event.

Harbourline (`examples/business-dashboard`) is the first app on a canvas. Its Finance screen arrives with "Port Charts on Canvas" and its Territories screen with "Port GeoMap on Canvas". Each of those issues writes the chart code of its screen into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds.

## Open questions

- Should `Canvas` keep Windows' columns, or take one list of records per layer? Recommendation: columns. `Charts` and `GeoMap` are 7,662 lines written against them, and a `Same` channel keeps a ten-thousand-mark layer from carrying ten thousand copies of one colour.
- Should a mouse wheel zoom where a trackpad scroll pans? The scroll event says which device it is (`unit: Lines`). Recommendation: yes, make it the default and document it; a map on a Mac with a mouse is otherwise hard to zoom.
- Should `on_viewport` be optional, with `Canvas` holding the viewport locally? Recommendation: add `viewport: [Local, Controlled(...)]` later, as `Viz.view` has for selection, when an example wants a zoomable chart with no app state.

## References

- Windows: `platform/Canvas.roc`, `platform/Primitive.roc` (canvas section, `:1397-1950`), `platform/Geometry.roc`, `docs/guide-graphics-charts-maps.adoc` ("Retained 2D canvases with `Canvas`", "Pan, zoom, and spatial selection", "HUD overlays, scale bar, and theme tokens"), `docs/spec-runner.adoc` (canvas steps).
- roc-star: `platform/Model.roc`.
