---
title: Add dashes, joins, caps, even-odd fills and clips to surface marks
area: pure-roc
kind: feature
size: M
depends_on: ["Draw text on a drawing surface"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Drawing.swift, host/SurfaceMetal.swift, docs/ui.adoc, docs/architecture-media.adoc, tests/star/ui, tests/apps/surface]
---

An app can draw a dashed forecast line, a bar with square corners, a country with a lake cut out of it, and a plot whose lines stop at the plot's edge. Today a pen is a colour and a width and every stroke has round joins and caps (`platform/Ui.roc:860-863`, `host/Drawing.swift:417-418`), a fill uses the nonzero rule in both renderers (`host/SurfaceMetal.swift:16-21`), and a scene has no clip (`platform/Ui.roc:871-881`). Windows layers carry all four (`platform/Primitive.roc:1767-1808` there), and `Viz`, `Charts` and `GeoMap` use them.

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

Windows sets these per layer, with a `dash_palette` and an index per mark because its columns are sent as buffers (`platform/Primitive.roc:1767-1808` there). A macOS scene is a list of marks, so each stroke carries its own pen. Windows' `StrokeScaling : [World, Screen]` is `Scaling` here, the type the text mark already uses. A clip is a rectangle: Windows clips a layer to a rectangle too, and a rectangle is what a plot area and a map viewport need.

Gradient fills and rounded rectangles are left out. A translucent fill needs no new colour: `Opacity` already multiplies what follows it (`platform/Ui.roc:866-870`).

## Host work

The wire line for a stroke gains four words after the width (`join cap scaling dash…`), and two marks are new: `fill-evenodd` and `clip X Y W H`. `Scene.parse` reads them (`host/Drawing.swift:82-120`); a dash list of more than 16 lengths, a negative length, or all zeros is a scene error naming the line.

Core Graphics renderer (`host/Drawing.swift:395-436`): `NSBezierPath.lineJoinStyle`, `lineCapStyle`, `setLineDash(_:count:phase:)`, `windingRule = .evenOdd` and `addClip()` on a rectangle path. `Save` and `Restore` already save the graphics state, which holds the clip. With `Constant` the path is transformed first and stroked at the identity scale, so the width and dashes are in points.

Metal renderer (`host/SurfaceMetal.swift`): a stroke is tessellated into quads and round disks today (`host/SurfaceMetal.swift:16-21`). Miter and bevel joins and butt and square caps are new tessellation cases; a dash splits the flattened polyline into runs before tessellation; an even-odd fill writes the stencil with invert in place of increment and decrement (`host/SurfaceMetal.swift:157`). A clip is the scissor rectangle, which is exact only when the transform has no rotation or skew. So a `Clip` reached while a `Rotate` or a `Matrix` with a nonzero `b` or `c` is in force is a scene error in both renderers. The parser can tell from the marks alone, without their values.

No class or symbol is new: `NSBezierPath` is in `host/interfaces.json` already. Everything runs on the main thread.

## Modelling

Quint: this issue adds no state machine. The clip is part of the graphics state `Save` and `Restore` already nest, and a frame is still a function of the scene.

roc-star: `tests/star/ui/correctness.roc` grows with the marks. The generated-scene round trip covers the new pen fields, `FillEvenOdd` and `Clip`; a second target checks the scene rules in Roc before the host sees them: every `Clip` has a matching `Restore`, and `Ui.roc`'s encoder writes dash lengths the host accepts. `perf.roc` keeps `scene_text` `Linear` in marks with dashed pens.

## Tests

The two renderers must draw the same frame (`docs/architecture.adoc:387-390`), so each case runs once with `(renderer cg)` and once with `(renderer metal)` where a GPU exists, and probes the same pixels:

- A dashed horizontal line: a pixel in a run is the pen's colour and a pixel in a gap is the background.
- A square with a square hole drawn as one `Path`: the hole is background with `FillEvenOdd` and filled with `Fill`.
- A polyline that leaves a `Clip`: a pixel on the line outside the area is background.
- A miter join at a right angle fills the outer corner pixel, and a round join leaves it.
- A `Clip` after a `Rotate` expects the scene error.
- A constant-width pen under `Scale(4, 4)` is as wide as it is unscaled.

## Documentation

- `docs/ui.adoc`, "Drawing" (reference): the pen's fields with their defaults, `FillEvenOdd`, `Clip` and the rule about rotation.
- `docs/architecture-media.adoc`, "Drawing surfaces" (reference): the wire words. Under "Renderers" (explanation): how Metal dashes and clips.
- Release note: "`Ui.Pen` has `join`, `cap`, `dash` and `scaling`; new marks `FillEvenOdd` and `Clip`."

## Examples

This ships with a fixture and no example of its own. `tests/apps/surface` gains the six cases the specs probe.

Harbourline (`examples/business-dashboard`) is the first app to use them, through `Viz.view`: its forecast lines are dashed, its plots clip to their frames, and the regions on its Territories screen have holes.

## Open questions

- Should `Clip` take any `Shape`? Recommendation: no. A rectangle maps to the scissor on Metal and keeps the renderers identical; a shaped clip needs a second stencil plane and no port in this area uses one.
- Should gradients be added now? Recommendation: no. Windows uses `fill_gradient` once in the modules ported here, for the fade under a sparkline (`platform/Charts.roc:154` there), and a flat translucent fill reads as well at that size.

## References

- Windows: `platform/Primitive.roc` (`LayerProps`: `join`, `cap`, `dash`, `fill_rule`, `clip`, `stroke_scaling`), `platform/Viz.roc` (`Mark.dash`).
- https://developer.apple.com/documentation/appkit/nsbezierpath/setlinedash(_:count:phase:)
- https://developer.apple.com/documentation/appkit/nsbezierpath/windingrule-swift.property
- https://developer.apple.com/documentation/appkit/nsbezierpath/addclip()
