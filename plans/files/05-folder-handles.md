---
title: "Add folder handles: choose a folder, list it and open its children"
area: files
kind: feature
size: L
depends_on: ["Hold files by descriptor and raise the handle cap to 4096", "Open the files panel from a menu or shortcut with `Files.pick_files`", "Take roc-signals engine 0.10.0 and own the platform's services", "Put the file picker, drop zone and Save behind Grants.files", "Give each element kind one file for its view, attributes and events", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, platform/Ui.roc, host/effects/Files.swift, host/effects/Folders.swift, host/effects/FileService.swift, host/effects/Effects.swift, host/core/HandleTable.swift, host/core/Requests.swift, host/elements/FolderButtonKind.swift, host/elements/DropZoneKind.swift, host/window/WindowHost.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, host/PROVENANCE.md, cli/Spec.roc, scripts/src/Spec.roc, models/file_capabilities.qnt, host/tests/FileCapabilitiesModelTests.swift, tests/star/files/, examples/checksum, tests/apps/files, docs/ui.adoc, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/conventions.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

An app can let the user choose a folder, list its contents a page at a time, and open files and subfolders inside it. Today the platform has no folder handles: `NSOpenPanel` refuses directories, and dropped directories are skipped in `deliverFiles`.

## Proposed API

In `platform/FileInternal.roc` (with `platform/Files.roc` re-exporting `Folder : FileInternal.Folder` and the error/props/result types so `FileInternal` and `Files` never circularly import or lock `Engine.File`'s handle token):

```roc
	## A folder the user chose, or a folder inside one. Backed by an open
	## directory descriptor, so it survives the folder being renamed or moved.
	Folder :: Engine.File.{
		## The folder's own name, without its parent path.
		name : Folder -> Str

		is_eq : _
		to_hash : _
		to_inspect : Folder -> Str

		## Read the folder's names and answer the first page of its files
		## and subfolders, ordered by UTF-8 bytes of their names.
		children : Folder, FolderChildrenProps -> Engine.Ask(FolderChildren, FolderListError)

		## The regular file at a relative `/`-separated path inside the folder.
		file : Folder, Str -> Engine.Ask(Engine.File, FolderOpenError)

		## The subfolder at a relative `/`-separated path inside the folder.
		subdirectory : Folder, Str -> Engine.Ask(Folder, FolderOpenError)

		## Where the folder currently lives on disk, for display.
		path : Folder -> Engine.Ask(Str, [NotGranted, Unavailable, Refused])
	}
```

Added to `platform/Files.roc` (re-exporting `Folder : FileInternal.Folder`):

```roc
	Folder : FileInternal.Folder

	FolderChild : [ChildFile(Engine.File), ChildFolder(Folder)]

	## The rest of a listing. It holds the names the folder had when
	## `children` read it, so every page is from the same moment and costs
	## its own entries alone. The names go when the last copy is dropped.
	Listing :: { handle : EngineHost.HostHandle, at : U64 }.{
		## The page that follows. Asking the same value again answers the
		## same page.
		next : Listing -> Engine.Ask(FolderChildren, FolderListError)
	}

	## `limit` is clamped to `1..256` in Roc before sending.
	## `hidden` controls entries starting with `.` or flagged hidden by macOS.
	FolderChildrenProps := {
		limit : U16 ?? 64,
		## `FilesOnly` leaves the subfolders out.
		show : [FilesAndFolders, FilesOnly] ?? FilesAndFolders,
		hidden : [Skip, List] ?? Skip,
	}

	## One page. When `rest` is `More(listing)`, ask `listing.next()`.
	## `skipped` counts symbolic links and unreadable entries, which are never listed.
	FolderChildren : { children : List(FolderChild), rest : [Complete, More(Listing)], skipped : U64 }

	## `TimedOut` is a volume that gave nothing for 10 seconds. `TooManyHandles` means
	## the page needs more handle slots than remain in `pageHandles`.
	FolderListError : [NotGranted, TooManyHandles, Unavailable, TimedOut, Refused]

	FolderOpenError : [NotGranted, NotFound, InvalidName, TooManyHandles, Unavailable, TimedOut, Refused]

	PickFolderResult : [PickedFolder(Folder), Canceled]

	## Open the panel for choosing one folder. Requires `Grants.files`.
	pick_folder : () -> Engine.Ask(PickFolderResult, [NotGranted, TooManyHandles, Unavailable, Refused])
```

Added to `platform/Ui.roc`:

```roc
	## A button that opens the panel for choosing one folder.
	FolderButtonProps(ctx) := {
		on_folder : HandlerOf(ctx, Files.Folder),
		bezel : Bezel ?? Push,
		icon : Icon ?? NoIcon,
		title_display : TitleDisplay ?? Visible,
		size : ControlSize ?? Regular,
		width : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	folder_button : Signal(ctx, Str), FolderButtonProps(ctx) -> Elem(ctx)

	DropZoneProps(ctx) := {
		on_drop : Engine.FilesHandler(ctx),
		## What happens to folders dropped on the zone.
		on_folders : [Ignore, Receive(HandlerOf(ctx, List(Files.Folder)))] ?? Ignore,
		padding : Insets ?? All(16),
		radius : U32 ?? 10,
		width : Length ?? Fill,
		height : Length ?? Auto,
	}
```

```roc
Ui.folder_button(
	Engine.const("Choose Folder…"),
	{ on_folder: Engine.handle(|folder| [cells.folder.set(Chosen(folder))]) },
)

Engine.watch_latest(
	cells.folder.signal(),
	|chosen| match chosen {
		Chosen(folder) => [folder.children({})]
		NoFolder => []
	},
	Engine.react(|_, answer| match answer {
		Ok({ children, .. }) => [cells.children.set(children)]
		Err(_) => [cells.children.set([])]
	}),
)
```

Key design alignments:

- `rest : [Complete, More(Listing)]` replaces Windows' pair of `Bool`s and its `after` name, and `skipped` is counted. Windows reads and sorts the folder again for each page, so a walk costs the square of the folder. Here the folder is read once.
- One listing has `show` in place of Windows' second function for files alone.
- Entries sort by raw UTF-8 bytes, which is the same order on every Mac. Apps sort for display in a worker job.
- `hidden : [Skip, List]` defaults to `Skip` so Finder metadata (`.DS_Store`) stays hidden by default.
- `pick_folder` takes `()` rather than `{}` per the Roc style guide.
- Packages (`.app`, `.rtfd`) are directories on disk and list as `ChildFolder`.
- `Folder` handles stay on the page and are not sendable to worker jobs.
- `RelativePath` validation in `FileInternal.roc` enforces `validate_relative_path`: non-empty, `<= 1024` UTF-8 bytes, no NUL (`\0`) or `\`, no leading/trailing `/`, and no `/`-separated segment equal to `""`, `"."`, or `".."`, rejecting invalid paths as `InvalidName` before sending.

## Host work

A `Folder` is handle kind `1` (`HandleKind.file`), counting toward the 4,096 page limit and with a `FileEntry` that owns an open directory descriptor (`open(resolved, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)`). Calling a file read/digest/URL on a directory handle answers `Unavailable`, and calling a folder request on a file handle answers `Unavailable`.

`FolderButtonKind` (`host/elements/FolderButtonKind.swift`) and `pick_folder` (`SERVICE_FX` kind `60`) share the `WindowHost` panel queue (`NSOpenPanel` with `canChooseDirectories = true`, `canChooseFiles = false`, `allowsMultipleSelection = false`). `FolderButtonKind.make` checks `Grants.has(.files)` and stops via `fatal` if missing. `DropZoneKind` routes regular files to `drop` and directories to `dropfolders` when `on_folders` is `Receive`.

In `ServiceTable`, kinds `40`, `41`, `45`, `46`, `48` and `60` carry `Authority.grant(.files, denied: .answer([253]))` (`NotGranted` byte `253`).

Listing runs on `Files.queue`, in two requests.

`children` (`40`) reads the names. It duplicates the folder descriptor (`dup(folderFD)` -> `fdopendir(dupFD)` with `defer { closedir(dir) }` so `closedir` never closes the entry's own), and takes each entry's name and `d_type` from `readdir`, without a `stat`. It leaves out `.`, `..`, the dot names when `hidden` is `Skip`, and the types that are never shown. It sorts the names once by UTF-8 bytes into an immutable `FolderNames`, one buffer of bytes and one of offsets, and answers the first page. If more is left, the main thread mints a handle of its own kind, `listing`, with the next free number of `docs/wire-numbers.adoc` and room for 64 at once (`TooManyHandles`). It owns `FolderNames` and the folder's entry. A folder has no limit of entries: a name costs its bytes and an offset, on a queue, and only pages cross to the page.

`next` (`41`, body `at:u64`) starts at a position in those names. A page calls `fstatat(folderFD, name, &st, AT_SYMLINK_NOFOLLOW)` for its own entries until it has `limit` (`1..256`) of them. Symbolic links, entries of another type and errors count in `skipped`, and so does a name that has gone since. An entry with the hidden flag is left out under `Skip`. Then the main actor mints the page's handles together, or answers `TooManyHandles`.

So a walk is one `entry-scan` and one `entry-stat` for each entry, one sort, and one hop for each page.

A listed `ChildFile` stores a strong reference to its parent folder's `FileEntry`, its child name, and `(dev, ino, size, mtime)` from `fstatat`—costing a handle slot (`<= 256` per page) and zero extra descriptors until first read. Dropping the parent `Folder` handle keeps the folder descriptor alive as long as any unopened lazy child entry references it. First read opens the child with `openat(folderFD, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)` and compares `fstat` against the recorded `(dev, ino, size, mtime)` (`Unreadable` on mismatch or symlink).

For `file` (`46`) and `subdirectory` (`45`), the host re-validates the relative path and walks each segment from `folderFD` with `openat(currentFD, seg, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)`, closing intermediate descriptors via `defer` and adding `O_DIRECTORY` on every directory segment. Symlink segments fail with `ELOOP` and map to `NotFound` (`IsLink` in captures). `path` (`48`) resolves via `fcntl(folderFD, F_GETPATH)`.

A `@MainActor` timer answers `TimedOut` when 10 s pass without one more entry read (for network/iCloud directories), so a large folder on a slow volume still lists, and drops any late worker result cleanly without minting handles.

`host/interfaces.json` and `host/PROVENANCE.md` add `fdopendir`, `readdir`, `closedir`, `fstatat`, and `dup` in `libSystem` (POSIX man pages), plus `fdopendir$INODE64`, `readdir$INODE64`, and `fstatat$INODE64` (`"only": ["x86_64-macos"]`). `openat` is already in the catalog.

Under App Sandbox (`com.apple.security.files.user-selected.read-write`), access granted to a chosen folder covers all descendants inside it.

## Modelling

Quint. Adds `models/file_capabilities.qnt`:

- State: filesystem tree (chosen folder, subfolder, files, hidden file, file/dir symlinks, unchosen sibling folder), `handles` with grant root, `lazy` child entries with stamps, `names` held by a listing, and in-flight `listings` / `opens` with timers.
- Actions: `pickFolder`, `dropFolder`, `folderChildren`, `listingNext`, `listingDropped`, `folderOpenFile`, `folderOpenSubdirectory`, `listingPosted(listing, found)`, `listingComplete`, `listingTimeout`, `openPosted(open, found)`, `openComplete`, `childFirstRead(child, found)`, plus `envSwapChildForLink`, `envReplaceChild`, `envRenameFolder`.
- Invariants: `invScopedAuthority` (no handle ever references a symlink or escapes the chosen folder), `invPagingCoversOnce` (over the names of one moment, whatever changes in the folder), `invNamesReleased` (a dropped listing holds none), `invPageAllOrNone`, `invNoAnswerAfterTimeout`, `invLazyChildSnapshotOrUnreadable`, `invNoStaleHandleAccess`.
- Witnesses: `twoPageListingTest`, `traversalRejectedTest`, `listingTimeoutThenLateResultTest`, `pageExceedsFreeSlotsTest`, `renamedFolderStillListsTest`, plus matched pairs (`linkSwappedInRejectedTest`/`linkFoundAtOpenTest`, `linkSwappedInSkippedTest`/`linkFoundAtListingTest`, `childReplacedUnreadableTest`/`stampDiffersFoundAtFirstReadTest`).
- `host/tests/FileCapabilitiesModelTests.swift` replays traces and witnesses against `Folders` in a temp directory with real symlinks.

Capture validation: `@MainActor` records `pickFolder`, `dropFolder`, asks, `listingTimeout`, `listingComplete`, and `openComplete`. `Files.queue` records `listingPosted` and `openPosted` (`Opened | Missing | IsLink | NotThatKind | Failed`) before hopping; `childFirstRead` records `Matches | StampDiffers | IsLink | Missing` on first open. `restore` and `matches` take page limit, scan limit, and handle limit as constants. Captures come from `examples/checksum` and `tests/apps/files`.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `folder-paths`: checks `validate_relative_path` (`<= 1024` UTF-8 bytes, no `\0` or `\`, no leading/trailing `/`, no empty/`.`/`..` segment), sharing exported vectors with `FileCapabilitiesModelTests`; and target `folder-wire`: verifies request round-trips (including `next` at any position), `limit` clamping `1..256`, total listing decoding, exact child handle ordering, and `Folder.to_inspect` formatting the folder name without exposing internal descriptor or handle numbers.
- `tests/star/files/perf.roc`, workloads `path check` (`max_growth: Linear` in bytes) and `listing answer` (`max_growth: Linear` across 16..256 children).
- `examples/checksum/tests/star/correctness.roc`: `logic/Verdict` assigns every file one verdict and reports missing files once.

## Tests

Spec steps `(folder "tests/fixtures/release")`, `(folder)` (cancel), `(drop "tests/fixtures/release")` (when `on_folders` is `Receive`), and `(advance-time 10000)` (`TimedOut`) exercise real listing/opening code against fixtures.

Checksum specs test chosen folder, dropped folder, and multi-page listing. `tests/apps/files` tests `hidden: Skip`/`List`, symlinks counted in `skipped`, `file("../x")` -> `InvalidName`, `TooManyHandles`, `limit` clamping (`0` -> `1`, `300` -> `256`), and `TimedOut`.

## Documentation

- `docs/ui.adoc` (reference): document `folder_button`, `FolderButtonProps`, and `DropZoneProps.on_folders`.
- `docs/services.adoc` ("Files", reference): document `Files.Folder` (including `to_inspect`), `FolderChildrenProps`, `FolderChildren`, `Listing`, `pick_folder`, limits (`1..256` page, `10 s` timeout), `skipped`, package folders, and move persistence.
- `docs/files.adoc` ("List a folder a page at a time", how-to): show paging with `listing.next()` while `rest` is `More` and descending into subfolders using Checksum.
- `docs/specs.adoc` (reference): document `(folder …)`.
- `docs/architecture-services.adoc` ("Folders", explanation): explain directory descriptors, lazy child entries, wire kinds, path traversal checks, and `models/file_capabilities.qnt` with a Mermaid flowchart of component-by-component `openat(O_NOFOLLOW)`.
- `docs/conventions.adoc` ("The models", reference): register `models/file_capabilities.qnt`.
- `docs/wire-numbers.adoc`: confirm kinds `40, 45, 46, 48, 60`, and record `41` for the next page. `47` stays unused.
- `docs/search-config.tsv`: add `Folder`, `folder_button`, `FolderButtonProps`, `pick_folder`.
- Release notes: "`Ui.folder_button`, `Files.pick_folder` and a drop zone's `on_folders` give an app a `Files.Folder`, which lists and opens what is inside it."

## Examples

Checksum (`examples/checksum`) verifies unpacked release folders: users pick or drop a folder, Checksum reads `SHA256SUMS`, pages children (`limit: 64`), and classifies files into `Matches`, `Does not match`, `Not listed`, or `Missing`. Comments explain paging, `skipped`, and descending into subfolders.

## Decisions

- **Hold the names in the host, and let a page name its position**: A cursor that names the last entry makes the host read and sort the folder again for each page. Sending all names to the page would decode them on the main thread.
- **Classify macOS packages as `ChildFolder`**: Report `.app` and `.rtfd` bundles as `ChildFolder` because they are directories on disk; apps wishing Finder-style treatment can inspect suffixes in Roc.

## Performance

- **What can grow:** entries in a folder, children in a page (to 256), folder depth and handles held. A page must send, `stat` and mint only its own children, and opening one path must not depend on the folder's size.
- **Record:** Checksum's chosen, dropped and multi-page folder specs. Add a scenario in `bench/app` over folders of 1,000, 10,000 and 100,000 entries that lists the first page, the next page, every page, and one nested file. The `path check` and `listing answer` workloads in `tests/star/files/perf.roc` check linear growth.
- **Expected cost:** one request and one answer turn for each page, with command bytes and allocations set by the page's limit and equal at all three sizes. `next` has `entry-scan = 0` and `entry-stat` at most its page and what it skipped. A full walk has one of each for an entry. Listing runs on `Files.queue`, holds one descriptor, and opens no child until it is read.
- **Look for:** a `stat` for an entry that is on no page yet; a listing kept after its last page; a descriptor or an `open` for each listed child; and rows rebuilt for the pages already shown.
- **Queries:** `effects` (queue and run time by page), `turns`, `allocations`, `syncs` and `resources`. `effects` has the entries scanned and read for each request.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Files.Folder` (`is_eq : _`, `to_hash : _`, `to_inspect : Folder -> Str`, `rest : [Complete, More(Listing)]`), `Ui.folder_button`, `DropZoneProps.on_folders`, `pick_folder : () -> ...`, `validate_relative_path`, and `limit` clamping (`1..256`) match the Roc style guide.
- [ ] `host/effects/Folders.swift`, `host/elements/FolderButtonKind.swift`, and `host/effects/FileService.swift` enforce `Authority.grant(.files, denied: .answer([253]))`, `dup`/`fdopendir`/`closedir`, one scan and sort for a listing, `fstatat(AT_SYMLINK_NOFOLLOW)`, per-component `openat(O_NOFOLLOW)` traversal, lazy child strong ref to the parent's open folder, atomic page handle minting (`TooManyHandles`), and `10 s` `TimedOut`.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `fdopendir`, `readdir`, `closedir`, `fstatat`, `dup`, and `x86_64-macos` `$INODE64` entries with POSIX evidence.
- [ ] `models/file_capabilities.qnt`, `host/tests/FileCapabilitiesModelTests.swift` (plain/ASan/TSan), capture validation, and `tests/star/files/{correctness,perf}.roc` + `examples/checksum/tests/star/correctness.roc` pass.
- [ ] Specs in `examples/checksum` and `tests/apps/files` pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/FilesInternal.roc` (`Folder`, `FolderChild`, kinds `40, 45..48, 60`), `platform/Ui.roc` (`folder_button`), `host/src/effects/folders.rs`, `roc-native-windows/models/file_capabilities.qnt`.
- https://developer.apple.com/documentation/appkit/nsopenpanel
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
- https://developer.apple.com/documentation/technotes/tn3150-getting-ready-for-data-less-files
- `man 2 open` (`O_DIRECTORY`, `O_NOFOLLOW`), `man 3 fdopendir`, `man 2 fstatat`, `man 2 fcntl`.
