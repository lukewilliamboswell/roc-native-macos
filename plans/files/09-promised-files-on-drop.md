---
title: Accept promised files on a drop zone
area: files
kind: feature
size: S
depends_on: ["Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/Files.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, models/file_drops.qnt, host/tests/FileDropsModelTests.swift, models/README.md, docs/ui.adoc, docs/specs.adoc, docs/architecture-services.adoc, examples/checksum, tests/apps/files]
---

A user can drag an attachment out of Mail, a photo out of Photos or a download out of Safari onto a `Ui.drop_zone` and the app receives it like any other file. Today the zone refuses those drags: it registers for file URLs alone (`host/Files.swift:449`) and reads only `NSURL` objects from the pasteboard (`host/Files.swift:457-460`), and these apps put a file promise on the pasteboard, which has no URL until the receiver asks for the file to be written.

## Host work

No API changes. `Ui.drop_zone` and its `drop` event stay as they are, and a promised file arrives as a `File` like the rest.

`DropZoneView` also registers for `NSFilePromiseReceiver.readableDraggedTypes`. When a drop lands it reads `NSFilePromiseReceiver` and `NSURL` objects from the dragging pasteboard, on the main thread. File URLs become entries at once, as now. For the promises:

- The host makes one directory for the drop under the temporary directory and calls `receivePromisedFiles(atDestination:options:operationQueue:reader:)` on each receiver with that directory. Apple requires every receiver in one drag to use the same destination.
- The reader runs once per file on an operation queue of the host's, off the main thread as Apple asks. It records the file's URL or its error and hops to the main thread.
- When every promise has reported, the host makes entries for the files that arrived and sends one `drop` event: the file URLs in pasteboard order, then the promised files in the order of their receivers on the pasteboard, so the order does not depend on which file was written first. A promise that failed, and a file with no free handle, are counted in `refused`.
- Each promised entry owns its file the way a builder's output does (`TempFile`, `host/Workers.swift:259-287`): the file is removed when the last entry naming it goes, and the drop's directory with the last file.
- A source that never delivers is cut off after 60 seconds: the event is sent with what arrived, and files that come later are deleted.
- If the zone's node is removed before the event is sent, nothing is delivered and the directory is removed.

`host/interfaces.json` gains the class `NSFilePromiseReceiver` in AppKit. `NSOperationQueue` is in the catalog.

A promised file is a copy the app owns, so it has no lasting place: a bookmark of it is `Unavailable` and `Files.replace_file` on it is `NotReplaceable`.

A sandboxed app needs nothing more: the files are written into the app's own temporary directory.

## Modelling

Quint. This issue adds `models/file_drops.qnt`, for the one place where a single event waits on work from another process.

- State: `drops` in flight, each with its file URLs, its promises (each `Waiting`, `Posted`, `Arrived` or `Failed`), its timer and whether its zone is still mounted; the files in each drop's directory; and `delivered`, the events sent.
- Actions: `dropBegin`, `promisePosted`, `promiseArrive`, `promiseFail`, `dropTimeout`, `dropDeliver`, `zoneRemoved`, `lateArrival`, and `entryReleased` for the last entry of a delivered file.
- Invariants: `invOneEventPerDrop` (a drop sends at most one event, and exactly one once all its promises have reported while its zone is mounted); `invRefusedCounted` (files delivered plus files refused equals files dropped); `invTemporaryOwnedOrDeleted` (every file in a drop's directory is owned by a live entry or by a drop still waiting); `invLateArrivalDiscarded`.
- Witness runs to keep: `mixedUrlAndPromiseDropTest`, `promiseFailsTest`, `zoneRemovedMidDropTest`, `timeoutThenLateArrivalTest`.
- `host/tests/FileDropsModelTests.swift` replays the model's traces, restates the witness runs as cases of the same names and runs a seeded walk, with stand-in receivers that report when the test tells them to.

The model is validated from captures, because each promise's reader runs on the host's operation queue. `dropBegin`, `dropTimeout`, `dropDeliver`, `zoneRemoved` and `entryReleased` are recorded on the main thread. The reader records `promisePosted(drop, promise, found)` on the operation queue before it hops; the main thread records `promiseArrive`, `promiseFail` or `lateArrival` when the hop runs. The program that made the promise writes the file, and the model has no action for it: `promisePosted` is the action that looks, its finding is `Came`, `Errored` or `NotAFile`, and it is enabled for all three. `Errored` and `NotAFile` are both counted in `refused`, so the host records more than Roc is told. The operation queue may wait for the recorder, so nothing is handed off through a ring. The model takes the handle limit and the cut-off as constants and defines `restore` and `matches`. Captures come from the promised-drop specs of Checksum (`examples/checksum`) and of `tests/apps/files`.

roc-star. This issue changes no Roc, so it adds no suite.

## Tests

A spec has no other app to drag from. `(drop "tests/fixtures/photo.jpg" :promised)` makes the host treat each path as a promise: it copies the fixture into a drop directory from a background queue, as a source app would, so the gathering, the single event and the cleanup all run. `(drop "a.txt" (promised "b.jpg" :fails))` makes one promise fail.

Checksum has one spec, a promised file verified against a pasted digest. The rest are specs of the fixture `tests/apps/files`: a drop mixing a file URL with a promise, a failed promise counted in `refused`, and the file's removal once the app drops its handle.

## Documentation

- `docs/ui.adoc`, "Effects", the Files entry (reference): that a drop zone accepts files dragged from apps that promise them, that such a file is a temporary copy the app owns, and that a file which never arrives is counted in `refused` after 60 seconds.
- `docs/specs.adoc`, the spec steps (reference): `:promised` on the `drop` step.
- `docs/architecture-services.adoc`, "Files" (explanation): the receiver, the drop's directory and the model, with a Mermaid sequence diagram of one drop gathering two promises from the operation queue into one event.
- `models/README.md`: the new model's row.
- Release notes: "A drop zone accepts files dragged from Mail, Photos and other apps that promise their files."

## Examples

Checksum (`examples/checksum`) verifies an attachment dragged straight from a Mail message, which is where many installers and their checksum files arrive. No line of the app changes, and that is what a reader learns: a drop zone's handler is the same whether the file came from Finder or from an app that promises it. The comment on Checksum's drop zone says so and names the one difference, that a promised file is a temporary copy and cannot be bookmarked. The contrived drops are specs of the fixture `tests/apps/files`.

## References

- Windows: `host/src/drop_target.rs` and `Ui.file_drop_target` accept shell items; there is no file-promise equivalent.
- https://developer.apple.com/documentation/appkit/nsfilepromisereceiver
- https://developer.apple.com/documentation/appkit/nsfilepromisereceiver/receivepromisedfiles(atdestination:options:operationqueue:reader:)
- https://developer.apple.com/documentation/appkit/nsfilepromisereceiver/readabledraggedtypes
