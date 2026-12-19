---
title: Compose a surface from layers that each have a view transform
area: pure-roc
kind: feature
size: L
depends_on: ["Draw text on a drawing surface", "Report which mark of a surface the pointer is over", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Drawing.swift, host/SurfaceLayers.swift, host/SurfaceMetal.swift, host/Dump.swift, models/surface_layers.qnt, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/specs.adoc, tests/star/ui, host/tests/SurfaceLayersModelTests.swift, tests/apps/surface, models/README.md]
---

An app can pan and zoom a map of ten thousand marks by sending six numbers a frame, and move a crosshair over a chart without resending the chart. Today a surface has one scene, sent whole as one text attribute (`platform/Ui.roc:968-992`), and the host parses all of it on every change (`host/Drawing.swift:547-548`). A number in a scene is a constant or a native source's value (`platform/Ui.roc:824-828`), so the only way an app can move what it drew is to build and send the whole scene again. Windows keeps layers in its host and transforms them there (`platform/Canvas.roc:31-53`, `host/crates/host-scene/src/viewport.rs` there).

## Proposed API

```roc
## `x' = a x + c y + tx`, `y' = b x + d y + ty`, as the `Matrix` mark.
Transform : { a : F64, b : F64, c : F64, d : F64, tx : F64, ty : F64 }

## What a layer's coordinates are: the surface's `space`, under the
## layer's `view` (`InScene`), or points from the surface's top-left
## corner, whatever the `space` and the `view` (`OnSurface`). A crosshair,
## a scale bar and a selection rectangle are `OnSurface`.
LayerSpace : [InScene, OnSurface]

## One layer of a surface. `key` names it: lowercase letters, digits and
## `-`, at most 32 bytes, unique in the surface. A change to `scene`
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
	{ label: "Sales by region", input: Interactive({ zone: "map", on_scroll: Handled(pan), on_zoom: Handled(zoom) }) },
)
```

`Ui.surface(scene, props)` stays and is a surface of one layer.

Windows puts one `viewport` on the canvas and marks each layer `World` or `Screen` (`platform/Primitive.roc:1767-1808` there), and its host previews a pan before the app commits it. Here the app owns the view: "Report scroll and pinch gestures on a drawing surface" delivers one summed gesture per refresh, and the app answers with a new `Transform`. That costs a turn of the engine per frame of a gesture and no scene text. It keeps one source of truth for the view, in Roc, where Windows has to reconcile a preview with a commit.

## Host work

The layers are attributes of the one `ui-surface` element, so no element or view is added per layer:

- `layers`: the keys in paint order, with each key's space.
- `scene.KEY`, `view.KEY` and `shown.KEY`, one each per layer.

The host routes an attribute to a surface by name today (`host/Drawing.swift:1474`, from the list at `:542`); it gains the three prefixes. A key outside the grammar, a repeated key, or more than 16 layers is a fatal error naming the surface.

A new `host/SurfaceLayers.swift` holds, for each layer, its parsed marks and a cached picture. The picture's key is the layer's scene, its view, the surface's size and backing scale, and the appearance, since scene colours are AppKit's semantic colours and change with dark mode (`host/Drawing.swift:1039-1040`). An on-demand frame draws each shown layer whose key changed into its picture and composes the pictures in order. A hidden layer holds no picture.

- A crosshair move redraws the crosshair layer and composes.
- A pan redraws every `InScene` layer as vectors under the new view. No scene is parsed and none is sent.
- A display-paced surface draws every layer every frame, as it draws its one scene today (`host/Drawing.swift:1011-1021`), on either renderer, and keeps no pictures.

The frame's bound of 65,536 points (`host/Drawing.swift:78`) counts all shown layers together. Pick ids are unique across the surface, and a later layer's groups win over an earlier layer's.

Everything runs on the main thread. No class or symbol is new.

## Modelling

Quint: `models/surface_layers.qnt`.

- State: for each layer, a version of its inputs (scene, view, visibility) and the version its picture was drawn from, or none; a version of the surface's size, scale and appearance; a count of redraws per layer.
- Actions: `sceneChanged(k)`, `viewChanged(k)`, `visibilityChanged(k)`, `resized`, `appearanceChanged`, `frameDrawn`, `layersReplaced`.
- Invariants: after `frameDrawn`, every shown layer's picture was drawn from its current inputs and the current surface version, so no frame composes a stale picture; `frameDrawn` redraws exactly the layers whose key changed since their picture; a hidden layer has no picture.
- Witnesses: `oneLayerRedrawnTest`, where `sceneChanged("crosshair")` then `frameDrawn` adds one redraw, to that layer only; and `appearanceRedrawsAllTest`, where `appearanceChanged` then `frameDrawn` redraws all shown layers.
- The model's `step` calls each action directly inside `any { … }`, with `nondet` names equal to the action's parameter names. It keeps no `lastAction`.
- Replay only: every transition is on the main thread. A layer's picture is drawn in the view's `draw`, and a display-paced surface, which keeps no pictures, is driven by a display link on the main run loop (`host/Drawing.swift:1197`, `:1263`).
- The host test is `host/tests/SurfaceLayersModelTests.swift`. It replays the traces the model generates against `SurfaceLayers`, restates the two witnesses as cases of the same names, and runs a seeded walk, comparing redraw counts at each step. A spec reads the same counts from `expect-dump`.

roc-star: `tests/star/ui/correctness.roc` gains the layer encoder: for generated lists of layers the `layers` attribute lists every key once in order, and a key outside the grammar is refused by `Ui.layered_surface`'s check before any attribute is written. `perf.roc` adds a workload that encodes a `Transform` change for a surface whose scenes hold n marks, with `max_growth: Constant`: the cost of a pan in Roc must not depend on the size of the scenes.

## Tests

- A two-layer screen of `tests/apps/surface`: changing the second layer's scene leaves the first layer's redraw count unchanged.
- Changing a layer's `view` to a translation moves a probed pixel by that many points.
- An `OnSurface` layer over a `Fit` space: its marks stay at the same points when the window resizes.
- Hiding a layer removes its pixels and its pick groups.
- Seventeen layers expects the fatal error.
- The same frame from both renderers for a display-paced, two-layer surface.

## Documentation

- `docs/ui.adoc`, "Drawing", a new section "Layers" (reference): the builder, the two spaces, the limit of 16, and the rule that a view change sends no scene.
- `docs/media.adoc`: a how-to, "Split a drawing into layers", which says when a second layer pays: a part that changes on every pointer move over a part that does not.
- `docs/architecture-media.adoc`, "Drawing surfaces", a new section "Layers and their pictures" (explanation): the attributes, the picture's key, and a Mermaid flowchart from each kind of change to the layers it redraws.
- `docs/specs.adoc` (reference): a layered surface's dump.
- `models/README.md`: `surface_layers` in the index of models.
- Release note: "`Ui.layered_surface` draws up to 16 layers, each with its own scene and view transform."

## Examples

This ships with a fixture and no example of its own. A two-layer screen of `tests/apps/surface` carries the specs.

No app writes layers by hand. Harbourline (`examples/business-dashboard`) gets them through `Canvas`: its Finance screen moves a crosshair over a chart it draws once, and its Territories screen pans and zooms a map.

## Open questions

- Should the host move a layer's cached picture during a gesture and redraw when the gesture ends, as Windows does? Recommendation: not first. Redrawing vectors under a new view is exact and has no second code path. Add the bitmap preview if `bench/atlas` can't hold 60 frames a second with its largest fixture, and measure with the bench harness before deciding.
- Should the point bound be per layer? Recommendation: keep it per frame until that measurement exists.

## References

- Windows: `platform/Canvas.roc` (`CanvasProps`, `view`), `platform/Primitive.roc` (`LayerProps`, `CanvasCache`), `host/crates/host-scene/src/viewport.rs`, `docs/guide-graphics-charts-maps.adoc` ("Keeping large datasets responsive").
- https://developer.apple.com/documentation/appkit/nsview/viewdidchangeeffectiveappearance()
