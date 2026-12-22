---
title: Deliver files pasted with Edit > Paste to a files handler
area: files
kind: feature
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Give every app the standard App, File, Edit, View, Window and Help menus", "Give each element kind one file for its view, attributes and events", "Hold files by descriptor and raise the handle cap to 4096", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/FileInternal.roc, host/elements/PasteFilesKind.swift, host/effects/Files.swift, host/window/WindowHost.swift, host/app/App.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, host/PROVENANCE.md, host/tests/PasteFilesKindTests.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/search-config.tsv, examples/checksum, tests/apps/files]
---

A user can copy files in Finder and paste them into an app with Command-V, and the app receives them as handles just as it receives a drop. Today pasted files reach nothing: `FileInternal` defines `Engine.on_files(Paste, …)`, but `platform/Ui.roc` exposes no element for it, the host sends only `change` and `drop` events, and the manual notes pasted files as not built.

## Proposed API

Added to `platform/Ui.roc`:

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

The element matches `Ui.shortcut` (`platform/Ui.roc`): it draws no view and listens across its window. Its handler takes the same `Engine.FilesHandler(ctx)` as `Ui.drop_zone`, so an app passes one handler function to both.

Windows has no pasted-files event (`Clipboard` names `FileList` without reading files). `desktop/03-read-and-watch-the-pasteboard.md` adds `Clipboard.read_files` for apps reading on their own schedule; `Ui.paste_files` handles the user's explicit Command-V / Edit > Paste trigger.

## Host work

`PasteFilesKind` (`host/elements/PasteFilesKind.swift`) registers `ui-paste-files` as a viewless `ElementKind` (`make(_:) -> NSView?` returns `nil`), using a `paste` files listener through `FileInternal` and the driver's `roc_engine_handles` entry point.

On `@MainActor`, `HostWindow` (`host/window/WindowHost.swift`) handles `paste(_:)` and `validateMenuItem(_:)` directly (rather than `ContentView` with `NSUserInterfaceValidations`, which AppKit skips when `firstResponder === window` and which `menus/07`'s `HostWindow.validateMenuItem(_:)` would shadow), unifying file paste cleanly with `menus/07`'s `EditCommand(Paste)` handler:

- A focused text control (`NSTextView`, field editor for `NSTextField`/`NSSearchField`/`NSSecureField`/`NSTokenField`) sits ahead of `HostWindow` in the responder chain, so it handles `paste:` and menu validation itself whenever focused.
- Otherwise `HostWindow.validateMenuItem(_:)` enables Edit > Paste when either (a) the `WindowHost` has at least one mounted `ui-paste-files` node and `NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])` is true, or (b) a `menus/07` `EditCommand(Paste)` handler is mounted on that `WindowHost`.
- When `HostWindow.paste(_:)` runs, explicit precedence resolves file URLs vs non-file content:
  1. If a `ui-paste-files` node is mounted and `NSPasteboard.general` carries file URLs (`urlReadingFileURLsOnlyKey`), read `[NSURL]`, select the last mounted `ui-paste-files` node in tree order on that `WindowHost` (so a sheet's handler wins over its parent window's), and hand them to `Host.deliverFiles(_:type: "paste", at: target)`. The entries come from the opening path that "Hold files by descriptor and raise the handle cap to 4096" gives every delivery: `deliverFiles` returns at once, `realpath`, `open` and `fstat` run on a host queue, and the main actor gets all the entries in one ordered answer. If no regular file is among them, dispatch nothing. The choice between files and `EditCommand(Paste)` depends on the pasteboard's type alone, so it never waits for a file.
  2. Otherwise, if the pasteboard has no file URLs (for example plain text or app data) and a `menus/07` `EditCommand(Paste)` handler is mounted, dispatch `EditCommand(Paste)`.
- Once `security/02-grants-files.md` lands, `PasteFilesKind.make` and `deliverFiles` gate pasted files on `Grants.files`. `security/06-app-sandbox.md` confirms whether AppKit's pasteboard server grants sandbox read access for Finder-copied file URLs; if macOS denies descriptor open under the sandbox, `fileEntry(_:)` skips the inaccessible URL and documents the open-panel alternative in `docs/security.adoc`.

`host/interfaces.json` and `host/PROVENANCE.md` add `NSPasteboard` and `NSPasteboardURLReadingFileURLsOnlyKey` in `AppKit` with Apple documentation provenance (shared with `desktop/02`/`03`).

## Modelling

Quint. None: a paste reads the URLs on `@MainActor` and leaves the rest to `deliverFiles`, whose opening and delivery `models/handle_table.qnt` covers.

roc-star. None: `Ui.paste_files` is a single element builder wrapping `Engine.on_files(Paste, …)` with no parser or collection logic.

## Tests

A spec never reads the user's real pasteboard. `(paste-files "tests/fixtures/a.txt" …)` in `cli/Spec.roc`, `scripts/src/Spec.roc`, and `host/driver/Spec.swift` runs through the same `WindowHost` responder dispatch path:

- With a text field focused, `(paste-files …)` fails the step with one sentence explaining that Edit > Paste goes to the focused text field.
- With no `ui-paste-files` node mounted on the active `WindowHost`, `(paste-files …)` fails with one sentence (matching the dimmed menu item).
- `tests/apps/files` tests both error cases, pasting multiple files, and a sheet's `ui-paste-files` overriding the window's.
- Checksum (`examples/checksum`) adds a spec pasting two files and verifying them, plus pasting text into the Expected field.
- `host/tests/PasteFilesKindTests.swift` checks tree-order node selection, `HostWindow.validateMenuItem(_:)` state (including when `firstResponder === window`), text-field precedence, and file-URL vs text precedence against `EditCommand(Paste)`.

## Documentation

- `docs/ui.adoc` (reference): add `paste_files` (`ui-paste-files`, no view) to the element table and `PasteFilesProps` to "Props".
- `docs/services.adoc` ("Files", reference): document when Edit > Paste is enabled, text-field precedence, and remove the "Pasted files are not built" note.
- `docs/files.adoc` ("Take files from a panel, a drop and a paste with one handler", how-to): show Checksum sharing one `FilesHandler` across `Ui.file_button`, `Ui.drop_zone`, and `Ui.paste_files`.
- `docs/specs.adoc` (reference): document `(paste-files …)`.
- `docs/architecture-services.adoc` ("Files", explanation): explain the `paste(_:)` responder-chain dispatch and remove "pasted files" from "Not built".
- `docs/search-config.tsv`: add `paste_files` and `PasteFilesProps`.
- Release notes: "`Ui.paste_files` receives files the user pastes with Command-V."

## Examples

Checksum (`examples/checksum`) accepts pasted files: copying files in Finder and pressing Command-V in Checksum adds them to the verification list, while pasting inside the Expected field continues to paste text. Comments at `Ui.paste_files` note how the handler shares one function with `Ui.drop_zone` and why focused text fields keep Edit > Paste.

## Decisions

- **Handle `paste(_:)` and `validateMenuItem(_:)` on `HostWindow` alongside `EditCommand(Paste)`**: Placing paste handling on `ContentView` with `NSUserInterfaceValidations` is skipped whenever `firstResponder === window` and shadowed by `menus/07`'s `HostWindow.validateMenuItem(_:)`. Keeping both on `HostWindow` guarantees Edit > Paste works regardless of initial focus and establishes clear precedence: focused text controls first, then `ui-paste-files` when the pasteboard carries file URLs, then `EditCommand(Paste)` for non-file pasteboard payloads.

## Performance

- **What can grow:** files on the pasteboard and mounted `ui-paste-files` nodes. Menu validation and a paste into a text field must not depend on either.
- **Record:** Checksum's paste spec and `tests/apps/files`. Add a scenario in `bench/app` that pastes 16, 256 and 4,096 files.
- **Expected cost:** one turn for each paste, allocations linear in the files with a fixed number for each, and none when nothing is delivered. Validation asks the pasteboard for a type and reads no URLs. The element draws nothing, so `view-create` is 0 for it, and it causes no wakeups while idle.
- **Look for:** all URLs read during menu validation (`pasteboard-read`), a file opened inside the paste action, and a walk of the whole tree to find the last handler.
- **Queries:** `turns`, `allocations`, `slow_ticks` and `spec_steps` for the paste step. This change counts `pasteboard-read` and the wakes of menu validation, by "Count the work of each request in the capture".

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Ui.paste_files` and `Ui.PasteFilesProps` in `platform/Ui.roc` emit `ui-paste-files` with a `Paste` files listener.
- [ ] `host/elements/PasteFilesKind.swift` and `HostWindow` (`host/window/WindowHost.swift`) implement unified `validateMenuItem(_:)` and `paste(_:)` (working when `firstResponder === window` and coexisting cleanly with `menus/07` `EditCommand(Paste)`), yielding to focused text controls, giving `ui-paste-files` precedence on file URLs and `EditCommand(Paste)` on non-file payloads, selecting the last mounted `ui-paste-files` node in tree order (sheet over window), opening files by the path of `deliverFiles`, and enforcing `Grants.files` once `security/02` lands.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` record `NSPasteboard` and `NSPasteboardURLReadingFileURLsOnlyKey` if not already added by desktop pasteboard plans.
- [ ] `host/tests/PasteFilesKindTests.swift`, `(paste-files …)` specs in `tests/apps/files` (including text-focus refusal, missing-handler refusal, and sheet override) and `examples/checksum` pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-signals `design.md`, "Files": `on_files : [Change, Drop, Paste]`.
- Windows precedent: `platform/Clipboard.roc` (`Format` includes `FileList`; no file read).
- https://developer.apple.com/documentation/appkit/nspasteboard/readobjects(forclasses:options:)
- https://developer.apple.com/documentation/appkit/nspasteboard/readingoptionkey
- https://developer.apple.com/documentation/appkit/nsuserinterfacevalidations
