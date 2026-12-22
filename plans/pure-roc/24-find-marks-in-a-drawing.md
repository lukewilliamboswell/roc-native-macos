---
title: Find, highlight and hide the marks of a large drawing
area: pure-roc
kind: feature
size: M
depends_on: ["Build a large drawing in a worker job", "Report which mark of a surface the pointer is over", "Reach a surface's pickable marks from the keyboard and VoiceOver"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/Drawing.roc, host/drawing/Drawing.swift, host/drawing/BuiltDrawing.swift, host/drawing/SurfacePick.swift, host/drawing/SurfaceLayers.swift, host/drawing/SurfaceAccessibility.swift, host/elements/SurfaceKind.swift, models/surface_pick.qnt, host/tests/, tests/apps/surface, bench/app, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/search-config.tsv]
---

A person can point at one dot of a hundred thousand, hear its name and select it, and it costs the same as with ten. "Build a large drawing in a worker job" draws such a scene and refuses its pick groups, because a walk over all of them for each pointer move would be on the main thread. This plan gives a drawing an index that the job makes. The same index lets a zoomed map draw only what is in view, and lets a legend hide one series of a chart that is a single drawing.

## Proposed API

```roc
Layer(ctx) := {
	...
	## Pick groups the host outlines over the layer, by their id or key.
	highlight : Signal(ctx, Highlight) ?? Engine.const({}),
	## The keys of the parts that the host leaves out.
	hidden : Signal(ctx, List(Str)) ?? Engine.const([]),
}

Mark : [
	...
	## The marks from here to the matching `EndPart` belong to the part with
	## this key, such as one series of a chart. Marks in several places can
	## belong to one part. Parts don't nest. Pick groups lie inside a part
	## or outside all of them.
	Part(Str),
	EndPart,
]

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

A part is a second kind of group because pick groups don't nest: a series of bars is one thing to hide, and each of its bars is one thing to click. The number of parts has no limit of its own, unlike a surface's 16 layers. A key in `hidden` that no part has does nothing. A hidden part can't be clicked, reached from the keyboard or read by VoiceOver, and a highlight in it draws nothing.

## Host work

`Part` and `EndPart` join the wire grammar as `part KEY` and `end-part`, with the rules of a pick group's key. A nested or unclosed part, and a pick group that crosses the edge of one, are errors of the scene or the drawing.

**In the job.** Finishing a drawing also makes, once:

- each pick group's outline, box, name, id and key, with a map from key and from id to its place;
- a grid over the boxes of marks and groups. Its number of cells follows the number of marks, so a cell holds a few. A mark over many cells is kept in a short list of its own that every look reads, and the marks of a map's background are such marks. When that list would grow with the data, as for long parallel lines, the grid has a coarser level for them, up to one cell for the whole drawing.

Each mark and each group also has the number of its part, and the drawing has a map from a part's key to its number. The index counts in the drawing's bytes.

**On the main thread.** `SurfacePick` asks the grid for the groups near the pointer, takes the last one painted, and tests outlines from there. A highlight looks its groups up and draws their outlines over the picture, in the layer's view. It makes no new picture. The neighbours for the arrow keys and VoiceOver's blocks are read from the array of named groups by place.

**On the drawing queue.** A picture visits the cells in view, in the drawing's paint order. A map zoomed to one town draws one town. It passes over marks whose part is hidden. When `hidden` changes, the queue draws a new picture and no job runs. The old picture stays until the new one is there, and picking, the keyboard and VoiceOver follow the picture on screen. For a layer of the page's own marks the same check is made as the layer is drawn, and no mark is sent again.

**Counts.** `pick-test` is as for the page's own marks. `mark-draw` falls to the marks in view.

## Modelling

Quint: `models/surface_pick.qnt` already says which event follows when a scene is replaced under the pointer. A drawing's scene arrives by another road, a delivered picture, so one action is new: `pictureDelivered` with its groups. Picking uses the groups of the picture on screen and never those of a drawing still on its way, which is a new invariant. A second action, `setHidden(parts)`, asks for a picture without them, and a second invariant says that no event names a group that the picture on screen leaves out. The witnesses are `clickOnOldPictureTest`, where a click between a new drawing and its picture names a group of the old one, and `hideUnderPointerTest`, where the group under the pointer is hidden and gets one `Left`, and a press on it gives no `Clicked`.

roc-star: `tests/star/ui/correctness.roc` checks that `Highlight` and `hidden` survive their encoding with any key, and that every `Part` has its `EndPart` and none nests.

## Tests

- `tests/apps/surface`: the same pickable marks as `Marks` and as `Built` give the same hit tests, the same events and the same accessible children.
- A highlight on one key outlines that group alone. A key that is not in the drawing does nothing.
- A drawing of 20 parts, each with 50 pick groups: hiding one removes its marks and its groups, shows what lay under them to a click, and runs no job. Showing it again gives the first picture. The same marks as `Marks` behave alike.
- With the queue held, a click after a new drawing was set reports a mark that is on screen.
- `host/tests/SurfaceLayersTests.swift` compares random sets of marks drawn through the grid with all of them drawn, and hit tests through the grid with a walk over all groups, each with random parts hidden. The sets include one mark over everything, many long lines and many marks in one place.
- `bench/app`: the scenario `drawing` with 1,000, 10,000 and 100,000 marks also hovers, moves with the arrow keys, highlights, hides one part of 4, 32 and 256, and zooms to a tenth of the marks. A second layout has all marks as long parallel lines.

## Documentation

- `docs/ui.adoc`, "Drawing" > "Layers" (reference): `Highlight`, `Part` and `hidden`, and pick groups in a drawing.
- `docs/media.adoc`, "Draw a lot of data" (how-to): show a selection by key, and hide a series.
- `docs/architecture-media.adoc`, "Layers and their pictures" (explanation): the index and who reads it.
- `docs/search-config.tsv`: a `term` row for `Ui.Highlight`.
- Release notes: "Marks of a drawing from a job can be hovered, selected, hidden by part and read by VoiceOver."

## Examples

`tests/apps/surface` carries the cases. Harbourline gets selection in its charts and its map through `Viz.view`, `Charts.view` and `GeoMap.view`, which all depend on this.

## Performance

- **What can grow:** marks and groups in a drawing, groups highlighted at once, parts and hidden parts, and hover and key steps a second.
- **Record:** the scenario `drawing` in `bench/app` at its three sizes and both layouts, and the specs of `tests/apps/surface`.
- **Expected cost:** a move inside a group, a move to another group, an arrow key and a highlight of one group each have the same command bytes, page allocations and main thread counts at all three sizes. `pick-test` for a move is the groups in the cells near the pointer. A highlight has `mark-decode`, `mark-draw` and `layer-draw` 0. Hiding a part is one attribute on the page, the same at all sizes, with `mark-decode` 0, one `layer-draw` on the queue, and `mark-draw` for the marks that are left. A zoom to a tenth of the marks draws about a tenth. The index is linear in marks and is made in the job.
- **Look for:** cells that hold much of the drawing, an outline built again for each highlight, a picture drawn again for a hover, a job asked for a hidden part, a hidden key compared as text for each mark, and names copied to the page before anyone hovers.
- **Queries:** `growth`, `turns`, `syncs`, `workers`, `idle_work` and `input_latency`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Ui.Layer.highlight` and `Ui.Highlight` are exposed, `PickGroup` is gone, and pick groups behave alike in a drawing and on the page.
- [ ] `Ui.Layer.hidden`, `Part` and `EndPart` are exposed. A hidden part is neither drawn, picked nor read, and hiding it runs no job.
- [ ] No hover, key, highlight or hide step grows with the marks, for scattered marks and for long parallel lines.
- [ ] The model and its witnesses, the roc-star suite, `host/tests/` under plain, ASan and TSan, and the specs above pass.
- [ ] The documentation above is in place, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
