---
title: Print a document from the app
area: desktop
kind: feature
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Record the platform's wire numbers in one chapter of the manual", "Add Grants and refuse services an app did not declare", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Hold files by descriptor and raise the handle cap to 4096", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [host/effects/Print.swift, host/tests/PrintTests.swift, docs/architecture-services.adoc]
---

Printing is built: `Print`, the job builder, the panel, the pages, the steps of a spec, and Print… in Contacts. [Print](../../docs/services.adoc#print) and [Printing](../../docs/architecture-services.adoc#printing) describe it. No test here opens the real print panel, because a print that should save a file can reach a printer. So what only the real panel can show is left.

## The trial

With the user's agreement, on their Mac, in Contacts with a list of a few pages. **A real printer can be behind the panel.** Save a PDF only into a folder that exists. Find out:

- whether the panel comes as a sheet at once, and whether the window can be used after it has gone. The host takes the sheet that is attached as soon as `runModal` returns. If there is none, the window counts as covered until the whole job ends, and a quit gives no notice while it prints;
- whether "Save as PDF" keeps the print sheet until its save panel is answered;
- that the preview follows a change of paper, orientation and scale;
- that Cancel leaves no message, and that a print that fails before its first page is answered with `NotPrinted`;
- what a quit does while the panel is open;
- whether macOS itself tells the person of a print that failed;
- which threads draw, and how often the pages are asked for.

## Decisions

- **No print of a mounted view, no image pages and no PDF without the panel.** The panel saves a PDF already. A drawing surface is exported by "Export a drawing surface as a PNG or PDF file".
- **No drawings yet.** The first app that prints a chart brings the block with it: Harbourline.
- **No settings for margins, fonts or colours, and no Page Setup item.** The panel has the paper, the scale and the orientation.

## Acceptance Criteria

- [ ] The trial was made, and what it showed is fixed or in the manual.
- [ ] `PrintTests.anOperationSavesEveryPage`, the one test with a real print operation, has run in CI, where no printer is, and was not skipped.

## References

- https://developer.apple.com/documentation/appkit/nsprintoperation
- https://developer.apple.com/documentation/appkit/nsprintoperation/runmodal(for:delegate:didrun:contextinfo:)
- https://developer.apple.com/documentation/appkit/nsprintoperation/canspawnseparatethread
