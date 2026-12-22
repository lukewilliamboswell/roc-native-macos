---
title: Compose a surface from layers that each have a view transform
area: pure-roc
kind: feature
size: L
depends_on: ["Draw text on a drawing surface", "Report which mark of a surface the pointer is over", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/drawing/Drawing.swift, host/drawing/SurfaceLayers.swift, host/drawing/SurfaceMetal.swift, host/elements/SurfaceKind.swift, host/driver/Dump.swift, models/surface_layers.qnt, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/specs.adoc, docs/conventions.adoc, docs/search-config.tsv, tests/star/ui, host/tests/SurfaceLayersModelTests.swift, tests/apps/surface, models/README.md]
---

An app can move a crosshair over a chart without touching the chart, and pan or zoom a drawing by sending six numbers a frame. Previously a surface had one scene, sent whole as one text attribute (`platform/Ui.roc:968-992`), and the host parsed all of it on every change (`host/drawing/Drawing.swift`). "Send a surface only the marks that changed" ends that for a changed mark. A move of the whole drawing still changes every mark. Because a scene number is a constant or a native source's value (`platform/Ui.roc:824-828`), moving what was drawn meant rebuilding and resending the entire scene. `roc-native-windows` keeps layers in its host and transforms them there (`roc-native-windows/platform/Canvas.roc:31-53`, `roc-native-windows/host/crates/host-scene/src/viewport.rs`).

## Proposed API

```roc
## `x' = a x + c y + tx`, `y' = b x + d y + ty`, as the `Matrix` mark.
Transform : { a : F64, b : F64, c : F64, d : F64, tx : F64, ty : F64 }

## What a layer's coordinates are: the surface's `space`, under the
## layer's `view` (`InScene`), or points from the surface's top-left
## corner, whatever the `space` and the `view` (`OnSurface`). A crosshair,
## a scale bar and a selection rectangle are `OnSurface`.
LayerSpace : [InScene, OnSurface]

## Validated layer key: 1 to 32 bytes of lowercase ASCII letters, digits,
## and `-`. Validated at the door in `Ui.layered_surface`.
LayerKey :: Str.{
	from_str : Str -> Try(LayerKey, [InvalidLayerKey])
	from_quote : Str -> Try(LayerKey, [BadQuotedBytes(Str)])
	to_str : LayerKey -> Str
	to_inspect : LayerKey -> Str
	is_eq : _
	to_hash : _
}

## One layer of a surface. `key` names it: lowercase letters, digits and
`-`, at most 32 bytes, unique in the surface. A change to `scene`
## redraws this layer alone. A change to `view` moves it without a new
## scene.
Layer(ctx) := {
	key : Str,
	scene : Signal(ctx, List(Mark)),
	view : Signal(ctx, Transform) ?? Engine.const(Ui.identity),
	visibility : Signal(ctx, [Shown, Hidden]) ?? Engine.const(Shown),
	space : LayerSpace ?? InScene,
}

## A drawing surface of up to 16 layers, drawn first to last.
layered_surface : List(Layer(ctx)), SurfaceProps(ctx) -> Elem(ctx)
```

```roc
Ui.layered_surface(
	[
		{ key: "regions", scene: regions.map(region_marks), view },
		{ key: "labels", scene: places.map(place_marks), view },
		{ key: "crosshair", scene: pointer.map(crosshair_marks), space: OnSurface },
	],
	{
		description: Described({ label: "Sales by region" }),
		input: Interactive({ zone: "map", on_scroll: Handled(pan), on_zoom: Handled(zoom) }),
	},
)
```

`Ui.surface(scene, props)` stays and is a surface of one layer.

Windows puts one `viewport` on the canvas and marks each layer `World` or `Screen` (`roc-native-windows/platform/Primitive.roc:1767-1808`), and its host previews a pan before the app commits it. Here the app owns the view: "Report scroll and pinch gestures on a drawing surface" (`media/07`) delivers one summed gesture per refresh, and the app answers with a new `Transform`. That costs a turn of the engine per frame of a gesture and no scene text. It keeps one source of truth for the view, in Roc, where Windows has to reconcile a preview with a commit.

## Host work

The layers are attributes of the one `ui-surface` element (`host/elements/SurfaceKind.swift`), so no element or view is added per layer:

- `layers`: the keys in paint order, with each key's space (`in-scene` or `on-surface`).
- `scene.KEY`, `view.KEY` and `shown.KEY`, one each per layer. A layer's marks have keys and are sent, kept and redrawn as "Send a surface only the marks that changed" does for one scene, so a changed mark in a layer costs that mark.

`SurfaceKind` routes attributes by prefix; an invalid key, a repeated key, or more than 16 layers is caught in `Ui.layered_surface` (building an error/crash or validated via `LayerKey` + `Dict` O(N) uniqueness check) and enforced as a fatal host error naming the surface. Zero layers is valid and draws background only. Any non-finite `Transform` entry (`NaN` / `Inf`) is a fatal surface error naming the layer.

A new `host/drawing/SurfaceLayers.swift` holds, for each layer, its parsed marks and a cached picture (at most 16 cached pictures total per surface, sized to `min(surfaceBackingSize, 16_384)` pixels per side). The picture's cache key is the layer's scene version, its `view` transform, the surface's size and backing scale, and the effective appearance, since scene colours are AppKit's semantic colours and change with dark mode (`host/drawing/Drawing.swift`). An `OnDemand` frame draws each `Shown` layer whose key changed into its picture and composes the 0..16 pictures in order. A `Hidden` layer drops its cached picture immediately, skips drawing, and exposes no pick groups or accessibility regions.

- A crosshair move redraws the crosshair layer and composes.
- A pan redraws every `InScene` layer as vectors under the new view. No scene is parsed and none is sent. That is main thread work in the number of marks, so it fits layers that the page wrote. A layer with the user's own data is a drawing from a job, whose picture is drawn off the main thread ("Build a large drawing in a worker job"). `Layer.scene` takes both once that has landed.
- A `Display`-paced surface draws every `Shown` layer every frame, as it draws its one scene today (`host/drawing/Drawing.swift`), on either Core Graphics or Metal, and keeps no pictures.

Hit-testing, regions, and transform inversion (`SurfacePick` / `SurfaceLayers`):

- The frame's bound of `Scene.maxPoints` (`65,536` points) counts all `Shown` layers together; `Hidden` layers are still syntax-checked on parse and excluded from the `65,536` draw budget while hidden (changing to `Shown` enforces the combined budget).
- Pick ids (`PickProps.id`) and region keys must be unique across all `Shown` layers of the surface; later layers' pick groups win over earlier ones.
- For an `InScene` layer, pointer hit-testing maps surface coordinates through the inverse of `Space` and the inverse of the layer's `view` `Transform` (`det = a*d - b*c`). When `abs(det) < 1e-12` (a singular or degenerate transform), the layer cannot be inverted cleanly: `SurfacePick` skips hit-testing that layer (never dividing by zero or producing `NaN`/`Inf`), and its accessibility child regions collapse to empty/unmapped. `OnSurface` layers use surface points directly, ignoring `Space` and `view`.

Everything runs on the main thread. No class or symbol is new.

## Modelling

Quint: `models/surface_layers.qnt`.

- State: for each layer, a version of its inputs (scene, view, visibility) and the version its picture was drawn from, or none; a version of the surface's size, scale and appearance; a count of redraws per layer.
- Actions: `sceneChanged(k)`, `viewChanged(k)`, `visibilityChanged(k)`, `resized`, `appearanceChanged`, `frameDrawn`, `layersReplaced`.
- Invariants: after `frameDrawn`, every `Shown` layer's picture was drawn from its current inputs and the current surface version, so no frame composes a stale picture; `frameDrawn` redraws exactly the layers whose key changed since their picture; a `Hidden` layer has no picture; total cached pictures never exceed `16`.
- Witnesses: `oneLayerRedrawnTest`, where `sceneChanged("crosshair")` then `frameDrawn` adds one redraw, to that layer only; and `appearanceRedrawsAllTest`, where `appearanceChanged` then `frameDrawn` redraws all shown layers.
- The model's `step` calls each action directly inside `any { … }`, with `nondet` names equal to the action's parameter names. It keeps no `lastAction`.
- Replay only: every transition is on the main thread. A layer's picture is drawn in the view's `draw`, and a display-paced surface, which keeps no pictures, is driven by a display link on the main run loop (`host/drawing/Drawing.swift`).
- The host test is `host/tests/SurfaceLayersModelTests.swift`. It replays the traces the model generates against `SurfaceLayers`, restates the two witnesses as cases of the same names, and runs a seeded walk, comparing redraw counts at each step. A spec reads the same counts from `expect-dump`.

roc-star: `tests/star/ui/correctness.roc` gains the layer encoder: for generated lists of layers (`0..16`), the `layers` attribute lists every key once in order; `LayerKey.from_str` and `LayerKey.from_quote` reject empty strings, `> 32` bytes, uppercase, spaces, and non-`[a-z0-9-]` bytes (`to_inspect` formats a concise readable summary); duplicate keys and `> 16` layers are caught by `Ui.layered_surface` in O(N) via `Dict` before any attribute is written. `perf.roc` adds a workload that encodes a `Transform` change for a surface whose scenes hold n marks (`64` to `65,536`), with `max_growth: Constant`: the cost of a pan in Roc must not depend on the size of the scenes.

## Tests

- A two-layer screen of `tests/apps/surface`: changing the second layer's scene leaves the first layer's redraw count unchanged.
- Changing a layer's `view` to a translation moves a probed pixel and its pick group by that many points (`SurfacePick` transform inversion verified by `(pointer-move ...)`).
- An `OnSurface` layer over a `Fit` space: its marks stay at the same points when the window resizes.
- Hiding a layer removes its pixels, its cached picture, its pick groups, and its accessibility regions.
- Seventeen layers or a duplicate/invalid key expects the fatal error.
- Singular `view` transform (`det == 0`) draws/picks cleanly without crashing or producing `NaN`.
- The same frame from both renderers for a display-paced, two-layer surface.
- `host/tests/SurfaceLayersTests.swift` exercises 16-layer cache eviction on hide/unmount, singular matrix hit-test skip, and `65,536`-point sum across `Shown` layers.

## Documentation

- `docs/ui.adoc`, "Drawing", a new section "Layers" (reference): `layered_surface`, `Layer`, `LayerKey`, `LayerSpace`, `Transform`, the limit of 16 layers, the shared 65,536-point budget across `Shown` layers, singular `Transform` hit-testing, and that a view change sends no scene.
- `docs/media.adoc`: a how-to, "Split a drawing into layers" (`[specs=…]`), which says when a second layer pays: a part that changes on every pointer move over a part that does not.
- `docs/architecture-media.adoc`, "Drawing surfaces", a new section "Layers and their pictures" (explanation): the attributes, the picture's key (max 16 cached), inverse-transform hit-testing, and a Mermaid flowchart from each kind of change to the layers it redraws.
- `docs/specs.adoc` (reference): a layered surface's dump.
- `docs/conventions.adoc` ("The models") and `models/README.md`: `surface_layers` in the index of models.
- `docs/search-config.tsv`: add `term` rows for `layered_surface`, `Layer`, `LayerSpace`, and `Transform`.
- Release note: "`Ui.layered_surface` draws up to 16 layers, each with its own scene and view transform."

## Examples

This ships with a fixture and no example of its own. A two-layer screen of `tests/apps/surface` carries the specs.

No app writes layers by hand. Harbourline (`examples/business-dashboard`) gets them through `Canvas`: its Finance screen moves a crosshair over a chart it draws once, and its Territories screen pans and zooms a map.

## Decisions

- Redraw the page's own `InScene` layers as vectors under a new `view`. It is exact and they are small. Drawings of the user's data come from a job and move as pictures until the exact one is ready, which "Build a large drawing in a worker job" adds.
- Enforce one 65,536-point frame budget across all `Shown` layers rather than 16x per layer until a benchmark justifies raising it.

## Performance

- **What can grow:** Layers (up to 16), marks per layer, gesture steps per second and backing pixels. A crosshair move must not depend on the marks of other layers, and a view change must not parse, encode or send a scene.
- **Record:** A spec of `tests/apps/surface` with two layers that moves the crosshair and pans, and a scenario in `bench/app` with 1,000, 10,000 and 60,000 marks under a crosshair. The `Constant` workload in `tests/star/ui/perf.roc` is as the plan says.
- **Expected cost:** A crosshair move is one turn, one `attr-apply`, command bytes independent of the data, and one layer redrawn. A pan is one turn and one `view` attribute per panned layer, at most 16, and no scene bytes. This change adds `layer-draw` and `picture-bytes` to the capture, beside `mark-draw`. A crosshair move is one `layer-draw`. A pan is one for each `InScene` layer and draws its marks again, which is the cost that "Build a large drawing in a worker job" takes off the main thread for large data.
- **Look for:** All layers redrawn because a key compares too little. Sixteen full-surface pictures held when most layers never change. A picture drawn for a display-paced surface, or kept for a hidden layer or a closed window.
- **Queries:** `turns` for command bytes, `syncs` for attributes, `idle_work` for `layer-draw`, `mark-draw` and `picture-bytes`, `frames` for display pacing, `resources` for memory.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` exposes `Transform`, `LayerSpace`, `LayerKey` (including `from_str`, `from_quote`, `to_str`, `to_inspect`, `is_eq : _`, `to_hash : _`), `Layer`, and `layered_surface`, validating `<= 16` layers, `[a-z0-9-]` `1..32`-byte keys, and O(N) key uniqueness via `Dict`.
- [ ] `host/drawing/SurfaceLayers.swift`, `host/drawing/SurfacePick.swift`, and `host/elements/SurfaceKind.swift` handle `layers`, `scene.KEY`, `view.KEY`, and `shown.KEY`, cache at most 16 `Shown` layer pictures keyed on `(scene, view, size, scale, appearance)`, evict pictures on `Hidden`/unmount, enforce 65,536 points across `Shown` layers, skip hit-testing cleanly on singular `Transform`s (`|det| < 1e-12`), and print per-layer redraw counts in `expect-dump`.
- [ ] `models/surface_layers.qnt` passes `quint test` and `quint run --mbt` (all invariants and 2 witnesses); `host/tests/SurfaceLayersModelTests.swift` and `host/tests/SurfaceLayersTests.swift` pass under plain/ASan/TSan.
- [ ] `tests/star/ui/{correctness,perf}.roc` (`max_growth: Constant` for `view` changes over `64..65,536` marks) and `tests/apps/surface` specs pass; `docs/` (`ui`, `media`, `architecture-media`, `specs`, `conventions`, `models/README.md`, `docs/search-config.tsv`) and release notes are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows: `platform/Canvas.roc` (`CanvasProps`, `view`), `platform/Primitive.roc` (`LayerProps`, `CanvasCache`), `host/crates/host-scene/src/viewport.rs`, `docs/guide-graphics-charts-maps.adoc` ("Keeping large datasets responsive").
- https://developer.apple.com/documentation/appkit/nsview/viewdidchangeeffectiveappearance()
