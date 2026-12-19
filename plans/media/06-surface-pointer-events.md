---
title: Deliver pointer events on a drawing surface
area: media
kind: feature
size: M
depends_on: ["Move about, gallery, player and visualizer to tests/apps as fixtures", "Replace workers with Mandelbrot, a fractal explorer", Check host state machines with Quint models in the gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/Engine.roc, scripts/src/Facade.roc, host/Drawing.swift, host/Hover.swift, host/Host.swift, host/Pointer.swift, host/Script.swift, host/Spec.swift, host/tests/, models/surface_input.qnt, tests/star/surface/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/specs.adoc, tests/apps/surface, examples/mandelbrot]
---

An app can let the user draw on a surface or drag a point of a plot: the surface reports each press, move and release with where it happened. Today a surface draws and hears nothing. The engine already has typed pointer events and zones, and `platform/Engine.roc` re-exports them (`:1065-1086`), but the host never sends one: its only mouse handlers are the hover tracker's (`host/Hover.swift:35-37`), `dispatch` builds a payload for clicks, open states and text only (`host/Host.swift:192-197`), and the pointer-zone property (property 3) falls into `propertyName`'s default and is written as the element's `value` (`host/Host.swift:453-459`).

## Proposed API

```roc
## Whether a surface hears the pointer. `ReadOnly` surfaces take no
## mouse events at all, so a click passes to what is behind them.
SurfaceInput(ctx) : [ReadOnly, Interactive(PointerProps(ctx))]

## `zone` names the surface in each event, so one handler can serve
## several. `capture: CaptureOnPress` keeps a drag's moves and its release
## coming after the pointer leaves the surface. `moves: LatestMove`
## delivers only the newest waiting move at each refresh of the display.
PointerProps(ctx) := {
	zone : Str,
	on_down : [Ignored, Handled(HandlerOf(ctx, Engine.Pointer))] ?? Ignored,
	on_move : [Ignored, Handled(HandlerOf(ctx, Engine.Pointer))] ?? Ignored,
	on_up : [Ignored, Handled(HandlerOf(ctx, Engine.Pointer))] ?? Ignored,
	on_cancel : [Ignored, Handled(HandlerOf(ctx, Engine.Pointer))] ?? Ignored,
	capture : [NoCapture, CaptureOnPress] ?? NoCapture,
	moves : [EveryMove, LatestMove] ?? EveryMove,
}

SurfaceProps(ctx) := {
	...
	input : SurfaceInput(ctx) ?? ReadOnly,
}
```

```roc
Ui.surface(view.map(scene), {
	label: "Picture",
	space: Engine.const(Points),
	input: Interactive({
		zone: "picture",
		on_down: Handled(Engine.handle(|pointer| press(pointer.at))),
		on_move: Handled(Engine.handle(|pointer| pan_to(pointer.at))),
		on_up: Handled(Engine.handle(|pointer| release(pointer.at))),
		on_cancel: Handled(Engine.handle(|_pointer| [cells.drag.set(NoDrag)])),
		capture: CaptureOnPress,
		moves: LatestMove,
	}),
})
```

`Engine.Pointer` is the engine's record: `at` is `Outside` or `In({ zone, x, y })`, with `x` and `y` from 0 to 10,000 across the zone's box. The zone's box here is the scene's box: the whole surface with `space: Points`, and the fitted rectangle with `Fit`, so `x / 10000 * width` is a scene coordinate whatever size the window is. A point in the bars around a fitted scene is `Outside`.

The shape follows Windows' `SurfaceInputProps` (`platform/Ui.roc:2341-2358` there). The handler fields use `[Ignored, Handled(…)]`, which `on_shader` already uses here (`platform/Ui.roc:958`), where Windows has `[NoHandler, Handle(…)]`. Windows' `keys` field is left out; see the open questions.

## Host work

The builder lowers to what the engine already has: its pointer-zone property, set with `Engine.prop`, and `on_pointer`, `on_pointer_capture` or `on_pointer_paced` listeners on the `ui-surface` element. `platform/Ui.roc` uses no property rows today, and the facade re-exports only the `Prop` type (`platform/Engine.roc:1114`), so `scripts/src/Facade.roc` may have to re-export the row itself (`Engine.Prop.pointer_zone` upstream) before the facade is regenerated. The host then:

- Maps property 3 to a `pointer-zone` attribute in `propertyName`.
- Overrides `mouseDown`, `mouseDragged` and `mouseUp` (and the right and other button variants) on `DrawingSurface` when it has a pointer listener. Moves with no button down come from the window's one tracking area, which already delivers every `mouseMoved` (`host/Hover.swift:20-37`); the same hit test finds the surface.
- Encodes the engine's pointer payload (listener kind 3): pointer id 1, kind mouse, the changed button, the held buttons, the modifier bits, primary, then `Outside` or the fractions and the zone. Fractions are rounded and held to 0 to 10,000 in the view's flipped coordinates.
- Honours the listener's policy bits. Without capture (bit 4), an event outside the surface isn't delivered; with it, AppKit's own drag routing, which keeps sending `mouseDragged` and `mouseUp` to the view that took the press, carries the drag, reported as `Outside`. Paced moves (bit 8) keep the newest per surface and handler and go out once a refresh, before any press or release that follows them.
- Sends `pointercancel` when a drag can't finish: the surface leaves its window, or the app is deactivated with a button down.

Each event enters through `Host.send` on the main thread, one turn each and never inside a batch, as a click does. No AppKit class or system symbol is new, so `host/interfaces.json` should not change; the build's audit will say.

A surface stays one image to VoiceOver. An interactive one gets the accessibility role AppKit gives a custom control only if the accessibility area decides so.

## Modelling

*Quint.* `models/surface_input.qnt` has the name and the scope of `roc-native-windows/models/surface_input.qnt`, cut to what this host has. Its state is two surfaces, each mounted or gone, with its zone, its policy (capture, paced), the buttons held on it and whether it holds the press; the queue of events waiting for a turn; the one paced move kept for each surface; and the window (active, resigned). The actions carry the host's names: `pointerDown`, `pointerMove`, `pointerUp`, `frameTick`, `deliverOne`, `windowResigned`, `setInput`, `unmountSurface` and `remountSurface`. The invariants:

- every down a handler hears is followed by exactly one up or cancel for the same button, and by nothing after that until the next down;
- a press never outlives its surface, the surface's `Interactive` input or the window's activation: each of those ends it with a cancel;
- without capture nothing outside the surface is delivered, and with it every move until the release is;
- a paced move never overtakes a down or an up, and the move delivered is the newest;
- no event reaches a surface that is gone or `ReadOnly`, and events enter Roc one turn each, in order.

Witness runs to keep, as Windows keeps them: coalesced moves followed by a release, a captured drag cancelled by the window resigning, and an unmount and remount under a held button. `host/tests/SurfaceInputModelTests.swift` replays the traces the model generates against the real queue, by the entry the spec steps use, restates each witness as a case of the same name, and runs a seeded walk.

Replay only: every transition is on the main thread. AppKit delivers mouse events there, the frame callback runs there (`host/Drawing.swift:1256-1268`), and each event enters Roc there in a turn of its own.

*roc-star.* `tests/star/surface/correctness.roc` gains targets: for every `PointerProps`, the listeners written carry the policy bits the engine reads (capture 4, paced 8) and no others; `ReadOnly` writes no pointer listener and no zone; a zone name reaches the attribute unchanged. The scene-text workload in `tests/star/surface/perf.roc` is unchanged, and a new one builds 16 to 1,024 interactive surfaces with `max_growth: Linear`.

## Tests

The spec grammar gains pointer steps on a surface, in points from its top-left corner as `expect-probe` counts them:

- `(pointer-down (surface "Picture") X Y)`, `(pointer-move …)`, `(pointer-up …)`, each with an optional `:button secondary` and `:modifiers (shift cmd)`.
- `(drag (surface "Picture") X0 Y0 X1 Y1 MOVES)`: a press, `MOVES` moves along the line and a release.

They synthesize the same calls the `NSEvent` overrides make, as `(move X Y)` does for hover (`host/Script.swift`), so a spec ignores the real mouse.

The contrived cases are specs of the surface fixture, `tests/apps/surface`: a pixel probed on a line the drag drew, a drag out of the surface with and without capture, `LatestMove` delivering fewer moves than were made, and the surface removed mid-drag, by a shortcut pressed between the press and the release, to see the cancel. Mandelbrot gets one spec: a drag across its picture, then a probe showing that the pixel under the press went where the pointer did.

## Documentation

- `docs/ui.adoc`, "Drawing" (reference): `SurfaceInput`, `PointerProps` and the scene-box coordinates, with what `capture` and `moves` each change. "Events" (reference): the pointer record and that a cancel can end any press.
- `docs/media.adoc` gains "Let the user drag a picture" (how-to): hear the press, follow the moves and finish or cancel. Its code is Mandelbrot's pan, and it links to the reference.
- `docs/architecture-media.adoc`, "Drawing surfaces" (explanation): property 3 and the listener kinds on the wire, how a press is routed and when it is cancelled, with a Mermaid state diagram of one press from its down to its up or its cancel.
- `docs/specs.adoc`, "Steps" (reference): the four pointer steps.
- Release notes: "A drawing surface delivers pointer presses, moves and releases with `input: Interactive(…)`."

## Examples

Mandelbrot (`examples/mandelbrot`) is the home. A drag pans the picture and a click centres the point under it, where "Replace workers with Mandelbrot, a fractal explorer" ships with buttons and keys for both. The picture follows the pointer during the drag, drawn from what is already computed, and the jobs start again for the new view when the button is released.

The handlers are on the app's surface, which is the picture today and sits over it once "Show an image from a file handle or from the app's own pixels" has made the picture a raster.

What a reader learns from the new code: how to turn a pointer's fractions of the scene box into the app's own coordinates, why a drag asks for `CaptureOnPress` and `LatestMove`, how a click is told from a drag by how far the pointer went, and that `on_cancel` must put back what the press changed. The comments say which lines to change to draw with the pointer and not pan.

The arithmetic is in `logic/View.roc`, which the app has from its start. `examples/mandelbrot/tests/star/correctness.roc` gains two properties: a drag from one point to another puts the point that was under the press under the release, and a press and a release at one point centre that point. No performance workload is added, since a pan is a fixed amount of arithmetic.

Mandelbrot's README gains no section: the walkthrough is the how-to in the manual, and its row in the examples table (`docs/examples.adoc`) says that a drag pans.

## Open questions

- How does a keyboard user do what a drag does? Windows has `FocusedKeys` on the same prop. Recommendation: leave keys out of this issue, document that an interactive surface needs a companion control (a slider beside a scrubber), and let the accessibility area decide whether a surface can take focus.
- Should `Ui.raster_image` take the same `input` prop, as Windows' `Ui.image` does? Recommendation: yes, in the image issue or a follow-up, by the same code path.
- Pen pressure and tilt from a tablet are not in the engine's `Pointer`. Recommendation: report a tablet as a mouse until the engine has the fields.

## References

- Windows precedent: `docs/ui.adoc` ("Surface input and sliders"), `platform/Ui.roc` (`SurfaceInput`, `PointerProps`), `host/src/surface_input.rs` in roc-native-windows.
- roc-signals `design.md`, "Pointer input", and `Core.read_pointer` for the payload, at 0.8.0-rc2.
- https://developer.apple.com/documentation/appkit/nsresponder/mousedown(with:)
- https://developer.apple.com/documentation/appkit/nsresponder/mousedragged(with:)
- https://developer.apple.com/documentation/appkit/nstrackingarea
