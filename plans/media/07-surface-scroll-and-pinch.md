---
title: Report scroll and pinch gestures on a drawing surface
area: media
kind: feature
size: S
depends_on: [Deliver pointer events on a drawing surface, "Replace workers with Mandelbrot, a fractal explorer", "Give each element kind one file for its view, attributes and events", Check host state machines with Quint models in the gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/drawing/Drawing.swift, host/window/Pointer.swift, host/elements/DrawingSurfaceKind.swift, host/driver/Script.swift, host/driver/Spec.swift, host/tests/SurfaceInputModelTests.swift, models/surface_input.qnt, tests/star/surface/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/specs.adoc, docs/releases/, tests/apps/surface, examples/mandelbrot]
---

An app can pan a plot with two fingers and zoom it with a pinch, about the point under the pointer. Once pointer events land a surface hears presses and moves, but nothing tells it about the scroll wheel or the trackpad's gestures. The engine has no event for them either: its `on_scroll` reports a scroll container's offset (`Layout.Scroll`, `{ top, left }`), and no release up to 0.10.0 has a wheel or magnify event. A surface inside a `Ui.scroll` today lets every scroll through to the `NSScrollView` around it.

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

Windows handles the wheel inside its `Canvas`, which moves a viewport in the host and reports it (`docs/ui.adoc`, "Vector graphics canvases" in `roc-native-windows`). The scene renderer behind that doesn't apply here, so macOS reports the gesture and the app moves its own scene, which a `map` over a signal already redraws cheaply.

## Host work

`DrawingSurface` (`host/drawing/Drawing.swift` / `host/elements/DrawingSurfaceKind.swift`) overrides `scrollWheel(with:)` and `magnify(with:)` when the matching handler is set, and calls `super` otherwise, so a surface without them still scrolls the `Ui.scroll` it sits in. One that takes the scroll keeps it: the scroll view around it doesn't move while the pointer is over the surface.

- Scroll accumulation and bounds: Scroll deltas read `scrollingDeltaX` and `scrollingDeltaY` (`unit` from `hasPreciseScrollingDeltas`: `Points` vs `Lines`), including momentum phases after fingers lift. Non-finite (`NaN`/`Inf`) deltas and zero-delta phase events (`dx == 0 && dy == 0`, such as `.ended` or `.cancelled` phase markers) are ignored so no empty turn is emitted. Deltas accumulate per `(surface, unit)` until the next display refresh.
- Magnify accumulation and bounds: A magnify event's step factor is `1.0 + event.magnification`. If `!factor.isFinite || factor <= 0.0` (for example, `magnification <= -1.0`), the step is ignored. Accumulated factors multiply per frame and clamp to `[0.01, 100.0]` so rapid bursts cannot underflow to zero or overflow to `Inf`.
- Coordinates and cancellation: Each accumulated gesture tracks the newest pointer position clamped to `0...10_000` in the zone box (defaulting to centre or clamped edge if outside). At most one `surface-scroll` and one `surface-zoom` are sent per surface per display refresh via `Host.send` / `TurnQueue` on `@MainActor`, never inside a batch. When a surface unmounts, becomes `ReadOnly`, switches `on_scroll`/`on_zoom` to `Ignored`, or its gesture is cancelled (`NSEvent.Phase.cancelled`), pending deltas/factors are discarded.
- Wire encoding and pure Roc parsing: Events travel as text payloads on `surface-scroll` (`DX DY UNIT X Y`) and `surface-zoom` (`FACTOR X Y`), mirroring `ui-surface`'s `shader` listener (`host/elements/DrawingSurfaceKind.swift`). Pure parsers `parse_scroll : Str -> Try(SurfaceScroll, [InvalidScrollPayload])` and `parse_zoom : Str -> Try(SurfaceZoom, [InvalidZoomPayload])` in `platform/Ui.roc` validate grammar, finite floats, `factor > 0.0`, `x <= 10_000`, `y <= 10_000`, and unit words without ever crashing; `from_payload_by` drops `Err` if a malformed or out-of-range string ever arrives.

Everything runs on `@MainActor`. No class or system symbol is new in `host/interfaces.json`.

## Modelling

*Quint.* `models/surface_input.qnt` (`module surface_input_rules`) gains the two accumulators: for each surface, pending scroll `(dx, dy, at)`, pending zoom `(factor, at)`, and whether `on_scroll`/`on_zoom` are handled. New actions: `scrollWheel`, `magnify`, `gestureCancelled`, and the flush inside `frameTick`. Invariants:

- delivered scroll deltas sum to accepted deltas, and delivered zoom factors multiply to accepted factors (within finite bounds): nothing is lost or double-counted;
- a surface sends at most one scroll report and one zoom report per frame;
- a scroll over a surface with `on_scroll: Ignored` passes through to the enclosing scroll container;
- nothing is delivered after unmount, `Ignored`, or `gestureCancelled`, and accumulated state is cleared.

Witness runs: `threeWheelsInOneFrameTest`, `wheelBeforeUnmountDroppedTest`, and `pinchDuringPressReleaseTest`. `host/tests/SurfaceInputModelTests.swift` adds cases of the same names.

Replay only: every transition runs on `@MainActor`.

*roc-star.* `tests/star/surface/correctness.roc` adds targets for `parse_scroll` and `parse_zoom`: arbitrary strings decode to `Ok(SurfaceScroll | SurfaceZoom)` or `Err(...)` and never crash; valid encoded payloads round-trip to the exact record; `factor <= 0`, `NaN`, `Inf`, and coordinates `> 10_000` return `Err`. `tests/star/surface/perf.roc` needs no new workload because payloads are fixed-size.

## Tests

- `(wheel (surface "Plot") X Y DX DY)` (with optional `:unit points|lines`, default `points`) scrolls by `DX`, `DY` at `(X, Y)`; `(pinch (surface "Plot") X Y FACTOR)` magnifies by `FACTOR > 0` at `(X, Y)` (`host/driver/Script.swift`, `host/driver/Spec.swift`, `cli/Spec.roc`, `scripts/src/Spec.roc`).
- `tests/apps/surface` specs send three wheels before one `(frame)` expecting one summed report, verify zero/negative zoom rejection, test gesture cancellation before frame flush, and scroll a surface with `on_scroll: Ignored` inside `Ui.scroll` to verify the scroll container moves.
- `examples/mandelbrot` gets a spec pinching about a corner and probing that the corner pixel stays put.

## Documentation

- `docs/ui.adoc`, "Drawing" (reference): `SurfacePoint`, `SurfaceScroll`, `SurfaceZoom`, `on_scroll`, `on_zoom`, units (`Points` vs `Lines`), per-frame coalescing, and scroll passthrough when `Ignored`.
- `docs/media.adoc`: "Let the user drag a picture" adds zooming about the pointer with Mandelbrot's code.
- `docs/architecture-media.adoc`, "Drawing surfaces" (explanation): `surface-scroll` and `surface-zoom` wire format and per-frame accumulator flush.
- `docs/specs.adoc`, "Steps" (reference): `wheel` and `pinch`.
- Release notes: "A drawing surface reports scrolling and pinching with `on_scroll` and `on_zoom`."

## Examples

Mandelbrot (`examples/mandelbrot`) is the home. A pinch zooms about the fingers, a two-finger scroll pans, and a notched mouse wheel zooms about the pointer. `logic/View.roc` already zooms about a point; `examples/mandelbrot/tests/star/correctness.roc` adds two properties: scale stays within bounds for any factor sequence, and notched wheel steps forward and back restore the view within `1e-6`. Mandelbrot's README gains no section, and `docs/examples.adoc` names both gestures.

## Decisions

- **Use custom text payloads instead of waiting for a new engine event**: Keeping `surface-scroll` and `surface-zoom` parsing private inside `platform/Ui.roc` avoids blocking on a `roc-signals` release and lets future typed engine events drop in with zero app breakage.
- **Leave `rotate(with:)` and `smartMagnify(with:)` out**: Add rotation and smart-zoom handlers later when an example needs them.

## Performance

- **What can grow:** Wheel and pinch events, including momentum, and the marks an app redraws for them. Turns must follow the display, not the event rate.
- **Record:** The `wheel` and `pinch` specs of `tests/apps/surface`, Mandelbrot's pinch, and a scenario in `bench/app` with 3, 30 and 300 wheel events before one frame.
- **Expected cost:** At most one scroll turn and one zoom turn for each surface and refresh, the same at all three sizes. A zero delta gives no turn. The payload is small and fixed. No frame clock once nothing waits.
- **Look for:** A flush that keeps ticking after momentum ends. An ignored scroll still accumulated. The app recomputing data in the turn where only a transform changed.
- **Queries:** `turns`, `syncs`, `allocations` and `input_latency` (real gestures).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `SurfacePoint`, `SurfaceScroll`, `SurfaceZoom`, `PointerProps.on_scroll`, `PointerProps.on_zoom`, and pure non-crashing `parse_scroll`/`parse_zoom` decoders (rejecting `NaN`/`Inf`, `factor <= 0`, and out-of-range coordinates).
- [ ] `host/drawing/Drawing.swift` / `host/elements/DrawingSurfaceKind.swift` override `scrollWheel(with:)` and `magnify(with:)` only when handled, pass `super` when `Ignored`, ignore non-finite/zero-delta phase noise, clamp accumulated zoom to `[0.01, 100.0]`, flush at most once per frame, and clear accumulators on unmount/cancel.
- [ ] `models/surface_input.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 3 new witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/SurfaceInputModelTests.swift` passes.
- [ ] `tests/star/surface/correctness.roc`, `examples/mandelbrot/tests/star/correctness.roc`, and specs in `tests/apps/surface` and `examples/mandelbrot` pass.
- [ ] `docs/ui.adoc`, `docs/media.adoc`, `docs/architecture-media.adoc`, `docs/specs.adoc`, `docs/examples.adoc`, and release notes are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `docs/ui.adoc` ("Vector graphics canvases": `interaction: Interactive({ pan, zoom, wheel, on_viewport, … })`) in `roc-native-windows`.
- https://developer.apple.com/documentation/appkit/nsresponder/scrollwheel(with:)
- https://developer.apple.com/documentation/appkit/nsresponder/magnify(with:)
- https://developer.apple.com/documentation/appkit/nsevent/scrollingdeltax
- https://developer.apple.com/documentation/appkit/nsevent/hasprecisescrollingdeltas
- https://developer.apple.com/documentation/appkit/nsevent/magnification
