---
title: Accept folders on a drop zone
area: files
kind: feature
size: S
depends_on: ["Check a whole folder in Checksum"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FolderInternal.roc, platform/FileInternal.roc, platform/Ui.roc, host/effects/Files.swift, host/effects/Folders.swift, host/elements/, host/driver/Spec.swift, tests/apps/folders, examples/checksum, docs/ui.adoc, docs/services.adoc, docs/files.adoc, docs/specs.adoc]
---

A person can drop a folder on a window, as they can choose one with `Files.pick_folder`. Today a dropped folder only counts in `refused`.

## Proposed API

`Received` is also what a file button, `Files.pick_files` and `App.events` give, and none of these should start to deliver folders to an app that doesn't expect them. So a drop zone says whether it takes folders:

```roc
Ui.drop_zone({ on_drop: Engine.handle(receive), folders: Received }, content)
```

`folders : [Refused, Received] ?? Refused`. `Ui.paste_files` gets the same choice, because a pasted folder counts in `refused` too. With `Received`, the folders of a drop arrive in a new field, `Received.folders : List(Files.Folder)`, which is empty everywhere else. A folder past the app's limit of open folders counts in `refused`.

## Host work

`deliverFiles` opens the dropped folders on its queue with `FolderEntry`, whose `GivenFile` ends the access of a sandboxed app. One event then carries handles of two kinds, files before folders, with a count of each. A package, such as an app, is a folder. 

During a drag the zone may look only at what the pasteboard holds. A look at the disk could hold up the window, for instance on a network volume. Whether AppKit's option for the type of a URL (`urlReadingContentsConformToTypes`) reads the disk isn't known, so measure that first. If it does, the zone highlights for every file URL, and the drop decides what it takes.

A dropped link to a folder counts as the folder that it leads to, because the person chose what Finder shows them. Links inside a folder are still not followed.

`(drop "path")` in a spec takes a folder when the zone does.

## Performance

- **What can grow:** The folders of one drop, at most 256.
- **Record:** A drop of one folder that holds many files, in `tests/apps/folders`.
- **Expected cost:** One open for each folder. Nothing in it is read before a job lists it.
- **Look for:** `entry-scan` in the turn of a drop.

## Tests

- `tests/apps/folders`: a drop of a file, a folder and a link to a folder, on a zone that takes folders and on one that doesn't.
- `FileServiceTests`: one event with handles of both kinds, and a drop past the limit.

## Documentation

`docs/ui.adoc` (`drop_zone`), `docs/services.adoc` ("Files"), `docs/files.adoc` ("Read a folder") and `docs/specs.adoc` (`drop`).

## Examples

Checksum reads a dropped folder as it reads one that was chosen.
