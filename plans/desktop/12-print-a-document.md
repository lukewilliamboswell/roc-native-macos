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

The first part is built: `Print.of`, `Print.rows` and `Print.show`, `Grants.print`, the panel, the pages, and the steps of a spec. [Print](../../docs/services.adoc#print) and [Printing](../../docs/architecture-services.adoc#printing) describe it. What follows is what is left.

## Proposed API

```roc
	## In a task's job: a builder, used like `Files.build!`. Append blocks,
	## then `finish!` it into a document that the job can answer with. A job
	## that fails or is stopped leaves no document. `show` can also answer
	## `DiskFull` for it.
	build! : {} => Builder
	append! : Builder, List(Block) => Try({}, [TooLarge, ..])
	finish! : Builder => Document
```

A job reads its rows and appends them as Contacts' export does, and a read error ends the job. So a document is either whole or not there. Rows appended with the same headings, shares and alignments go on with the same table.

## Host work

A builder is a `Files` builder inside, so the bytes are in a temporary file in the folder of the run. The file goes when the job is cancelled, when the disk is full and when the app quits, as every such file does. Preparing reads that file once. The texts stay in the file, and memory holds their widths and places.

**Found while building the first part: a print that should save a file can reach a printer.** When the folder of the file does not exist, AppKit changes the job from "save" to "print", sends it to the default printer and reports success. This printed three test documents on a real printer. So no spec and no bench makes a print operation, and every tested program starts without a print server in reach. The bench of this plan keeps to that: it prints through `(print-to-pdf)`. The one host test with a real operation has not run yet. It runs only on a Mac that has no printer, so first in CI.

## Modelling

None. One job prints at a time from a value that never changes, and the queue for panels is the one that exists.

## Tests

A host test checks that a cancelled job, a full disk and a quit leave no file. `tests/star/print/correctness.roc` checks the encoding: blocks that are appended in pieces give the same document as blocks appended at once.

## Documentation

`docs/desktop.adoc`, "Print a document", gets a list from a job, and `docs/services.adoc`, "Print", the builder.

## Examples

Contacts gets File > Print… with Command-P. In the list it prints the contacts in the order and with the filter that the person sees when they press it, also if they type on. A job makes the document. The window shows that it is being prepared, with a way to stop it, and says how many contacts were left out because they could not be read. In an open card it prints the card with `Print.of`.

## Decisions

- **No print of a mounted view, no image pages and no PDF without the panel.** The panel saves a PDF already. A drawing surface is exported by "Export a drawing surface as a PNG or PDF file".
- **No drawings yet.** The first app that prints a chart brings the block with it: Harbourline.
- **No settings for margins, fonts or colours, and no Page Setup item.** The panel has the paper, the scale and the orientation.
- **Two ways to make a document.** A card needs no job. A list that grows does.

## Performance

- **What can grow:** the rows of a document, its pages, and the length of a text.
- **Record:** `bench/print` with documents of about 10, 100 and 1,000 pages in which every text wraps, printed with `(print-to-pdf)`, with one change of paper.
- **Expected cost:** one turn to ask and one to answer. Words measured (`print-word`) and pages drawn (`print-page`) grow in proportion to the document. The work on the main thread is the same at every size while a job prints. A change of paper measures nothing.
- **Look for:** a page drawn on the main thread after the panel has closed, a word measured twice, all pages laid out again for each page of the preview, and a job that holds all of its rows.
- **Queries:** `effects` with its counts, `slow_ticks` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The builder is as proposed.
- [ ] With the user's agreement to see the panel on their Mac, it was tried there by hand at 1,000 pages: the preview, a change of paper, orientation and scale, a saved PDF, and a cancel. The app hears `Canceled` for a cancel and `NotPrinted` for a print that fails before its first page. It is known whether macOS itself tells of a print that failed, and whether "Save as PDF" ends the sheet of the panel before it asks for the file, and that the panel is a sheet of the window as soon as `runModal` returns. The threads that drew and how often the pages were asked for are known.
- [ ] The specs, host tests and star suite pass, also in CI. There the host test with a real print operation has run and not been skipped.
- [ ] `bench/print` passes at its three sizes: words measured and pages drawn are `linear`, and the work of the main thread is `constant`.
- [ ] No temporary file is left after a cancel, a full disk or a quit.
- [ ] The documentation above is in place, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks.

## References

- https://developer.apple.com/documentation/appkit/nsprintoperation
- https://developer.apple.com/documentation/appkit/nsprintoperation/runmodal(for:delegate:didrun:contextinfo:)
- https://developer.apple.com/documentation/appkit/nsprintoperation/canspawnseparatethread
- https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.print
