---
title: Send a file as an HTTP body and fetch a response body into a file
area: network
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", Give HTTP typed failures and a per-request body bound]
needs_roc_signals_release: no
touches: [platform/HostEffects.roc, platform/FileInternal.roc, platform/Engine.roc, host/effects/Http.swift, host/effects/HttpService.swift, host/effects/Effects.swift, host/effects/Files.swift, host/workers/Workers.swift, host/driver/Simulated.swift, host/tests/, models/http_transfer.qnt, tests/star/services/, cli/Spec.roc, scripts/src/Spec.roc, examples/releases, tests/apps/http, docs/connections.adoc, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

An app can upload a file the user picked or a job built, and can download a response of any size or encoding into a file whose bytes never enter the page. Previously both stopped the app (`Engine.upload` and `Engine.fetch` had no handler in `host/effects/Effects.swift`, and "Take roc-signals engine 0.10.0 and own the platform's services" removes both names when upgrading off engine `0.8.0-rc2`). This change restores both as platform-owned services. They are the only way to move bytes that are not UTF-8 text, since `Engine.http` carries a `Str` in both directions (`host/effects/Http.swift`).

## Proposed API

Windows has neither ask, so the shapes follow roc-signals' Web platform (`platform/FileInternal.roc` at 0.10.0). They join this platform's `FileInternal.roc` and are exposed as `Engine.upload` and `Engine.fetch`.

```roc
## How a file is sent. The method is one that carries a body.
UploadProps := {
	url : Str,
	method : ServiceWire.UploadMethod ?? "POST",
	headers : List((Str, Str)) ?? [],
	timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
	credentials : Credentials ?? SameOrigin,
	## The most bytes of the text response this request accepts.
	max_bytes : U64 ?? 8_388_608,
}

## Send `file`, or the slice of one it is, as the request body. The
## response is text, as `http`'s is.
upload : File, UploadProps -> Engine.Ask(Response, HttpFailure)

FetchProps := {
	url : Str,
	method : ServiceWire.Method ?? "GET",
	headers : List((Str, Str)) ?? [],
	timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
	cache : Cache ?? Default,
	credentials : Credentials ?? SameOrigin,
}

## A response at any status, with its body as a file the page holds.
Fetched : { status : U16, headers : List((Str, Str)), body : File }

## Fetch a response whose body becomes a file. The body is bounded by
## the host's file bound, 256 MiB, and never enters the page.
fetch : FetchProps -> Engine.Ask(Fetched, HttpFailure)
```

```roc
download = Engine.fetch({ url: "https://example.com/photo.jpg", timeout: Ms(30_000) })

send = Engine.upload(report, { url: "https://example.com/reports", method: "PUT" })
```

`HttpFailure` gains two tags: `FileUnreadable`, for an upload whose file has gone or shrunk, and `TooManyFiles({ limit : U64 })`, for a fetched body when the page already holds as many files as it may. roc-signals answers both through other unions (`Network` and `FileFailed(TooLarge)`); one union here means an app matches one type for every HTTP ask.

A fetched file is a file like any other: it can be read with `read_bytes`, digested, shown, saved, uploaded or sent to a job.

## Host work

Both are service requests. An upload is `SERVICE_FX` kind 12, with the file's handle in the request's handle list and the slice's `start:u64` and `length:u64` in its body (plus `UploadProps` fields). A fetch is `SERVICE_FX` kind 15, and its final answer has tag 21 with the new file's handle in the answer's handle list. The numbers match roc-signals' Web vocabulary (`docs/wire-numbers.adoc`). Both are decoded on the main actor into plain Swift values, as `HttpRequest` is (`host/effects/Http.swift`), and run on the transfer queue `roc-native-macos.http`. The `Requests` generation tracking, `CANCEL`, timeout, and teardown rules are the ones `HttpService` (`host/effects/HttpService.swift`) already keeps (`docs/architecture.adoc`, "Effects and threads").

Upload:

- The handle is resolved to its `FileEntry` while the batch is applied, as a save's is, so a handle Roc drops in the same turn still names its file.
- Bounds are checked with overflow-safe arithmetic (`slice.start <= entry.size && slice.length <= entry.size - slice.start`); any out-of-range slice, unopenable file, or descriptor whose current `fstat` size/mtime differs from the entry's snapshot answers `FileUnreadable` before any connection.
- A whole file (or a 0-byte slice, uploaded with `Content-Length: 0` and no temp file) goes to `URLSession.uploadTask(with:fromFile:)`. A non-empty slice is copied in chunks to a temporary `TempFile` (`0600`) in `TMPDIR` on `Files.queue` (`host/effects/Files.swift`), then uploaded from there and removed as soon as the request finishes, cancels, or tears down.
- The answer is `http`'s: status, headers and a text body bounded by `min(max_bytes, Settings.current.maxFileBytes)`. Sending progress works through `didSendBodyData` (`host/effects/Http.swift`).

Fetch:

- `URLSession.downloadTask(with:)` writes the body to disk. In `urlSession(_:downloadTask:didFinishDownloadingTo:)` the host moves the file into a `TempFile` before the method returns, as Apple's documentation requires of a file that is temporary. If the move fails, the answer is `Unavailable(...)`.
- `urlSession(_:downloadTask:didWriteData:totalBytesWritten:totalBytesExpectedToWrite:)` reports receiving progress (`tag 26`) and enforces the bound: if `totalBytesExpectedToWrite > Int64(Settings.current.maxFileBytes)` or `totalBytesWritten > Int64(Settings.current.maxFileBytes)`, the task is cancelled immediately and the answer is `TooLarge({ limit: Settings.current.maxFileBytes })`.
- The file's entry takes the last path segment of the URL (percent-decoded cleanly, with `/`, NUL, `.`, `..`, and empty segments normalized to `"download"`, capped at 255 UTF-8 bytes) and the response's `Content-Type` as its MIME type.
- The main thread mints one page handle (`HandleKind.file` = `1`) and delivers the answer (`tag 21`) with it. With no free slot in `pageHandles`, the answer is `TooManyFiles({ limit: handleCapacity })` and the temporary file is removed at once. If the request was cancelled or timed out before the main-actor hop completes, the temporary file is removed without minting a handle.
- A delivered temporary file lives as long as a handle names it and is removed when `TempFile` releases or at teardown (`TempFile.removeAll()`).

`HttpTransport` (`host/effects/Http.swift`) holds one kind of transfer today, a data task with its body in memory. It gains transfer kinds for uploads and downloads, and redirects and the origin check apply to all three through the same path.

No new library is needed. `URLSessionDownloadTask` and `URLSessionDownloadDelegate` are reached through Objective-C messages; if the build's symbol audit names a new class or protocol symbol it joins `host/interfaces.json` with Apple's public documentation page as evidence (never reading SDK `.tbd` files or headers).

## Modelling

Quint. `models/http_transfer.qnt`, added by "Give HTTP typed failures and a per-request body bound", gains the two file transfers. New state: for each request its kind (`Text`, `Upload`, `Fetch`), and for each temporary file its holder (`Transfer(id)`, `Handle(slot)` or `Removed`); the page's free handle slots, two in the model. New actions, named as the host's: `resolveUpload`, `copySlice`, `didFinishDownloadingTo`, `didWriteData`, `mintAndDeliver`, `dropHandle`. The existing `cancel`, `timeoutFired` and `teardown` now run against them. It checks:

- `invTempFileHasOneHolder`: a temporary file is held by one transfer or one handle, never both and never by a transfer that has ended;
- `invNoTempFileAtRest`: when no request is flying and no handle is live, every temporary file is removed. This covers a cancel, a timeout, `TooLarge`, `TooManyFiles` and teardown;
- `invHandleOnlyWithAnswer`: a handle is minted in the step that delivers the answer, so a cancelled fetch mints none;
- `invUploadReadsResolvedFile`: an upload sends the file its handle named when the batch was applied, whatever Roc dropped since.

Witness runs to keep: `cancelAfterDownloadFinishedTest` (the file is on disk, the answer not yet delivered), `noFreeSlotRemovesFileTest`, `handleDroppedInSameTurnTest`, `sliceCopyRemovedOnFailureTest`. `host/tests/HttpTransferModelTests.swift` gains the same actions and the four witness runs as cases of the same names, and checks that `TMPDIR` holds no file of the host's after each run that ends at rest.

Validated from captures, as the model already is. Transitions are recorded through `Observe.transition` under `ROC_HOST_OBSERVE=lossless`: `resolveUpload`, `sliceReady`, `mintAndDeliver` and `dropHandle` on the main thread, `didWriteData` and `didFinishDownloadingTo` on the transfer queue, and `copySlice` on `Files.queue` (`host/effects/Files.swift`). The slice copy is a second split crossing: `Files.queue` records `copySlice` when the copy is done, and the main thread records `sliceReady` when the result arrives. Every thread here may wait. `restore` and `matches` gain the temporary files and their holders. Captures come from `tests/apps/http` under `(live-effects http)` for an upload and a fetch against the gate's loopback server, and from Releases' download specs for the staged path.

roc-star. The "http answers" target in `tests/star/services/correctness.roc` gains generators for `UploadProps`, `FetchProps` and a `Fetched` answer. Two properties are added: an upload's encoded request carries the file's token, start and length unchanged for any slice of any size up to `I64.max` (checking overflow resistance on large offsets); a `Fetched` answer decodes to the same status, headers and one file handle, and rejects missing/extra handles or unknown status tags. `tests/star/services/perf.roc` gains `Bench.workload`s for decoding a `Fetched` with n headers and encoding an upload with n headers, both `max_growth: Linear` over 64 to 65,536.

## Tests

A spec holds both kinds as it holds HTTP (`host/driver/Simulated.swift` holds kinds 1, 3 and 4 today, extended to kinds 12 and 15), so without `(live-effects http)` an upload or a fetch in a spec never reaches the network.

- `(stub-http "label" :status 200 :file "tests/fixtures/photo.jpg")` stages a body from a fixture file. A fetch answered with `:body "…"` gets a file of those bytes.
- `(expect-request N :method "PUT" :url "…" :file "report.csv" :size 1204)` reads an upload's file name and length.
- The `effects` observation names the kinds `upload` and `fetch`.
- A fixture of bytes that are not UTF-8 is fetched and digested, and the spec's expected SHA-256 proves they arrive unchanged.
- `expect`s with `##` doc comments beside `FileInternal.roc` / `ServiceWire.roc` test `UploadProps`, `FetchProps`, `Fetched`, `FileUnreadable`, and `TooManyFiles` decoding.
- `host/tests/HttpFileTransferTests.swift` covers the file-name sanitization rule (a path ending in `/`, an empty path, `..` traversal, percent-encoded segments, >255-byte names), empty and out-of-range slices (`FileUnreadable`), `TooLarge` download cutoff with a lowered `ROC_MAX_FILE_BYTES`, and `TooManyFiles` when page handle slots are full.

## Documentation

- `docs/services.adoc`, "Effects" (reference): `Engine.upload` and `Engine.fetch`, their props and defaults, the 256 MiB bound, the fetched file's name and MIME type, and `FileUnreadable` / `TooManyFiles`.
- `docs/connections.adoc` gains "Download a file" (how-to): fetch into a file, show progress, offer Cancel, digest it, save it. Its code is included from `examples/releases/` with `// spec:` and links to the reference.
- `docs/specs.adoc`, "Effects" (reference): `:file` on `stub-http` and `expect-request`.
- `docs/architecture-services.adoc`, "HTTP" and "Files" (explanation): both sections are revised to describe the three transfer kinds, and any remaining "Not yet" / "Not built" notes go. A Mermaid state diagram shows a temporary file's holders from the download's end to its removal.
- `docs/wire-numbers.adoc` (reference): service kinds 12 and 15 and answer tag 21 move from reserved to active.
- `docs/search-config.tsv`: add `term` rows for `Engine.upload` and `Engine.fetch`.
- Release notes: "`Engine.upload` sends a file as a request body and `Engine.fetch` downloads a response into a file."

## Examples

Releases (`examples/releases`) is the home for the download. Each release lists its files with their sizes; Download fetches one into a file with a progress bar and Cancel; the row then shows the file's SHA-256 for comparing with the one the release publishes; and Save writes it where the person chooses (`Files.save_file`). A 40 MiB archive never enters the page.

What a reader learns from the new code: how an app holds a large or binary body as a `File` and never as text, how progress and Cancel attach to one request, and how a fetched file is digested and saved with the calls any file takes. The comments say what to change to download from another service.

The README's "Try it" gains one line for Download and links to "Download a file" in the manual, which holds the walkthrough.

The upload ask ships with a fixture and no example. Releases has nothing to send, so the fixture `tests/apps/http` has the upload button and its specs.

## Decisions

- Copy non-empty file slices to a temporary file on `Files.queue` and call `URLSession.uploadTask(with:fromFile:)` instead of implementing a streaming `needNewBodyStream` delegate. `uploadTask(with:fromFile:)` leaves disk streaming and back-pressure to `URLSession` for a rare sub-slice case, while whole files upload directly without copying.
- Name fetched files from the sanitized final path component of the URL (defaulting to `"download"`) instead of parsing `Content-Disposition`, matching `roc-signals` 0.10.0 (`platform/runtime.mjs`). Apps that want another save name pass `suggested_name` to `Files.save_file`.

## Performance

- **What can grow:** bytes uploaded or downloaded (to 256 MiB), transfers in flight and progress samples. The page's work and memory must not depend on the file's size.
- **Record:** the Releases download specs and `tests/apps/http` under `(live-effects http)`. Add a scenario in `bench/app` that uploads and fetches 64 KiB, 4 MiB and 64 MiB against the loopback server.
- **Expected cost:** one request, one answer turn and one handle for each transfer. Command bytes, Roc allocations and `roc_live_bytes` are equal at all sizes. Progress turns are bounded by the sampling rate, not by the number of chunks, and each updates only the progress views. A whole file uploads with no temporary copy.
- **Look for:** the body passing through memory or the answer, a hop to the main thread for each `didWriteData`, the slice copy run on the main actor, and the whole release list redrawn for one bar.
- **Queries:** `effects` (progress events, bytes, outcomes), `turns`, `syncs`, `allocations` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/FileInternal.roc` and `platform/Engine.roc` expose `Engine.upload`, `Engine.fetch`, `UploadProps`, `FetchProps`, `Fetched`, and `HttpFailure` tags `FileUnreadable` and `TooManyFiles({ limit })`.
- [ ] `host/effects/Http.swift`, `HttpService.swift`, and `host/effects/Files.swift` handle `SERVICE_FX` kinds `12` and `15` and answer tag `21`, validate slice bounds without integer overflow, stream-bound downloads at `Settings.current.maxFileBytes`, sanitize fetched filenames, and clean up `TempFile`s on `TooManyFiles`, `TooLarge`, `Cancel`, timeout, and teardown.
- [ ] `host/driver/Simulated.swift`, `cli/Spec.roc`, and `scripts/src/Spec.roc` (byte-identical) hold kinds `12` and `15` and support `:file` in `stub-http` and `expect-request`.
- [ ] `models/http_transfer.qnt` passes `quint test` and `quint run --mbt` (including `invTempFileHasOneHolder`, `invNoTempFileAtRest`, `invHandleOnlyWithAnswer`, `invUploadReadsResolvedFile`, and the 4 new witnesses), `host/tests/HttpTransferModelTests.swift` leaves zero temp files in `TMPDIR`, `host/tests/HttpFileTransferTests.swift` passes under plain/ASan/TSan, and capture validation passes on `tests/apps/http` under `(live-effects http)` and `examples/releases`.
- [ ] `tests/star/services/{correctness,perf}.roc` (`max_growth: Linear`), `tests/apps/http` upload/fetch specs, and `examples/releases` download specs pass; `docs/services.adoc`, `docs/connections.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, `docs/wire-numbers.adoc`, `docs/search-config.tsv`, and release notes are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-signals 0.10.0: `platform/FileInternal.roc` (`UploadProps`, `FetchProps`, `Fetched`), `design.md` ("Web service request kinds", kinds 12 and 15; result tag 21), `platform/runtime.mjs` (`urlFileName`, `fetchedPayload`).
- Windows: no precedent; `platform/FileInternal.roc` there has no `upload` or `fetch`.
- https://developer.apple.com/documentation/foundation/urlsession/uploadtask(with:fromfile:)
- https://developer.apple.com/documentation/foundation/urlsession/downloadtask(with:)-1onj
- https://developer.apple.com/documentation/foundation/urlsessiondownloaddelegate/urlsession(_:downloadtask:didfinishdownloadingto:)
