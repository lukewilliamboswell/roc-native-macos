---
title: Read the pasteboard and watch it for changes
area: desktop
kind: feature
size: M
depends_on: ["Copy text, HTML, images and files to the pasteboard", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Record the platform's wire numbers in one chapter of the manual"]
needs_roc_signals_release: no
touches: [platform/Clipboard.roc, host/Pasteboard.swift, host/Files.swift, host/Simulated.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture.adoc, models/pasteboard_watch.qnt, host/tests/, tests/star/clipboard/, docs/desktop.adoc, docs/index.adoc, docs/architecture-services.adoc, examples/checksum, tests/apps/files]
---

An app can read text, an image or files from the general pasteboard, and follow what kinds of content arrive on it, which is what a "Paste image" button needs, or an app that offers to use what the user just copied. Today the host reads a pasteboard only for a drag (`host/Files.swift:458`), and the manual lists pasted files as not built (`docs/ui.adoc:649`, `docs/architecture.adoc:884`).

This is the app reading the pasteboard on its own initiative. Command-V in a text field is AppKit's, and a Paste menu command belongs with the Edit menu.

## Proposed API

Added to `Clipboard`. Every function requires `Grants.clipboard_read`.

```roc
	## A kind of content the pasteboard offers.
	Format : [PlainText, Html, Image, Files, Other(Str)]

	## One change of the pasteboard: the system's change count, the
	## kinds of content now on it, and whether this app's own copy put
	## it there. It carries no content.
	Change : { count : U64, formats : List(Format), written_by : [ThisApp, AnotherApp] }

	## `Denied` means the user has turned pasteboard access off for this
	## app in System Settings, or declined the system's alert. `Empty`
	## means the pasteboard holds nothing of the kind asked for.
	ReadError : [NotGranted, Denied, Empty, TooLarge, Refused]

	## The pasteboard's plain text, at most 1 MiB.
	read_text : () -> Engine.Ask(Str, ReadError)

	## The pasteboard's image as a PNG file, at most 32 MiB encoded.
	read_image : () -> Engine.Ask(Engine.File, [NotGranted, Denied, Empty, TooLarge, InvalidImage, Refused])

	## The files on the pasteboard, as handles. `refused` counts those
	## past the app's handle limit.
	read_files : () -> Engine.Ask(Engine.Received, ReadError)

	## Every change of the pasteboard while the site that asked is
	## mounted. Content marked concealed or transient by the app that
	## wrote it is never reported.
	watch_changes : () -> Engine.Ask(Change, [NotGranted, Refused])
```

```roc
Engine.watch(
	Engine.const({}),
	|_| [Clipboard.watch_changes()],
	Engine.react(|_, result| match result {
		Ok(change) => [cells.offers_image.set(change.formats.contains(Image))]
		Err(_) => []
	}),
)
```

The shape is Windows', with these changes.

`Summary` becomes `Change`, and its `sequence : U32` becomes `count : U64`, which is `NSPasteboard.changeCount`. `owner_app` becomes `written_by`. macOS does not say which app wrote the pasteboard, but the host knows its own writes, so a history app can skip its own copies. Windows' clipboard history does that by comparing the next text it sees with the text it copied (`History.suppress_next_text`).

`read_image` answers an `Engine.File` holding PNG where Windows answers a `Ui.Raster`. This platform has no raster type, and a file handle is how it already hands an app bytes it should not hold in the page.

`read_files` is new, for the same reason `copy_files` is.

`Denied` is new. macOS 15.4 added `NSPasteboard.accessBehavior`, which says whether the system asks the user, always allows or always denies this app's own reads of the general pasteboard. Apple's documentation describes the alert and the per-app setting; I could not confirm which macOS releases show the alert by default, so the host treats it as something that may or may not appear.

The functions take no arguments, as the style guide asks; Windows' take `{}`.

## Host work

All of it runs on the main thread in `host/Pasteboard.swift`.

A read first checks `accessBehavior`: `alwaysDeny` answers `Denied` without touching the pasteboard. Otherwise it reads `string(forType: .string)`, or the first of `.png` and `.tiff` re-encoded as PNG with `NSBitmapImageRep`, or `readObjects(forClasses: [NSURL.self])` filtered to file URLs. A read under `ask` may show the system's alert; if the read then returns nothing while `types` says the content is there, the answer is `Denied`. An image is written to a temporary file and minted as a file handle, as a worker's built file is (`host/Workers.swift:270`), and removed when the handle is released. Files go through the same entry and minting path a drop uses (`host/Files.swift:237-262`).

macOS has no notification for pasteboard changes, so `watch_changes` polls. While at least one subscription is open, a main-thread `Timer` compares `changeCount` every 250 ms and, when it moved, sends one `Change` built from `types` alone, which reads no content. `written_by` is `ThisApp` when the count equals the one the host recorded after its own last write, and `AnotherApp` otherwise. A subscription reports changes from the moment it opens: the first comparison is against the count at that moment. A change whose types include `org.nspasteboard.ConcealedType` or `org.nspasteboard.TransientType` is skipped; those are the markers password managers set, and they stand in for the privacy formats Windows' watcher honours. The timer stops when the last subscription is cancelled.

The comparison lives in a small value type, `PasteboardWatch`, that takes the count and the types as inputs and holds no AppKit object, so a host test can drive it.

The requests are service requests with Windows' kinds 262 to 264 and answer tags 268 to 271 where the payload is the same; `read_files` takes a new kind, and `Change` gains a byte for `written_by` where Windows writes the owner's name. All are recorded in the allocations chapter. An image or file answer carries its handles in the frame's handle list.

`host/interfaces.json` needs no new class beyond `NSPasteboard`. No new library.

Nothing is declared in the bundle. The user may be asked by the system's own pasteboard alert, which the app cannot word or suppress.

## Modelling

Quint: `models/pasteboard_watch.qnt` covers the watcher against writes, the app's own among them.

- State: `count`, the pasteboard's change count; `mark`, whether the latest write is plain or concealed; `ownCount`, the count after the host's last write; `seen`, the count the watcher last compared; `subs`, the open subscriptions; `timer`, running or stopped; `reports`, the changes sent.
- Actions, named as `PasteboardWatch`'s transitions are: `otherWrites(mark)`, `ownWrite`, `poll`, `subscribe`, `cancel` and `reload`.
- Invariants: the timer runs exactly when `subs` is above zero; reported counts strictly increase, so no change is sent twice; no report carries a concealed or transient change; a report says `ThisApp` only when its count is `ownCount`; a subscription never reports a change older than itself.
- Witness runs: `coalesceTest`, three writes between two polls give one report; `ownThenOtherTest`, the app's copy followed by another app's before the poll gives one report saying `AnotherApp`; `concealedThenPlainTest`; `lastCancelStopsTimerTest`.

The model takes the host's write and its reading of the count as one step. AppKit cannot promise that across processes, so another app's write landing between the two would be labelled `ThisApp`; the model states that assumption in a comment.

`host/tests/PasteboardWatchModelTests.swift` replays traces the model generates, restates the witness runs as cases of the same name, and runs a seeded walk, over a private pasteboard.

The model is replay only: every transition is on the main thread. The poll is a main-thread timer, the host's own writes run in a turn, and another app's write is an input the host sees only at its next poll, so real runs add no order the replay lacks.

roc-star: this issue extends `tests/star/clipboard/`. `correctness.roc` gains: a `Change` decodes from the bytes a writer in the suite produced, with an unknown type name surviving as `Other(name)`; the decoder answers a tag for any bytes. `perf.roc` gains the decoder over 1 to 64 formats with `max_growth: Linear`.

Checksum's use of the watcher is one pure decision, whether a change is worth reading, in its `logic/` package. `examples/checksum/tests/star/correctness.roc` gains: for any sequence of changes, a change written by `ThisApp` or one that offers no plain text is never read, and text that is not 64 hexadecimal digits after trimming never fills the Expected field. It adds no workload: the decision reads two fields of one record.

## Tests

Specs use the private pasteboard "Copy text, HTML, images and files to the pasteboard" adds, so reads and the watcher run their real code against it.

- `(set-clipboard "text")` and `(set-clipboard-files "path" …)` put content on it, as another app would. A watcher sees the change at once: in a spec the poll runs when a step changes the pasteboard and never on a timer.
- `(set-clipboard-concealed "text")` writes text with the concealed marker.
- `(clipboard-access denied)` makes reads answer `Denied`; `allowed` restores them.

The pasteboard screen of the fixture `tests/apps/files` has a spec that covers a read of each kind, `Empty`, `TooLarge` with a lowered bound, a concealed change that is not reported, the app's own copy reported as `ThisApp`, and the watcher stopping when its site is disposed (`expect-cancelled`).

A spec in Checksum sets a digest on the pasteboard and expects the offer to use it, then copies a row's digest with Copy SHA-256 and expects no offer.

## Documentation

`docs/desktop.adoc` is the "Work with the desktop" how-to chapter this area adds. The first of its issues to land creates it and includes it in `docs/index.adoc` at its row in the chapter map.

- `docs/desktop.adoc`, "Use what the user copied" (how-to): subscribe to changes, decide from `formats` and `written_by` whether to read, read, and offer the result, with Checksum's copied digest as the code. It says when a read can raise the system's pasteboard alert and how to keep reads to moments the user expects.
- `platform/Clipboard.roc`, doc comments (reference): that the watcher polls every 250 ms and coalesces writes between polls; that a `Change` carries no content; that concealed and transient content is skipped; what `written_by` means; `Denied`; the 1 MiB and 32 MiB bounds; and that an image arrives as a PNG file handle.
- `docs/ui.adoc`, "Events" (reference): the line that says pasted files are not built (`docs/ui.adoc:649`) points at `read_files`.
- `docs/specs.adoc`, "Steps" (reference): the four steps.
- `docs/architecture.adoc`, "Effects and threads" (explanation): the poll, the timer's lifetime and why a subscription never reports a change older than itself. The "not built" line of `docs/architecture-services.adoc`, "Files" (`docs/architecture.adoc:884` today) is corrected.
- `docs/wire-numbers.adoc`, "Service kinds" and "Service answer tags" (reference): 262 to 264, 268 to 271 and the new kind.

Release notes: "`Clipboard` reads text, images and files and watches for changes, behind `Grants.clipboard_read`."

## Examples

Checksum (`examples/checksum`) carries it. A person copies the SHA-256 from a download page and switches to Checksum, and the app offers "Use copied SHA-256" beside the Expected field, so the digest need not be pasted. The app watches the pasteboard while its window is mounted, reads only a change that offers plain text and that another app wrote, and offers the text only when it is a digest. Its own Copy SHA-256 never comes back as an offer, which is what `written_by` is for.

A reader learns the three steps from the code, with comments on each: watch for a `Change`, decide without reading, then read. The decision is a pure function in `logic/`, so it is tested without a pasteboard.

Image and file reads, a concealed change and a denied read ship with the fixture `tests/apps/files` and no example. Windows shows these calls in a clipboard history app; that app is not added here, because the nine examples are settled and a history's menu bar form has no home among them. Checksum's `README.md` gains one line that links to the how-to.

## Open questions

- The poll interval. I recommend 250 ms: a change count comparison is one message send, and a history app wants changes promptly.
- Whether a read under `ask` should be refused unless it comes from a user's action, to avoid the alert appearing unprompted. I recommend no rule in the host: the app decides when to read, and the system already asks.

## References

- Windows: `platform/Clipboard.roc` (`watch_changes`, `read_text`, `read_image`, `Summary`), `host/src/clipboard/read.rs`, `platform/Grants.roc` (`clipboard_read`).
- https://developer.apple.com/documentation/appkit/nspasteboard/changecount
- https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-swift.enum
- https://developer.apple.com/documentation/appkit/nspasteboard/readobjects(forclasses:options:)
- http://nspasteboard.org/ for the concealed and transient markers, a convention among Mac apps and not an Apple API.
