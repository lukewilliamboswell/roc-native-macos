---
title: Give a shader's frame the pointer, the appearance and the backing scale
area: media
kind: feature
size: S
depends_on: ["Move about, gallery, player and visualizer to tests/apps as fixtures"]
needs_roc_signals_release: no
touches: [host/SurfaceShaders.swift, host/Drawing.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/specs.adoc, tests/apps/surface, examples/starter, cli/Bundle.roc]
---

A shader can light the spot under the pointer, switch its palette in dark mode and keep a one-point line one point wide on any display. Today a stage's `Frame` has the pixel, the surface's size, the time and the audio levels, and nothing else (`host/SurfaceShaders.swift:258-273`). An app can't supply the missing facts as params either: it would need a turn of the engine for every pointer move, and it never hears the appearance change, since the host's media-change subscription never fires (`host/Effects.swift:45-46`). Windows' shader views have `mouse_x`, `mouse_y`, `mouse_down`, `scale` and `dark`.

## Proposed API

Four new members of `Frame`, read as the others are:

| Field | Is |
| --- | --- |
| `f.pointer` | where the pointer is, 0 to 1 across and down from the surface's top-left corner, as `f.uv` counts; `(-1, -1)` when it is not over the surface |
| `f.pointer_down` | 1 while the main button is held with the pointer over the surface, otherwise 0 |
| `f.dark` | 1 when the surface draws in a dark appearance, otherwise 0 |
| `f.scale` | pixels a point: 2 on a Retina display, 1 on a standard one |

```roc
spot =
	\\float4 composite(Frame f, Params p) {
	\\    float4 c = sample(f, f.uv);
	\\    float near = smoothstep(120.0 * f.scale, 0.0, distance(f.pixel, f.pointer * f.size));
	\\    float3 tint = mix(float3(0.0), float3(1.0), f.dark);
	\\    return opaque(c.rgb + tint * 0.2 * near * (1.0 + f.pointer_down));
	\\}
```

Windows makes the pointer an opt-in prop, `pointer_uniforms: Enabled`, and its fields are separate scalars a shader declares (`platform/Ui.roc:2475` there). Here there is no switch: reading the pointer's position once a frame costs nothing and delivers no event, and `Frame` is one struct the host defines, so the fields are always present.

## Host work

`RocUniforms` and `Frame` in the generated header gain the four values (`host/SurfaceShaders.swift:239-273`), filled where a frame's other uniforms are, on the main thread at the frame's time:

- The pointer is `NSWindow.mouseLocationOutsideOfEventStream`, converted to the view and divided by its bounds. It is outside when the window isn't the one under the pointer or the point falls outside the bounds. The button is `NSEvent.pressedMouseButtons`' first bit.
- `dark` comes from the view's `effectiveAppearance`, matched against `darkAqua`, which is what an `Adaptive` colour already follows. `ROC_APPEARANCE` overrides it as it does every colour.
- `scale` is the surface's drawing scale, which a spec fixes at 2.

A frame reads the pointer only when it is drawn. A display-paced surface follows it at every refresh without a turn of the engine. An on-demand surface shows where the pointer was at its last frame; an app that wants an on-demand surface to follow the pointer paces it by the display while the pointer is inside, or listens for pointer events and sets a param.

A change of appearance or backing scale already makes a new frame due (`docs/architecture.adoc`, "Frames"), so `f.dark` and `f.scale` are never stale.

Under a spec the pointer is the driven pointer (`Host.pointer(at:)`, `host/Hover.swift:45`), never the real mouse. No class or symbol should be new.

## Modelling

*Quint.* This issue adds no state machine. The four values are read on the main thread when a frame's uniforms are filled, and nothing is stored between frames or shared with another thread, so there is no interleaving to model.

*roc-star.* This issue changes no Roc: `Frame` is declared in the header the host generates, and `platform/Ui.roc` is untouched. It adds no suite.

## Tests

A spec's pointer is the driven one and its scale is fixed at 2, so each value is set by a step and read back with a probe, on Metal only (`(require-metal) (renderer metal)`).

- A stage that returns `opaque(float3(f.pointer, f.pointer_down))`: `(move X Y)` then `(frame)` and a probe of the red and green channels; `(leave)` and a probe expecting neither.
- The pointer-down bit needs a held button. If "Deliver pointer events on a drawing surface" has landed, its `(pointer-down …)` step holds it; otherwise this issue adds `(hold-button primary)` and `(release-button primary)`.
- A stage returning `opaque(float3(f.dark))`, probed in both appearances. A spec has no way to choose one today, so the setup gains `(appearance dark)` and `(appearance light)`. They set the one setting `ROC_APPEARANCE` sets, and no variable is added.
- A stage returning `opaque(float3(f.scale / 4.0))`, probed at 50%.

These stages are contrived, so they go in the surface fixture, `tests/apps/surface`, and never on a screen of an example.

## Documentation

- `docs/ui.adoc`, "Drawing", "Shaders" (reference): four rows in the frame table, with the off-surface value of `f.pointer`, and a paragraph on when an on-demand surface sees the pointer move.
- `docs/media.adoc` gains "Make a shader follow the pointer" (how-to): read `f.pointer` in a stage and handle the pointer being off the surface. Its code is Music's `Ripple Pool` preset, and it links to the reference.
- `docs/architecture-media.adoc`, "Drawing surfaces", "Surface shaders", Inputs (explanation): where each value is read and that none costs a turn of the engine.
- `docs/specs.adoc`, "Setup" (reference): `(appearance dark)` and `(appearance light)`.
- Release notes: "A shader's `Frame` has `pointer`, `pointer_down`, `dark` and `scale`."

## Examples

Music (`examples/starter`) is the home. Two of its built-in presets gain a pointer response: `Ripple Pool` starts its ripples where the pointer is, and `Liquid Drift` pulls toward it while the button is held. Presets that draw one-pixel lines use `f.scale`, so they look alike on a standard display and a Retina one. No screen is added for this, and the change reaches `init` through the regenerated `cli/Bundle.roc`.

What a reader learns from the new code: a shader can answer the pointer with no event, no handler and no turn of the app, because the host fills the value into each frame. The comments in `Ripple Pool` say what `f.pointer` holds when the pointer is off the surface and how the preset falls back to its centre.

Music's README gains no section: the walkthrough is the how-to in the manual.

## Open questions

- Should `f.pointer_down` report presses that began outside the surface? Recommendation: no; it is 1 only while the pointer is over the surface, which is what a hover highlight wants and needs no capture state.

## References

- Windows precedent: `docs/ui.adoc` ("Shader views", "Animate a shader": `mouse_x`, `mouse_y`, `mouse_down`, `scale`, `dark`), `host/src/shader/motion.rs` in roc-native-windows.
- https://developer.apple.com/documentation/appkit/nswindow/mouselocationoutsideofeventstream
- https://developer.apple.com/documentation/appkit/nsevent/pressedmousebuttons
- https://developer.apple.com/documentation/appkit/nsview/effectiveappearance
