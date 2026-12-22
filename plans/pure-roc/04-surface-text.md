---
title: Draw text on a drawing surface
area: pure-roc
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites", "Send a surface only the marks that changed", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/drawing/Drawing.swift, host/drawing/SurfaceText.swift, host/drawing/SurfaceMetal.swift, host/elements/SurfaceKind.swift, host/window/Look.swift, host/driver/Dump.swift, host/interfaces.json, host/PROVENANCE.md, docs/ui.adoc, docs/architecture-media.adoc, docs/specs.adoc, docs/search-config.tsv, tests/star/ui, tests/apps/surface, examples/mandelbrot]
---

An app can label what it draws: axis ticks, a value above a bar, a place name on a map. Today a scene has shapes and transforms and no text. `Ui.Mark` holds `Fill`, `Stroke`, `Save`, `Restore`, `Translate`, `Rotate`, `Scale`, `Matrix` and `Opacity` (`platform/Ui.roc:871-881`), `Scene.parse` (`host/drawing/Drawing.swift`) knows the same nine, and no file in `host/` draws or measures a string in a surface. An author who wants a label puts a `Ui.text` over the surface with `Ui.overlay`, which holds one foreground (`platform/Ui.roc:1010`). Every chart, diagram and map this area ports needs text in the scene.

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
Ui.surface(
	bars.map(|bs| bs.map(bar).concat(bs.map(|b| Text({ text: b.label, at: b.top, anchor: Bottom })))),
	{ description: Described({ label: "Sales by month" }) },
)
```

`weight` and `design` are the types `Ui.text` already takes (`platform/Ui.roc:97-101`), so `MonospacedDigits` gives tabular numerals on an axis. Text is one line: `\r\n`, `\r`, `\n`, `\t`, and any C0 control byte below `0x20` are normalized to spaces before serialization so the line-framed wire grammar cannot be broken. There is no wrapping and no truncation; a planner that needs a label to fit shortens it first, as `roc-native-windows` `Viz.fit_label` does.

Windows has no text mark in its scene. Its canvas has a `Labels` layer: columns of `x`, `y` and `text` with a font size in DIPs (`roc-native-windows/platform/Primitive.roc:1709-1723`), always upright and always screen-sized. `Constant` gives that behaviour here, and `WithScene` is the default because every other size in a macOS scene follows the transform (`platform/Ui.roc:860-863`). Windows' `LabelAnchor` says `Left` and `Right`; this says `Leading` and `Trailing` as the rest of `Ui` does. Label collision (`collide: GreedyCollide` on Windows) is handled in pure Roc planners using `Text.measure_labels!` rather than in the host.

## Host work

The scene's wire form is one mark a line (`platform/Ui.roc:1417-1420`, `docs/architecture-media.adoc`, "Drawing surfaces"). A text line is `text X Y SIZE WEIGHT DESIGN ANCHOR SCALING TURN COLOR` followed by a single space and the normalized UTF-8 text as the rest of the line (which may be empty `""`). `Ui.roc` normalizes `\r\n`, `\r`, `\n`, `\t`, and C0 control bytes to spaces before writing the line, so the parser needs no escape and a malicious label cannot inject a fake mark line.

`Scene.parse` (`host/drawing/Drawing.swift`) gains the mark. Each text counts as four points against the frame's bound of 65,536 (`Scene.maxPoints`), and a text longer than 1,024 UTF-8 bytes, a non-positive or non-finite `size` (`<= 0`, `NaN`, `Inf`, or `> maxCoordinate`), or a non-finite `turn` (`NaN`, `Inf`) is a scene error naming its line. Empty `text == ""` is valid, counts as four points, draws nothing, and still appears in dumps.

`host/drawing/SurfaceText.swift` lays a text out with Core Text (`CTLineCreateWithAttributedString`) and draws the line with `CTLineDraw` in the Core Graphics renderer. It shapes Latin, CJK, combining marks, emoji and right-to-left runs. The font is the system font that `Ui.text` uses at that size, weight and design. The box comes from `CTLineGetTypographicBounds`. Core Text is documented as safe on several threads that share no mutable object, and AppKit's string drawing is not, so a drawing that a job builds can use the same code ("Build a large drawing in a worker job"). The view is flipped (`host/drawing/Drawing.swift`), so the text matrix flips the glyphs. With `Constant`, the host maps `at` through the current transform, applies `turn` about that point, and draws at identity scale.

A laid out line belongs to its mark. "Send a surface only the marks that changed" keeps parsed marks from one scene to the next, so a text that did not change keeps its line. Beside it, one cache for the process holds the lines used last, keyed by text, size, weight and design and up to 4,096 entries. A new scene, another surface or a new appearance finds its lines there, because a line holds no colour. The least recently used entry goes first. Fonts are kept the same way, by size, weight and design.

The page's own marks are drawn on the main thread, where a surface draws. Their number is the app's own choice, and a changed mark costs that mark.

`host/interfaces.json` gains Core Text with `CTFontCreateUIFontForLanguage`, `CTLineCreateWithAttributedString`, `CTLineGetTypographicBounds`, `CTLineDraw` and the attribute names for the font and for the colour of the context, each with its page of Apple's documentation as evidence. Nothing comes from the SDK's `.tbd` files or headers. The build's audit names any other symbol.

The Metal renderer (`host/drawing/SurfaceMetal.swift`) draws figures by stencil then cover and has no text path. A display-paced surface whose scene holds a `Text` mark draws with Core Graphics and reports `Fallback` through `on_shader`, matching a Mac without a Metal device (`platform/Ui.roc:943`).

`expect-dump` (`host/driver/Dump.swift` / `host/elements/SurfaceKind.swift`) prints each text mark's string under its surface, so a spec can assert a label without a pixel probe.

## Modelling

Quint: this issue adds no state machine. A frame is a function of the scene and the surface's size, and drawing a text holds no state between frames.

roc-star: the family `tests/star/ui/`.

`correctness.roc`: for a generated `List(Mark)`, `scene_text` gives exactly one line per mark; a `Text` whose string holds line feeds, carriage returns, tabs, control bytes, CJK, or emoji still gives one line without breaking the wire format; empty `""` survives; and a reader of the wire grammar written in the suite returns the same marks. The same target covers the nine existing marks, which have no generated test today.

`perf.roc`: `scene_text` over n marks is `Linear` in n for n from 64 to 65,536, measured once for shapes and once for texts (including 1,024-byte strings).

## Tests

- `expect`s with `##` doc comments beside `Ui.roc` cover `SceneText` defaults, control-byte/newline normalization, and anchor/scaling/weight/design serialization.
- A spec of `tests/apps/surface` draws texts at each anchor and probes a pixel inside and outside each box with `expect-probe` (`docs/specs.adoc`).
- A spec draws one text with `Constant` and one with `WithScene` under `Scale(2, 2)` and probes that the second is twice as tall.
- A spec with a 1,025-byte UTF-8 text expects the scene error.
- A spec draws CJK and emoji text and verifies the label in `expect-dump` and non-empty probed pixels.
- A spec in dark appearance expects `Label` text to be light, since scene colours are AppKit's semantic colours (`platform/Ui.roc:113-142`).
- `host/tests/SurfaceTextTests.swift` verifies that a scene with one changed label lays out one line, that the 4,097th line removes the one used longest ago, and empty `""` text handling, non-finite/`<= 0` `size` rejection, and `Constant` transform placement.

Specs draw with Core Graphics unless they ask for Metal (`docs/architecture-media.adoc`), so the gate needs no GPU.

## Documentation

- `docs/ui.adoc`, "Drawing" (reference): the `Text` mark, `SceneText` defaults, `TextAnchor`, `Scaling`, the one-line normalization rule, the 1,024-byte limit, `size > 0` finite rule, the cost of four points, and Metal `Fallback` when `Text` is present.
- `docs/architecture-media.adoc`, "Drawing surfaces" (reference): the wire line for `text`. Under "Renderers" (explanation): why a scene that holds text draws with Core Graphics and which lines it keeps.
- `docs/search-config.tsv`: add `term` rows for `SceneText`, `TextAnchor`, and `Scaling`.
- Release note: "A surface's scene can hold text: `Text({ text, at })`."

## Examples

Mandelbrot (`examples/mandelbrot`) draws the coordinates of the view's centre and its magnification in a corner of the picture, as one `Text` mark with `Constant` scaling, so the label keeps its size while the picture zooms. The reader learns how a label is anchored to a corner of a surface and why its size is in points.

The contrived cases go to `tests/apps/surface`, the fixture the visualizer becomes: a text at each anchor, with a probe inside and outside its box.

## Decisions

- Draw any surface whose scene contains a `Text` mark using Core Graphics and report `Fallback` via `on_shader`, matching a Mac without a Metal device (`platform/Ui.roc:943`). Charts and maps are `OnDemand` and never use Metal; textured glyph quads for Metal can be added later if a `Display`-paced shader surface needs in-scene labels.
- Keep label collision culling in pure Roc planners rather than in the host. Planners call `Text.measure_labels!` and shorten or drop colliding labels explicitly, keeping drawn output deterministic from the scene alone.

## Performance

- **What can grow:** Marks and text marks in a scene, bytes of text, distinct labels and surfaces. Drawing an unchanged scene must not depend on any of these beyond the draw itself: no new layout for a label that did not change.
- **Record:** A spec of `tests/apps/surface` that changes one label, and a scenario in `bench/app` with a scene of 100, 1,000 and 10,000 text marks, one label changed per step. `tests/star/ui/perf.roc` keeps `scene_text` `Linear` in marks.
- **Expected cost:** One changed label is one turn, one `mark-decode`, one `text-layout` and one `surface-draw` of the area it covered and covers, at all three sizes, with no `view-create` and no `layout-pass`. Its command bytes follow that label. Drawing the same scene again is `text-layout` 0. This change adds `surface-draw` and `text-layout` to the capture, and the scenario declares `(expect-growth constant)`.
- **Look for:** A line laid out again because its scene, its colour or the appearance changed. A font looked up for each mark. A scene sent or drawn again when nothing in it changed.
- **Queries:** `growth`, `turns` for command bytes and allocations, `syncs` for the marks and `idle_work` for draws and layouts.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` exposes `TextAnchor`, `Scaling`, `SceneText` (with `??` defaults), and `Mark.Text(SceneText)`, normalizing `\r`, `\n`, `\t`, and C0 control bytes to spaces before emission.
- [ ] `host/drawing/Drawing.swift` (`Scene.parse`) and `host/drawing/SurfaceText.swift` parse `text`, enforce the 1,024-byte limit, `size > 0` finite check, finite `turn`, and 4-point cost against `Scene.maxPoints` (65,536), draw with Core Text with `Constant`/`WithScene` scaling, keep a line while its mark or its cache entry lives, fall back to CG with `on_shader = Fallback` on Metal surfaces, and print text marks in `expect-dump`.
- [ ] `tests/star/ui/{correctness,perf}.roc` (`max_growth: Linear` over 64..65,536), `host/tests/SurfaceTextTests.swift`, `tests/apps/surface` specs (anchors, scaling, 1,025-byte error, CJK/emoji, dark mode), and `examples/mandelbrot` pass.
- [ ] `docs/ui.adoc`, `docs/architecture-media.adoc`, `docs/search-config.tsv`, and release notes are updated, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows: `platform/Primitive.roc` (`LabelMarks`, `LabelAnchor`), `platform/Viz.roc` (`TextProps`, `fit_label`), `docs/guide-graphics-charts-maps.adoc` ("Retained 2D canvases with `Canvas`").
- https://developer.apple.com/documentation/coretext/ctlinedraw(_:_:)
- https://developer.apple.com/documentation/coretext/ctlinegettypographicbounds(_:_:_:_:)
