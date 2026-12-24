---
title: Read the pasteboard and watch it for changes
area: desktop
kind: feature
size: M
depends_on: ["Copy text, HTML, images and files to the pasteboard", "Add Grants and refuse services an app did not declare", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Record the platform's wire numbers in one chapter of the manual"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/elements/EditCommandKind.swift, platform/Clipboard.roc, platform/Grants.roc, platform/GrantHost.roc, host/app/Grants.swift, host/effects/Pasteboard.swift, host/effects/Files.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, docs/services.adoc, docs/ui.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/architecture-services.adoc, docs/grants.adoc, docs/search-config.tsv, models/pasteboard_watch.qnt, host/tests/PasteboardWatchModelTests.swift, tests/star/clipboard/, docs/desktop.adoc, docs/index.adoc, examples/checksum, tests/apps/files]
---

An app can read text, an image, or files from the general pasteboard, and subscribe to content types arriving on it, which supports a "Paste image" button or offering a "Check Copied Text" action when text arrives on the pasteboard. Today the host reads a pasteboard only during drag-and-drop (`host/effects/Files.swift`, `DropZoneView`), and the manual lists pasted files as unimplemented (`docs/ui.adoc`, `docs/architecture-services.adoc`).

This covers programmatic pasteboard reads initiated by the app. Command-V in a text field stays AppKit's responder action, and a Paste menu command belongs with the Edit menu.

## Proposed API

Added to `Clipboard`. Every function requires `Grants.clipboard_read`.

```roc
	## A kind of content the pasteboard offers.
	Format := [PlainText, Html, Image, Files, Other(Str)].{
		is_eq : _
		to_hash : _
	}

	## Who placed the latest pasteboard contents.
	WrittenBy : [ThisApp, AnotherApp]

	## One change of the pasteboard: the system's change count, the
	## kinds of content now on it (at most 32), and whether this app's
	## own copy put it there. Carries no content.
	Change : { count : U64, formats : List(Format), written_by : WrittenBy }

	## `Denied` means the user denied pasteboard access in System Settings
	## or the system's pasteboard alert. `Empty` means nothing of the
	## requested kind is on the pasteboard. `InvalidUtf8` is for short text.
	## A job that reads long text checks it there.
	ReadError : [NotGranted, Denied, Empty, TooLarge, InvalidUtf8, Refused]

	## Error for `read_image`, adding `InvalidImage` when image data
	## cannot be decoded or re-encoded as PNG.
	ReadImageError : [NotGranted, Denied, Empty, TooLarge, InvalidImage, Refused]

	## Text up to 64 KiB of UTF-8 comes as it is. Longer text comes as a
	## file, for a job to read with `chunks` or `contents_utf8!`.
	Text : [Short(Str), Long(Engine.File)]

	## The pasteboard's plain text, at most 32 MiB of UTF-8.
	read_text : () -> Engine.Ask(Text, ReadError)

	## The pasteboard's image as a PNG file, at most 32 MiB encoded.
	read_image : () -> Engine.Ask(Engine.File, ReadImageError)

	## Regular files on the pasteboard as handles. `refused` counts files
	## past the app's free handle slots.
	read_files : () -> Engine.Ask(Engine.Received, ReadError)

	## Every pasteboard change while the asking site is mounted. Changes
	## marked concealed or transient by the writing app are skipped.
	watch_changes : () -> Engine.Ask(Change, [NotGranted, Refused])
```

In `platform/Grants.roc`:

```roc
	## Allow reading the general pasteboard and watching its change count.
	clipboard_read : Grant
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

The shape adapts Windows' `Clipboard` API to macOS:

- `Summary` becomes `Change`, `sequence : U32` becomes `count : U64` (`NSPasteboard.changeCount`), and `owner_app` becomes `written_by : [ThisApp, AnotherApp]`. macOS does not reveal the external owner app, so the host compares `changeCount` against `lastOwnCount` from its own writes.
- `read_text` answers short text or a file, where Windows answers a `Str` of any size up to its cap. A person can copy a whole log, and long text on the page would be checked, copied and parsed on the main thread. It is the rule of "Read a file's contents in jobs only".
- `read_image` returns an `Engine.File` holding PNG bytes instead of a `Ui.Raster`, matching how this platform passes large byte payloads out of the page.
- `read_files` complements `copy_files` for file URLs on the pasteboard.
- `Denied` handles `NSPasteboard.accessBehavior` (added in macOS 15.4). Because the platform deployment target is macOS 15.0, the host guards the property with `#available(macOS 15.4, *)`, treating macOS 15.0–15.3 as allowed unless a read itself returns empty while the type is present.
- Zero-argument functions take `()`, never `{}`.

`Ui.EditCommand` gets `Paste`, so that an app answers Edit > Paste outside text by reading the pasteboard. A focused text keeps it. If "Deliver files pasted with Edit > Paste to a files handler" has landed, its element comes first when the pasteboard has files.

## Host work

All pasteboard access runs on `@MainActor` in `host/effects/Pasteboard.swift`, gated by `Authority.grant(.clipboardRead, denied: .answer([253]))` in `ServiceTable`.

The four `SERVICE_FX` (`32`) kinds and `Host.answer` tags (`terminal = 1` for reads, `terminal = 0` for `watch_changes`):

| Function | `kind` (`UInt16`) | Success answer tag & body | Error tag |
|---|---|---|---|
| `read_text` | `262` | `268`: `0:u8 text:str`, or `1:u8` + 1 file handle | `271` (`reason:u8`) |
| `read_image` | `263` | `269`: `0` bytes + 1 file handle | `271` (`reason:u8`) |
| `watch_changes` | `264` | `270`: `count:u64 written_by:u8 nformats:u32 (kind:u8 [other:str])*` | None |
| `read_files` | `265` | `272`: `refused:u32` + file handles + records | `271` (`reason:u8`) |

Error `reason:u8` codes on tag `271`: `1` `Denied`, `2` `Empty`, `3` `TooLarge`, `4` `InvalidImage`, `5` `InvalidUtf8`.

Reads check `accessBehavior` first under `#available(macOS 15.4, *)`: `.alwaysDeny` answers `Denied` immediately without touching pasteboard data. Otherwise:

`read_text` checks `.string` in `pasteboard.types` and answers `Empty` if missing. It reads `data(forType: .string)`, which is UTF-8 already, answering `Denied` if `nil` while `.string` is in `types` (indicating the user declined the system prompt). More than `33_554_432` bytes answer `TooLarge`. Up to `65_536` bytes go to the page, where `Clipboard.roc` validates them with `Str.from_utf8` (`InvalidUtf8`). Longer text is written to a `TempFile` on the same utility queue as an image, and its handle is minted and retired as an image's is.

`read_image` checks `.png` or `.tiff` in `pasteboard.types` and answers `Empty` if neither is present. It reads `Data`, converts TIFF (or validates PNG) to PNG bytes using `NSBitmapImageRep` off `@MainActor` on a utility queue, checks `<= 33_554_432` bytes (`TooLarge`) and non-empty dimensions (`InvalidImage`), writes a `TempFile` (removed when the handle releases), and hops back to `@MainActor` to re-check `Requests` cancellation, mint the `Engine.File` handle, and answer tag `269` (retiring the handle immediately if the request was cancelled before delivery).

`read_files` checks `.fileURL` in `types` (`Empty` if absent), calls `readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])` (`Denied` if it returns `nil`), and hands the URLs to the opening path that "Hold files by descriptor and raise the handle cap to 4096" gives every delivery: `realpath`, `open` and `fstat` run on a host queue, and the main actor gets all the entries in one ordered answer. It then mints up to `pageHandles.free` handles, putting overflow in `refused`, or answers `Empty` if none was a regular file.

All reads dispatch via `Host.post` (`Task { @MainActor in ... }`) so a `CANCEL` in the same batch cancels before answering.

Because macOS has no pasteboard change notification, `watch_changes` polls `NSPasteboard.general.changeCount` on a 250 ms main-thread `Timer`, with a tolerance of 50 ms so that macOS can join it with other wakes, while at least one subscription is active and the display is awake. A poll that finds no change is one `wake-without-turn` in the capture. When `changeCount` changes, `PasteboardWatch` (an AppKit-free value type taking `count` and `[String]` UTI names so unit tests can drive it directly) inspects `types`:

- If `org.nspasteboard.ConcealedType` or `org.nspasteboard.TransientType` is present, it updates `seen` and emits nothing.
- Otherwise it maps known UTIs to `PlainText`, `Html`, `Image`, `Files`, and deduplicates `Other(uti)` (truncating UTI strings to 128 UTF-8 bytes and capping `formats` at 32 items per change so an adversarial pasteboard cannot bloat a turn).
- `written_by` is `ThisApp` when `count == lastOwnCount`, else `AnotherApp`.

A new subscription records the current `changeCount` as its baseline (`seen`) so it never delivers stale pre-subscription changes. The timer stops immediately when the last subscription is cancelled, on `teardownEffects`, and on `reload()`.

`host/interfaces.json` needs no new class beyond `NSPasteboard` (added in "Copy text, HTML, images and files to the pasteboard"); the build's `nm -u` audit verifies any `NSPasteboardReadingOptionKey` or `accessBehavior` selector symbols against AppKit docs. No `Info.plist` key is added.

## Modelling

Quint: `models/pasteboard_watch.qnt` covers `PasteboardWatch` against external writes, app writes, subscriptions, cancellation, and reload.

- State: `count`, `mark` (`Plain` or `Concealed`), `ownCount`, `seen`, `subs` (active subscription IDs with baseline count), `timer` (`Running` or `Stopped`), `reports` (delivered changes), `generation`.
- Actions matching `PasteboardWatch` transitions: `otherWrites(mark)`, `ownWrite`, `poll`, `subscribe`, `cancel`, and `reload`.
- Invariants: `invTimerMatchesSubs` (timer runs iff `subs` is non-empty); `invReportsStrictlyIncrease` (never delivers the same count twice); `invNeverReportsConcealed`; `invThisAppMatchesOwnCount`; `invNoStaleChange` (a subscription only receives changes strictly newer than its subscribe baseline).
- Witness runs: `coalesceTest` (three writes between two polls deliver one report), `ownThenOtherTest` (own write followed by external write before poll reports `AnotherApp`), `concealedThenPlainTest`, `lastCancelStopsTimerTest`.

The model treats an app write and reading `changeCount` as atomic; an external process writing in the microsecond between `writeObjects` and reading `changeCount` is documented as an explicit environment boundary assumption.

`host/tests/PasteboardWatchModelTests.swift` replays Quint-generated traces, restates the four witnesses, and runs a seeded walk over a private pasteboard. Replay-only: every transition runs on `@MainActor`.

roc-star: extends `tests/star/clipboard/`. `correctness.roc` checks that `Change` round-trips through wire encode/decode (preserving up to 32 formats including `Other(name)`), that both forms of `Text` do, and that all read/watch decoders are total over arbitrary bytes. `perf.roc` measures `Change` decoding over 1 to 32 formats with `max_growth: Linear`.

Checksum's `logic/` module gains pure functions determining whether a `Change` should reveal the "Check Copied Text" action (`written_by == AnotherApp` and `PlainText` present in `formats`, never auto-calling `read_text`) and whether text read after the user clicks that action is a 64-hex-digit digest. `Long` text never is, so Checksum lets its file go unread. `examples/checksum/tests/star/correctness.roc` checks that `ThisApp` changes and changes without `PlainText` never show the offer, and non-64-hex strings never populate the Expected field (constant cost, no `perf.roc` workload needed).

## Tests

Specs drive the real `PasteboardService` against the private spec pasteboard (`NSPasteboard.withUniqueName()`):

- `(set-clipboard "text")` and `(set-clipboard-files "path" ...)` write as another app and trigger `watch_changes` deterministically on the step (no 250 ms timer flake).
- `(set-clipboard-concealed "text")` writes with `org.nspasteboard.ConcealedType`.
- `(clipboard-access denied)` / `(clipboard-access allowed)` simulate `accessBehavior` denial and allowance.

`tests/apps/files` exercises reads of text, PNG, and files, text of exactly 65,536 bytes (`Short`) and of one byte more (`Long`, which a job reads whole and compares), a `Long` read cancelled before its file is ready, which leaves no file behind, `Empty`, `TooLarge` (under lowered bound / oversized input), `InvalidImage` / `InvalidUtf8` negative cases, concealed-change filtering, `ThisApp` labeling, `NotGranted`, and `watch_changes` teardown (`expect-cancelled`). Checksum's spec sets a digest on the private pasteboard and expects the "Check Copied Text" button to appear without issuing an automatic `read_text`, clicks it to read and fill Expected, and copies a row's digest expecting no self-offer. `expect`s in `platform/Clipboard.roc` verify all wire codecs.

## Documentation

- `docs/desktop.adoc`, "Use what the user copied" (how-to): watch changes, filter by `written_by` and `formats`, reveal a user-triggered action ("Check Copied Text"), and call `read_text` on click, using Checksum as the code. A second listing hands `Long` text to a job. Documents macOS 15.4+ Pasteboard Privacy behavior clearly: under the default `NSPasteboard.accessBehavior == .ask`, reading pasteboard data programmatically displays a system paste alert, so apps must never auto-call `Clipboard.read_*` directly from `watch_changes` (which would pop a paste alert every time the user copies in any other app); instead, reveal a button or gate any opportunistic read on `accessBehavior == .alwaysAllow`.
- `docs/services.adoc`, "Clipboard" (reference), and `platform/Clipboard.roc` doc comments: document `watch_changes` (250 ms poll, coalescing, 32-format cap, concealed/transient skip, `written_by`), `Denied`, the 32 MiB bound, when text is `Short` and when `Long`, `InvalidUtf8`, and the temporary files behind long text and images.
- `docs/ui.adoc` ("Events") and `docs/architecture-services.adoc` ("Files" / "Clipboard"): replace the "pasted files not built" notes with `Clipboard.read_files` and explain `PasteboardWatch` and `accessBehavior` availability guarding.
- `docs/grants.adoc`: add `Grants.clipboard_read`.
- `docs/specs.adoc`, "Steps": document the four pasteboard spec steps.
- `docs/wire-numbers.adoc`: record `SERVICE_FX` `262..265` and answer tags `268..272`.
- `docs/search-config.tsv`: add `Clipboard` read/watch terms.

Release notes: "`Clipboard` reads text, images, and files and watches for changes behind `Grants.clipboard_read`."

## Examples

Checksum (`examples/checksum`) watches `Clipboard.watch_changes()` while mounted. When another app copies `PlainText`, Checksum does **not** auto-call `Clipboard.read_text()` (which on macOS 15.4+ with default `accessBehavior == .ask` would pop a system paste alert on every copy in other apps); instead it reveals a "Check Copied Text" action beside the Expected field and calls `Clipboard.read_text()` only when the user clicks it (filling Expected if the text is 64 hex digits, or showing a brief non-digest note). Its own Copy SHA-256 carries `written_by: ThisApp` and is ignored. The decision lives in `logic/` and is tested without AppKit. Image reads, file reads, concealed filtering, and `Denied` are tested in `tests/apps/files`. Checksum's `README.md` adds one link to the how-to.

## Decisions

- **Poll every 250 ms**: `NSPasteboard.changeCount` is a single cheap ObjC read and 250 ms reacts promptly without waking the main thread unnecessarily.
- **Avoid macOS 15.4+ Pasteboard Privacy prompt storms by reading on user click**: Because macOS 15.4+ defaults `NSPasteboard.accessBehavior` to `.ask`, auto-calling `Clipboard.read_text()` from `watch_changes` pops a system paste alert whenever the user copies in any other app. Keep `read_*` callable from any effect plan so apps retain flexibility (for example explicit buttons or gating opportunistic reads on `.alwaysAllow`), make Checksum call `read_text()` only when the user clicks "Check Copied Text", and document this rule prominently in `docs/desktop.adoc`.

## Performance

- **What can grow:** Bytes of text and images read, files on the pasteboard, types on one change and changes a second. An unchanged pasteboard must cost no turn, and `watch_changes` must never read content.
- **Record:** Checksum's specs and the pasteboard screen of `tests/apps/files`, and a scenario in `bench/app` with text of 1 KiB, 64 KiB, 1 MiB and 16 MiB, images at three sizes, 1, 64 and 1,024 files, and 1, 32 and 1,024 types.
- **Expected cost:** One `changeCount` read for each timer period while a subscription is mounted, and no timer with none. A change is at most 1 turn with at most 32 formats, however often the pasteboard changed within the period. A read is 1 turn to ask and 1 to answer. The page gets at most 64 KiB of text, and its allocations are the same for 1 MiB and 16 MiB. Taking the bytes from the pasteboard stays on the main thread, once for each read, because AppKit gives them there. Writing them to a file and image conversion are off the main thread, files are opened off the main thread, and no more of them than there are free handles.
- **Look for:** A timer left running after the last cancel, reading data or re-reading types when the count is unchanged, image bytes or long text copied through the page, text converted to a `String` on its way to a file, and files past the handle cap opened before they are counted.
- **Queries:** `turns`, `effects`, `allocations` and `slow_ticks`. `idle_work` has the polls that found nothing (`wake-without-turn`) and each `pasteboard-read`, and `resources` has the process's wakes from idle.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Clipboard.roc` and `platform/Grants.roc` expose `Format` (`is_eq : _`, `to_hash : _`), `Change`, `Text`, `ReadError`, `ReadImageError`, `read_text`, `read_image`, `read_files`, `watch_changes`, and `Grants.clipboard_read`, validating UTF-8 with `Str.from_utf8` and using `()` for zero-arg calls.
- [ ] `host/effects/Pasteboard.swift` registers kinds `262..265` with `Authority.grant(.clipboardRead, denied: .answer([253]))`, guards `accessBehavior` under `#available(macOS 15.4, *)`, answers text over 64 KiB as a file written off the main thread, caps text and PNG at 32 MiB, and `formats` at 32 entries, skips concealed/transient writes, and stops the 250 ms timer on last cancel, teardown, or reload.
- [ ] `models/pasteboard_watch.qnt` (all 5 invariants and 4 witnesses) and `host/tests/PasteboardWatchModelTests.swift` pass in plain, ASan, and TSan runs.
- [ ] `tests/star/clipboard/{correctness,perf}.roc` (`max_growth: Linear`), `examples/checksum/tests/star/correctness.roc`, `tests/apps/files` pasteboard read/watch specs, and Checksum specs (showing "Check Copied Text" on `PlainText` without auto-reading, then calling `read_text` on user click) pass.
- [ ] `docs/desktop.adoc` (clearly documenting macOS 15.4+ Pasteboard Privacy behavior and why apps do not auto-read from `watch_changes`), `docs/services.adoc`, `docs/ui.adoc`, `docs/grants.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, `docs/wire-numbers.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] `Ui.edit_command` answers `Paste`. A spec pastes copied rows with Command-V, and a focused text keeps the command.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/Clipboard.roc` (`watch_changes`, `read_text`, `read_image`, `Summary`), `roc-native-windows/host/src/clipboard/read.rs`, `roc-native-windows/platform/Grants.roc` (`clipboard_read`).
- https://developer.apple.com/documentation/appkit/nspasteboard/changecount
- https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-swift.enum
- https://developer.apple.com/documentation/appkit/nspasteboard/readobjects(forclasses:options:)
- http://nspasteboard.org/ (concealed and transient pasteboard marker conventions)
