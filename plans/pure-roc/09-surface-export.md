---
title: Export a drawing surface as a PNG or PDF file
area: pure-roc
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Draw text on a drawing surface", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Drawing.swift, host/SurfaceExport.swift, host/Effects.swift, host/Simulated.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, models/surface_export.qnt, docs/ui.adoc, docs/architecture.adoc, docs/media.adoc, docs/specs.adoc, examples/business-dashboard, tests/star/ui, host/tests/SurfaceExportModelTests.swift, tests/apps/surface, models/README.md]
---

An app can save the chart on screen as a PNG for a chat message or as a PDF that stays sharp in Keynote and in print. Today a surface's pixels never leave the host: the only PNG the host writes is a shader debugging shot (`host/SurfaceShaders.swift:565`), and no effect names a surface. Windows answers PNG bytes for a named canvas (`platform/Canvas.roc:172-176` there). SVG needs no host: `Viz.svg` builds it in Roc from the plan.

## Proposed API

```roc
SurfaceProps(ctx) := {
	...
	## The name `export_surface` finds this surface by, unique in the window.
	reference : [Unreferenced, Reference(Str)] ?? Unreferenced,
}

## A bitmap at `scale` pixels a point, or a vector PDF one page the size
## of the surface.
ExportFormat : [Png({ scale : F64 }), Pdf]

ExportProps := {
	reference : Str,
	format : ExportFormat ?? Png({ scale: 2 }),
	## The surface's own background, or none, so the picture can sit on
	## any page.
	background : [SurfaceBackground, Transparent] ?? SurfaceBackground,
	## Light, so an export reads on white paper whatever the window's
	## appearance, or the window's own.
	appearance : [Light, AsShown] ?? Light,
}

## `NotFound`: no mounted surface has that reference. `EmptyBounds`: it
## has no size yet. `TooLarge`: a side would pass 16,384 pixels.
## `EncodeFailed`: the encoder gave no data. `Refused`: the engine's bound
## on requests in flight turned this one away.
ExportError : [NotFound, EmptyBounds, TooLarge, EncodeFailed, Refused]

## The surface as it is drawn now, as a file named `REFERENCE.png` or
## `REFERENCE.pdf` that the app saves, reads or copies.
export_surface : ExportProps -> Engine.Ask(Engine.File, ExportError)
```

```roc
on_export = Engine.handle(|_| [Ui.export_surface({ reference: "sales", format: Pdf })])
```

Three things differ from Windows. The answer is a file handle where Windows answers bytes: on macOS a page saves a file with `File.save` today (`platform/Engine.roc:665`), which "Report a save's outcome with `Files.save_file`" replaces with `Files.save_file`, and a job builds one with `Files.build!`, so bytes in page memory would have nowhere to go. PDF is added because AppKit writes it from the same drawing code and Mac apps exchange vector pictures as PDF. Windows' `Unavailable` error is dropped: it reports a missing renderer, and the Core Graphics renderer is always present.

## Host work

`host/SurfaceExport.swift` serves one service request kind.

- On the main thread, in the turn that asked, it finds the surface by reference and draws its current scene with the Core Graphics renderer (`host/Drawing.swift:395-436`), whichever renderer the window uses, under the appearance asked for. A trail and shaders are not exported: the export is the scene over the background.
- PNG: it draws into a bitmap context of the surface's size times `scale`, then hands the image to a background queue that encodes it with `NSBitmapImageRep.representation(using:properties:)`, the call the shader shot uses, and writes a temporary file. The answer is delivered with `DispatchQueue.main.async`.
- PDF: it draws into a PDF context of the surface's size on the main thread, where text and semantic colours must be drawn, and writes the file from the background queue.
- The file joins the host's file table as a job's finished file does (`docs/architecture.adoc:1227-1233`) and is released when its handle is.

A request whose scope ends before the encode finishes is answered to nobody and its temporary file is deleted. A surface removed before the turn's draw gives `NotFound`.

`NSBitmapImageRep` is in `host/interfaces.json`. The PDF context is Core Graphics, a library already in the catalog; the build's audit names the functions to add.

## Modelling

Quint: `models/surface_export.qnt`.

- State: the set of mounted references; for each request, one of `asked`, `drawn`, `encoded`, `answered`, `cancelled`; the set of temporary files.
- Actions, named as the host's transitions: `exportAsked(request, ref)`, `pictureDrawn(request)`, `encodeFinished(request)`, `answerDelivered(request)`, `scopeEnded(request)`, `surfaceRemoved(ref)`.
- The model's `step` calls each action directly inside `any { … }`, with `nondet` names equal to the action's parameter names. It keeps no `lastAction`.
- Invariants: every request is answered at most once; a cancelled request is never answered; `surfaceRemoved` after `pictureDrawn` does not change the answer, since the picture is already taken; when every request is answered or cancelled, no temporary file is left without a handle.
- Witnesses: `scopeEndsWhileEncodingTest`, where `scopeEnded` between `pictureDrawn` and `encodeFinished` ends with no answer and no file; and `twoRequestsOneSurfaceTest`, where two requests for one reference each get their own file.
- The host test is `host/tests/SurfaceExportModelTests.swift`. It replays the traces the model generates with an encoder it can hold, restates the two witnesses as cases of the same names, and runs a seeded walk.

The encode finishes on a background queue, so the model is also validated from captures of real runs, under "Validate logs of real host runs against the Quint models":

- The host records each transition with `Observe.transition`, with the request's number and the reference's number as integers. `exportAsked`, `pictureDrawn`, `scopeEnded`, `surfaceRemoved` and `answerDelivered` are recorded on the main thread, and `encodeFinished` on the encode queue.
- The crossing from the encode queue to the main thread is split. `encodeFinished` is the posted action, recorded on the queue as it calls `DispatchQueue.main.async`, and `answerDelivered` is the delivered one. No thread here is one that must never wait, so nothing is handed off through a ring.
- The model takes the number of references and the number of requests in flight as constants, and defines `restore` and `matches`. `Observe.snapshot` records the state as integers in `restore`'s order.
- Captures come from the export specs of `tests/apps/surface`, the held encode among them; from Harbourline's export spec; and from a threaded case in `host/tests/` that starts eight exports and ends four of their scopes while they encode.

roc-star: the Roc added is the request encoder and the answer decoder in `Ui.roc`. `tests/star/ui/correctness.roc` gains one target: every generated `ExportProps` encodes to a payload the suite's reader decodes to the same props, and each of the five error codes decodes to its tag. No performance workload: the payload is a few dozen bytes.

## Tests

- `(expect-export "sales" :format png :width 800 :height 320)` after a click on an Export button: the spec host reports the size and format of the file it made, and `expect-probe` rules apply to its pixels.
- A PDF export of a scene with text: the file starts with `%PDF` and has one page of the surface's size in points.
- `scale: 64` on a 400-point surface expects `TooLarge`.
- An unknown reference expects `NotFound`.
- `(hold-export)` and `(release-export)` bracket the encode so a spec can unmount the asker between them and expect no answer.

## Documentation

- `docs/ui.adoc`, "Drawing", a new section "Exporting" (reference): the two formats, the default appearance, what an export leaves out, the size limit and each error.
- `docs/media.adoc`: a how-to, "Save a picture of a drawing", written against Harbourline's Export menu: ask for the export, then save the file it answers.
- `docs/architecture.adoc`, "Effects and threads" (explanation): the request and its threads, with a Mermaid sequence diagram of the page's turn, the draw on the main thread, the encode on its queue and the answer back on the main thread.
- `docs/specs.adoc` (reference): `expect-export` and the two steps that hold an encode.
- `models/README.md`: `surface_export` in the index of models.
- Release note: "`Ui.export_surface` writes a surface as PNG or PDF."

## Examples

Harbourline (`examples/business-dashboard`): its Export menu writes the plot on screen as PDF or PNG, which is what a person preparing a quarterly review needs. SVG comes from `Viz.svg` and CSV from roc-parser. The Windows app exports its frozen comparison with `Canvas.export_png` (`examples/business-dashboard/src/Exports.roc:87` there). The reader learns the two steps: the ask answers a file, and `File.save` puts it where the user chooses.

The held encode and the error cases go to `tests/apps/surface`.

## Open questions

- Should the answer be bytes, as on Windows? Recommendation: a file. If the engine upgrade changes how a page holds files, the answer follows whatever type `Files.save_file` takes after it.
- Should PNG carry the display's colour profile? Recommendation: sRGB always, so the same scene gives the same bytes on every Mac and specs can compare them.
- "Print a mounted view and export it as PDF" names an element with `Print.target`, and this issue names a surface with `reference`. Should there be one way to name a mounted element? Recommendation: yes, one attribute, added by whichever issue lands first, and `export_surface` takes that name. The two exports stay apart: a print's PDF is paginated onto paper under the print grant, and a surface's is one page the size of the picture, with no grant.
- Table B of the examples report lists Mandelbrot's Save Picture as a home for this issue. Mandelbrot's picture is an image of the app's own pixels under "Show an image from a file handle or from the app's own pixels", and a surface export holds only what the scene holds. Recommendation: Save Picture writes the app's pixels as a file, and Harbourline is this issue's one home.

## References

- Windows: `platform/Canvas.roc` (`export_png`, `ExportPngError`), `docs/guide-graphics-charts-maps.adoc` ("Export to PNG, clipboard, and SVG").
- https://developer.apple.com/documentation/appkit/nsbitmapimagerep/representation(using:properties:)
- https://developer.apple.com/documentation/appkit/nsview/datawithpdf(inside:)
- https://developer.apple.com/documentation/coregraphics/cgcontext
