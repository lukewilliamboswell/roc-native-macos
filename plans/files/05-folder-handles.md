---
title: "Add folder handles: choose a folder, list it and open its children"
area: files
kind: feature
size: L
depends_on: ["Hold files by descriptor and raise the handle cap to 4096", "Open the files panel from a menu or shortcut with `Files.pick_files`", "Take roc-signals engine 0.10.0 and own the platform's services", "Put the file picker, drop zone and Save behind Grants.files", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/Ui.roc, host/Files.swift, host/Folders.swift, host/Effects.swift, host/Simulated.swift, host/Spec.swift, host/Dump.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/architecture-services.adoc, models/file_capabilities.qnt, host/tests/FileCapabilitiesModelTests.swift, tests/star/files, models/README.md, examples/checksum, tests/apps/files, docs/files.adoc]
---

An app can let the user choose a folder, list what is in it a page at a time, and open the files and folders inside it. That is what a photo importer, a project browser or a batch converter starts from. Today the platform has no folder at all: the open panel refuses directories (`host/Files.swift:426`), and a folder that is picked or dropped is left out of the event (`host/Files.swift:263-271`, `docs/ui.adoc:641-642`).

## Proposed API

Added to `Files`:

```roc
	## A folder the user chose, or a folder inside one. It names the
	## folder itself, so it survives the folder being renamed or moved.
	Folder :: { … }.{
		## The folder's own name, without its location.
		name : Folder -> Str

		is_eq : Folder, Folder -> Bool

		## The folder's files and subfolders, ordered by the bytes of
		## their names, one page at a time.
		children : Folder, FolderChildrenProps -> Engine.Ask(FolderChildren, FolderListError)

		## The folder's files alone, one page at a time.
		files : Folder, FolderFilesProps -> Engine.Ask(FolderListing, FolderListError)

		## The file at a `/`-separated path inside the folder.
		file : Folder, Str -> Engine.Ask(Engine.File, FolderOpenError)

		## The folder at a `/`-separated path inside the folder.
		subdirectory : Folder, Str -> Engine.Ask(Folder, FolderOpenError)

		## Where the folder is now, for display.
		path : Folder -> Engine.Ask(Str, [NotGranted, Unavailable, Refused])
	}

	FolderChild : [ChildFile(Engine.File), ChildFolder(Folder)]

	## `limit` is 1 to 256. `hidden` decides names that start with `.`
	## and entries macOS marks hidden.
	FolderChildrenProps := {
		limit : U16 ?? 64,
		after : [FromStart, After(Str)] ?? FromStart,
		hidden : [Skip, List] ?? Skip,
	}

	FolderFilesProps := {
		limit : U16 ?? 16,
		after : [FromStart, After(Str)] ?? FromStart,
		hidden : [Skip, List] ?? Skip,
	}

	## One page. With `More`, ask again with `After(name)` of the last
	## child. `skipped` counts symbolic links and entries that could not
	## be read, which are never listed.
	FolderChildren : { children : List(FolderChild), rest : [Complete, More], skipped : U64 }

	FolderListing : { files : List(Engine.File), rest : [Complete, More], skipped : U64 }

	## `TimedOut` is a listing that took more than 10 seconds.
	## `TooManyHandles` is a page with more children than the app has
	## free slots; ask for fewer.
	FolderListError : [NotGranted, TooManyHandles, Unavailable, TimedOut, Refused]

	FolderOpenError : [NotGranted, NotFound, InvalidName, TooManyHandles, Unavailable, TimedOut, Refused]

	PickFolderResult : [PickedFolder(Folder), Canceled]

	## Open the panel for choosing one folder. Requires `Grants.files`.
	pick_folder : () -> Engine.Ask(PickFolderResult, [NotGranted, TooManyHandles, Unavailable, Refused])
```

Added to `Ui`:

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
		…
	}
```

```roc
Ui.folder_button("Choose Folder…", { on_folder: Engine.handle(|folder| [cells.folder.set(Chosen(folder))]) })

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

The methods, their names, the paging and the two defaults are Windows'. The changes:

- `FolderChildren` says `rest : [Complete, More]` and counts `skipped`. Windows' `completeness` holds two Bools.
- Names are ordered by their UTF-8 bytes, where Windows orders by UTF-16. The order is only what makes `After` well defined; an app sorts for display itself.
- `hidden` is new. Finder leaves `.DS_Store` in most folders a person opens, and nobody expects to see it.
- `on_folder` receives the `Folder`. Windows' handler receives `FolderChosen` or `FolderRefused(Unavailable)`; here a button whose folder cannot be opened sends nothing, as a cancelled panel does.
- `on_folders` on a drop zone is new. Dropping a folder on an app is ordinary on a Mac, and today it does nothing.
- `pick_folder` takes no argument, as the style guide asks; Windows' takes `{}`.

A package such as `Notes.app` or a `.rtfd` document is a directory, so it is listed as a `ChildFolder`. A `Folder` is not sendable to a worker task here, where Windows' is: a job on this platform has no effect that takes one.

## Host work

A folder is held as Windows holds it: `Folder` wraps a `File` whose entry in the host's table is a directory. It is handle kind 1 and counts against the file limit. A read, digest or URL asked of a directory entry answers `FileFailed(Unavailable)`, and a folder request given a file's entry answers `Unavailable`. The entry owns a descriptor opened with `open(O_RDONLY | O_DIRECTORY)` and the folder's name.

The panel is the open panel with `canChooseDirectories` set, `canChooseFiles` cleared and one selection. `ui-folder-button` is a push button like `ui-file-button`, and both it and `pick_folder` (Windows' kind 60) reach the same function, on the main thread. A drop zone sorts what is dropped: regular files go to `drop` as now, directories to a new `dropfolders` event the zone listens for when `on_folders` is `Receive`.

Listing (Windows' kinds 40 and 47) runs on `Files.queue`. It reads the whole directory with `fdopendir` and `readdir`, up to 65,536 entries as on Windows, takes each entry's kind, size and times with `fstatat(AT_SYMLINK_NOFOLLOW)`, sorts the names, and returns the page after the cursor. The handles are minted on the main thread when the page is delivered, all or none.

A listed child holds no descriptor. Its entry records the folder's descriptor, the child's name and what `fstatat` reported (device, inode, size, modification time). The first read opens it with `openat(O_NOFOLLOW)` under the folder and compares; a mismatch is `Unreadable`. A page of 256 files therefore costs 256 slots and no descriptors.

`file` and `subdirectory` (kinds 46 and 45) open each segment of the path under the one before it with `openat(O_NOFOLLOW)`, so a symbolic link is never followed and a path cannot leave the folder. A segment that is a link answers `NotFound`, as a missing one does. Roc refuses an empty segment, `.`, `..` and a leading `/` as `InvalidName` before sending, and the host checks again. `path` (kind 48) is `fcntl(F_GETPATH)`.

A main-thread timer answers `TimedOut` after 10 seconds and the late result is dropped, by the rule HTTP timeouts follow (`docs/architecture.adoc`, "Effects and threads"). Folders on network volumes can take that long, and so can an iCloud Drive folder whose listing macOS has to fetch first: Apple's TN3150 names enumerating a directory as a common trigger. A child file whose content is not downloaded is listed like any other and fetched when first read.

`host/interfaces.json` gains `fdopendir`, `readdir`, `closedir` and `fstatat` in libSystem, with the `$INODE64` names x86-64 uses for them. `openat` is in the catalog.

A sandboxed app needs `com.apple.security.files.user-selected.read-write`, the entitlement "Let an app opt in to the App Sandbox" writes for `Grants.files`. Apple documents that access to a chosen folder extends to everything inside it, so the children need no grant of their own.

## Modelling

Quint. This issue adds `models/file_capabilities.qnt`, laid out as `roc-native-windows/models/file_capabilities.qnt` is, for what a folder handle may reach.

- State: a small tree with a chosen folder, a subfolder, files in each, a hidden file, a symbolic link to a file and one to a directory, and a sibling folder the user never chose; `handles`, each a file or a folder with the folder it was granted under; `lazy` (listed children not yet opened, each with the stamp its listing took); `listings` and `opens` in flight with their timers.
- Actions: `pickFolder`, `dropFolder`, `folderChildren`, `folderFiles`, `folderOpenFile`, `folderOpenSubdirectory`, `listingPosted`, `listingComplete`, `listingTimeout`, `openPosted`, `openComplete`, `childFirstRead`, and for other programs `envSwapChildForLink`, `envReplaceChild`, `envRenameFolder`.
- Invariants: `invScopedAuthority` (no handle names a symbolic link or anything outside the folder it was granted under, and the sibling folder is never read); `invPagingCoversOnce` (pages asked for with `After(last)` list every child that did not change exactly once, in order); `invPageAllOrNone` (a page mints all its children or none); `invNoAnswerAfterTimeout`; `invLazyChildSnapshotOrUnreadable` (a child replaced between its listing and its first read is `Unreadable`); `invNoStaleHandleAccess`.
- Witness runs to keep: `twoPageListingTest`, `traversalRejectedTest`, `listingTimeoutThenLateResultTest`, `pageExceedsFreeSlotsTest`, `renamedFolderStillListsTest`. Each action that looks at the disk has a pair that ends in one state, the first with the `env` step written out and the second with the finding alone: `linkSwappedInRejectedTest` and `linkFoundAtOpenTest` for `openPosted`, `linkSwappedInSkippedTest` and `linkFoundAtListingTest` for `listingPosted`, `childReplacedUnreadableTest` and `stampDiffersFoundAtFirstReadTest` for `childFirstRead`.
- `host/tests/FileCapabilitiesModelTests.swift` replays the model's traces, restates the witness runs as cases of the same names and runs a seeded walk, over the folder code in a temporary directory with real symbolic links. An `env` step in a trace is the driver arranging that directory before the next host call, and no call of its own.

The model is validated from captures, because listings and opens run on the file queue (`host/Files.swift:219`) against a timer on the main thread. `pickFolder`, `dropFolder`, the four asks and `listingTimeout` are recorded on the main thread. The file queue records `listingPosted` or `openPosted`, with what it found, before it hops; the main thread records `listingComplete` or `openComplete` when the hop runs and the answer is delivered or dropped. `childFirstRead` is recorded by the thread that opens the child. Every thread here may wait for the recorder, so nothing is handed off through a ring. The model takes the page limit, the scan limit and the handle limit as constants and defines `restore` and `matches`. Captures come from the folder specs of Checksum (`examples/checksum`) and of `tests/apps/files`.

No capture holds an `env` action. Each action that looks records its finding, and the model's action takes the finding as a parameter and brings the tree into agreement with it before taking the host's step.

- `envSwapChildForLink` is seen by `listingPosted`, which records how many children it listed and how many it skipped as links, and by `openPosted`, which records `Opened`, `Missing`, `IsLink`, `NotThatKind` or `Failed`. `IsLink` and `Missing` both answer `NotFound`, and `invScopedAuthority` is about the first, so the host records them apart.
- `envReplaceChild` is seen by `childFirstRead`, which records `Matches`, `StampDiffers`, `IsLink` or `Missing`. The last three all answer `Unreadable`, so here too the host records more than Roc is told.
- `envRenameFolder` has no action that looks: a listing goes through the folder's descriptor, and `path` reports whatever `F_GETPATH` answers without comparing it. The action stays for `renamedFolderStillListsTest`.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `folder-paths`. For any string, the path check accepts it exactly when it is at most 1024 bytes, has no NUL and no leading `/`, and none of its `/`-separated segments is empty, `.` or `..`. The suite's saved examples are also the table `FileCapabilitiesModelTests` runs against the host's own check, so the two cannot drift.
- Target `folder-wire`: each request reads back to its props, including an `After` cursor holding any name; the listing decoder is total, and a decoded page holds exactly the handles the answer carried, in order.
- `tests/star/files/perf.roc`, workloads `path check` (`Linear` in the path's bytes) and `listing answer` (`Linear` from 16 to 256 children).
- `examples/checksum/tests/star/correctness.roc` gains a property over `logic/Verdict`: matching a listing against a checksum list gives every file exactly one verdict and reports a listed name with no file once.

## Tests

Specs give a fixture directory with Windows' step: `(folder "tests/fixtures/release")` answers the one folder button or pending folder pick, `(folder)` cancels it, and `(drop "tests/fixtures/release")` on a zone that receives folders delivers one. Listing and opening run the production code against the fixture. A held listing with `(advance-time 10000)` reaches `TimedOut`.

Checksum's specs cover a folder chosen, a folder dropped, and a release whose listing takes two pages. The cases that need no task are specs of the fixture `tests/apps/files`: a hidden file skipped and listed, a symbolic link counted in `skipped`, `file("../x")` answering `InvalidName`, a page asked for with too few free handles, and the timeout.

## Documentation

`docs/files.adoc`, "Work with files and folders", is the how-to chapter.

- `docs/ui.adoc` (reference): `folder_button` and `FolderButtonProps` in the element and props tables, `on_folders` in the `DropZoneProps` row, and a new Folders entry in "Effects": the limits (256 a page, 65,536 entries scanned, 10 seconds), what is skipped, that a package is a folder, and that a `Folder` follows a rename.
- `docs/files.adoc`, "List a folder a page at a time" (how-to): the loop that asks again with `After(name)` while `rest` is `More`, taken from Checksum, and how to walk into a subfolder.
- `docs/specs.adoc`, the spec steps (reference): the `folder` step.
- `docs/architecture-services.adoc`, a new "Folders" section after "Files" (explanation): the entry, the lazy child, the kinds on the wire, the path rule and the model. A Mermaid flowchart shows how a path is opened one segment at a time under the folder's descriptor.
- `models/README.md`: the new model's row.
- Release notes: "`Ui.folder_button`, `Files.pick_folder` and a drop zone's `on_folders` give an app a `Files.Folder`, which lists and opens what is inside it."

## Examples

Checksum (`examples/checksum`) verifies a folder, which becomes its main use. The user chooses or drops an unpacked release, the app reads the `SHA256SUMS` inside it, lists the folder a page at a time, and marks each file Matches, Does not match, Not listed or Missing.

The new code is the paging site and the match in `logic/Verdict`. The site's comments say why the app asks for 64 children at a time, what `skipped` counts and how the app reports it, and what to change to walk subfolders. A reader takes away the shape of every folder walk on this platform: ask, handle a page, ask again from the last name.

## Open questions

- Whether `files` should exist beside `children`. I recommend keeping both for parity; `files` is `children` with the folders left out.
- Whether a package should be a `ChildFile`. I recommend `ChildFolder`: it is what the file system says, and an app that wants Finder's view can test the name's extension.

## References

- Windows: `platform/FilesInternal.roc` (`Folder`, `FolderChild`, the props and errors, kinds 40 and 45 to 48, `pick_folder_kind = 60`), `platform/Ui.roc` (`folder_button`), `host/src/effects/folders.rs` (`MAX_RESULTS`, `MAX_SCANNED`, `TIMEOUT_MS`), `roc-native-windows/models/file_capabilities.qnt`, `docs/ui.adoc` ("File pickers and drops"), `docs/spec-runner.adoc` (`folder`), `examples/files`.
- https://developer.apple.com/documentation/appkit/nsopenpanel
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
- https://developer.apple.com/documentation/technotes/tn3150-getting-ready-for-data-less-files
- `man 2 open` (`O_DIRECTORY`, `O_NOFOLLOW`), `man 3 fdopendir`, `man 2 fstatat`, `man 2 fcntl`.
