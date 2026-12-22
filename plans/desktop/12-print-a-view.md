---
title: Print a mounted view and export it as PDF
area: desktop
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Record the platform's wire numbers in one chapter of the manual", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Hold files by descriptor and raise the handle cap to 4096", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Print.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/app/Grants.swift, host/effects/Print.swift, host/effects/Effects.swift, host/elements/ElementKind.swift, host/drawing/Drawing.swift, host/effects/Files.swift, host/driver/Simulated.swift, host/driver/Spec.swift, bench/app, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/ui.adoc, docs/grants.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/desktop.adoc, docs/index.adoc, docs/search-config.tsv, models/print_job.qnt, host/tests/PrintJobModelTests.swift, tests/star/print/, examples/contacts, tests/apps/windows]
---

An app can print any named mounted element through the macOS print panel (with preview and Save as PDF) or export those paginated pages directly as a PDF file handle without showing a dialog. Today `host/` has no `NSPrintOperation` support and `platform/main.roc` exposes no `Print` module.

## Proposed API

```roc
## Print part of a window or export it as PDF. Requires `Grants.print`.
Print := [].{

	## Page orientation.
	Orientation : [Portrait, Landscape]

	## How the view fits the paper:
	## - `FitWidth`: scale to page width and paginate vertically.
	## - `FitPage`: scale to fit onto a single page.
	## - `ActualSize`: keep 1:1 point scale and tile horizontally and vertically.
	Fit : [FitWidth, FitPage, ActualSize]

	## `LightPaper` forces Aqua light appearance during printing; `AsShown`
	## preserves the window's current appearance.
	Appearance : [LightPaper, AsShown]

	## Page margins in points (default 36 = 0.5 in; max 288 = 4 in per side).
	Margins := { top : U32 ?? 36, left : U32 ?? 36, bottom : U32 ?? 36, right : U32 ?? 36 }

	## Print or export options. `target` (1 to 128 bytes) names an element
	## marked with `Print.target`; `title` (1 to 256 UTF-8 bytes, no NUL)
	## sets the job title and exported PDF filename base.
	ViewProps := {
		target : Str,
		title : Str,
		orientation : Orientation ?? Portrait,
		fit : Fit ?? FitWidth,
		margins : Margins ?? {},
		appearance : Appearance ?? LightPaper,
	}

	## Where the user sent the completed job from the print panel.
	Destination : [Printer, PdfFile, Preview]

	## Summary of a finished print job (`pages >= 1`).
	Printed : { pages : U32, sent_to : Destination }

	## Specific validation failure on `ViewProps` or `PagesProps`.
	OptionProblem : [EmptyTarget, TargetTooLong, EmptyTitle, TitleTooLong, InvalidTitle, MarginTooLarge]

	## - `Cancelled`: the user closed the print panel.
	## - `TargetNotFound`: zero or more than one mounted element has `target`.
	## - `InvalidOptions(why)`: checked locally in Roc before sending.
	## - `TargetChanging`: the target changed while each of its pages was
	##   drawn, three times over. Print a view that is still.
	## - `Failed`: printing failed or the target produced zero pages.
	PrintError : [NotGranted, Cancelled, TargetNotFound, TargetChanging, InvalidOptions(OptionProblem), Failed, Refused]

	## Error for `export_pdf`. `TooManyHandles` means no free file-handle
	## slot was available for the generated PDF.
	ExportError : [NotGranted, TargetNotFound, TargetChanging, DiskFull, InvalidOptions(OptionProblem), TooManyHandles, Failed, Refused]

	## Mark a mounted element as a print target. Must be unique within the window.
	target : Str -> Engine.Attr(ctx)

	## Open the macOS print panel as a sheet on the target's window.
	view : ViewProps -> Engine.Ask(Printed, PrintError)

	## Render the same pages directly into a temporary PDF file named
	## `"<title>.pdf"` (with `/` and `:` sanitized to `-`). Saving the
	## returned handle to disk via `Files.save_file` requires `Grants.files`.
	export_pdf : ViewProps -> Engine.Ask(Engine.File, ExportError)
}
```

In `platform/Grants.roc`:

```roc
	## Allow printing mounted views and exporting them as PDFs via `Print`.
	print : Grant
```

```roc
Engine.on_post(
	cells.print_requested.signal(),
	|_| [Print.view({ target: "readings", title: "Sensor Readings", orientation: Landscape })],
	Engine.react(|_, result| match result {
		Ok({ pages, .. }) => [cells.status.set(Printed(pages))]
		Err(Cancelled) => []
		Err(problem) => [cells.status.set(PrintFailed(problem))]
	}),
)
```

`Print` validates options purely in Roc before building a request: `target` must be 1..128 UTF-8 bytes without NUL, `title` must be 1..256 UTF-8 bytes without NUL, and each margin must be `<= 288` points (ensuring positive printable bounds on standard paper). Errors return `InvalidOptions(...)` locally with zero host round-trips.

## Host work

`PrintService` (`host/effects/Print.swift`, `@MainActor`) registers in `ServiceTable` (`host/effects/Effects.swift`) with `Authority.grant(.print, denied: .answer([253]))`.

`SERVICE_FX` (`32`) kinds and `Host.answer` tags (`terminal = 1`):

| Function | `kind` (`UInt16`) | Body | Answer tags |
|---|---|---|---|
| `view` | `216` | `target:str title:str orientation:u8 fit:u8 top:u32 left:u32 bottom:u32 right:u32 appearance:u8` | `248` `Printed`, `249` `PrintError(u8)` |
| `export_pdf` | `218` | same as `view` | `250` `ExportedPdf` + 1 handle, `249` `PrintError(u8)` |

Error `u8` codes on tag `249`: `1` `Cancelled`, `2` `TargetNotFound`, `3` `Failed`, `4` `TooManyHandles`, `5` `TargetChanging`, `6` `DiskFull`.

**The pages are drawn first, one at a time, into a PDF file.** Both functions do this and only then differ: an export answers with the file, and a print shows the panel over it. AppKit draws views on the main thread alone, so a page is the most that is ever drawn at once there, and the rest happens on a queue.

1. On `@MainActor`, find the one node with `"print-target" == props.target` (none or several is `TargetNotFound`, and bounds of zero are `Failed`). The attribute is kept in a table by name when it is applied, so nothing scans the nodes. For a `ui-scroll` the view is its `documentView`, so the whole document prints and not the part in sight.
2. Compute the page rectangles from the view's bounds, the paper of `NSPrintInfo.shared`, the orientation, the margins and `Fit`. This is a pure value in `host/core/PagePlan.swift`.
3. Draw one page: `dataWithPDF(inside: rect)` for its rectangle, under `NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance` for `LightPaper` and with Core Graphics for a `DrawingSurface`. The window never shows the change, because the appearance lasts for the call.
4. Post the page's data to the serial queue `roc-native-macos.print`. It places the page in the margins with a `CGPDFContext` that writes to a `TempFile`, and lets the data go. Then `Host.post` asks for the next page. So clicks, timers and turns run between two pages, and memory holds two pages at most.
5. After the last page the queue closes the file.

If a turn changes a node inside the target while pages remain, the pages would not belong together, so the job begins again with an empty file. After the third time it answers `TargetChanging`. A target of one page is drawn in one step and never changes under it. A cancel, a reload or an unmount of the target ends the job after the page in hand and removes the file; an unmount answers `TargetNotFound`.

- `export_pdf` reserves a `pageHandles` slot up front (`TooManyHandles`), and answers with the finished file under the sanitized title (`/` and `:` become `-`). It uses no `NSPrintOperation`.
- `view` opens the panel as a sheet on the target's window, with `NSPrintOperation.runModal(for:delegate:didRun:contextInfo:)` over `PdfPagesView`, a flipped view that opens the file with `CGPDFDocument`. `knowsPageRange` answers the number of pages, and `draw` draws the page AppKit asks for, scaled to the paper that the person chose. The preview therefore costs the page it shows. `canSpawnSeparateThread` is `true`, so the pages are sent to the printer off the main thread: the view's print methods are `nonisolated` and read only the immutable document. Its views and the app's can change or go while the panel is open.
- One job runs at a time, and a second request answers `Refused`.
- `NSPrintOperation` holds its delegate unretained, so `PrintService` keeps the `@objc` `PrintDelegate` until `printOperationDidRun(_:success:contextInfo:)` fires, also after a cancel or a reload, when it answers nothing. That callback reaches the main actor through `MainActorHop.post`. AppKit leaves `jobDisposition` at `.spool` when a person cancels the panel, so `success == false` is `Cancelled`. Otherwise the answer is `Printed` with `sent_to` from `.spool`, `.save` or `.preview`.

The request's counts are `print-page` for each page drawn and `print-bytes` for the file.

`PrintJob` sits behind a `PrintOperation` protocol for unit/model testing. `host/interfaces.json` adds AppKit `NSPrintOperation` and `NSPrintInfo`, and CoreGraphics `CGPDFContextCreate`, `CGPDFContextBeginPage`, `CGPDFContextEndPage`, `CGPDFContextClose`, `CGPDFDocumentCreateWithURL`, `CGPDFDocumentCreateWithProvider`, `CGPDFDocumentGetPage` and `CGContextDrawPDFPage` (plus disposition constants named by the `nm -u` audit), each with its documentation page. No `Info.plist` key or user prompt is required (sandboxed apps later add `com.apple.security.print` in "Let an app opt in to the App Sandbox").

## Modelling

Quint: `models/print_job.qnt` covers a print/export job against cancellation, target unmount, window hiding, and reload.

- State: `job` (`Idle`, `Drawing(next)`, `PanelUp`, `Running`, `Finished`), `written` (the pages in the file, each with the version of the target it shows), `restarts`, `request` (`Open`, `Cancelled`, `Answered`), `target` (`Mounted`, `Unmounted`), `version` (of the target), `sheet` (`Attached`, `Detached`), `reservedSlot`, `generation`, `answers`.
- Actions matching `PrintJob` transitions: `startView`, `startExport`, `drawPage`, `pageWritten`, `targetChanged`, `userPrints`, `userCancels`, `didRun(success, pageCount)`, `cancelRequest`, `unmountTarget`, `hideWindow`, `reload`, `quit`.
- Invariants: `invAtMostOneActiveJob`, `invAtMostOneAnswerAndNotAfterCancelOrReload`, `invSheetAttachedOnlyWhilePanelUp`, `invFileCompleteBeforePanel` (no panel opens before the last page is written, and an unmount after that changes nothing), `invPagesOfOneVersion` (every page of a finished file shows the same version), `invRestartsBounded`, `invNoFileAfterEnd`, `invPrintedPagesPositive`, `invReservedSlotBalanced`.
- Witness runs: `printTwoPagesTest`, `userCancelsTest`, `cancelRequestWhilePanelUpTest`, `unmountTargetWhilePanelUpPrintsFileTest`, `changeWhileDrawingRestartsTest`, `thirdChangeGivesUpTest`, `cancelBetweenPagesTest`, `reloadWhilePanelUpTest`, `secondRequestRefusedTest`.

(`invNoCloseRequestUnderSheet` in `models/window_ownership.qnt` already prevents closing a window while a print sheet is attached.)

`host/tests/PrintJobModelTests.swift` replays Quint-generated traces, restates the witnesses, and runs a seeded walk over a recording `PrintOperation` double. The print queue is a second thread, so `pageWritten` is recorded there before its hop, and the specs of `tests/apps/windows` give captures that validate the model.

roc-star: new family `tests/star/print/` over `Print`. `correctness.roc` checks `ViewProps` wire encode/decode round-trip, local `InvalidOptions` validation (empty/oversized `target` and `title`, margin > 288), total answer decoding over arbitrary bytes, and that `Printed` never decodes with `pages == 0` (fixed-size request, no `perf.roc` workload needed).

## Tests

Spec steps and expectations in `cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, and `host/driver/{Spec,Simulated}.swift`:

- `(stub-print ok)`, `(stub-print cancelled)`, or `(stub-print failed)` stages the next `Print.view` response (with `ok`, the host runs the real `NSPrintOperation` into a temporary PDF, and a spec's paper is always US Letter, 612x792 pt, so pagination and page counts are real and deterministic across machines). `export_pdf` always runs for real.
- `(expect-printed "Sensor Readings" :pages 2)` checks the title and page count of the last print job.

Contacts (`examples/contacts`) tests printing and exporting the selected contact card. `tests/apps/windows` tests a one-page view, a tall multi-page view, panel cancel (including verifying `showsPrintPanel == true` + `success == false` with `.spool` disposition maps to `Cancelled`), missing target, duplicate target name (`TargetNotFound`), zero-size view (`Failed`), target unmounted while the panel is up (the file prints), a clock as a long target (`TargetChanging`), a click that is answered between two pages of a long export, `NotGranted`, and saving an exported PDF.

## Documentation

- `docs/desktop.adoc`, "Print a view or save it as a PDF" (how-to): mark a target with `Print.target`, print with `Print.view`, export and save with `Print.export_pdf` + `Files.save_file`, and choose `FitWidth` vs `FitPage`.
- `docs/services.adoc` ("Print") and `platform/Print.roc` doc comments: document props, bounds (target 128 B, title 256 B, margins 288 pt), `ui-scroll` full-document printing vs `ui-table-list` visible-window caveat, `LightPaper`, single-job exclusivity, `TargetChanging`, and `Grants.print` (plus `Grants.files` when saving the PDF handle).
- `docs/grants.adoc`: add `Grants.print`.
- `docs/specs.adoc`, "Steps" and "Expectations": document `stub-print`, `expect-printed`, and fixed US Letter 612x792 pt paper size.
- `docs/architecture-services.adoc`, "Print": explain why pages are drawn one at a time and written on a queue, the sheet, the surface's Core Graphics path, and a Mermaid state diagram from `Idle` to `Finished`.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `216`, `218` and answer tags `248..250`.
- `docs/search-config.tsv`: add `Print` entries.

Release notes: "New module `Print`: print a mounted view via the macOS print panel or export it as PDF behind `Grants.print`."

## Examples

Contacts (`examples/contacts`) adds File > Print… (`Command-P`) and "Export as PDF…" for the selected contact card using `Print.target`. Pagination edge cases, missing/duplicate targets, and unmount-while-open live in `tests/apps/windows`. Contacts' `README.md` adds a link to the how-to. (Harbourline adopts `Print.view` when it lands in Milestone 7.)

## Decisions

- **Draw page by page and not the whole view**: One `dataWithPDF` for the whole document would hold the main thread for as long as the document is. A page at a time holds it for one page, and the file on disk isolates the job from what the app does next.
- **Start again when the target changes, and give up after three times**: Holding the app's updates back would freeze a window that a person is using, and pages of two states would be a wrong document.
- **Paginate for the default paper**: A person who picks another paper in the panel gets the same pages scaled to it. Paginating again would need the views again.
- **Document `Ui.table_list` printing only its materialized window of rows**: `Ui.table_list` materializes only visible rows for O(visible) scrolling; printing full long tables uses "Print a document of several pages" or a dedicated print layout.
- **Keep `Command-P` / File > Print… in the app via `Ui.menu_bar`**: Menu items belong in `Ui.menu_bar` rather than hardcoded in `Print`, so the app binds `Command-P` directly to its `Print.view` effect plan.
- **Verify specs by deterministic page count without linking `PDFKit`**: Checking rendered page count on fixed 612x792 pt US Letter paper verifies layout pagination without adding `PDFKit` to `host/interfaces.json`.

## Performance

- **What can grow:** Views and height of the printed target, and its pages. The longest time the main thread is held must be one page's, at any number of pages. Updates and ordinary turns must not pay for targets that are not being printed.
- **Record:** Contacts' print specs, and a scenario in `bench/app` that exports a target of 1, 16 and 128 pages.
- **Expected cost:** 1 turn to ask and 1 to answer. `print-page` equals the pages, or a multiple when it started again, and `print-bytes` grows linearly. Each page is one wake of the main thread, and no tick draws two. No attribute is applied to the window's views. No timer, and nothing while the panel is open but the page it previews.
- **Look for:** A page drawn again for the preview, pages waiting in memory because the queue is slower than the drawing, a layout pass from the appearance change, and views outside a page's rectangle drawn for it.
- **Queries:** `effects` with its counts, `slow_ticks`, `syncs` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Print.roc` and `platform/Grants.roc` expose `Orientation`, `Fit`, `Appearance`, `Margins`, `ViewProps`, `Destination`, `Printed`, `OptionProblem`, `PrintError`, `ExportError`, `target`, `view`, `export_pdf`, and `Grants.print`, enforcing all option bounds locally.
- [ ] `host/effects/Print.swift` registers `SERVICE_FX` `216` and `218` with `Authority.grant(.print, denied: .answer([253]))`, draws one page for each pass of the main loop, writes pages on its queue to one file, starts again at most twice, prints from the file off the main thread, answers an export without `NSPrintOperation`, and retains `PrintDelegate` until its callback fires.
- [ ] The export scenario of `bench/app` passes at 1, 16 and 128 pages: `print-page` is `linear`, and the largest main thread work of one tick is `constant`.
- [ ] `host/interfaces.json` adds `NSPrintOperation`, `NSPrintInfo` and the `CGPDF` functions with Apple doc provenance; `blueprint run build -- host --reproduce` passes.
- [ ] `models/print_job.qnt` (every invariant and witness above) and `host/tests/PrintJobModelTests.swift` pass in plain, ASan, and TSan runs.
- [ ] `tests/star/print/correctness.roc`, `tests/apps/windows` print/export specs, and Contacts print specs pass.
- [ ] `docs/desktop.adoc`, `docs/services.adoc`, `docs/grants.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/Print.roc`, `roc-native-windows/host/src/print.rs`.
- https://developer.apple.com/documentation/appkit/nsprintoperation
- https://developer.apple.com/documentation/appkit/nsprintinfo
- https://developer.apple.com/documentation/appkit/nsprintinfo/attributekey
- https://developer.apple.com/documentation/appkit/nsprintoperation/runmodal(for:delegate:didrun:contextinfo:)
