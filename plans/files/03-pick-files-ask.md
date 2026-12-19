---
title: Open the files panel from a menu or shortcut with `Files.pick_files`
area: files
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Put the file picker, drop zone and Save behind Grants.files", "Add accepted file types and a selection mode to `Ui.file_button`", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, host/Files.swift, host/Effects.swift, host/Simulated.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/architecture-services.adoc, models/file_panels.qnt, host/tests/FilePanelsModelTests.swift, tests/star/files, models/README.md, examples/checksum, tests/apps/files, docs/files.adoc]
---

An app can open the files panel from any effect plan, such as a File > Open command or Command-O, and it learns when the user cancels. Today a panel opens only when a `Ui.file_button` is pressed (`host/Files.swift:412-432`), and a cancelled panel sends nothing (`host/Files.swift:429`), so an app cannot tell "still choosing" from "gave up".

## Proposed API

Added to `Files`:

```roc
	## What the files panel offers.
	PickFilesProps := {
		selection : [SingleFile, MultipleFiles] ?? SingleFile,
		types : List(FileType) ?? [],
	}

	## The user chose files, or closed the panel without choosing.
	PickFilesResult : [PickedFiles(Engine.Received), Canceled]

	## Open the files panel as a sheet on the window. `Unavailable` means
	## the host had no window to show it on. Requires `Grants.files`.
	pick_files : PickFilesProps -> Engine.Ask(PickFilesResult, [NotGranted, Unavailable, Refused])
```

```roc
Engine.on_post(
	cells.open_requested.signal(),
	|_| [Files.pick_files({ types: ["csv"] })],
	Engine.react(|_, answer| match answer {
		Ok(PickedFiles({ files, .. })) => [cells.imports.set(files)]
		Ok(Canceled) => []
		Err(_) => [cells.notice.set("The file panel could not open.")]
	}),
)
```

The names and the result are Windows'. `types` replaces Windows' `filters` for the reason the file button's issue gives. `Ui.file_button` stays: it is the control a person can see and press, and it needs no plan.

## Host work

`pick_files` is a service request with Windows' kind 59 and the payload `multiple:u8 n:u32 (type:str)*n`. It is performed on the main thread after its batch is applied, by the same function `pickFiles` uses once that takes its options as values.

The panel is an `NSOpenPanel` shown with `beginSheetModal(for:completionHandler:)`. Its completion runs on the main thread and the answer enters the engine as one turn. Chosen files become entries and handles exactly as a button's do (`deliverFiles`, `host/Files.swift:237`): the files that fit are minted and the rest are counted in `refused`. The handles travel in the answer's handle list. A cancelled panel answers `Canceled`.

A window shows one sheet at a time, so a second pick, or a pick while a save panel is up, waits its turn in the queue saves already use (`host/Files.swift:224-226`).

The request's policy is Windows' for pickers: disposing its site sends `CANCEL`, and the host then closes the panel with `cancel(_:)` and delivers nothing.

No new symbol is needed; `NSOpenPanel` is in the catalog.

A sandboxed app needs `com.apple.security.files.user-selected.read-write`, the entitlement "Let an app opt in to the App Sandbox" writes for `Grants.files`. Apple documents that the panel runs out of process and that choosing a file adds it to the app's sandbox, so nothing else changes.

## Modelling

Quint. This issue adds `models/file_panels.qnt`, the queue that lets a window show one panel at a time.

- State: `queue` (requests waiting for the window: a file button's press, a pick ask, a save), `shown` (the one panel up, or none), `pending` (asks not yet answered), `cancelled` (asks the engine cancelled), and `answers` (what each ask was told).
- Actions: `pressFileButton`, `askPick`, `queueSave`, `showNext`, `userChoose`, `userCancel`, `engineCancel` (of an ask that is queued or shown) and `closeWindow`.
- Invariants: `invSinglePanel` (at most one panel is shown); `invOneAnswerPerAsk`; `invNoAnswerAfterCancel`; `invQueueOrder` (panels are shown in the order they were asked for); `invIdleMeansEmpty` (no panel shown and no turn pending implies an empty queue, so no request is stranded).
- Witness runs to keep: `cancelWhileShownTest`, `cancelWhileQueuedTest`, `pickBehindSaveTest`, `closeWindowWithQueueTest`.
- `host/tests/FilePanelsModelTests.swift` replays the model's traces, restates the witness runs as cases of the same names and runs a seeded walk, with a stand-in for the panel so the test shows no window.

Replay only: every transition is on the main thread. A panel's completion handler runs there, and so does the queue. "Report a save's outcome with `Files.save_file`" adds a write on the file queue, and the model is validated from captures from that issue on.

The answer's handles are minted by `deliverFiles`, which `models/handle_table.qnt` covers.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `pick-files-wire`. The bytes `pick_files` sends read back to the same selection and types with the decoder the suite holds. The answer's decoder is total: for any bytes and any number of handles it answers a value or a contract error and never crashes, and `PickedFiles` holds exactly the handles the answer carried.
- `tests/star/files/perf.roc`, workload `pick answer`: decoding an answer of 64 to 4096 handles is `Linear`.

## Tests

A spec run never opens a panel. A pending pick is a held effect, as an HTTP request is (`host/Simulated.swift`), and two steps answer it:

- `(files "path" …)` answers the one pending pick when no file button is its target. With a pending pick and a file button both present, the step names which with a locator.
- `(cancel-pick)` answers it `Canceled`.

`(expect-pending-effects N)` counts a pending pick. Checksum's specs cover a pick from Command-O and a cancel that leaves the list as it was. A pick whose site is disposed while it waits is a spec of the fixture `tests/apps/files`.

## Documentation

`docs/files.adoc`, "Work with files and folders", is the how-to chapter.

- `docs/ui.adoc`, "Effects", the Files entry (reference): `Files.pick_files`, its two results and three errors.
- `docs/files.adoc`, "Open files from a menu command or a shortcut" (how-to): the cell, the site and the reaction, taken from Checksum, with when to use a request and when `Ui.file_button`.
- `docs/specs.adoc`, the spec steps (reference): `files` answering a pending pick, and `cancel-pick`.
- `docs/architecture-services.adoc`, "Files" (explanation): the service kind and its payload, and the panel queue with its model.
- `models/README.md`: the new model's row.
- Release notes: "`Files.pick_files` opens the files panel from an effect plan and reports a cancel."

## Examples

Checksum (`examples/checksum`) gains Open… on Command-O with `Ui.shortcut`, which is how a Mac user expects to add files without reaching for the mouse. When the standard menus land it is the File menu's Open… item.

The new code is a cell the shortcut writes, a site that asks, and a reaction with three arms. Its comments say why a cancel changes nothing, why a failure to open the panel is shown and not ignored, and that the files arrive through the same function a drop uses, so a reader sees one path for every way files come in.

## Open questions

- Whether to offer the panel's `message` and `prompt` (the text above the browser and the title of its default button). I recommend leaving them out until an app asks: Windows has neither, and both can be added as defaulted fields.

## References

- Windows: `platform/Files.roc` (`pick_files`), `platform/FilesInternal.roc` (`PickFilesProps`, `PickFilesResult`, `pick_files_kind = 59`, `one_shot_policy`), `host/src/effects/pickers.rs`, `docs/spec-runner.adoc` (`files`).
- roc-signals `design.md`, "Entry selection and replacement" (`File.open`).
- https://developer.apple.com/documentation/appkit/nsopenpanel
- https://developer.apple.com/documentation/appkit/nssavepanel (`beginSheetModal(for:completionHandler:)`)
- https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
