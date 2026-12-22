---
title: Give a shader's frame the pointer, the appearance and the backing scale
area: media
kind: feature
size: S
depends_on: ["Move about, gallery, player and visualizer to tests/apps as fixtures", "Give each element kind one file for its view, attributes and events"]
needs_roc_signals_release: no
touches: [host/drawing/SurfaceShaders.swift, host/drawing/Drawing.swift, host/window/Hover.swift, host/window/WindowHost.swift, host/elements/DrawingSurfaceKind.swift, host/driver/Spec.swift, host/driver/Script.swift, host/tests/, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/specs.adoc, docs/releases/, tests/apps/surface, examples/starter, cli/Bundle.roc]
---

A shader can light the spot under the pointer, switch its palette in dark mode and keep a one-point line one point wide on any display. Today a stage's `Frame` has the pixel, the surface's size, the time and the audio levels, and nothing else (`ShaderSource.header` in `host/drawing/SurfaceShaders.swift`). An app can't supply the missing facts as params either: it would need a turn of the engine for every pointer move, and a stage shouldn't depend on a media-query signal to read dark mode. Windows' shader views have `mouse_x`, `mouse_y`, `mouse_down`, `scale` and `dark`.

## Proposed API

Four new members of `Frame`, read as the others are:

| Field | Value |
| --- | --- |
| `f.pointer` | where the pointer is, `0` to `1` across and down from the surface's top-left corner, as `f.uv` counts; `(-1.0, -1.0)` when it is not over the surface |
| `f.pointer_down` | `1.0` while the primary button is held with the pointer over the surface, otherwise `0.0` |
| `f.dark` | `1.0` when the surface draws in a dark appearance, otherwise `0.0` |
| `f.scale` | pixels per point: `2.0` on a Retina display, `1.0` on a standard one (`>= 1.0`) |

```roc
spot =
	\\float4 composite(Frame f, Params p) {
	\\    float4 c = sample(f, f.uv);
	\\    float near = smoothstep(120.0 * f.scale, 0.0, distance(f.pixel, f.pointer * f.size));
	\\    float3 tint = mix(float3(0.0), float3(1.0), f.dark);
	\\    return opaque(c.rgb + tint * 0.2 * near * (1.0 + f.pointer_down));
	\\}
```

Windows makes the pointer an opt-in prop, `pointer_uniforms: Enabled`, and its fields are separate scalars a shader declares (`platform/Ui.roc:2475` in `roc-native-windows`). Here there is no switch: reading the pointer's position once a frame costs nothing and delivers no event, and `Frame` is one struct the host defines, so the fields are always present.

## Host work

`RocUniforms` and `Frame` in the generated shader header gain the four values (`ShaderSource.header` and `ShaderSource.entry` in `host/drawing/SurfaceShaders.swift`), filled on the `@MainActor` main thread when a frame's uniforms are built:

- Struct alignment and size: `RocUniforms` holds 12 floats (48 bytes) today, ending on an 8-byte boundary. Appending `float2 pointer` (8-byte aligned at offset 48), `float pointer_down` (offset 56), `float dark` (offset 60), `float scale` (offset 64), and 4 bytes of tail padding (`float _pad0`) brings `RocUniforms` to 18 `Float`s (72 bytes), matching Metal's 8-byte struct alignment. `ShaderFrame.uniforms` passes all 18 `Float`s so `setFragmentBytes` never under-sizes the buffer.
- Pointer and bounds checks: The pointer comes from `window.mouseLocationOutsideOfEventStream`, converted into the `DrawingSurface` view and divided by its flipped bounds (`0.0...1.0`). When `window == nil`, `isHiddenOrHasHiddenAncestor`, `bounds.width <= 0`, `bounds.height <= 0`, the window is not the top window under the pointer, the hit-test finds an obscuring sibling view, or the converted point falls outside `[0, bounds.width] x [0, bounds.height]`, `f.pointer` is `(-1.0, -1.0)` and `f.pointer_down` is `0.0` (never dividing by zero or emitting `NaN`/`Inf`). Finite inside coordinates are clamped to `[0.0, 1.0]`. `f.pointer_down` is `1.0` when `NSEvent.pressedMouseButtons & 1 != 0` and `f.pointer` is inside the surface.
- Appearance and scale: `f.dark` reads `effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua`, matching how `Adaptive` colours resolve. `Settings.current.appearance` overrides it (which Developer ID bundles without `RocDevelopmentVariables` ignore). `f.scale` is `max(1.0, drawingScale)` (fixed at `2.0` under specs).

A frame reads the pointer only when it is drawn. A display-paced surface follows it at every refresh without a turn of the engine. An on-demand surface (once on-demand shaders land) shows where the pointer was at its last drawn frame; an app that wants an on-demand surface to follow the pointer switches pacing to `Display` while the pointer is inside, or listens for pointer events and sets a param.

A change of appearance (`viewDidChangeEffectiveAppearance`) or backing scale (`viewDidChangeBackingProperties`) already marks a new frame due (`docs/architecture-media.adoc`, "Frames"), so `f.dark` and `f.scale` are never stale.

Under a spec the pointer is the `WindowHost`'s simulated pointer (`Host.pointer(at:)` in `host/window/Hover.swift`) and simulated primary button state, never the real mouse. No AppKit class or symbol is new in `host/interfaces.json`.

## Modelling

*Quint.* This issue adds no state machine. The four values are read on `@MainActor` when a frame's uniforms are filled, and nothing is stored between frames or shared with another thread, so there is no interleaving to model.

*roc-star.* This issue changes no Roc: `Frame` is declared in the MSL header the host generates, and `platform/Ui.roc` is untouched. It adds no suite.

## Tests

A spec's pointer is the driven one and its scale is fixed at 2, so each value is set by a step and read back with a probe, on Metal only (`(require-metal) (renderer metal)`).

- A stage that returns `opaque(float3(f.pointer, f.pointer_down))`: `(move X Y)` then `(frame)` and a probe of the red and green channels; `(leave)` and a probe expecting neither (`f.pointer == (-1, -1)` clamped by `opaque` / `saturate` to `0.0`).
- A held primary button test: if pointer events have landed, `(pointer-down …)` holds it; otherwise this issue adds `(hold-button primary)` and `(release-button primary)` in `host/driver/Script.swift`, `host/driver/Spec.swift`, `cli/Spec.roc`, and `scripts/src/Spec.roc`.
- A stage returning `opaque(float3(f.dark))`, probed under `(appearance dark)` and `(appearance light)` setup steps (setting the same appearance override `Settings.current` uses).
- A stage returning `opaque(float3(f.scale / 4.0))`, probed at 50%.
- A host unit test in `host/tests/` verifies the 72-byte `RocUniforms` layout against Metal compilation and checks zero-size / out-of-bounds clamping (`(-1, -1)` and `0` without `NaN`).

These stages are contrived, so they go in the surface fixture, `tests/apps/surface`, and never on a screen of an example.

## Documentation

- `docs/ui.adoc`, "Drawing", "Shaders" (reference): four rows in the `Frame` table, with the off-surface value `(-1.0, -1.0)` of `f.pointer`, and a note on when an on-demand surface sees the pointer move.
- `docs/media.adoc` gains "Make a shader follow the pointer" (how-to): read `f.pointer` in a stage and handle the pointer being off the surface. Its code is Music's `Ripple Pool` preset, and it links to the reference.
- `docs/architecture-media.adoc`, "Drawing surfaces", "Surface shaders", Inputs (explanation): where each uniform is read, the 72-byte `RocUniforms` layout, and that none costs a turn of the engine.
- `docs/specs.adoc`, "Setup" (reference): `(appearance dark)`, `(appearance light)`, and button hold/release steps if added here.
- Release notes: "A shader's `Frame` has `pointer`, `pointer_down`, `dark` and `scale`."

## Examples

Music (`examples/starter`) is the home. Two of its built-in presets gain a pointer response: `Ripple Pool` starts its ripples where the pointer is (falling back to `(0.5, 0.5)` when `f.pointer.x < 0.0`), and `Liquid Drift` pulls toward it while `f.pointer_down > 0.5`. Presets that draw one-pixel lines use `f.scale`, so they look alike on a standard display and a Retina one. No screen is added for this, and the change reaches `init` through `cli/Bundle.roc` (`blueprint run check -- tool --update`).

What a reader learns from the new code: a shader can answer the pointer with no event, no handler and no turn of the app, because the host fills the value into each frame. The comments in `Ripple Pool` say what `f.pointer` holds when the pointer is off the surface and how the preset falls back to its centre.

Music's README gains no section: the walkthrough is the how-to in the manual.

## Decisions

- **`f.pointer_down` tracks only presses over the surface**: `f.pointer_down` is `1.0` only while the primary button is held and `f.pointer` is over the surface (`0 <= x, y <= 1`). It takes no capture state, which matches what hover highlights need.
- **Keep `RocUniforms` 8-byte aligned at 72 bytes**: Include explicit 4-byte tail padding after `scale` (`18` `Float`s total) so Swift's `setFragmentBytes` buffer size always matches Metal's struct stride.

## Performance

- **What can grow:** Shaded surfaces, frames a second and views in the window. Moving the pointer must add no turns or commands.
- **Record:** The `Frame` specs of `tests/apps/surface`, Music's `Ripple Pool`, and a scenario in `bench/app` with 1, 16 and 64 shaded surfaces among many views.
- **Expected cost:** Zero turns, commands and allocations of Roc from the four values. Each frame reads them in constant time and sends 72 bytes of uniforms. An on-demand surface draws no extra frame.
- **Look for:** A window lookup and a hit test through the view tree for every surface on every tick. The appearance resolved anew each frame where its change already marks the surface due.
- **Queries:** `frames` (`draw_ns`), `turns` and `compare` with the same scene before the change.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `RocUniforms` and `Frame` in `host/drawing/SurfaceShaders.swift` expose `pointer`, `pointer_down`, `dark`, and `scale` with 72-byte Metal alignment (`18` `Float`s), and `ShaderFrame` populates them on `@MainActor` from the view's bounds, `effectiveAppearance`/`Settings.current`, and `drawingScale`.
- [ ] Zero-size views, unmounted/hidden views, obscured surfaces, and off-surface pointer positions yield `pointer = (-1.0, -1.0)` and `pointer_down = 0.0` without `NaN`, `Inf`, or division by zero; inside coordinates clamp to `[0.0, 1.0]`.
- [ ] `host/tests/` verifies the 72-byte `RocUniforms` struct layout against Metal compilation and boundary clamping; `tests/apps/surface` Metal specs verify `f.pointer`, `f.pointer_down`, `(appearance dark)`/`(appearance light)`, and `f.scale`.
- [ ] `examples/starter` updates `Ripple Pool`, `Liquid Drift`, and scale-dependent presets, and `cli/Bundle.roc` is regenerated (`blueprint run check -- tool --update`).
- [ ] `docs/ui.adoc`, `docs/media.adoc`, `docs/architecture-media.adoc`, `docs/specs.adoc`, and release notes are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `docs/ui.adoc` ("Shader views", "Animate a shader": `mouse_x`, `mouse_y`, `mouse_down`, `scale`, `dark`), `host/src/shader/motion.rs`, `platform/Ui.roc:2475` in `roc-native-windows`.
- https://developer.apple.com/documentation/appkit/nswindow/mouselocationoutsideofeventstream
- https://developer.apple.com/documentation/appkit/nsevent/pressedmousebuttons
- https://developer.apple.com/documentation/appkit/nsview/effectiveappearance
