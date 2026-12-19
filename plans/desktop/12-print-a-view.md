---
title: Print a mounted view and export it as PDF
area: desktop
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Record the platform's wire numbers in one chapter of the manual", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Print.roc, platform/main.roc, host/Print.swift, host/Views.swift, host/Drawing.swift, host/Files.swift, host/Simulated.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture.adoc, models/print_job.qnt, host/tests/, tests/star/print/, examples/business-dashboard, docs/desktop.adoc, docs/index.adoc, tests/apps/windows]
---

An app can print any part of its window through the macOS print panel, which also previews it and saves it as PDF, and can get the same pages as a PDF file with no panel. Today nothing in the host prints: there is no `NSPrintOperation` in `host/`, no print module in `platform/` (`platform/main.roc:25`), and the application menu has no Print item (`host/App.swift:130-139`).

## Proposed API

```roc
## Print part of the window. Requires `Grants.print`.
Print := [].{

	## Which way up the paper is.
	Orientation : [Portrait, Landscape]

	## How the view meets the paper. `FitWidth` scales it to the page's
	## width and runs on to as many pages as its height needs. `FitPage`
	## scales it onto one page. `ActualSize` keeps one point a point and
	## tiles across pages both ways.
	Fit : [FitWidth, FitPage, ActualSize]

	## `LightPaper` draws the view in the light appearance whatever the
	## window's is; `AsShown` keeps the window's.
	Appearance : [LightPaper, AsShown]

	## Page margins in points; 36 is half an inch.
	Margins := { top : U32 ?? 36, left : U32 ?? 36, bottom : U32 ?? 36, right : U32 ?? 36 }

	## What to print: the element named `target`, under the job name
	## `title`.
	ViewProps := {
		target : Str,
		title : Str,
		orientation : Orientation ?? Portrait,
		fit : Fit ?? FitWidth,
		margins : Margins ?? {},
		appearance : Appearance ?? LightPaper,
	}

	## A finished job: how many pages it had, and where the user sent
	## it from the print panel.
	Printed : { pages : U32, sent_to : [Printer, PdfFile, Preview] }

	## - `Cancelled`: the user closed the print panel.
	## - `TargetNotFound`: no mounted element has that name, or two do.
	## - `Failed`: the print system reported an error.
	PrintError : [NotGranted, Cancelled, TargetNotFound, Failed, Refused]

	## Name a mounted element for `Print.view`. The name must be unique
	## in the window.
	target : Str -> Engine.Attr(ctx)

	## Open the print panel as a sheet on the window, for the element
	## named `props.target` as it is when the request starts.
	view : ViewProps -> Engine.Ask(Printed, PrintError)

	## The same pages as a PDF file named `"<title>.pdf"`, with no
	## panel. Save it with `Files.save_file`, or keep it.
	export_pdf : ViewProps -> Engine.Ask(Engine.File, [NotGranted, TargetNotFound, Failed, Refused])
}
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

The module keeps Windows' name, `Print.target`, and the idea of naming a mounted element. `Print.scene` becomes `Print.view`, because what prints here is an AppKit view, and its props lose three fields.

`dialog` goes: macOS has one print panel, and it already has the preview Windows' `NativePreview` adds. `quality` goes: a view prints as vector drawing, so there is no raster resolution to cap. `doc_name` and `target_ref` become `title` and `target`.

`fit` replaces `scale`, with `FitWidth` as the default. AppKit paginates a view, so a tall report runs over several pages where Windows prints one scene on one page.

`Printed` reports where the job went in place of a copy count, which AppKit does not report. `PrinterUnavailable`, `SpoolFailed` and `Aborted` fold into `Failed`, since AppKit reports only success or failure.

`export_pdf` is new. Windows tells authors to import `roc-pdf` for a PDF without a dialog; on macOS the print system writes one.

## Host work

A new `host/Print.swift`, all on the main thread.

`Print.target(name)` is the attribute `print-target` on any element. The host finds the one node carrying the name and prints its `NSView`. For a scroll area it prints the document view, so the whole content prints and not the visible part.

`Print.view` builds an `NSPrintInfo` from the shared one (orientation, margins, and pagination: `FitWidth` is horizontal `fit` with vertical `automatic`, `FitPage` is `fit` both ways, `ActualSize` is `automatic` both ways), then an `NSPrintOperation(view:printInfo:)` with `jobTitle` set and `canSpawnSeparateThread` false, so the view draws on the main thread where it lives. It runs with `runModal(for:delegate:didRun:contextInfo:)` as a sheet on the window. The delegate callback answers: failure with a `cancel` job disposition is `Cancelled`, other failure is `Failed`, and success reports the operation's page count and the disposition (`spool`, `save` or `preview`).

`export_pdf` runs the same operation with the job disposition `save`, `NSPrintJobSavingURL` naming a temporary file, and both the print and progress panels off. The file becomes a handle, minted as a worker's built file is and removed when the handle is released (`host/Workers.swift:270`, `host/Workers.swift:296`).

For `LightPaper` the host sets the view's `appearance` to Aqua for the operation and restores it after. A drawing surface drawn by Metal does not draw into a print context, so during a print it draws with its Core Graphics renderer, which the host already has for specs (`docs/tool.adoc`, `ROC_SURFACE_RENDERER`).

One print runs at a time. A second request while a panel is up is refused by the engine's exclusivity policy and answers `Refused`. If the target is unmounted while the panel is up, the host ends the sheet and answers `TargetNotFound`, since the view the panel previews is no longer the app's. A cancelled request or a reload ends the sheet and answers nothing. The job's state is a value type, `PrintJob`, with the print operation behind a protocol, so a host test can drive it.

`Print.view` is a service request with Windows' kind 216 and answer tags 248 and 249; `export_pdf` takes a new kind. Both are recorded in the allocations chapter of "Record the platform's wire numbers in one chapter of the manual".

`host/interfaces.json` gains the AppKit classes `NSPrintOperation` and `NSPrintInfo` and the attribute key `NSPrintJobSavingURL`, plus whatever disposition constants the audit names. No new library.

The bundle declares nothing. The user confirms every job in the print panel; `export_pdf` shows nothing and writes only a temporary file. Under the hardened runtime no entitlement is needed. If the app is ever sandboxed, printing needs `com.apple.security.print`.

## Modelling

Quint: `models/print_job.qnt` covers a print job against the request that started it, the element it prints and the window that shows its panel.

- State: `job`, one of idle, panel up, running and finished; `request`, open, cancelled or answered; `target`, mounted or unmounted; `overridden`, whether the view's appearance and a surface's renderer are switched for print; `sheet`, attached or not; `generation`, the engine's; `answers`.
- Actions, named as `PrintJob`'s transitions are: `startView`, `startExport`, `userPrints`, `userCancels`, `didRun(success)`, `cancelRequest`, `unmountTarget`, `hideWindow`, `reload` and `quit`.
- Invariants: at most one job is not idle; each request is answered at most once, and never after `cancelRequest` or by an engine a reload replaced; `overridden` is false whenever the job is idle, so a cancel, a failure or a reload never leaves the window in the light appearance or a surface on the Core Graphics renderer; the sheet is attached only while the panel is up; a job whose target was unmounted never reaches `running`.
- Witness runs: `printTwoPagesTest`; `userCancelsTest`; `cancelRequestWhilePanelUpTest`, the sheet ends and nothing is answered; `unmountTargetWhilePanelUpTest`, the answer is `TargetNotFound`; `reloadWhilePanelUpTest`; `failureRestoresAppearanceTest`; `secondRequestRefusedTest`.

Closing the window while the panel is up is not an action: a window showing a sheet is never sent a close request, which `models/window_ownership.qnt` already checks (`invNoCloseRequestUnderSheet`).

`host/tests/PrintJobModelTests.swift` replays traces the model generates, restates the witness runs as cases of the same name, and runs a seeded walk, over a recording print operation.

The model is replay only: every transition is on the main thread. The operation runs with `canSpawnSeparateThread` false, so the view draws and the `didRun` callback arrives there.

roc-star: a new family, `tests/star/print/`, over the staged `Print` module. `correctness.roc`: `ViewProps` encode to bytes that a decoder in the suite reads back to the same target, title, orientation, fit, margins and appearance; a title over its bound is refused with no request built; each answer decoder answers a tag for any bytes, and a `Printed` never decodes with zero pages. It has no `perf.roc`: a request is a fixed record with two short texts, so nothing grows.

## Tests

A spec shows no panel and needs no printer. `(stub-print ok)`, `(stub-print cancelled)` or `(stub-print failed)` stages the answer to the next `Print.view`; with none staged the request stays pending, as it would with the panel up. With `ok` the host runs the real operation to a temporary PDF, so the view's drawing and pagination are exercised and the page count is real. A spec run fixes the paper at US Letter, 612 by 792 points, so the count is the same on every machine. `export_pdf` runs for real in a spec.

`(expect-printed "Sensor Readings" :pages 2)` holds when the last job had that title and page count.

A spec in Harbourline prints the screen in view and exports it. The fixture `tests/apps/windows` gains a tall printable view, and its spec covers a one-page view, a tall view that paginates, a cancel, an unknown target, a target unmounted with the request pending, and an export whose file is then saved.

## Documentation

`docs/desktop.adoc` is the "Work with the desktop" how-to chapter this area adds. The first of its issues to land creates it and includes it in `docs/index.adoc` at its row in the chapter map.


- `docs/desktop.adoc`, "Print a view or save it as a PDF" (how-to): name a target, send `Print.view` from a Print… command, and offer "Export as PDF…" with `Print.export_pdf` and a save, with Harbourline's screen in view as the code. It walks through printing a screen to the panel's preview and exporting one to the Desktop, and says how to lay a view out for paper: `FitWidth` for a report that runs over pages, `FitPage` for a card.
- `platform/Print.roc`, doc comments (reference): that the user confirms every job in the system's panel and can cancel; what each `Fit` does; that a scroll area prints its whole content while a `table_list` prints only the rows it has drawn; that `LightPaper` is the default and why; that one job runs at a time; and that an exported PDF is a file handle.
- `docs/specs.adoc`, "Steps" and "Expectations" (reference): `stub-print` and `expect-printed`, and the fixed paper size.
- `docs/architecture.adoc`, "Effects and threads" (explanation): the operation, the sheet and the renderer switch for drawing surfaces, with a Mermaid state diagram of a job from idle through panel up and running to finished, and the three ways it ends early.
- `docs/wire-numbers.adoc`, "Service kinds" and "Service answer tags" (reference): 216, 248, 249 and the new kind.

Release notes: "New module `Print`: print a mounted view through the system's print panel, or export it as a PDF, behind `Grants.print`."

## Examples

Harbourline (`examples/business-dashboard`) carries it. The screen in view gains Print… and "Export as PDF…", which give that screen's plot and table on a page with the screen's name as a heading. Print… is File > Print with Command-P. The use is written by whichever of this issue and "Add Harbourline, the one example that reads data from plots, maps and tables" lands second, and until then this issue is covered by its fixture.

A reader learns from the code how one mounted element is both the screen in the window and the page on paper, named once with `Print.target`, and how a cancelled panel differs from a failure in the answer. Comments say which prop to change for a landscape page. Harbourline's `README.md` gains one line that links to the how-to. Pagination of a tall view, a missing target and a target unmounted mid-job have no place in a dashboard and ship in the fixture `tests/apps/windows`.

## Open questions

- A `table_list` draws only its window of rows (`platform/Ui.roc:319-335`), so printing one prints the rows on screen. I recommend documenting that limit here and printing long tables with "Print a document of several pages", or a layout made for print.
- Whether the Print menu item (Command-P) belongs here. I recommend no item here: the app adds a Print… command to its File menu with "Declare an app's commands and menus with Ui.menu_bar", and that command's handler calls `Print.view`.
- Whether a spec should check what is on a page, as Windows' `expect-print-pixel` does. I recommend the page count alone. Reading a PDF's text or pixels back needs PDFKit, a new library in the catalog, and a spec can already check the same view in the window.

## References

- Windows: `platform/Print.roc`, `host/src/print.rs`, `host/crates/host-desktop/src/print_layout.rs`, `docs/guide-desktop-integration.adoc` ("Native Windows printing").
- https://developer.apple.com/documentation/appkit/nsprintoperation
- https://developer.apple.com/documentation/appkit/nsprintinfo
- https://developer.apple.com/documentation/appkit/nsprintinfo/attributekey for `jobSavingURL`.
- https://developer.apple.com/documentation/appkit/nsprintoperation/runmodal(for:delegate:didrun:contextinfo:)
