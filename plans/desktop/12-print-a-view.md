---
title: Print a mounted view and export it as PDF
area: desktop
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Record the platform's wire numbers in one chapter of the manual", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Print.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/app/Grants.swift, host/effects/Print.swift, host/effects/Effects.swift, host/elements/ElementKind.swift, host/drawing/Drawing.swift, host/effects/Files.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/ui.adoc, docs/grants.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/desktop.adoc, docs/index.adoc, docs/search-config.tsv, models/print_job.qnt, host/tests/PrintJobModelTests.swift, tests/star/print/, examples/contacts, tests/apps/windows]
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
	## - `Failed`: printing failed or the target produced zero pages.
	PrintError : [NotGranted, Cancelled, TargetNotFound, InvalidOptions(OptionProblem), Failed, Refused]

	## Error for `export_pdf`. `TooManyHandles` means no free file-handle
	## slot was available for the generated PDF.
	ExportError : [NotGranted, TargetNotFound, InvalidOptions(OptionProblem), TooManyHandles, Failed, Refused]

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

Error `u8` codes on tag `249`: `1` `Cancelled`, `2` `TargetNotFound`, `3` `Failed`, `4` `TooManyHandles`.

Execution on `@MainActor`:

- `Print.target(name)` sets attribute `"print-target"` (handled in `ElementKind` / base attribute application). `PrintService` scans mounted nodes for `"print-target" == props.target`: if 0 or >= 2 nodes match, or if the target's printable `NSView` has `bounds.width <= 0 || bounds.height <= 0`, it answers `TargetNotFound` or `Failed` immediately without opening a panel. For `ui-scroll` (`NSScrollView`), printing uses `scrollView.documentView` so the entire scrolled document prints rather than just the clipped viewport.
- **Synchronous PDF snapshot before `NSPrintOperation`**: Before opening any print sheet or running `export_pdf`, `PrintService` captures the target view's PDF snapshot synchronously on `@MainActor` via `dataWithPDF(inside: printableView.bounds)`. When `LightPaper` is selected, it runs the brief capture inside `NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance` (with any scoped view appearance and `DrawingSurface` Core Graphics fallback restored immediately in milliseconds before any sheet opens). `NSPrintOperation` then prints a snapshot `NSView` backed by that captured PDF data (`NSPDFImageRep` drawn with `respectFlipped: true`). This never leaves a Dark Mode user window flashed or stuck white while the Print sheet sits open, and makes unmounting or mutating the target view mid-panel harmless.
- For `export_pdf`, `PrintService` reserves a `pageHandles` slot up front (`TooManyHandles` if `pageHandles.free == 0`), sanitizes `/` and `:` in `title` to `-` for the `FileEntry.name`, writes to a `TempFile` (cleaned up on handle release), and sets `jobDisposition = .save`, `NSPrintJobSavingURL`, `showsPrintPanel = false`, and `showsProgressPanel = false`. `PrintService` starts `export_pdf` via `Host.post` outside `Host.apply` so its synchronous `didRun` callback never re-enters `Host.apply` (and a same-batch `CANCEL` cancels before running).
- `PrintService` builds an `NSPrintInfo` (orientation, margins, horizontal/vertical pagination from `Fit`), sets `canSpawnSeparateThread = false` (so AppKit draws synchronously on `@MainActor`), stores a dedicated `@objc` `PrintDelegate` instance in `PrintService`'s strong retained set until `printOperationDidRun(_:success:contextInfo:)` fires (because `NSPrintOperation` holds its `delegate` unretained / `assign`), and calls `NSPrintOperation.runModal(for: windowHost.window, delegate: delegate, didRun: #selector(PrintDelegate.printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)` on the target node's `WindowHost` (`host.window(of: targetNode)`).
- Only one print job runs at a time; a second request while busy answers `Refused`. Because `runModal(for: ...)` runs as a window sheet, `TurnQueue` remains active: because the target view was already captured to a PDF snapshot before the sheet opened, unmounting the target element while the panel is open is harmless and does not corrupt or abort the print job. If `CANCEL` arrives or `reload()` runs, `PrintService` ends the sheet, sets `delegate.cancelled = true`, releases any reserved handle slot, and answers nothing, while **keeping `PrintDelegate` strongly retained in `PrintService`'s retained set until `printOperationDidRun(_:success:contextInfo:)` actually fires** (preventing a use-after-free on `NSPrintOperation`'s unretained `delegate` pointer).
- In `printOperationDidRun(_:success:contextInfo:)`, `PrintService` removes `PrintDelegate` from its retained set. If `delegate.cancelled == true`, it answers nothing and returns immediately. Otherwise, when `showsPrintPanel == true`, AppKit leaves `jobDisposition` at `.spool` on Cancel (NOT `.cancel`), so `success == false` maps to `Cancelled`; when `showsPrintPanel == false` (`export_pdf`), `success == false` maps to `Failed`. If `pageCount == 0`, answer `Failed`; else answer `Printed` (`pages: pageCount`, `sent_to` mapped from `.spool` / `.save` / `.preview`) or `ExportedPdf` (minting the temp PDF handle into the reserved slot).

`PrintJob` sits behind a `PrintOperation` protocol for unit/model testing. `host/interfaces.json` adds AppKit `NSPrintOperation`, `NSPrintInfo`, `NSPrintJobSavingURL`, and `NSPDFImageRep` (`_OBJC_CLASS_$_NSPDFImageRep`, plus disposition constants named by `nm -u` audit) with Apple doc provenance. No `Info.plist` key or user prompt is required (sandboxed apps later add `com.apple.security.print` in "Let an app opt in to the App Sandbox").

## Modelling

Quint: `models/print_job.qnt` covers a print/export job against cancellation, target unmount, window hiding, and reload.

- State: `job` (`Idle`, `PanelUp`, `Running`, `Finished`), `request` (`Open`, `Cancelled`, `Answered`), `target` (`Mounted`, `Unmounted`), `captured` (snapshot captured before panel), `overridden` (brief capture appearance/renderer override active), `sheet` (`Attached`, `Detached`), `reservedSlot`, `generation`, `answers`.
- Actions matching `PrintJob` transitions: `startView`, `startExport`, `userPrints`, `userCancels`, `didRun(success, pageCount)`, `cancelRequest`, `unmountTarget`, `hideWindow`, `reload`, `quit`.
- Invariants: `invAtMostOneActiveJob`, `invAtMostOneAnswerAndNotAfterCancelOrReload`, `invAppearanceRestoredBeforePanel` (`overridden == false` whenever `job != Idle` reaches `PanelUp` and whenever `job == Idle`, including after failure/cancel/reload), `invSheetAttachedOnlyWhilePanelUp`, `invCapturedBeforePanel` (no panel opens without a completed snapshot; target unmount after capture never aborts the snapshot job), `invPrintedPagesPositive`, `invReservedSlotBalanced`.
- Witness runs: `printTwoPagesTest`, `userCancelsTest`, `cancelRequestWhilePanelUpTest`, `unmountTargetWhilePanelUpPrintsSnapshotTest`, `reloadWhilePanelUpTest`, `failureRestoresAppearanceTest`, `secondRequestRefusedTest`.

(`invNoCloseRequestUnderSheet` in `models/window_ownership.qnt` already prevents closing a window while a print sheet is attached.)

`host/tests/PrintJobModelTests.swift` replays Quint-generated traces, restates the witnesses, and runs a seeded walk over a recording `PrintOperation` double. Replay-only: `canSpawnSeparateThread = false` keeps drawing and `didRun` on `@MainActor`.

roc-star: new family `tests/star/print/` over `Print`. `correctness.roc` checks `ViewProps` wire encode/decode round-trip, local `InvalidOptions` validation (empty/oversized `target` and `title`, margin > 288), total answer decoding over arbitrary bytes, and that `Printed` never decodes with `pages == 0` (fixed-size request, no `perf.roc` workload needed).

## Tests

Spec steps and expectations in `cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, and `host/driver/{Spec,Simulated}.swift`:

- `(stub-print ok)`, `(stub-print cancelled)`, or `(stub-print failed)` stages the next `Print.view` response (with `ok`, the host runs the real `NSPrintOperation` against a US Letter 612x792 pt paper size into a temporary PDF so pagination and page counts are real and deterministic across machines). `export_pdf` always runs for real.
- `(expect-printed "Sensor Readings" :pages 2)` checks the title and page count of the last print job.

Contacts (`examples/contacts`) tests printing and exporting the selected contact card. `tests/apps/windows` tests a one-page view, a tall multi-page view, panel cancel (including verifying `showsPrintPanel == true` + `success == false` with `.spool` disposition maps to `Cancelled`), missing target, duplicate target name (`TargetNotFound`), zero-size view (`Failed`), target unmounted while panel is up (succeeding harmlessly from the captured snapshot), `NotGranted`, and saving an exported PDF handle (started via `Host.post` without re-entering `Host.apply`).

## Documentation

- `docs/desktop.adoc`, "Print a view or save it as a PDF" (how-to): mark a target with `Print.target`, print with `Print.view`, export and save with `Print.export_pdf` + `Files.save_file`, and choose `FitWidth` vs `FitPage`.
- `docs/services.adoc` ("Print") and `platform/Print.roc` doc comments: document props, bounds (target 128 B, title 256 B, margins 288 pt), `ui-scroll` full-document printing vs `ui-table-list` visible-window caveat, `LightPaper`, single-job exclusivity, and `Grants.print` (plus `Grants.files` when saving the PDF handle).
- `docs/grants.adoc`: add `Grants.print`.
- `docs/specs.adoc`, "Steps" and "Expectations": document `stub-print`, `expect-printed`, and fixed US Letter 612x792 pt paper size.
- `docs/architecture-services.adoc`, "Print": explain `NSPrintOperation` sheet modal lifecycle, `TurnQueue` interaction, surface CG fallback, and Mermaid state diagram from `Idle` to `Finished`.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `216`, `218` and answer tags `248..250`.
- `docs/search-config.tsv`: add `Print` entries.

Release notes: "New module `Print`: print a mounted view via the macOS print panel or export it as PDF behind `Grants.print`."

## Examples

Contacts (`examples/contacts`) adds File > Print… (`Command-P`) and "Export as PDF…" for the selected contact card using `Print.target`. Pagination edge cases, missing/duplicate targets, and unmount-while-open live in `tests/apps/windows`. Contacts' `README.md` adds a link to the how-to. (Harbourline adopts `Print.view` when it lands in Milestone 7.)

## Decisions

- **Capture a PDF snapshot before opening `NSPrintOperation`**: Capturing via `dataWithPDF(inside:)` under `NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance` (and brief CG rendering for `DrawingSurface`) before opening the sheet restores the window's appearance in milliseconds so Dark Mode windows never sit white behind the Print sheet, and isolates the print job from mid-panel target unmounts.
- **Map `showsPrintPanel == true` + `success == false` in `didRun` to `Cancelled`**: AppKit leaves `jobDisposition` at `.spool` rather than `.cancel` when the user cancels the print panel, so checking `jobDisposition == .cancel` misreports Cancel as `Failed`.
- **Retain `PrintDelegate` in `PrintService`'s retained set until `didRun` fires and defer `export_pdf` via `Host.post`**: `NSPrintOperation.runModal` holds its `delegate` unretained (`assign`), and `showsPrintPanel == false` invokes `didRun` synchronously. On `CANCEL` or `reload()`, setting `delegate.cancelled = true` and releasing any reserved handle slot while keeping `PrintDelegate` in `PrintService`'s retained set until `printOperationDidRun(_:success:contextInfo:)` actually fires (where `didRun` sees `cancelled == true`, answers nothing, and removes it) prevents use-after-free crashes, and starting `export_pdf` via `Host.post` prevents `Host.apply` re-entrancy.
- **Document `Ui.table_list` printing only its materialized window of rows**: `Ui.table_list` materializes only visible rows for O(visible) scrolling; printing full long tables uses "Print a document of several pages" or a dedicated print layout.
- **Keep `Command-P` / File > Print… in the app via `Ui.menu_bar`**: Menu items belong in `Ui.menu_bar` rather than hardcoded in `Print`, so the app binds `Command-P` directly to its `Print.view` effect plan.
- **Verify specs by deterministic page count without linking `PDFKit`**: Checking rendered page count on fixed 612x792 pt US Letter paper verifies layout pagination without adding `PDFKit` to `host/interfaces.json`.

## Performance

- **What can grow:** Views and height of the printed target, pages, and nodes scanned to find `print-target`. Updates and ordinary turns must not pay for targets that are not being printed.
- **Record:** Contacts' print specs, and a scenario in `bench/app` that exports a target of 1, 16 and 128 pages.
- **Expected cost:** 1 turn to ask and 1 to answer, one snapshot capture and one pass over the nodes for each job, and no attribute applied to the window's views to print them. The work and the PDF's size grow linearly with the pages. No timer, and nothing while the panel is open.
- **Look for:** A capture or a scan repeated for preview changes, the PDF data copied for each page, a whole window relayout for the appearance change, and the main thread held while a long document is rendered.
- **Queries:** `effects` for the time from request to answer, `slow_ticks`, `syncs` and `resources`. No count records pages or PDF bytes, so record them.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Print.roc` and `platform/Grants.roc` expose `Orientation`, `Fit`, `Appearance`, `Margins`, `ViewProps`, `Destination`, `Printed`, `OptionProblem`, `PrintError`, `ExportError`, `target`, `view`, `export_pdf`, and `Grants.print`, enforcing all option bounds locally.
- [ ] `host/effects/Print.swift` registers `SERVICE_FX` `216` and `218` with `Authority.grant(.print, denied: .answer([253]))`, captures the target view's PDF snapshot (`dataWithPDF(inside:)`) synchronously on `@MainActor` before opening `NSPrintOperation` (applying `LightPaper` via `NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance` and brief CG surface rendering, restored immediately before any sheet opens so Dark Mode windows never sit white and mid-panel target unmount is harmless), maps `showsPrintPanel == true` + `success == false` in `didRun` to `Cancelled`, strongly retains its `@objc` `PrintDelegate` in `PrintService`'s retained set (passing `contextInfo: nil` and exact `@objc` selector signature) until `printOperationDidRun(_:success:contextInfo:)` actually fires (on `CANCEL`/`reload()`, setting `delegate.cancelled = true` and releasing any reserved handle slot without freeing `PrintDelegate` early, so `didRun` answers nothing and removes it cleanly with no UAF), starts `export_pdf` via `Host.post` outside `Host.apply`, reserves handle slots for `export_pdf`, and rejects zero-page/zero-size/duplicate targets.
- [ ] `host/interfaces.json` adds `NSPrintOperation`, `NSPrintInfo`, `NSPrintJobSavingURL`, and `NSPDFImageRep` (`_OBJC_CLASS_$_NSPDFImageRep`) with Apple doc provenance; `blueprint run build -- host --reproduce` passes.
- [ ] `models/print_job.qnt` (all 7 invariants and 7 witnesses) and `host/tests/PrintJobModelTests.swift` pass in plain, ASan, and TSan runs.
- [ ] `tests/star/print/correctness.roc`, `tests/apps/windows` print/export specs, and Contacts print specs pass.
- [ ] `docs/desktop.adoc`, `docs/services.adoc`, `docs/grants.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/Print.roc`, `roc-native-windows/host/src/print.rs`.
- https://developer.apple.com/documentation/appkit/nsprintoperation
- https://developer.apple.com/documentation/appkit/nsprintinfo
- https://developer.apple.com/documentation/appkit/nsprintinfo/attributekey
- https://developer.apple.com/documentation/appkit/nsprintoperation/runmodal(for:delegate:didrun:contextinfo:)
