---
title: Reopen a chosen file after a relaunch with a bookmark
area: security
kind: feature
size: M
depends_on: ["Put the file picker, drop zone and Save behind Grants.files", "Take roc-signals engine 0.10.0 and own the platform's services", "Let an app opt in to the App Sandbox", "Hold files by descriptor and raise the handle cap to 4096", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, host/core/BookmarkStore.swift, host/effects/Bookmarks.swift, host/effects/Files.swift, host/effects/FileService.swift, host/effects/Effects.swift, host/app/Grants.swift, host/app/Boot.swift, host/driver/Spec.swift, host/tests/BookmarksModelTests.swift, cli/Entitlements.roc, platform/Entitlements.roc, models/bookmarks.qnt, tests/star/files/, examples/starter, tests/apps/sandbox, tests/apps/files, cli/Bundle.roc, docs/files.adoc, docs/services.adoc, docs/architecture-services.adoc, docs/security.adoc, docs/conventions.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

An app can remember a file the user chose and reopen it across launches without showing another open panel. Music keeps its playlist queue, and an editor reopens its last document. This works identically under the App Sandbox, where security-scoped bookmarks are the only mechanism for persisting access to user-selected files.

Today handles do not outlive the process, and the app receives no path it can open later.

## Proposed API

Added to `platform/Files.roc` (backed by `platform/FileInternal.roc`):

```roc
	## A token that reopens one file the user chose, in a later run of
	## the app. Store `to_str` output in local storage; it names a record
	## held by the host and carries no path.
	Bookmark :: Str.{
		## Validate text read back from storage (`bm-` + 32 lower-case hex digits).
		from_str : Str -> Try(Bookmark, [InvalidBookmark])

		to_str : Bookmark -> Str

		## Redacted debug representation (`"Files.Bookmark(<redacted>)"`),
		## never printing raw opaque bookmark token bytes.
		to_inspect : Bookmark -> Str

		is_eq : _
		to_hash : _
	}

	## Why a file could not be remembered: missing `Grants.files`,
	## non-whole/temporary/asset/folder handle, 256-bookmark ceiling, or
	## host refusal.
	RememberError : [NotGranted, NotWholeFile, TooManyBookmarks, Unavailable, Refused]

	## Why a bookmark opened no file.
	ReopenError : [NotGranted, UnknownBookmark, FileGone, Unavailable, Refused]

	## Remember a whole user-chosen file the app holds.
	bookmark : Engine.File -> Engine.Ask(Bookmark, RememberError)

	## Open a remembered file. Finds files moved or renamed on the same
	## volume.
	open_file_bookmark : Bookmark -> Engine.Ask(Engine.File, ReopenError)

	## Forget a remembered file. Forgetting an unknown bookmark succeeds.
	forget_bookmark : Bookmark -> Engine.Ask({}, [NotGranted, Refused])
```

```roc
Engine.watch_latest(
	cells.song.signal(),
	|song| [Files.bookmark(song)],
	Engine.react(
		|_, answer|
			match answer {
				Ok(mark) => [cells.last_song.set(mark.to_str())]
				Err(_) => [cells.last_song.set("")]
			},
	),
)
```

Names align with Windows (`Bookmark`, `bm-<hex>` tokens, `Files.bookmark`), while reserving `Files.open_bookmark` for folders (`files/07-folder-bookmarks.md`, matching Windows) and naming the file opener `Files.open_file_bookmark` so folder code ported from Windows compiles unchanged. `Bookmark.to_inspect` returns `"Files.Bookmark(<redacted>)"` so `inspect` and `dbg` never leak opaque capability tokens into logs; `Bookmark` intentionally omits `from_quote` because bookmarks are runtime-minted tokens restored from storage via `from_str`, never compile-time string literals. `forget_bookmark` and the 256-record cap prevent unbounded store growth, and `FileGone` separates missing files on disk from `UnknownBookmark`.

## Host work

The three requests use `SERVICE_FX` kinds `205`, `206`, and `207` (recorded in `docs/wire-numbers.adoc`) with `Authority.grant(.files, denied: .answer([253]))` (`NotGranted` byte `253`) in `ServiceTable`:

| Function | `kind` (`UInt16`) | Request | Answer (`terminal = 1`) |
|---|---|---|---|
| `bookmark` | `205` | `nhandles = 1` (`file_token:u64`), empty body | tag `34` (`token:str`); tag `35` + `u8` (`1` `NotWholeFile`, `2` `TooManyBookmarks`, `3` `Unavailable`, `4` `Refused`) |
| `open_file_bookmark` | `206` | `token:str` | tag `36` (`nhandles = 1`, `size:u64 name:str mime:str`); tag `37` + `u8` (`1` `UnknownBookmark`, `2` `FileGone`, `3` `Unavailable`, `4` `Refused`, plus `5` `WrongKind` in `files/07`) |
| `forget_bookmark` | `207` | `token:str` | tag `38` (empty body `{}`); tag `39` + `u8` (`1` `Refused`) |

All three also map envelope tag `253` to `NotGranted`.

`BookmarkStore` (`host/core/BookmarkStore.swift`, AppKit-free value type) maps `bm-<32 hex>` tokens (generated via `arc4random_buf`) to `(kind: .file, data: Data, canonicalKey: FileIdentity)` inside a dedicated `UserDefaults` suite separate from `Engine` local storage (`host/app/Boot.swift`). Spec runs keep `BookmarkStore` in memory across `(reload)`. Only `@MainActor` reads or mutates `BookmarkStore`; bookmark creation and resolution run on `Files.queue`. Each record is a value of its own in the suite, under its token, and `forget_bookmark` removes that value. So a change writes one record, and a queue of files writes each record once. At launch the host reads the suite once. Each write counts as `bookmark-write` and its bytes as `bookmark-write-bytes`.

- For `bookmark` (`205`), the host rejects byte slices (`start != 0 || len != entry.size`), `TempFile` entries (worker outputs and promised drops), packaged assets (`isAsset`), and directories (`Folder`) with `NotWholeFile`. It resolves the current path via `fcntl(fd, F_GETPATH)`. If `BookmarkStore` already holds a `.file` record for the same canonical `(dev, ino)` identity, it returns the existing token without consuming another slot. If `BookmarkStore.count >= 256`, it answers `TooManyBookmarks`. Otherwise on `Files.queue` it builds `NSURL.bookmarkData(options: ...)` with `[.withSecurityScope]` when sandboxed (never `.securityScopeAllowOnlyReadAccess`, so reopened files can still be saved back via `Files.replace_file`) and `[]` outside the sandbox, then inserts on `@MainActor`.
- For `open_file_bookmark` (`206`), the host looks up the token on `@MainActor` (`UnknownBookmark` if missing), reserves 1 slot in `pageHandles` (`Refused` / `TooManyHandles` if full), and resolves the bookmark data on `Files.queue` with `[.withSecurityScope, .withoutUI, .withoutMounting]` when sandboxed (and `[.withoutUI, .withoutMounting]` outside the sandbox; omitting `.withSecurityScope` during sandboxed resolution causes `startAccessingSecurityScopedResource()` to always return `false`).
  - If resolution fails because the file or volume is missing/revoked, it leaves the record in `BookmarkStore` (so removable volumes can reconnect until the app calls `forget_bookmark`), releases the reserved slot, and answers `FileGone`.
  - Immediately after resolution succeeds in a sandboxed process, **before** checking `isStale`, rebuilding bookmark data, or opening the file, the host calls `url.startAccessingSecurityScopedResource()` on that exact resolved `URL` instance (returning `Unavailable` and releasing the reserved slot on `false`). Starting access before stale refresh is required so rebuilding stale bookmark data does not fail with `NSFileReadNoPermissionError` (`257`).
  - If macOS reports `isStale == true`, it rebuilds fresh bookmark data on `Files.queue` (with `[.withSecurityScope]` when sandboxed, `[]` outside the sandbox) while security-scoped access is active.
  - It opens the regular file descriptor (`open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)` + `fstat` `S_ISREG`); if opening or validation fails, it releases security-scoped access on `@MainActor` via `MainActorHop.post` (`url.stopAccessingSecurityScopedResource()`, preserving `security/06`'s `invGiveUpOnMainThread`), releases the reserved slot on `@MainActor`, and answers `FileGone` / `Unavailable`.
  - On `@MainActor`, if the token was concurrently removed by `forget_bookmark` while the resolve was in flight (`invForgetRevokes`), it calls `url.stopAccessingSecurityScopedResource()` on that exact `URL` object, closes the opened descriptor, releases the reserved handle slot, and answers `UnknownBookmark` (never re-inserting refreshed data). Otherwise it updates `BookmarkStore` when refreshed, wraps that exact resolved `URL` in `ScopedAccess` per `files/01` and `security/06` (`Synchronization.Mutex`-guarded canonical-URL deduplication, stopping synchronously on `Thread.isMainThread` and via `MainActorHop.post` off-main across every error, cancel, forget, or release path), and mints the handle into the reserved slot.
- For `forget_bookmark` (`207`), the host removes the token from `BookmarkStore` on `@MainActor` and answers `{}` (idempotent for unknown tokens).

Under App Sandbox, `cli/Entitlements.roc` and `platform/Entitlements.roc` add `com.apple.security.files.bookmarks.app-scope` to the `files` entitlement row. Bookmark `NSURL` selectors and option flags use Foundation APIs already in `host/interfaces.json` (any new symbol surfaced by the build audit joins with Apple documentation evidence).

## Modelling

Quint. Adds `models/bookmarks.qnt` (later extended by `files/07-folder-bookmarks.md`):

- State: `records` (token -> file + stale flag, capped at `MAX_RECORDS`), `pageHandles`, filesystem places (`Present | Moved | Deleted | Unmounted`), in-flight requests on `Files.queue`, and `hasFilesGrant`.
- Actions: `bookmark`, `openBookmark`, `forgetBookmark`, `finishOnFileQueue(req, found)`, `deliverAnswer`, `releaseHandle`, `relaunch`, `reload`, plus `moveFile`, `deleteFile`, `unmountVolume`, `markStale`.
- Invariants: `invBookmarkOpensItsFile`, `invNoRecordWithoutGrant`, `invForgetRevokes` (`openBookmark` after `forgetBookmark` answers `UnknownBookmark`, including in-flight stale refreshes), `invRecordCeiling`, `invTokensNeverReused`, `invRelaunchKeepsRecordsOnly`.
- Witnesses: `bookmarkRelaunchReopenTest`, `forgedTokenOpensNothingTest`, `forgetRacesOpenTest`, `staleRecordIsRemadeTest`, `recordCeilingRefusalTest`.
- `host/tests/BookmarksModelTests.swift` replays traces and witnesses against `BookmarkStore` + `Bookmarks` in a temporary directory.

Capture validation: `@MainActor` records `bookmark`, `openBookmark`, `forgetBookmark`, `deliverAnswer`, `releaseHandle`, and `reload`; `Files.queue` records `finishOnFileQueue` (`Made | Found | Stale | Gone | NotMounted`) before hopping (`deliverAnswer` is the crossing pair). `restore` and `matches` take record cap (`256`) and handle cap (`4096` / sim `2`) as constants. Captures come from Music (`examples/starter`) and `tests/apps/sandbox`.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `bookmark-tokens`: `Bookmark.from_str(mark.to_str()) == Ok(mark)`, accepts iff `bm-` + 32 lower-case hex digits, `Bookmark.to_inspect(mark) == "Files.Bookmark(<redacted>)"` (never exposing the underlying token), and answer decoders are total across arbitrary bytes.
- `tests/star/files/perf.roc`, workload `from_str`: parsing strings from `35` bytes to `64 KiB` declares `max_growth: Linear` (length check first makes cost constant).

## Tests

- Music (`examples/starter`) specs cover bookmarking a fixture song, `(reload)` reopening it without `(files …)`, a forged well-formed token hitting `UnknownBookmark`, and forgetting a song across `(reload)`.
- `tests/apps/sandbox` tests bookmarking, reopening, saving back via `Files.replace_file` (confirming read-write security scope without `.securityScopeAllowOnlyReadAccess`), and refreshing a stale bookmark under App Sandbox (`com.apple.security.files.bookmarks.app-scope`).
- `tests/apps/files` bookmarks ten files and bounds `bookmark-write` at ten, and opens one again with none.
- `tests/apps/files` tests `NotWholeFile` on a slice and on a packaged asset, and `TooManyBookmarks` past `256` (including deduplication of the same file).

## Documentation

- `docs/files.adoc` ("Reopen a file the next time the app launches", how-to): store `mark.to_str()`, reopen at launch, handle `FileGone`, and call `forget_bookmark`, using Music's queue.
- `docs/services.adoc` ("Files" and "Grants", reference): document `Bookmark` (`from_str`, `to_str`, redacted `to_inspect`, and why `from_quote` is omitted), `bookmark`, `open_file_bookmark`, `forget_bookmark`, error tags, 256 cap, and `com.apple.security.files.bookmarks.app-scope`.
- `docs/architecture-services.adoc` ("Files", explanation): describe `BookmarkStore`, read-write `.withSecurityScope` creation/resolution, starting security-scoped access before `isStale` refresh, balanced `stopAccessingSecurityScopedResource()` on the exact `URL`, stale refresh vs `forget_bookmark` race, and a Mermaid sequence diagram across `@MainActor` and `Files.queue`.
- `docs/security.adoc` ("Trust boundaries and threat model", explanation): explain persistent bookmark authority, revocation via `forget_bookmark`, and resetting the `UserDefaults` bookmark suite.
- `docs/conventions.adoc` ("The models", reference): register `models/bookmarks.qnt`.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `205..207` and answer tags `34..39`.
- `docs/search-config.tsv`: add `Bookmark`, `bookmark`, `open_file_bookmark`, `forget_bookmark`.
- Release notes: "`Files.bookmark` and `Files.open_file_bookmark` reopen a chosen file in a later launch."

## Examples

Music (`examples/starter`) persists its queue tokens in local storage, reopens them at launch, and offers a Forget action on `FileGone` rows without losing remaining tracks. Comments explain that tokens hold no path, belong solely to this app, and are revoked via `forget_bookmark`. `cli/Bundle.roc` is regenerated, and `examples/starter/README.md` notes queue persistence and links to `docs/files.adoc`.

## Decisions

- **Redact `Bookmark.to_inspect` and omit `from_quote`**: Return `"Files.Bookmark(<redacted>)"` from `to_inspect` so `dbg` output never leaks capability tokens into logs, and omit `from_quote` because bookmark tokens are minted at runtime by the host rather than authored as compile-time literals.
- **Keep the dependency on `security/06-app-sandbox.md`**: Land file bookmarks after `ScopedAccess` and the sandbox entitlement (`com.apple.security.files.bookmarks.app-scope`) exist so resolved security-scoped bookmarks follow one tested access-release rule from day one.
- **Name the file opener `Files.open_file_bookmark`**: Reserve `Files.open_bookmark` for folders (`files/07-folder-bookmarks.md`) to match Windows (`Folder.bookmark` / `Files.open_bookmark`) and avoid renaming an exported symbol six changes later.
- **Create and resolve sandboxed bookmarks with read-write `.withSecurityScope`, starting access before stale refresh**: Omit `.securityScopeAllowOnlyReadAccess` at creation so reopened files remain writable via `Files.replace_file`, pass `[.withSecurityScope, .withoutUI, .withoutMounting]` at resolution so `startAccessingSecurityScopedResource()` succeeds, call `startAccessingSecurityScopedResource()` immediately after resolution before checking `isStale` (preventing `NSFileReadNoPermissionError` 257 on refresh), and balance `stopAccessingSecurityScopedResource()` on that exact `URL` object on `@MainActor` (via `MainActorHop.post` on `Files.queue` failure or through `ScopedAccess` per `files/01` and `security/06`) across every error, cancel, forget, and release path.

## Performance

- **What can grow:** stored bookmarks (to 256), files reopened at launch and their bytes. Making or opening one must not depend on the others, and neither reads the file's bytes.
- **Record:** Music's bookmark, reload and forget specs, and `tests/apps/sandbox`. Add a scenario in `bench/app` that bookmarks and reopens a queue of 8, 64 and 256 files. The `from_str` workload in `tests/star/files/perf.roc` stays constant for a wrong length.
- **Expected cost:** one request and one answer turn for each file, linear over a queue. Creation and resolution run on `Files.queue`. One `bookmark-write` with one record's bytes when a record changes, the same with 8 records as with 256, and none when a file is only opened. No polling for a missing volume.
- **Look for:** more than one record written for an insert; the whole queue bookmarked again when one song changes; and the list drawn again once for each answer.
- **Queries:** `effects`, `turns`, `allocations`, `syncs` and `slow_ticks` for launch. `effects` shows `bookmark-write` and `bookmark-write-bytes` for each request.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Files.Bookmark` (`from_str`, `to_str`, redacted `to_inspect : Bookmark -> Str` returning `"Files.Bookmark(<redacted>)"`, no `from_quote`, `is_eq : _`, `to_hash : _`), `Files.bookmark`, `Files.open_file_bookmark`, `Files.forget_bookmark`, `RememberError`, and `ReopenError` are exposed over `SERVICE_FX` kinds `205..207` (answer tags `34..39` recorded in `docs/wire-numbers.adoc`) with `Authority.grant(.files, denied: .answer([253]))`.
- [ ] `host/core/BookmarkStore.swift`, `host/effects/Bookmarks.swift`, and `cli/Entitlements.roc`/`platform/Entitlements.roc` (`com.apple.security.files.bookmarks.app-scope`) enforce the 256-record cap with canonical file deduplication, `NotWholeFile` rejections, sandboxed creation with `[.withSecurityScope]` (no `.securityScopeAllowOnlyReadAccess`), sandboxed resolution with `[.withSecurityScope, .withoutUI, .withoutMounting]`, `startAccessingSecurityScopedResource()` immediately after resolution before `isStale` refresh, stale refresh skipping forgotten tokens, and balanced `stopAccessingSecurityScopedResource()` on the exact resolved `URL` on `@MainActor` (via `MainActorHop.post` for `Files.queue` errors or through `ScopedAccess` per `files/01` and `security/06`) across every error, cancel, forget, and handle-release path.
- [ ] `models/bookmarks.qnt`, `host/tests/BookmarksModelTests.swift` (plain/ASan/TSan), capture validation, and `tests/star/files/{correctness,perf}.roc` (`bookmark-tokens`, `from_str`) pass.
- [ ] Specs in `examples/starter` (with `cli/Bundle.roc` regenerated), `tests/apps/sandbox`, and `tests/apps/files` pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows/models/file_capabilities.qnt` (`folderBookmark`, `openBookmark`, `invBookmarkAuthorityBounded`, `bookmarkSaveAndReopenTest`).
- roc-native-windows: `platform/Files.roc`, `platform/FilesInternal.roc`, `docs/security.adoc` ("Files and folders"), `docs/architecture.adoc` ("Start with the user's choice").
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
- https://developer.apple.com/documentation/foundation/nsurl/bookmarkcreationoptions/withsecurityscope
- https://developer.apple.com/documentation/foundation/nsurl/startaccessingsecurityscopedresource()
