---
title: Open the files panel from a menu or shortcut with `Files.pick_files`
area: files
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Put the file picker, drop zone and Save behind Grants.files", "Add accepted file types and a selection mode to `Ui.file_button`", "Hold files by descriptor and raise the handle cap to 4096", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, host/effects/Files.swift, host/effects/FileService.swift, host/effects/Effects.swift, host/core/Requests.swift, host/window/WindowHost.swift, host/driver/Simulated.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, models/file_panels.qnt, host/tests/FilePanelsModelTests.swift, tests/star/files/, examples/checksum, examples/contacts, tests/apps/files, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/conventions.adoc, docs/search-config.tsv]
---

An app can open the files panel from any effect plan, such as `File > Open` or Command-O, and distinguish chosen files from user cancellation. Today a panel opens only from `Ui.file_button`, and cancelling sends nothing so the app cannot tell "still choosing" from "canceled".

## Proposed API

Added to `platform/Files.roc` (backed by `platform/FileInternal.roc`):

```roc
	## What the files panel offers.
	PickFilesProps := {
		selection : [SingleFile, MultipleFiles] ?? SingleFile,
		filters : List(FileFilter) ?? [],
	}

	## The user chose files, or closed the panel without choosing.
	PickFilesResult : [PickedFiles(Engine.Received), Canceled]

	## Open the files panel as a sheet on the active window. `Unavailable`
	## means no window is available to present it. Requires `Grants.files`.
	pick_files : PickFilesProps -> Engine.Ask(PickFilesResult, [NotGranted, Unavailable, Refused])
```

```roc
Engine.on_post(
	cells.open_requested.signal(),
	|_| [Files.pick_files({ filters: ["csv"] })],
	Engine.react(|_, answer| match answer {
		Ok(PickedFiles({ files, .. })) => [cells.imports.set(files)]
		Ok(Canceled) => []
		Err(_) => [cells.notice.set("The file panel could not open.")]
	}),
)
```

The API matches Windows (`PickFilesProps`, `PickFilesResult`, `pick_files`). `selection` and `filters` are those of `Ui.file_button`. `Ui.file_button` remains for visible controls needing no effect plan.

## Host work

`pick_files` is a `SERVICE_FX` request (`kind 59`, payload `multiple:u8 filters:str`, the text of `FileInternal.filter_words`) with `Authority.grant(.files, denied: .answer([253]))` (`NotGranted` byte `253`) in `ServiceTable` (`host/effects/Effects.swift`).

On `@MainActor` inside `FileService` (`host/effects/FileService.swift`):

1. Find the key/active `WindowHost` (`host.windows.first(where: { $0.window.isKeyWindow }) ?? host.windows.first`). If no window is open, answer `Unavailable` one task later via `Host.post` / `Requests`.
2. Queue the pick in that `WindowHost`'s sheet queue behind any open or queued panel (`NSOpenPanel` / `NSSavePanel` / `folder_button`).
3. When shown, configure `NSOpenPanel` with the `FileChoice` of `Ui.file_button` (`host/effects/FileChoice.swift`) and call `beginSheetModal(for: windowHost.window)`.
4. On completion on `@MainActor`:
   - If `CANCEL` arrived before the answer, while queued, shown or opening, close the panel (`panel.cancel(nil)`), stop the opening and drop the answer (`invNoAnswerAfterCancel`).
   - If the target `WindowHost` closed while the panel was queued or open, answer `Unavailable`.
   - On `.OK`, hand the URLs to the opening path of `deliverFiles`, which runs off the main thread and gives the entries back in one ordered answer. Then mint the handles (surplus past `pageHandles.free` or unreadable paths count in `Received.refused`) and answer `PickedFiles` with handles attached to the 12-byte envelope.
   - On `.cancel`, answer `Canceled`.

`NSOpenPanel` is already in `host/interfaces.json`. Under App Sandbox (`com.apple.security.files.user-selected.read-write`), the out-of-process panel grants read access to user-chosen files automatically.

## Modelling

Quint. Adds `models/file_panels.qnt` for the per-window sheet queue:

- State: `queue` (queued `file_button`, `pick_files`, and saves), `shown` (at most one active panel), `pending` asks, `cancelled` asks, and `answers`.
- Actions: `pressFileButton`, `askPick`, `queueSave`, `showNext`, `userChoose`, `userCancel`, `engineCancel` (while queued or shown), and `closeWindow`.
- Invariants: `invSinglePanel`, `invOneAnswerPerAsk`, `invNoAnswerAfterCancel`, `invQueueOrder`, `invIdleMeansEmpty` (idle window implies empty queue).
- Witnesses: `cancelWhileShownTest`, `cancelWhileQueuedTest`, `pickBehindSaveTest`, `closeWindowWithQueueTest`.
- `host/tests/FilePanelsModelTests.swift` replays generated traces and witnesses against `FileService`'s queue using a panel stand-in. Replay only (`@MainActor` transitions).

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `pick-files-wire`: request encoding round-trips `selection` and `filters`; answer decoding is total over arbitrary bytes/handle counts and preserves handle order in `PickedFiles`.
- `tests/star/files/perf.roc`, workload `pick answer`: decoding `PickedFiles` across 64 to 4,096 handles declares `max_growth: Linear`.

## Tests

A spec never opens `NSOpenPanel`. Pending `pick_files` requests are held effects in `Simulated.swift` answered by:

- `(files "path" …)` (targets the sole pending pick when no `file_button` is the target, or uses a locator when both exist),
- `(cancel-pick)` (answers `Canceled`).

`(expect-pending-effects N)` counts pending picks. Checksum (`examples/checksum`) adds specs for Command-O pick and cancel; `tests/apps/files` tests site disposal (`CANCEL`) while queued/shown and multiple-panel queueing.

## Documentation

- `docs/services.adoc` ("Files", reference): document `Files.pick_files`, `PickFilesProps`, `PickFilesResult`, and error tags (`NotGranted`, `Unavailable`, `Refused`).
- `docs/files.adoc` ("Open files from a menu command or a shortcut", how-to): show Checksum's Command-O cell, site, and reaction, contrasting `pick_files` with `Ui.file_button`.
- `docs/specs.adoc` (reference): document `(files …)` targeting pending picks and `(cancel-pick)`.
- `docs/architecture-services.adoc` ("Files", explanation): document kind `59`, wire payload, and the per-window panel queue.
- `docs/conventions.adoc` ("The models", reference): register `models/file_panels.qnt`.
- `docs/search-config.tsv`: add `pick_files`, `PickFilesProps`, `PickFilesResult`.
- Release notes: "`Files.pick_files` opens the files panel from an effect plan and reports a cancel."

## Examples

Checksum (`examples/checksum`) binds Command-O with `Ui.shortcut` to trigger `Files.pick_files` and routes chosen handles into the same verification pipeline used by `Ui.drop_zone` and `Ui.paste_files`. Comments explain why cancelling makes no store change and why `Err` sets a status notice.

Contacts (`examples/contacts`) moves its Import… button from the status bar to the File menu, beside the exports, because a menu command can then open the panel. Its import specs choose the file with `(files …)` as before.

## Decisions

- **Omit `message` and `prompt` panel strings initially**: Leave `NSSavePanel.message` and `prompt` out of `PickFilesProps` until an app needs custom dialog text; Windows has neither, and both can be added later as defaulted `?? ""` fields without breaking callers.

## Performance

- **What can grow:** files picked in one answer (to the handle cap), filters in the request and picks queued on a window. A waiting or queued pick must cost nothing, and cancelling one must not depend on the queue's length.
- **Record:** Checksum's Command-O pick and cancel specs, and `tests/apps/files` for two queued picks. Add a scenario in `bench/app` that answers `pick_files` with 64, 512 and 4,096 files. The `pick answer` workload in `tests/star/files/perf.roc` checks linear decoding.
- **Expected cost:** one turn to ask and one for the answer, one request for each pick and one answer of linear size, with a fixed number of allocations for each file. A cancel stores nothing and sends no views. No turns or wakeups while the panel is open. `file-open` is one for each file, and the main thread wakes once for the panel and once for all entries (`main-wake`).
- **Look for:** a hop to the main thread for each file, a `PickedFiles` list copied once for each handle while decoding, and filters resolved again for each queued pick.
- **Queries:** `effects` (requested to delivered, without the person's choosing), `turns`, `allocations` and `slow_ticks`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Files.pick_files`, `PickFilesProps`, and `PickFilesResult` are exposed in `platform/Files.roc` / `platform/FileInternal.roc` over `SERVICE_FX` `59` with total decoding.
- [ ] `FileService` enforces `Authority.grant(.files, denied: .answer([253]))`, queues panels per `WindowHost` (`Unavailable` when no window exists), cancels cleanly on `CANCEL` or window close, and mints handles via `deliverFiles`.
- [ ] `models/file_panels.qnt` (`invSinglePanel`, `invOneAnswerPerAsk`, `invNoAnswerAfterCancel`, `invQueueOrder`, `invIdleMeansEmpty`), `host/tests/FilePanelsModelTests.swift`, and `tests/star/files/{correctness,perf}.roc` (`pick-files-wire`, `max_growth: Linear`) pass.
- [ ] `(files …)` / `(cancel-pick)` specs pass in `examples/checksum` and `tests/apps/files`; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Files.roc` (`pick_files`), `platform/FilesInternal.roc` (`PickFilesProps`, `PickFilesResult`, `pick_files_kind = 59`, `one_shot_policy`), `host/src/effects/pickers.rs`, `docs/spec-runner.adoc` (`files`).
- roc-signals `design.md`, "Entry selection and replacement" (`File.open`).
- https://developer.apple.com/documentation/appkit/nsopenpanel
- https://developer.apple.com/documentation/appkit/nssavepanel (`beginSheetModal(for:completionHandler:)`)
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
