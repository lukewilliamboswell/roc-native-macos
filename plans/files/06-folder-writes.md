---
title: Write, copy, rename and delete files inside a chosen folder
area: files
kind: feature
size: M
depends_on: ["Add folder handles: choose a folder, list it and open its children", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, host/effects/Folders.swift, host/effects/Files.swift, host/effects/FileService.swift, host/effects/Effects.swift, host/core/HandleTable.swift, host/core/Requests.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, host/PROVENANCE.md, cli/Spec.roc, scripts/src/Spec.roc, models/file_capabilities.qnt, host/tests/FileCapabilitiesModelTests.swift, tests/star/files/, examples/checksum, tests/apps/files, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

An app can write, copy, rename, delete, and trash files inside a folder the user chose without prompting a save panel for every file. Today `Files.save_file` writes one user-prompted file at a time.

## Proposed API

Added to `Files.Folder` in `platform/Files.roc` (backed by `platform/FileInternal.roc`):

```roc
		## Create the folders of a relative `/`-separated path inside this
		## folder and answer the last one. Existing directories succeed.
		create_dir : Folder, Str -> Engine.Ask(Folder, FolderWriteError)

		## Write at most 32 MiB of bytes to a relative path inside this
		## folder. Parent directories must already exist.
		write_bytes : Folder, WriteBytesProps -> Engine.Ask(Engine.File, FolderWriteError)

		## Write a copy of a file the app holds, streamed off the main
		## thread at any size.
		write_file : Folder, WriteFileProps -> Engine.Ask(Engine.File, FolderWriteError)

		## Copy a regular file from one relative path inside this folder to
		## another.
		copy_file : Folder, CopyFileProps -> Engine.Ask(Engine.File, FolderWriteError)

		## Rename or move a regular file between relative paths inside this
		## folder.
		rename_file : Folder, RenameFileProps -> Engine.Ask(Engine.File, FolderWriteError)

		## Remove a regular file permanently.
		delete_file : Folder, Str -> Engine.Ask({}, FolderWriteError)

		## Move a regular file to the Trash, where the user can restore it.
		## Answers `Unavailable` on a volume with no Trash.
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

All seven operations validate every path (`path`, `from`, `to`) with the shared `validate_relative_path` helper in `FileInternal.roc` before sending (non-empty, `<= 1024` UTF-8 bytes, no NUL `\0` or `\`, no leading/trailing `/`, no empty/`.`/`..` segment -> `InvalidPath`), and `write_bytes` enforces `bytes.len() <= 32 MiB` (`33_554_432` bytes -> `TooLarge`) before sending.

`trash_file` is macOS-specific (moving user files to Trash rather than deleting permanently); `DiskFull` stays separate from `Unavailable`; and `TooManyHandles` is checked up front by reserving a `pageHandles` slot before disk writes begin (`invHandleCeilingRespected`).

## Host work

Kinds `53..58` (`create_dir`, `write_bytes`, `write_file`, `copy_file`, `rename_file`, `delete_file`) match Windows, and `trash_file` takes `SERVICE_FX` `200` (request body `folder_token:u64` at handle index `0`, `path:str`), recorded in `docs/wire-numbers.adoc`. `trash_file` returns `terminal = 1` answer tag `24` (empty body for `{}`) on success, or error tag `13` (`FileFailed`) with `u8` error byte `1` `NotFound`, `2` `PermissionDenied` (decoded to `AccessDenied`), `3` `IsDirectory` (decoded to `Unavailable`), or `4` `Unavailable` (other OS error or volume without Trash). Every folder write kind carries `Authority.grant(.files, denied: .answer([253]))` (`NotGranted` byte `253`).

On `@MainActor`, `FileService` reserves 1 slot in `Host.pageHandles` up front for handle-returning operations (`TooManyHandles` if full) and applies the 10-second folder timeout (`TimedOut` -> `Unavailable`, releasing the reserved slot and discarding late results). `CANCEL` stops streamed writes at the next chunk, unlinks any temp file, and releases the reserved slot.

All operations execute on `Files.queue` and resolve parent directories component-by-component starting at `folderFD` using `openat(currentFD, seg, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)` (closing intermediate descriptors via `defer`). Any symlink component fails with `ELOOP` and maps to `NotFound` (`LinkInPath` in captures):

- `create_dir` walks segments calling `mkdirat(currentFD, seg, 0o755)` and opening `openat(currentFD, seg, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)`. If a symlink or regular file sits at `seg`, it returns `NotFound` (`LinkInPath`) or `AlreadyExists` without following symlinks, and otherwise mints a `Folder` handle for the final directory.
- `write_bytes` and `write_file` handle new files and existing targets separately to preserve macOS metadata without sacrificing atomic creation:
  - For `FailIfExists`, or for `Overwrite` when the target leaf does not yet exist (`fstatat(parentFD, leaf, ..., AT_SYMLINK_NOFOLLOW)` returns `ENOENT`), open a temporary file (`.roc-tmp-<random>`) in the target parent directory with `openat(parentFD, tmpName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)`, write bytes or stream `source` via `Files.chunks` (`pread` + pre/post `fstat` stamp check, mapping source change to `Unreadable`), flush with `fsync(tmpFD)`, close `tmpFD`, and commit via `renameat` (new file under `Overwrite`) or `renameatx_np(parentFD, tmpName, parentFD, leaf, RENAME_EXCL)` (`FailIfExists`), falling back to `linkat` + `unlinkat(tmpName)` on `ENOTSUP` (or `Unavailable` if `linkat` also returns `ENOTSUP`).
  - For `Overwrite` when the target leaf already exists (verified to be a non-symlink regular file under `parentFD`, with its path resolved via `fcntl(existingFD, F_GETPATH)`), stage the temp file inside `FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: targetURL, create: true)` using `open(..., O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)`, write/stream, flush with `fsync(tmpFD)`, close `tmpFD`, and commit via `FileManager.default.replaceItemAt(targetURL, withItemAt: tmpURL, backupItemName: nil, options: [])`. This preserves Finder tags, `birthtime`, Spotlight comments, ACLs, and permissions, and avoids iCloud Drive/FileProvider churn on `.roc-tmp-*` files in the destination folder.
  - Any failure or `CANCEL` removes the temp file (via `unlinkat(parentFD, tmpName, 0)` or removing the item-replacement temp directory) inside `defer` (`invNoTemporaryLeft`).
- `copy_file` opens the source relative path under `folderFD` via per-component `openat(O_NOFOLLOW)` + `fstat` `S_ISREG` (`NotFound` on missing/symlink/directory) and writes atomically to `to` as `write_file` does.
- `rename_file` resolves both `from` and `to` parent directories via `openat(O_NOFOLLOW)`, verifies the `from` leaf is not a directory via `fstatat(..., AT_SYMLINK_NOFOLLOW)`, executes `renameat` / `renameatx_np(RENAME_EXCL)` (with `linkat` + `unlinkat` fallback on `ENOTSUP`), and opens the renamed file into the reserved handle slot.
- `delete_file` calls `unlinkat(parentFD, leaf, 0)` (never `AT_REMOVEDIR`, refusing directories and never following a symlink leaf).
- `trash_file` (`SERVICE_FX` `200`) opens the leaf with `openat(parentFD, leaf, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)`, verifies non-directory (`!S_ISDIR`, returning `IsDirectory` byte `3` otherwise), resolves its path via `fcntl(fd, F_GETPATH)`, closes `fd`, and calls `FileManager.default.trashItem(at:resultingItemURL:)`.

Overwriting a path replaces it with a new inode, so any existing `Engine.File` handle to the old file keeps reading its original snapshot (`invOldHandleReadsOldContentAfterOverwrite`).

`host/interfaces.json` and `host/PROVENANCE.md` add `mkdirat`, `unlinkat`, `renameat`, `renameatx_np`, `linkat`, and `fsync` in `libSystem` (POSIX / Apple man pages), plus `NSFileManager` in `Foundation` (shared with `files/08`).

Under App Sandbox (`com.apple.security.files.user-selected.read-write`), access to a chosen folder covers creating and replacing files inside it.

## Modelling

Quint. Extends `models/file_capabilities.qnt` with folder writes:

- State added: file content versions, in-flight temp files, and `reservedSlots`.
- Actions added: `reserveWriteSlot`, `writePosted(write, found)`, `folderCreateDir`, `folderWriteBytes`, `folderWriteFile`, `folderCopyFile`, `folderRenameFile`, `folderDeleteFile`, `folderTrashFile`, `releaseWriteSlot`, plus `envLateArrival`, `envSwapDirForLink`, `envVolume`.
- Invariants added: `invConflictPolicyRespected`, `invDenialLeavesTargetUntouched`, `invNoTemporaryLeft`, `invScopedAuthority` (writes never escape the chosen folder), and `invHandleCeilingRespected` (including `reservedSlots`).
- Witnesses: `scopedTraversalAndWriteTest`, `failIfExistsRefusalUntouchedTest`, `handleCeilingRefusalWithoutLeakTest`, `oldHandleReadsOldContentAfterOverwriteTest`, plus `lateArrivalLosesToExclusiveRenameTest` / `existsFoundAtRenameTest`.
- `host/tests/FileCapabilitiesModelTests.swift` replays traces and witnesses against `Folders` in a temp directory.

Capture validation: `@MainActor` records `reserveWriteSlot`, `releaseWriteSlot`, and the seven completion actions. `Files.queue` records `writePosted(write, found)` (`Done | Exists | LinkInPath | Missing | SourceStampDiffers | Denied | DiskFull | NoExclusiveRename | Failed`) before hopping. Captures come from Checksum (`examples/checksum`) and `tests/apps/files`.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `folder-write-wire`: round-trips all seven requests, checks `write_bytes` `32 MiB` cap (`TooLarge`), applies `validate_relative_path` across `path`, `from`, and `to` (`InvalidPath`), and verifies total decoding.
- `tests/star/files/perf.roc`, workload `write request`: building `write_bytes` across `64 KiB` to `16 MiB` declares `max_growth: Linear`.
- `examples/checksum/tests/star/correctness.roc`: `Sums.render` output round-trips back through `Sums.parse`.

## Tests

Spec steps `(folder "tests/fixtures/release" :scratch)` and `(expect-folder-file "SHA256SUMS" "text")` run against temporary scratch directories; in spec mode, `trash_file` moves files to an isolated `trash/` subdirectory inside the run's temp dir so developer Trash is untouched.

Checksum specs test Create Checksums… (`FailIfExists`, prompt, then `Overwrite`) and moving a failed download to Trash. `tests/apps/files` tests `create_dir`, `copy_file`, `rename_file`, `delete_file`, `write_bytes` to `"../x"` (`InvalidPath`), symlink traversal (`NotFound`), `TooLarge` (`> 32 MiB`), and `TooManyHandles`.

## Documentation

- `docs/services.adoc` ("Files", reference): document all seven `Folder` write methods, `ConflictPolicy`, defaults, `FolderWriteError`, the `32 MiB` bound, atomic replacement, and `delete_file` vs `trash_file`.
- `docs/files.adoc` ("Write into a folder the user chose", how-to): write with `FailIfExists`, confirm with the user on `AlreadyExists`, then write with `Overwrite`, using Checksum.
- `docs/specs.adoc` (reference): document `:scratch` on `folder` and `(expect-folder-file …)`.
- `docs/architecture-services.adoc` ("Folders", explanation): document component-by-component `openat(O_NOFOLLOW)`, `itemReplacementDirectory` + `replaceItemAt` for `Overwrite` on existing targets, temp files + `renameat`/`renameatx_np(RENAME_EXCL)` for new files and `FailIfExists`, and `linkat` fallback.
- `docs/wire-numbers.adoc`: confirm kinds `53..58` and record `SERVICE_FX` `200` (`trash_file`) and answer tag `24`.
- `docs/search-config.tsv`: add the seven `Folder` write methods and `ConflictPolicy`.
- Release notes: "A `Files.Folder` can create folders and write, copy, rename, delete and trash files inside itself."

## Examples

Checksum (`examples/checksum`) adds Create Checksums… (hashing every file and writing `SHA256SUMS` with `FailIfExists`, prompting before `Overwrite`) and a Trash action on failed rows. Comments explain the two-step conflict workflow and when to use `trash_file` over `delete_file`.

## Decisions

- **Use `itemReplacementDirectory` + `replaceItemAt` for `Overwrite` on existing files**: Stage in `FileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: targetURL, create: true)` and commit with `FileManager.replaceItemAt` when overwriting an existing file, while keeping `renameat` / `renameatx_np(RENAME_EXCL)` for creating new files and `FailIfExists`. `replaceItemAt` preserves Finder tags, `birthtime`, Spotlight comments, ACLs, and permissions and prevents iCloud Drive/FileProvider folders from churning on transient `.roc-tmp-*` files.
- **Provide both `delete_file` and `trash_file`**: Keep `delete_file` for app-managed temp/cache cleanup and `trash_file` for user files so apps never pollute the user's Trash with internal artifacts or silently bypass Trash for user data.
- **Omit folder deletion and trashing**: Leave recursive directory deletion and folder trashing out of `Files.Folder` (matching Windows), avoiding high-blast-radius destructive tree operations.

## Performance

- **What can grow:** the bytes written (to 32 MiB), the size of a copied file, path depth and writes in flight. Renaming, deleting and trashing must not depend on the file's size or on how many files the folder holds.
- **Record:** Checksum's Create Checksums and trash specs, and `tests/apps/files`. Add a scenario in `bench/app` that writes and copies 64 KiB, 2 MiB and 16 MiB files into a scratch folder, and renames one among 16, 256 and 4,096 others. The `write request` workload in `tests/star/files/perf.roc` checks linear building.
- **Expected cost:** one request and one answer turn for each operation. `write_file` and `copy_file` send handles or paths, so their command bytes are the same at every size. `write_bytes` copies its payload once into the command. All disk work is on `Files.queue`, in fixed chunks.
- **Look for:** bytes copied again on the main actor before the write, a copied file read whole into memory, and a full listing taken again after each write by the example.
- **Queries:** `turns`, `allocations`, `effects`, `slow_ticks` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Files.Folder` write methods (`create_dir`, `write_bytes`, `write_file`, `copy_file`, `rename_file`, `delete_file`, `trash_file`), `ConflictPolicy`, `validate_relative_path` (`InvalidPath`), and `32 MiB` `write_bytes` cap (`TooLarge`) pass in Roc before sending.
- [ ] `host/effects/Folders.swift` enforces `Authority.grant(.files, denied: .answer([253]))`, reserves `pageHandles` slots with `10 s` timeout cleanup, traverses paths component-by-component via `openat(O_NOFOLLOW | O_DIRECTORY)`, commits `Overwrite` on existing targets via `FileManager.url(for: .itemReplacementDirectory, ...)` + `replaceItemAt` (preserving metadata), uses `O_CREAT | O_EXCL | O_NOFOLLOW` temp files + `fsync` + `renameat`/`renameatx_np(RENAME_EXCL)`/`linkat` for new files and `FailIfExists`, and unlinks temps on error/`CANCEL`.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `mkdirat`, `unlinkat`, `renameat`, `renameatx_np`, `linkat`, `fsync`, and `NSFileManager`; `docs/wire-numbers.adoc` records `SERVICE_FX` `200` (`trash_file`) and answer tag `24`.
- [ ] `models/file_capabilities.qnt`, `host/tests/FileCapabilitiesModelTests.swift` (plain/ASan/TSan), capture validation, and `tests/star/files/{correctness,perf}.roc` + `examples/checksum/tests/star/correctness.roc` pass.
- [ ] `:scratch` / `(expect-folder-file …)` specs in `examples/checksum` and `tests/apps/files` pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/FilesInternal.roc` (`create_dir`..`delete_file`, kinds `53..58`), `host/src/effects/folder_write.rs`, `docs/security.adoc`.
- https://developer.apple.com/documentation/foundation/filemanager/trashitem(at:resultingitemurl:)
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
- `man 2 rename` (`renameatx_np`, `RENAME_EXCL`), `man 2 mkdirat`, `man 2 unlinkat`, `man 2 link`, `man 2 fsync`.
