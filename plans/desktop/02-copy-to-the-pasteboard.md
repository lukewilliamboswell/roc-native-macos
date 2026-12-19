---
title: Copy text, HTML, images and files to the pasteboard
area: desktop
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Add Grants and refuse services an app did not declare", "Check pure Roc with roc-star correctness and performance suites", "Record the platform's wire numbers in one chapter of the manual"]
needs_roc_signals_release: no
touches: [platform/Clipboard.roc, platform/main.roc, host/Pasteboard.swift, host/Effects.swift, host/Simulated.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture.adoc, tests/star/clipboard/, docs/desktop.adoc, docs/index.adoc, examples/checksum, examples/todos, tests/apps/files]
---

An app can put text, HTML, a PNG image or files on the general pasteboard from any effect plan, as Checksum's Copy SHA-256 button does. Today the platform has no clipboard module (`platform/main.roc:25` exposes `Audio`, `Engine`, `Files`, `Layout`, `Ui`, `Wire` and `Worker`), and the host's only use of a pasteboard is reading file URLs from a drag (`host/Files.swift:458`). An effect kind the host does not know is a fatal error (`host/Effects.swift:47-48`).

## Proposed API

```roc
## Copy to the general pasteboard. Requires `Grants.clipboard`.
Clipboard := [].{

	## Why a copy did not happen. `Unavailable` means the pasteboard
	## refused the write; `Refused` means the engine's in-flight bound
	## turned the request away.
	CopyError : [NotGranted, TooLarge, Unavailable, Refused]

	## Replace the pasteboard's contents with plain text, at most 1 MiB.
	copy_text : Str -> Engine.Ask({}, CopyError)

	## One item with an HTML and a plain-text form, so a rich editor
	## pastes the first and a terminal the second.
	copy_html : { html : Str, text : Str } -> Engine.Ask({}, CopyError)

	## A PNG image, at most 32 MiB, also offered as TIFF for older apps.
	## `InvalidImage` means the bytes did not decode.
	copy_png : List(U8) -> Engine.Ask({}, [NotGranted, TooLarge, InvalidImage, Unavailable, Refused])

	## The files themselves, which Finder pastes as copies. A slice of a
	## file is `NotWholeFile`, and a file that has gone is `FileGone`.
	copy_files : List(Engine.File) -> Engine.Ask({}, [NotGranted, NotWholeFile, FileGone, Unavailable, Refused])
}
```

```roc
Engine.on_post(
	cells.copy_requested.signal(),
	|digest| [Clipboard.copy_text(digest)],
	Engine.react(|_, result| match result {
		Ok({}) => [cells.status.set(Copied)]
		Err(problem) => [cells.status.set(CopyFailed(problem))]
	}),
)
```

The module keeps Windows' name. Three things differ.

Windows refuses a copy that is not inside a button press (`NotAllowed`) and so needs `Ui.copy_button`. `NSPasteboard` has no such rule for writes, so there is no `NotAllowed` and no `copy_button`: an ordinary `Ui.button` and an effect plan are enough.

The functions are verbs (`copy_text`, where Windows has `Clipboard.text` beside `copy_png_bytes`), as the style guide asks of anything that acts.

`copy_files` is new, because file URLs on the pasteboard are how macOS apps hand files to Finder. `copy_canvas` is left out: this platform has no canvas export yet, and "Print a mounted view and export it as PDF" is where a view first becomes bytes.

## Host work

A new `host/Pasteboard.swift` serves the requests on the main thread, where service requests are performed after their batch is applied. Each one calls `NSPasteboard.general.clearContents()` and then writes: `setString(_:forType:)` for `.string` and `.html`, `setData(_:forType:)` for `.png` plus a TIFF made with `NSBitmapImageRep`, and `writeObjects(_:)` with file URLs for files. A `false` from the pasteboard answers `Unavailable`. The answer is sent one task later through `Host.send`, so a `CANCEL` later in the same batch still wins, as with every other effect (`docs/architecture.adoc`, "Effects and threads").

Each function is a service request (`SERVICE_FX`) built by `Clipboard.roc`, ported from Windows' module of that name. Text and HTML use service kind 19 with the payload roc-signals' Web vocabulary defines for it (`text:str html:u8 [html:str]`), PNG uses Windows' kind 64 in its bytes mode, and files take a new kind whose files travel in the request's handle list. The kinds are recorded in the allocations chapter of "Record the platform's wire numbers in one chapter of the manual". The size bounds are checked in Roc before a request is built, and again in the host.

The host resolves each file's token to its `FileEntry` while the request is performed and writes the entry's path as a file URL. Once "Hold files by descriptor and raise the handle cap to 4096" lands, that is the file's current path, asked of its descriptor when the copy runs.

After each write the host records the pasteboard's `changeCount` in `Pasteboard.lastOwnCount`. Nothing reads it in this issue; the watcher of "Read the pasteboard and watch it for changes" uses it to tell the app's own copies from another app's.

`host/interfaces.json` gains, under AppKit, the class `NSPasteboard` and the type constants `NSPasteboardTypeString`, `NSPasteboardTypeHTML`, `NSPasteboardTypePNG` and `NSPasteboardTypeTIFF`. `NSPasteboardTypeFileURL` and `NSBitmapImageRep` are already there. No new library.

Nothing in the bundle changes and the user is asked nothing: writing the pasteboard needs no permission, and no entitlement under the hardened runtime.

## Modelling

Quint: none of its own. A copy is one request and one answer, and the host keeps nothing between two copies but `lastOwnCount`. That value matters only to the watcher, so `models/pasteboard_watch.qnt` in "Read the pasteboard and watch it for changes" covers it. The order of an answer against a cancel is the same for every service request, and `models/service_requests.qnt` in "Take roc-signals engine 0.10.0 and own the platform's services" covers it.

roc-star: a new family, `tests/star/clipboard/`, over the staged `Clipboard` module.

`correctness.roc` holds these properties:

- Each request's bytes, read by a decoder written in the suite, give back the text, the HTML, the PNG bytes or the file count that went in.
- Text over 1 MiB and a PNG over 32 MiB answer `TooLarge` as a local refusal, and no request is built. One byte under the bound builds one.
- The answer decoder answers a tag for any bytes and never crashes.

`perf.roc` has three workloads with `max_growth: Linear`: `copy_text` and `copy_png` over doubling sizes from 1 KiB to 1 MiB, and `copy_files` over 1 to 64 files. An encoder that copies its whole buffer for each file shows as worse than linear in the third.

## Tests

In a spec the host writes to a private pasteboard (`NSPasteboard.withUniqueName()`), so a run never touches the user's clipboard and still exercises the real write. New expectations read it back:

- `(expect-clipboard "text")` holds when the pasteboard's plain text is exactly that.
- `(expect-clipboard-types text html png files)` holds when it offers exactly those forms.
- `(clipboard-busy)` makes the next write answer `Unavailable`.

A spec in Checksum copies a digest and expects it. The other forms have no example that copies them, so the fixture app `tests/apps/files` gains a pasteboard screen with a button for each of HTML, PNG and files, and its specs expect each form and a copy under `clipboard-busy`. `expect`s in `Clipboard.roc` cover each request's bytes and each answer's decoding, as Windows' do.

## Documentation

A new chapter, `docs/desktop.adoc`, "Work with the desktop", is a how-to chapter: one section for each task an app does with macOS outside its window. The first issue of this area to land creates it and includes it in `docs/index.adoc` at its row in the chapter map. Exact facts stay in reference text, which each section links to: the modules' doc comments, published by "Publish a searchable API reference at /api/", and the spec grammar in `docs/specs.adoc`.

- `docs/desktop.adoc`, "Copy to the pasteboard" (how-to): add a Copy button in three steps, the button, the effect plan and the status line, with Checksum's Copy SHA-256 as the code, then check it with `expect-clipboard` in a spec. It ends with the walk a person takes: verify a download, copy its digest, paste it into a ticket.
- `platform/Clipboard.roc`, doc comments (reference): the four functions, the 1 MiB and 32 MiB bounds, that a copy replaces everything on the pasteboard, that it needs no press and no permission, and each error tag with its cause.
- `docs/ui.adoc`, "Effects" (reference): one line that links to the module.
- `docs/specs.adoc`, "Expectations" and "Steps" (reference): the two expectations and `clipboard-busy`, and that a spec's pasteboard is private.
- `docs/architecture.adoc`, "Effects and threads" (explanation): the private pasteboard in a spec and the recorded change count.
- `docs/wire-numbers.adoc`, "Service kinds" (reference): 19, 64 and the new kind for files.

Release notes: "New module `Clipboard`: copy text, HTML, PNG images and files, behind `Grants.clipboard`."

## Examples

Two apps carry it.

- Checksum (`examples/checksum`): each verified file's row gains Copy SHA-256, which replaces selecting 64 characters by hand. Its code shows the whole pattern in one place: a press posts to a cell, an `on_post` site sends `Clipboard.copy_text`, and the answer sets the row's "Copied" note or says why not. The comments say which line to change to copy something else.
- To-Do (`examples/todos`): Copy Link on a task copies `roc-todos://task/<id>`. It is added with whichever of this issue and "Deliver the URLs and files macOS asks an app to open" lands second, since the link opens nothing before that.

HTML, PNG and file copies ship with the fixture `tests/apps/files` and no example: no app among the nine has a reason to copy them yet. Each app's `README.md` gains a line in its feature list that links to the how-to.

## Open questions

- Verb names (`copy_text`) or Windows' names (`text`). I recommend verbs, and renaming on Windows when the modules are compared.
- Whether this needs a grant at all, since macOS asks the user nothing. I recommend keeping `Grants.clipboard` so an app's capabilities read the same on both platforms; the decision belongs to "Add Grants and refuse services an app did not declare".

## References

- Windows: `platform/Clipboard.roc`, `host/src/clipboard/mod.rs`, `docs/apps.adoc` ("Copy text from an app action"), `docs/spec-runner.adoc` (`expect-clipboard`, `clipboard-busy`).
- roc-signals: `design.md`, "Web service request kinds" (kind 19), `platform/Clipboard.roc`.
- https://developer.apple.com/documentation/appkit/nspasteboard
- https://developer.apple.com/documentation/appkit/nspasteboard/pasteboardtype
