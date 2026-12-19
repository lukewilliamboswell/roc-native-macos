---
title: Report scroll and pinch gestures on a drawing surface
area: media
kind: feature
size: S
depends_on: [Deliver pointer events on a drawing surface, "Replace workers with Mandelbrot, a fractal explorer", Check host state machines with Quint models in the gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Drawing.swift, host/Pointer.swift, host/Script.swift, host/Spec.swift, host/tests/, models/surface_input.qnt, tests/star/surface/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/specs.adoc, tests/apps/surface, examples/mandelbrot]
---

An app can pan a plot with two fingers and zoom it with a pinch, about the point under the pointer. Once pointer events land a surface hears presses and moves, but nothing tells it about the scroll wheel or the trackpad's gestures. The engine has no event for them either: its `on_scroll` reports a scroll container's offset (`Layout.Scroll`, `{ top, left }`), and no release up to 0.10.1 has a wheel or magnify event. A surface inside a `Ui.scroll` today lets every scroll through to the `NSScrollView` around it.

## Proposed API

```roc
## A point of a surface's scene box, each side 0 to 10,000, as a
## pointer's is.
SurfacePoint : { x : U16, y : U16 }

## How far the user scrolled since the last report, in the direction the
## content should move (the system's natural-scrolling setting is already
## applied). `Points` come from a trackpad or a Magic Mouse; `Lines` from
## a wheel that turns in notches.
SurfaceScroll : { dx : F64, dy : F64, unit : [Points, Lines], at : SurfacePoint }

## How much the user pinched since the last report: multiply the scale
## by `factor` (above 1 spreads, below 1 pinches), about `at`.
SurfaceZoom : { factor : F64, at : SurfacePoint }

PointerProps(ctx) := {
	...
	on_scroll : [Ignored, Handled(HandlerOf(ctx, SurfaceScroll))] ?? Ignored,
	on_zoom : [Ignored, Handled(HandlerOf(ctx, SurfaceZoom))] ?? Ignored,
}
```

```roc
on_zoom: Handled(Engine.handle(|zoom| [cells.view.update(|view| View.zoom_about(view, zoom.factor, zoom.at))])),
```

Windows handles the wheel inside its `Canvas`, which moves a viewport in the host and reports it (`docs/ui.adoc`, "Vector graphics canvases" there). The scene renderer behind that doesn't apply here, so macOS reports the gesture and the app moves its own scene, which a `map` over a signal already redraws cheaply.

## Host work

`DrawingSurface` overrides `scrollWheel(with:)` and `magnify(with:)` when the matching handler is set, and calls `super` otherwise, so a surface without them still scrolls the `Ui.scroll` it sits in. One that takes the scroll keeps it: the scroll view around it doesn't move while the pointer is over the surface.

- Scroll deltas are `scrollingDeltaX` and `scrollingDeltaY`, with `unit` from `hasPreciseScrollingDeltas`. Momentum after the fingers lift is reported like any other scroll.
- A magnify event's factor is `1 + magnification`.
- Trackpads report at up to the display's rate and faster in bursts, so the host accumulates: deltas add, factors multiply, and the newest position wins. Each surface sends at most one scroll and one zoom per refresh of the display, from the main queue, never inside a batch.
- Each goes as a custom event with a text payload, `surface-scroll` (`DX DY UNIT X Y`) and `surface-zoom` (`FACTOR X Y`), the way a surface's `shader` status already travels (`platform/Ui.roc:985-987`, `host/Views.swift:284`). `platform/Ui.roc` parses the text once, at the door, and a payload outside the grammar is a crash naming it.

Everything runs on the main thread. No class or system symbol is new.

## Modelling

*Quint.* `models/surface_input.qnt` gains the two accumulators: for each surface the scroll summed since the last frame and the zoom multiplied since the last frame, each with the point it applies at, and whether the surface has a handler for each. The new actions are `scrollWheel`, `magnify` and the flush inside `frameTick`. The invariants:

- the deltas delivered sum to the deltas received, and the factors delivered multiply to the factors received: nothing is lost or counted twice;
- a surface sends at most one scroll report and one zoom report a frame;
- a scroll over a surface with no `on_scroll` goes to the scroll area around it and is never swallowed;
- nothing is delivered after the surface is gone, and what had accumulated is dropped with it.

Witness runs to keep: three wheel events inside one frame, a wheel followed by an unmount before the frame, and a pinch arriving between a press and its release. `host/tests/SurfaceInputModelTests.swift` gains cases of the same names.

Replay only: every transition is on the main thread, as the model's first issue says.

*roc-star.* `tests/star/surface/correctness.roc` gains targets for the two payloads: any text decodes as a `SurfaceScroll` or `SurfaceZoom` or is dropped, and never crashes; a payload the suite writes decodes to the same record; a zoom factor that is zero, negative or not a number is dropped. `tests/star/surface/perf.roc` gains no workload: a payload has a fixed size.

## Tests

- `(wheel (surface "Plot") X Y DX DY)` scrolls by `DX`, `DY` points at that point of the surface; `(pinch (surface "Plot") X Y FACTOR)` magnifies there. Both call the code the overrides call, so no trackpad is needed.
- The specs of the surface fixture, `tests/apps/surface`, send three wheels before one `(frame)` and expect one summed report, and scroll a surface with no handler inside a `Ui.scroll` to see the scroll area move.
- Mandelbrot gets one spec: a pinch about a corner of its picture, then a probe showing that the corner's pixel stayed put.

## Documentation

- `docs/ui.adoc`, "Drawing" (reference): `on_scroll` and `on_zoom`, the units of a scroll, that reports are summed to one a frame, and that a surface with no handler lets the scroll through.
- `docs/media.adoc`: the how-to "Let the user drag a picture" gains a step for zooming about the pointer (how-to), with Mandelbrot's code.
- `docs/architecture-media.adoc`, "Drawing surfaces" (explanation): the two events on the wire and the per-frame flush.
- `docs/specs.adoc`, "Steps" (reference): `wheel` and `pinch`.
- Release notes: "A drawing surface reports scrolling and pinching with `on_scroll` and `on_zoom`."

## Examples

Mandelbrot (`examples/mandelbrot`) is the home. A pinch zooms about the fingers, a two-finger scroll pans, and a mouse wheel that turns in notches zooms about the pointer. An explorer of a fractal is the plainest app for this: the whole use of it is going deeper at the point the person is looking at.

What a reader learns from the new code: that a report is a change since the last one, so the app multiplies its scale by `factor` and never sets it; that zooming about a point is one function of the view, the factor and the point; and how `unit` tells a notched wheel from a trackpad, so that one can zoom and the other pan. The comments say where the zoom's limits are and why the jobs are started again only when the gesture pauses.

`logic/View.roc` already zooms about a point, and Mandelbrot's suite already checks that the point stays where it was. `examples/mandelbrot/tests/star/correctness.roc` gains two properties: the scale stays inside its limits whatever the factors, and a wheel turned some notches one way and as many back gives the view back to within one part in a million. No performance workload is added.

Mandelbrot's README gains no section, and its row in the examples table (`docs/examples.adoc`) names the two gestures.

## Open questions

- Should this wait for a typed wheel event in roc-signals? Recommendation: no. The text payload is private to `platform/Ui.roc`, so swapping it for an engine event later changes no app.
- Rotation (`rotate(with:)`) and smart zoom (the two-finger double tap) are left out. Recommendation: add them when an example needs them.

## References

- Windows precedent: `docs/ui.adoc` ("Vector graphics canvases": `interaction: Interactive({ pan, zoom, wheel, on_viewport, … })`) in roc-native-windows.
- https://developer.apple.com/documentation/appkit/nsresponder/scrollwheel(with:)
- https://developer.apple.com/documentation/appkit/nsresponder/magnify(with:)
- https://developer.apple.com/documentation/appkit/nsevent/scrollingdeltax
- https://developer.apple.com/documentation/appkit/nsevent/hasprecisescrollingdeltas
- https://developer.apple.com/documentation/appkit/nsevent/magnification
