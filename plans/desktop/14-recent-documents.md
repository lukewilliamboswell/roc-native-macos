---
title: Record opened files in the system's recent documents
area: desktop
kind: feature
size: M
depends_on: ["Deliver the URLs and files macOS asks an app to open", "Declare an app's commands and menus with Ui.menu_bar", "Record the platform's wire numbers in one chapter of the manual", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Launch.roc, host/Launch.swift, host/Simulated.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, tests/star/launch/, docs/desktop.adoc, docs/index.adoc, examples/checksum]
---

An app can tell macOS which files the user opened in it, and get them back as handles on a later launch, which is what a File > Open Recent menu is built from. Today a file handle lasts only for the run: the host keeps each file's path in a table in memory (`docs/architecture.adoc`, "Files"), nothing records a file with the system, and there is no File menu (`host/App.swift:130-139`).

## Proposed API

Added to `Launch`, beside the events that deliver an opened file.

```roc
	## Add a file to the app's recent documents, or move it to the top.
	## A slice of a file is `NotWholeFile`. Requires `Grants.files`.
	note_recent : Engine.File -> Engine.Ask({}, [NotGranted, NotWholeFile, FileGone, Refused])

	## The app's recent documents that still exist, newest first, as
	## handles. `refused` counts those past the app's handle limit.
	read_recents : () -> Engine.Ask(Engine.Received, [NotGranted, Refused])

	## Empty the list.
	clear_recents : () -> Engine.Ask({}, [NotGranted, Refused])
```

```roc
# Where a file is inspected.
Engine.on_post(cells.inspected.signal(), |file| [Launch.note_recent(file)], Engine.ignore({}))

# The menu's list, read at mount and again after each note.
Engine.watch(
	cells.noted.signal(),
	|_| [Launch.read_recents()],
	Engine.react(|_, result| match result {
		Ok({ files, .. }) => [cells.recents.set(files)]
		Err(_) => []
	}),
)

open_recent : Elem(_)
open_recent = Ui.menu(
	Engine.const("Open Recent"),
	[Engine.each(recent_rows, recent_item), Ui.menu_separator(), Ui.menu_action(clear_menu)],
)
```

The app builds the submenu itself, from the handles `read_recents` answers, with the items of "Declare an app's commands and menus with Ui.menu_bar". Choosing an item runs the app's own command with a handle it already holds, so there is no new event. Where macOS itself offers a recent file, as the Dock icon's menu may, the choice arrives as `FilesOpened`, like a file opened from Finder.

Windows has no counterpart: nothing in its platform or host records recent files. The functions live in `Launch` because a recent document is something the system hands back to the app, and one module then owns that flow.

## Host work

In `host/Launch.swift`, on the main thread.

`note_recent` resolves the token to its `FileEntry` and calls `NSDocumentController.shared.noteNewRecentDocumentURL(_:)` with the file's URL. `read_recents` reads `recentDocumentURLs`, drops the ones that no longer exist, and mints handles through the path a drop takes (`host/Files.swift:237-262`). `clear_recents` calls `clearRecentDocuments(_:)`. macOS keeps the list for the bundle identifier, and the maximum length is the system's.

The host builds no menu. The menu bar issue has no item the system fills, so the submenu is ordinary app items over a list in a cell, and it changes when the app reads the list again. Each `read_recents` mints fresh handles, and the app releases the ones it replaces, as it does for any file it stops showing.

The three requests take new service kinds beside `Launch.events`, recorded in the allocations chapter.

The app is not sandboxed (`cli/Sign.roc:14-16`), so a recorded path can be opened again as it is. Under a sandbox a recent document would need a security-scoped bookmark, which is "Reopen a chosen file after a relaunch with a bookmark".

`host/interfaces.json` gains the AppKit class `NSDocumentController`. No new library. The bundle declares nothing new, and the user is asked nothing.

## Modelling

Quint: none. The list is the system's and the host keeps no copy of it: each request reads or changes it once and answers. The handles a read mints are owned as every file handle is, which `models/handle_table.qnt` covers, and a file chosen from the Dock's menu enters the queue `models/pending_events.qnt` already covers.

roc-star: this issue extends `tests/star/launch/`. `correctness.roc` gains: the three requests encode to bytes a decoder in the suite reads back, with the file's token in the handle list for `note_recent`; the answer decoders answer a tag for any bytes. `perf.roc` gains nothing: the system bounds the list, so no input grows.

Checksum's `logic/` package gains `Recents.roc`, which turns the recent files into menu rows, and suites over it:

- `examples/checksum/tests/star/correctness.roc`: for any list of recent files, the rows keep the files' order, number at most ten, and two files with one name get titles that differ.
- `examples/checksum/tests/star/perf.roc`: building the rows is `Linear` in files.

## Tests

In a spec the recent list is the host's own, in memory and empty at mount, so a run never reads or changes the user's list. `(recent-file "tests/fixtures/a.csv")` in setup puts a file on it, and `(expect-recents "a.csv" "b.csv")` checks its names in order. The submenu is driven with the menu bar issue's `menu` step.

A spec in Checksum opens two files, expects both in the list and in the Open Recent submenu, chooses the first from the submenu, and clears the menu. A second spec starts with a recent file whose fixture has been removed and expects it left out.

## Documentation

`docs/desktop.adoc` is the "Work with the desktop" how-to chapter this area adds. The first of its issues to land creates it and includes it in `docs/index.adoc` at its row in the chapter map.


- `docs/desktop.adoc`, "Add an Open Recent menu" (how-to): note each document, read the list at mount and after each note, build the submenu with `Engine.each`, and release the handles a new read replaces, with Checksum as the code. It walks through verifying two files, quitting, and reopening one from the menu, and says to develop with `roc macos.roc dev --bundle`, since a bare program has no bundle identifier and so no lasting list.
- `platform/Launch.roc`, doc comments (reference): the three functions, that macOS keeps the list for the bundle identifier and bounds its length, that a file that no longer exists is left out, and that each read mints handles.
- `docs/specs.adoc`, "Setup" and "Expectations" (reference): the two lines.
- `docs/wire-numbers.adoc`, "Service kinds" (reference): the three kinds.

Release notes: "`Launch` records recent documents with the system and reads them back as file handles."

## Examples

Checksum (`examples/checksum`) carries it. Each file a person verifies joins File > Open Recent, newest first, with Clear Menu at the foot, and the list is there the next time the app starts, so checking the same download again after fetching it anew is one menu choice.

A reader learns from the code how a menu is built from a list in a cell, and where the handles of a replaced list are released; a comment marks that line, since it is the one an author forgets. Checksum's `README.md` gains one line that links to the how-to.

## Open questions

- Whether the host should offer a submenu the system fills, as AppKit's own Open Recent is. I recommend no: it would be the one menu whose items the app does not build, and the app needs the handles anyway to open a file.
- Whether noting should be automatic for every file an open panel or a drop delivers. I recommend leaving it to the app: only the app knows which files are documents and which are imports.
- Whether the Dock icon's menu also lists these files, and whether that needs the bundle to declare a matching document type. Apple's reference for these calls does not say. Check on a built bundle and document what happens.

## References

- Windows: none.
- https://developer.apple.com/documentation/appkit/nsdocumentcontroller
- https://developer.apple.com/documentation/appkit/nsdocumentcontroller/notenewrecentdocumenturl(_:)
- https://developer.apple.com/documentation/appkit/nsdocumentcontroller/recentdocumenturls
