---
title: Bookmark a folder so an app can reopen it in a later launch
area: files
kind: feature
size: S
depends_on: ["Reopen a chosen file after a relaunch with a bookmark", "Add folder handles: choose a folder, list it and open its children", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, host/Bookmarks.swift, host/Folders.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, models/bookmarks.qnt, tests/star/files, docs/ui.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/security.adoc, examples/checksum, tests/apps/files, host/tests/BookmarksModelTests.swift, docs/files.adoc]
---

An app can remember a folder the user chose and open it again the next time it launches: the library a player scans at start, a watched downloads folder, the project an editor had open. "Reopen a chosen file after a relaunch with a bookmark" gives an app this for a single file. A folder is the case Windows has (`Folder.bookmark`, `Files.open_bookmark`), and it is the one that keeps an app from asking for the same folder on every launch. Today nothing an app can store reopens anything: a handle lasts until the app quits (`host/Files.swift:30-41`).

## Proposed API

Added to `Files.Folder`:

```roc
		## Remember this folder.
		bookmark : Folder -> Engine.Ask(Bookmark, RememberError)
```

and to `Files`:

```roc
	## Open a remembered folder. A folder that was moved or renamed on
	## the same volume is still found.
	open_folder_bookmark : Bookmark -> Engine.Ask(Folder, ReopenError)
```

`ReopenError` gains one tag, `WrongKind`: a file's bookmark was opened as a folder, or a folder's as a file.

```roc
Engine.on_post(
	cells.chosen.signal(),
	|folder| [folder.bookmark()],
	Engine.react(|_, answer| match answer {
		Ok(mark) => [Engine.command(Engine.storage_set(Local, { key: "library", value: mark.to_str() }))]
		Err(_) => []
	}),
)
```

`Bookmark`, `RememberError`, `ReopenError` and `forget_bookmark` are the file issue's, unchanged. `Folder.bookmark` is Windows' name. The opening function is not: on Windows `Files.open_bookmark` answers a `Folder`, and here that name is taken by the file issue, where it answers a `File`. See the open question.

## Host work

The store, the token and the bookmark calls are the file issue's (`host/Bookmarks.swift`). This issue adds a kind to each record and a second way in and out.

- A record says whether it is a file's or a folder's. `Folder.bookmark` (Windows' kind 49) makes the bookmark data from the path the folder's descriptor has now, `fcntl(F_GETPATH)`, on `Files.queue`, and writes the record on the main thread.
- `open_folder_bookmark` (Windows' kind 50) looks the token up on the main thread and resolves it on `Files.queue`, with `NSURLBookmarkResolutionWithoutUI` and `NSURLBookmarkResolutionWithoutMounting` so that reopening never shows a dialog or mounts a server. It opens the result with `O_DIRECTORY` and mints the folder's handle on the main thread. A record of the other kind answers `WrongKind` without resolving, and so does a resolved item that is no longer a directory.
- The folder asks' 10 second timer applies: a reopen that outlives it answers `Unavailable`, and the late result is dropped.
- A second bookmark of a folder the store already holds answers the token it has, as Windows' does, so a user who chooses the same library twice does not use up the 256.

No symbol is new.

A sandboxed app is where a folder bookmark matters most, since a path is no use to it. The record is made with the security scope, as the file issue describes, and Apple documents that access to a chosen folder covers what is inside it. The host starts access when it reopens the folder and gives it up when the folder's handle and every child handle opened under it have gone; "Let an app opt in to the App Sandbox" owns that rule, and this issue adds the folder's children to the holders it counts.

## Modelling

Quint. `models/bookmarks.qnt` is written by "Reopen a chosen file after a relaunch with a bookmark", the security area's issue. This issue extends it.

- State added: each record's kind, and for a reopened folder the child handles opened under it.
- Actions added: `folderBookmark`, `openFolderBookmark`, `openChild`, and for other programs `moveFolder` and `replaceFolderWithFile`, named as that issue names `moveFile` and `deleteFile`.
- Invariants added: `invBookmarkKindKept` (a file's record never answers a folder handle, and the reverse); `invReopenedFolderScoped` (a child opened under a reopened folder lies inside the folder the user chose, wherever it has moved); and `invBookmarkOpensItsFile` now reads "its file or folder".
- Witness runs to keep: `folderBookmarkRelaunchReopenTest`, `movedFolderReopensTest`, `wrongKindTest`, `sameFolderTwiceOneRecordTest`, and for `finishOnFileQueue` the pair `folderReplacedByFileTest` (with `replaceFolderWithFile` written out) and `notADirectoryFoundTest` (the finding alone), which end in one state.
- `host/tests/BookmarksModelTests.swift` gains the new actions in its replay, restates these witness runs and extends its walk, with temporary directories.

The model is validated from captures, since making and resolving a bookmark run on the file queue (`host/Files.swift:219`). `folderBookmark` and `openFolderBookmark` are recorded on the main thread when asked. The crossing is the pair that issue defines: `finishOnFileQueue`, recorded on the file queue with the outcome, and `deliverAnswer`, recorded on the main thread when the hop runs. `openChild` is recorded on the main thread.

No capture holds another program's action. `finishOnFileQueue` is the action that looks, and to that issue's findings (made, found, stale, gone, not mounted) this one adds `notADirectory`, which `replaceFolderWithFile` causes. `moveFolder` causes `found` or `stale`, whichever the system reports, and the host cannot tell a folder that moved from one that stayed when the system does not say stale, so the model merges those. `notADirectory` answers `WrongKind`, as a record of the other kind does. That second case is answered on the main thread with no `finishOnFileQueue` at all, so a capture already tells the two apart and no finer finding is needed.

The record bound and the handle limit stay constants, and `restore` and `matches` gain the record kinds. Captures come from the recent-folder specs of Checksum (`examples/checksum`).

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `folder-bookmark-wire`: both requests read back to their operands, and the reopen answer's decoder is total and answers `WrongKind` for its code and for no other.
- `tests/star/files/perf.roc`: no workload. The requests are a token and a handle, of fixed size.
- `examples/checksum/tests/star/correctness.roc` gains a property over the recent list in `logic/`: adding a folder already listed moves it to the top and never grows the list past ten.

## Tests

A spec run uses no system bookmark, as in the file issue: records are kept in memory. This issue adds a step that seeds a folder's record before mount, `(bookmark "bm-…01" "tests/fixtures/release")`, beside `(local-storage "recent" "bm-…01")`.

Checksum's specs cover a recent folder opened at launch and verified, a recent folder that has since been deleted (shown as missing, then removed), and a folder bookmarked and reopened across a `(reload)`. A folder's token given to `open_bookmark` (`WrongKind`) is a spec of the fixture `tests/apps/files`.

## Documentation

`docs/files.adoc`, "Work with files and folders", is the how-to chapter.

- `docs/ui.adoc`, "Effects", the bookmarks entry the file issue adds (reference): folders, `WrongKind`, and that one folder has one bookmark.
- `docs/files.adoc`, "Reopen a folder the next time the app launches" (how-to): storing the token, reopening at boot and handling a folder that is gone, taken from Checksum's recent list.
- `docs/specs.adoc`, the spec steps (reference): the `bookmark` step.
- `docs/architecture-services.adoc`, "Folders" (explanation): the record's kind and the two service kinds.
- `docs/security.adoc` (explanation): a folder's bookmark covers what is inside the folder, so an app that stores one keeps that reach across launches until it forgets it.
- Release notes: "`Folder.bookmark` and `Files.open_folder_bookmark` reopen a chosen folder in a later launch."

## Examples

Checksum (`examples/checksum`) gains a Recent list of the folders it has verified. Choosing one opens and verifies it again with no panel, which is how someone checks a downloads folder every week. A folder that has since been deleted is shown as missing, with a Remove button that forgets its bookmark. Music (`examples/starter`) shows the single-file case, its queue reopened at launch, under the security area's issue.

The new code stores each token in local storage, reopens the list at boot and handles `FileGone` for one entry without losing the rest. Its comments say what a token is and is not (it carries no path and means nothing to another app) and when to call `forget_bookmark`. The list's order and its bound of ten are pure logic in `logic/`.

## Open questions

- Which function gets the name `open_bookmark`. Windows gives it to folders. The file issue gives it to files and this draft follows with `open_folder_bookmark`. I recommend Windows' way round, `open_bookmark` for a folder and `open_file_bookmark` for a file, so that Roc ported from Windows compiles unchanged; that renames one function in the file issue.

## References

- "Reopen a chosen file after a relaunch with a bookmark", for the store, the token and the sandbox's entitlement.
- Windows: `platform/FilesInternal.roc` (`Folder.bookmark`, `open_bookmark`, kinds 49 and 50), `host/src/effects/bookmarks.rs` (one token a path), `roc-native-windows/models/file_capabilities.qnt` (`invBookmarkAuthorityBounded`, `bookmarkSaveAndReopenTest`).
- https://developer.apple.com/documentation/foundation/nsurl/bookmarkdata(options:includingresourcevaluesforkeys:relativeto:)
- https://developer.apple.com/documentation/foundation/nsurl/bookmarkresolutionoptions
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
