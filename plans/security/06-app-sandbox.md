---
title: Let an app opt in to the App Sandbox
area: security
kind: feature
size: S
depends_on: ["Add Grants and refuse services an app did not declare", "Put the file picker, drop zone and Save behind Grants.files", "Make a Developer ID app ignore the ROC_ development variables", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [host/effects/FileWriter.swift, host/effects/Files.swift, host/workers/HostedSqlite.swift, host/core/TemporaryPath.swift, tests/apps/sandbox, scripts/bundle.roc, .github/workflows/deep.yml, docs/security.adoc, docs/ship.adoc]
---

`sandbox` in `macos.json` signs a packaged app into the App Sandbox, and the host compares it with the grants at every start. What is left is to run an app there once and to mend what fails. Nothing in this repository has yet run inside the sandbox.

## Proposed API

None. The manual describes `sandbox` in [Put it in the App Sandbox](../../docs/ship.adoc#app-sandbox) and [The App Sandbox](../../docs/security.adoc#the-app-sandbox).

## Host work

`tests/apps/sandbox` puts every question to one build. The first start of a sandboxed app makes a container in the person's `~/Library/Containers`, and a container belongs to one signature. So the app starts only on a Mac that is thrown away, or once with the consent of the person whose Mac it is.

The Deep workflow sets `ROC_SANDBOX_START`, and the `bundle` stage then runs the spec `places` on the packaged program. This shows whether the app's own database, a sort that needs a temporary file, stored and built files, and a connection to a server on the same Mac work in the container. The workflow fails if macOS has made no container.

A panel and a drag give access that no spec can. A person presses the buttons for these, in the same build:

1. Pick several files at once, among them a database in write-ahead mode with no log beside it, one with a log, and one with a rollback journal. macOS may refuse even to look for a file beside a picked one. Then each of them answers `JournalOutOfReach`, and picked databases need another way, such as a copy.
2. Drop the same files on the window. Apple's page names only panels and the Dock icon.
3. Save a new file and save over an old one, then read the saved file. `FileWriter.save` renames to the path when it may not open the folder.
4. Pick a file, rename it in Finder and press Look Again. `FileEntry.currentPath` finds the new path, which the app may not be allowed to use. Such a file has not gone, so it needs a sentence of its own.
5. Pick and save a file that was downloaded. Copying its quarantine mark can be refused, and then the save fails.
6. Remember a picked, a dropped and a pasted file, quit and open them again. A paste of more files than the host keeps access to has some that it can't remember. Open a few hundred remembered files at once too, because each keeps its access until it is released.

If `TMPDIR` names a folder outside the container, set it from `NSTemporaryDirectory`, which joins the catalog. If the storage of a released app should move into its container, look whether Apple's container migration still works before the manual says that it is lost.

## Modelling

None. A `GivenFile` has one holder count, which Swift keeps.

## Tests

- The spec `places` in the sandbox, in the Deep workflow.
- A cheap test outside the sandbox for each fault that the run shows.

## Documentation

`docs/security.adoc` ("The App Sandbox"), `docs/ship.adoc` and the release notes say that nobody has run an app in the sandbox yet. Take that out, and correct the table to what the run showed.

## Performance

- **What can grow:** nothing new. Each picked file ends its access once, in the job or turn that lets it go.
- **Look for:** a file that is still held after the app let it go, in `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The spec `places` passes in the sandbox.
- [ ] Release Explorer, packaged, loads its list over HTTPS in the sandbox.
- [ ] Each of the six questions has an answer, and what failed is mended or in the manual.

## References

- https://developer.apple.com/documentation/security/app-sandbox
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
