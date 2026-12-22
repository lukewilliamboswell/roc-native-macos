---
title: Report a save's outcome with `Files.save_file`
area: files
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Put the file picker, drop zone and Save behind Grants.files", "Add accepted file types and a selection mode to `Ui.file_button`", "Hold files by descriptor and raise the handle cap to 4096", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Keep a `File` between launches"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, platform/Engine.roc, host/effects/Files.swift, host/effects/FileService.swift, host/effects/Effects.swift, host/core/HandleTable.swift, host/core/Requests.swift, host/window/WindowHost.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, host/PROVENANCE.md, cli/Spec.roc, scripts/src/Spec.roc, models/file_panels.qnt, host/tests/FilePanelsModelTests.swift, tests/star/files/, examples/starter, cli/Bundle.roc, examples/checksum, tests/apps/files, tests/apps/workers, tests/apps/grants, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/tool.adoc, docs/first-app.adoc, docs/architecture-services.adoc, docs/conventions.adoc, docs/search-config.tsv]
---

An app can save a file through the save panel and learn the outcome: the saved file's handle, a cancel, or why the write failed. Today `File.save` is a command with no result that prints outcomes to stderr (`host/effects/Files.swift`) and writes directly over the destination, which leaves a partial file if a write fails midway. `File.save` and `ROC_SAVE_DIR` are removed in this change, and `Files.save_file` replaces them.

## Proposed API

Added to `platform/Files.roc` (backed by `platform/FileInternal.roc`):

```roc
	SaveFileProps := {
		## The name the panel proposes; the user may edit it. Names that
		## are empty, `.`, `..`, over 255 UTF-8 bytes, or contain `/`, `:`,
		## or NUL fail with `InvalidName`.
		suggested_name : Str,
		## The kinds of file the panel offers. The first gives the name
		## its extension when the user types none. Empty allows any.
		types : List(FileType) ?? [],
	}

	## The file as saved, or the user closed the panel.
	SaveResult : [Saved(Engine.File), Canceled]

	## Why nothing was saved. `Unreadable` means that the file
	## changed or went away. `TooManyHandles` means the app holds no free
	## slot for the saved file.
	SaveError : [NotGranted, InvalidName, Unreadable, AccessDenied, DiskFull, TooManyHandles, Unavailable, Refused]

	## Open the save panel as a sheet and write a copy of the file where
	## the user chooses. Requires `Grants.files`.
	save_file : Engine.File, SaveFileProps -> Engine.Ask(SaveResult, SaveError)
```

```roc
Engine.on_post(
	cells.exporting.signal(),
	|preset| [Files.save_file(preset.file, { suggested_name: "${preset.name}.json", types: ["json"] })],
	Engine.react(|_, answer| match answer {
		Ok(Saved(file)) => [cells.notice.set("Saved ${file.name()}")]
		Ok(Canceled) => []
		Err(why) => [cells.notice.set("Not saved: ${Str.inspect(why)}")]
	}),
)
```

**What an app saves is a file.** Text and bytes that an app makes become one in a worker job, with `Files.build!`, `append!` and `finish!`, as Music's export does today. So the job does the encoding, whose cost grows with the document, and the page sends a handle at every size. There is no form that takes text or bytes from the page: it would encode and copy them on the main thread, and it would need a limit that some document passes one day.

The API aligns with Windows' `Files.save_file` with targeted adjustments:

- The file is the first positional argument and `SaveFileProps` is the record, per the Roc style guide.
- Windows also takes text and bytes. This platform takes a file alone.
- `NSSavePanel` derives any default extension from the first entry in `types`, so `default_extension` is omitted.
- `Saved(Engine.File)` returns the saved file handle (which provides both name and size and supports bookmarks or save-back).
- `NotAllowed` is omitted because macOS shows the `NSSavePanel` directly; `Canceled` matches `PickFilesResult`.
- `File.save` is removed cleanly without keeping a legacy command.

An app that ignores the result uses `Engine.ignore({})` with `save_file(file, { suggested_name: file.name() })`.

## Host work

`save_file` is a `SERVICE_FX` request (`kind 65`) in `ServiceTable` (`host/effects/Effects.swift`) with `Authority.grant(.files, denied: .answer([253]))` (`NotGranted` byte `253`).

Before sending, Roc validates `suggested_name` (non-empty, not `.` or `..`, `<= 255` UTF-8 bytes, no `/`, `:`, or `\0`) -> `InvalidName`. An invalid name fails in Roc without calling the host.

On `@MainActor` inside `FileService` (`host/effects/FileService.swift`):

1. Re-validate the name. Check `Host.pageHandles.reserveSlot()`: if `pageHandles.free == 0`, answer `TooManyHandles` one task later via `Host.post` / `Requests` (`invNoHandleLeak`).
2. Queue the save onto the key/active `WindowHost`'s sheet queue (`WindowHost` displays one modal sheet at a time; if no window exists, release the reserved slot and answer `Unavailable`).
3. Present `NSSavePanel` as a sheet on `windowHost.window` with `nameFieldStringValue` and `allowedContentTypes` (using `UTTypeReference` from `files/02`).
4. If the user cancels, or if `CANCEL` / `teardown` / window close dismisses the panel (`panel.cancel(nil)`), release the reserved slot immediately; deliver `Canceled` on user cancel, or drop the answer on `CANCEL` (`invNoAnswerAfterCancel`, `invReservationBalanced`).
5. When confirmed, write in a `FileJobs` of its own (one place, eight spares), off `@MainActor`. A save to a volume that stops answering then gives its place to the next save, and a cancel, a closed window or Quit ends the request at once. A clone is one step, and a copy takes a step for each chunk. Today a save uses the file queue directly and keeps the app open after Quit until macOS gives up, and this change removes that sentence from `docs/files.adoc` and `docs/architecture-services.adoc`. The write is made with `FileWriter.replace`, which "Keep a `File` between launches" added. It writes a hidden part beside the destination, flushes it with `F_FULLFSYNC`, renames it over the destination and flushes the folder. A whole file is cloned where the volume allows, so a save costs the same at any size there. Otherwise it is copied in chunks with the version check. A failure or a cancel before the rename removes the part and leaves the old file whole (`invNoTemporaryLeft`, `invFailureLeavesDestination`). If only the folder's flush fails, the new file is in place and the answer is `Unavailable`, because it may not survive a power cut. The part's name comes from the destination's (`.NAME.roc-part`), and a save first removes one that a crash left. The folder is the user's, so the save takes no lock on it. A saved file keeps the extended attributes of a whole source, by a clone or a copy alike, so a downloaded file keeps its quarantine mark. A locked source is copied, because its clone would be locked too. If the attributes can't be copied, the save fails with the answer for that error and removes the part. A range of a file is new content and has none. This change calls the writer with the open folder of the destination that the panel gave (or an `NSItemReplacementDirectory` under App Sandbox, per `security/06`), and maps its failures: a source that changed is `Unreadable`, `EACCES`, `EPERM` and `EROFS` are `AccessDenied`, `ENOSPC` and `EDQUOT` are `DiskFull`, and any other is `Unavailable`. It then opens the saved file there, and not on `@MainActor`.
6. Hop back to `@MainActor` via `Requests`: if cancelled before delivery, release the reserved slot and return; otherwise mint the handle into the reserved slot, and answer `Saved(file)`.

No symbol joins `host/interfaces.json`.

Remove `File.save` (`SERVICE_CMD` `107`), `Host.save`/`nextSave`/`write`, `Files.copy` straight onto destination, and `ROC_SAVE_DIR`. Migrate Music (`examples/starter/src/Export.roc`), `tests/apps/files`, `tests/apps/workers`, `tests/apps/grants`, and regenerate `cli/Bundle.roc`.

## Modelling

Quint. Extends `models/file_panels.qnt` with save writes and slot reservations:

- State added: `reserved` handle slots held by in-flight saves, `writing` saves after confirmation, and per-destination content and temp files.
- Actions added: `askSave`, `reserveSlot`, `userConfirm`, `writePosted(save, found)`, `writeFinish`, `writeFail`, `mintSaved`, `engineCancel` during write, plus external `envEditSource`, `envRemoveSource`, and `envDestination`.
- Invariants added: `invReservationBalanced` (every reserved slot ends minted or released), `invFailureLeavesDestination`, `invNoTemporaryLeft`, and `invNoAnswerAfterCancel` across writes.
- Witness runs: `saveCancelDuringWriteTest`, `saveNoSlotTest`, `saveOverExistingFailsCleanTest`, plus `sourceChangesDuringCopyTest` / `sourceFoundChangedTest`.
- `host/tests/FilePanelsModelTests.swift` replays generated traces and witnesses against `FileService` in a temp directory.

Capture validation: `askSave`, `reserveSlot`, `showNext`, `userConfirm`, `userCancel`, `engineCancel`, `writeFinish`, `writeFail`, and `mintSaved` record on `@MainActor`. `Files.queue` records `writePosted(save, found)` before hopping (`Written | SourceStampDiffers | SourceGone | Denied | DiskFull | Failed | Canceled`). Both `SourceStampDiffers` and `SourceGone` map to `Unreadable`. `restore` and `matches` take handle limit and queue cap as constants. Captures come from Music (`examples/starter`), Checksum (`examples/checksum`), and `tests/apps/files`.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `save-file-wire`: validates `suggested_name` rules (`""`, `"."`, `".."`, `> 255` UTF-8 bytes, `/`, `:`, `\0` -> `InvalidName`), verifies that a request round-trips with its one handle, and confirms total answer decoding.

## Tests

Spec runs never open `NSSavePanel`. Pending saves are held effects answered by:

- `(save-file-at "name")` (writes into the run's temp save dir and answers `Saved`),
- `(cancel-save-file)` (answers `Canceled`),
- `(fail-save-file disk-full)` / `access-denied` (answers that error and writes nothing),
- `(expect-saved-text "name" "text")` (asserts saved content in the temp save dir).

Host tests drive `FileJobs` with a timer they fire by hand: a save whose write never returns, a second save that finishes, a cancel that answers at once, and Quit with the first still stuck.

Music's specs test saved, cancelled, and failed exports; Checksum's `report` spec verifies saved report text; `tests/apps/files` tests a file a job built, a byte range, `InvalidName`, and `TooManyHandles`; `tests/apps/grants` verifies `save_file` without `Grants.files` returns `NotGranted`.

## Documentation

- `docs/services.adoc` ("Files", reference): document `Files.save_file`, `SaveFileProps`, `SaveResult`, `SaveError`, name validation, and atomic replacement; remove `File.save`.
- `docs/files.adoc` ("Save a file and tell the user what happened", how-to): building the file in a worker job and mapping `SaveError` tags to user-facing notices using Music.
- `docs/specs.adoc` (reference): document the four save spec steps.
- `docs/tool.adoc` ("Environment variables", reference): remove `ROC_SAVE_DIR`.
- `docs/first-app.adoc`: update `File.save` mention to `Files.save_file`.
- `docs/architecture-services.adoc` ("Files", explanation): describe slot reservation and the shared writer, with a Mermaid sequence diagram across `@MainActor` and `Files.queue`.
- `docs/conventions.adoc` ("The models", reference): update `models/file_panels.qnt`.
- `docs/search-config.tsv`: add `save_file`, `SaveFileProps`, `SaveResult`, `SaveError`.
- Release notes: "`Files.save_file` saves a file through the save panel and reports the saved file, a cancel or the reason it failed. A failed save no longer leaves a partial file. `File.save` and `ROC_SAVE_DIR` are removed: save with `Files.save_file(file, …)`, and answer a spec's save with `(save-file-at …)`."

## Examples

Music (`examples/starter`) exports presets via `Files.save_file(file, ...)` and displays either `"Exported <name>"` or an actionable sentence for every `SaveError`. `cli/Bundle.roc` is regenerated. Checksum (`examples/checksum`) adds Save Report…: a job writes the report into a file, and its answer opens the panel.

## Performance

- **What can grow:** the size of the file and the saves queued. Main thread work must not depend on the size.
- **Record:** Music's saved, cancelled and failed export specs, and Checksum's `report` spec. Add a scenario in `bench/app` in which a job builds files of 64 KiB, 2 MiB and 16 MiB and the page saves them.
- **Expected cost:** one turn to ask and one for the answer. Command bytes and the page's allocations are the same at every size, and `main-wake` is a fixed number. The file streams through one fixed buffer on `Files.queue`. Bound the step's `command-bytes`.
- **Look for:** a source read whole into memory, the destination opened again on the main actor, and a report built on the page.
- **Queries:** `turns` (command bytes, `apply_ns`), `allocations`, `effects` with its counts, `slow_ticks` and `resources` for the footprint.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Files.save_file`, `SaveFileProps`, `SaveResult`, and `SaveError` take a `File` alone and check `suggested_name` in Roc before sending; `File.save`, `SERVICE_CMD` `107`, and `ROC_SAVE_DIR` are removed.
- [ ] `FileService` reserves a `pageHandles` slot up front, enforces `Authority.grant(.files, denied: .answer([253]))`, queues `NSSavePanel` per `WindowHost`, writes with the one writer that "Keep a `File` between launches" added, cleans temp files and reserved slots on cancel/error/window-close, checks the source's stamp, and opens the saved file off `@MainActor`.
- [ ] `models/file_panels.qnt` (`invReservationBalanced`, `invFailureLeavesDestination`, `invNoTemporaryLeft`), `host/tests/FilePanelsModelTests.swift`, capture validation, and `tests/star/files/correctness.roc` (`save-file-wire`) pass.
- [ ] `examples/starter` (with `cli/Bundle.roc` regenerated), `examples/checksum`, `tests/apps/files`, `tests/apps/workers`, and `tests/apps/grants` specs pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] With a leave guard and no decision from the app, Quit is cancelled as usual while a drop waits for a volume that does not answer. Today `settleWindowLifecycle` waits for that drop, because it counts as posted work. A host test holds the drop and quits.
- [ ] A save to a volume that stops answering ends at once on a cancel, a closed window or Quit, and the next save still finishes. The host test under "Tests" shows each of them, and the manual no longer says that such a save keeps the app open.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Files.roc` (`save_file`), `platform/FilesInternal.roc` (`SaveFileProps`, `SavePayload`, `SaveResult`, `SaveError`, `save_file_kind = 65`), `docs/ui.adoc` ("File pickers and drops"), `docs/architecture.adoc` ("Local storage and Save As"), `docs/security.adoc` ("Save As destinations").
- roc-signals `design.md`, "Entry selection and replacement" (`File.save_as`, `File.Contents`).
- https://developer.apple.com/documentation/appkit/nssavepanel
- https://developer.apple.com/documentation/appkit/nssavepanel/allowedcontenttypes
- https://developer.apple.com/documentation/foundation/filemanager/replaceitemat(_:withitemat:backupitemname:options:)
