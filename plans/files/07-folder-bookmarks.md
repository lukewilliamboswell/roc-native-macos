---
title: Remember a folder so an app can open it in a later launch
area: files
kind: feature
size: S
depends_on: []
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, platform/FolderInternal.roc, host/effects/RememberedFiles.swift, host/effects/Folders.swift, host/effects/FileService.swift, host/tests/RememberedFilesTests.swift, examples/checksum, tests/apps/stored-files, docs/services.adoc, docs/files.adoc, docs/architecture-services.adoc, docs/security.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

An app can remember a folder that the user chose and open it again in a later launch, such as a player's music library or an editor's project. `Files.remember`, `Files.remembered` and `Files.forget` do this for one file, under a key that the app chooses. This plan adds the same for a folder.

## Proposed API

```roc
	## Remember where this folder is, under `key`.
	remember_folder : Str, Folder -> Engine.Ask({}, RememberError)

	## Open the folder that is remembered under `key`.
	remembered_folder : Str -> Engine.Ask(Folder, RememberedError)
```

Files and folders share their keys, and `Files.forget` forgets either. Asking for a file where a folder is remembered answers `WrongKind`, which also joins the errors of `Files.remembered`, and so does the reverse.

## Host work

`RememberedFiles` keeps the records, so nothing new is stored but the kind, in the next version of the record. A record of the version before is one of a file.

- `remember_folder` makes the bookmark from the place of the folder's descriptor, on `FileService.reading`.
- `remembered_folder` resolves it with the options that a file has: nothing is shown and no disk is connected. It opens the place with `O_DIRECTORY | O_NOFOLLOW`.
- The `GivenFile` that starts the access goes to the `FolderEntry`, which every file and folder opened under it holds. So the access ends when the last of them is released.
- A request that is cancelled or fails ends the access, closes the descriptor and gives its place among the 256 folders back.
- No failure forgets the record.

## Tests

- Host tests: a folder that moved is found, one that a file replaced answers `WrongKind`, a missing disk and a folder without permission answer as for a file, and the access lasts until the last file under the folder is released.
- Checksum: check a folder again after `(reload)`, and one that has gone.
- `tests/apps/stored-files`: `WrongKind` in both directions.

## Documentation

`docs/services.adoc` ("Remembered files"), `docs/files.adoc` ("Open a file again in the next launch"), `docs/architecture-services.adoc`, `docs/security.adoc` (the permission covers all that is in the folder until it is forgotten), `docs/wire-numbers.adoc` and `docs/search-config.tsv`, and a line in the release notes.

## Examples

Checksum keeps the folders that it checked last and opens one when the user chooses it, not as it starts, because macOS can ask about the folder.

## Performance

- **What can grow:** the folders that are remembered. To open one costs the same however many there are, and lists nothing in it.
- **Record:** the scenario `remember-many` of `bench/app` covers the records, which folders share. No bench of their own is needed.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).
