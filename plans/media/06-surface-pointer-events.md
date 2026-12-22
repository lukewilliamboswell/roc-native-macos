---
title: Deliver pointer events on a drawing surface
area: media
kind: feature
size: M
depends_on: ["Move about, gallery, player and visualizer to tests/apps as fixtures", "Replace workers with Mandelbrot, a fractal explorer", "Give each element kind one file for its view, attributes and events", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/Engine.roc, scripts/src/Facade.roc, host/drawing/Drawing.swift, host/window/Hover.swift, host/window/WindowHost.swift, host/window/Pointer.swift (new), host/app/Host.swift, host/elements/DrawingSurfaceKind.swift, host/driver/Script.swift, host/driver/Spec.swift, host/tests/SurfaceInputModelTests.swift (new), models/surface_input.qnt, tests/star/surface/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/specs.adoc, docs/releases/, tests/apps/surface, examples/mandelbrot]
---

An app can let the user draw on a surface or drag a point of a plot: the surface reports each press, move and release with where it happened. Today a surface draws and hears nothing. The engine already has typed pointer events and zones (`platform/Engine.roc:1066-1086`), and `Prop` is re-exported (`:1114`), but the host never sends a pointer event: its only mouse handlers are the hover tracker's (`host/window/Hover.swift`), `dispatch` builds payloads only for clicks, open states and text (`Host.dispatch` in `host/app/Host.swift`), and the pointer-zone property (property 3) falls into `propertyName`'s default and is written as the element's `value`.

## Proposed API

```roc
## Whether a surface hears the pointer. `ReadOnly` surfaces take no
## mouse events at all, so a click passes to what is behind them.
SurfaceInput(ctx) : [ReadOnly, Interactive(PointerProps(ctx))]

## `zone` names the surface in each event, so one handler can serve
## several. `capture: CaptureOnPress` keeps a drag's moves and its release
## coming after the pointer leaves the surface. `moves: LatestMove`
## delivers only the newest waiting move at each refresh of the display,
## draining before any press, release or cancel that follows it.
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

`Engine.Pointer` is the engine's record: `at` is `Outside` or `In({ zone, x, y })`, with `x` and `y` from `0` to `10,000` across the zone's box. The zone's box here is the scene's box: the whole surface with `space: Points`, and the fitted rectangle with `Fit`, so `x / 10000 * width` is a scene coordinate whatever size the window is. A point in the letterbox bars around a fitted scene, or in a zero-sized surface, is `Outside`.

The shape follows Windows' `SurfaceInputProps` (`platform/Ui.roc:2341-2358` in `roc-native-windows`). The handler fields use `[Ignored, Handled(…)]`, which `on_shader` already uses here (`platform/Ui.roc:958`).

## Host work

The builder lowers to what the engine already has: its pointer-zone property (property 3), set with `Engine.prop`, and `on_pointer`, `on_pointer_capture`, or `on_pointer_paced` listeners on the `ui-surface` element (`host/elements/DrawingSurfaceKind.swift`). If `scripts/src/Facade.roc` does not yet re-export `Engine.Prop.pointer_zone`, it adds it and regenerates `platform/Engine.roc` via `blueprint run build -- engine`. On `@MainActor`, the host (`host/window/Pointer.swift` and `host/drawing/Drawing.swift`):

- Maps property 3 to a `pointer-zone` attribute in `DrawingSurfaceKind` / `Host.propertyName`.
- Overrides `hitTest(_:)` / `mouseDown`, `mouseDragged`, `mouseUp` (and `rightMouse*`, `otherMouse*` variants) on `DrawingSurface` only when it has a pointer listener; `ReadOnly` surfaces stay transparent to pointer hit-testing. Unpressed moves come from `ContentView`'s window-level tracking area (`host/window/Hover.swift`), which routes hover and then forwards `mouseMoved` to the topmost interactive `DrawingSurface` under the pointer.
- Encodes the engine's pointer payload (listener kind 3): pointer id `1`, kind mouse, changed button, held-button bitmask, modifier bits, primary flag, then `Outside` or `(x, y)` and `zone`. Coordinates convert to the zone box in flipped view coordinates; non-finite values (`NaN`/`Inf`), zero/negative zone dimensions, or points outside the zone box encode as `Outside` (never dividing by zero or overflowing `U16`); inside points clamp to `0...10_000`.
- Tracks active pressed buttons per surface (`pressedButtons` bitmask) and honours the listener's policy bits:
  - Without capture (bit 4), events outside the zone or surface are not delivered (except `pointercancel` if the surface unmounts or window resigns while pressed); with `CaptureOnPress`, AppKit's drag routing continues delivering `mouseDragged` and `mouseUp` until the last held button releases, reporting off-zone positions as `Outside`.
  - With `LatestMove` (bit 8), keeps at most one pending move per `(surface, handler)` and flushes it once per display refresh. Whenever `pointerdown`, `pointerup`, or `pointercancel` arrives on that surface while a `LatestMove` is pending, the pending `LatestMove` drains in its own turn before the `down`/`up`/`cancel` event, so a paced move never overtakes a press, release, or cancel.
- Sends `pointercancel` for every still-held button (clearing pending `LatestMove` and `pressedButtons`) when the surface unmounts, switches to `ReadOnly`, leaves its window, or the window resigns key/main or app deactivates (`NSApplication.didResignActiveNotification`). No `move` or `up` follows a `cancel` until a new `down`.

Each event enters through `Host.send` / `TurnQueue` on `@MainActor`, one turn each and never inside a batch. No AppKit class or symbol is new in `host/interfaces.json`.

A surface stays one accessibility image element to VoiceOver (`setAccessibilityRole(.image)`).

## Modelling

*Quint.* `models/surface_input.qnt` (`module surface_input_rules`, `const` bounds, `step = any { nondet ... }` without `lastAction`, `allInvariants`) models two surfaces, each mounted or gone, with its zone, its policy (capture, paced), the multi-button bitmask held on it, the FIFO queue of pending events, the single paced `LatestMove` slot per surface, and the window state (active, resigned). Actions carry the host's names: `pointerDown`, `pointerMove`, `pointerUp`, `frameTick`, `deliverOne`, `windowResigned`, `setInput`, `unmountSurface` and `remountSurface`. Invariants:

- every `down` a handler hears is followed by at most one `up` or `cancel` for that same button, and nothing after `cancel` until the next `down`;
- a press never outlives its surface, the surface's `Interactive` input, or the window's activation: each ends every held button with a `cancel`;
- without capture, nothing outside the surface is delivered; with capture, moves and release continue until all held buttons release;
- a paced `LatestMove` never overtakes a `down`, `up`, or `cancel`, and the move delivered is the newest;
- no event reaches a surface that is gone or `ReadOnly`, and events enter Roc one turn each in order.

Witness runs: `coalescedMovesBeforeReleaseTest`, `capturedDragCancelledOnResignTest`, `unmountRemountUnderHeldButtonTest`, and `multiButtonDownUpTest`. `host/tests/SurfaceInputModelTests.swift` replays traces generated by `quint` against `PointerRouter` and `TurnQueue` via the spec-driver entry point, restates all four witnesses as cases, and runs a seeded walk.

Replay only: every transition runs on `@MainActor` (AppKit mouse events, `FrameLink` ticks in `host/drawing/Drawing.swift`, and `TurnQueue`).

*roc-star.* `tests/star/surface/correctness.roc` gains targets: for every `PointerProps`, the listeners written carry the policy bits the engine reads (capture `4`, paced `8`) and no others; `ReadOnly` writes no pointer listener and no `pointer-zone` prop; a zone name passes through unchanged. `tests/star/surface/perf.roc` adds a workload building 16 to 1,024 interactive surfaces with `max_growth: Linear`.

## Tests

The spec grammar gains pointer steps on a surface, in points from its top-left corner as `expect-probe` counts them:

- `(pointer-down (surface "Picture") X Y)`, `(pointer-move …)`, `(pointer-up …)`, each with optional `:button primary|secondary|middle` and `:modifiers (shift cmd alt ctrl)`.
- `(drag (surface "Picture") X0 Y0 X1 Y1 MOVES)`: a press, `MOVES` moves along the line, and a release.

They invoke the same `WindowHost` / `Pointer` entry points as `NSEvent` overrides (`host/driver/Script.swift`), ignoring the real mouse.

Specs in `tests/apps/surface` cover: a pixel probed on a dragged stroke, a drag outside the surface with `NoCapture` vs `CaptureOnPress`, `LatestMove` coalescing moves while still draining before `pointerup`, a multi-button press/release sequence, and unmounting a surface mid-drag via shortcut to verify `on_cancel`. Mandelbrot (`examples/mandelbrot`) gets a spec that drags across its canvas and probes that the pixel under the press moved to the release point.

## Documentation

- `docs/ui.adoc`, "Drawing" (reference): `SurfaceInput`, `PointerProps`, scene-box coordinates (`0...10_000`, `Outside` on letterbox bars), `capture`, `moves` (`LatestMove` draining rule), and a note that interactive surfaces still need a companion keyboard/VoiceOver control. "Events" (reference): `Engine.Pointer` and cancellation.
- `docs/media.adoc` gains "Let the user drag a picture" (how-to): handle press, move, release, and cancel, using Mandelbrot's pan.
- `docs/architecture-media.adoc`, "Drawing surfaces" (explanation): property 3, listener kind 3 on the wire, button tracking, `LatestMove` drain ordering, and a Mermaid state diagram of a press lifecycle.
- `docs/specs.adoc`, "Steps" (reference): `pointer-down`, `pointer-move`, `pointer-up`, and `drag`.
- Release notes: "A drawing surface delivers pointer presses, moves and releases with `input: Interactive(…)`."

## Examples

Mandelbrot (`examples/mandelbrot`) is the home. A drag pans the picture and a click centres the point under it, where "Replace workers with Mandelbrot, a fractal explorer" ships with buttons and keys for both. The picture follows the pointer during the drag from cached pixels, and worker jobs restart for the new viewport on release.

The arithmetic lives in `logic/View.roc`. `examples/mandelbrot/tests/star/correctness.roc` gains two properties: a drag from one point to another places the point under the press beneath the release, and a press and release at one point centre that point (no performance suite needed for fixed arithmetic). Mandelbrot's README gains no section, and `docs/examples.adoc` notes drag-to-pan in Mandelbrot's row.

## Decisions

- **Keep keyboard shortcuts out of `PointerProps`**: Companion controls (sliders, buttons, `Ui.shortcut`) handle keyboard interaction; surface keyboard focusability remains with the accessibility area.
- **Keep `Ui.raster_image` non-interactive here**: `Ui.raster_image` input handling is left to a follow-up if needed, while Mandelbrot overlays a transparent interactive `Ui.surface` over its raster image.
- **Report tablet pen events as mouse**: Map tablet pointer events onto mouse pointer ID `1` until `Engine.Pointer` gains pressure and tilt fields.

## Performance

- **What can grow:** Mouse events a second, interactive surfaces and marks on them. A surface without a listener, and other surfaces, must cost nothing when the pointer moves.
- **Record:** The pointer specs of `tests/apps/surface`, Mandelbrot's drag, the roc-star suite `tests/star/surface/perf.roc`, and a scenario in `bench/app` that drags over 1, 16 and 256 surfaces.
- **Expected cost:** `ReadOnly` gives no turns. `EveryMove` gives one turn a move and `LatestMove` at most one a display refresh. A turn sends only what the app changed. No frame clock runs once no move waits. `(expect-work (roc-turn …))` bounds a drag.
- **Look for:** The frame clock left running after a release. The whole scene rebuilt and sent for one dragged point. A walk over every view for each `mouseMoved`.
- **Queries:** `turns`, `syncs`, `frames` and `input_latency` (real input only, as driven steps record no input).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `SurfaceInput`, `PointerProps`, and `SurfaceProps.input` exist in `platform/Ui.roc`, and `scripts/src/Facade.roc` / `platform/Engine.roc` expose `pointer_zone` (`Prop` 3) if not already exported.
- [ ] `host/elements/DrawingSurfaceKind.swift`, `host/window/Pointer.swift`, and `host/drawing/Drawing.swift` route `mouseDown`/`mouseDragged`/`mouseUp`/`mouseMoved` (all buttons) only on `Interactive` surfaces, clamp inside coordinates to `0...10_000`, report `Outside` on letterbox bars and non-finite/zero-sized bounds, drain `LatestMove` before `down`/`up`/`cancel`, and emit `pointercancel` on unmount, `ReadOnly`, or window deactivation.
- [ ] `models/surface_input.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 4 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/SurfaceInputModelTests.swift` passes plain, ASan, and TSan runs.
- [ ] `tests/star/surface/{correctness,perf}.roc` verify listener policy bits and `max_growth: Linear`; `tests/apps/surface` and `examples/mandelbrot` pointer specs and `examples/mandelbrot/tests/star/correctness.roc` pass.
- [ ] `docs/ui.adoc`, `docs/media.adoc`, `docs/architecture-media.adoc`, `docs/specs.adoc`, `docs/examples.adoc`, and release notes are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `docs/ui.adoc` ("Surface input and sliders"), `platform/Ui.roc:2341-2358` (`SurfaceInput`, `PointerProps`), `host/src/surface_input.rs` in `roc-native-windows`.
- roc-signals `design.md`, "Pointer input", and `Core.read_pointer` at 0.10.0.
- https://developer.apple.com/documentation/appkit/nsresponder/mousedown(with:)
- https://developer.apple.com/documentation/appkit/nsresponder/mousedragged(with:)
- https://developer.apple.com/documentation/appkit/nstrackingarea
