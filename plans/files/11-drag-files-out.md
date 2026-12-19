---
title: Drag a file out of the app
area: files
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Put the file picker, drop zone and Save behind Grants.files", "Hold files by descriptor and raise the handle cap to 4096", "Add accepted file types and a selection mode to `Ui.file_button`", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/Files.roc, host/Files.swift, host/DragOut.swift, host/Views.swift, host/Effects.swift, host/Spec.swift, host/Dump.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, models/file_drag_out.qnt, host/tests/FileDragOutModelTests.swift, models/README.md, tests/star/files, docs/ui.adoc, docs/specs.adoc, docs/architecture-services.adoc, examples/contacts, tests/apps/files, docs/files.adoc]
---

A user can drag a file the app holds, or one it has just made, onto the desktop, into a Finder window or into a Mail message. Today files only come in: the one dragging code in the host is a destination (`DropZoneView`, `host/Files.swift:438-476`), and the only way out is a save panel (`host/Files.swift:372-392`). Windows has no drag out either.

## Proposed API

Added to `Ui`:

```roc
	## A region the user can drag files out of.
	DragSourceProps(ctx) := {
		## Runs when a drag starts here. Offer the files in this turn
		## with `Files.drag_out`; with no offer the drag does not start.
		on_drag : HandlerOf(ctx, {}),
		padding : Padding ?? All(0),
		width : Length ?? Auto,
		height : Length ?? Auto,
	}

	drag_source : DragSourceProps(ctx), List(Elem(ctx)) -> Elem(ctx)
```

Added to `Files`:

```roc
	## The files were dropped somewhere, or the user let go over nothing.
	DragResult : [Dropped, Canceled]

	## `NoDragStarting` means the request did not come from the turn of
	## a drag source's `on_drag`. `TooManyFiles` is more than 256.
	DragError : [NotGranted, NoDragStarting, TooManyFiles, Unavailable, Refused]

	## Carry these files in the drag that is starting. The receiver gets
	## copies; the app's files are not moved. Requires `Grants.files`.
	drag_out : List(Engine.File) -> Engine.Ask(DragResult, DragError)
```

```roc
Ui.drag_source({ on_drag: Engine.handle_by(cells.exported.signal(), |file, _| [cells.dragging.set(Dragging(file))]) }, [icon, name])

Engine.watch_changes(
	cells.dragging.signal(),
	|d| match d {
		Dragging(file) => [Files.drag_out([file])]
		NotDragging => []
	},
	Engine.react(|_, _| [cells.dragging.set(NotDragging)]),
)
```

The files are named in a request because an element's attributes are text and cannot carry a handle. The handler writes a cell and the site asks, and both happen in the turn the drag starts: a turn's requests reach the host in that turn's batch (`docs/architecture.adoc:858-860`), so the host has the files before it must begin the drag.

## Host work

The element is `ui-drag-source`, a container view. Its children keep their own clicks. A mouse-down on the rest of it is remembered, and when the pointer has moved 4 points from there the view sends a plain `dragstart` event on the main thread and marks a drag as starting for the length of that turn.

`drag_out` is a new service kind whose handles are the files. It is performed when the turn's batch is applied:

- With no drag starting it answers `NoDragStarting`.
- Otherwise the host builds one `NSDraggingItem` per file and calls `beginDraggingSession(with:event:source:)` on the source view with the remembered mouse-down event, as AppKit requires. The view is the `NSDraggingSource` and offers copying only.
- A whole file that has a place on disk is written to the pasteboard as its file URL, taken with `fcntl(F_GETPATH)`. Finder copies it and Mail attaches it.
- A range of a file, and a file with no lasting place (a job's output, a fetched or promised file), is offered as an `NSFilePromiseProvider`. When the receiver names a destination, the provider's delegate writes the bytes there with `Files.chunks` on an operation queue of the host's and reports the result. The promised type is the identifier `UTType` gives for the file's extension, through the class the file button's types already link.
- The drag's image is the source view's own picture.

The session holds its own copies of the entries, so the app may drop its handles while the drag is under way. `draggingSession(_:endedAt:operation:)` answers `Dropped` or `Canceled` on the main thread. A promise still being written when the session ends finishes on its own; a failure there is logged under `ROC_TRACE`, since the answer has already gone. If the source's node is removed during a drag, the session continues and its answer is dropped by the engine.

`host/interfaces.json` gains the classes `NSDraggingItem` and `NSFilePromiseProvider` in AppKit.

The security work should confirm what a sandboxed app needs to give another app a file URL by drag. A promise needs nothing: the receiving process chooses the destination.

## Modelling

Quint. This issue adds `models/file_drag_out.qnt`.

- State: `mouse` (`Up`, `Down` or `Moved`), `starting` (the turn in which a drag may begin), `session` (none, or the entries it carries), `asks` and their answers, `promiseWrites` in flight, and the page's handles for those entries.
- Actions: `mouseDown`, `passThreshold` (sends `dragstart`), `turnOffers`, `turnOffersNothing`, `lateAsk`, `sessionBegin`, `promiseWriteStart`, `promiseWritePosted`, `promiseWriteFinish`, `promiseWriteFail`, `sessionEnd`, `rocRelease`, `sourceRemoved`, and `envEditInPlace` on a file being dragged.
- Invariants: `invAtMostOneSession`; `invSessionOnlyFromDragTurn` (a session begins only in the turn its `dragstart` was handled); `invOneAnswerPerAsk`; `invEntriesOutliveHandles` (a session's entries stay readable after `rocRelease`); `invPromiseSnapshotOrFail` (a promised file holds the bytes its entry was stamped with, or the write fails and leaves no file).
- Witness runs to keep: `dragWholeFileTest`, `dragPromisedRangeTest`, `lateAskRefusedTest`, `releaseDuringDragTest`, `sourceRemovedDuringDragTest`, and for `promiseWritePosted` the pair `editedDuringPromiseFailsTest` (with `envEditInPlace` written out) and `editFoundAtPromiseWriteTest` (the finding alone), which end in one state.
- `host/tests/FileDragOutModelTests.swift` replays the model's traces, restates the witness runs as cases of the same names and runs a seeded walk, with a stand-in for the dragging session.

The model is validated from captures, because a promise is written on the host's operation queue. The mouse actions, `turnOffers`, `turnOffersNothing`, `lateAsk`, `sessionBegin`, `sessionEnd`, `rocRelease` and `sourceRemoved` are recorded on the main thread. The provider's delegate records `promiseWriteStart` on the operation queue when it is called, and `promiseWritePosted(write, found)` when the write has ended and before it hops; the main thread records `promiseWriteFinish` or `promiseWriteFail` when the hop runs. The operation queue may wait for the recorder, so nothing is handed off through a ring. No capture holds `envEditInPlace`. `promiseWritePosted` is the action that looks, and it records `Written`, `StampDiffers`, `Gone` or `Failed`; the model's action takes the finding as a parameter and brings the dragged file into agreement with it first. Roc is told nothing of a promise's write, since the ask has answered by then, so the finding is the only record of it. A whole file dragged as a URL is read by the receiver, and the host never looks. The model takes the bound of 256 files as a constant and defines `restore` and `matches`. Captures come from the drag specs of Contacts (`examples/contacts`) and of `tests/apps/files`.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `drag-out-wire`. A list of more than 256 files is refused as `TooManyFiles` and not sent; any other request carries exactly its handles, in order; the answer's decoder is total.
- `tests/star/files/perf.roc`, workload `drag request`: building the request for 16 to 256 files is `Linear`.

## Tests

A spec has nowhere to drop. `(drag-out (drag-source …))` sends `dragstart` at the located source and, if the app offers files, acts as a receiver: it copies each file URL and has each promise written into the run's save directory, the one `(save-file-at …)` writes into, then answers `Dropped`. `(drag-out (drag-source …) :cancel)` answers `Canceled` and writes nothing. `(expect-saved-text "name" "text")` compares a result.

Contacts' spec drags a card out and compares the vCard that was written. A whole file with a place on disk (the file URL form), a drag the app does not answer and a cancel are specs of the fixture `tests/apps/files`.

## Documentation

`docs/files.adoc`, "Work with files and folders", is the how-to chapter.

- `docs/ui.adoc` (reference): `drag_source` and `DragSourceProps` in the element and props tables; `dragstart` in the events table; a Dragging out part of the Files entry in "Effects": that the receiver gets a copy, the bound of 256 files, and which files travel as promises.
- `docs/files.adoc`, "Let the user drag a file out" (how-to): why the offer must be made in the `on_drag` turn, and how to have the file ready before the drag starts, taken from Contacts.
- `docs/specs.adoc`, the spec steps (reference): the `drag-out` step.
- `docs/architecture-services.adoc`, "Files" (explanation): the session, the two pasteboard forms and the model, with a Mermaid sequence diagram of the drag turn and a promise's write.
- `models/README.md`: the new model's row.
- Release notes: "`Ui.drag_source` and `Files.drag_out` let a user drag files out of an app."

## Examples

Contacts (`examples/contacts`). A card drags out of the list as a vCard: dropped on the desktop it becomes `Ada Lovelace.vcf`, and dropped on a Mail message it is attached, with no save panel in between.

The file has to exist before the drag starts, so Contacts builds the selected card's vCard with the worker task its Export already uses and keeps the handle beside the selection. The new code is the drag source around a row, the cell its `on_drag` writes and the site that offers the file. Its comments say why the offer cannot wait for a job, and that a job's output travels as a promise, which is why the receiver sees the file appear a moment after the drop. The file URL form and the refused cases are specs of the fixture `tests/apps/files`.

## Open questions

- Whether a drag may also move a file. I recommend copying only: a move deletes the user's original once the receiver accepts, and nothing an example needs calls for it.

## References

- Windows: none; `host/src/drop_target.rs` is a destination only.
- https://developer.apple.com/documentation/appkit/nsview/begindraggingsession(with:event:source:)
- https://developer.apple.com/documentation/appkit/nsdraggingsource
- https://developer.apple.com/documentation/appkit/nsdraggingitem
- https://developer.apple.com/documentation/appkit/nsfilepromiseprovider
- https://developer.apple.com/documentation/appkit/nsfilepromiseproviderdelegate
