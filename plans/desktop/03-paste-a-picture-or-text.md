---
title: Paste a picture or text into the app
area: desktop
kind: feature
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/elements/EditCommandKind.swift, host/effects/Pasteboard.swift, host/effects/Files.swift, host/effects/TempFile.swift, host/driver/PasteboardScript.swift, cli/Spec.roc, scripts/src/Spec.roc, scripts/src/Repo.roc, host/tests/EditCommandTests.swift, host/tests/PasteboardTests.swift, tests/apps/files, examples/todos, bench/app, docs/ui.adoc, docs/files.adoc, docs/services.adoc, docs/specs.adoc, docs/captures.adoc, docs/architecture-services.adoc, docs/examples.adoc, docs/search-config.tsv]
---

A person takes a screenshot or copies a picture and presses Command-V, and the app gets the picture. A person cuts a task in To-Do and presses Command-V, and it comes back. Today `Ui.paste_files` takes only files, and `Ui.edit_command` answers Cut and Copy but not Paste, so what a person cuts comes back only with Undo.

This is two commits: pictures first, then text with To-Do.

## Who gets a paste

One order holds for every case, in the one place that decides it (`EditAnswers`):

1. Files go to `Ui.paste_files`, also while a text has the focus.
2. Plain text goes to the editable text with the focus, or else to `Ui.paste_text`.
3. Pictures go to `Ui.paste_files` with `pictures: Received`, also while a text has the focus, because a text can't take one.

Spreadsheets and word processors put a picture beside the text, so without step 2 a text would lose its paste. While an input method composes, everything stays with the text. Sheets, popovers, panes and alerts work as they do for files. The check that enables the menu item looks at the types and never at a picture's bytes.

## Pictures

```roc
PasteFilesProps(ctx) := { on_files : Engine.FilesHandler(ctx), pictures : [Ignored, Received] ?? Ignored }
```

A picture arrives in the `Received` of `on_files`, as a `File` named `Pasted picture.png` or `Pasted picture.jpg` with its media type. With `Ignored`, a lone picture leaves Paste dimmed and counts nowhere.

- **Every picture arrives or is counted.** Each item of the clipboard that has a picture gives one file, in order. Several formats of one item are one picture. One that fails counts in `refused`.
- **Format.** PNG and JPEG stay as they are. An item with only TIFF becomes a PNG.
- **When.** The host takes the bytes when the person pastes, because another copy can replace them. AppKit gives them on the main thread (see "Other threads"), so `pasteboard-read` counts them there. It converts and writes the files on the queue of the given files (`openGiven`), so two pastes and a drop keep their order.
- **Storage.** A temporary file that goes with its last handle, as a file that a job builds. So `Clipboard.copy_files`, `Workspace.open_file` and `Workspace.show_in_finder` answer `NotSaved`. Add pictures to the comments of `NotSaved` and `Received.refused`.
- **Limits.** The finished PNG or JPEG has the 32 MiB of `Clipboard.copy_png`. The TIFF has a limit in pixels, read from its header before it is decoded, because a TIFF of a 5K screen is about 59 MB and still a fair paste.

`tests/apps/files` takes pictures. An example does only if it gets simpler or clearly better by it.

## Text

```roc
PasteTextProps(ctx) := { on_text : Engine.HandlerOf(ctx, Try(Str, [TooLarge, Unavailable])) }
paste_text : PasteTextProps(ctx) -> Elem(ctx)
```

`on_text` gets the plain text when no editable text has the focus. The text has at most 1 MiB, as in `Clipboard.copy_text`. It is a `Str` and not a `File`, so a password that was copied is not written to disk, and a short paste needs no job. Rows of a spreadsheet are lines with tabs. Splitting many of them belongs in a worker job. `Ui.EditCommand` gets no `Paste`, because its handlers get no value.

**To-Do** adds a task for each line that isn't blank, after the selected one, and one Undo takes the whole paste back. A task that was cut comes back with its title only. The example and the manual say that its details aren't in the text.

**Privacy.** The capture stores the length of a paste and never its content, and neither does the failure message of a spec in a normal run, unless the spec itself names the text. A test holds that.

## Waiting for another app

An app can put a promise on the clipboard and make the data only when it is asked. The main thread then waits until it answers or the pasteboard gives up, and Apple documents no way to ask without waiting. The host asks once, only when a person pastes. An answer without data counts in `refused`, or is `Unavailable` for text, and never vanishes. The capture says how long the read took.

## Other threads

Apple documents nothing about `NSPasteboard` on other threads. A developer quotes Apple as saying that it isn't safe there, with crashes to show for it (see "References"). So every read stays on the main thread.

## Not built

- **Reads by the app itself**, such as a "Check copied text" button. Command-V does the job. The documented default for the general pasteboard is to ask the person about access that a program starts, while access that is "both user originated and paste related will always be allowed", also when the person has set the app to deny. Apple doesn't document which controls count as paste related, or what a refused read returns.
- **Watching the clipboard for changes.** macOS tells nobody, so it would be a timer that never stops. Only clipboard managers need it.

## Tests

`(copy-pictures "path" …)` puts pictures on the clipboard of the spec as another app would, and `(copy-other-text "text")` puts a text there.

- Specs in `tests/apps/files`: one PNG, one TIFF, two pictures, files with a picture, and text with a picture. A To-Do spec cuts a task, pastes it, pastes three lines and undoes once.
- Host tests, because AppKit's own Paste reads the person's clipboard: a text with the focus and text beside a picture, a picture over each limit, a picture that its app doesn't deliver, and another copy right after the paste.
- By hand: Command-V and *Edit > Paste* show no alert with `accessBehavior` at ask and at deny (macOS 15.4 and later), and what Safari, Chrome, Preview, Excel and the screenshot keys put on the clipboard.

## Performance

- **What can grow:** the bytes and the number of the pictures, and the length and the lines of the text.
- **Record:** `bench/app` with pictures at three sizes and texts of 1 KiB, 64 KiB and 1 MiB.
- **Expected cost:** one turn for each paste. The page's allocations are the same for every size of a picture. Conversion and writing are off the main thread.
- **Queries:** `turns`, `idle_work`, `allocations` and `slow_ticks`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] Command-V delivers one or several pictures to `Ui.paste_files`, or counts them, by the order above.
- [ ] Command-V in the list of To-Do adds a task for each line, and one Undo takes them back.
- [ ] `docs/ui.adoc` gives the order of a paste, and no longer says that an app can answer Paste only for files.
- [ ] Neither a capture nor a failure message holds a pasted text.
- [ ] The benches grow as "Performance" says.

## References

- https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-swift.enum
- https://developer.apple.com/documentation/appkit/nspasteboard/data(fortype:)
- https://developer.apple.com/documentation/updates/appkit ("macOS pasteboard privacy", June 2025)
- https://mjtsai.com/blog/2026/08/03/nspasteboard-crashes-when-handling-file-promises/
