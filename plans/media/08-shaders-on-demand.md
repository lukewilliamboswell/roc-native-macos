---
title: Run a surface's shaders when it is paced on demand
area: media
kind: feature
size: M
depends_on: [Replace Bool and Some/None in Audio and Ui.Shader with named tags, "Move about, gallery, player and visualizer to tests/apps as fixtures", "Give each element kind one file for its view, attributes and events", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models]
needs_roc_signals_release: no
touches: [host/drawing/Drawing.swift, host/drawing/SurfaceMetal.swift, host/drawing/SurfaceShaders.swift, host/elements/DrawingSurfaceKind.swift, host/tests/SurfaceFramesModelTests.swift (new), models/surface_frames.qnt, platform/Ui.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/releases/, tests/apps/surface, examples/starter, cli/Bundle.roc, host/observe/, observatory/queries/frames.sql, docs/captures.adoc]
---

An app can use a shader for a picture that doesn't move, such as a gradient or a grain over a card, and pay for it only when its inputs change. It can also pause an animated shader and keep the frame it stopped on. Today shaders run only on a display-paced surface: `updateRenderer` gives a surface Metal only while it is on the frame clock (`host/drawing/Drawing.swift`), and an on-demand surface with shaders reports `Fallback` and draws its marks alone (`docs/ui.adoc:395-399`). So static artwork has to ask for `pacing: Display` and redraws at 60 to 120 Hz, and switching to `OnDemand` to pause drops the shader's picture.

## Proposed API

No type changes. `shader` works with either pacing:

```roc
Ui.surface(Engine.const([]), {
	label: "Card background",
	pacing: Engine.const(OnDemand),   # the default
	shader: Engine.const(Shaders({ composite: Stage(grain), params: [{ name: "amount", value: Value(0.08) }] })),
})
```

An on-demand surface draws a new frame when its scene, look, shaders, params, appearance, backing scale, or size change, or when a native source it reads says it changed, as it does without shaders. Each such frame runs the stages once. `f.frame` counts frames drawn, `f.dt` is seconds since the previous frame (`0.0` on frame 0, clamped `>= 0.0`), and `f.time` is seconds since the shaders started, so a stage reading `f.time` shows the moment it was last drawn. A warp feeds back one step per frame drawn.

`ShaderStatus.Fallback` then means one thing: this Mac, or this run, has no Metal renderer.

Windows has this as `clock: Static`, the default of `Ui.shader_view` (`platform/Ui.roc:2473-2475` in `roc-native-windows`), with `Animated` as the opt-in. Here pacing is already a prop of the surface, so no second switch is added.

## Host work

`updateRenderer` in `host/drawing/Drawing.swift` gives a surface the Metal renderer in one more case: it is `OnDemand`, in a window, not hidden, `shaders.wanted` is true, and `SurfaceRenderer.usesMetal` is true. An on-demand surface without shaders stays with Core Graphics, the reference renderer, so nothing changes its pixels.

- Drawing and transaction sync: A due frame renders in `produceIfDue()` during AppKit's display pass (`updateLayer()`), on `@MainActor`, using the same `MetalSurface` path a tick uses. For on-demand surfaces, `CAMetalLayer.presentsWithTransaction` is enabled during layout/resize transactions (calling `commands.waitUntilScheduled()` before `present` on transaction frames only, so display-paced 120 Hz frames never stall on `waitUntilScheduled()`), preventing stretched old frames on resize.
- No CPU spin when skipped: If `produceIfDue()` skips a frame because `inFlight >= MetalSurface.maxInFlight`, `awaiting >= MetalSurface.maxAwaiting`, or `nextDrawable()` returns `nil`, `due` stays `true` without synchronously setting `needsDisplay = true` inside `updateLayer()` (which would spin AppKit's display loop). Instead, `MetalSurface`'s completion/presented handler on `@MainActor` (or a single coalesced `DispatchQueue.main.async` retry when `nextDrawable()` was nil) sets `needsDisplay = true` once if `due && !ticking && window != nil && !isHiddenOrHasHiddenAncestor`.
- Repaints and zero-size guards: An expose or key-window change displays the layer's existing drawable without running any stage, so a repaint never fades a warp trail twice. Zero-sized (`bounds.width < 1 || bounds.height < 1`), hidden, or unmounted surfaces release their `MetalSurface` textures immediately and allocate nothing, keeping `due = true` if inputs changed while hidden so `viewDidUnhide()` / `viewDidMoveToWindow()` draws on show.
- Status: `updateShaders` no longer reports `fallback` for an on-demand surface when Metal is present.

No Roc runs anywhere new, and a frame never calls the engine. No class or symbol is new in `host/interfaces.json` (`presentsWithTransaction` and `waitUntilScheduled` are Objective-C selectors on `CAMetalLayer` and `MTLCommandBuffer`).

## Modelling

*Quint.* `models/surface_frames.qnt` (`module surface_frames_rules`, `const` bounds, `step = any { nondet ... }` without `lastAction`, `allInvariants`) models renderer selection, due frames, texture storage, and frames in flight. State: two surfaces, each with window state (shown, hidden, gone), pacing (`Display`, `OnDemand`), shaders (none, running, failed), renderer (Core Graphics, Metal), `due`, `texturesHeld`, `inFlight`, and global `metalPresent`. Actions: `setPacing`, `setShader`, `sceneChanged`, `displayPass`, `displayTick`, `framePosted`, `frameCompleted`, `hide`, `show`, `resize`, and `leaveWindow`. Invariants:

- a shown surface with running shaders uses Metal in either pacing whenever `metalPresent` holds, and Core Graphics with `fallback` otherwise;
- an `OnDemand` surface is never on the display clock, and a hidden or unmounted surface draws nothing;
- a `due` frame stays `due` until drawn: neither pacing switches nor skipped frames drop it;
- textures are held iff the surface is shown with Metal, and no frame draws into released textures;
- at most `MAX_IN_FLIGHT = 2` frames are in flight per surface;
- a `displayPass` with `due == false` runs no stage.

Witness runs: `displayToOnDemandWithDueFrameTest`, `resizeShadedOnDemandSurfaceTest`, `hideWhileFrameInFlightTest`, and `paramChangeWhileHiddenThenShowTest`. `host/tests/SurfaceFramesModelTests.swift` replays generated traces against the real renderer selection and due-frame bookkeeping with a stub Metal device, restates all four witnesses as test cases, and runs a seeded walk.

Metal invokes `addCompletedHandler` off `@MainActor` (`host/drawing/SurfaceMetal.swift`), so captures validate the model (`ROC_HOST_OBSERVE=lossless`):
1. `@MainActor` records `setPacing`, `setShader`, `sceneChanged`, `displayPass`, `displayTick`, `frameCompleted`, `hide`, `show`, `resize`, and `leaveWindow`. Metal's handler thread records `framePosted` before hopping.
2. The completed handler splits into `framePosted` (Metal thread) and `frameCompleted` (`@MainActor`, decrementing `inFlight`). `observatory/13` records `gpuPosted` at the same hook for `models/frame_records.qnt`; each model uses its own event stream.
3. `const` bounds include `SURFACES = 2` and `MAX_IN_FLIGHT = 2`, and the model defines `restore` and `matches`.
4. Captures come from `tests/apps/surface` Metal specs, `examples/starter`'s `shaders.scm` (on Metal Macs), and a threaded `host/tests/` case driving the completion handler from a second queue against the stub device.

*roc-star.* No Roc code changes beyond doc comments in `platform/Ui.roc`; `tests/star/surface/` already covers the shader attributes.

## Tests

Under specs, an on-demand frame renders on `(repaint)` at the spec's controlled clock.

- `tests/apps/surface`: `shader-static-metal.scm` tests an `OnDemand` composite shader under `(require-metal) (renderer metal)`, probes a shaded pixel, updates a param, runs `(repaint)` and probes again, and asserts `(expect-surfaces :ticking 0)`. A second spec switches from `Display` to `OnDemand` and probes the preserved shaded picture. Under `(renderer cg)`, the same specs assert `:shader fallback` and unshaded marks.
- `examples/starter` gets a spec pausing playback and asserting `(expect-surfaces :ticking 0)` while probing the preserved shaded visual.

## Documentation

- `docs/ui.adoc`, "Drawing", "Shaders" (reference): update "Where shaders do not run" to only lack of Metal (or `ROC_SURFACE_RENDERER=cg`), and note that an on-demand shaded surface keeps its Metal textures while shown.
- `docs/media.adoc` gains "Stop a shader's clock when nothing moves" (how-to): drive `pacing` from a signal, quoting Music.
- `docs/architecture-media.adoc`, "Drawing surfaces", "Renderers" (explanation): on-demand Metal selection, `presentsWithTransaction` during resize, no-spin retry on skip, Mermaid flowchart of renderer choice, and remove on-demand entries from the Deferred lists.
- Release notes: "A surface paced `OnDemand` now runs its shaders on Metal; before, it drew its marks alone."

## Examples

Music (`examples/starter`) is the home. When paused, its visualizer switches `pacing` to `OnDemand` so the last shaded frame stays visible and only redraws if the user edits a preset or param, consuming zero idle GPU time. `cli/Bundle.roc` regenerates via `blueprint run check -- tool --update`. Music's README gains no section.

## Decisions

- **Keep unshaded `OnDemand` surfaces on Core Graphics**: Moving unshaded on-demand surfaces to Metal remains out of scope because Core Graphics is the spec baseline and unshaded on-demand surfaces already render only when dirty.
- **Sync `presentsWithTransaction` only on on-demand transaction frames**: Enable `waitUntilScheduled()` only for on-demand resize/transaction commits so 120 Hz display-paced surfaces never block `@MainActor`.

## Performance

- **What can grow:** Shaded surfaces, their pixels and input changes a second. A still picture must cost no frames, ticks or turns.
- **Record:** `shader-static-metal.scm`, Music's paused spec, and a scenario in `bench/app` with 1, 16 and 64 still shaded surfaces and one that changes.
- **Expected cost:** One frame for each surface for each change to it, and none for a change elsewhere. `(expect-surfaces :ticking 0)` is the bound. Textures are held only for shown surfaces. A skipped frame is retried once, on a completion.
- **Look for:** A retry that asks for display again at once and spins. Every surface marked due by an unrelated turn. Stages run again for an expose.
- **Queries:** `frames`, `syncs`, `summary` and `resources`. `surface_frames` records on-demand frames too with this change: a `pacing` column says which, `tick_id` is null for them, and `frames` reports each kind by itself. An exposed surface that draws its old picture adds no row.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `host/drawing/Drawing.swift` and `host/drawing/SurfaceMetal.swift` enable Metal for shown `OnDemand` surfaces with `shaders.wanted`, synchronize resize transactions with `presentsWithTransaction`, release textures when hidden/unmounted/zero-sized, and retry skipped on-demand frames from completion handlers without CPU spin.
- [ ] `updateShaders` no longer emits `fallback` for `OnDemand` surfaces when Metal is active, and `f.dt >= 0` / `f.frame` advance accurately across `Display`/`OnDemand` switches.
- [ ] `models/surface_frames.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 4 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/SurfaceFramesModelTests.swift` and `blueprint run check -- models` capture validation pass.
- [ ] `tests/apps/surface` (`shader-static-metal.scm`, `Display` -> `OnDemand`, `cg` fallback) and `examples/starter` paused-visualizer specs pass (`cli/Bundle.roc` regenerated).
- [ ] A capture has a `surface_frames` row for each on-demand frame, and the scenario of `bench/app` has one for each change and none for a still surface.
- [ ] `docs/ui.adoc`, `docs/media.adoc`, `docs/architecture-media.adoc`, and release notes are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `docs/ui.adoc` ("Shader views", "Animate a shader"), `docs/architecture.adoc` ("Images, shaders and playback"), `platform/Ui.roc:2473-2475` in `roc-native-windows`.
- https://developer.apple.com/documentation/quartzcore/cametallayer/presentswithtransaction
- https://developer.apple.com/documentation/metal/mtlcommandbuffer/waituntilscheduled()
