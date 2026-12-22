---
title: Print a document of several pages
area: desktop
kind: feature
size: M
depends_on: ["Print a mounted view and export it as PDF", "Hold files by descriptor and raise the handle cap to 4096"]
needs_roc_signals_release: no
touches: [platform/Print.roc, host/effects/Print.swift, host/interfaces.json, host/driver/Simulated.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/ui.adoc, docs/wire-numbers.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/desktop.adoc, docs/search-config.tsv, models/print_job.qnt, host/tests/PrintJobModelTests.swift, tests/star/print/, tests/apps/windows]
---

An app can print or export a multi-page report built from an ordered list of mounted targets and held image files, such as a cover view, a chart view, and a photo. Today `Print` renders only a single view and lets AppKit's pagination break it across pages.

## Proposed API

Added to `Print`.

```roc
	## One page in a multi-page document: a mounted element marked with
	## `Print.target` (scaled to fit the page), or a whole image file handle
	## (at most 32 MiB, scaled to fit inside margins).
	Page : [Target(Str), Image(Engine.File)]

	## A document of 1 to 256 pages, in order.
	PagesProps := {
		title : Str,
		pages : List(Page),
		orientation : Orientation ?? Portrait,
		margins : Margins ?? {},
		appearance : Appearance ?? LightPaper,
	}

	## Multi-page print errors. `NoPages` and `TooManyPages` are checked
	## locally in Roc before sending.
	PagesError : [
		NotGranted,
		Cancelled,
		NoPages,
		TooManyPages({ limit : U32 }),
		TargetNotFound,
		NotWholeFile,
		FileGone,
		InvalidImage,
		TooLarge,
		InvalidOptions(OptionProblem),
		Failed,
		Refused,
	]

	## Multi-page PDF export errors.
	ExportPagesError : [
		NotGranted,
		NoPages,
		TooManyPages({ limit : U32 }),
		TargetNotFound,
		NotWholeFile,
		FileGone,
		InvalidImage,
		TooLarge,
		TooManyHandles,
		InvalidOptions(OptionProblem),
		Failed,
		Refused,
	]

	## Open the print panel for 1 to 256 pages.
	pages : PagesProps -> Engine.Ask(Printed, PagesError)

	## Render 1 to 256 pages as a temporary PDF file named `"<title>.pdf"`.
	export_pages_pdf : PagesProps -> Engine.Ask(Engine.File, ExportPagesError)
```

```roc
Print.pages({
	title: "Stock Counts",
	pages: [Target("cover"), Target("chart"), Image(photo)],
})
```

Pure Roc checks `pages` before sending: empty `[]` answers `NoPages`, `> 256` answers `TooManyPages({ limit: 256 })`, any `Target(name)` with invalid `name` (empty or `> 128` bytes) answers `InvalidOptions`, any `Image(file)` slice answers `NotWholeFile`, and invalid `title` / `margins` answer `InvalidOptions`.

## Host work

In `host/effects/Print.swift` on `@MainActor`, registering `Print.pages` (`SERVICE_FX` `217`) and `Print.export_pages_pdf` (`SERVICE_FX` `219`) in `ServiceTable` with `Authority.grant(.print, denied: .answer([253]))`, reusing answer tags `248`, `249`, and `250` (with error codes extended: `5` `InvalidImage`, `6` `FileGone`, `7` `TooLarge`).

When the request begins:

- Image file tokens travel in `nhandles` and resolve while the request is decoded (`export_pages_pdf` also reserves one free `pageHandles` slot up front, answering `TooManyHandles` if none).
- `PrintService` resolves and captures every unique `Target(name)` once (if 0 or >= 2 mounted nodes carry `name`, or bounds are `<= 0`, answers `TargetNotFound` or `Failed` before any panel opens; if the same unique `Target` appears multiple times in `pages`, its captured PDF data is reused rather than re-rendered). Target capture uses `dataWithPDF(inside:)` under the `LightPaper` and Core Graphics surface rules of "Print a mounted view and export it as PDF", immediately restoring appearance/renderer once capture finishes.
- Each `Image(file)` verifies `fcntl(fd, F_GETPATH)` + `stat` (`FileGone` if unlinked/missing), checks file size `<= 33_554_432` bytes (`TooLarge`), and decodes via `NSImage` (`InvalidImage` if undecodable or zero pixel size).
- Capturing before opening the panel guarantees the job prints the snapshot from request start even if the app mutates or unmounts views while the user inspects the print panel.
- A private flipped `NSView` subclass (`PagesPrintDocumentView`, `isFlipped == true`) implements `knowsPageRange(_:)` (`1...pages.count`), `rectForPage(_:)`, and `draw(_:)`, rendering each page's captured `NSPDFImageRep` or `NSImage` centered and aspect-fit inside the page margins using `draw(in:from:operation:fraction:respectFlipped:hints:)` with `respectFlipped: true` so pages are never printed upside down in the flipped view.
- For sheet attachment in `Print.pages`, the host attaches to the `WindowHost` of the first `Target` page (or `NSApp.mainWindow ?? host.windows.first?.window` when all pages are `Image`).

`host/interfaces.json` adds `_OBJC_CLASS_$_NSPDFImageRep` under AppKit (with `https://developer.apple.com/documentation/appkit/nspdfimagerep` as provenance, if not already added in `desktop/12-print-a-view.md`). No `Info.plist` key or user prompt is required beyond "Print a mounted view and export it as PDF".

## Modelling

Quint: extends `models/print_job.qnt` with upfront page capture.

- State added: `captured` (sequence of captured pages), `targets` (map of named elements to mounted state).
- Actions added: `startPages(pages)`, `captureAll`, `captureFails(page)`, and `unmountTarget(name)` after capture.
- Invariants: `invNoPanelUntilAllCaptured`, `invMissingOrBadPageFailsBeforePanel`, `invPrintsCapturedSnapshot` (subsequent unmounts never alter or abort a captured multi-page job), `invPagesWithinCap` (`1 <= pages.length() <= 256`).
- Witness runs: `threePagesTest`, `missingTargetTest`, `unmountAfterCaptureTest` (prints all 3 captured pages after target unmount), `badImageTest`.

`host/tests/PrintJobModelTests.swift` adds these actions and witnesses. Replay-only: every capture and draw runs on `@MainActor`.

roc-star: extends `tests/star/print/`.

- `correctness.roc`: mixed `[Target, Image]` lists (1..256 pages) round-trip through wire encode/decode preserving order and matching each `Image` to its handle slot index; `[]` answers `NoPages` and `257` pages answer `TooManyPages({ limit: 256 })` with zero requests built; `Image` slice answers `NotWholeFile`.
- `perf.roc`: encoding `PagesProps` has `max_growth: Linear` across 16, 32, 64, 128, and 256 pages.

## Tests

Reuses `(stub-print ...)` and `(expect-printed ...)` from "Print a mounted view and export it as PDF". `tests/apps/windows` tests printing 3 mixed pages (`Target`, `Target`, `Image`), exporting 3 pages, unmounting a target after capture starts, undecodable image (`InvalidImage`), `[]` (`NoPages`), `257` pages (`TooManyPages`), and `NotGranted`.

## Documentation

- `docs/desktop.adoc`, "Print a view or save it as a PDF": add a section on multi-page documents and printing paginated tables with `Print.pages`, including the worked page-list code from `tests/apps/windows`.
- `docs/services.adoc` ("Print") and `platform/Print.roc` doc comments: document `Page`, `PagesProps`, `PagesError`, `ExportPagesError`, upfront snapshot capture, 1..256 page bounds, and 32 MiB image cap.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `217` and `219`.
- `docs/search-config.tsv`: add `Print.pages` and `Print.export_pages_pdf`.

Release notes: "`Print.pages` and `Print.export_pages_pdf` print or export documents of up to 256 mounted targets and image files."

## Examples

None in Milestone 5; multi-page printing and image pages are covered by `tests/apps/windows` (and Harbourline adopts `Print.pages` for "Print Review…" when it lands in Milestone 7).

## Decisions

- **Capture pages upfront into memory rather than streaming during draw**: Capping documents at 256 pages (reusing duplicate targets) and images at 32 MiB keeps memory bounded while isolating the print job from mid-panel UI edits; streaming capture can be added later without changing the public API.
- **Draw `NSPDFImageRep` and `NSImage` with `respectFlipped: true` in flipped `PagesPrintDocumentView` and catalog `_OBJC_CLASS_$_NSPDFImageRep`**: Flipping the multi-page view keeps page geometry top-down while `draw(in:from:operation:fraction:respectFlipped:hints:)` with `respectFlipped: true` prevents inverted output, and `_OBJC_CLASS_$_NSPDFImageRep` is explicitly catalogued in `host/interfaces.json`.

## Performance

- **What can grow:** Pages (at most 256), targets, image bytes (at most 32 MiB a file) and repeats of one page. A repeated target or image must be captured or decoded once.
- **Record:** The multi-page specs in `tests/apps/windows`, and a scenario in `bench/app` that exports 4, 32 and 256 pages of mixed targets and images. The roc-star `tests/star/print` encoding keeps linear growth.
- **Expected cost:** 1 turn to ask and 1 to answer, one capture for each distinct target and one decode for each distinct image. Work, output bytes and peak memory grow no faster than the pages, and the memory is released when the job ends.
- **Look for:** Every image held decoded at once, one scan of the node table for each page, captures made again when the panel redraws, and decoding on the main thread.
- **Queries:** `effects`, `slow_ticks` and `resources`. No count records captures or images decoded, so record them.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Print.roc` exposes `Page`, `PagesProps`, `PagesError`, `ExportPagesError`, `pages`, and `export_pages_pdf`, rejecting `[]` (`NoPages`), `> 256` (`TooManyPages({ limit: 256 })`), slices (`NotWholeFile`), and invalid options locally before sending `SERVICE_FX` `217` / `219`.
- [ ] `host/effects/Print.swift` captures unique targets once (and decodes `<= 32 MiB` images) on `@MainActor` before opening any print panel, restores appearance/renderer immediately after capture, attaches the sheet to the first target's window (or main/first window), and renders all captured pages in order inside flipped `PagesPrintDocumentView` using `draw(in:from:operation:fraction:respectFlipped:hints:)` with `respectFlipped: true`.
- [ ] `host/interfaces.json` includes `_OBJC_CLASS_$_NSPDFImageRep` with Apple doc provenance; `blueprint run build -- host --reproduce` passes.
- [ ] `models/print_job.qnt` (all multi-page invariants and 4 witnesses) and `host/tests/PrintJobModelTests.swift` pass in plain, ASan, and TSan runs.
- [ ] `tests/star/print/{correctness,perf}.roc` (`max_growth: Linear`) and `tests/apps/windows` multi-page specs pass.
- [ ] `docs/desktop.adoc`, `docs/services.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/Print.roc` (`PagesPrintProps`, `PageContent`, `TooManyPages`), `roc-native-windows/host/src/print.rs`.
- https://developer.apple.com/documentation/appkit/nsview/knowspagerange(_:)
- https://developer.apple.com/documentation/appkit/nsview/rectforpage(_:)
- https://developer.apple.com/documentation/appkit/nsview/datawithpdf(inside:)
