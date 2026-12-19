---
title: Run a surface's shaders when it is paced on demand
area: media
kind: feature
size: M
depends_on: [Replace Bool and Some/None in Audio and Ui.Shader with named tags, "Move about, gallery, player and visualizer to tests/apps as fixtures", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models]
needs_roc_signals_release: no
touches: [host/Drawing.swift, host/SurfaceMetal.swift, host/SurfaceShaders.swift, host/tests/, models/surface_frames.qnt, platform/Ui.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, tests/apps/surface, examples/starter, cli/Bundle.roc]
---

An app can use a shader for a picture that doesn't move, such as a gradient or a grain over a card, and pay for it only when its inputs change. It can also pause an animated shader and keep the frame it stopped on. Today shaders run only on a display-paced surface: `updateRenderer` gives a surface Metal only while it is on the frame clock (`host/Drawing.swift:963-964`), and an on-demand surface with shaders reports `Fallback` and draws its marks alone (`host/Drawing.swift:876`, `docs/ui.adoc:395-399`). So static artwork has to ask for `pacing: Display` and is drawn again at every refresh, 60 to 120 times a second, and switching to `OnDemand` to pause drops the shader's picture.

## Proposed API

No type changes. `shader` works with either pacing:

```roc
Ui.surface(Engine.const([]), {
	label: "Card background",
	pacing: Engine.const(OnDemand),   # the default
	shader: Engine.const(Shaders({ composite: Stage(grain), params: [{ name: "amount", value: Value(0.08) }] })),
})
```

An on-demand surface draws a new frame when its scene, look, shaders, params or size change, or when a native source it reads says it changed, as it does without shaders. Each such frame runs the stages once. `f.frame` counts the frames drawn, `f.dt` is the time since the last one, and `f.time` is the time since the shaders started, so a stage that reads `f.time` shows the moment it was last drawn. A warp still feeds back, one step per frame drawn.

`ShaderStatus.Fallback` then means one thing: this Mac, or this run, has no Metal renderer.

Windows has this as `clock: Static`, the default of `Ui.shader_view` (`platform/Ui.roc:2473-2475` there), with `Animated` as the opt-in. Here pacing is already a prop of the surface, so no second switch is added.

## Host work

`updateRenderer` gives a surface the Metal renderer in one more case: it is on demand, in a window, not hidden, wants shaders, and Metal is chosen and present. An on-demand surface without shaders stays with Core Graphics, the reference renderer, so nothing else changes its pixels.

- *Drawing.* A due frame is produced where on-demand frames are produced now (`produceIfDue`, `host/Drawing.swift:649`), on the main thread in AppKit's display pass, and rendered through the same `MetalSurface` path a tick uses. The layer presents with the transaction (`CAMetalLayer.presentsWithTransaction`), so a resize shows the new frame with the new size and never a stretched old one.
- *Repaints.* An expose or a change of key window shows the layer's contents again and runs no stage, as a repaint never fades a trail twice.
- *Storage.* The textures are kept while the surface is shown and released when it is hidden or leaves its window. They are the ones a display-paced surface holds while it ticks: the frame, the `screen` texture when there is a composite, and the multisampled target the scene is drawn into, all at the backing resolution (`docs/architecture.adoc`, "Trails and their storage").
- *Limits.* The two-frames-in-flight skip and the GPU watchdog path apply unchanged (`docs/architecture.adoc`, "Surface shaders", Limits). A skipped on-demand frame stays due and is drawn at the next display pass.
- *Status.* `updateShaders` no longer reports `fallback` for an on-demand surface that has Metal.

No Roc runs anywhere new, and the frame still never calls the engine. No class or symbol should be new beyond the one `CAMetalLayer` property, which is an Objective-C message.

## Modelling

*Quint.* `models/surface_frames.qnt` models which renderer draws a surface and when, which has no model today. Its state is two surfaces, each with its window state (shown, hidden, gone), pacing (`Display`, `OnDemand`), shaders (none, running, failed), renderer (Core Graphics, Metal), whether a frame is due, whether its textures are held, and the frames in flight on the GPU; and whether Metal is present. The actions carry the host's names: `setPacing`, `setShader`, `sceneChanged`, `displayPass`, `displayTick`, `framePosted`, `frameCompleted`, `hide`, `show`, `resize` and `leaveWindow`. The invariants:

- a shown surface with running shaders is drawn by Metal in either pacing whenever Metal is present, and by Core Graphics with a `fallback` report otherwise;
- an on-demand surface is never on the display clock, and a hidden one draws nothing;
- a frame that is due stays due until it is drawn: neither a change of pacing nor a skipped frame loses it;
- textures are held exactly while the surface is shown and has the Metal renderer, and no frame draws into textures that were released;
- never more than two frames of a surface are in flight;
- a repaint with nothing due runs no stage.

Witness runs to keep: `Display` to `OnDemand` with a frame due, a resize of a shaded on-demand surface, a hide while a frame is in flight, and a param change on a hidden surface followed by `show`. `host/tests/SurfaceFramesModelTests.swift` replays the traces the model generates against the real renderer choice and due-frame bookkeeping, with a stub in place of the Metal device, restates each witness as a case of the same name, and runs a seeded walk.

Metal calls a frame's completed handler on a thread of its own (`host/SurfaceMetal.swift:666-675`), so the model is also validated from real runs:

1. The main thread records `setPacing`, `setShader`, `sceneChanged`, `displayPass`, `displayTick`, `frameCompleted`, `hide`, `show`, `resize` and `leaveWindow`. Metal's handler thread records `framePosted` before it hops. The arguments are the surface's number, the frame's number, a Bool for a pass or a tick that drew, and a Bool for a frame the GPU failed.
2. The completed handler is the one crossing, split into `framePosted` on Metal's thread and `frameCompleted` on the main thread, where the count in flight falls. Metal's handler threads may wait under `lossless`. "Record surface frames and audio/visual timing in a capture" records `gpuPosted` at the same place for `models/frame_records.qnt`, and each model gets its own row.
3. The rules take the number of surfaces and the two frames in flight (`MetalSurface.maxInFlight`, `host/SurfaceMetal.swift:615`) as constants, and the model defines `restore` and `matches`.
4. Captures come from the Metal specs of the surface fixture, `tests/apps/surface`, and from Music's `shaders.scm`, on a Mac with a Metal device. On a Mac without one, a threaded case in `host/tests/` calls the handler from a second thread against the stub device.

*roc-star.* This issue changes no Roc beyond a doc comment: the types and the wire text are those "Replace Bool and Some/None in Audio and Ui.Shader with named tags" settles, which `tests/star/surface` already covers. It adds no suite.

## Tests

Under a spec an on-demand frame is drawn at the next repaint, so the existing `(repaint)` step drives it and no `(frame)` is needed. The frame's time is the spec's controlled clock. The stages are contrived, so the specs are in the surface fixture, `tests/apps/surface`. Music gets one spec that pauses the song and expects `(expect-surfaces :ticking 0)` with the shaded picture still probed.

- `shader-static-metal.scm`: an on-demand surface with a composite, `(require-metal) (renderer metal)`, a probe of the shaded pixel, a param change followed by `(repaint)` and a second probe, and `(expect-surfaces :ticking 0)` to prove nothing is on the clock.
- A spec that switches a running shader from `Display` to `OnDemand` and probes that the picture is still the shaded one.
- The same specs under `(renderer cg)` expect `:shader fallback` and the marks alone.

## Documentation

- `docs/ui.adoc`, "Drawing", "Shaders" (reference): "Where shaders do not run" shrinks to the case of no Metal, and gains what an on-demand shaded surface costs: its textures for as long as it is shown.
- `docs/media.adoc` gains "Stop a shader's clock when nothing moves" (how-to): make the pacing a signal and switch it with the state that drives the motion. Its code is Music's, and it links to the reference.
- `docs/architecture-media.adoc`, "Drawing surfaces", "Renderers" (explanation): the new case in the renderer's choice and presenting with the transaction, with a Mermaid flowchart of the choice from pacing, shaders and whether Metal is present. The two Deferred lists (`:486-494`, `:593-597`) lose their on-demand entries.
- Release notes: "A surface paced `OnDemand` now runs its shaders on Metal; before, it drew its marks alone."

## Examples

Music (`examples/starter`) is the home. When the song is paused its visuals switch to `OnDemand`: the shaded picture stays on screen and redraws only when the person edits a preset or moves a param in the editor. A paused player with its visuals showing then uses no GPU time, where today it must either keep drawing sixty frames a second or fall back to its marks alone. The change reaches `init` through the regenerated `cli/Bundle.roc`.

What a reader learns from the new code: pacing is a signal like any other prop, derived here from whether the song plays, and a picture that isn't moving should cost nothing. The comment on the pacing says what to derive it from in an app whose motion has another cause.

Music's README gains no section: the walkthrough is the how-to in the manual.

## Open questions

- Should every on-demand surface move to Metal, shaders or not? `docs/architecture.adoc:488` lists it as deferred. Recommendation: not here. Core Graphics is what every spec compares against, and an unshaded on-demand surface has no cost problem to solve.

## References

- Windows precedent: `docs/ui.adoc` ("Shader views", "Animate a shader"), `docs/architecture.adoc` ("Images, shaders and playback": a static view is drawn once and read back) in roc-native-windows.
- https://developer.apple.com/documentation/quartzcore/cametallayer/presentswithtransaction
- https://developer.apple.com/documentation/metal/mtlcommandbuffer/waituntilscheduled()
