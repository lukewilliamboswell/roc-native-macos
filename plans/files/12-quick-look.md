---
title: Preview files in Quick Look
area: files
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Put the file picker, drop zone and Save behind Grants.files", "Hold files by descriptor and raise the handle cap to 4096", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, host/QuickLook.swift, host/Files.swift, host/Effects.swift, host/Simulated.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, scripts/src/Spec.roc, models/quick_look.qnt, host/tests/QuickLookModelTests.swift, models/README.md, tests/star/files, docs/ui.adoc, docs/specs.adoc, docs/architecture-services.adoc, examples/checksum, tests/apps/files, docs/files.adoc]
---

An app can show the files it holds in the Quick Look panel, the preview a Mac user gets by pressing Space in Finder: a PDF, an image, a movie or a spreadsheet, drawn by macOS with no decoder in the app. Today an app can show a file only as far as it can draw it: `Engine.object_url` gives a URL (`host/Files.swift:310`) and nothing in `platform/Ui.roc` displays a document from one. Windows has no equivalent.

## Proposed API

Added to `Files`:

```roc
	## `NotPreviewable` means none of the files can be shown: the list
	## is empty, or every file is a range of a file.
	QuickLookError : [NotGranted, NotPreviewable, Unavailable, Refused]

	## Show these files in the Quick Look panel, the first one first.
	## The request stays open while the panel shows them and answers
	## `Closed` when the user closes it. Cancelling the request closes
	## the panel; asking again from the same site swaps the files
	## without closing it. Requires `Grants.files`.
	quick_look : List(Engine.File) -> Engine.Ask([Closed], QuickLookError)
```

```roc
Engine.watch_latest(
	cells.previewing.signal(),
	|p| match p {
		Previewing(files) => [Files.quick_look(files)]
		NotPreviewing => []
	},
	Engine.react(|_, answer| match answer {
		Ok(Closed) => [cells.previewing.set(NotPreviewing)]
		Err(_) => [cells.previewing.set(NotPreviewing)]
	}),
)
```

A request that lasts as long as the panel maps onto how a Mac app uses it: Space sets the cell, Space again clears it, and moving the selection while the panel is up sets it to another file.

## Host work

The panel is `QLPreviewPanel`, one shared panel for the whole app. The host takes part in the way Apple documents: an object in the window's responder chain answers `acceptsPreviewPanelControl(_:)` with true while a request is open, becomes the panel's data source in `beginPreviewPanelControl(_:)`, and lets go in `endPreviewPanelControl(_:)`. All of it runs on the main thread.

- The request is a new service kind whose handles are the files. The host keeps a copy of each entry for as long as the panel may show it.
- The data source answers the number of files and, for each, an `NSURL` of the file's current path (`fcntl(F_GETPATH)`); Apple declares `NSURL` to be a preview item. A range of a file is left out, since a URL names the whole file.
- A request from a site that already has one open replaces the entries and calls `reloadData()`, so the panel stays up while the user arrows through a list.
- `CANCEL` orders the panel out. When the user closes the panel the host answers `Closed`.
- With no key window to take control of the panel, the answer is `Unavailable`.

The class is in the Quick Look UI framework, which is part of Quartz. The host does not link it. It loads `/System/Library/Frameworks/Quartz.framework` with `NSBundle` the first time a preview is asked for and finds the class by name, so no symbol joins `host/interfaces.json` and an app that never previews pays nothing at launch. The data source methods are declared in the host under their documented selectors.

The security work should confirm that a sandboxed app can preview a file it was granted by a panel or a drop; Apple's pages do not say.

## Modelling

Quint. This issue adds `models/quick_look.qnt`, for one shared panel that the user, the engine and the window can each close.

- State: `panel` (hidden, or shown with the entries it has), `control` (whether the host's window has the panel), `asks` (open, answered, cancelled), and the page's handles for the entries.
- Actions: `askPreview`, `supersede`, `engineCancel`, `beginControl`, `endControl`, `userCloses`, `windowCloses`, `rocRelease`.
- Invariants: `invOneAnswerPerAsk`; `invNoAnswerAfterCancel`; `invPanelShowsOpenAsk` (a shown panel's entries belong to a request that is still open); `invEntriesHeld` (every entry the panel can show is held by the host, whatever Roc released); `invControlBalanced` (each `beginControl` is matched by one `endControl`).
- Witness runs to keep: `spaceTogglesTest`, `selectionMoveReloadsTest`, `userClosesThenAsksAgainTest`, `windowClosesWhileShownTest`, `releaseWhileShownTest`.
- `host/tests/QuickLookModelTests.swift` replays the model's traces, restates the witness runs as cases of the same names and runs a seeded walk, with a stand-in for the panel.

Replay only: every transition is on the main thread. The panel's control methods, its data source and its close all run there, and the host hands the panel URLs, so no read of the host's runs on the file queue for it.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `quick-look-wire`. An empty list is refused as `NotPreviewable` and not sent; any other request carries its handles in order; the answer's decoder is total.
- `tests/star/files/perf.roc`, workload `quick look request`: building the request for 16 to 4096 files is `Linear`.

## Tests

A spec run never loads Quartz or shows the panel. An open preview is a held effect, and the dump shows it as a line under the window, `(quick-look "hello.txt" "photo.jpg")`. `(close-quick-look)` answers `Closed`.

Checksum's specs cover Space on a row, the arrow keys moving the preview to the next row, and Space again closing it. A cancel from a disposed site and `NotPreviewable` are specs of the fixture `tests/apps/files`. The pull request lists a check by hand of a PDF, an image and a text file in the real panel.

## Documentation

`docs/files.adoc`, "Work with files and folders", is the how-to chapter.

- `docs/ui.adoc`, "Effects", the Files entry (reference): `Files.quick_look`, that the request lasts as long as the panel, and what cannot be previewed.
- `docs/files.adoc`, "Preview a file with Space" (how-to): the cell Space toggles, the site that follows the selection and the reaction to `Closed`, taken from Checksum.
- `docs/specs.adoc`, the spec steps (reference): the dump's `quick-look` line and the `close-quick-look` step.
- `docs/architecture-services.adoc`, "Files" (explanation): panel control, the framework loaded on first use and why it is not a linker input, and the model.
- `models/README.md`: the new model's row.
- Release notes: "`Files.quick_look` shows files in the Quick Look panel."

## Examples

Checksum (`examples/checksum`) previews the selected file with Space, as Finder does, so a user can look at the installer or the document they are about to trust without leaving the app. The arrow keys move the selection and the panel follows.

The new code is a cell, a `watch_latest` site and a reaction. Its comments say why the request stays open while the panel is up, and why the site, and not a handler, owns the panel: when the selection moves the site asks again and the panel swaps files without closing. A reader learns how to tie a system panel's life to a piece of state.

## Open questions

- Load Quartz on first use, or link it. I recommend loading it. Linking needs a catalog entry that names the library owning `QLPreviewPanel`, and Apple's pages name the framework (Quick Look UI, under Quartz) without saying which binary exports the class; `host/PROVENANCE.md` would need that settled from public evidence first.

## References

- Windows: none.
- https://developer.apple.com/documentation/quicklookui/qlpreviewpanel
- https://developer.apple.com/documentation/quicklookui/qlpreviewpaneldatasource
- https://developer.apple.com/documentation/quicklookui/qlpreviewitem
- https://developer.apple.com/documentation/quartz
- https://developer.apple.com/documentation/foundation/bundle
