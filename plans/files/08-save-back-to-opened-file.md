---
title: Save changes back to a file the user opened
area: files
kind: feature
size: M
depends_on: ["Hold files by descriptor and raise the handle cap to 4096", "Report a save's outcome with `Files.save_file`", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Files.roc, host/Files.swift, host/Effects.swift, host/Simulated.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, models/file_replace.qnt, host/tests/FileReplaceModelTests.swift, models/README.md, tests/star/files, docs/ui.adoc, docs/specs.adoc, docs/architecture-services.adoc, examples/starter, cli/Bundle.roc, tests/apps/files, docs/files.adoc]
---

An app can write a user's edits back to the file they opened, the way File > Save works in any Mac editor, and it is told when the file changed on disk since it was opened. Today the only write a page can ask for is a save panel (`host/Files.swift:372-392`), so an editor built on this platform makes its user confirm a name and a "Replace?" alert on every save. Windows has no equivalent either; this follows roc-signals 0.10, whose `File.save_target` and `SaveTarget.replace` do the same in a browser.

## Proposed API

Added to `Files`:

```roc
	ReplaceProps := {
		## What to write.
		contents : Contents,
		## What to do when the file is no longer the one this handle
		## holds, because it was edited or saved over since.
		on_conflict : [Refuse, Overwrite] ?? Refuse,
	}

	## `Changed` is the conflict `Refuse` found. `NotReplaceable` is a
	## handle with no file of its own to replace: a range of a file, a
	## job's output or a fetched file.
	ReplaceError : [NotGranted, Changed, NotReplaceable, TooLarge, Unreadable, AccessDenied, DiskFull, TooManyHandles, Unavailable, Refused]

	## Replace the file's content in one step and answer the file as
	## saved. The handle given keeps reading the old content; keep the new
	## one for the next save. Requires `Grants.files`.
	replace_file : Engine.File, ReplaceProps -> Engine.Ask(Engine.File, ReplaceError)
```

```roc
Engine.on_post(
	cells.saving.signal(),
	|{ file, text }| [Files.replace_file(file, { contents: Text(text) })],
	Engine.react(|_, answer| match answer {
		Ok(saved) => [cells.document.set(Opened(saved)), cells.dirty.set(Clean)]
		Err(Changed) => [cells.notice.set(ChangedOnDisk)]
		Err(_) => [cells.notice.set(SaveFailed)]
	}),
)
```

`Contents` is the type `Files.save_file` takes. roc-signals splits this in two, a `SaveTarget` asked for at open and a `replace` on it, because a browser must ask permission to write when the file is picked. macOS asks nothing more for a file the user chose, so one function on the `File` is enough.

## Host work

The request is a new service kind with the file's handle, the conflict byte and the contents. Roc refuses a range and contents over 64 MiB before sending. The host reserves a handle slot on the main thread and does the rest on `Files.queue`:

1. It takes the file's current path from the held descriptor with `fcntl(F_GETPATH)`, so a file the user moved is saved where it now is. An entry backed by a temporary file answers `NotReplaceable`.
2. For `Refuse` it checks two things: that `fstat` on the held descriptor still matches the stamp taken when the handle was made, which catches an edit in place, and that the file now at that path is the same file, which catches another app having saved over it. Either difference answers `Changed`.
3. It writes the contents to a temporary file in the directory `-[NSFileManager URLForDirectory:inDomain:appropriateForURL:create:error:]` gives for `NSItemReplacementDirectory`, which is on the destination's volume, and calls `fsync`.
4. It swaps the new file in with `-[NSFileManager replaceItemAtURL:withItemAtURL:backupItemName:options:resultingItemURL:error:]`. Apple documents this call as the one that replaces a file "in a manner that ensures no data loss". A plain `rename` is also atomic, but the new file would start with none of the original's creation date, tags or permissions. Apple's page is not clear on which of those `replaceItemAt` keeps by default, so the host's unit test checks them and the options are set from what it finds.
5. Steps 2 to 4 run inside `-[NSFileCoordinator coordinateWritingItemAtURL:options:error:byAccessor:]` with `NSFileCoordinatorWritingForReplacing`, so another app showing the file, or iCloud Drive syncing it, is told before and after.

The result hops to the main thread, where the host opens the saved file, mints its handle into the reserved slot and answers. A failure removes the temporary file and leaves the original as it was. `CANCEL` stops a write that has not reached step 4.

A moment remains between the check in step 2 and the swap in step 4 in which another program can save, and its save is then lost. Every Mac editor has the same gap; coordination closes it against apps that coordinate too.

`host/interfaces.json` gains `NSFileCoordinator` in Foundation, and `NSFileManager` if the folder writes have not added it.

A sandboxed app needs `com.apple.security.files.user-selected.read-write`, the entitlement "Let an app opt in to the App Sandbox" writes for `Grants.files`. That issue should confirm that a dropped file, and not only one chosen in a panel, is writable under it.

## Modelling

Quint. This issue adds `models/file_replace.qnt`, for a write that races other programs' saves.

- State: one file with its identity, content version and path; the handle's stamp; `replaces` in flight, each at `Bound`, `Checked` or `Written`, with the identity it expects; the temporary file; and the reserved handle slot.
- Actions: `replaceBind`, `replaceCheck`, `replaceWriteTemp`, `replaceSwap`, `replaceFail`, `replaceDeliver`, `replaceCancel`, and for other programs `envEditInPlace`, `envReplace` and `envRename`.
- Invariants: `invRefuseSeesEarlierChange` (with `Refuse`, a change made before `replaceCheck` always answers `Changed`); `invDenialLeavesTargetUntouched` (a refused or failed replace changes nothing); `invSavedHandleNamesNewContent`; `invOldHandleKeepsSnapshot` (the handle given still reads the old content after `Saved`); `invNoTemporaryLeft`.
- Witness runs to keep: `replaceAfterMoveSavesAtNewPathTest`, `overwriteReplacesChangedFileTest`, `cancelBeforeSwapLeavesOriginalTest`, and `changeBetweenCheckAndSwapTest`, which records the gap described above as a run the model is known to reach. For `replaceCheck` the pair `changedOnDiskRefusedTest` (with `envEditInPlace` written out) and `changeFoundAtCheckTest` (the finding alone) end in one state.
- `host/tests/FileReplaceModelTests.swift` replays the model's traces, restates the witness runs as cases of the same names and runs a seeded walk, over the replace code in a temporary directory. An `env` step in a trace is the driver rewriting, replacing or renaming the file before the next host call, and no call of its own.

The model is validated from captures, because the check, the write and the swap run on the file queue (`host/Files.swift:219`). `replaceBind` and `replaceCancel` are recorded on the main thread. `replaceCheck(replace, found)`, `replaceWriteTemp` and `replaceSwap` or `replaceFail(replace, found)` are recorded on the file queue as each takes effect, the last of them before the hop; `replaceDeliver` is recorded on the main thread when the hop runs and the answer is delivered or dropped. The file queue may wait for the recorder, so nothing is handed off through a ring. The model takes the handle limit as a constant and defines `restore` and `matches`. Captures come from the save-back specs of Music (`examples/starter`).

No capture holds an `env` action. Each action that looks records its finding, and the model's action takes the finding as a parameter and brings the file into agreement with it before taking the host's step.

- `replaceCheck` records `Same`, `StampDiffers` or `OtherFileAtPath`. `envEditInPlace` causes the second and `envReplace` the third. With `Refuse` both answer `Changed`, so the host records more than Roc is told. With `Overwrite` the host does not look, and no `replaceCheck` is recorded.
- `replaceFail` records the step that failed and `Denied`, `DiskFull` or `Failed`.
- `envRename` has no finding. The host asks `F_GETPATH` for the path and compares it with nothing, so it cannot tell a moved file from one that stayed, and the model merges them. The action stays for `replaceAfterMoveSavesAtNewPathTest`.
- A change between the check and the swap is a step the host never looks at. No capture can show it, and `changeBetweenCheckAndSwapTest` keeps it as a witness with the `env` step written out.

roc-star. The `files` family gains:

- `tests/star/files/correctness.roc`, target `replace-wire`. The request reads back to its conflict policy and contents. Contents over 64 MiB are refused as `TooLarge` and a range as `NotReplaceable`, and neither is sent. The answer's decoder is total.
- `tests/star/files/perf.roc`, workload `replace request`: building the request for `Text` of 64 KiB to 16 MiB is `Linear`.
- `examples/starter/tests/star/correctness.roc` gains a property over the editor's state in `logic/`: Save is offered exactly when the text differs from what was last saved or opened.

## Tests

Specs run the real replace against a scratch copy of a fixture (`:scratch`, from "Hold files by descriptor and raise the handle cap to 4096"), with no panel and no other app. `(expect-scratch-text "name" "text")` compares the file afterwards, and `(rewrite-scratch …)` plays the part of the other editor.

Music's specs cover a preset opened, edited and saved; a second save through the handle the first one answered; and a preset rewritten on disk, where the editor offers Overwrite and Reload and each does what it says. A save after `rename-scratch` and `NotReplaceable` for a file a job built are specs of the fixture `tests/apps/files`.

## Documentation

`docs/files.adoc`, "Work with files and folders", is the how-to chapter.

- `docs/ui.adoc`, "Effects", the Files entry (reference): `Files.replace_file`, the two conflict policies, what `Changed` means, that the answer is a new handle, and the 64 MiB bound.
- `docs/files.adoc`, "Save changes back to the file the user opened" (how-to): keeping the handle each save answers, and what to offer the user on `Changed`, taken from Music's preset editor.
- `docs/specs.adoc`, the spec steps (reference): `expect-scratch-text`.
- `docs/architecture-services.adoc`, "Files" (explanation): the five steps and the gap, with a Mermaid sequence diagram of the check and the swap against another program's save.
- `models/README.md`: the new model's row.
- Release notes: "`Files.replace_file` saves back to a file the user opened and reports `Changed` when it was edited on disk since."

## Examples

Music (`examples/starter`). Its preset editor gets Save. Today a preset arrives with Import… and leaves with Export… through a save panel each time (`examples/starter/src/Editor.roc:58-59`); with this, a preset opened from a file is saved back to it with Command-S, and the editor's title shows the file's name. When the file changed on disk, because the listener also has it open in a text editor, the editor says so and offers Overwrite and Reload. `cli/Bundle.roc` is regenerated.

The new code keeps the `File` each save answers in the editor's state and matches `Changed` apart from the other errors. Its comments say why the old handle is replaced after a save and what each button does to the conflict policy. Whether the editor has unsaved changes, and what Save does in each state, is pure logic in `logic/`. A reader of the app `init` writes learns how a document editor is built on this platform.

## Open questions

- Whether to coordinate the write. I recommend yes for this one operation: it is the only place the platform changes a file another app may have open. Reads stay uncoordinated; the held descriptor already gives them a snapshot or `Unreadable`.
- Whether a pick should say `access : [Read, ReadWrite]`, as roc-signals' `File.open` does. I recommend leaving it out: macOS needs no such statement outside the sandbox, and the security work can add it if the sandbox turns out to need one entitlement per kind of pick.

## References

- roc-signals `design.md`, "Entry selection and replacement" (`File.save_target`, `SaveTarget.replace`, `on_conflict : [Refuse, Overwrite]`, `Changed`); `platform/FileInternal.roc` (`ReplaceProps`, `WriteError`).
- Windows: no replace of a picked file; `docs/security.adoc`, "Save As destinations", for its checks at the destination.
- https://developer.apple.com/documentation/foundation/filemanager/replaceitemat(_:withitemat:backupitemname:options:)
- https://developer.apple.com/documentation/foundation/nsfilecoordinator
- https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.files.user-selected.read-write
- `man 2 fcntl` (`F_GETPATH`), `man 2 fsync`.
