---
title: Accept promised files on a drop zone
area: files
kind: feature
size: S
depends_on: ["Check a whole folder in Checksum"]
needs_roc_signals_release: no
touches: [host/effects/Files.swift, host/effects/FileService.swift, host/effects/TempFile.swift, host/driver/Spec.swift, host/interfaces.json, host/PROVENANCE.md, cli/Spec.roc, scripts/src/Spec.roc, host/tests/, bench/app, tests/apps/files, examples/checksum, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc]
---

A person can drag an attachment out of Mail, a photo out of Photos or a picture out of a browser onto a `Ui.drop_zone`, and the app gets it like any other file. These apps promise the file and write it only after the drop. Today the zone refuses such a drag, because it takes file URLs alone.

## API

None is new. The files arrive in `on_drop`, and what failed counts in `refused`.

## Host work

- **What is taken.** An item of the pasteboard with a file URL is that file, and otherwise a promise. An item that offers both counts once. A web address is neither. An older sender can promise several files on one item, so don't count one file for each `NSFilePromiseReceiver`.
- **Place.** A folder for each drop in the folder of the run (`RunFolder.current.path()`, `runs/.run-<number>` in Application Support), which "Check a whole folder in Checksum" adds. The call blocks, so it runs off the main thread. Don't add a second folder of this kind.
- **Reading the pasteboard.** `PasteboardFiles` reads its items on the main thread in small parts, and the promises are found there too.
- **Drags from inside the app.** A zone refuses a drag only if it contains the drag's source, so that a short slip in a list ends there. Any other zone takes the file, also one in the same window. A list with `on_move` offers `.move` and `.copy` inside the app: lists answer `.move` and zones `.copy`. Outside the app a source offers only `.copy`. The mask is set in `host/elements/RowDrag.swift`, which "Drag a file out of the app" changes too.
- **Off the main thread.** The sender's files arrive on an operation queue. `deliverFiles` stays the one way in. Its list holds a given file, a received `TempFile` or something that has gone, in the order of the pasteboard, and leaves room for the folders of "Accept folders on a drop zone". It carries `TempFile`s and no open files, so that `OpenedFiles` keeps its bound on descriptors.
- **What the host may delete.** `TempFile` unlinks its path, and the sender chooses the name. So take a file over only if it lies directly in the folder of that drop. Never deliver a file after an error, because it can be a part. Remove promised packages, partial files and the folder of the drop on their own. `removeAll` at quit has to know of each. Take the name with `FileEntry.name(at:)`.
- **A received file is the app's own copy**, so `isTemporary` is true. `Clipboard.copy_files` answers `NotSaved` for it, as for a file that a job built.
- **What the person sees.** After half a second the zone shows a spinner and a Stop button. The keyboard and VoiceOver reach the button, VoiceOver hears what is on its way, and the layout of the zone doesn't move. There is no percentage, because no progress of the sender is known.
- **Stop** delivers what has come and counts the rest in `refused`.
- **No time limit.** A large video can take long. Stop and quitting are the ways out of a sender that never answers, and the manual says so in a sentence.
- **Order.** One turn for each drop, once all of its files are there. A later drop on the same zone waits behind the one on its way. Other zones and all other input go on.
- **Quit** waits, as for files that are being opened or copied, and after about two seconds shows the same notice with Quit Anyway. The claim (`beginSelection`) starts at the drop, and only the opening waits for the files.
- **When the zone or the window goes**, or the page reloads, the files are deleted and nothing is delivered.

The catalog probably needs `NSFilePromiseReceiver` and `NSPasteboardURLReadingFileURLsOnlyKey`, with Apple's public documentation as evidence.

## Performance

- **What can grow:** the promised files of a drop.
- **Record:** a drop of promised files in `bench/app` at its three sizes.
- **Expected cost:** constant work on the main thread for each file that arrives, and one turn for the drop.
- **Look for:** a walk over all files of the drop when one arrives, and files that are opened or deleted on the main thread.

## Tests

No model: all of the state changes on the main thread.

- The harness is the sender in a spec, with steps to promise files on a zone, deliver one and fail one. `tests/apps/files`: files and promises in one drop, one that fails, Stop, two drops on one zone, two zones, and a zone that goes before its files come. Checksum checks a promised file.
- A host test reads a private pasteboard with a real `NSFilePromiseProvider`, if that works in one process, and has an item with both a URL and a promise. Others cover a file outside the folder of the drop, a partial file, a package, a quit, and what is left on the disk after each.
- By hand: an attachment from Mail, a photo from Photos, also one that is still in iCloud, and a picture from Safari.

## Documentation

`docs/services.adoc` ("Files"), `docs/files.adoc`, `docs/specs.adoc` (the steps), `docs/architecture-services.adoc` ("Files") and the release notes.
