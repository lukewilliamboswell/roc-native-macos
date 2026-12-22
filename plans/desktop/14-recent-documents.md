---
title: Record opened files in the system's recent documents
area: desktop
kind: feature
size: M
depends_on: ["Deliver the URLs and files macOS asks an app to open", "Declare an app's commands and menus with Ui.menu_bar", "Put the file picker, drop zone and Save behind Grants.files", "Hold files by descriptor and raise the handle cap to 4096", "Record the platform's wire numbers in one chapter of the manual", "Check pure Roc with roc-star correctness and performance suites", "Reopen a chosen file after a relaunch with a bookmark"]
needs_roc_signals_release: no
touches: [platform/Launch.roc, host/effects/Launch.swift, host/effects/Effects.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/desktop.adoc, docs/index.adoc, docs/search-config.tsv, tests/star/launch/, examples/checksum]
---

An app can record files the user opened into macOS's shared recent documents list, read back the still-existing recent files as handles for a File > Open Recent menu, and clear the list. Today file handles live only for the current process run (`docs/architecture-services.adoc`, "Files") and nothing writes to `NSDocumentController`.

## Proposed API

Added to `Launch`, beside `Launch.events`:

```roc
	## Record a whole file in macOS's recent documents list (or promote it
	## to the top). Slices answer `NotWholeFile`. Requires `Grants.files`.
	note_recent : Engine.File -> Engine.Ask({}, [NotGranted, NotWholeFile, FileGone, Refused])

	## Return up to 64 existing regular files from the app's recent
	## documents list, newest first, as handles. `refused` counts files
	## past the app's free handle slots. Requires `Grants.files`.
	read_recents : () -> Engine.Ask(Engine.Received, [NotGranted, Refused])

	## Clear the app's recent documents list. Requires `Grants.files`.
	clear_recents : () -> Engine.Ask({}, [NotGranted, Refused])
```

```roc
Engine.on_post(cells.inspected.signal(), |file| [Launch.note_recent(file)], Engine.ignore({}))

Engine.watch(
	cells.noted.signal(),
	|_| [Launch.read_recents()],
	Engine.react(|_, result| match result {
		Ok({ files, .. }) => [cells.recents.set(files)]
		Err(_) => []
	}),
)

open_recent : Elem(_)
open_recent = Ui.menu(
	Engine.const("Open Recent"),
	[Engine.each(recent_rows, recent_item), Ui.menu_separator(), Ui.menu_action(clear_menu)],
)
```

The app builds the Open Recent submenu itself using `Ui.menu` and `Engine.each` ("Declare an app's commands and menus with Ui.menu_bar"). Choosing an item runs the app's own command with the handle already held; choosing a recent document from the Dock icon's menu arrives through `Launch.events` as `FilesOpened`.

## Host work

In `host/effects/Launch.swift` on `@MainActor`, registering three `SERVICE_FX` (`32`) kinds in `ServiceTable` with `Authority.grant(.files, denied: .answer([253]))`:

| Function | `kind` (`UInt16`) | Body | Answer tags (`terminal = 1`) |
|---|---|---|---|
| `note_recent` | `225` | 1 file handle | `257` `RecentOk`, `259` `RecentError(u8)` (`1` `FileGone`) |
| `read_recents` | `226` | empty | `258` `RecentFiles` (`refused:u32` + handles + records) |
| `clear_recents` | `227` | empty | `257` `RecentOk` |

For `note_recent`, Roc rejects slices locally (`NotWholeFile`). Host resolves the `FileEntry`, queries its current path via `fcntl(fd, F_GETPATH)` + `stat` (`FileGone` if unlinked or not a regular file), and calls `NSDocumentController.shared.noteNewRecentDocumentURL(NSURL(fileURLWithPath: path))` (persistent across launches when bundled with `CFBundleIdentifier` and matching `CFBundleDocumentTypes` in `Info.plist`, which `noteNewRecentDocumentURL` requires in general, not just for the Dock menu).

For `read_recents`, the host reads `NSDocumentController.shared.recentDocumentURLs` (capped at 64 entries) and filters to `isFileURL`:

- In unsandboxed apps, the host opens regular files directly via `fileEntry(_:)` (skipping deleted files, broken symlinks, and directories).
- Under App Sandbox, `NSDocumentController.shared.recentDocumentURLs` returns plain file URLs with no security-scoped access across relaunches, so opening them directly fails with `EPERM`. Sandboxed `read_recents` therefore matches each URL against stored security-scoped file bookmarks in `BookmarkStore` (from `security/07-file-bookmarks.md`) to resolve and open the file with an active `ScopedAccess` (skipping entries that lack a matching bookmark or whose bookmark fails to resolve). In addition, `docs/desktop.adoc` and `docs/services.adoc` document clearly that sandboxed Open Recent pairs `Launch.note_recent` with `Files.bookmark` + `LocalStorage` so bookmarks are recorded when files are opened.

The host mints handles up to `pageHandles.free` (counting remaining regular files in `refused`), and answers tag `258` via `Host.answer`. Each `read_recents` mints fresh handles; replacing the app's list cell releases old handles on `drainReleased()`.

For `clear_recents`, the host calls `NSDocumentController.shared.clearRecentDocuments(nil)` and answers `RecentOk`.

All three schedule via `Host.post` so `CANCEL` in the same batch drops delivery (and retires any freshly minted `read_recents` handles without leaking slots).

`host/interfaces.json` adds AppKit `NSDocumentController` (with Apple doc provenance). No `Info.plist` key or user prompt is required.

## Modelling

Quint: none. The host keeps no mirror of `NSDocumentController.shared.recentDocumentURLs`; each request is a single `SERVICE_FX` turn covered by `models/service_requests.qnt`, minted handles are covered by `models/handle_table.qnt`, and Dock-menu opens enter `models/pending_events.qnt`.

roc-star: extends `tests/star/launch/`. `correctness.roc` verifies wire encode/decode for `note_recent`, `read_recents`, and `clear_recents`, local `NotWholeFile` refusal on slices, and total answer decoding (bounded list, no new `perf.roc` workload needed).

Checksum's `logic/Recents.roc` maps recent files into menu rows; `examples/checksum/tests/star/correctness.roc` checks that rows preserve newest-first order, cap at 10 entries, and disambiguate duplicate filenames (e.g., parent folder suffix), with `examples/checksum/tests/star/perf.roc` verifying `max_growth: Linear` over 1 to 64 files.

## Tests

Spec mode isolates `NSDocumentController` behind an in-memory recent list (empty at mount) so specs never read or mutate the developer's macOS recents:

- `(recent-file "tests/fixtures/a.csv")` in setup seeds a recent file path.
- `(expect-recents "a.csv" "b.csv")` asserts current recent filenames in newest-first order.

Checksum specs verify opening two files populates Open Recent, picking the first from the submenu re-verifies it, Clear Menu empties it, missing/deleted recent files are filtered out on `read_recents`, and missing `Grants.files` answers `NotGranted`.

## Documentation

- `docs/desktop.adoc`, "Add an Open Recent menu" (how-to): call `note_recent`, refresh via `read_recents`, render with `Engine.each`, release old handles cleanly, note that `document_types` (`CFBundleDocumentTypes`) in `macos.json` plus `--bundle` are required for `noteNewRecentDocumentURL` to record and persist recents (not just for Dock menus), and document how sandboxed apps pair `note_recent` with `Files.bookmark` + `LocalStorage` (backed by `BookmarkStore` matching in `read_recents`) to avoid App Sandbox `EPERM` across relaunches.
- `docs/services.adoc` ("Launch") and `platform/Launch.roc` doc comments: document `note_recent` (including the `CFBundleDocumentTypes` requirement), `read_recents` (64-item cap, missing-file filtering, handle minting, and App Sandbox `BookmarkStore` / `Files.bookmark` pairing), `clear_recents`, and `Grants.files`.
- `docs/specs.adoc`, "Setup" and "Expectations": document `recent-file` and `expect-recents`.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `225..227` and answer tags `257..259`.
- `docs/search-config.tsv`: add `note_recent`, `read_recents`, `clear_recents`.

Release notes: "`Launch` adds `note_recent`, `read_recents`, and `clear_recents` behind `Grants.files`."

## Examples

Checksum (`examples/checksum`) records each verified file via `Launch.note_recent` and maintains File > Open Recent (up to 10 items plus Clear Menu), commenting the cell update that releases replaced file handles. Checksum's `README.md` adds a link to the how-to.

## Decisions

- **Build Open Recent from Roc menu items rather than an AppKit-managed submenu**: Keeping menu items in Roc preserves unified command/handle ownership and lets the app control truncation, duplicate-name disambiguation, and Clear Menu behavior.
- **Keep `note_recent` explicit rather than auto-noting every picked/dropped file**: Only the app knows which files represent user documents vs one-off helper imports.
- **Back sandboxed `read_recents` with `BookmarkStore` matching and document bookmark pairing**: Under App Sandbox, `NSDocumentController.shared.recentDocumentURLs` lacks security scope across relaunches and fails direct `open()` with `EPERM`. Matching recent URLs against `BookmarkStore` (and documenting that sandboxed Open Recent pairs `note_recent` with `Files.bookmark` + `LocalStorage`) keeps `read_recents` functional inside sandboxed apps without weakening sandbox boundaries.
- **Require and document `CFBundleDocumentTypes` for `noteNewRecentDocumentURL` in general**: `NSDocumentController.noteNewRecentDocumentURL` relies on matching `CFBundleDocumentTypes` (`document_types` in `macos.json`) to record recent documents at all, not only for the Dock recent-documents menu; document this requirement upfront in `docs/desktop.adoc` and `docs/services.adoc`.

## Performance

- **What can grow:** Recent files (at most 64) and how often the list is noted or read. Opening one file must not depend on the files the app has open.
- **Record:** Checksum's Open Recent specs, and a scenario in `bench/app` that reads 1, 8 and 64 recents. The roc-star `recents` workload keeps linear growth.
- **Expected cost:** One note is 1 turn to ask and 1 to answer. One read opens at most 64 files and releases the handles it replaces. No read at idle and no watching of the list. A menu update touches the rows that changed.
- **Look for:** `read_recents` after every turn and not after a note, handles that pile up across reads, the whole Open Recent menu rebuilt for one new file, and bookmarks resolved again for entries already open.
- **Queries:** `turns`, `effects`, `syncs`, `resources` and `slow_ticks` for the time spent opening files.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Launch.roc` exposes `note_recent`, `read_recents : () -> ...`, and `clear_recents : () -> ...`, refusing slices locally with `NotWholeFile`.
- [ ] `host/effects/Launch.swift` registers `SERVICE_FX` `225..227` with `Authority.grant(.files, denied: .answer([253]))`, verifies descriptors via `F_GETPATH` + `stat`, caps `read_recents` at 64 entries, backs sandboxed `read_recents` by matching `recentDocumentURLs` against security-scoped bookmarks in `BookmarkStore` (avoiding App Sandbox `EPERM` across relaunches), skips non-regular/missing files, mints handles safely with `CANCEL` cleanup, and answers tags `257..259`.
- [ ] `host/interfaces.json` adds `NSDocumentController` with Apple doc provenance; `blueprint run build -- host --reproduce` passes.
- [ ] `tests/star/launch/correctness.roc`, `examples/checksum/tests/star/{correctness,perf}.roc` (`max_growth: Linear`), and Checksum Open Recent specs pass.
- [ ] `docs/desktop.adoc` and `docs/services.adoc` (documenting `CFBundleDocumentTypes` as required for `noteNewRecentDocumentURL` in general and sandboxed `Files.bookmark` + `LocalStorage` / `BookmarkStore` pairing), `docs/specs.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- https://developer.apple.com/documentation/appkit/nsdocumentcontroller
- https://developer.apple.com/documentation/appkit/nsdocumentcontroller/notenewrecentdocumenturl(_:)
- https://developer.apple.com/documentation/appkit/nsdocumentcontroller/recentdocumenturls
