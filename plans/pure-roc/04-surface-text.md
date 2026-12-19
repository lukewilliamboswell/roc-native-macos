---
title: Draw text on a drawing surface
area: pure-roc
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Drawing.swift, host/SurfaceText.swift, host/SurfaceMetal.swift, host/Dump.swift, host/interfaces.json, docs/ui.adoc, docs/architecture-media.adoc, tests/star/ui, tests/apps/surface, examples/mandelbrot]
---

An app can label what it draws: axis ticks, a value above a bar, a place name on a map. Today a scene has shapes and transforms and no text. `Ui.Mark` is `Fill`, `Stroke`, `Save`, `Restore`, `Translate`, `Rotate`, `Scale`, `Matrix` and `Opacity` (`platform/Ui.roc:871-881`), the host's scene parser knows the same nine (`host/Drawing.swift:63-73`), and no file in `host/` draws or measures a string in a surface. An author who wants a label puts a `Ui.text` over the surface with `Ui.overlay`, which holds one foreground (`platform/Ui.roc:1010`). Every chart, diagram and map this area ports needs text in the scene.

## Proposed API

```roc
## Where a text's anchor point sits on its own box.
TextAnchor : [Center, Top, Bottom, Leading, Trailing, TopLeading, TopTrailing, BottomLeading, BottomTrailing]

## Whether a size follows the scene's transform (`WithScene`) or stays the
## same number of points on screen however the scene is scaled (`Constant`).
Scaling : [WithScene, Constant]

## One line of text in a scene. `at` is where `anchor` goes, in the
## scene's units, and moves with the transform. `size` is the font size:
## scene units with `WithScene`, points with `Constant`. `turn` rotates the
## text about `at` (radians, clockwise), on top of the transform.
SceneText := {
	text : Str,
	at : Point,
	color : Color ?? Label,
	size : F64 ?? 11,
	weight : Weight ?? Regular,
	design : Design ?? Proportional,
	anchor : TextAnchor ?? Center,
	scaling : Scaling ?? WithScene,
	turn : F64 ?? 0,
}

Mark : [
	...
	Text(SceneText),
]
```

```roc
Ui.surface(bars.map(|bs| bs.map(bar).concat(bs.map(|b| Text({ text: b.label, at: b.top, anchor: Bottom })))), { label: "Sales by month" })
```

`weight` and `design` are the types `Ui.text` already takes (`platform/Ui.roc:97-101`), so `MonospacedDigits` gives tabular numerals on an axis. Text is one line: a line feed in `text` draws as a space. There is no wrapping and no truncation; a planner that needs a label to fit shortens it first, as Windows `Viz.fit_label` does.

Windows has no text mark in its scene. Its canvas has a `Labels` layer: columns of `x`, `y` and `text` with a font size in DIPs (`platform/Primitive.roc:1709-1723` there), always upright and always screen-sized. `Constant` gives that behaviour here, and `WithScene` is the default because every other size in a macOS scene follows the transform (`platform/Ui.roc:860-863`). Windows' `LabelAnchor` says `Left` and `Right`; this says `Leading` and `Trailing` as the rest of `Ui` does. Label collision (`collide: GreedyCollide` on Windows) is left out; see the open questions.

## Host work

The scene's wire form is one mark a line (`platform/Ui.roc:1417-1420`, `docs/architecture.adoc:320-333`). A text line is `text X Y SIZE WEIGHT DESIGN ANCHOR SCALING TURN COLOR` followed by the text as the rest of the line. `Ui.roc` replaces a line feed with a space before it writes the line, so the parser needs no escape.

`Scene.parse` (`host/Drawing.swift:82-120`) gains the mark. Each text counts as four points against the frame's bound of 65,536 (`host/Drawing.swift:78`), and a text longer than 1,024 bytes is a scene error that names its line.

The Core Graphics renderer (`host/Drawing.swift:395-436`) draws a text with `NSAttributedString.draw(at:)` in the font `Host.font` builds for a `Ui.text` (`host/Views.swift:588-610`), inside the graphics context the surface already makes current for its drawing (`host/Drawing.swift:447`). Its box comes from `NSAttributedString.size()`. The view is flipped (`host/Drawing.swift:539`), so text needs no extra flip. With `Constant` the host maps `at` through the current transform, then draws at the identity scale. Sizes are cached by text, font and size for the life of the scene.

All of it runs on the main thread, where a surface draws.

`host/interfaces.json` gains the AppKit attribute keys for font and foreground colour and Foundation's attributed string class. AppKit and Foundation are in the catalog already; the build's audit names the exact symbols.

The Metal renderer has no text path: it draws figures by stencil then cover (`host/SurfaceMetal.swift:1-28`). See the open questions.

`expect-dump` prints each text mark's string under its surface, so a spec can assert a label without a pixel probe.

## Modelling

Quint: this issue adds no state machine. A frame is a function of the scene and the surface's size, and drawing a text holds no state between frames.

roc-star: the family `tests/star/ui/`, which covers `Ui.roc`'s encoders.

`correctness.roc`: for a generated `List(Mark)`, `scene_text` gives exactly one line per mark; a `Text` whose string holds line feeds, carriage returns or leading spaces still gives one line; and a reader of the wire grammar written in the suite returns the same marks. The same target covers the nine existing marks, which have no generated test today.

`perf.roc`: `scene_text` over n marks is `Linear` in n for n from 64 to 65,536, measured once for shapes and once for texts.

## Tests

- A spec of `tests/apps/surface` draws texts at each anchor and probes a pixel inside and outside each box with `expect-probe` (`docs/apps.adoc:929-962`).
- A spec draws one text with `Constant` and one with `WithScene` under `Scale(2, 2)` and probes that the second is twice as tall.
- A spec with a 1,025-byte text expects the scene error.
- A spec in dark appearance expects `Label` text to be light, since scene colours are AppKit's semantic colours (`platform/Ui.roc:113-142`).

Specs draw with Core Graphics unless they ask for Metal (`docs/architecture.adoc:395-397`), so the gate needs no GPU.

## Documentation

- `docs/ui.adoc`, "Drawing" (reference): the `Text` mark, its anchor, the two scalings, the one-line rule, the 1,024-byte limit and the cost of four points.
- `docs/architecture-media.adoc`, "Drawing surfaces" (reference): the wire line for a text. Under "Renderers" (explanation): why a scene that holds text is drawn by Core Graphics.
- Release note: "A surface's scene can hold text: `Text({ text, at })`."

## Examples

Mandelbrot (`examples/mandelbrot`) draws the coordinates of the view's centre and its magnification in a corner of the picture, as one `Text` mark with `Constant` scaling, so the label keeps its size while the picture zooms. The reader learns how a label is anchored to a corner of a surface and why its size is in points.

The contrived cases go to `tests/apps/surface`, the fixture the visualizer becomes: a text at each anchor, with a probe inside and outside its box.

## Open questions

- What does a Metal surface do with a text mark? Recommendation: draw a surface whose scene holds text with Core Graphics, and report `Fallback` through `on_shader` as a Mac without a Metal device does (`platform/Ui.roc:943`). Charts and maps are paced on demand and never use Metal. A follow-up can add textured quads to the Metal renderer when a display-paced visualizer needs labels with shaders.
- Should the host drop labels that collide, as Windows does? Recommendation: no. A planner can cull with measured widths ("Measure label widths in a worker job"), and culling in the host makes what is drawn depend on state the app can't see.

## References

- Windows: `platform/Primitive.roc` (`LabelMarks`, `LabelAnchor`), `platform/Viz.roc` (`TextProps`, `fit_label`), `docs/guide-graphics-charts-maps.adoc` ("Retained 2D canvases with `Canvas`").
- https://developer.apple.com/documentation/foundation/nsattributedstring/draw(at:)
- https://developer.apple.com/documentation/foundation/nsstring/size(withattributes:)
