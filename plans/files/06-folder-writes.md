---
title: Write, rename and delete files inside a chosen folder
area: files
kind: feature
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FolderInternal.roc, platform/FolderHost.roc, host/effects/Folders.swift, host/effects/FileWriter.swift, host/workers/HostedFolders.swift, host/zig/src/folder.zig, host/interfaces.json, host/PROVENANCE.md, host/tests/FoldersTests.swift, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/folders, bench/app, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc]
---

An app can write, rename, delete and trash files in a folder that the user chose, without a save panel for each. Today a job can only list such a folder and open what is in it, and `Files.save_file` asks for every file.

## Proposed API

Effects of a worker job, beside `open_file!` and `open_folder!` in `Files.Folder`:

```roc
create_folder! : Folder, Str => Try(Folder, WriteError)
write_file! : Folder, WriteFileProps => Try(Engine.File, WriteError)
rename_file! : Folder, RenameFileProps => Try({}, WriteError)
delete_file! : Folder, Str => Try({}, WriteError)
trash_file! : Folder, Str => Try({}, WriteError)

WriteFileProps := { path : Str, source : Engine.File, existing : [Refuse, Replace] ?? Refuse }
RenameFileProps := { from : Str, to : Str, existing : [Refuse, Replace] ?? Refuse }
```

- `WriteError` has the cases of `OpenError`, and `AlreadyExists`, `DiskFull` and `Unreadable` for the source.
- `create_folder!` makes one folder, whose parent exists, and answers with it.
- A copy is `open_file!` and then `write_file!`, so there is no call of its own for it. Text and bytes become a file with `Files.build!`.
- `trash_file!` is for what the user knows about, and `delete_file!` for what the app made itself. No call deletes or trashes a folder.

## Host work

- Each call is a `FolderCall` (`host/workers/HostedFolders.swift`), so its work runs in `FolderEntry.jobs` and the job holds no thread meanwhile. There is no time limit beside the task's own.
- `FolderPath` checks each path. `FolderEntry` goes to the parent one part at a time and follows no link, as for reading.
- `write_file!` writes a new file in the parent with `FileWriter`, and gives it its name once it is whole. A stop or a failure removes the new file. `Refuse` needs a rename that fails if the name is taken, in one step.
- `Replace` on a file that is there must keep its Finder tags, permissions and creation date. `FileManager.replaceItemAt` does that, but it takes paths. Decide how the target can't become a link or another folder between the check and the replacement, and test it.
- `trash_file!` uses `FileManager.trashItem`, which takes a path too. The same question holds.
- An open `File` of the app keeps the bytes that it had.
- New symbols, such as `renameatx_np`, `mkdirat` and `unlinkat`, need reviewed entries in `host/interfaces.json`.

## Performance

- **What can grow:** The size of a written file, and the files in the folder.
- **Record:** A scenario in `bench/app` that writes files of three sizes, and renames one beside three numbers of others.
- **Expected cost:** Writing follows the file's size. Renaming, deleting and trashing cost the same at every size.
- **Look for:** A listing taken again after each write.

## Tests

- `FoldersTests`: a name that is taken, a link in the path and one swapped in meanwhile, a full disk, a stop halfway with nothing left behind, and tags kept by `Replace`.
- `tests/apps/folders`: each call once, on a scratch folder. The spec grammar needs a step that reads a file of that folder. In a spec nothing goes to the user's Trash.

## Documentation

`docs/services.adoc` ("Folders"), `docs/files.adoc` ("Read a folder", with a part on writing), `docs/specs.adoc` and `docs/architecture-services.adoc` ("Folders").
