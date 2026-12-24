---
title: Preview files in Quick Look
area: files
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Put the file picker, drop zone and Save behind Grants.files", "Hold files by descriptor and raise the handle cap to 4096", "Open several windows over one store with Ui.windows", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, host/effects/QuickLook.swift, host/effects/Files.swift, host/effects/FileService.swift, host/effects/Effects.swift, host/core/Requests.swift, host/window/WindowHost.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/driver/Dump.swift, cli/Spec.roc, scripts/src/Spec.roc, models/quick_look.qnt, host/tests/QuickLookModelTests.swift, tests/star/files/, examples/checksum, tests/apps/files, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/conventions.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

An app can show the files it holds in the Quick Look panel (PDFs, images, movies, documents) without embedding decoders. Today an app can display only files it draws itself, because `Engine.object_url` returns a file URL with no document view in `platform/Ui.roc`. Windows has no equivalent.

## Proposed API

Added to `platform/Files.roc` (backed by `platform/FileInternal.roc`):

```roc
	## `NotPreviewable` means none of the files can be shown: the list
	## is empty, or every file is a slice or temporary file with no path.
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

The ask stays open while the panel is visible. So an app with a selected row can open and close the panel with Space, and swap the file in place when the selection moves. An app without one opens the panel from a button, and another button swaps the file.

## Host work

`quick_look` uses `SERVICE_FX` `203` (recorded in `docs/wire-numbers.adoc`) with `Authority.grant(.files, denied: .answer([253]))` (`NotGranted` byte `253`) in `ServiceTable`. Its wire format:

- Request: `nhandles` (`>= 1` handle tokens in the `SERVICE_FX` header) and body `count:u32` (matching `nhandles`).
- Answer (`terminal = 1`): success tag `32` (empty body for `Closed`), or error tag `33` with `u8` reason code (`1` `NotPreviewable`, `2` `Unavailable`, `3` `Refused`, plus envelope tag `253` `NotGranted`).

Before sending, Roc refuses an empty list (`[]`) as `NotPreviewable` without calling the host.

On `@MainActor` inside `QuickLook` (`host/effects/QuickLook.swift`):

1. Find the active/key `WindowHost` (`host.windows.first(where: { $0.window.isKeyWindow }) ?? host.windows.first`). If no window is key/open, answer `Unavailable` one task later via `Requests`.
2. Resolve each `Engine.File` handle: retain the whole-file entries that a person gave the app, which the entry itself says (a file opened from a folder that a person chose is one of them), and omit byte slices and temporary files. If none remain, answer `NotPreviewable`.
3. Lazily load `/System/Library/Frameworks/Quartz.framework` via `Bundle(path: ...)` on first use (never statically `import Quartz`) and resolve `QLPreviewPanel` via `NSClassFromString` (`sharedPreviewPanel`), so no Quartz symbol joins `host/interfaces.json` and apps without Quick Look pay no launch cost. If the bundle or class fails to load, answer `Unavailable`.
4. `HostWindow` (`host/window/WindowHost.swift`) implements `@objc func acceptsPreviewPanelControl(_ panel: AnyObject!) -> Bool`, `@objc func beginPreviewPanelControl(_ panel: AnyObject!)`, and `@objc func endPreviewPanelControl(_ panel: AnyObject!)` directly so Quick Look works even when `firstResponder === window`. A `@MainActor` `NSObject` data source and delegate exposes `@objc(numberOfPreviewItemsInPreviewPanel:) func numberOfPreviewItems(in panel: AnyObject) -> Int`, `@objc(previewPanel:previewItemAtIndex:) func previewPanel(_ panel: AnyObject, previewItemAt index: Int) -> AnyObject` (returning an item for that place, which holds the `NSURL` once it is known), and `@objc func windowWillClose(_ notification: Notification)`, wired onto the shared panel via KVC (`setValue(_:forKey:)` for `"dataSource"` and `"delegate"`) without static `import Quartz`.
   The path of a file is found before the panel needs it, and never on the main thread. Before the panel opens or moves to another place, `Files.queue` finds the paths of the item in front and the one on each side with `Files.path(of:)` (`F_GETPATH` on the entry's descriptor; this change adds the function unless "Answer an HTTP request with a file, and give its failures types" has), and one hop gives them to the main actor. Then the panel shows the place (`currentPreviewItemIndex`). A person who moves in the panel meets a neighbour that is ready, and the move asks for the next ones. An item that isn't ready yet has no URL, which the panel shows as empty, and `refreshCurrentPreviewItem` fills it when its path arrives. A file whose path is gone stays empty.
5. A new ask from the same site replaces the active entries and calls `reloadData()` (via selector) without closing the panel (`supersede`).
6. Implement `@objc func windowWillClose(_ notification: Notification)` on the KVC-wired `QLPreviewPanel` delegate (requiring zero new `host/interfaces.json` symbols, avoiding uncataloged `_NSWindowWillCloseNotification`) so user dismissal emits `Closed` reliably, while `endPreviewPanelControl(_:)` always clears `dataSource` and `delegate` via KVC (`nil`) when control ends (whether from dismissal or focus loss). `CANCEL`, window close, or `teardown` suppresses the delegate's close answer for that ask, orders the panel out (`orderOut(nil)`), releases panel control cleanly (`endPreviewPanelControl`), and drops/answers per `models/quick_look.qnt`.

`security/06-app-sandbox.md` confirms that user-selected files via panels or drops remain previewable in `QLPreviewPanel` under App Sandbox.

## Modelling

Quint. Adds `models/quick_look.qnt` for the shared panel controlled by user, engine, and window:

- State: `panel` (hidden or shown with entries), `control` (which `WindowHost` holds panel control), `asks` (open, answered, cancelled), and `pageHandles`.
- Actions: `askPreview`, `supersede`, `engineCancel`, `beginControl`, `endControl`, `userCloses`, `windowCloses`, and `rocRelease`.
- Invariants: `invOneAnswerPerAsk`, `invNoAnswerAfterCancel`, `invPanelShowsOpenAsk`, `invEntriesHeld` (panel entries stay retained across `rocRelease`), and `invControlBalanced` (every `beginControl` pairs with one `endControl`).
- Witnesses: `spaceTogglesTest`, `selectionMoveReloadsTest`, `userClosesThenAsksAgainTest`, `windowClosesWhileShownTest`, `releaseWhileShownTest`.
- `host/tests/QuickLookModelTests.swift` replays traces and witnesses against `QuickLook` with a panel stand-in. Replay only (`@MainActor` transitions).

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `quick-look-wire`: `[]` fails with `NotPreviewable` before sending, non-empty requests carry handles in exact order, and answer decoding is total.
- `tests/star/files/perf.roc`, workload `quick look request`: building requests across 16 to 4,096 files declares `max_growth: Linear`.

## Tests

Spec runs never load Quartz or open `QLPreviewPanel`. An open preview is a held effect in `Simulated.swift`, shown in window dumps as `(quick-look "hello.txt" "photo.jpg")`, and closed via `(close-quick-look)` answering `Closed`.

- Checksum (`examples/checksum`) adds specs for the Preview button of a row, for the button of another row while the panel is open, and for a file that is no longer in the folder.
- `tests/apps/files` tests Space toggling the preview, arrow keys moving the selection while it is open, `NotPreviewable` (empty list and slice-only list), `CANCEL` on site disposal, and window close.
- Manual PR check verifies previewing a PDF, image, and text file in the live panel, and verifies Space, Escape, and Red-X dismissal all emit `Closed` cleanly on macOS 15.

## Documentation

- `docs/services.adoc` ("Files", reference): document `Files.quick_look`, `QuickLookError`, open-request semantics, and non-previewable cases.
- `docs/files.adoc` ("Preview a file", how-to): show Checksum's Preview button, `watch_latest` site, and `Closed` reaction, and say how an app with a selected row binds Space to the same cell.
- `docs/specs.adoc` (reference): document `(quick-look …)` dump output and `(close-quick-look)`.
- `docs/architecture-services.adoc` ("Files", explanation): explain responder-chain panel control, lazy `NSBundle` loading of `Quartz.framework`, and `models/quick_look.qnt`.
- `docs/conventions.adoc` ("The models", reference): register `models/quick_look.qnt`.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `203` (`quick_look`) and answer tags `32`, `33`.
- `docs/search-config.tsv`: add `quick_look`, `QuickLookError`.
- Release notes: "`Files.quick_look` shows files in the Quick Look panel."

## Examples

Checksum (`examples/checksum`) has no selected row, and its page doesn't hold the files of its rows. So the file is chosen by a Preview button in the row, beside "Show in Finder" and only in rows of a folder. The job behind that button (`Checks.find`) opens the file in its folder and answers with it, and the page then sets the cell that `watch_latest` follows. Comments explain why keeping the ask open binds panel lifetime to state, and why another row's file replaces the first without closing the panel.

## Decisions

- **Load `Quartz.framework` lazily via `NSBundle` instead of linking**: Load `Quartz.framework` at runtime on first `quick_look` call without static `import Quartz`, wiring `@objc` data-source selectors (`numberOfPreviewItemsInPreviewPanel:`, `previewPanel:previewItemAtIndex:`) via KVC rather than adding Quick Look UI symbols to `host/interfaces.json`. Apple's docs name the framework without identifying the backing binary cleanly for `host/PROVENANCE.md`, and lazy loading keeps launch cost zero for apps that never preview.
- **Implement preview-panel control on `HostWindow` and `windowWillClose(_:)` on the KVC-wired delegate**: Putting `acceptsPreviewPanelControl`/`beginPreviewPanelControl`/`endPreviewPanelControl` on `HostWindow` ensures Quick Look works when `firstResponder === window`, and implementing `@objc func windowWillClose(_ notification: Notification)` on the KVC-wired `QLPreviewPanel` delegate distinguishes actual user dismissal (emitting `Closed`) from focus-change `endPreviewPanelControl` calls while still clearing `dataSource`/`delegate` in `endPreviewPanelControl(_:)` and requiring zero new `host/interfaces.json` symbols (avoiding uncataloged `_NSWindowWillCloseNotification`).

## Performance

- **What can grow:** files in the preview list (to 4,096) and how often the selection moves while the panel is open. Moving the selection with one file shown must not depend on how many files the app holds.
- **Record:** Checksum's Preview specs, and the Space and arrow key spec of `tests/apps/files`. Add a scenario in `bench/app` that previews 16, 256 and 4,096 files and then moves the selection ten times. The `quick look request` workload in `tests/star/files/perf.roc` checks linear building.
- **Expected cost:** one request for each change of the list, superseding the last, and one answer only on close. No turns, commands or wakeups while the panel rests. An app that never previews loads no framework and makes no allocation for it.
- **Look for:** a path asked for on the main thread, or for more than the places beside the one in front, the whole list sent again to move one place, and `reloadData` when the entries are unchanged.
- **Queries:** `turns`, `effects`, `allocations`, `slow_ticks` and `resources`. Specs never open the real panel, so record one session by hand for the footprint.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Files.quick_look` and `QuickLookError` refuse `[]` (`NotPreviewable`) in Roc before sending over `SERVICE_FX` `203` (answer tags `32`, `33` recorded in `docs/wire-numbers.adoc`).
- [ ] `host/effects/QuickLook.swift` and `HostWindow` (`host/window/WindowHost.swift`) enforce `Authority.grant(.files, denied: .answer([253]))`, load `Quartz.framework` lazily without static `import Quartz`, expose `@objc` `numberOfPreviewItemsInPreviewPanel:`, `previewPanel:previewItemAtIndex:`, and `windowWillClose(_:)` on the KVC-wired `QLPreviewPanel` data source/delegate (requiring zero new `host/interfaces.json` symbols), implement `acceptsPreviewPanelControl`/`beginPreviewPanelControl`/`endPreviewPanelControl` on `HostWindow` (clearing `dataSource`/`delegate` in `endPreviewPanelControl(_:)`), filter slices/unbacked files (`NotPreviewable`), and handle `supersede`, `CANCEL`, and window close cleanly (with manual macOS 15 verification that Space, Escape, and Red-X dismissal all emit `Closed`).
- [ ] `models/quick_look.qnt` (`invOneAnswerPerAsk`, `invNoAnswerAfterCancel`, `invPanelShowsOpenAsk`, `invEntriesHeld`, `invControlBalanced`), `host/tests/QuickLookModelTests.swift` (plain/ASan/TSan), and `tests/star/files/{correctness,perf}.roc` (`quick-look-wire`, `max_growth: Linear`) pass.
- [ ] `(close-quick-look)` specs pass in `examples/checksum` and `tests/apps/files`; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: none.
- https://developer.apple.com/documentation/quicklookui/qlpreviewpanel
- https://developer.apple.com/documentation/quicklookui/qlpreviewpaneldatasource
- https://developer.apple.com/documentation/quicklookui/qlpreviewitem
- https://developer.apple.com/documentation/quartz
- https://developer.apple.com/documentation/foundation/bundle
