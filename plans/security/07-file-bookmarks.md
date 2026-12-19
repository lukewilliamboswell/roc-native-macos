---
title: Reopen a chosen file after a relaunch with a bookmark
area: security
kind: feature
size: M
depends_on: ["Put the file picker, drop zone and Save behind Grants.files", "Take roc-signals engine 0.10.0 and own the platform's services", "Let an app opt in to the App Sandbox", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FilesInternal.roc, host/Files.swift, host/Bookmarks.swift, host/Grants.swift, host/tests/BookmarksModelTests.swift, cli/Entitlements.roc, platform/Entitlements.roc, models/bookmarks.qnt, tests/star/files/, examples/starter, tests/apps/sandbox, cli/Bundle.roc, docs/files.adoc, docs/ui.adoc, docs/architecture-services.adoc, docs/security.adoc]
---

An app can remember a file the person chose and open it again the next time it runs, without asking them to pick it again. A music player keeps its queue, and an editor reopens its last document. This works the same in a sandboxed app, where a bookmark is the only way to get back to a file.

Today a file exists for an app only as a handle minted when the person picks or drops it (`host/Files.swift:237-261`). Handles do not survive the process, and the app has no path to open. The host notes that a non-sandboxed app needs no security-scoped bookmark (`host/Files.swift:31-32`), which is true only because it never reopens anything.

## Proposed API

```roc
Files := [].{

	## A token that reopens one file the person chose, in a later run of
	## the app. Keep its text in local storage. It names a record the host
	## holds and carries no path.
	Bookmark :: Str.{
		## Check text read back from storage.
		from_str : Str -> Try(Bookmark, [InvalidBookmark])

		to_str : Bookmark -> Str
	}

	## Why a file could not be remembered: the app lacks `Grants.files`,
	## the handle is a slice of a file or a file a worker built, the app
	## already holds 256 bookmarks, or the host could not run the request.
	RememberError : [NotGranted, NotWholeFile, TooManyBookmarks, Unavailable, Refused]

	## Why a bookmark opened no file: the app lacks `Grants.files`, the
	## host holds no such bookmark, the file was deleted, its volume is not
	## mounted, or the page has no free file handle.
	ReopenError : [NotGranted, UnknownBookmark, FileGone, Unavailable, Refused]

	## Remember a file the app holds.
	bookmark : Engine.File -> Engine.Ask(Bookmark, RememberError)

	## Open a remembered file. A file that was moved or renamed on the same
	## volume is still found.
	open_bookmark : Bookmark -> Engine.Ask(Engine.File, ReopenError)

	## Forget a remembered file. Forgetting an unknown bookmark succeeds.
	forget_bookmark : Bookmark -> Engine.Ask({}, [NotGranted, Refused])
}
```

A site that remembers the song the person last chose, in the shape `roc-native-windows/examples/files/src/main.roc:662-666` uses for its asks:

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

The names follow Windows, where `Folder.bookmark` and `Files.open_bookmark` do this for a folder and a bookmark is a host-made `bm-<hex>` token (`roc-native-windows/platform/FilesInternal.roc:49-56`, `:159-169`, `:339-349`). Three things differ. Windows bookmarks folders only, and this bookmarks a file, which is what a player's queue and an editor's last document are. `forget_bookmark` and the bound of 256 are added because the host's records would otherwise only grow. The error tags split Windows' `NotFound` into `UnknownBookmark` and `FileGone`, which lead an app to different actions.

## Host work

The three requests are service requests, which the platform has once "Take roc-signals engine 0.10.0 and own the platform's services" lands (`EngineHost.service_ask`); the pinned 0.8.0-rc2 has none. Each is an entry in the host's service table with the authority `files` and an answer of `NotGranted`, so the grant is checked on the main thread before the handler runs. The handler decodes the request there and does the work on the file queue (`host/Files.swift:219`), since making and resolving a bookmark reads the disk. The answer returns to the main thread, where a reopened file's handle is minted and the result enters Roc as one turn through `Host.send`.

A new `host/Bookmarks.swift` keeps the records: token to bookmark data, in a `UserDefaults` suite of its own, apart from the app's local storage keys (`host/Boot.swift:49-70`). A spec run keeps them in memory, as it keeps local storage, and they carry over a `(reload)`. A token is `bm-` and 32 hex digits from `arc4random_buf`. The record table is a value type with no AppKit in it, and only the main thread reads or writes it: the file queue makes and resolves bookmark data and hands the result back.

`bookmark` asks `NSURL` for bookmark data. In a sandboxed process it passes `withSecurityScope` and `securityScopeAllowOnlyReadAccess`, since a handle only reads. Outside a sandbox it passes no option, because Apple documents the security scope as for apps that adopt the sandbox.

`open_bookmark` resolves the data. When the system reports it stale, the host makes it again and replaces the record. In a sandboxed process it then calls `startAccessingSecurityScopedResource`, which a resolved bookmark needs and a freshly picked file does not, and the access rule from "Let an app opt in to the App Sandbox" gives the access up when the file's last holder goes.

A sandboxed app needs `com.apple.security.files.bookmarks.app-scope`, so the `files` row of `cli/Entitlements.roc` gains it.

Limits: 256 bookmarks an app, and the page's file handle cap (`host/Files.swift:47`), past which `open_bookmark` answers `Refused`.

The bookmark calls are `NSURL` messages and the option constants are numbers, so nothing is expected to join `host/interfaces.json`. If the build's audit names a symbol, it joins with its page in Apple's documentation as evidence.

## Modelling

Quint. `models/bookmarks.qnt` is new, and this issue writes it. "Bookmark a folder so an app can reopen it in a later launch" extends it. It covers one state machine, the records against the handles and the file system, after the bookmark part of `roc-native-windows/models/file_capabilities.qnt`. Its state is the records (token to file, with a stale mark), the page's handles, each file's place (present, moved, deleted, or on a volume that is not mounted), the requests in flight on the file queue, and whether the app holds `Grants.files`. Its actions carry the host's names: `bookmark`, `openBookmark`, `forgetBookmark`, `finishOnFileQueue`, `deliverAnswer`, `releaseHandle`, `relaunch`, `reload`, and the environment's `moveFile`, `deleteFile`, `unmountVolume` and `markStale`. `step` calls each directly. Its invariants:

- `invBookmarkOpensItsFile`: a bookmark opens the file it was made from, or no file.
- `invNoRecordWithoutGrant`: an app without `Grants.files` has no record and opens none.
- `invForgetRevokes`: after `forgetBookmark` is answered, opening that token answers `UnknownBookmark`, whatever was in flight.
- `invRecordCeiling`: the records never exceed the bound, and a refused `bookmark` leaves them unchanged.
- `invTokensNeverReused`: a token that was forgotten is never issued again, and a token the host did not issue opens nothing.
- `invRelaunchKeepsRecordsOnly`: a relaunch clears every handle and keeps every record.

Witness runs: `bookmarkRelaunchReopenTest`, `forgedTokenOpensNothingTest`, `forgetRacesOpenTest`, `staleRecordIsRemadeTest`, `recordCeilingRefusalTest`. `host/tests/BookmarksModelTests.swift` replays the model's traces against the record table with temporary files, moving and deleting them where the model's environment does, restates each witness run as a case of the same name, and runs a seeded walk.

Making and resolving a bookmark run on the file queue (`host/Files.swift:219`), so the model is also validated from real runs:

- The host records each transition through `Observe.transition`, with a record's index, a handle's index and an outcome as integers. `bookmark`, `openBookmark`, `forgetBookmark`, `deliverAnswer`, `releaseHandle` and `reload` are recorded on the main thread. `finishOnFileQueue` is recorded on the file queue, with what the system answered: made, found, stale, gone or not mounted.
- The request's answer is the one crossing, and it is two actions: the file queue records `finishOnFileQueue` and then hops, and the main thread records `deliverAnswer` when the hop runs and only then changes the record table. A `forgetBookmark` between the two is the race `invForgetRevokes` is about.
- No thread here must never wait, so nothing is handed off through a ring.
- A real run does not record the environment. What a file did shows only as the outcome `finishOnFileQueue` carries, and `moveFile`, `deleteFile`, `unmountVolume` and `markStale` stay for the generated traces.
- The model takes the record bound and the handle cap as constants, 256 and the page's cap in a real run and 3 and 2 in simulation. It defines `restore`, from a snapshot of the records and handles, which is also how a capture begins after a relaunch, and `matches`.
- The captures come from Music's specs, where the queue is reopened after a `(reload)`, forgotten, and opened with a forged token; and from the packaged run of `tests/apps/sandbox`, which reopens a file inside the container.

roc-star. A `tests/star/files/` family gains a target in `correctness.roc`, `bookmark-tokens`, over generated text and generated answer bytes. Its properties: `Bookmark.from_str(mark.to_str())` is `Ok(mark)`; `from_str` accepts exactly `bm-` followed by 32 lower-case hex digits and refuses every other string; and any byte string decodes to one of the answer's tags or to `Refused`, with no crash. `perf.roc` gains one workload, `from_str` over strings of 35 bytes to 64 KiB, with `max_growth: Linear`; the length check comes first, so the measured cost should be flat.

## Tests

Three specs of Music cover it with no real library. One hands the app a fixture song from `tests/fixtures/`, reloads, and expects the song's name back in the queue with no `files` step. One stores a well-formed bookmark the host never issued and expects the song shown as missing, through `UnknownBookmark`. One forgets a song and reloads. A spec's records live in memory, so no run leaves anything on the machine.

The sandboxed path is a spec of the fixture `tests/apps/sandbox`: bookmark a file inside the app's container, reload, reopen it.

## Documentation

- `docs/files.adoc` gains "Reopen a file the next time the app launches": store the token, reopen at boot, show a file that is gone and forget it, taken from Music's queue.
- `docs/ui.adoc`, "Files", reference: the three calls, each error tag, the bound of 256, and that a moved file is found and a deleted one is `FileGone`. "Grants" says bookmarks are part of `Grants.files` and names the sandbox entitlement.
- `docs/architecture-services.adoc`, "Files", explanation: the record table, where it is stored, the two kinds of bookmark data, and a Mermaid diagram of a request from the main thread to the file queue and back.
- `docs/security.adoc`, "Trust boundaries and threat model", explanation: a bookmark is authority that outlives a run, how an app revokes it, and which settings domain a person deletes to remove them all.
- Release notes: "`Files.bookmark` and `Files.open_bookmark` reopen a chosen file in a later run."

## Examples

Music (`examples/starter`) reopens its queue at launch, so a person who added six songs yesterday finds them today. A song whose file was deleted shows as missing, with a button that forgets it. `cli/Bundle.roc` is regenerated.

The new code keeps each song's token in local storage beside the queue, reopens the tokens at boot, and handles `FileGone` for one song without losing the rest. Its comments say what a token is and is not: it carries no path, it means nothing to another app, and `forget_bookmark` is how the app gives the access back. `examples/starter/README.md` says in one sentence that the app remembers its queue and links to the how-to.

Checksum (`examples/checksum`) shows the folder case, its Recent list, under "Bookmark a folder so an app can reopen it in a later launch". The sandboxed path has no example: Music is unsandboxed, so `tests/apps/sandbox` carries it.

## Open questions

- Whether a reopened file needs the sandbox issue first. The security scope and the entitlement do, and the rest does not. I recommend keeping the dependency, so the access rule exists when the first resolved bookmark needs it; if the sandbox slips, the unsandboxed half can land alone with that part left to it.

## References

- `roc-native-windows/models/file_capabilities.qnt` (`folderBookmark`, `openBookmark`, `invBookmarkAuthorityBounded`, `bookmarkSaveAndReopenTest`), as precedent.
- roc-native-windows: `platform/Files.roc:29-31`, `platform/FilesInternal.roc` (`Bookmark`, `BookmarkError`, `folder_bookmark_kind`, `open_bookmark_kind`), `docs/security.adoc` ("Files and folders"), `docs/architecture.adoc` ("Start with the user's choice": an API that keeps a choice across launches must say how it is revoked).
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
- https://developer.apple.com/documentation/foundation/nsurl/bookmarkcreationoptions/withsecurityscope
- https://developer.apple.com/documentation/foundation/nsurl/startaccessingsecurityscopedresource()
- https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/EnablingAppSandbox.html ("Enabling Security-Scoped Bookmark and URL Access")
