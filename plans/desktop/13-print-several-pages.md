---
title: Print a document of several pages
area: desktop
kind: feature
size: M
depends_on: ["Print a mounted view and export it as PDF", "Hold files by descriptor and raise the handle cap to 4096"]
needs_roc_signals_release: no
touches: [platform/Print.roc, host/effects/Print.swift, host/interfaces.json, host/driver/Simulated.swift, host/driver/Spec.swift, bench/app, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/ui.adoc, docs/wire-numbers.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/desktop.adoc, docs/search-config.tsv, models/print_job.qnt, host/tests/PrintJobModelTests.swift, tests/star/print/, tests/apps/windows]
---

An app can print or export a multi-page report built from an ordered list of mounted targets and held image files, such as a cover view, a chart view, and a photo. Today `Print` renders only a single view and lets AppKit's pagination break it across pages.

## Proposed API

Added to `Print`.

```roc
	## One page in a multi-page document: a mounted element marked with
	## `Print.target` (scaled to fit the page), or a whole image file handle
	## (scaled to fit inside margins).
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
		TargetChanging,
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
		TargetChanging,
		TooManyHandles,
		DiskFull,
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

In `host/effects/Print.swift` on `@MainActor`, registering `Print.pages` (`SERVICE_FX` `217`) and `Print.export_pages_pdf` (`SERVICE_FX` `219`) in `ServiceTable` with `Authority.grant(.print, denied: .answer([253]))`, reusing answer tags `248`, `249`, and `250` (with error codes extended: `7` `InvalidImage`, `8` `FileGone`).

The document is made by the job of "Print a mounted view and export it as PDF": one page at a time, into one PDF file, with a pass of the main loop between two pages. Only the source of a page is new.

- The file tokens resolve while the request is decoded. `export_pages_pdf` also reserves one free handle slot (`TooManyHandles`). Every target must be mounted once and have a size when the request begins (`TargetNotFound`, `Failed`), by the table of target names.
- A `Target` page is drawn on `@MainActor`, scaled to one page.
- An `Image` page is made on the print queue and never touches the main thread. ImageIO decodes the file through a `CGDataProvider` on its descriptor, scaled down as it decodes to what the paper holds at 300 dots an inch. So a page's memory follows the paper and not the picture, and a file has no size limit. A file that can't be read is `FileGone`, and one that is not a picture is `InvalidImage`.
- A source that appears on several pages is drawn or decoded once. It is a form or an image that the PDF file holds once and each page refers to.
- The next page starts when the queue has written the one before, so at most two pages are in memory, whatever the document holds.
- No panel opens before the file is complete, so an error comes before the panel, and the app may change or unmount its views after that. A target that changes while target pages remain to be drawn starts the job again, by the rule of that plan.
- For sheet attachment in `Print.pages`, the host attaches to the `WindowHost` of the first `Target` page (or `NSApp.mainWindow ?? host.windows.first?.window` when all pages are `Image`).

`host/interfaces.json` adds ImageIO with `CGImageSourceCreateWithDataProvider`, `CGImageSourceCreateThumbnailAtIndex` and its options, if "Show an image from a file handle or from the app's own pixels" has not, and `CGDataProviderCreateDirect`. No `Info.plist` key or user prompt is required beyond "Print a mounted view and export it as PDF".

## Modelling

Quint: extends `models/print_job.qnt` with several sources.

- State added: `pages` (each a target or an image), `held` (pages in memory), `targets` (map of named elements to mounted state).
- Actions added: `startPages(pages)`, `decodePage`, `pageFails(page)`, and `unmountTarget(name)`.
- Invariants: `invNoPanelUntilAllWritten`, `invMissingOrBadPageFailsBeforePanel`, `invAtMostTwoPagesHeld`, `invPrintsFile` (a later unmount never alters or aborts a complete file), `invPagesWithinCap` (`1 <= pages.length() <= 256`).
- Witness runs: `threePagesTest`, `missingTargetTest`, `unmountAfterLastPageTest` (prints all 3 pages), `badImageTest`.

`host/tests/PrintJobModelTests.swift` adds these actions and witnesses. Captures of `tests/apps/windows` validate it.

roc-star: extends `tests/star/print/`.

- `correctness.roc`: mixed `[Target, Image]` lists (1..256 pages) round-trip through wire encode/decode preserving order and matching each `Image` to its handle slot index; `[]` answers `NoPages` and `257` pages answer `TooManyPages({ limit: 256 })` with zero requests built; `Image` slice answers `NotWholeFile`.
- `perf.roc`: encoding `PagesProps` has `max_growth: Linear` across 16, 32, 64, 128, and 256 pages.

## Tests

Reuses `(stub-print ...)` and `(expect-printed ...)` from "Print a mounted view and export it as PDF". `tests/apps/windows` tests printing 3 mixed pages (`Target`, `Target`, `Image`), exporting 3 pages, a target that appears twice (`print-page` counts it once), unmounting a target after the last page, undecodable image (`InvalidImage`), `[]` (`NoPages`), `257` pages (`TooManyPages`), and `NotGranted`.

## Documentation

- `docs/desktop.adoc`, "Print a view or save it as a PDF": add a section on multi-page documents and printing paginated tables with `Print.pages`, including the worked page-list code from `tests/apps/windows`.
- `docs/services.adoc` ("Print") and `platform/Print.roc` doc comments: document `Page`, `PagesProps`, `PagesError`, `ExportPagesError`, when the views are drawn, and the 1..256 page bounds.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `217` and `219`.
- `docs/search-config.tsv`: add `Print.pages` and `Print.export_pages_pdf`.

Release notes: "`Print.pages` and `Print.export_pages_pdf` print or export documents of up to 256 mounted targets and image files."

## Examples

None in Milestone 5; multi-page printing and image pages are covered by `tests/apps/windows` (and Harbourline adopts `Print.pages` for "Print Review…" when it lands in Milestone 7).

## Decisions

- **Make pages one at a time into the file**: Holding every page until the panel opens would need memory for all of them, and 256 pictures of 32 MiB are 8 GiB. The file on disk isolates the job as well as a copy in memory.
- **Decode a picture to the paper's size**: A limit on a file's bytes says little about its pixels, and it refuses photos that print well.

## Performance

- **What can grow:** Pages (at most 256), targets, the pixels of an image and repeats of one page. Neither the peak memory nor the longest hold of the main thread may grow with any of them.
- **Record:** The multi-page specs in `tests/apps/windows`, and a scenario in `bench/app` that exports 4, 32 and 256 pages of mixed targets and images. The roc-star `tests/star/print` encoding keeps linear growth.
- **Expected cost:** 1 turn to ask and 1 to answer, one `print-page` for each distinct target and one `image-decode` for each distinct image. Work and output bytes grow linearly with the distinct pages, and the footprint is the same at 4, 32 and 256.
- **Look for:** A picture decoded at full size, a page made again when the panel redraws, and pages piling up before the queue.
- **Queries:** `effects` with its counts, `slow_ticks` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Print.roc` exposes `Page`, `PagesProps`, `PagesError`, `ExportPagesError`, `pages`, and `export_pages_pdf`, rejecting `[]` (`NoPages`), `> 256` (`TooManyPages({ limit: 256 })`), slices (`NotWholeFile`), and invalid options locally before sending `SERVICE_FX` `217` / `219`.
- [ ] `host/effects/Print.swift` makes the pages one at a time through the job of `Print.view`, decodes images on its queue to the paper's size, makes a repeated source once, and attaches the sheet to the first target's window (or main/first window).
- [ ] The scenario of `bench/app` passes at 4, 32 and 256 pages: pages and decodes are `linear`, and the footprint and the largest work of one tick are `constant`.
- [ ] `host/interfaces.json` includes the ImageIO functions with Apple doc provenance; `blueprint run build -- host --reproduce` passes.
- [ ] `models/print_job.qnt` (all multi-page invariants and 4 witnesses) and `host/tests/PrintJobModelTests.swift` pass in plain, ASan, and TSan runs.
- [ ] `tests/star/print/{correctness,perf}.roc` (`max_growth: Linear`) and `tests/apps/windows` multi-page specs pass.
- [ ] `docs/desktop.adoc`, `docs/services.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/Print.roc` (`PagesPrintProps`, `PageContent`, `TooManyPages`), `roc-native-windows/host/src/print.rs`.
- https://developer.apple.com/documentation/appkit/nsview/knowspagerange(_:)
- https://developer.apple.com/documentation/appkit/nsview/rectforpage(_:)
- https://developer.apple.com/documentation/appkit/nsview/datawithpdf(inside:)
