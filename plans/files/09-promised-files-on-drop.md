---
title: Accept promised files on a drop zone
area: files
kind: feature
size: S
depends_on: ["Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Adopt Swift 6 mode and the main actor as the page's threading model", "Replace the hand-placed main-queue hops with main-actor tasks", "Give each element kind one file for its view, attributes and events", "Hold files by descriptor and raise the handle cap to 4096"]
needs_roc_signals_release: no
touches: [host/elements/DropZoneKind.swift, host/effects/Files.swift, host/effects/FileService.swift, host/core/HandleTable.swift, host/driver/Spec.swift, host/interfaces.json, host/PROVENANCE.md, cli/Spec.roc, scripts/src/Spec.roc, models/file_drops.qnt, host/tests/FileDropsModelTests.swift, docs/conventions.adoc, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc, examples/checksum, tests/apps/files]
---

A user can drag an attachment out of Mail, a photo out of Photos, or a download out of Safari onto a `Ui.drop_zone`, and the app receives it like any other file. Today the zone refuses those drags: `DropZoneView` (`host/elements/DropZoneKind.swift`) registers for file URLs alone and reads only `NSURL` objects from the pasteboard, whereas Mail and Photos put an `NSFilePromiseReceiver` on the pasteboard that writes the file only when requested.

## Proposed API

No new Roc types or functions are added. `Ui.drop_zone` and `Engine.Received` (`on_files(Drop, …)`) deliver promised files through the same handler and handle count limit as dropped Finder URLs:

```roc
Ui.drop_zone({
	on_drop: Engine.handle(|{ files, refused }| {
		# Promised drops arrive as `Engine.File` handles in `files`.
		# Failed promises, timeouts (> 60 s), non-regular files, and files
		# past the handle cap are counted in `refused`.
		[cells.dropped.set({ files, refused })]
	}),
})
```

A promised file is a temporary copy the app owns, so when bookmarks and `Files.replace_file` land (`security/07`, `files/08`), bookmarking it answers `Unavailable` and replacing it answers `NotReplaceable`.

## Host work

`DropZoneView` (`host/elements/DropZoneKind.swift`) registers on `@MainActor` for `[.fileURL] + NSFilePromiseReceiver.readableDraggedTypes`. When a drop lands on `performDragOperation(_:)`:

1. Read `NSURL` file URLs and `NSFilePromiseReceiver` objects from the dragging pasteboard in pasteboard order on `@MainActor`.
2. If `Grants.files` is absent (enforced once `security/02-grants-files.md` lands; mounting `DropZoneKind` is also gated there), refuse the drop per `security/02`.
3. File URLs go to the opening path of `deliverFiles`, which runs off the main thread and gives the entries back in one ordered answer. A drop with no `NSFilePromiseReceiver` ends there, as any drop does.
4. For drops with promises, create one private temporary directory (`0700`) under `NSTemporaryDirectory()` (`roc-drop-<UUID>`) and allocate an in-flight drop tracker in `FileService` (`@MainActor`) holding:
   - the drop's unique ID and target node ID,
   - the entries of the file URLs, once they are open,
   - slots for each promise in pasteboard order (`Waiting | Arrived(FileEntry) | Failed`), and the number still waiting,
   - a shared `DropDirectory` owner object (whose `deinit` removes the empty drop directory once all `TempFile` handles referencing it are released), and
   - a 60-second cancellable timeout `Task` (`Task.sleep(for: .seconds(60))` on `FileService`'s clock).
5. Call `receivePromisedFiles(atDestination:options:operationQueue:reader:)` on each receiver with that single drop directory (Apple requires every receiver in one drag to share one destination) and a bounded host `OperationQueue` (`maxConcurrentOperationCount = 4`, `qualityOfService = .userInitiated`).
6. Inside each `reader` closure (running on the operation queue):
   - Open and check the file here, off the main thread: a regular file (`open(resolved, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)` and `fstat` `S_ISREG`) becomes a `TempFile` entry that owns the file and holds a strong reference to `DropDirectory`. Delete anything else.
   - Record `Observe.transition` (`promisePosted`) with the drop ID, promise index, and finding (`Came`, `Errored`, or `NotAFile`).
   - Hop back to `@MainActor` via `Task { @MainActor [weak self] in ... }` passing `(dropID, promiseIndex, entryOrFailure)`.
7. On `@MainActor`, when a hop runs:
   - If the drop is gone (timed out, already delivered, or node unmounted) or the promise slot is no longer `Waiting`, drop the entry, whose last owner deletes the file off the main thread, and record `lateArrival`.
   - Otherwise mark the slot `Arrived` or `Failed`, count one fewer waiting, and record `promiseArrive` or `promiseFail`. Nothing looks through the other slots.
8. When no promise is waiting and the file URLs are open, or when the 60-second timeout fires (`dropTimeout`):
   - Cancel the timeout task if still pending, remove the drop from `FileService`'s active drops, and deliver **one** `drop` turn via `Host.deliverFiles(_:refusedOffset:type:at:)`: file URLs in pasteboard order followed by arrived promised entries in pasteboard order, with `refusedOffset` carrying the failed/non-regular/timed-out promise count.
   - Update `Host.deliverFiles` so when `refusedOffset > 0` (every promise in a drop failed, was non-regular, or timed out leaving `entries.isEmpty`), the host still dispatches the `drop` turn `{ files: [], refused: refusedOffset }` rather than dropping the event (`guard !entries.isEmpty || refusedOffset > 0`), satisfying `invOneEventPerDrop`.
   - Any arrived entry exceeding `pageHandles.free` adds to `refused` (`TempFile` objects for surplus entries are dropped immediately so their files and directory are deleted).
9. If the `ui-drop-zone` node is removed from the tree (or `WindowHost` closes / `reload()` retires the `Host`) before delivery (`zoneRemoved`), cancel the timeout task, delete any files already written in the drop directory, remove the directory if empty, and drop all late hops.

`host/interfaces.json` and `host/PROVENANCE.md` add the symbols needed at #141 (note `NSOperationQueue` and `unlink` are already in the catalog): `_OBJC_CLASS_$_NSFilePromiseReceiver` (`AppKit`), `_OBJC_CLASS_$_NSFileManager` (`Foundation`), `_NSTemporaryDirectory` (`Foundation`), `_open` (`libSystem`), `_fstat` (`libSystem`), and `_fstat$INODE64` (`libSystem`, `"only": ["x86_64-macos"]`), each with Apple developer documentation or POSIX man-page evidence.

A sandboxed app needs no extra entitlement beyond `com.apple.security.files.user-selected.read-write` (`Grants.files`): promised files are written into the app's own container temporary directory.

## Modelling

Quint. This issue adds `models/file_drops.qnt`, for a single `drop` event gathering asynchronous work from external processes:

- State: `drops` in flight (each with its file URLs, promise slots `Waiting | Posted | Arrived | Failed`, timer state, and `zoneMounted`), files in each drop's directory, and `delivered` events.
- Actions: `dropBegin`, `promisePosted(drop, promise, found)`, `promiseArrive`, `promiseFail`, `dropTimeout`, `dropDeliver`, `zoneRemoved`, `lateArrival`, and `entryReleased` (last `TempFile` dropped).
- Invariants:
  - `invOneEventPerDrop`: a drop sends at most one event, and sends one once all promises report while the zone is mounted;
  - `invRefusedCounted`: `deliveredFiles + refused == droppedItems`;
  - `invTemporaryOwnedOrDeleted`: every file in a drop's directory is owned by a live `TempFile` entry or an active waiting drop, and removed once the last owner goes;
  - `invLateArrivalDiscarded`: an arrival after `dropTimeout` or `zoneRemoved` is never delivered and leaves no file on disk.
- Witness runs: `mixedUrlAndPromiseDropTest`, `promiseFailsTest`, `zoneRemovedMidDropTest`, `timeoutThenLateArrivalTest`.
- `host/tests/FileDropsModelTests.swift` replays generated traces against `DropCoordinator` with stand-in receivers, restates the four witness runs, and runs a seeded walk.

Capture validation: `dropBegin`, `dropTimeout`, `dropDeliver`, `zoneRemoved`, and `entryReleased` are recorded on `@MainActor`. Each reader records `promisePosted(drop, promise, found)` on the operation queue before hopping, and `@MainActor` records `promiseArrive`, `promiseFail`, or `lateArrival` when the hop runs. The finding parameter is `Came`, `Errored`, or `NotAFile` (both `Errored` and `NotAFile` count toward `refused`). The operation queue may wait for the recorder. The model takes the handle limit and timeout as constants and defines `restore` and `matches`. Captures come from promised-drop specs in `examples/checksum` and `tests/apps/files`.

roc-star. No Roc logic changes, so no suite is added.

## Tests

A spec has no external app to drag from. `(drop "tests/fixtures/photo.jpg" :promised)` makes `Spec.swift` copy the fixture into a per-drop directory from the operation queue as a source app would, exercising gathering, single-event delivery, and cleanup. `(drop "a.txt" (promised "b.jpg" :fails))` exercises a failing promise.

Checksum (`examples/checksum`) adds a spec verifying a promised file against a pasted digest. `tests/apps/files` adds specs for a mixed URL + promise drop, a failed promise counted in `refused`, temp-file deletion after releasing the `File` handle, and unmounting the drop zone before promise completion.

A spec gives the host a path, so no test covers what `DropZoneView` reads from the pasteboard, for file URLs or for promises. A host test covers it: it writes two file URLs and a promise to a private `NSPasteboard`, and gives `performDragOperation(_:)` an `NSDraggingInfo` of its own that holds it. The files arrive in the pasteboard's order, a URL that names no file is refused, and a file whose name needs escaping keeps its name.

## Documentation

- `docs/services.adoc` ("Files", reference): document that `Ui.drop_zone` accepts promised drags as temporary copies owned by the app, and that promises that fail or miss the 60-second cutoff increment `refused`.
- `docs/specs.adoc` (reference): document `:promised` and `(promised … :fails)` on `drop`.
- `docs/architecture-services.adoc` ("Files", explanation): document `NSFilePromiseReceiver`, the per-drop directory, `TempFile` cleanup, and `models/file_drops.qnt`, with a Mermaid sequence diagram of two promises gathering across the operation queue and `@MainActor`.
- `docs/conventions.adoc` ("The models", reference): add `models/file_drops.qnt`.
- Release notes: "A drop zone accepts files dragged from Mail, Photos and other apps that promise their files."

## Examples

Checksum (`examples/checksum`) verifies an attachment dragged straight from Mail. No app logic changes, demonstrating that `Ui.drop_zone` uses one handler for Finder drags and promised files; a comment on Checksum's drop zone notes that a promised file is a temporary copy. Contrived multi-promise and failure cases live in `tests/apps/files`.

## Performance

- **What can grow:** promises in one drop, bytes in each promised file and drops in flight. One arrival must cost the same whatever the number of promises, and no file's bytes enter the page.
- **Record:** Checksum's promised-file spec and the mixed and failed specs in `tests/apps/files`. Add a scenario in `bench/app` that drops 4, 64 and 512 promised files.
- **Expected cost:** one hop to the main actor for each arrival, constant work in it, and one `drop` turn for the whole drop with allocations linear in the files. Every `open`, `fstat` and delete is off the main thread. One sleeping task for the timeout, cancelled on delivery, and at most four writers. Bound one turn per drop in the spec.
- **Look for:** a scan of all slots on each arrival to see whether the drop is complete, a turn for each file, and a large surplus deleted on the main thread.
- **Queries:** `turns`, `allocations`, `slow_ticks` for the hops and `resources`. `transitions` counts arrivals and deliveries in a lossless capture.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `DropZoneView` (`host/elements/DropZoneKind.swift`) registers for `[.fileURL] + NSFilePromiseReceiver.readableDraggedTypes` and routes promised drags through `FileService` and `Host.deliverFiles(_:refusedOffset:type:at:)` on `@MainActor` (delivering `{ files: [], refused: N }` when all promises fail or time out per `invOneEventPerDrop`, and gating on `Grants.files` once `security/02-grants-files.md` lands).
- [ ] Promises fulfill via `receivePromisedFiles(atDestination:options:operationQueue:reader:)` on a bounded host `OperationQueue` into a private `0700` per-drop directory under `NSTemporaryDirectory()`, hopping back to `@MainActor` via `Task { @MainActor in ... }`, preserving pasteboard order (URLs then promises), wrapping arrived regular files in `TempFile` + `DropDirectory` cleanup, enforcing the 60-second cutoff, and deleting unmounted/late/surplus files cleanly.
- [ ] The host test that drops a private pasteboard passes, for file URLs alone and with a promise.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `_OBJC_CLASS_$_NSFilePromiseReceiver`, `_OBJC_CLASS_$_NSFileManager`, `_NSTemporaryDirectory`, `_open`, `_fstat`, and `_fstat$INODE64` (`"only": ["x86_64-macos"]`) with Apple/POSIX provenance.
- [ ] `models/file_drops.qnt` (`invOneEventPerDrop`, `invRefusedCounted`, `invTemporaryOwnedOrDeleted`, `invLateArrivalDiscarded`), `host/tests/FileDropsModelTests.swift` (plain/ASan/TSan), and capture validation pass.
- [ ] `:promised` and `(promised … :fails)` specs in `examples/checksum` and `tests/apps/files` pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `host/src/drop_target.rs` and `Ui.file_drop_target` accept shell items; there is no file-promise equivalent.
- https://developer.apple.com/documentation/appkit/nsfilepromisereceiver
- https://developer.apple.com/documentation/appkit/nsfilepromisereceiver/receivepromisedfiles(atdestination:options:operationqueue:reader:)
- https://developer.apple.com/documentation/appkit/nsfilepromisereceiver/readabledraggedtypes
