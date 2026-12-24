---
title: Print a document from the app
area: desktop
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Record the platform's wire numbers in one chapter of the manual", "Add Grants and refuse services an app did not declare", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Hold files by descriptor and raise the handle cap to 4096", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Print.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/app/Grants.swift, host/core/PrintLayout.swift, host/effects/Print.swift, host/effects/Effects.swift, host/effects/Files.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, host/PROVENANCE.md, host/tests/PrintTests.swift, cli/Entitlements.roc, cli/Meta.roc, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Meta.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, bench/print, examples/contacts, tests/apps/windows, tests/star/print/, docs/services.adoc, docs/security.adoc, docs/desktop.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/search-config.tsv]
---

A person presses Command-P and sees the document they have open in the print panel of macOS. There they choose a printer, the pages and the paper, or save it as a PDF. Today no app on this platform can print.

An app describes its document for paper: headings, paragraphs and tables. It does not print its window, because a mounted view has only the rows that are in sight, and its colours and widths are made for a screen.

## Proposed API

```roc
## Print a document through the print panel of macOS. Requires `Grants.print`.
Print := [].{

	## What a document is made of, from top to bottom. A `Text` breaks its
	## lines at the width of the page and goes on to the next page.
	Block := [Heading(Str), Text(Str), Table(..), PageBreak]

	## One column of a table: its heading, how it reads its cell from a row,
	## its share of the width, and where its texts stand.
	Column(row) := {
		heading : Str,
		cell : row -> Str,
		share : U32 ?? 1,
		align : [Leading, Center, Trailing] ?? Leading,
	}

	## Rows of a table. The headings repeat at the top of each page. Rows that
	## follow directly with the same headings, shares and alignments go on with
	## the same table, so a job can append a few at a time. With no rows, the
	## headings still print.
	rows : List(Column(row)), List(row) -> Block

	## A finished document. It never changes.
	Document :: ..

	## A short document, made on the page. `show` answers `TooLarge` when it
	## has more than 256 KiB: make a document that grows in a job.
	of : List(Block) -> Document

	## In a task's job: a builder, used like `Files.build!`. Append blocks,
	## then `finish!` it into a document that the job can answer with. A job
	## that fails or is stopped leaves no document.
	build! : {} => Builder
	append! : Builder, List(Block) => Try({}, [TooLarge, ..])
	finish! : Builder => Document

	## Show the print panel over the window. `title` names the job, stands in
	## the header of each page and is the name that a saved PDF starts with.
	## `Printed` says that macOS took the job or saved the PDF, and not that
	## paper came out.
	show : Document, { title : Str, orientation : [Portrait, Landscape] ?? Portrait } -> Engine.Ask([Printed, Canceled], [NotGranted, TooLarge, DiskFull, Unavailable, Refused])
}
```

A cell belongs to its column, so a row can't have the wrong number of cells. A job reads its rows and appends them as Contacts' export does, and a read error ends the job. So a document is either whole or not there. An empty document prints one empty page with its header.

## Host work

**The document** is bytes in one encoding, which `Print.roc` writes and `host/core/PrintLayout.swift` reads. A builder is a `Files` builder inside, so the bytes are in a temporary file in the folder of the run. The file goes when the job is cancelled, when the disk is full and when the app quits, as every such file does. `Print.of` stops encoding at its limit.

**Preparing.** After `show`, a queue reads the document once and measures the words of each text with Core Text. The texts stay in the file, and memory holds their widths and places. All colours are fixed, black on white, so the appearance of the window never reaches the paper.

**The layout is a pure function** from the prepared document and the paper settings (paper, printable area, orientation and scale) to an immutable value. It breaks lines by adding up the stored widths, so a new paper is arithmetic, also when every text wraps. AppKit may ask for the pages on either thread, so the value is kept behind a `Mutex` with the settings it was made for. A row stays whole unless it is taller than a page. Then it goes on at the top of the next page, and nothing is cut off. A word wider than its column breaks inside the word.

**Drawing.** The panel is a sheet: `NSPrintOperation.runModal(for:delegate:didRun:contextInfo:)` with `canSpawnSeparateThread` over one flipped view. Every method that the view overrides is `nonisolated` and reads only the immutable layout. It draws only the page asked for, which it knows from the rectangle, because `NSPrintOperation.current` belongs to the main thread. So the app goes on taking turns. AppKit may draw the preview on the main thread, one page at a time. macOS adds the header and footer with the title, the date and the page number. The operation, the view and the delegate are released on the main thread.

**Order and end.**

- The panel waits in the one queue that the file panels have, so no Command-P is lost and two panels never meet on a window. The queue moves out of `FileService`. One job prints at a time.
- No callback says that the person pressed Print, because `didRun` comes when the whole job ends. The end of the sheet is that moment: the window can be used and closed again, and a quit no longer waits for an answer but for the job.
- `didRun` comes on another thread and returns through `MainActorHop.post`. `Canceled` and a failure are told apart by the operation's own `jobDisposition`.
- macOS has no public call that closes an open print panel, so the panel stays until the person answers it, and Print then prints the document. When the element that asked is gone, or the app was reloaded, nobody gets the answer. A window waits for its panel before it closes, as for any sheet. A request that still waits in the queue leaves it.

`Print.show` is an `SERVICE_FX` request of kind `216` with the answers `248` and `249`. `217` to `219` and `250` become free. `print` joins `SandboxGrant` in `cli/Meta.roc` and `cli/Entitlements.roc`, where it gives `com.apple.security.print`. `host/interfaces.json` gains the AppKit and Core Text symbols that the audit of the build names.

## Modelling

None. One job prints at a time from a value that never changes, and the queue for panels is the one that exists.

## Tests

The steps of a spec act at the panel's edge, with the same document, layout and drawing behind them as in the app. The job goes to a file on a paper, margins and locale that the spec fixes, and needs no printer. If macOS refuses it for want of one, the step fails with a sentence that says so.

- `(print-to-pdf)` answers the panel as a person who saves a PDF, with `:paper` `letter` or `a4`. `(cancel-print)` and `(fail-print)` answer it in the other two ways.
- `(expect-page 2 "…")` finds a text on a page of the last job, without the header's date, and `(expect-printed "Title")` finds the job's title. `:pages` compares the exact number. It is for documents that break their pages themselves, because the system font can change with macOS.

Specs of `tests/apps/windows` check what the pages say, never a picture: an empty document, a table without rows, a row that is one line taller than a page, a word wider than its column, a text from right to left, emoji, headings that repeat on page 2, each row once, a second Command-P while the panel is open, an element that goes while it is open, and the refusals. A host test checks that the layout is the same from two threads, that a cancelled job, a full disk and a quit leave no file, and that a PDF that can't be written is a failure and not `Canceled`. It reads pages with PDFKit, which only the tests link.

`tests/star/print/correctness.roc` checks the encoding: blocks that are appended in pieces give the same document as blocks appended at once.

## Documentation

- `docs/desktop.adoc`, "Print a document" (how-to): the menu item with `Ui.command_key("p")`, a card with `Print.of`, and a list from a job.
- `docs/services.adoc`, "Print": the module, its limits, what `Printed` means, that the PDF has no accessibility tags, and in one sentence why a document is described and not taken from the window.
- `docs/security.adoc`: `Grants.print` and its entitlement.
- `docs/specs.adoc`, `docs/wire-numbers.adoc`, `docs/architecture-services.adoc` and `docs/search-config.tsv`.

## Examples

Contacts gets File > Print… with Command-P. In the list it prints the contacts in the order and with the filter that the person sees when they press it, also if they type on. A job makes the document. The window shows that it is being prepared, with a way to stop it, and says how many contacts were left out because they could not be read. In an open card it prints the card with `Print.of`.

## Decisions

- **No print of a mounted view, no image pages and no PDF without the panel.** The panel saves a PDF already. A drawing surface is exported by "Export a drawing surface as a PNG or PDF file".
- **No drawings yet.** The first app that prints a chart brings the block with it: Harbourline.
- **No settings for margins, fonts or colours, and no Page Setup item.** The panel has the paper, the scale and the orientation.
- **Two ways to make a document.** A card needs no job. A list that grows does.

## Performance

- **What can grow:** the rows of a document, its pages, and the length of a text.
- **Record:** `bench/print` with documents of about 10, 100 and 1,000 pages in which every text wraps, printed to a PDF, with one change of paper.
- **Expected cost:** one turn to ask and one to answer. Words measured (`print-word`) and pages drawn (`print-page`) grow in proportion to the document. The work on the main thread is the same at every size while a job prints. A change of paper measures nothing.
- **Look for:** a page drawn on the main thread after the panel has closed, a word measured twice, all pages laid out again for each page of the preview, and a job that holds all of its rows.
- **Queries:** `effects` with its counts, `slow_ticks` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Print.roc` and `Grants.print` are as proposed, and an app without the grant gets `NotGranted`.
- [ ] With the user's agreement to see the panel on their Mac, it was tried there by hand at 1,000 pages: the preview, a change of paper, orientation and scale, a saved PDF, and a cancel. The threads that drew and how often the pages were asked for are known.
- [ ] The specs, host tests and star suite above pass, also on `macos-15` in CI, which has no printer.
- [ ] `bench/print` passes at its three sizes: words measured and pages drawn are `linear`, and the work of the main thread is `constant`.
- [ ] No temporary file is left after a cancel, a full disk or a quit.
- [ ] The documentation above is in place, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks.

## References

- https://developer.apple.com/documentation/appkit/nsprintoperation
- https://developer.apple.com/documentation/appkit/nsprintoperation/runmodal(for:delegate:didrun:contextinfo:)
- https://developer.apple.com/documentation/appkit/nsprintoperation/canspawnseparatethread
- https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.print
