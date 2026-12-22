---
title: Find and highlight the marks of a large drawing
area: pure-roc
kind: feature
size: M
depends_on: ["Build a large drawing in a worker job", "Report which mark of a surface the pointer is over", "Reach a surface's pickable marks from the keyboard and VoiceOver"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/Drawing.roc, host/drawing/BuiltDrawing.swift, host/drawing/SurfacePick.swift, host/drawing/SurfaceLayers.swift, host/drawing/SurfaceAccessibility.swift, host/elements/SurfaceKind.swift, models/surface_pick.qnt, host/tests/, tests/apps/surface, bench/app, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/search-config.tsv]
---

A person can point at one dot of a hundred thousand, hear its name and select it, and it costs the same as with ten. "Build a large drawing in a worker job" draws such a scene and refuses its pick groups, because a walk over all of them for each pointer move would be on the main thread. This plan gives a drawing an index that the job makes. The same index lets a zoomed map draw only what is in view.

## Proposed API

```roc
Layer(ctx) := {
	...
	## Pick groups the host outlines over the layer, by their id or key.
	highlight : Signal(ctx, Highlight) ?? Engine.const({}),
}

Highlight := {
	groups : [Ids(List(U32)), Keys(List(Str))] ?? Ids([]),
	pen : Pen ?? { color: Label, width: Value(2.5), scaling: Constant },
}
```

```roc
Ui.layered_surface({ label: "Orders" }, [
	{ key: "dots", scene: picture, view, highlight: picked.map(|key| { groups: Keys([key]) }) },
])
```

`DrawingError` loses `PickGroup`. A pick group in a drawing works as one on the page does, with the same events, names and keys.

A selection needs no geometry on the page. A table that selects a row names its key, and the host already has the outline. `highlight` works over the page's own marks too. An app that wants a selected mark filled, and not outlined, draws it in a layer of its own.

## Host work

**In the job.** Finishing a drawing also makes, once:

- each pick group's outline, box, name, id and key, with a map from key and from id to its place;
- a grid over the boxes of marks and groups. Its number of cells follows the number of marks, so a cell holds a few. A mark over many cells is kept in a short list of its own that every look reads, and the marks of a map's background are such marks. When that list would grow with the data, as for long parallel lines, the grid has a coarser level for them, up to one cell for the whole drawing.

The index counts in the drawing's bytes.

**On the main thread.** `SurfacePick` asks the grid for the groups near the pointer, takes the last one painted, and tests outlines from there. A highlight looks its groups up and draws their outlines over the picture, in the layer's view. It makes no new picture. The neighbours for the arrow keys and VoiceOver's blocks are read from the array of named groups by place.

**On the drawing queue.** A picture visits the cells in view, in the drawing's paint order. A map zoomed to one town draws one town.

**Counts.** `pick-test` is as for the page's own marks. `mark-draw` falls to the marks in view.

## Modelling

Quint: `models/surface_pick.qnt` already says which event follows when a scene is replaced under the pointer. A drawing's scene arrives by another road, a delivered picture, so one action is new: `pictureDelivered` with its groups. Picking uses the groups of the picture on screen and never those of a drawing still on its way, which is a new invariant. The witness is `clickOnOldPictureTest`: a click between a new drawing and its picture names a group of the old one.

roc-star: `tests/star/ui/correctness.roc` checks that `Highlight` survives its encoding with any key.

## Tests

- `tests/apps/surface`: the same pickable marks as `Marks` and as `Built` give the same hit tests, the same events and the same accessible children.
- A highlight on one key outlines that group alone. A key that is not in the drawing does nothing.
- With the queue held, a click after a new drawing was set reports a mark that is on screen.
- `host/tests/SurfaceLayersTests.swift` compares random sets of marks drawn through the grid with all of them drawn, and hit tests through the grid with a walk over all groups. The sets include one mark over everything, many long lines and many marks in one place.
- `bench/app`: the scenario `drawing` with 1,000, 10,000 and 100,000 marks also hovers, moves with the arrow keys, highlights, and zooms to a tenth of the marks. A second layout has all marks as long parallel lines.

## Documentation

- `docs/ui.adoc`, "Drawing" > "Layers" (reference): `Highlight`, and pick groups in a drawing.
- `docs/media.adoc`, "Draw a lot of data" (how-to): show a selection by key.
- `docs/architecture-media.adoc`, "Layers and their pictures" (explanation): the index and who reads it.
- `docs/search-config.tsv`: a `term` row for `Ui.Highlight`.
- Release notes: "Marks of a drawing from a job can be hovered, selected and read by VoiceOver."

## Examples

`tests/apps/surface` carries the cases. Harbourline gets selection in its charts and its map through `Viz.view`, `Charts.view` and `GeoMap.view`, which all depend on this.

## Performance

- **What can grow:** marks and groups in a drawing, groups highlighted at once, and hover and key steps a second.
- **Record:** the scenario `drawing` in `bench/app` at its three sizes and both layouts, and the specs of `tests/apps/surface`.
- **Expected cost:** a move inside a group, a move to another group, an arrow key and a highlight of one group each have the same command bytes, page allocations and main thread counts at all three sizes. `pick-test` for a move is the groups in the cells near the pointer. A highlight has `mark-decode`, `mark-draw` and `layer-draw` 0. A zoom to a tenth of the marks draws about a tenth. The index is linear in marks and is made in the job.
- **Look for:** cells that hold much of the drawing, an outline built again for each highlight, a picture drawn again for a hover, and names copied to the page before anyone hovers.
- **Queries:** `growth`, `turns`, `syncs`, `workers`, `idle_work` and `input_latency`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Ui.Layer.highlight` and `Ui.Highlight` are exposed, `PickGroup` is gone, and pick groups behave alike in a drawing and on the page.
- [ ] No hover, key or highlight step grows with the marks, for scattered marks and for long parallel lines.
- [ ] The model and its witness, the roc-star suite, `host/tests/` under plain, ASan and TSan, and the specs above pass.
- [ ] The documentation above is in place, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
