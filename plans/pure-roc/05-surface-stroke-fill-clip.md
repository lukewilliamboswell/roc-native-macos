---
title: Add dashes, joins, caps, even-odd fills and clips to surface marks
area: pure-roc
kind: feature
size: M
depends_on: ["Draw text on a drawing surface"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/drawing/Drawing.swift, host/drawing/SurfaceMetal.swift, host/elements/SurfaceKind.swift, docs/ui.adoc, docs/architecture-media.adoc, docs/search-config.tsv, tests/star/ui, tests/apps/surface]
---

An app can draw a dashed forecast line, a bar with square corners, a country with a lake cut out of it, and a plot whose lines stop at the plot's edge. Today a pen is a colour and a width and every stroke has round joins and caps (`platform/Ui.roc:860-863`, `host/drawing/Drawing.swift`), a fill uses the nonzero rule in both renderers (`host/drawing/SurfaceMetal.swift:16-21`), and a scene has no clip (`platform/Ui.roc:871-881`). `roc-native-windows` layers carry all four (`roc-native-windows/platform/Primitive.roc:1767-1808`), and `Viz`, `Charts` and `GeoMap` use them.

## Proposed API

```roc
## How two segments of an outline meet, and how its ends are finished.
Join : [RoundJoin, MiterJoin, BevelJoin]
Cap : [RoundCap, ButtCap, SquareCap]

## A solid line, or one drawn in runs of `on`, `off`, `on`, … lengths, in
## the pen's units, starting `phase` along the pattern.
Dash : [Solid, Dashed({ lengths : List(F64), phase : F64 })]

## How a shape's outline is drawn. `scaling` says whether `width` and the
## dash lengths follow the scene's transform or stay points on screen.
Pen := {
	color : Color,
	width : Number,
	join : Join ?? RoundJoin,
	cap : Cap ?? RoundCap,
	dash : Dash ?? Solid,
	scaling : Scaling ?? WithScene,
}

Mark : [
	...
	## Fill by the even-odd rule: a point inside an even number of the
	## shape's outlines is a hole.
	FillEvenOdd(Shape, Color),
	## Draw what follows only inside `area`, until the matching `Restore`.
	Clip(Area),
]
```

```roc
[Save, Clip(plot), Stroke(Polyline(forecast), { color: Blue, width: Value(1.5), dash: Dashed({ lengths: [5, 3], phase: 0 }) }), Restore]
```

`Pen` becomes a nominal record with defaulted fields. A pen written today as `{ color: Green, width: Value(2) }` still compiles and draws the same, since the defaults are today's round joins and caps.

Windows sets these per layer, with a `dash_palette` and an index per mark because its columns are sent as buffers (`roc-native-windows/platform/Primitive.roc:1767-1808`). A macOS scene is a list of marks, so each stroke carries its own pen. Windows' `StrokeScaling : [World, Screen]` is `Scaling` here, the type the text mark already uses. A clip is a rectangle: Windows clips a layer to a rectangle too, and a rectangle is what a plot area and a map viewport need.

Gradient fills and rounded rectangles are left out. A translucent fill needs no new colour: `Opacity` already multiplies what follows it (`platform/Ui.roc:866-870`).

## Host work

The wire line for a stroke gains four fields after the width (`join cap scaling dash…`), and two marks are new: `fill-evenodd` and `clip X Y W H`. `Scene.parse` reads them (`host/drawing/Drawing.swift`) and enforces these bounds:

- A `Dashed` list must have `1..16` lengths (`[]` or `> 16` is a scene error); every length must be finite and `>= 0`, the sum of lengths must be `> 0`, and `phase` must be finite (`NaN`/`Inf` is a scene error).
- `Clip` requires finite coordinates (`±maxCoordinate`) with `width >= 0` and `height >= 0` (zero width or height produces an empty clip until `Restore`, never a crash; negative dimensions are a scene error).
- `Scene.parse` caps `Save` nesting at 64 (`saveDepth <= 64`) so pathological scenes cannot overflow Core Graphics or Metal state stacks, and rejects unmatched `Restore` (`depth == 0`) or unclosed `Save` when `Clip` is active.
- `Scene.parse` tracks a `hasNonAxisAlignedTransform` flag on each `Save` stack frame: `Rotate` or `Matrix` with `b != 0 || c != 0` sets the flag for the current frame, and `Restore` pops it back. Reaching a `Clip` while the current frame's flag is set is a scene error in both renderers (`Save -> Rotate -> Restore -> Clip` is allowed; `Rotate -> Clip` and `Save -> Rotate -> Clip` fail with a scene error naming the line).

Core Graphics renderer (`host/drawing/Drawing.swift`): `NSBezierPath.lineJoinStyle`, `lineCapStyle`, `miterLimit = 10.0`, `setLineDash(_:count:phase:)`, `windingRule = .evenOdd`, and `NSBezierPath(rect:).addClip()`. `Save` and `Restore` already save the graphics state, which holds the clip. With `Constant`, the path is transformed first and stroked at the identity scale (guarded against singular matrices where `det == 0`), so width and dashes stay in points.

Metal renderer (`host/drawing/SurfaceMetal.swift`): a stroke is tessellated into quads and round disks today (`host/drawing/SurfaceMetal.swift:16-21`). Miter (capped at `miterLimit = 10.0`, falling back to bevel past the limit so acute vertices never spike) and bevel joins and butt and square caps are new tessellation cases; a dash splits the flattened polyline into runs before tessellation (bounded cleanly against tiny dash sums); an even-odd fill writes the stencil with `MTLStencilOperation.invert` (`stencilWriteMask = 0x01`) in place of increment and decrement (`host/drawing/SurfaceMetal.swift:157`). A clip maps the axis-aligned rectangle through the current transform into the Metal `MTLScissorRect` (clamped to the target texture bounds, setting a `0x0` scissor if outside).

No class or symbol is new: `NSBezierPath` is in `host/interfaces.json` already. Everything runs on the main thread.

## Modelling

Quint: this issue adds no state machine. The clip is part of the graphics state `Save` and `Restore` already nest, and a frame is still a function of the scene.

roc-star: `tests/star/ui/correctness.roc` grows with the marks. The generated-scene round trip covers `Pen` (`join`, `cap`, `dash`, `scaling`), `FillEvenOdd`, and `Clip`; a second target checks dash invariants (`1..16` lengths, finite non-negative lengths, positive sum, finite phase), balanced `Save`/`Restore` pairing, and the non-axis-aligned `Clip` rule in pure Roc before the host sees them. `perf.roc` keeps `scene_text` `Linear` in marks with dashed pens over 64 to 65,536 marks.

## Tests

The two renderers must draw the same frame (`docs/architecture-media.adoc`, "Drawing surfaces"), so each case runs once with `(renderer cg)` and once with `(renderer metal)` where a GPU exists, and probes the same pixels:

- A dashed horizontal line: a pixel in a run is the pen's colour and a pixel in a gap is the background.
- A square with a square hole drawn as one `Path`: the hole is background with `FillEvenOdd` and filled with `Fill`.
- A polyline that leaves a `Clip`: a pixel on the line outside the area is background; a zero-area `Clip` draws nothing until `Restore`; `Save -> Rotate -> Restore -> Clip` succeeds.
- A miter join at a right angle fills the outer corner pixel, and a round join leaves it; an acute miter past `10.0` falls back identically to bevel in both renderers.
- A `Clip` after a `Rotate` expects the scene error, as do `[]` or 17-length dashes and negative dash lengths.
- A constant-width pen under `Scale(4, 4)` is as wide as it is unscaled.
- `host/tests/SurfaceMarkTests.swift` exercises `Scene.parse` bounds (dash length counts `0`/`17`, negative/NaN dash, `Save` depth `65`, `Save -> Rotate -> Restore -> Clip` vs `Rotate -> Clip`, and singular matrix under `Constant` pen).

## Documentation

- `docs/ui.adoc`, "Drawing" (reference): `Pen` fields with their defaults, `Join`, `Cap`, `Dash` (`1..16` lengths, positive sum), `FillEvenOdd`, `Clip` (64-level `Save` cap, axis-aligned transform requirement), and miter limit `10.0`.
- `docs/architecture-media.adoc`, "Drawing surfaces" (reference): the wire words. Under "Renderers" (explanation): how Metal tessellates joins/caps, splits dashes, inverts stencil bits for even-odd, and maps `Clip` to `MTLScissorRect`.
- `docs/search-config.tsv`: add `term` rows for `Join`, `Cap`, `Dash`, `FillEvenOdd`, and `Clip`.
- Release note: "`Ui.Pen` has `join`, `cap`, `dash` and `scaling`; new marks `FillEvenOdd` and `Clip`."

## Examples

This ships with a fixture and no example of its own. `tests/apps/surface` gains the six cases the specs probe.

Harbourline (`examples/business-dashboard`) is the first app to use them, through `Viz.view`: its forecast lines are dashed, its plots clip to their frames, and the regions on its Territories screen have holes.

## Decisions

- Limit `Clip` to axis-aligned rectangles (`Clip(Area)`) rather than clipping by arbitrary `Shape`s so Metal maps clips directly to `MTLScissorRect` and matches Core Graphics without a second stencil plane.
- Omit gradient fills and represent sparkline fades with flat translucent fills via `Opacity`; `roc-native-windows` uses `fill_gradient` only once (`roc-native-windows/platform/Charts.roc:154`).

## Performance

- **What can grow:** Stroked marks, points in a polyline, dash runs (a long line with short dashes makes many) and clips. Nothing may depend on `points` times `dashes` without a bound, and a solid pen with default joins must cost what a pen costs today.
- **Record:** A spec of `tests/apps/surface` with dashed and clipped strokes under each renderer, and a scenario in `bench/app` with one dashed polyline of 1,000, 10,000 and 60,000 points. `tests/star/ui/perf.roc` keeps `scene_text` `Linear`.
- **Expected cost:** One scene change is one `attr-apply` and no `layout-pass`. Command bytes grow with marks, since each stroke carries its own pen. The points limit does not bound dash runs, which grow with line length over dash length: count the runs or tessellated vertices per frame and put them in the capture, which has no such count.
- **Look for:** Default `join`, `cap`, `dash` and `scaling` words written on every stroke line and parsed on every change. A path flattened or tessellated again each frame when its scene did not change. A `Constant` path copied point by point on every draw.
- **Queries:** `turns` for command bytes, `frames` for `draw_ns` on a display-paced surface, `slow_ticks` for the rest.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `Join`, `Cap`, `Dash`, defaulted `Pen` (`RoundJoin`, `RoundCap`, `Solid`, `WithScene`), `Mark.FillEvenOdd(Shape, Color)`, and `Mark.Clip(Area)`, preserving source compatibility for existing `{ color, width }` pens.
- [ ] `host/drawing/Drawing.swift` (`Scene.parse` and CG) and `host/drawing/SurfaceMetal.swift` enforce dash bounds (`1..16` finite non-negative lengths, positive sum), `Save` depth `<= 64`, per-frame `Rotate`/skew rejection before `Clip`, `miterLimit = 10.0`, Metal `invert` stencil for `FillEvenOdd`, and `MTLScissorRect` clamping.
- [ ] `tests/star/ui/{correctness,perf}.roc` (`max_growth: Linear`), `host/tests/SurfaceMarkTests.swift`, and `tests/apps/surface` specs under both `(renderer cg)` and `(renderer metal)` pass.
- [ ] `docs/ui.adoc`, `docs/architecture-media.adoc`, `docs/search-config.tsv`, and release notes are updated, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows: `platform/Primitive.roc` (`LayerProps`: `join`, `cap`, `dash`, `fill_rule`, `clip`, `stroke_scaling`), `platform/Viz.roc` (`Mark.dash`).
- https://developer.apple.com/documentation/appkit/nsbezierpath/setlinedash(_:count:phase:)
- https://developer.apple.com/documentation/appkit/nsbezierpath/windingrule-swift.property
- https://developer.apple.com/documentation/appkit/nsbezierpath/addclip()
