---
title: Print a document of several pages
area: desktop
kind: feature
size: M
depends_on: ["Print a mounted view and export it as PDF"]
needs_roc_signals_release: no
touches: [platform/Print.roc, host/Print.swift, host/Simulated.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/wire-numbers.adoc, docs/specs.adoc, docs/architecture.adoc, models/print_job.qnt, host/tests/, tests/star/print/, docs/desktop.adoc, examples/business-dashboard, tests/apps/windows]
---

An app can print a report whose pages it chooses one by one: a cover built as one view, a chart as another, an image it holds as a third. After "Print a mounted view and export it as PDF" a job is one view, cut into pages wherever AppKit's pagination puts the breaks.

## Proposed API

Added to `Print`.

```roc
	## One page: a mounted element named with `Print.target`, scaled to
	## fit the page, or an image file the app holds.
	Page : [Target(Str), Image(Engine.File)]

	## A job of up to 256 pages, in order.
	PagesProps := {
		title : Str,
		pages : List(Page),
		orientation : Orientation ?? Portrait,
		margins : Margins ?? {},
		appearance : Appearance ?? LightPaper,
	}

	## Open the print panel for these pages. More than 256 answers
	## `TooManyPages` without opening it.
	pages : PagesProps -> Engine.Ask(Printed, [NotGranted, Cancelled, TargetNotFound, InvalidImage, TooManyPages({ limit : U32 }), Failed, Refused])

	## The same pages as a PDF file, with no panel.
	export_pages_pdf : PagesProps -> Engine.Ask(Engine.File, [NotGranted, TargetNotFound, InvalidImage, TooManyPages({ limit : U32 }), Failed, Refused])
```

```roc
Print.pages({
	title: "Stock Counts",
	pages: [Target("cover"), Target("chart"), Image(photo)],
})
```

This is Windows' `Print.pages` with its 256-page bound. `SceneRef` becomes `Target`, to match `Print.view`. `RasterRgba`, raw pixels passed inline, becomes `Image(Engine.File)`: on this platform an app's bytes travel as file handles, a picked PNG or JPEG is already one, and a worker can build one with `Files.build!`. `scale` is dropped, since each page fits its paper.

## Host work

In `host/Print.swift`, on the main thread.

When the request starts, the host captures each page: a target's view is recorded as PDF data with `dataWithPDF(inside:)`, under the `LightPaper` appearance rule of "Print a mounted view and export it as PDF", and an image file is read and decoded with `NSImage`, at most 32 MiB each. A file that does not decode answers `InvalidImage`, and a missing target `TargetNotFound`, before any panel opens. Capturing first means the job prints what was on screen when the user asked, even if the window changes while the panel is up.

A private `NSView` subclass then stands for the document. It answers `knowsPageRange(_:)` with the page count and `rectForPage(_:)` with one page-sized rectangle each, and its `draw(_:)` draws that page's capture, scaled to fit inside the margins and centred. The operation, the sheet, the answer and the PDF export are that issue's.

The 256-page bound is checked in Roc, which answers `TooManyPages` as a local refusal without sending the request, as Windows does. The host checks it again.

The image files' tokens travel in the request's handle list and are resolved while the request is performed. `Print.pages` is Windows' kind 217, and `export_pages_pdf` takes a new kind, recorded in the allocations chapter.

No catalog change is expected beyond that issue's. The bundle and the user see nothing new.

## Modelling

Quint: this issue extends `models/print_job.qnt` with capture.

- State added: `captured`, the pages taken when the request started; `targets`, each named element mounted or not.
- Actions added: `startPages(pages)`, `captureAll`, `captureFails(page)`, and `unmountTarget(name)` after capture.
- Invariants: no panel opens until every page is captured; a request with a missing target or an undecodable image is answered before any panel opens; what prints is `captured`, whatever is unmounted or changed afterwards; a job of more than 256 pages never starts.
- Witness runs: `threePagesTest`; `missingTargetTest`; `unmountAfterCaptureTest`, the job still prints three pages; `badImageTest`.

`host/tests/PrintJobModelTests.swift` gains the same actions and witnesses.

The additions are replay only: every transition is on the main thread, where views are captured.

roc-star: this issue extends `tests/star/print/`.

`correctness.roc` gains:

- A generated list of pages, targets and images mixed, encodes to bytes and a handle list from which a decoder in the suite rebuilds the same pages in the same order, each image matched to its own token.
- 256 pages build a request, and 257 answer `TooManyPages({ limit: 256 })` with none built.
- An empty list is refused.

`perf.roc` is new with this issue: encoding `PagesProps` is `Linear` in pages, over 16, 32, 64, 128 and 256 pages.

## Tests

The `stub-print` and `expect-printed` of "Print a mounted view and export it as PDF" cover this request too. A spec in the fixture `tests/apps/windows` prints three pages (two targets and an image file) and expects `:pages 3`, exports the same pages, prints an undecodable file, and asks for 257 pages.

A spec in Harbourline prints the quarter's review and expects its page count.

## Documentation

- `docs/desktop.adoc`, "Print a view or save it as a PDF" (how-to): a part on documents of several pages, which builds a list of pages from mounted elements and image files, with Harbourline's Print Review as the code. It says this is how to print a long table: one mounted page of rows at a time.
- `platform/Print.roc`, doc comments (reference): that each page is scaled to fit its paper, that the pages are captured when the request starts, the 256-page limit and the 32 MiB bound on an image.
- `docs/wire-numbers.adoc`, "Service kinds" (reference): 217 and the new kind.

`docs/specs.adoc` needs no new steps.

Release notes: "`Print.pages` prints a document of up to 256 pages, each a mounted element or an image file."

## Examples

Harbourline (`examples/business-dashboard`) carries it, and no other app prints. Print Review… prints the quarter as a document, a cover with the headline figures, then one page for each plot, map and table of the review, each a mounted element scaled to its page. The use is written by whichever of this issue and "Add Harbourline, the one example that reads data from plots, maps and tables" lands second, and until then this issue is covered by its fixture.

A reader learns from Harbourline's code how a page list is built from named elements in reading order. An image page (`Image(Engine.File)`) has no use in the app and is covered by the spec of the fixture `tests/apps/windows`. Harbourline's `README.md` gains no more than a line that links to the how-to.

## Open questions

- Whether `pages` should stream captures page by page to bound memory. I recommend not yet: 256 captures of vector PDF data are small, and the 32 MiB bound applies to each image.

## References

- Windows: `platform/Print.roc` (`PagesPrintProps`, `PageContent`, the `TooManyPages` local refusal), `host/src/print.rs`.
- https://developer.apple.com/documentation/appkit/nsview/knowspagerange(_:)
- https://developer.apple.com/documentation/appkit/nsview/rectforpage(_:)
- https://developer.apple.com/documentation/appkit/nsview/datawithpdf(inside:)
