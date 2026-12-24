---
title: Bookmark a folder so an app can reopen it in a later launch
area: files
kind: feature
size: S
depends_on: ["Check a whole folder in Checksum", "Reopen a chosen file after a relaunch with a bookmark", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, host/core/BookmarkStore.swift, host/effects/Bookmarks.swift, host/effects/Folders.swift, host/effects/FileService.swift, host/effects/Effects.swift, host/core/HandleTable.swift, host/driver/Spec.swift, host/tests/BookmarksModelTests.swift, cli/Spec.roc, scripts/src/Spec.roc, models/bookmarks.qnt, tests/star/files/, examples/checksum, tests/apps/files, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/security.adoc, docs/conventions.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

An app can remember a folder the user chose and reopen it across launches—a player's music library, a watched downloads directory, or an editor's project folder. `security/07-file-bookmarks.md` adds this for individual files (`Files.open_file_bookmark`); this plan adds `Folder.bookmark` and `Files.open_bookmark` for folders, matching Windows.

## Proposed API

A folder has a handle kind of its own (`HandleKind.folder`), and its `FolderEntry` holds the `GivenFile` that ends a sandboxed app's access. A reopened folder is made in the same way and counts to the same limit of 256.

Added to `Files.Folder` and `Files` in `platform/Files.roc` (backed by `platform/FolderInternal.roc`):

```roc
	## Remember this folder (`Folder` method).
	bookmark : Folder -> Engine.Ask(Bookmark, RememberError)

	## Open a remembered folder. Finds folders moved or renamed on the
	## same volume.
	open_bookmark : Bookmark -> Engine.Ask(Folder, ReopenError)
```

`ReopenError` adds `WrongKind`: a file bookmark passed to `open_bookmark`, a folder bookmark passed to `open_file_bookmark`, or a resolved bookmark whose target on disk is no longer the expected kind.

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

`Bookmark`, `RememberError`, and `forget_bookmark` come unchanged from `security/07-file-bookmarks.md`. Using `open_bookmark` for folders and `open_file_bookmark` for files matches Windows (`Folder.bookmark` / `Files.open_bookmark`).

## Host work

Builds on `BookmarkStore` (`host/core/BookmarkStore.swift`) and `Bookmarks` (`host/effects/Bookmarks.swift`):

- Each record stores its kind (`.file` or `.folder`).
- `Folder.bookmark` (`kind 49`, `Authority.grant(.files, denied: .answer([253]))`) checks that the handle is a folder (`NotWholeFile` otherwise), resolves its current path via `fcntl(fd, F_GETPATH)`, deduplicates against existing `.folder` records for the same canonical `(dev, ino)` identity (returning the existing token without consuming another of the 256 slots), enforces the 256-record cap (`TooManyBookmarks`), and creates bookmark data on `Files.queue` with `[.withSecurityScope]` (read-write, which folder writes in `files/06` need) before storing on `@MainActor`.
- `Files.open_bookmark` (`kind 50`, `Authority.grant(.files, denied: .answer([253]))`) checks `BookmarkStore` on `@MainActor` (`UnknownBookmark` if absent, `WrongKind` immediately if the record is `.file`), reserves 1 `pageHandles` slot (`TooManyHandles` / `Refused` if full), and resolves on `Files.queue` with `[.withSecurityScope, .withoutUI, .withoutMounting]`, in `FolderEntry.jobs`:
  - Immediately after resolution, calls `url.startAccessingSecurityScopedResource()` (wrapping the exact resolved `URL` in a `GivenFile`) *before* checking `isStale` and refreshing bookmark data, so refreshing a stale bookmark under App Sandbox has active security scope.
  - If `isStale == true`, rebuilds bookmark data with `[.withSecurityScope]` on `Files.queue` while `GivenFile` is active and updates `BookmarkStore` on `@MainActor` **only if** `forget_bookmark` did not remove the token while the resolve was in flight (`invForgetRevokes`); otherwise drops `GivenFile` (calling `stopAccessingSecurityScopedResource()`), closes any opened FD, releases the reserved slot, and answers `UnknownBookmark`.
  - If the resolved target is not a directory (`open(..., O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)` fails with `ENOTDIR`/`ELOOP`), drops `GivenFile` (`stopAccessingSecurityScopedResource()`), releases the slot, and answers `WrongKind`.
  - If the request is cancelled, releases the reserved slot and ensures any late resolve drops `GivenFile` (`stopAccessingSecurityScopedResource()`) and closes its FD cleanly.
  - Retains the `GivenFile` on the reopened `Folder`'s `FolderEntry` and shares it across every child `FileEntry` and subfolder opened under it, balancing `stopAccessingSecurityScopedResource()` on every error, cancel, forget, and final-release path so access ends only once the folder and every child handle opened from it are gone.

No new symbol joins `host/interfaces.json`.

## Modelling

Quint. Extends `models/bookmarks.qnt` from `security/07-file-bookmarks.md`:

- State added: each record's kind (`.file | .folder`), and child handles opened under a reopened folder.
- Actions added: `folderBookmark`, `openFolderBookmark`, `openChild`, plus `moveFolder` and `replaceFolderWithFile`.
- Invariants added: `invBookmarkKindKept` (file and folder bookmarks never cross kinds), `invReopenedFolderScoped`, and `invBookmarkOpensItsFile` updated for files and folders.
- Witnesses: `folderBookmarkRelaunchReopenTest`, `movedFolderReopensTest`, `wrongKindTest`, `sameFolderTwiceOneRecordTest`, plus `folderReplacedByFileTest` / `notADirectoryFoundTest`.
- `host/tests/BookmarksModelTests.swift` replays traces and witnesses against `BookmarkStore` and `Folders` in temp directories.

Capture validation: `@MainActor` records `folderBookmark`, `openFolderBookmark`, and `openChild`. `Files.queue` records `finishOnFileQueue` (adding `NotADirectory` beside `Made | Found | Stale | Gone | NotMounted`) before hopping to `deliverAnswer`. Captures come from `examples/checksum` recent-folder specs.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `folder-bookmark-wire`: round-trips both requests and verifies total decoding including `WrongKind`.
- `examples/checksum/tests/star/correctness.roc`: adding an already-listed recent folder moves it to the top and keeps at most 10 entries.

## Tests

Spec runs store bookmark records in memory (`(bookmark "bm-…01" "tests/fixtures/release")` paired with `(local-storage "recent" "bm-…01")` in `cli/Spec.roc`, `scripts/src/Spec.roc`, and `host/driver/Spec.swift`).

Checksum specs cover reopening a recent folder at launch, handling a deleted folder (`FileGone` + Remove button), and bookmarking + reopening across `(reload)`. `tests/apps/files` tests `WrongKind` (passing a folder bookmark to `open_file_bookmark` and a file bookmark to `open_bookmark`), and deduplication when bookmarking the same folder twice.

## Documentation

- `docs/services.adoc` ("Files", reference): document `Folder.bookmark`, `Files.open_bookmark`, `WrongKind`, and deduplication per folder.
- `docs/files.adoc` ("Reopen a folder the next time the app launches", how-to): store tokens, reopen at boot, and handle `FileGone` using Checksum's recent list.
- `docs/specs.adoc` (reference): document `(bookmark …)`.
- `docs/architecture-services.adoc` ("Folders", explanation): document record kinds and kinds `49` and `50`.
- `docs/security.adoc` (explanation): note that a folder bookmark persists access to the folder's subtree across launches until revoked with `forget_bookmark`.
- `docs/conventions.adoc` ("The models", reference): update `models/bookmarks.qnt`.
- `docs/wire-numbers.adoc`: confirm kinds `49` and `50`.
- `docs/search-config.tsv`: add `open_bookmark`, `WrongKind`.
- Release notes: "`Folder.bookmark` and `Files.open_bookmark` reopen a chosen folder in a later launch."

## Examples

Checksum (`examples/checksum`) maintains a bounded Recent list (10 folders max) in local storage, reopening them at launch and letting users remove `FileGone` entries with `forget_bookmark`. Pure recent-list ordering lives in `logic/`.

## Decisions

- **Assign `Files.open_bookmark` to folders and `Files.open_file_bookmark` to files**: Match Windows' `Files.open_bookmark` signature (which returns `Folder`) so Roc code ported from Windows compiles unchanged, consistent with `security/07-file-bookmarks.md`.
- **Create read-write security-scoped folder bookmarks and start access before stale refresh**: Always create folder bookmarks with `[.withSecurityScope]` (never `.securityScopeAllowOnlyReadAccess`) so reopened folders support `files/06` writes, resolve with `[.withSecurityScope, .withoutUI, .withoutMounting]`, call `startAccessingSecurityScopedResource()` before refreshing stale bookmark data, and share the `GivenFile` with every opened child `FileEntry`.

## Performance

- **What can grow:** stored bookmarks (to 256), folders reopened at launch and children then opened. Reopening one must not depend on how many are stored, and reopening opens no children.
- **Record:** Checksum's recent-folder specs, including `(reload)`. Add a scenario in `bench/app` that reopens 1, 16 and 128 remembered folders at launch. An app can hold 256 folders and listings, so 256 would leave no place to list one.
- **Expected cost:** one request and one answer turn for each reopened folder, linear in all. Resolution runs on `Files.queue`, and only the record lookup runs on the main thread. The record store is written only when a bookmark is made, refreshed or forgotten. Nothing watches or polls a folder afterwards.
- **Look for:** all records decoded or written to `UserDefaults` for each request, `F_GETPATH` and `stat` of every record to deduplicate one, and a recent list drawn again once for each answer.
- **Queries:** `effects`, `turns`, `allocations`, `syncs` and `slow_ticks` for launch.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Folder.bookmark`, `Files.open_bookmark`, and `ReopenError` (`WrongKind`) are exposed over `SERVICE_FX` kinds `49` and `50` with `Authority.grant(.files, denied: .answer([253]))`.
- [ ] `host/effects/Bookmarks.swift` and `host/effects/Folders.swift` create folder bookmarks with `[.withSecurityScope]`, resolve with `[.withSecurityScope, .withoutUI, .withoutMounting]`, call `startAccessingSecurityScopedResource()` before checking `isStale` and refreshing bookmark data, enforce `.file`/`.folder` kind separation (`WrongKind`), deduplicate canonical folders, clean up on error, cancel and `forget_bookmark`, and retain `GivenFile` shared across the reopened `Folder` and its opened child `FileEntry` handles.
- [ ] `models/bookmarks.qnt` (`invBookmarkKindKept`, `invReopenedFolderScoped`), `host/tests/BookmarksModelTests.swift` (plain/ASan/TSan), capture validation, and `tests/star/files/correctness.roc` + `examples/checksum/tests/star/correctness.roc` pass.
- [ ] `(bookmark …)` specs in `examples/checksum` and `tests/apps/files` pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `plans/security/07-file-bookmarks.md` (store, token format, sandbox entitlement, `open_file_bookmark`).
- Windows precedent: `platform/FilesInternal.roc` (`Folder.bookmark`, `open_bookmark`, kinds `49, 50`), `host/src/effects/bookmarks.rs`, `roc-native-windows/models/file_capabilities.qnt`.
- https://developer.apple.com/documentation/foundation/nsurl/bookmarkdata(options:includingresourcevaluesforkeys:relativeto:)
- https://developer.apple.com/documentation/foundation/nsurl/bookmarkresolutionoptions
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
