---
title: Report a save's outcome with `Files.save_file`
area: files
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Put the file picker, drop zone and Save behind Grants.files", "Add accepted file types and a selection mode to `Ui.file_button`", "Hold files by descriptor and raise the handle cap to 4096", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, platform/Engine.roc, host/effects/Files.swift, host/effects/FileService.swift, host/effects/Effects.swift, host/core/HandleTable.swift, host/core/Requests.swift, host/window/WindowHost.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, host/PROVENANCE.md, cli/Spec.roc, scripts/src/Spec.roc, models/file_panels.qnt, host/tests/FilePanelsModelTests.swift, tests/star/files/, examples/starter, cli/Bundle.roc, examples/checksum, tests/apps/files, tests/apps/workers, tests/apps/grants, docs/services.adoc, docs/files.adoc, docs/specs.adoc, docs/tool.adoc, docs/first-app.adoc, docs/architecture-services.adoc, docs/conventions.adoc, docs/search-config.tsv]
---

An app can save bytes, text, or a file through the save panel and receive the outcome: the saved file handle, a cancel, or why the write failed. Today `File.save` is a command with no result that prints outcomes to stderr (`host/effects/Files.swift`), writes directly over the destination path (leaving a partial file if a write fails midway), and only accepts a `File` (forcing Music to run a worker job just to save preset JSON). `File.save` and `ROC_SAVE_DIR` are removed in this change, and `Files.save_file` replaces them.

## Proposed API

Added to `platform/Files.roc` (backed by `platform/FileInternal.roc`):

```roc
	## What a save writes: bytes or text the page holds (at most 64 MiB),
	## or a copy of a file, streamed off the main thread at any size.
	Contents : [Bytes(List(U8)), Text(Str), Copy(Engine.File)]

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

	## Why nothing was saved. `Unreadable` is a `Copy` whose source
	## changed or went away. `TooManyHandles` means the app holds no free
	## slot for the saved file.
	SaveError : [NotGranted, InvalidName, TooLarge, Unreadable, AccessDenied, DiskFull, TooManyHandles, Unavailable, Refused]

	## Open the save panel as a sheet and write `contents` where the user
	## chooses. Requires `Grants.files`.
	save_file : Contents, SaveFileProps -> Engine.Ask(SaveResult, SaveError)
```

```roc
Engine.on_post(
	cells.exporting.signal(),
	|preset| [Files.save_file(Text(preset.text), { suggested_name: "${preset.name}.json", types: ["json"] })],
	Engine.react(|_, answer| match answer {
		Ok(Saved(file)) => [cells.notice.set("Saved ${file.name()}")]
		Ok(Canceled) => []
		Err(why) => [cells.notice.set("Not saved: ${Str.inspect(why)}")]
	}),
)
```

The API aligns with Windows' `Files.save_file` with targeted adjustments:

- `contents` is the first positional argument and `SaveFileProps` is the record, per the Roc style guide.
- `Copy(file)` matches roc-signals (`File(file)` on Windows).
- `NSSavePanel` derives any default extension from the first entry in `types`, so `default_extension` is omitted.
- `Saved(Engine.File)` returns the saved file handle (which provides both name and size and supports bookmarks or save-back).
- `NotAllowed` is omitted because macOS shows the `NSSavePanel` directly; `Canceled` matches `PickFilesResult`.
- `File.save` is removed cleanly without keeping a legacy command.

An app that ignores the result uses `Engine.ignore({})` with `save_file(Copy(file), { suggested_name: file.name() })`.

## Host work

`save_file` is a `SERVICE_FX` request (`kind 65`) in `ServiceTable` (`host/effects/Effects.swift`) with `Authority.grant(.files, denied: .answer([253]))` (`NotGranted` byte `253`).

Before sending, Roc validates `suggested_name` (non-empty, not `.` or `..`, `<= 255` UTF-8 bytes, no `/`, `:`, or `\0`) -> `InvalidName`, and validates `Bytes`/`Text` length `<= 64 MiB` (`67_108_864` UTF-8 bytes via `Str.count_utf8_bytes` or `List.len`) -> `TooLarge`. Invalid inputs fail in Roc without calling the host.

On `@MainActor` inside `FileService` (`host/effects/FileService.swift`):

1. Re-validate name and payload cap. Check `Host.pageHandles.reserveSlot()`: if `pageHandles.free == 0`, answer `TooManyHandles` one task later via `Host.post` / `Requests` (`invNoHandleLeak`).
2. Queue the save onto the key/active `WindowHost`'s sheet queue (`WindowHost` displays one modal sheet at a time; if no window exists, release the reserved slot and answer `Unavailable`).
3. Present `NSSavePanel` as a sheet on `windowHost.window` with `nameFieldStringValue` and `allowedContentTypes` (using `UTTypeReference` from `files/02`).
4. If the user cancels, or if `CANCEL` / `teardown` / window close dismisses the panel (`panel.cancel(nil)`), release the reserved slot immediately; deliver `Canceled` on user cancel, or drop the answer on `CANCEL` (`invNoAnswerAfterCancel`, `invReservationBalanced`).
5. When confirmed, write on `Files.queue` (`Task` off `@MainActor`):
   - Create a hidden temporary file in the destination directory (or `NSItemReplacementDirectory` under App Sandbox per `security/06`) using `open(tmpPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)`.
   - For `Bytes`/`Text`, write chunks checking `Task.isCancelled`; for `Copy`, stream via `Files.chunks` (`pread` + pre/post `fstat` stamp check), returning `Unreadable` if the source changed or disappeared.
   - Call `fsync(tmpFD)` and `close(tmpFD)`, then atomically replace the destination via `rename(tmpPath, destPath)` (or `replaceItemAtURL` inside App Sandbox).
   - On any error or `CANCEL`, `unlink(tmpPath)` inside `defer` so no partial temp file remains (`invNoTemporaryLeft`, `invFailureLeavesDestination`), mapping `EACCES`/`EPERM`/`EROFS` -> `AccessDenied`, `ENOSPC`/`EDQUOT` -> `DiskFull`, and other `errno` values -> `Unavailable`.
6. Hop back to `@MainActor` via `Requests`: if cancelled before delivery, release the reserved slot and return; otherwise open the destination descriptor (`fileEntry`), mint the handle into the reserved slot, and answer `Saved(file)`.

`host/interfaces.json` and `host/PROVENANCE.md` add `rename` and `fsync` in `libSystem` with POSIX man page evidence.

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

- `tests/star/files/correctness.roc`, target `save-file-wire`: validates `suggested_name` rules (`""`, `"."`, `".."`, `> 255` UTF-8 bytes, `/`, `:`, `\0` -> `InvalidName`) and the `64 MiB` cap (`TooLarge`), verifies wire round-trips for `Bytes`, `Text`, `Copy`, and confirms total answer decoding.
- `tests/star/files/perf.roc`, workload `save request`: building `Bytes` requests from `64 KiB` to `16 MiB` declares `max_growth: Linear`.

## Tests

Spec runs never open `NSSavePanel`. Pending saves are held effects answered by:

- `(save-file-at "name")` (writes into the run's temp save dir and answers `Saved`),
- `(cancel-save-file)` (answers `Canceled`),
- `(fail-save-file disk-full)` / `access-denied` (answers that error and writes nothing),
- `(expect-saved-text "name" "text")` (asserts saved content in the temp save dir).

Music's specs test saved, cancelled, and failed exports; Checksum's `report` spec verifies saved report text; `tests/apps/files` tests `Bytes`, `Text`, `Copy`, `TooLarge`, `InvalidName`, and `TooManyHandles`; `tests/apps/grants` verifies `save_file` without `Grants.files` returns `NotGranted`.

## Documentation

- `docs/services.adoc` ("Files", reference): document `Files.save_file`, `Contents`, `SaveFileProps`, `SaveResult`, `SaveError`, the `64 MiB` bound, name validation, and atomic replacement; remove `File.save`.
- `docs/files.adoc` ("Save a file and tell the user what happened", how-to): choosing `Bytes`, `Text`, or `Copy` and mapping `SaveError` tags to user-facing notices using Music.
- `docs/specs.adoc` (reference): document the four save spec steps.
- `docs/tool.adoc` ("Environment variables", reference): remove `ROC_SAVE_DIR`.
- `docs/first-app.adoc`: update `File.save` mention to `Files.save_file`.
- `docs/architecture-services.adoc` ("Files", explanation): describe slot reservation, `O_CREAT | O_EXCL | O_NOFOLLOW` temp file, `fsync`, and `rename`, with a Mermaid sequence diagram across `@MainActor` and `Files.queue`.
- `docs/conventions.adoc` ("The models", reference): update `models/file_panels.qnt`.
- `docs/search-config.tsv`: add `save_file`, `SaveFileProps`, `SaveResult`, `SaveError`.
- Release notes: "`Files.save_file` saves bytes, text or a file through the save panel and reports the saved file, a cancel or the reason it failed. A failed save no longer leaves a partial file. `File.save` and `ROC_SAVE_DIR` are removed: save with `Files.save_file(Copy(file), …)`, and answer a spec's save with `(save-file-at …)`."

## Examples

Music (`examples/starter`) exports presets via `Files.save_file(Copy(file), ...)` and displays either `"Exported <name>"` or an actionable sentence for every `SaveError`. `cli/Bundle.roc` is regenerated. Checksum (`examples/checksum`) adds Save Report… using `Files.save_file(Text(...), ...)`.

## Performance

- **What can grow:** the bytes of `Bytes` or `Text` (to 64 MiB), the size of a `Copy` source and the saves queued. Main thread work must not depend on the size of a `Copy`.
- **Record:** Music's saved, cancelled and failed export specs, and Checksum's `report` spec. Add a scenario in `bench/app` that saves 64 KiB, 2 MiB and 16 MiB with each of the three `Contents`. The `save request` workload in `tests/star/files/perf.roc` checks linear building.
- **Expected cost:** one turn to ask and one for the answer. A `Copy` sends a handle, so its command bytes and allocations are the same at every size, and it streams through one fixed buffer on `Files.queue`. `Bytes` and `Text` are copied once into the command and once to disk, never more. Bound the `Copy` step's `command-bytes`.
- **Look for:** `Text` turned into a second byte list before encoding, the payload copied again on the main actor before the write, and a `Copy` read whole into memory.
- **Queries:** `turns` (command bytes, `apply_ns`), `allocations`, `effects`, `slow_ticks` and `resources` for the footprint.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Files.save_file`, `Contents`, `SaveFileProps`, `SaveResult`, and `SaveError` enforce `suggested_name` and `64 MiB` bounds in Roc before sending; `File.save`, `SERVICE_CMD` `107`, and `ROC_SAVE_DIR` are removed.
- [ ] `FileService` reserves a `pageHandles` slot up front, enforces `Authority.grant(.files, denied: .answer([253]))`, queues `NSSavePanel` per `WindowHost`, writes atomically via `open(O_CREAT | O_EXCL | O_NOFOLLOW)` + `fsync` + `rename`, cleans temp files and reserved slots on cancel/error/window-close, and checks `Copy` source stamps.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `rename` and `fsync` with POSIX provenance.
- [ ] `models/file_panels.qnt` (`invReservationBalanced`, `invFailureLeavesDestination`, `invNoTemporaryLeft`), `host/tests/FilePanelsModelTests.swift`, capture validation, and `tests/star/files/{correctness,perf}.roc` (`save-file-wire`, `max_growth: Linear`) pass.
- [ ] `examples/starter` (with `cli/Bundle.roc` regenerated), `examples/checksum`, `tests/apps/files`, `tests/apps/workers`, and `tests/apps/grants` specs pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Files.roc` (`save_file`), `platform/FilesInternal.roc` (`SaveFileProps`, `SavePayload`, `SaveResult`, `SaveError`, `save_file_kind = 65`), `docs/ui.adoc` ("File pickers and drops"), `docs/architecture.adoc` ("Local storage and Save As"), `docs/security.adoc` ("Save As destinations").
- roc-signals `design.md`, "Entry selection and replacement" (`File.save_as`, `File.Contents`).
- https://developer.apple.com/documentation/appkit/nssavepanel
- https://developer.apple.com/documentation/appkit/nssavepanel/allowedcontenttypes
- https://developer.apple.com/documentation/foundation/filemanager/replaceitemat(_:withitemat:backupitemname:options:)
- `man 2 rename`, `man 2 fsync`.
