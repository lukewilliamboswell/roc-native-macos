---
title: Save changes back to a file the user opened
area: files
kind: feature
size: M
depends_on: ["Hold files by descriptor and raise the handle cap to 4096", "Report a save's outcome with `Files.save_file`", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Keep a `File` between launches"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, host/effects/Files.swift, host/effects/FileService.swift, host/effects/Effects.swift, host/core/HandleTable.swift, host/core/Requests.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, host/PROVENANCE.md, cli/Spec.roc, scripts/src/Spec.roc, models/file_replace.qnt, host/tests/FileReplaceModelTests.swift, tests/star/files/, examples/starter, cli/Bundle.roc, tests/apps/files, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/conventions.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

An app can write edits back to a file the user opened—matching File > Save in native Mac editors—and detect if the file changed on disk since it was opened. Today the only write path opens `NSSavePanel` every time. Windows has no equivalent; this follows roc-signals 0.10's `File.save_target` and `SaveTarget.replace`.

## Proposed API

Added to `platform/Files.roc` (backed by `platform/FileInternal.roc`):

```roc
	ReplaceProps := {
		## The file whose bytes to write, such as one a worker job built.
		contents : Engine.File,
		## What to do when the file on disk no longer matches this handle
		## because it was edited or replaced since opening.
		on_conflict : [Refuse, Overwrite] ?? Refuse,
	}

	## `Changed` is the conflict `Refuse` detected. `NotReplaceable` is a
	## handle with no writable user file: a byte slice, a worker build,
	## a promised drop, a packaged asset, or a folder.
	ReplaceError : [NotGranted, Changed, NotReplaceable, Unreadable, AccessDenied, DiskFull, TooManyHandles, Unavailable, Refused]

	## Replace the file's content atomically and answer the newly saved
	## `Engine.File`. The handle passed in continues reading the previous
	## snapshot; keep the returned handle for subsequent saves. Requires
	## `Grants.files`.
	replace_file : Engine.File, ReplaceProps -> Engine.Ask(Engine.File, ReplaceError)
```

```roc
Engine.on_post(
	cells.saving.signal(),
	|{ file, edited }| [Files.replace_file(file, { contents: edited })],
	Engine.react(|_, answer| match answer {
		Ok(saved) => [cells.document.set(Opened(saved)), cells.dirty.set(Clean)]
		Err(Changed) => [cells.notice.set(ChangedOnDisk)]
		Err(_) => [cells.notice.set(SaveFailed)]
	}),
)
```

As for `Files.save_file`, the contents are a file. The job that builds it encodes the document off the main thread. An editor of a large document keeps the text in a prepared state and sends each edit to it ("Update a prepared state without preparing it again"), so a save sends no text at all. A short text, such as Music's preset, goes to the job as its input.

Where roc-signals splits `save_target` and `replace` for browser permission prompts, macOS grants write access with the user's original pick, so one function on `Engine.File` suffices.

## Host work

`replace_file` uses `SERVICE_FX` `201` (recorded in `docs/wire-numbers.adoc`) with `Authority.grant(.files, denied: .answer([253]))` (`NotGranted` byte `253`) in `ServiceTable`. Its wire format:

- Request: handle tokens `[target_token, contents_token]`; body = `conflict:u8` (`0` = `Refuse`, `1` = `Overwrite`) and the contents' `start:u64 len:u64`.
- Answer (`terminal = 1`): success tag `27` (`nhandles = 1`, body = `size:u64 name:str mime:str`); error tag `28` with `u8` reason code (`1` `Changed`, `2` `NotReplaceable`, `3` `Unreadable`, `4` `AccessDenied`, `5` `DiskFull`, `6` `TooManyHandles`, `7` `Unavailable`, `8` `Refused`, plus envelope tag `253` `NotGranted`).

On `@MainActor` inside `FileService` (`host/effects/FileService.swift`):

1. Reject slices (`start != 0 || len != entry.size`), `TempFile` entries (worker outputs and promised drops), packaged assets (`isAsset`), and `Folder` handles with `NotReplaceable` (one task later via `Requests`).
2. Reserve 1 handle slot in `Host.pageHandles` (`TooManyHandles` if full).
3. Dispatch the replace work onto `Files.queue`:
   - Resolve the file's current path from its held descriptor via `fcntl(fd, F_GETPATH, &buf)` (following any user rename or move), returning `Unavailable` if unresolvable.
   - Inside `NSFileCoordinator.coordinate(writingItemAt: destURL, options: .forReplacing, error: ...)`:
     - Under `Refuse`, check both (a) `fstat(fd, &st)` on the held descriptor still equals the stamp recorded at mint (`StampDiffers` -> `Changed`) and (b) `lstat`/`stat` at `destURL` matches `(st_dev, st_ino)` of the held descriptor (`OtherFileAtPath` -> `Changed`).
     - Write the contents with `FileWriter.write`, which "Keep a `File` between launches" added, into a temporary file inside `FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destURL, create: true)`. This works even if the contents are a range of the same file, because it reads them into the temporary file first.
     - Atomically swap via `let resultURL = try FileManager.default.replaceItemAt(destURL, withItemAt: tmpURL, backupItemName: nil, options: []) ?? destURL` (preserving creation date, Finder tags, and permissions per unit-test verification).
     - Still inside the `NSFileCoordinator` block on `Files.queue`, open the refreshed `FileEntry` from `resultURL` (inheriting the existing entry's refcounted `ScopedAccess` if sandboxed) so no synchronous `open()` ever runs on `@MainActor`.
   - Remove the temp file and replacement directory in `defer` on any error or `CANCEL` (`invNoTemporaryLeft`), mapping `EACCES`/`EPERM`/`EROFS` -> `AccessDenied` and `ENOSPC`/`EDQUOT` -> `DiskFull`.
4. Pass the `Sendable` refreshed `FileEntry` back to `@MainActor` via `Requests`: if cancelled before delivery, release the reserved slot and drop the `FileEntry` (closing its fd cleanly); on failure, release the reserved slot and answer the error; on success, mint the handle from that already-open `FileEntry` into the reserved slot and answer `Ok(saved)`.

A brief race window remains between the stamp/inode check and `replaceItemAt`; `NSFileCoordinator` prevents races with coordinating apps and iCloud Drive.

`host/interfaces.json` and `host/PROVENANCE.md` add `NSFileCoordinator` (and `NSFileManager` if not already added by `files/06`) in `Foundation` with Apple documentation provenance. `security/06-app-sandbox.md` confirms write access for dropped files as well as picked files under App Sandbox.

## Modelling

Quint. Adds `models/file_replace.qnt` for writes racing external editors:

- State: target file (`id`, `version`, `path`), handle stamp, `replaces` in flight (`Bound | Checked | Written`), temp file, and reserved slot.
- Actions: `replaceBind`, `replaceCheck(replace, found)`, `replaceWriteTemp`, `replaceSwap`, `replaceFail(replace, found)`, `replaceDeliver`, `replaceCancel`, plus `envEditInPlace`, `envReplace`, `envRename`.
- Invariants: `invRefuseSeesEarlierChange`, `invDenialLeavesTargetUntouched`, `invSavedHandleNamesNewContent`, `invOldHandleKeepsSnapshot`, `invNoTemporaryLeft`, `invNoHandleLeak`.
- Witnesses: `replaceAfterMoveSavesAtNewPathTest`, `overwriteReplacesChangedFileTest`, `cancelBeforeSwapLeavesOriginalTest`, `changeBetweenCheckAndSwapTest`, plus `changedOnDiskRefusedTest` / `changeFoundAtCheckTest`.
- `host/tests/FileReplaceModelTests.swift` replays traces and witnesses against `FileService` in a temp directory (and verifies creation date/metadata preservation under `replaceItemAt`).

Capture validation: `@MainActor` records `replaceBind`, `replaceCancel`, and `replaceDeliver`. `Files.queue` records `replaceCheck(replace, found)` (`Same | StampDiffers | OtherFileAtPath`), `replaceWriteTemp`, and `replaceSwap` or `replaceFail(replace, found)` (`Denied | DiskFull | Failed`). `restore` and `matches` take handle cap as a constant. Captures come from Music (`examples/starter`) save-back specs.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `replace-wire`: round-trips `on_conflict` and the two handles, refuses a slice as the target (`NotReplaceable`) before sending, and checks total answer decoding.
- `examples/starter/tests/star/correctness.roc`: Save is enabled iff editor text differs from the last opened/saved snapshot.

## Tests

Specs run `replace_file` against `:scratch` copies (`files/01`), adding `(expect-scratch-text "name" "text")` in `cli/Spec.roc`, `scripts/src/Spec.roc`, and `host/driver/Spec.swift` and using `(rewrite-scratch …)` / `(rename-scratch …)` to simulate external editors.

Music specs cover open -> edit -> save back, consecutive saves via the returned `File`, and external edit triggering `Changed` -> Overwrite vs Reload. `tests/apps/files` tests save after `rename-scratch`, `NotReplaceable` on worker outputs/slices/assets, and `CANCEL`.

## Documentation

- `docs/services.adoc` ("Files", reference): document `Files.replace_file`, `ReplaceProps`, `ReplaceError`, conflict policies and new-handle semantics.
- `docs/files.adoc` ("Save changes back to the file the user opened", how-to): building the contents in a job, keeping the returned handle and offering Overwrite/Reload on `Changed`, using Music.
- `docs/specs.adoc` (reference): document `(expect-scratch-text …)`.
- `docs/architecture-services.adoc` ("Files", explanation): describe the five replace steps, `NSFileCoordinator`, and the check-to-swap race window with a Mermaid sequence diagram.
- `docs/conventions.adoc` ("The models", reference): register `models/file_replace.qnt`.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `201` (`replace_file`) and answer tags `27`, `28`.
- `docs/search-config.tsv`: add `replace_file`, `ReplaceProps`, `ReplaceError`.
- Release notes: "`Files.replace_file` saves back to a file the user opened and reports `Changed` when it was edited on disk since."

## Examples

Music (`examples/starter`) adds Command-S Save to its preset editor for presets opened from disk. Its export job builds the file, and the page replaces the opened one with it, updating the title with the file name and offering Overwrite or Reload when `Changed` occurs. Pure editor dirty-state logic lives in `logic/`, and `cli/Bundle.roc` is regenerated.

## Decisions

- **Coordinate `replace_file` with `NSFileCoordinator`**: Use `NSFileCoordinator` for file replacement while keeping reads uncoordinated, because replacement mutates a file other Mac apps may hold open whereas descriptor reads already return snapshots or `Unreadable`.
- **Open the refreshed `FileEntry` inside the coordinator block on `Files.queue`**: Reopen from the `URL` returned by `replaceItemAt` before leaving `NSFileCoordinator` on `Files.queue` and hand the `Sendable` `FileEntry` back to `@MainActor` to mint the handle, avoiding both disk I/O on `@MainActor` and a post-coordination race.
- **Omit `access : [Read, ReadWrite]` on pickers**: Keep macOS file pickers free of an access-mode parameter because `com.apple.security.files.user-selected.read-write` covers both reading and saving back.

## Performance

- **What can grow:** the size of the contents and saves made one after another. The page's work must not depend on the size, and the check for a changed file reads no bytes.
- **Record:** Music's open, edit, save and save again specs, and `tests/apps/files`. Add a scenario in `bench/app` in which a job builds 64 KiB, 2 MiB and 16 MiB and the page replaces a file with it, ten times.
- **Expected cost:** one job, one request and two answer turns for each save. The request's command bytes and the page's allocations are the same at every size. The conflict check is two `stat` calls. Coordination, writing, the swap and the reopen run on `Files.queue`, and editing without saving encodes nothing.
- **Look for:** the whole document encoded or compared on each keystroke to decide whether it is dirty, and the old handle or the built file kept so that each save adds one.
- **Queries:** `turns`, `allocations`, `workers`, `effects` with its counts, `slow_ticks` and `resources` (live handles).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Files.replace_file`, `ReplaceProps`, and `ReplaceError` take a `File` as contents, over `SERVICE_FX` `201` (answer tags `27`, `28` recorded in `docs/wire-numbers.adoc`) with `Authority.grant(.files, denied: .answer([253]))`.
- [ ] `host/effects/FileService.swift` rejects slices, temp files, assets, and folders with `NotReplaceable`, resolves paths with `F_GETPATH`, runs stamp/inode checks, `replaceItemAt`, and opening the refreshed `FileEntry` from `replaceItemAt`'s returned `URL` inside `NSFileCoordinator` on `Files.queue` (never synchronously opening on `@MainActor`), hands the `Sendable` `FileEntry` to `@MainActor` to mint the handle, cleans up temp files and reserved slots on error/`Changed`/`CANCEL`, and preserves file metadata.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `NSFileCoordinator` (and `NSFileManager` if needed).
- [ ] `models/file_replace.qnt`, `host/tests/FileReplaceModelTests.swift` (plain/ASan/TSan), capture validation, `tests/star/files/{correctness,perf}.roc`, and `examples/starter/tests/star/correctness.roc` pass.
- [ ] `:scratch` / `(expect-scratch-text …)` specs in `examples/starter` (with `cli/Bundle.roc` regenerated) and `tests/apps/files` pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-signals `design.md`, "Entry selection and replacement" (`File.save_target`, `SaveTarget.replace`, `on_conflict : [Refuse, Overwrite]`, `Changed`); `platform/FileInternal.roc` (`ReplaceProps`, `WriteError`).
- https://developer.apple.com/documentation/foundation/filemanager/replaceitemat(_:withitemat:backupitemname:options:)
- https://developer.apple.com/documentation/foundation/nsfilecoordinator
- https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.files.user-selected.read-write
- `man 2 fcntl` (`F_GETPATH`).
