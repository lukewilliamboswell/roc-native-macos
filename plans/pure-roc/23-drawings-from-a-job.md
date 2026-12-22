---
title: Build a large drawing in a worker job
area: pure-roc
kind: feature
size: L
depends_on: ["Compose a surface from layers that each have a view transform", "Give a job's handles kinds, caps and a close when the job ends", "Move a handle between the page and a job", "Count the work of each request in the capture", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [platform/Drawing.roc (new), platform/Ui.roc, platform/Hosted.roc, platform/main.roc, platform/test.roc, glue/SwiftGlue.roc, host/drawing/BuiltDrawing.swift (new), host/drawing/SurfaceLayers.swift, host/drawing/SurfaceText.swift, host/drawing/SurfaceExport.swift, host/elements/SurfaceKind.swift, host/workers/Workers.swift, host/core/HandleTable.swift, models/surface_layers.qnt, models/handle_table.qnt, host/tests/, tests/star/ui, tests/apps/surface, bench/app, docs/ui.adoc, docs/media.adoc, docs/background.adoc, docs/architecture-media.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

A chart of a hundred thousand points, a map or a graph never costs the main thread its size. A job plans it and writes its marks into the host. The page gets a handle, puts it in a layer and moves it with a transform. The host draws the layer's picture off the main thread.

A scene that the page writes is right for a crosshair, a selection or a small dial. Its marks have keys, so a changed mark costs that mark ("Send a surface only the marks that changed"). But the first scene still has to be built, encoded and parsed, and a pan draws every mark again. With data of the user's own size, that work does not belong on the page. This plan is the one place where it moves off, and `Viz`, `Canvas`, `Charts` and `GeoMap` all draw through it.

## First step: measure Core Graphics off the main thread

Everything here assumes that Core Graphics draws a large picture on a queue soon enough for the moved picture to be a short stand-in. Nobody has measured it. So the first pull request has only that: a queue in the host that draws 10,000, 100,000 and 1,000,000 marks into a bitmap at the size and scale of a full window, for boxes, symbols, one long line and texts, and in a fourth case all of them mixed. It records `mark-draw` and the length of each draw in the capture, on the slowest Mac that the project supports.

These are targets and not measurements. It is good enough when the exact picture of 10,000 marks in view follows within two frames of the end of a pan, and that of 100,000 within a tenth of a second. A drawing of 1,000,000 has only to finish, be stopped when it is no longer wanted, and never delay the main thread. When it misses, take these in order, and measure after each:

1. Neighbouring marks with one ink and one pen go into one `CGPath`, as far as the paint order allows.
2. The picture is cut into tiles, drawn on as many queues as there are performance cores. The marks never change, so the queues share them. A pan then also keeps the tiles still in view and draws only the new ones.
3. Boxes, symbols and lines are drawn by Metal as instances from one buffer that the job fills, and only texts by Core Graphics. The host has a Metal renderer for shaders already. This is a plan of its own, and it comes before this one is finished.

The API and the model are the same in all four cases, since the page only ever has a handle. What the step settles is written into "Host work" before the rest is built. A smaller limit for a drawing is not one of the answers.

## Proposed API

```roc
## A drawing that the host keeps. It never changes. Dropping its last copy
## frees it. Sending it to a job or back copies access, as a `File` does.
Drawing :: { handle : EngineHost.HostHandle }.{
	is_eq : _

	## In a job: write `marks` into a new drawing.
	from_marks! : Iter(Ui.Mark) => Try(Drawing, DrawingError)
}

## `ReadsSource`: a mark reads a native source, which changes each frame.
## Draw it in a layer of the page's own marks. `PickGroup` goes when a
## drawing's marks can be found.
DrawingError : [WrongContext, BadMark({ at : U64, why : Str }), PickGroup({ at : U64 }), ReadsSource({ at : U64 }), TooLarge({ limit : U64 }), TooManyDrawings({ limit : U64 })]

## What a layer shows: marks that the page wrote, or a drawing from a job.
Scene : [Marks(List(Mark)), Built(Drawing)]

Layer(ctx) := {
	key : Str,
	scene : Signal(ctx, Scene),
	view : Signal(ctx, Transform) ?? Engine.const(Ui.identity),
	visibility : Signal(ctx, [Shown, Hidden]) ?? Engine.const(Shown),
	space : LayerSpace ?? InScene,
}
```

```roc
draw : Worker.Task(Query, { drawing : Drawing, total : U64 }, Problem)
draw = Worker.task({
	name: "example.org/scatter",
	run!: |query| {
		points = load!(query)?
		drawing = Drawing.from_marks!(points.iter().map(mark))?
		Ok({ drawing, total: points.len() })
	},
})
```

`from_marks!` takes an `Iter`, so a job never holds the scene beside its data. The platform pulls marks, encodes them into one buffer of 256 KiB, and hands it to the host each time it fills. A planner that makes its marks one after another uses a fixed amount of memory.

This plan draws and nothing more. Finding the mark under the pointer, reading marks to VoiceOver and outlining a selection need an index of the drawing, and "Find, highlight and hide the marks of a large drawing" adds it. Until then a `Pick` group in a drawing answers `PickGroup`, so no app ships a chart that ignores a click. No plan for `Viz` or `Canvas` starts between the two.

A drawing is immutable. When its data changes, a job builds another one, and that costs its size, in the worker. A part that changes often is a layer of its own. A drawing that takes edits was the other choice. It would need a second scene language, and what it saves is work that nobody waits for on the main thread.

## Host work

**In the job.** Three hosted calls open a builder, add a buffer and finish it. `Scene.parse` runs in the job for each buffer, so an error is an answer that names the mark and never the fatal scene error of the page's marks. Finishing makes, once:

- paths as `CGPath`, colours as names, and texts laid out with Core Text;
- each mark's box.

A job that stops frees its builder. The drawing's bytes count in `handle_samples` with its kind, which takes the next free number in `docs/wire-numbers.adoc`. An app holds at most 1,024 drawings, which take at most 1 GiB together. Each has at most 1,048,576 points and 256 MiB. The bound of 65,536 points a frame is there for the main thread, so it counts the page's marks alone.

**On the main thread.** The drawing's handle crosses by the path of "Move a handle between the page and a job", as a kind that copies access. A turn that sets `Built(drawing)` sends it. The layer asks for a picture and returns.

**On the drawing queue.** One serial queue for each surface draws pictures into bitmap contexts, at the size, scale and view the layer asked for. It skips a mark whose box is out of view, and the index that comes next spares it the look. The main thread resolves the few colours the drawing names for the current appearance and passes the values, because AppKit's colours are resolved there.

- One picture is drawn for a layer at a time. While it runs, only the newest wish waits. A draw that is no longer wanted stops within 1,024 marks.
- Until the new picture arrives, the layer shows the last one, moved by the difference between the two views. A pan therefore moves at once and becomes exact when the queue is done. The strip that came into view is empty until then.
- A new drawing replaces the old picture only when its own is ready, so a chart does not blink. Layers that changed in one turn and were drawn from built drawings appear together.
- A closed window, a hidden layer and a removed surface stop the draw and free the picture.

A display-paced surface shows a built layer's picture under its other layers with Core Graphics, and says `Fallback` through `on_shader`, as it does for text.

`SurfaceExport` draws from the drawing itself at the asked scale and not from the picture.

**Specs.** A step waits until each picture that is wanted has been drawn, so a probe never sees one that is on its way. `(hold-drawing)` and `(release-drawing)` stop the queue for a spec that tests the time between.

**Counts.** `mark-decode` and `text-layout` are in `request_work` for the job that built the drawing. `layer-draw`, `mark-draw` and `picture-bytes` are in `idle_work` for the surface's window. `resources` shows the live drawings.

## Modelling

Quint: `models/surface_layers.qnt` gains, for each layer, the picture shown, the picture being drawn and the newest wish.

- Actions: `drawingSet`, `viewSet`, `drawStarted`, `drawDonePosted`, `drawDoneDelivered`, `drawStopped`, `layerHidden`, `surfaceRemoved`.
- Invariants: at most one draw runs for a layer; a delivered picture that is older than the one shown is dropped; when no draw runs, the picture shown matches the newest wish; nothing is delivered to a removed surface; a drawing whose last handle was dropped lives until the draw that reads it ends, and no longer.
- Witnesses: `panOvertakesDrawTest`, `drawingReplacedWhileDrawingTest` and `surfaceRemovedWhileDrawingTest`.
- The finish crosses from the queue to the main thread, so the model is validated from captures of `tests/apps/surface` under `ROC_HOST_OBSERVE=lossless`. `drawDonePosted` is recorded on the queue and `drawDoneDelivered` on the main thread.
- `models/handle_table.qnt` gains the kind's cap.

roc-star: `tests/star/ui/correctness.roc` checks that a generated `Iter` of marks, cut into buffers of any size, reads back as the same marks. `perf.roc` keeps `from_marks!`'s encoder `Linear` in marks and its largest live allocation `Constant`.

## Tests

- `tests/apps/surface`: the same marks as `Marks` and as `Built` give the same pixels.
- With the queue held, a pan moves a probed pixel by the pan. After the release the pixel is exact.
- With the queue held, a second drawing is set and the first stays on screen.
- A mark with a native source answers `ReadsSource`, a pick group answers `PickGroup`, and a bad path answers `BadMark` with its number.
- A stopped job leaves no builder, and a dropped drawing leaves no bytes: `(expect-handles …)` is 0.
- Dark appearance draws the picture again with no new job.
- `host/tests/SurfaceLayersTests.swift` compares random sets of marks drawn on the queue with the same marks drawn as the page's own.
- `bench/app`: a scenario `drawing` with 1,000, 10,000 and 100,000 marks that builds, shows, pans and replaces.

## Documentation

- `docs/ui.adoc`, "Drawing" > "Layers" (reference): `Drawing`, `Scene` and the limits.
- `docs/media.adoc` (how-to): "Draw a lot of data", with a job that builds a drawing. It says when the page's own marks are enough.
- `docs/background.adoc`: a link beside "Keep the data in the worker".
- `docs/architecture-media.adoc`, "Layers and their pictures" (explanation): which thread does what, with a sequence diagram of a pan.
- Release notes: "A job can build a drawing of any size, and `Ui.layered_surface` shows it."

## Examples

`tests/apps/surface` carries the cases. Harbourline is the first app to use it, through `Viz.view`, `Charts.view` and `GeoMap.view`.

## Performance

- **What can grow:** marks in a drawing, drawings held, pixels in a picture, and pan steps a second. No step on the main thread may depend on the marks.
- **Record:** the scenario `drawing` in `bench/app` at its three sizes, and the specs of `tests/apps/surface`.
- **Expected cost:** showing a drawing and a pan step each have the same command bytes, page allocations and main thread counts at all three sizes, and `mark-decode` on the page is 0. The build is one `mark-decode` for each mark in the job. A picture's `mark-draw` is the marks in view.
- **Look for:** a picture drawn for each of many pan steps that nobody saw, a picture larger than the surface, the text laid out again for each picture, colours resolved for each mark, and drawings that stay alive in an old state value.
- **Queries:** `growth`, `turns`, `effects`, `workers`, `idle_work`, `input_latency` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] "First step" was measured in captures at its three sizes and four cases, the way of drawing follows from it, and the pull request says which was taken.
- [ ] `Drawing.from_marks!` and `Ui.Scene` are exposed, and `from_marks!` holds one buffer of marks at a time.
- [ ] Parsing, text layout and every draw of a built drawing happen off the main thread, and `bench/app` shows each step on the page `constant` in marks.
- [ ] The model, its captures, the roc-star suites, `host/tests/` under plain, ASan and TSan, and the specs above pass.
- [ ] The documentation above is in place, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
