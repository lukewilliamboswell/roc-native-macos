---
title: Copy text, HTML, images and files to the pasteboard
area: desktop
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Add Grants and refuse services an app did not declare", "Check pure Roc with roc-star correctness and performance suites", "Record the platform's wire numbers in one chapter of the manual", "Hold files by descriptor and raise the handle cap to 4096", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/elements/EditCommandKind.swift, platform/Clipboard.roc, platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, host/app/Grants.swift, host/effects/Pasteboard.swift, host/effects/Effects.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/grants.adoc, docs/search-config.tsv, tests/star/clipboard/, docs/desktop.adoc, docs/index.adoc, examples/checksum, examples/todos, tests/apps/files]
---

An app can put text, HTML, a PNG image, or files on the general pasteboard from any effect plan, as Checksum's Copy SHA-256 button does. Today the platform has no clipboard module (`platform/main.roc` exposes `Audio`, `Engine`, `Files`, `Layout`, `Ui`, `Wire`, and `Worker`), and the host reads a pasteboard only for file URLs during drag-and-drop (`host/effects/Files.swift`, `DropZoneView.filePaths`). Unknown service kinds call `fatal` (`host/effects/Effects.swift`).

## Proposed API

```roc
## Copy to the general pasteboard. Requires `Grants.clipboard`.
Clipboard := [].{

	## Why a copy did not happen. `Unavailable` means the pasteboard
	## refused the write; `Refused` means the engine's in-flight bound
	## turned the request away.
	CopyError : [NotGranted, TooLarge, Unavailable, Refused]

	## Why copying a PNG image did not happen. `InvalidImage` means that the
	## file is not a PNG image, and `FileGone` that it can't be read.
	CopyPngError : [NotGranted, TooLarge, InvalidImage, FileGone, Unavailable, Refused]

	## Why copying files did not happen.
	CopyFilesError : [NotGranted, NoFiles, TooManyFiles, NotWholeFile, FileGone, Unavailable, Refused]

	## Replace the pasteboard's contents with plain text, at most 1 MiB
	## (1,048,576 UTF-8 bytes).
	copy_text : Str -> Engine.Ask({}, CopyError)

	## One item with an HTML and a plain-text form, each at most 1 MiB,
	## so a rich editor pastes the first and a terminal the second.
	copy_html : { html : Str, text : Str } -> Engine.Ask({}, CopyError)

	## A PNG image from a file, such as one a worker job built, at most
	## 32 MiB (33,554,432 bytes), also offered as TIFF for older apps.
	copy_png : Engine.File -> Engine.Ask({}, CopyPngError)

	## Up to 256 files, which Finder pastes as copies. Passing an empty
	## list answers `NoFiles`; a slice of a file answers `NotWholeFile`;
	## a missing or unlinked file answers `FileGone`.
	copy_files : List(Engine.File) -> Engine.Ask({}, CopyFilesError)
}
```

In `platform/Grants.roc`:

```roc
	## Allow writing text, HTML, images, and files to the general pasteboard.
	clipboard : Grant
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

The module keeps Windows' name with three deliberate differences. First, Windows refuses writes outside a button press (`NotAllowed`) and needs `Ui.copy_button`; `NSPasteboard` has no press requirement for writes, so there is no `NotAllowed` and no `copy_button`, and an ordinary `Ui.button` with an effect plan suffices. Second, the functions are verbs (`copy_text`, where Windows uses `Clipboard.text` beside `copy_png_bytes`) so effects follow verb naming, and `copy_png` takes a file, because the page must not hold or encode the bytes of a picture. Third, `copy_files` is macOS-specific because file URLs on the pasteboard are how macOS apps hand files to Finder; `copy_canvas` is left out until view export lands in "Print a mounted view and export it as PDF".

An app answers Edit > Copy and Cut outside text with it: `Ui.EditCommand` gets `Copy` and `Cut`, and the handler posts to a cell that runs `copy_text`. `EditAnswers` (`host/elements/EditCommandKind.swift`) gets the two actions. A focused text keeps both, also when it has no selection. With Cut the rows leave only after `copy_text` has answered `Ok`, so a refused copy loses nothing.

## Host work

A new `@MainActor` `PasteboardService` (`host/effects/Pasteboard.swift`) registers in `ServiceTable` (`host/effects/Effects.swift`) with `Authority.grant(.clipboard, denied: .answer([253]))` (`253` is `NotGranted` in `docs/wire-numbers.adoc`).

Each request encodes as `SERVICE_FX` (`32`):

| Function | `kind` (`UInt16`) | Wire body |
|---|---|---|
| `copy_text` | `19` | `text:str html_flag:0` (Web vocab) |
| `copy_html` | `19` | `text:str html_flag:1 html:str` (Web vocab) |
| `copy_png` | `64` | `mode:1 start:u64 len:u64`; one file token in `nhandles` |
| `copy_files` | `261` | empty body; file tokens in `nhandles` |

Answers use the 12-byte envelope (`terminal = 1`) via `Host.answer`: tag `265` (`Copied`, empty body) or tag `266` (`CopyError(reason:u8)`: `1` `Unavailable`, `2` `InvalidImage`, `3` `FileGone`, `4` `TooLarge`).

Bounds are checked in pure Roc before building a request (refusing locally with `TooLarge`, `NoFiles`, `TooManyFiles`, `NotWholeFile`, or `TooLarge` by the file's size) and checked again on the host (calling `fatal` if a malformed frame violates wire invariants or passes an unknown token):

- `copy_text`: `<= 1_048_576` UTF-8 bytes;
- `copy_html`: `html <= 1_048_576` bytes and `text <= 1_048_576` bytes;
- `copy_png`: a file of at most `33_554_432` bytes. The host checks the 8-byte PNG signature (`InvalidImage`) where it reads the file;
- `copy_files`: `1..256` whole `Engine.File` handles.

To preserve `CANCEL` semantics inside the same batch without mutating the pasteboard early, `PasteboardService` tracks an in-flight `Requests` token for each accepted request and schedules a `Task { @MainActor in ... }` via `Host.post`. For `copy_files` and `copy_png`, file tokens resolve to `FileEntry` values during request decoding (before `drainReleased` drops released slots), and `Files.queue` asks for their current paths together (`FileGone` if one is unlinked or missing), then hops back once. For `copy_png`, that queue reads the file and makes the TIFF with `NSBitmapImageRep(data:)` before the hop, so the main thread only gives the finished bytes to `NSPasteboard`; if `Requests` was cancelled or reloaded before the hop completes, the write is skipped and nothing touches `NSPasteboard`.

When not cancelled, the `@MainActor` write calls `NSPasteboard.general.clearContents()` and then writes:

- `copy_text`: `NSPasteboard.general.setString(text, forType: .string)`.
- `copy_html` and `copy_png` (multi-representation writes): create a single `NSPasteboardItem`, attach all representations on that item (`item.setString(html, forType: .html)` and `item.setString(text, forType: .string)` for `copy_html`; `item.setData(png, forType: .png)` and `item.setData(tiff, forType: .tiff)` for `copy_png`), and commit with `NSPasteboard.general.writeObjects([item])`. Calling `setString`/`setData` sequentially on `NSPasteboard.general` without `NSPasteboardItem` drops the second representation.
- `copy_files`: `NSPasteboard.general.writeObjects(urls)` with `[NSURL(fileURLWithPath:)]`.

A `false` from `NSPasteboard` answers `Unavailable`. After each successful write, the host stores `NSPasteboard.general.changeCount` in `PasteboardService.lastOwnCount`, which "Read the pasteboard and watch it for changes" uses to tell the app's own writes from external ones.

`host/interfaces.json` adds under AppKit: `NSPasteboard`, `NSPasteboardItem` (`_OBJC_CLASS_$_NSPasteboardItem`), `NSPasteboardTypeString`, `NSPasteboardTypeHTML`, `NSPasteboardTypePNG`, and `NSPasteboardTypeTIFF` (with their `developer.apple.com` AppKit documentation pages as evidence). `NSPasteboardTypeFileURL` and `NSBitmapImageRep` are already in the catalog. No new library is added, no `Info.plist` key changes, and no entitlement or permission prompt is needed under the hardened runtime.

## Modelling

Quint: none of its own. A copy is one tracked request and one answer, governed by `models/service_requests.qnt` (cancel-vs-delivery, `Requests` ID reuse, teardown). `PasteboardService.lastOwnCount` is covered by `models/pasteboard_watch.qnt` in "Read the pasteboard and watch it for changes".

roc-star: a new family `tests/star/clipboard/` over `Clipboard`.

`correctness.roc` checks these properties:

- Each request encoder outputs bytes that a decoder in the suite reads back to the exact text, HTML/text pair, or file count.
- `copy_text` > 1 MiB, `copy_html` with either field > 1 MiB, `copy_png` of a file over 32 MiB, and `copy_files` with `[]` or `> 256` files refuse locally with the matching error tag and emit no request. Inputs at the exact boundary build a request.
- Every answer decoder is total over arbitrary byte lists and never crashes.

`perf.roc` has two workloads with `max_growth: Linear`: `copy_text` over doubling sizes from 1 KiB to 1 MiB, and `copy_files` over 1 to 256 files. Quadratic buffer copying on file lists fails the second.

## Tests

In a spec (`host/driver/Simulated.swift` / `Spec.swift`), the host uses a private pasteboard (`NSPasteboard.withUniqueName()`) so spec runs never alter the user's clipboard while exercising real `NSPasteboard` calls. New spec expectations and steps:

- `(expect-clipboard "text")` holds when the pasteboard's plain text matches verbatim;
- `(expect-clipboard-types text html png files)` holds when it offers exactly those formats;
- `(clipboard-busy)` forces the next pasteboard write to answer `Unavailable`.

Checksum (`examples/checksum`) has a spec that copies a digest and asserts `(expect-clipboard "...")`. `tests/apps/files` adds a pasteboard screen exercising `copy_html`, `copy_png`, `copy_files`, invalid PNG refusal, empty/gone file handling, and `(clipboard-busy)`. `expect`s in `platform/Clipboard.roc` verify wire encoding, boundary sizes, and answer decoding.

## Documentation

The first desktop plan to land creates `docs/desktop.adoc` ("Work with the desktop") and registers it in `docs/index.adoc` and `docs/search-config.tsv`.

- `docs/desktop.adoc`, "Copy to the pasteboard" (how-to): add a Copy button in three steps (button, effect plan, status feedback) using Checksum's Copy SHA-256, verified with `expect-clipboard`.
- `docs/services.adoc`, "Clipboard" (reference), and `platform/Clipboard.roc` doc comments: document all four functions, exact size/count limits (1 MiB text/HTML, 32 MiB PNG, 256 files), that writes replace the entire pasteboard, `Grants.clipboard` (`NotGranted`), and every error tag.
- `docs/ui.adoc` ("Effects") and `docs/grants.adoc` ("Select grants"): list `Clipboard` and `Grants.clipboard` with links to `docs/services.adoc`.
- `docs/specs.adoc`, "Expectations" and "Steps": document `expect-clipboard`, `expect-clipboard-types`, `clipboard-busy`, and the private spec pasteboard.
- `docs/architecture-services.adoc`, "Clipboard" (explanation): explain the private spec pasteboard, off-main-thread PNG re-encoding, cancellation check before write, and `lastOwnCount`.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` kinds `19`, `64`, `261` and answer tags `265`, `266`.

Release notes: "New module `Clipboard`: copy text, HTML, PNG images, and files behind `Grants.clipboard`."

## Examples

- Checksum (`examples/checksum`): each verified file row adds Copy SHA-256, posting to a cell that runs `Clipboard.copy_text` via `Engine.on_post` and updates the row's status text. Comments mark where to swap in `copy_html` or `copy_files`.
- To-Do (`examples/todos`): Copy Link on a task copies `roc-todos://task/<id>` (added when both this plan and "Deliver the URLs and files macOS asks an app to open" are present).

HTML, PNG, and file copies are covered in `tests/apps/files`. Each modified example's `README.md` adds one line linking to the how-to.

## Decisions

- **Use verb names (`copy_text`, `copy_html`, `copy_png`, `copy_files`)**: Action effects in Roc follow verb naming (`gist1.md`), matching `copy_png_bytes` rather than noun-style `Clipboard.text`.
- **Write multi-representation payloads through one `NSPasteboardItem`**: Attach both representations (`html`+`string` or `png`+`tiff`) to one `NSPasteboardItem` and write via `NSPasteboard.general.writeObjects([item])`, because sequential `setString`/`setData` calls directly on `NSPasteboard` drop the second representation.
- **Keep `Grants.clipboard` despite macOS requiring no write prompt**: Requiring `Grants.clipboard` keeps capability declarations explicit in `grants` and consistent across macOS and Windows.

## Performance

- **What can grow:** Bytes of text, HTML and PNG, and the number of files. The cost of a copy follows the payload copied and nothing else on the page.
- **Record:** Checksum's copy spec, and a copy scenario in `bench/app` with text of 1 KiB, 64 KiB and 1 MiB, a PNG at three sizes and 1, 16 and 256 files. The roc-star `tests/star/clipboard` workloads keep linear growth.
- **Expected cost:** 1 turn to ask and 1 to answer, 1 `effects` row for each copy and nothing while idle. Allocation calls stay the same at every size of text, and allocated bytes grow with it. A PNG costs the page the same at every size. Reading and conversion are off the main thread, and the main thread only writes the pasteboard.
- **Look for:** The payload copied several times on its way (encoder, command buffer, host buffer, `String`), one allocation for each byte chunk or file, a `stat` on the main thread, and TIFF made there.
- **Queries:** `turns`, `allocations`, `effects` and `slow_ticks`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Clipboard.roc` and `platform/Grants.roc` expose `copy_text`, `copy_html`, `copy_png`, `copy_files`, and `Grants.clipboard`, enforcing all size/count/whole-file bounds locally before sending `SERVICE_FX` kinds `19`, `64`, and `261`.
- [ ] `host/effects/Pasteboard.swift` registers `PasteboardService` with `Authority.grant(.clipboard, denied: .answer([253]))`, tracks `Requests` cancellation before touching `NSPasteboard`, writes multi-representation payloads (`copy_html`, `copy_png`) through a single `NSPasteboardItem` via `writeObjects([item])`, reads files, converts PNG and asks for paths off `@MainActor`, updates `lastOwnCount`, and answers via `Host.answer` tags `265`/`266`.
- [ ] `host/interfaces.json` adds `NSPasteboard`, `NSPasteboardItem` (`_OBJC_CLASS_$_NSPasteboardItem`), and the four AppKit pasteboard type constants with Apple doc provenance; `blueprint run build -- host --reproduce` passes.
- [ ] `platform/Clipboard.roc` `expect`s, `tests/star/clipboard/{correctness,perf}.roc` (`max_growth: Linear`), Checksum's copy spec, and `tests/apps/files` pasteboard specs (`expect-clipboard`, `expect-clipboard-types`, `clipboard-busy`, `NotGranted`) pass.
- [ ] `docs/desktop.adoc`, `docs/services.adoc`, `docs/ui.adoc`, `docs/grants.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, `docs/wire-numbers.adoc`, `docs/search-config.tsv`, and `docs/index.adoc` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] `Ui.edit_command` answers `Copy` and `Cut`. A spec copies and cuts selected rows with Command-C and Command-X, and one shows that a cut whose copy failed keeps its rows. A focused text keeps both commands.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/Clipboard.roc`, `roc-native-windows/host/src/clipboard/mod.rs`, `roc-native-windows/docs/apps.adoc` ("Copy text from an app action"), `roc-native-windows/docs/spec-runner.adoc` (`expect-clipboard`, `clipboard-busy`).
- roc-signals `design.md`: "Web service request kinds" (kind 19).
- https://developer.apple.com/documentation/appkit/nspasteboard
- https://developer.apple.com/documentation/appkit/nspasteboard/pasteboardtype
