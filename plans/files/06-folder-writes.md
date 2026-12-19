---
title: Write, copy, rename and delete files inside a chosen folder
area: files
kind: feature
size: M
depends_on: ["Add folder handles: choose a folder, list it and open its children", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, host/Folders.swift, host/Files.swift, host/Effects.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/architecture-services.adoc, models/file_capabilities.qnt, host/tests/FileCapabilitiesModelTests.swift, tests/star/files, examples/checksum, tests/apps/files, docs/files.adoc]
---

An app can write into a folder the user chose without showing a save panel for each file: an exporter writes 200 converted images, a project tool creates its subfolders, a cleaner moves files to the Trash. Today the only way a page puts a file on disk is `File.save`, which opens one save panel a file (`host/Files.swift:372-392`).

## Proposed API

Added to `Files.Folder`:

```roc
		## Create the folders of a `/`-separated path inside this folder
		## and answer the last one. A folder that already exists is not an
		## error.
		create_dir : Folder, Str -> Engine.Ask(Folder, FolderWriteError)

		## Write at most 32 MiB of bytes to a path inside this folder. The
		## folders above the file must exist.
		write_bytes : Folder, WriteBytesProps -> Engine.Ask(Engine.File, FolderWriteError)

		## Write a copy of a file the app holds, streamed off the main
		## thread at any size.
		write_file : Folder, WriteFileProps -> Engine.Ask(Engine.File, FolderWriteError)

		## Copy a file from one path inside this folder to another.
		copy_file : Folder, CopyFileProps -> Engine.Ask(Engine.File, FolderWriteError)

		## Rename or move a file between paths inside this folder.
		rename_file : Folder, RenameFileProps -> Engine.Ask(Engine.File, FolderWriteError)

		## Remove a file for good.
		delete_file : Folder, Str -> Engine.Ask({}, FolderWriteError)

		## Move a file to the Trash, where the user can put it back.
		## `Unavailable` on a volume that has no Trash.
		trash_file : Folder, Str -> Engine.Ask({}, FolderWriteError)
```

```roc
	ConflictPolicy : [Overwrite, FailIfExists]

	WriteBytesProps := { path : Str, bytes : List(U8), on_conflict : ConflictPolicy ?? Overwrite }
	WriteFileProps := { path : Str, source : Engine.File, on_conflict : ConflictPolicy ?? Overwrite }
	CopyFileProps := { from : Str, to : Str, on_conflict : ConflictPolicy ?? FailIfExists }
	RenameFileProps := { from : Str, to : Str, on_conflict : ConflictPolicy ?? FailIfExists }

	FolderWriteError : [NotGranted, NotFound, AlreadyExists, InvalidPath, AccessDenied, DiskFull, TooLarge, Unreadable, TooManyHandles, Unavailable, Refused]
```

```roc
folder.write_bytes({ path: "export/${name}.csv", bytes: Str.to_utf8(csv), on_conflict: FailIfExists })
```

Every name, default and bound is Windows', with three changes. `trash_file` is new: the Trash is where a Mac user expects a removed file to go, and an app should be able to choose it. `DiskFull` is separate from `Unavailable`, as it is in `SaveError`. `TooManyHandles` reports a write that succeeded on disk when the app had no slot for the resulting file; the host reserves the slot before it writes, so nothing is written in that case.

## Host work

Six of the seven requests take Windows' kinds 53 to 58. `trash_file` takes a new kind in the files range, recorded in the chapter that "Record the platform's wire numbers in one chapter of the manual" adds. Each runs on `Files.queue` and answers on the main thread, where the new file's handle is minted into a slot reserved before the work began. Each is covered by the folder asks' 10 second timer. `CANCEL` stops a streamed write at its next chunk and removes the temporary file.

Paths are resolved as the folder's reads resolve them: each segment is opened under the one before it with `openat(O_NOFOLLOW | O_DIRECTORY)`, so a write cannot follow a symbolic link out of the folder. Roc refuses an empty segment, `.`, `..`, a leading `/` and a path over 1024 bytes as `InvalidPath` before sending, and the host checks again.

- `create_dir` calls `mkdirat` for each segment and treats `EEXIST` on a directory as success.
- `write_bytes` and `write_file` create a temporary file beside the destination with `openat(O_CREAT | O_EXCL)`, write it, call `fsync`, and move it onto the name. With `Overwrite` the move is `renameat`, which replaces an existing file in one step. With `FailIfExists` it is `renameatx_np(RENAME_EXCL)`, which fails with `EEXIST` and so answers `AlreadyExists` without a window between the check and the write.
- `copy_file` opens the source under the folder and then writes as `write_file` does.
- `rename_file` uses the same two rename calls directly.
- `delete_file` is `unlinkat`. It refuses a directory.
- `trash_file` opens the file under the folder, takes its current path with `fcntl(F_GETPATH)` and calls `-[NSFileManager trashItemAtURL:resultingItemURL:error:]`.

`man 2 rename` says `RENAME_EXCL` works "on file systems that support it" and fails with `ENOTSUP` elsewhere. On `ENOTSUP` the host falls back to `linkat`, which also fails if the name exists, followed by `unlinkat` of the old name. A volume that supports neither answers `Unavailable`.

A write replaces the destination with a new file, so a handle the app already holds on the old file keeps reading the old content.

`host/interfaces.json` gains `mkdirat`, `unlinkat`, `renameat`, `renameatx_np`, `linkat` and `fsync` in libSystem, and the class `NSFileManager` in Foundation.

A sandboxed app needs `com.apple.security.files.user-selected.read-write`, the entitlement "Let an app opt in to the App Sandbox" writes for `Grants.files`. Its grant on a chosen folder covers the folder's contents, so the temporary file beside the destination is allowed.

## Modelling

Quint. This issue extends `models/file_capabilities.qnt` with the writes, following the same part of `roc-native-windows/models/file_capabilities.qnt`.

- State added: each file's content version, the temporary files in flight, and `reservedSlots` for writes that will answer a handle.
- Actions added: `reserveWriteSlot`, `writePosted`, `folderCreateDir`, `folderWriteBytes`, `folderWriteFile`, `folderCopyFile`, `folderRenameFile`, `folderDeleteFile`, `folderTrashFile`, `releaseWriteSlot`, and for other programs `envLateArrival` (a file appears at the destination after the write began), `envSwapDirForLink` and `envVolume` (the folder's volume stops taking writes: denied, full or failing).
- Invariants added: `invConflictPolicyRespected` (`FailIfExists` never replaces a file, a late arrival included); `invDenialLeavesTargetUntouched` (a refused write changes no file and no handle count); `invNoTemporaryLeft`; and `invScopedAuthority` now also says nothing outside the folder is written. `invHandleCeilingRespected` counts reserved slots.
- Witness runs to keep, the first three under the Windows model's names: `scopedTraversalAndWriteTest`, `failIfExistsRefusalUntouchedTest`, `handleCeilingRefusalWithoutLeakTest`, then `oldHandleReadsOldContentAfterOverwriteTest`, and for `writePosted` the pair `lateArrivalLosesToExclusiveRenameTest` (with `envLateArrival` written out) and `existsFoundAtRenameTest` (the finding alone), which end in one state.
- `host/tests/FileCapabilitiesModelTests.swift` gains the new actions in its replay, restates these witness runs and extends its walk.

The model stays validated from captures. `reserveWriteSlot` and `releaseWriteSlot` are recorded on the main thread. The file queue records `writePosted(write, found)` when the rename or the removal has taken effect and before it hops. The main thread records the operation's own action (`folderWriteBytes` and the six others) when the hop runs and the answer is delivered or dropped. The model's bounds stay constants and `restore` and `matches` gain the content versions and the reserved slots. Captures come from Checksum's Create Checksums… and Trash specs and from `tests/apps/files`.

No capture holds an `env` action. `writePosted` is the one action that looks, and its finding is `Done`, `Exists`, `LinkInPath`, `Missing`, `SourceStampDiffers`, `Denied`, `DiskFull`, `NoExclusiveRename` or `Failed`. The model's action takes the finding as a parameter and brings the tree into agreement with it before taking the host's step.

- `envLateArrival` causes `Exists`. The host looks once, at the exclusive rename, so a file that arrived late and one that was always there are one finding and one answer, and the model merges them.
- `envSwapDirForLink` causes `LinkInPath`. It answers `NotFound` as `Missing` does, and `invScopedAuthority` is about the link, so the host records them apart.
- `envVolume` causes `Denied`, `DiskFull` and `Failed`. `NoExclusiveRename` and `Failed` both answer `Unavailable`; only the first means nothing was tried, so the host records them apart.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `folder-write-wire`. Each of the seven requests reads back to its props. `write_bytes` is `TooLarge` exactly above 32 MiB. The path check is applied to `path`, `from` and `to` alike, so no request with a refused path is ever sent.
- `tests/star/files/perf.roc`, workload `write request`: building `write_bytes` for 64 KiB to 16 MiB is `Linear`.
- `examples/checksum/tests/star/correctness.roc`: the property that a checksum list written by `Sums.render` parses back to the same entries now covers the lists Create Checksums… writes.

## Tests

Specs write into a scratch copy of a fixture directory: `(folder "tests/fixtures/release" :scratch)` copies it to a temporary directory the run removes, and `(expect-folder-file "SHA256SUMS" "text")` compares a file inside it. In a spec run `trash_file` moves the file to a `trash` directory inside the run's temporary directory, so a run never touches the developer's Trash.

Checksum's specs cover Create Checksums… in a folder with no list, the same in a folder that has one (the app asks, then overwrites), and a failed download moved to the Trash. A copy, a rename, a delete, a created folder and `write_bytes` to `"../x"` answering `InvalidPath` are specs of the fixture `tests/apps/files`.

## Documentation

`docs/files.adoc`, "Work with files and folders", is the how-to chapter.

- `docs/ui.adoc`, "Effects", Folders (reference): the seven writes, the two conflict policies and each one's default, the 32 MiB bound, that a write replaces the whole file in one step, and the difference between `delete_file` and `trash_file`.
- `docs/files.adoc`, "Write into a folder the user chose" (how-to): writing with `FailIfExists`, asking the user, then writing with `Overwrite`, taken from Checksum.
- `docs/specs.adoc`, the spec steps (reference): `:scratch` on `folder`, and `expect-folder-file`.
- `docs/architecture-services.adoc`, "Folders" (explanation): the temporary file, the two renames and the fallback.
- Release notes: "A `Files.Folder` can create folders and write, copy, rename, delete and trash files inside itself."

## Examples

Checksum (`examples/checksum`) gains Create Checksums…: for a folder with no `SHA256SUMS` it hashes every file and writes one, which is what a person publishing a release needs. A failed download can be moved to the Trash from its row.

The new code writes with `FailIfExists` and, on `AlreadyExists`, asks before writing again with `Overwrite`. Its comments say why the first write refuses to replace, and why the app trashes a user's file where it would delete one of its own. A reader learns the two-step write that never destroys a file by surprise.

## Open questions

- Whether `delete_file` should exist beside `trash_file`. I recommend both: an app clearing its own generated files should not fill the user's Trash, and an app removing the user's files should.
- Whether to delete or trash a folder. I recommend neither: Windows has no folder delete, and removing a tree is the easiest way for a bug to destroy a user's work.

## References

- Windows: `platform/FilesInternal.roc` (`create_dir` to `delete_file`, the four props, `ConflictPolicy`, `FolderWriteError`, kinds 53 to 58, `max_inline_write_bytes`), `host/src/effects/folder_write.rs`, `docs/security.adoc` ("A `Files.Folder` supports …").
- https://developer.apple.com/documentation/foundation/filemanager/trashitem(at:resultingitemurl:)
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
- `man 2 rename` (`renameatx_np`, `RENAME_EXCL`), `man 2 mkdirat`, `man 2 unlinkat`, `man 2 link`, `man 2 fsync`.
