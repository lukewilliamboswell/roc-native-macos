---
title: Hold files by descriptor and raise the handle cap to 4096
area: files
kind: refactor
size: M
depends_on: ["Give the host's handle table a kind for each resource", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/Files.swift, host/Workers.swift, host/Audio.swift, host/App.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/architecture-services.adoc, docs/specs.adoc, models/handle_table.qnt, host/tests/HandleTableModelTests.swift, models/README.md, examples/checksum, tests/apps/files]
---

A file the app holds keeps reading after the user renames it, moves it or puts it in the Trash, and a file edited in place answers `Unreadable` instead of bytes from two versions. An app can also hold 4096 files, up from 64. Today the host keeps each file as an absolute path (`host/Files.swift:30-41`) and reopens that path for every read (`host/Files.swift:499`). A moved file is `Unreadable`. A file replaced by another at the same path is read as the new file under the old size: cut short if it grew, and `Unreadable` only if it shrank (`host/Files.swift:508`, `docs/architecture.adoc:869-870`). The cap is `handleCapacity = 64` (`host/Files.swift:47`), and Music (`examples/starter`) already budgets around it (`docs/apps.adoc:156-157`).

The folder, bookmark and save issues all build on the entry this one defines, so it lands before them. It does not depend on the engine upgrade: reads keep their kinds 11, 13 and 14 on either side of it.

## Host work

`FileEntry` gains an open descriptor in place of trusting its path. `fileEntry(_:)` opens the file with `open(O_RDONLY | O_CLOEXEC)`, calls `fstat` on the descriptor, keeps only a regular file, and records its size and modification time. A small class owns the descriptor and closes it when the last entry naming it goes, the way `TempFile` already owns a builder's file (`host/Workers.swift:259`). Entries copied into a request, a worker job or the audio session share it.

`Files.chunks` reads with `pread` at an explicit offset, so one descriptor serves several jobs at once with no shared position. It compares `fstat` with the recorded size and modification time before the first chunk and after the last. A difference is `Unreadable`, which is what roc-signals specifies for a file the user changed (design.md, "Files").

The results by case:

- Renamed, moved within the volume, or trashed: reads go on, because the descriptor follows the file.
- Replaced by a new file at the same path, which is how most Mac apps save: reads return the content that was picked. The app holds a snapshot.
- Edited in place: `Unreadable`.
- On a volume that was ejected or disconnected: `Unreadable`.

`object_url`, `Audio`'s `Load` (`host/Audio.swift:129`) and the save copy need a path. They ask for the current one with `fcntl(F_GETPATH)` when they run, so they follow a move too. A file with no path left answers as an unavailable file does today.

Opening and `fstat` run on the main thread when files arrive, where `realpath` and `stat` run now (`host/Files.swift:265-271`). Reads stay on `Files.queue` and on worker threads. The owning class is immutable after it is built, so it crosses threads as `FileEntry` values already do.

The file kind's limit on the page grows to 4096, Windows' number, and the page's table grows with it. A worker instance's table stays at 64: it bounds the files and builders one job holds (`host/Workers.swift:734`), and that bound does not change here. `HandleTable.mint` scans for a free slot (`host/Files.swift:96`); at 4096 it keeps a free list.

A GUI app starts with a soft limit of 256 open files (`launchctl limit maxfiles` prints `256 unlimited` on macOS 26). At launch the host raises it with `setrlimit(RLIMIT_NOFILE)` to `min(OPEN_MAX, rlim_max)`, the form `man 2 setrlimit` requires. A file that cannot be opened because descriptors ran out is counted in `Received.refused`.

`host/interfaces.json` gains `open`, `fstat`, `fcntl`, `getrlimit` and `setrlimit` in libSystem, each with its POSIX manual page as evidence, and `fstat$INODE64` for x86-64 beside the `stat$INODE64` already there. `pread` and `close` are in the catalog.

Two costs come with a held descriptor. A volume cannot be ejected while the app holds a file on it. And reading an iCloud Drive file whose content is not downloaded blocks until macOS has fetched it (Apple's TN3150 calls this materialization). The block is on `Files.queue`, off the main thread, and a cancelled read ends when the blocked call returns.

For a sandboxed app, "Let an app opt in to the App Sandbox" must measure one thing: whether a descriptor opened while the user's grant is active stays readable after `stopAccessingSecurityScopedResource`. If it does, the host can give access up as soon as the file is open, and the handle needs no scope held for its lifetime.

## Modelling

Quint. This issue extends `models/handle_table.qnt`, the model "Check host state machines with Quint models in the gate" writes for `HandleTable`, with what can hold a file's entry while the table changes.

- State added: a small file system, where each file has an identity, a content version, a path and a volume that is mounted or not; the identity and stamp each entry took at mint; `jobs`, the reads in flight, each with its own copy of an entry and a range, as `File.slice` gives; and for each open descriptor, the set of its owners.
- Actions added, named as the host's functions are: `deliverFiles` (several mints, some refused), `startRead`, `readPosted`, `finishRead` and `cancelRead`, `sendToWorker` (a job's input carries an entry into the worker's table), `workerAnswer` (an answer's file is minted on the page), and four for other programs: `envRename`, `envReplace` (a new file at the same path), `envEditInPlace` and `envEject`. No action closes a descriptor: the model keeps each descriptor's owners by name and closes it in whichever step removes the last one.
- Invariants added: `invReadIsSnapshotOrUnreadable` (a finished read holds bytes of the version stamped at mint, or it is `Unreadable`); `invDescriptorOwned` (a descriptor is open exactly while the table, a job or a worker holds an entry that names it); `invRefusedCounted` (each delivery mints and refuses exactly what was offered). The file kind's limit is one of the model's constants: 4096 on the page and 64 in a worker.
- Witness runs to keep: `capRefusalAndReclaimTest`, `movedFileStillReadsTest`, `replacedFileReadsSnapshotTest`, `releaseDuringReadTest` (Roc drops a handle while a job reads it; the job finishes and the descriptor closes after it) and `workerCrossingTest`. Each action that looks at the disk has a pair that ends in one state, the first with the `env` step written out and the second with the finding alone: `editedInPlaceUnreadableTest` and `editFoundAtReadTest` for `readPosted`, `ejectedBeforeOpenTest` and `missingFoundAtDeliveryTest` for `deliverFiles`.
- `host/tests/HandleTableModelTests.swift` gains the new actions in its replay, restates these witness runs as cases of the same names, and extends its seeded walk. It drives `HandleTable`, `Files.fileEntry` and `Files.chunks` against a temporary directory. An `env` step in a trace is no call: before each host call the driver makes the directory agree with the trace's next state, with real renames, replacements and writes, and afterwards it checks that the host found what the trace says. An eject cannot be staged in a temporary directory, so the driver stands in for it at the read's test seam. The test asserts that a descriptor is open before the step the trace says removes its last owner and closed after it.

The model is validated from captures, and this issue adds to what is recorded, because a read runs on the file queue (`host/Files.swift:219`) or on a worker's thread. `deliverFiles`, `startRead`, `cancelRead` and `finishRead` are recorded on the main thread. `readPosted(job, found)` is recorded on the thread that read, before it hops; `finishRead` is recorded when the hop runs and the result is delivered or dropped, so the crossing is those two actions. Every thread here may wait for the recorder, so nothing is handed off through a ring. The model takes the two limits as constants and its `restore` and `matches` gain the jobs; `restore` derives each descriptor's owners from the entries and jobs a snapshot lists. Captures come from the specs of Checksum (`examples/checksum`) and of the fixtures `tests/apps/files` and `tests/apps/workers`.

No capture holds an `env` action. The host action that looks records what it found, and the model's action takes the finding as a parameter, brings the model's file system into agreement with it through one pure function, and then takes the host's step.

- `deliverFiles` records, for each path it was offered, `Opened`, `Missing` or `NotRegular`, and how many it refused for the cap. `envRename` and `envEject` before the open cause `Missing`. `NotRegular` is a directory the user offered and no other program's doing. `envReplace` before the open is merged: the host opens whatever the path names and cannot tell.
- `readPosted` records `Read`, `StampDiffers`, `Gone` or `BadDescriptor`. `envEditInPlace` causes `StampDiffers` and `envEject` causes `Gone`. All three failures answer `Unreadable`, so this is where the host records more than Roc is told. No `env` action causes `BadDescriptor`, which is `EBADF` from `fstat` or `pread`, so the model refuses a capture that holds one.
- `envRename` and `envReplace` after the open have no action that looks. A read goes through the descriptor and never asks what the path names, which is what `movedFileStillReadsTest` and `replacedFileReadsSnapshotTest` show, and those witnesses are why the two actions stay. The asks that take a path with `F_GETPATH` are outside this model.

No transition is recorded for a descriptor closing, since the close happens on whichever thread lets go last. Each owner's release is recorded by the thread that owns that owner. A table records `drainReleased` on its instance's thread, as the tooling issue instruments it. `startRead` and `sendToWorker` are recorded on the main thread before the entry's copy is handed over. A read's copy travels back with its result, and the main thread records `finishRead` and then lets go, so the file queue never holds the last owner. A close that came early shows in a capture as `BadDescriptor` from a read whose owner still exists.

roc-star. This issue changes no Roc, so it adds no suite.

## Tests

Specs need a file they may change. `files` and `drop` gain `:scratch`, which gives the app a temporary copy of each fixture, and two steps act on those copies: `(rename-scratch "hello.txt" "moved.txt")` and `(rewrite-scratch "hello.txt" "new text")`. Everything runs against real files in a temporary directory; nothing is simulated.

- In `tests/apps/files`, a spec picks a scratch file, renames it and still gets its digest, then rewrites it and gets `Unreadable`.
- In `tests/apps/files`, a spec picks 65 files and expects all 65 with none refused.
- In Checksum, a spec verifies a file after `rename-scratch`, and one shows "Changed while reading" after `rewrite-scratch`.

## Documentation

- `docs/ui.adoc`, "Effects", the Files entry (reference): the cap of 4096, that a held file follows a rename or a move, that a file saved over by another app reads as it was when picked, and that a file edited in place is `Unreadable`.
- `docs/architecture-services.adoc`, "Files" (explanation): the descriptor and its owner, the check around a read, the raised descriptor limit, and the two costs (a volume that will not eject, a read that waits for iCloud). A Mermaid sequence diagram shows a read crossing from the main thread to the file queue and back, with the two checks.
- `docs/specs.adoc`, the spec steps (reference): `:scratch`, `rename-scratch` and `rewrite-scratch`. The note about leaving 4 of 64 handles free goes from Music's description.
- `models/README.md`: the model's row gains the new invariants.
- Release notes: "An app can hold 4096 files, up from 64. A held file now follows a rename or move, and a file edited after it was picked reads as `Unreadable`."

## Examples

Checksum (`examples/checksum`). A release of several hundred files verifies in one drop, a file the user moves to another folder while it is being hashed still verifies, and a file still being downloaded shows "Changed while reading" in place of a wrong verdict.

The new code is one arm in the function that turns a digest's answer into a row's verdict. Its comment tells the reader what `Unreadable` means on this platform, why the app shows it as a state of the file and offers to check again, and that following a moved file takes no code at all. The 65-file case and the bare rename and rewrite cases need no screen of their own, so they are specs of the fixture `tests/apps/files`.

## Open questions

- Descriptor or path. The alternative keeps the path, records the file's device and inode, and checks them at each read. It holds no descriptors and leaves volumes free to eject, but a moved file stays `Unreadable`. I recommend the descriptor: Windows binds a read handle at the pick for the same reason, and moving a file in Finder while an app has it open is ordinary on a Mac.
- The cap. "Give the host's handle table a kind for each resource" keeps 64 until a feature needs more. I recommend 4096 for files on the page, as Windows has: a folder listing returns up to 256 files a page, so 64 cannot hold one page.

## References

- Windows: `host/src/effects/files.rs:38` (`MAX_HANDLES = 4096`); `docs/ui.adoc`, "File pickers and drops" ("Reads, hashes, image decoding, and export use the held file even if its name changes"); `docs/architecture.adoc`, "Carry authority in bounded handles".
- roc-signals `design.md`, "Files": a changed file answers `Unreadable`; a `File` is a snapshot.
- `man 2 open`, `man 2 pread`, `man 2 fcntl` (`F_GETPATH`), `man 2 setrlimit`.
- https://developer.apple.com/documentation/technotes/tn3150-getting-ready-for-data-less-files
