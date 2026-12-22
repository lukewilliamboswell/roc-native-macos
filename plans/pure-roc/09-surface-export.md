---
title: Export a drawing surface as a PNG or PDF file
area: pure-roc
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Draw text on a drawing surface", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/drawing/Drawing.swift, host/drawing/SurfaceExport.swift, host/elements/SurfaceKind.swift, host/effects/Effects.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, models/surface_export.qnt, docs/ui.adoc, docs/services.adoc, docs/architecture.adoc, docs/architecture-services.adoc, docs/architecture-media.adoc, docs/media.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/conventions.adoc, docs/search-config.tsv, examples/business-dashboard, tests/star/ui, host/tests/SurfaceExportModelTests.swift, tests/apps/surface, models/README.md]
---

An app can save the chart on screen as a PNG for a chat message or as a PDF that stays sharp in Keynote and in print. Previously a surface's pixels never left the host: the only PNG the host wrote was a shader debugging shot (`host/drawing/SurfaceShaders.swift`), and no effect targeted a surface. `roc-native-windows` answers PNG bytes for a named canvas (`roc-native-windows/platform/Canvas.roc:172-176`). SVG needs no host: `Viz.svg` builds it in Roc from the plan.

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

## `NotFound`: no mounted surface has that reference (or two share it).
## `EmptyBounds`: it has no size yet. `InvalidScale`: `scale` is not finite
## or `<= 0`. `TooLarge`: a side would pass 16,384 pixels or file limits.
## `EncodeFailed`: the encoder gave no data or the handle table is full.
## `Refused`: the engine's bound on requests in flight turned this one away.
ExportError : [NotFound, EmptyBounds, InvalidScale, TooLarge, EncodeFailed, Refused]

## The surface as it is drawn now, as a file named `REFERENCE.png` or
## `REFERENCE.pdf` that the app saves, reads or copies. Creating the
## in-app handle needs no grant; saving to disk via `Files.save_file`
## requires `Grants.files`.
export_surface : ExportProps -> Engine.Ask(Engine.File, ExportError)
```

```roc
on_export = Engine.handle(|_| [Ui.export_surface({ reference: "sales", format: Pdf })])
```

Three things differ from Windows. The answer is a file handle (`Engine.File`) where Windows answers bytes: on macOS a page saves a file with `Files.save_file` (replacing `File.save`), and a job builds one with `Files.build!`, so bytes in page memory would have nowhere to go. PDF is added because AppKit writes it from the same drawing code and Mac apps exchange vector pictures as PDF. Windows' `Unavailable` error is dropped: it reports a missing renderer, and the Core Graphics renderer is always present. Creating an export handle requires no grant (matching `Files.build!` and `Engine.fetch`), while saving it to disk via `Files.save_file` checks `Grants.files`.

## Host work

`host/drawing/SurfaceExport.swift` serves one `SERVICE_FX` request kind (`240`, recorded in `docs/wire-numbers.adoc`; `Authority.free` in `ServiceTable`).

- On the main thread, in the turn that asked, it finds the surface by `reference` (sharing the mounted-element reference lookup `Print.target` uses in `host/elements/`; missing or duplicate references both answer `NotFound`). It validates bounds (`width <= 0 || height <= 0` -> `EmptyBounds`) and `Png` `scale` (`!scale.isFinite || scale <= 0` -> `InvalidScale`; `width * scale > 16_384 || height * scale > 16_384` -> `TooLarge`), then takes a snapshot of its shown layers: the parsed marks, which are values that never change, their views, and the colours they name resolved for the requested appearance. That copies references and no marks. The turn ends there. A trail and shaders are not exported: the export is the scene (or shown layers) over the background.
- PNG: a background queue draws the snapshot with Core Graphics and Core Text into an sRGB (`kCGColorSpaceSRGB`) bitmap context of the surface's size times `scale`, so colors match identically across displays, and encodes it with `NSBitmapImageRep.representation(using:properties:)` and writes a `0600` temporary `TempFile` in `TMPDIR` (sanitizing `reference` to `[A-Za-z0-9._-]`, fallback `"surface"`). The answer is delivered to `@MainActor` via `Host.answer`.
- PDF: the same queue draws the snapshot into a PDF context of the surface's size that writes to the `0600` `TempFile`. Text and colours need no main thread, because the lines are Core Text's and the colours are values.
- The queue runs one export at a time, so two large bitmaps are never held together. It checks for a cancel every 1,024 marks.
- A mark that reads a native source is given that source's value when the snapshot is taken.
- On delivery, the main thread mints a `HandleKind.file` (`1`) slot in `pageHandles` (`docs/architecture-services.adoc`, "Files"). If `pageHandles` is full, the `TempFile` is deleted immediately and the request answers `EncodeFailed`. The temporary file is released when its handle drops or at teardown.

A request whose scope ends (`CANCEL` / `Requests.cancel`) before the encode finishes is answered to nobody and its temporary file is deleted immediately on cleanup. A surface removed before the turn's draw gives `NotFound`.

`NSBitmapImageRep` is in `host/interfaces.json`. The PDF context (`CGPDFContextCreateWithURL` / `CGContextBeginPDFPage` / `CGContextEndPDFPage`) and `kCGColorSpaceSRGB` belong to Core Graphics, a library already in the catalog; the build's audit names the exact symbols with developer.apple.com evidence (zero Apple SDK `.tbd` or headers).

## Modelling

Quint: `models/surface_export.qnt`.

- State: the set of mounted references; for each request, one of `asked`, `taken`, `encoded`, `answered`, `cancelled`; the set of temporary files.
- Actions, named as the host's transitions: `exportAsked(request, ref)`, `snapshotTaken(request)`, `encodeFinished(request)`, `answerDelivered(request)`, `scopeEnded(request)`, `surfaceRemoved(ref)`.
- The model's `step` calls each action directly inside `any { … }`, with `nondet` names equal to the action's parameter names. It keeps no `lastAction`.
- Invariants: every request is answered at most once; a cancelled request is never answered; `surfaceRemoved` after `snapshotTaken` does not change the answer, since the picture is already taken; when every request is answered or cancelled, no temporary file is left without a handle.
- Witnesses: `scopeEndsWhileEncodingTest`, where `scopeEnded` between `snapshotTaken` and `encodeFinished` ends with no answer and no file; and `twoRequestsOneSurfaceTest`, where two requests for one reference each get their own file.
- The host test is `host/tests/SurfaceExportModelTests.swift`. It replays the traces the model generates with an encoder it can hold, restates the two witnesses as cases of the same names, and runs a seeded walk.

The encode finishes on a background queue, so the model is also validated from captures of real runs, under "Validate logs of real host runs against the Quint models":

- Under `ROC_HOST_OBSERVE=lossless`, the host records each transition with `Observe.transition`, with the request's number and the reference's number as integers. `exportAsked`, `snapshotTaken`, `scopeEnded`, `surfaceRemoved` and `answerDelivered` are recorded on the main thread, and `encodeFinished` on the encode queue.
- The crossing from the encode queue to the main thread is split. `encodeFinished` is the posted action, recorded on the queue before hopping to `@MainActor`, and `answerDelivered` is the delivered one. Neither thread is a realtime thread that cannot wait, so nothing is handed off through a ring.
- The model takes the number of references and the number of requests in flight as constants, and defines `restore` and `matches`. `Observe.snapshot` records the state as integers in `restore`'s order.
- Captures come from the export specs of `tests/apps/surface`, the held encode among them; from Harbourline's export spec; and from a threaded case in `host/tests/` that starts eight exports and ends four of their scopes while they encode.

roc-star: the Roc added is the request encoder and the answer decoder in `Ui.roc`. `tests/star/ui/correctness.roc` gains one target: every generated `ExportProps` encodes to a payload the suite's reader decodes to the same props (including `scale` bounds), and each of the six error codes decodes to its tag (crashing on unknown wire tags). No performance workload: the payload is a few dozen bytes.

## Tests

- `(expect-export "sales" :format png :width 800 :height 320)` after a click on an Export button: the spec host reports the size and format of the file it made, and `expect-probe` rules apply to its pixels.
- A PDF export of a scene with text: the file starts with `%PDF` and has one page of the surface's size in points.
- `scale: 64` on a 400-point surface expects `TooLarge`; `scale: 0` or `-1` expects `InvalidScale`.
- A `0x0` surface expects `EmptyBounds`; an unknown or duplicated reference expects `NotFound`.
- `(hold-export)` and `(release-export)` bracket the encode so a spec can unmount the asker between them and expect no answer and zero leaked temp files.
- `host/tests/SurfaceExportTests.swift` verifies `InvalidScale` (`0`, `-1`, `NaN`, `Inf`), `TooLarge` overflow safety (`1e300`), `EmptyBounds`, `0600` temp file creation, filename sanitization (`../evil` -> sanitized), and `pageHandles` full cleanup.

## Documentation

- `docs/ui.adoc`, "Drawing", a new section "Exporting" (reference): `SurfaceProps.reference`, `export_surface`, `ExportFormat`, `ExportProps`, `ExportError`, the sRGB/light defaults, what an export leaves out, the 16,384-px limit, and `Files.save_file` integration.
- `docs/media.adoc`: a how-to, "Save a picture of a drawing", written against Harbourline's Export menu (`[specs=…]`): ask for the export, then save the file it answers with `Files.save_file`.
- `docs/architecture-media.adoc`, "Drawing surfaces", and `docs/architecture.adoc`, "Effects and threads" (explanation): the request and its threads, with a Mermaid sequence diagram of the page's turn, the snapshot on the main thread, the draw and the encode on their queue and the answer back on the main thread.
- `docs/specs.adoc` (reference): `expect-export` and `(hold-export)` / `(release-export)`.
- `docs/wire-numbers.adoc`: service kind `240` (`export_surface`).
- `docs/conventions.adoc` ("The models") and `models/README.md`: `surface_export` in the index of models.
- `docs/search-config.tsv`: add `term` rows for `export_surface`, `ExportFormat`, `ExportProps`, and `ExportError`.
- Release note: "`Ui.export_surface` writes a surface as PNG or PDF."

## Examples

Harbourline (`examples/business-dashboard`): its Export menu writes the plot on screen as PDF or PNG, which is what a person preparing a quarterly review needs. SVG comes from `Viz.svg` and CSV from roc-parser. Because saving the exported `Engine.File` to disk uses `Files.save_file`, Harbourline's `grants` export (`examples/business-dashboard/src/main.roc`) adds `Grants.files`. The Windows app exports its frozen comparison with `Canvas.export_png` (`roc-native-windows/examples/business-dashboard/src/Exports.roc:87`). The reader learns the two steps: the ask answers a file, and `Files.save_file` puts it where the user chooses (under `Grants.files`).

The held encode and the error cases go to `tests/apps/surface`.

## Decisions

- Return an `Engine.File` handle rather than raw bytes, matching `Files.save_file` (`files/04`) and `Files.build!` so large PNG/PDF exports stay off the page heap and travel directly to `Files.save_file` or worker tasks. Creating the handle is `Authority.free`; saving it to disk checks `Grants.files`.
- Always render PNG exports in `kCGColorSpaceSRGB` so identical scenes produce identical bytes across Macs and specs compare reliably.
- Back `SurfaceProps.reference` with the same mounted-element reference registry used by `Print.target` (`desktop/12`), while keeping `export_surface` (single-page surface vector/raster export, no grant) separate from `Print` (paginated view print, requires `Grants.print`).
- Use `examples/business-dashboard` as the sole example home for `export_surface`; Mandelbrot's Save Picture exports its raw pixel buffer directly under `media/05`.

## Performance

- **What can grow:** Surface area times scale (to 16,384 pixels a side), marks in the scene and exports in flight. The page's turn must not depend on the pixels encoded, and an app that never exports pays nothing.
- **Record:** The export specs of `tests/apps/surface` and Harbourline, and a scenario in `bench/app` that exports a scene of 100, 1,000 and 10,000 marks as PNG and as PDF. Record the growth with area as well.
- **Expected cost:** One export is one request and one answer, with a few dozen command bytes. The turn takes a snapshot, whose cost follows the layers and the colours and not the marks or the pixels. The draw, the encoding and the file's writes are off the main thread. No copy of the file's bytes enters the Roc heap. This change adds `export-pixels` to `request_work`, which is the picture's area once, and `mark-draw` there is each mark once.
- **Look for:** The bitmap copied again between the draw and the encoder. The scene parsed a second time to export it. Bitmaps or temporary files held after the answer or after a cancel.
- **Queries:** `effects` for the request's times and counts, `turns` and `idle_work` to show that the main thread drew nothing, `resources` for peak memory.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` exposes `SurfaceProps.reference`, `ExportFormat`, `ExportProps`, `ExportError` (`NotFound`, `EmptyBounds`, `InvalidScale`, `TooLarge`, `EncodeFailed`, `Refused`), and `export_surface`.
- [ ] `host/drawing/SurfaceExport.swift` and `host/elements/SurfaceKind.swift` serve `SERVICE_FX` kind `240` (`docs/wire-numbers.adoc`), validate bounds/scale (`<= 16,384` px, finite `scale > 0`), take a snapshot on the main thread, render it light or as shown into an sRGB PNG or a PDF and write `0600` sanitized `TempFile`s on a background queue, mint `HandleKind.file` (`1`) on `@MainActor`, and delete temp files on cancel, teardown, or handle exhaustion.
- [ ] `models/surface_export.qnt` passes `quint test` and `quint run --mbt` (all 4 invariants and 2 witnesses); `host/tests/SurfaceExportModelTests.swift` and `host/tests/SurfaceExportTests.swift` pass under plain/ASan/TSan; capture validation passes on `tests/apps/surface`, `examples/business-dashboard`, and threaded tests.
- [ ] `tests/star/ui/correctness.roc`, `tests/apps/surface` specs (`expect-export`, `hold-export`, `release-export`), and `examples/business-dashboard` (updating `grants` to include `Grants.files` for `Files.save_file`) specs pass; `docs/` (`ui`, `media`, `architecture`, `architecture-media`, `specs`, `wire-numbers`, `conventions`, `models/README.md`, `docs/search-config.tsv`) and release notes are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows: `platform/Canvas.roc` (`export_png`, `ExportPngError`), `docs/guide-graphics-charts-maps.adoc` ("Export to PNG, clipboard, and SVG").
- https://developer.apple.com/documentation/appkit/nsbitmapimagerep/representation(using:properties:)
- https://developer.apple.com/documentation/appkit/nsview/datawithpdf(inside:)
- https://developer.apple.com/documentation/coregraphics/cgcontext
