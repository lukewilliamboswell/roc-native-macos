---
title: Report a save's outcome with `Files.save_file`
area: files
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Put the file picker, drop zone and Save behind Grants.files", "Add accepted file types and a selection mode to `Ui.file_button`", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, platform/FileInternal.roc, platform/Engine.roc, host/Files.swift, host/Effects.swift, host/Simulated.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/tool.adoc, docs/first-app.adoc, docs/architecture-services.adoc, examples/starter, cli/Bundle.roc, models/file_panels.qnt, host/tests/FilePanelsModelTests.swift, tests/star/files, examples/checksum, tests/apps/files, tests/apps/workers, tests/apps/grants, docs/files.adoc]
---

An app can save bytes, text or a file through the save panel and learn what happened: the saved file, a cancel, or why the write failed. Today `File.save` is a command with no result, and the host prints the outcome on stderr (`host/Files.swift:394-402`, `docs/ui.adoc:647-649`). It writes straight onto the destination (`host/Files.swift:544-552`), so a write that fails halfway leaves a partial file where a good one may have been. And it saves only a `File`, so Music (`examples/starter`) runs a worker job to turn a preset's text into one before it can save it (`examples/starter/src/Export.roc:7-12`). `File.save` is removed in this change, and `Files.save_file` is the one way a page saves through the panel.

## Proposed API

Added to `Files`:

```roc
	## What a save writes: bytes or text the page holds, at most 64 MiB,
	## or a copy of a file, streamed off the main thread at any size.
	Contents : [Bytes(List(U8)), Text(Str), Copy(Engine.File)]

	SaveFileProps := {
		## The name the panel proposes; the user may change it. A name
		## holding `/` or `:` is `InvalidName`.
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

The shape follows Windows' `Files.save_file`, with these changes.

- The contents are the first argument and the options a props record, as the style guide asks. Windows puts the payload in the props.
- `Copy(file)` is Windows' `File(file)`, named as roc-signals names it.
- There is no `default_extension`. `NSSavePanel` takes the extension from the first allowed type.
- `Saved` carries the saved file as a handle where Windows carries `{ name, bytes_written }`. The handle gives both, and the app can keep it to bookmark the file or save back to it later.
- There is no `NotAllowed`. Windows refuses a save that does not come from a user's action. On macOS the save panel is the user's action.
- `Canceled` is spelled as `PickFilesResult` spells it. Windows has `Cancelled` here and `Canceled` there.
- There is no second call with no result. Windows keeps `File.download` beside `Files.save_file`; here `File.save` goes.

Every `Engine.command(File.save(file, {}))` becomes a `save_file` of `Copy(file)` at the same site. An app that does not care how the save ended keeps the reaction it has today, `Engine.ignore({})`:

```roc
Engine.watch_changes(
	cells.save.signal(),
	|s| match s {
		Save(file, _) => [Files.save_file(Copy(file), { suggested_name: "Copy of ${file.name()}" })]
		NotYet => []
	},
	Engine.ignore({}),
)
```

`suggested_name` has no default. `File.save`'s `name` defaulted to the file's own name (`[Same, Named(Str)] ?? Same`), and `Bytes` and `Text` have no file to take one from, so a save that keeps the file's name writes `suggested_name: file.name()`.

## Host work

`save_file` is a service request with Windows' kind 65. Roc checks the name and the 64 MiB bound before the request is sent and answers `InvalidName` or `TooLarge` without the host.

On the main thread, after the batch is applied, the host reserves one handle slot and answers `TooManyHandles` if there is none. It then shows an `NSSavePanel` as a sheet with `nameFieldStringValue` and `allowedContentTypes`, queued behind any other panel. The panel itself asks before replacing an existing file, as it does today.

When the user confirms, the write runs on `Files.queue`. It goes to a temporary file in the destination's directory, is flushed with `fsync`, and is moved onto the chosen name with `rename`, which replaces the old file in one step. A failure removes the temporary file and leaves the destination as it was. `EACCES`, `EPERM` and `EROFS` answer `AccessDenied`; `ENOSPC` and `EDQUOT` answer `DiskFull`; anything else answers `Unavailable`. A `Copy` reads its source a chunk at a time (`Files.chunks`), so it is not bounded by the 256 MiB read ceiling, and a source that fails its check answers `Unreadable`.

The result hops to the main thread, where the host opens the saved file, mints its handle into the reserved slot and answers `Saved`. `CANCEL` closes a panel that is still open and stops a write at its next chunk.

`host/interfaces.json` gains `rename` and `fsync` in libSystem.

`File.save` and everything that serves it go in this change.

- In the platform: the `save` command in the file module that the engine upgrade ports, its command kind, and its row in the service table. "Put the file picker, drop zone and Save behind Grants.files" gives that row the authority `files` with a fatal stop; `save_file`'s row answers `NotGranted` instead. The comment on `Command` names only a port command's `send` (`platform/Engine.roc:665` names `File.save` today).
- In the host: `save`, `nextSave` and `write` (`host/Files.swift:363-403`) and the copy straight onto the destination (`host/Files.swift:544-552`). The lines they print on stderr go too, since the answer carries the outcome.
- `ROC_SAVE_DIR` (`host/Files.swift:376-379`, `docs/apps.adoc:1056`). It gave a driven run's save somewhere to write, and the spec steps below do that now.
- In the apps: Music's `Export.saving` (`examples/starter/src/Export.roc:69`) saves the file its worker job built with `Copy(file)` and reads the answer. The job stays: it is the scaffold's one worker until "Let a worker job read a sound file's decoded samples" replaces it with the waveform scan and moves the export to `Text(…)`. The fixture `tests/apps/files` (today `examples/file-inspector/src/main.roc:191`) saves `Copy(f)` under "Copy of …" and shows the answer. The fixture `tests/apps/workers` (today `examples/workers/src/main.roc:357`) saves `Copy(f)` of the report its job built and ignores the answer.
- In the scaffold: `cli/Bundle.roc` is regenerated from `examples/starter`, so `init` writes no `File.save`.
- In the grants fixture: the app under `tests/apps/grants/stops/` that issues `File.save` with `Grants.none` goes. A spec of `tests/apps/grants` asks `save_file` without the grant and expects `NotGranted`.

A sandboxed app needs `com.apple.security.files.user-selected.read-write`, the entitlement "Let an app opt in to the App Sandbox" writes for `Grants.files`. The save panel's grant covers the chosen file and not the directory around it, so the temporary file cannot sit beside the destination; that issue moves it to the directory the system gives for replacing the item.

## Modelling

Quint. This issue extends `models/file_panels.qnt` with a save, which has a write after its panel and a handle at its end.

- State added: `reserved` (handle slots held for saves in flight), `writing` (saves whose panel was confirmed), and for each destination its content and any temporary file beside it.
- Actions added: `askSave`, `reserveSlot`, `userConfirm`, `writePosted`, `writeFinish`, `writeFail`, `mintSaved`, `engineCancel` reaching a save that is writing, and for other programs `envEditSource` (the source of a `Copy` is edited in place), `envRemoveSource` (its volume goes) and `envDestination` (the destination's directory stops taking writes: denied, full or failing).
- Invariants added: `invReservationBalanced` (every reserved slot ends minted into or released); `invFailureLeavesDestination` (unless the answer is `Saved`, the destination holds what it held before); `invNoTemporaryLeft` (no temporary file outlives its save); and the earlier `invNoAnswerAfterCancel` now covers a cancel during the write.
- Witness runs to keep: `saveCancelDuringWriteTest`, `saveNoSlotTest`, `saveOverExistingFailsCleanTest`, and the pair `sourceChangesDuringCopyTest` (with `envEditSource` written out) and `sourceFoundChangedTest` (the finding alone), which end in the same state.
- `host/tests/FilePanelsModelTests.swift` gains the new actions in its replay, restates these witness runs and extends its walk, writing into a temporary directory.

From this issue the model is validated from captures, because the write runs on the file queue (`host/Files.swift:219`). `askSave`, `reserveSlot`, `showNext`, `userConfirm`, `userCancel`, `engineCancel` and `mintSaved` are recorded on the main thread. The file queue records `writePosted(save, found)` before it hops, and the main thread records `writeFinish` or `writeFail` when the hop runs; that pair is the crossing. The file queue may wait for the recorder, so nothing is handed off through a ring.

No capture holds an `env` action. `writePosted` is the action that looks, and its finding is one of `Written`, `SourceStampDiffers`, `SourceGone`, `Denied`, `DiskFull`, `Failed` and `Canceled`. The model's `writePosted` takes the finding as a parameter, brings the source and the destination's directory into agreement with it through one pure function, and then takes the host's step. `Canceled` is no other program's doing: it is enabled only after `engineCancel`. The host records a finer finding than the answer in one place: `SourceStampDiffers` and `SourceGone` both answer `Unreadable`. `Failed` is every other error and answers `Unavailable`. The model takes the handle limit and the queue's length as constants and defines `restore` and `matches`. Captures come from the export specs of Music (`examples/starter`), the report spec of Checksum (`examples/checksum`) and the specs of `tests/apps/files`.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `save-file-wire`. `save_file` refuses a name as `InvalidName` exactly when it is empty or holds `/`, `:` or a NUL, and refuses contents as `TooLarge` exactly when they pass 64 MiB (the check is given a length, so the suite needs no large input). Every request that is sent reads back to the same contents, name and types. The answer's decoder is total.
- `tests/star/files/perf.roc`, workload `save request`: building the request for `Bytes` of 64 KiB to 16 MiB is `Linear`, which catches a copy made per append.

## Tests

A spec run never opens the panel. A pending save is a held effect, and these steps answer it:

- `(save-file-at "name")` writes into the run's save directory and answers `Saved`. The run makes that directory and removes it when it ends.
- `(cancel-save-file)` answers `Canceled`.
- `(fail-save-file disk-full)` or `access-denied` answers that error and writes nothing.
- `(expect-saved-text "name" "text")` compares a file in the save directory with text.

Every spec that presses a save answers it with one of these steps: today's `ember` spec of Music presses Export… and the save is skipped (`examples/starter/tests/specs/ember.scm:14-17`). Music's specs cover an export that is saved, cancelled and failed, with the sentence the editor shows for each. Checksum's `report` spec compares the saved text. A save of each kind of contents and a save with no free handle are specs of the fixture `tests/apps/files`.

## Documentation

`docs/files.adoc`, "Work with files and folders", is the how-to chapter.

- `docs/ui.adoc`, "Effects", the Files entry (reference): `Files.save_file` in place of `File.save` (`docs/ui.adoc:647-649`), what each `SaveError` means, the 64 MiB bound on `Bytes` and `Text`, and that a failed save leaves the old file as it was.
- `docs/files.adoc`, "Save a file and tell the user what happened" (how-to): choosing between `Bytes`, `Text` and `Copy`, and a sentence for each error, taken from Music's export.
- `docs/specs.adoc` (reference): the four spec steps. `docs/tool.adoc`, "Environment variables": `ROC_SAVE_DIR` leaves the table of variables (`docs/apps.adoc:1056` today). `docs/first-app.adoc`: the sentence on what acts on a `File` names `Files.save_file` (`docs/apps.adoc:333` today).
- `docs/architecture-services.adoc`, "Files" (explanation): the Saves entry (`docs/architecture.adoc:879-882`) is rewritten for the request: the reserved slot, the temporary file and the rename, with a Mermaid sequence diagram of the panel, the write on the file queue and the handle minted on the main thread.
- Release notes: "`Files.save_file` saves bytes, text or a file through the save panel and reports the saved file, a cancel or the reason it failed. A failed save no longer leaves a partial file. `File.save` and `ROC_SAVE_DIR` are removed: save with `Files.save_file(Copy(file), …)`, and answer a spec's save with `(save-file-at …)`."

## Examples

Music (`examples/starter`) and Checksum (`examples/checksum`).

Music's preset editor exports through `Files.save_file` and says "Exported Ember Tunnel.json" or why it could not, where today a failed export is silent (`examples/starter/src/Export.roc:60-72`). It saves the file its worker job built with `Copy(file)`. A page can now save text itself with `Text(…)`, but the export job is the scaffold's one worker, so it stays until "Let a worker job read a sound file's decoded samples" gives Music its waveform scan and removes it in the same change. The app `init` writes has a worker at every step. The reaction matches every `SaveError` to a sentence a listener can act on, and its comments say which errors an app should word differently and which it can group. `cli/Bundle.roc` is regenerated.

Checksum's Save Report… writes the verification results as text a user can attach to a ticket, and its status line names the saved file. Its code shows the short form: `Text(…)`, one name, two outcomes worth a sentence.

## References

- Windows: `platform/Files.roc` (`save_file`), `platform/FilesInternal.roc` (`SaveFileProps`, `SavePayload`, `SaveResult`, `SaveError`, `save_file_kind = 65`), `docs/ui.adoc` ("File pickers and drops", the Save As paragraph), `docs/architecture.adoc` ("Local storage and Save As"), `docs/security.adoc` ("Save As destinations"), `(save-file-at …)` in `examples/database-browser/tests/specs/browser.scm`.
- roc-signals `design.md`, "Entry selection and replacement" (`File.save_as`, `File.Contents`).
- https://developer.apple.com/documentation/appkit/nssavepanel
- https://developer.apple.com/documentation/appkit/nssavepanel/allowedcontenttypes
- https://developer.apple.com/documentation/foundation/filemanager/replaceitemat(_:withitemat:backupitemname:options:)
- https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.files.user-selected.read-write
- `man 2 rename`, `man 2 fsync`.
