---
title: Drag a file out of the app
area: files
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Put the file picker, drop zone and Save behind Grants.files", "Hold files by descriptor and raise the handle cap to 4096", "Add accepted file types and a selection mode to `Ui.file_button`", "Give each element kind one file for its view, attributes and events", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/Files.roc, platform/FileInternal.roc, host/elements/DragSourceKind.swift, host/effects/DragOut.swift, host/effects/Files.swift, host/effects/FileService.swift, host/effects/Effects.swift, host/core/Requests.swift, host/window/WindowHost.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, host/PROVENANCE.md, cli/Spec.roc, scripts/src/Spec.roc, models/file_drag_out.qnt, host/tests/FileDragOutModelTests.swift, tests/star/files/, examples/contacts, tests/apps/files, docs/ui.adoc, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/conventions.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

A user can drag a file the app holds, or one it has just built, onto the desktop, into Finder, or into a Mail message. Today files only enter the app through `DropZoneKind` (`host/elements/DropZoneKind.swift`), and the only way out is a save panel. Windows has no drag-out counterpart.

## Proposed API

Added to `platform/Ui.roc`:

```roc
	## A region the user can drag files out of.
	DragSourceProps(ctx) := {
		## Runs when a drag starts here. Offer the files in this turn
		## with `Files.drag_out`; with no offer the drag does not start.
		on_drag : HandlerOf(ctx, {}),
		padding : Insets ?? Zero,
		width : Length ?? Auto,
		height : Length ?? Auto,
	}

	drag_source : DragSourceProps(ctx), List(Elem(ctx)) -> Elem(ctx)
```

Added to `platform/Files.roc` (backed by `platform/FileInternal.roc`):

```roc
	## The files were dropped somewhere, or the user let go over nothing.
	DragResult : [Dropped, Canceled]

	## `NoFiles` means the list was empty. `NoDragStarting` means the
	## request did not come from the turn of a drag source's `on_drag`.
	## `TooManyFiles` is more than 256.
	DragError : [NotGranted, NoFiles, NoDragStarting, TooManyFiles, Unavailable, Refused]

	## Carry these files in the drag that is starting. The receiver gets
	## copies; the app's files are not moved. Requires `Grants.files`.
	drag_out : List(Engine.File) -> Engine.Ask(DragResult, DragError)
```

```roc
Ui.drag_source(
	{
		on_drag: Engine.handle_by(cells.exported.signal(), |file, _| [cells.dragging.set(Dragging(file))]),
	},
	[icon, name],
)

Engine.watch_changes(
	cells.dragging.signal(),
	|d| match d {
		Dragging(file) => [Files.drag_out([file])]
		NotDragging => []
	},
	Engine.react(|_, _| [cells.dragging.set(NotDragging)]),
)
```

`Files.drag_out` refuses an empty list (`NoFiles`) or `> 256` files (`TooManyFiles`) in Roc before sending. The handler updates state and the reactive site issues `drag_out` in that same turn's batch (`docs/architecture.adoc`, "Effects and threads"), so the host receives the file handles before initiating the AppKit drag session.

## Host work

`DragSourceKind` (`host/elements/DragSourceKind.swift`) registers `ui-drag-source` as a container `ElementKind`:

1. Interactive child controls retain their own mouse tracking. On mouse-down elsewhere in the view, record the `NSEvent` and start point; once the pointer moves 4 points, send `dragstart` synchronously on `@MainActor` and mark `dragStarting = (nodeID, mouseDownEvent)` for the duration of that turn. Clear `dragStarting` as soon as the turn's batch finishes, so a later turn cannot call `drag_out`.
2. `drag_out` uses `SERVICE_FX` `202` (recorded in `docs/wire-numbers.adoc`) with `Authority.grant(.files, denied: .answer([253]))` (`NotGranted` byte `253`) in `ServiceTable`. Request: `nhandles` (`1..256` file handle tokens in the header) and body `count:u32` (matching `nhandles`). Answer (`terminal = 1`): outcome tag `29` with `u8` result (`1` = `Dropped`, `2` = `Canceled`), or error tag `30` with `u8` reason code (`1` = `NoFiles`, `2` = `NoDragStarting`, `3` = `TooManyFiles`, `4` = `Unavailable`, `5` = `Refused`, plus envelope tag `253` `NotGranted`).
3. When `DragOut` (`host/effects/DragOut.swift`) runs during the turn's batch:
   - If `dragStarting` is unset (or a drag session is already active on that `WindowHost`), answer `NoDragStarting` one task later via `Requests`.
   - Build one `NSDraggingItem` per file (`<= 256`):
     - A whole user file (`start == 0 && len == entry.size`, non-temp, non-asset) whose `fcntl(fd, F_GETPATH)` succeeds is written as a file `NSURL` item (Finder copies it, Mail attaches it).
     - A byte range, worker `TempFile`, promised copy, or packaged asset uses an `NSFilePromiseProvider` whose UTType is resolved via `UTTypeReference` (`typeWithFilenameExtension:`). When a receiver accepts the drop, the provider's delegate writes the bytes on a bounded host `OperationQueue` (`maxConcurrentOperationCount = 4`) using `Files.chunks` (`pread` + stamp check) into a new exclusive file (`O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC`) at the destination, cleaning up any partial file on error.
   - Use the source view's rendered bitmap as the drag image and call `beginDraggingSession(with: items, event: mouseDownEvent, source: view)` offering `.copy` only.
4. `NSDraggingSession` retains copies of the `FileEntry` values so Roc can release its handles mid-drag without invalidating promises.
5. `draggingSession(_:endedAt:operation:)` delivers `Dropped` (when `operation != []`) or `Canceled` on `@MainActor` via `Requests`. In-flight promise writes finish on the operation queue; errors after session end log under `Settings.current.trace` (`ROC_TRACE`). Removing the source node during an active drag drops the session answer cleanly; `CANCEL` before `beginDraggingSession` aborts starting the session, while `CANCEL` during an active AppKit session drops the pending answer without crashing.

`host/interfaces.json` and `host/PROVENANCE.md` add `NSDraggingItem` and `NSFilePromiseProvider` in `AppKit` with Apple documentation provenance. `security/06-app-sandbox.md` confirms whether AppKit's drag-and-drop server extends sandbox read access for dragged file URLs; promises always write to the receiver's chosen destination without extra entitlements.

## Modelling

Quint. Adds `models/file_drag_out.qnt`:

- State: `mouse` (`Up | Down | Moved`), `starting`, `session`, `asks`, `promiseWrites`, and `pageHandles`.
- Actions: `mouseDown`, `passThreshold`, `turnOffers`, `turnOffersNothing`, `lateAsk`, `sessionBegin`, `promiseWriteStart`, `promiseWritePosted(write, found)`, `promiseWriteFinish`, `promiseWriteFail`, `sessionEnd`, `rocRelease`, `sourceRemoved`, and `envEditInPlace`.
- Invariants: `invAtMostOneSession`, `invSessionOnlyFromDragTurn`, `invOneAnswerPerAsk`, `invEntriesOutliveHandles`, `invPromiseSnapshotOrFail` (promised output matches stamped bytes or fails cleanly with no file left).
- Witnesses: `dragWholeFileTest`, `dragPromisedRangeTest`, `lateAskRefusedTest`, `releaseDuringDragTest`, `sourceRemovedDuringDragTest`, plus `editedDuringPromiseFailsTest` / `editFoundAtPromiseWriteTest`.
- `host/tests/FileDragOutModelTests.swift` replays generated traces and witnesses against `DragOut` with a dragging-session stand-in.

Capture validation: `@MainActor` records mouse actions, `turnOffers`, `turnOffersNothing`, `lateAsk`, `sessionBegin`, `sessionEnd`, `rocRelease`, `sourceRemoved`, `promiseWriteFinish`, and `promiseWriteFail`. The operation queue records `promiseWriteStart` and `promiseWritePosted(write, found)` (`Written | StampDiffers | Gone | Failed`). Takes `256` as a constant and defines `restore` and `matches`. Captures come from `examples/contacts` and `tests/apps/files`.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `drag-out-wire`: `[]` fails with `NoFiles`, `> 256` fails with `TooManyFiles`, `1..256` files encode handles in exact order, and answer decoding is total.
- `tests/star/files/perf.roc`, workload `drag request`: building `drag_out` requests across 16 to 256 files declares `max_growth: Linear`.

## Tests

A spec has no external drop target. `(drag-out (drag-source …))` in `cli/Spec.roc`, `scripts/src/Spec.roc`, and `host/driver/Spec.swift` emits `dragstart` at the source and, if files are offered, copies URLs / fulfills promises into the run's temp save directory and answers `Dropped`. `(drag-out (drag-source …) :cancel)` answers `Canceled` without writing. `(expect-saved-text "name" "text")` checks output.

Contacts (`examples/contacts`) drags a card out and checks the written `.vcf`. `tests/apps/files` tests whole-file URL drag, `on_drag` offering nothing, `NoFiles`, `NoDragStarting`, `TooManyFiles`, and `:cancel`.

## Documentation

- `docs/ui.adoc` (reference): document `drag_source`, `DragSourceProps`, and `dragstart`.
- `docs/services.adoc` ("Files", reference): document `Files.drag_out`, `DragResult`, `DragError`, the 256-file cap, copy-only semantics, and URL vs promise forms.
- `docs/files.adoc` ("Let the user drag a file out", how-to): explain offering within the `on_drag` turn and preparing worker outputs ahead of drag start, using Contacts.
- `docs/specs.adoc` (reference): document `(drag-out …)`.
- `docs/architecture-services.adoc` ("Files", explanation): explain the drag turn, `NSDraggingItem` / `NSFilePromiseProvider`, and `models/file_drag_out.qnt` with a Mermaid sequence diagram.
- `docs/conventions.adoc` ("The models", reference): register `models/file_drag_out.qnt`.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `202` (`drag_out`) and answer tags `29`, `30`.
- `docs/search-config.tsv`: add `drag_source`, `DragSourceProps`, `drag_out`, `DragResult`, `DragError`.
- Release notes: "`Ui.drag_source` and `Files.drag_out` let a user drag files out of an app."

## Examples

Contacts (`examples/contacts`) wraps its contact row in `Ui.drag_source`, keeping the selected card's vCard file built ahead of time via its worker task so `on_drag` offers it immediately (`Ada Lovelace.vcf`). Comments explain why `on_drag` cannot wait on an asynchronous job and why job outputs travel as file promises.

## Decisions

- **Copy-only drag operations**: Offer `.copy` only in `beginDraggingSession` rather than supporting `.move`, avoiding accidental deletion of user originals when no example needs drag-to-move.

## Performance

- **What can grow:** files in one drag (to 256), bytes in a promised file and drag sources in a list. A row that is not dragged must cost one container view and nothing in turns or wakeups.
- **Record:** the drag specs in Contacts and `tests/apps/files`. Add a scenario in `bench/app` that drags 1, 32 and 256 files, and one with 100, 1,000 and 10,000 rows that are drag sources. The `drag request` workload in `tests/star/files/perf.roc` checks linear growth.
- **Expected cost:** one `dragstart` turn and one answer turn for each drag, whatever the pointer then does. Command bytes linear in the files. A promise writes only when a receiver accepts it, off the main thread, in fixed chunks.
- **Look for:** a file or card built for every row before any drag, a drag image rendered for each of 256 items, and a turn or `drag_out` for each mouse movement.
- **Queries:** `turns`, `syncs`, `allocations`, `effects` and `input_latency` for the drag start on a real pointer. A spec copies files in place of an AppKit session, so record one real drag by hand.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Ui.drag_source` / `DragSourceProps` (`padding : Insets ?? Zero`) and `Files.drag_out` / `DragResult` / `DragError` enforce `[]` (`NoFiles`) and `> 256` (`TooManyFiles`) bounds in Roc before sending.
- [ ] `host/elements/DragSourceKind.swift` and `host/effects/DragOut.swift` gate `drag_out` on `Authority.grant(.files, denied: .answer([253]))`, enforce drag-turn locality (`NoDragStarting`), write promises off `@MainActor` with `Files.chunks` and `O_CREAT | O_EXCL | O_NOFOLLOW`, and keep `FileEntry` copies alive past `rocRelease`.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `NSDraggingItem` and `NSFilePromiseProvider`; `docs/wire-numbers.adoc` records `SERVICE_FX` `202` and answer tags `29`, `30`.
- [ ] `models/file_drag_out.qnt`, `host/tests/FileDragOutModelTests.swift` (plain/ASan/TSan), capture validation, and `tests/star/files/{correctness,perf}.roc` (`drag-out-wire`, `max_growth: Linear`) pass.
- [ ] `(drag-out …)` specs in `examples/contacts` and `tests/apps/files` pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: none (`host/src/drop_target.rs` is destination-only).
- https://developer.apple.com/documentation/appkit/nsview/begindraggingsession(with:event:source:)
- https://developer.apple.com/documentation/appkit/nsdraggingsource
- https://developer.apple.com/documentation/appkit/nsdraggingitem
- https://developer.apple.com/documentation/appkit/nsfilepromiseprovider
- https://developer.apple.com/documentation/appkit/nsfilepromiseproviderdelegate
