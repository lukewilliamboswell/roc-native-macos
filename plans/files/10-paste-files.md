---
title: Deliver files pasted with Edit > Paste to a files handler
area: files
kind: feature
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Give every app the standard App, File, Edit, View, Window and Help menus"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Files.swift, host/App.swift, host/Views.swift, host/Spec.swift, host/Dump.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/architecture-services.adoc, examples/checksum, tests/apps/files, docs/files.adoc]
---

A user can copy files in Finder and paste them into an app with Command-V, and the app receives them as it receives a drop. Today pasted files reach nothing. The engine has had the listener since the pinned release, `Engine.on_files(Paste, …)` (`platform/Engine.roc:1159-1164`), but no element in `platform/Ui.roc` uses it, the host never sends a `paste` event (`host/Files.swift:430`, `:473` send only `change` and `drop`), and the manual lists pasted files as not built (`docs/ui.adoc:649`, `docs/architecture.adoc:884`).

## Proposed API

Added to `Ui`:

```roc
	## A paste handler's props.
	PasteFilesProps(ctx) := { on_files : Engine.FilesHandler(ctx) }

	## Receive the files the user pastes with Edit > Paste while this
	## element is mounted. It draws nothing. A focused text field keeps
	## its own Paste, so text is still pasted as text.
	paste_files : PasteFilesProps(ctx) -> Elem(ctx)
```

```roc
Ui.paste_files({ on_files: Engine.handle(received) })
```

The element is shaped like `Ui.shortcut` (`platform/Ui.roc:728-736`): it has no view and listens for one thing in its window. The handler is the one a drop zone takes, so an app usually passes the same function to both.

Windows has no pasted-files event; its `Clipboard` module names a `FileList` format but does not read it. "Read the pasteboard and watch it for changes" proposes `Clipboard.read_files` for an app that wants to read on its own schedule. This element is for the ordinary case, where the user's Paste command is the trigger and the app needs no pasteboard grant, because the user chose to paste.

## Host work

The element is `ui-paste-files` with a files listener of type `paste`. It makes no view. After the engine upgrade the listener is the platform's own, in the `FileInternal` module ported from Windows, whose `on_files` keeps `Paste`, and the event reaches Roc through the driver's `handles` entry as a drop does.

The window's content view implements `paste:`, which is the action the Edit menu's Paste item sends down the responder chain. A focused `Ui.text_field` or `Ui.text_area` answers it first, so the content view sees it only when no text control has the focus. On the main thread it then:

- reads the general pasteboard with `-[NSPasteboard readObjectsForClasses:options:]` for `NSURL` with `NSPasteboardURLReadingFileURLsOnlyKey`;
- makes entries for the regular files and delivers them with `deliverFiles(_:type:at:)` (`host/Files.swift:237`) to the window's `ui-paste-files` node, the last one in tree order when there are several, so a sheet's handler wins over its window's.

The content view also answers `validateUserInterfaceItem:` for `paste:`: the item is enabled when a `ui-paste-files` node is mounted and the pasteboard can give a file URL (`canReadObjectForClasses:options:`). With no file on the pasteboard the item is dimmed, as it is in Finder.

`host/interfaces.json` gains the class `NSPasteboard` and the constant `NSPasteboardURLReadingFileURLsOnlyKey` in AppKit, unless the pasteboard issues have added them.

The security work should confirm what a sandboxed app is granted for a file URL it reads from the pasteboard after a user's paste. If the grant does not come with the URL, this element cannot work in a sandbox and the answer there is an open panel.

## Modelling

Quint. This issue adds no state machine: a paste is one main-thread turn that reads the pasteboard, mints the handles and sends one event, and the minting is `deliverFiles`, which `models/handle_table.qnt` covers.

roc-star. This issue adds one element builder and no logic, so it adds no suite.

## Tests

A spec never touches the real pasteboard. `(paste-files "tests/fixtures/a.txt" …)` makes the host act as if Paste had been chosen with those files on the pasteboard, through the same code as the menu item. With a text field focused the step is refused with one sentence, as the menu item would go to the field.

Checksum's spec pastes two files and verifies them. A paste with no handler mounted (the step fails, since the item would be dimmed) and a sheet's handler receiving in place of its window's are specs of the fixture `tests/apps/files`.

## Documentation

`docs/files.adoc`, "Work with files and folders", is the how-to chapter.

- `docs/ui.adoc` (reference): `paste_files` in the element table (`ui-paste-files`, no view) and `PasteFilesProps` in "Props"; the Files entry in "Effects" says when Paste is enabled and that a text field keeps its own. "Pasted files are not built" goes from that entry.
- `docs/files.adoc`, "Take files from a panel, a drop and a paste with one handler" (how-to): the three elements and the one function they share, taken from Checksum.
- `docs/specs.adoc`, the spec steps (reference): the `paste-files` step.
- `docs/architecture-services.adoc`, "Files" (explanation): the `paste:` action, who answers it first, and the removal of "pasted files" from "Not built".
- Release notes: "`Ui.paste_files` receives files the user pastes with Command-V."

## Examples

Checksum (`examples/checksum`) accepts pasted files: the user selects a download and its checksum list in Finder, presses Command-C, switches to Checksum and presses Command-V. Pasting into the Expected field still pastes text.

The new code is one element that takes the function the drop zone and the file button already use. Its comment tells a reader why the same window can paste text into a field and files into the list, and which of the two wins when the field has the focus.

## References

- roc-signals `design.md`, "Files": `on_files : [Change, Drop, Paste]`, present at 0.8.0-rc2.
- Windows: `platform/Clipboard.roc` (`Format` includes `FileList`; no file read).
- https://developer.apple.com/documentation/appkit/nspasteboard/readobjects(forclasses:options:)
- https://developer.apple.com/documentation/appkit/nspasteboard/readingoptionkey
- https://developer.apple.com/documentation/appkit/nsuserinterfacevalidations
