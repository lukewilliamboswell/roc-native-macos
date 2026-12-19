---
title: Send a file as an HTTP body and fetch a response body into a file
area: network
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", Give HTTP typed failures and a per-request body bound]
needs_roc_signals_release: no
touches: [platform/HostEffects.roc, platform/FileInternal.roc, platform/Engine.roc, host/Http.swift, host/Effects.swift, host/Files.swift, host/Simulated.swift, host/tests/, models/http_transfer.qnt, tests/star/services/, cli/Spec.roc, scripts/src/Spec.roc, examples/releases, tests/apps/http, docs/connections.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc, docs/ui.adoc]
---

An app can upload a file the user picked or a job built, and can download a response of any size or encoding into a file whose bytes never enter the page. Today both stop the app. The platform exposes `Engine.upload` and `Engine.fetch` (`platform/Engine.roc:496-499`), their effect kinds 12 and 15 reach the default arm of `Host.effect`, and that arm is a fatal error (`host/Effects.swift:47-48`); the manual lists both as not built (`docs/architecture.adoc`, "HTTP", "Not yet", and the last line of "Files"). "Take roc-signals engine 0.10.0 and own the platform's services" removes the two names, since the engine package no longer defines them. This issue brings them back as services the platform owns. They are the only way to move bytes that are not UTF-8 text, since `http` carries a `Str` in both directions (`host/Http.swift:41`, `367-369`).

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

Both are service requests. An upload is kind 12, with the file's handle in the request's handle list and the slice's start and length in its body. A fetch is kind 15, and its final answer has tag 21 with the new file's handle in the answer's handle list. The numbers are the Web vocabulary's, which this platform keeps for its core services, and they join "Record the platform's wire numbers in one chapter of the manual". Both are decoded on the main thread into plain Swift values, as `HttpRequest` is (`host/Http.swift:37-61`), and run on the transfer queue `roc-native-macos.http`. The tracked-id rules for `CANCEL`, timeouts and teardown are the ones HTTP has (`docs/architecture.adoc`, "Effects and threads").

Upload:

- The handle is resolved to its `FileEntry` while the batch is applied, as a save's is, so a handle Roc drops in the same turn still names its file.
- A whole file goes to `URLSession.uploadTask(with:fromFile:)`. A slice is first copied to a temporary file in `TMPDIR` on the files queue (`TempFile`, `host/Workers.swift:253-365`), then uploaded from there and removed when the request ends.
- The answer is `http`'s: status, headers and a text body under `max_bytes`. Sending progress already works through `didSendBodyData` (`host/Http.swift:302-305`).
- A file that cannot be opened, or is shorter than the range, is `FileUnreadable`, answered before any connection.

Fetch:

- `URLSession.downloadTask(with:)` writes the body to disk. In `urlSession(_:downloadTask:didFinishDownloadingTo:)` the host moves the file into a `TempFile` before the method returns, as Apple's documentation requires of a file that is temporary.
- `urlSession(_:downloadTask:didWriteData:totalBytesWritten:totalBytesExpectedToWrite:)` reports receiving progress and enforces the bound: past `Files.maxFileBytes` (256 MiB, `host/Files.swift:209`) the task is cancelled and the answer is `TooLarge`.
- The file's entry has the name roc-signals gives it, the last segment of the URL's path or `download` when that is empty, and the response's `Content-Type` as its type.
- The main thread mints one page handle and delivers the answer with it. With no free slot the answer is `TooManyFiles` and the temporary file is removed.
- The temporary file lives as long as a handle names it and is removed at teardown with the builders' files (`TempFile.removeAll()`, `host/Workers.swift:1156-1166`).

`HttpTransport` holds one kind of transfer today, a data task with its body in memory (`host/Http.swift:213-226`). It needs a transfer kind for each of the three asks, and redirects and the origin check apply to all three through the same code.

No new library is needed. `URLSessionDownloadTask` and the download delegate are reached through Objective-C messages; if the build's audit names a new class symbol it joins `host/interfaces.json` with its documentation page as evidence.

## Modelling

Quint. `models/http_transfer.qnt`, which "Give HTTP typed failures and a per-request body bound" adds, gains the two file transfers. New state: for each request its kind (`Text`, `Upload`, `Fetch`), and for each temporary file its holder (`Transfer(id)`, `Handle(slot)` or `Removed`); the page's free handle slots, two in the model. New actions, named as the host's: `resolveUpload`, `copySlice`, `didFinishDownloadingTo`, `didWriteData`, `mintAndDeliver`, `dropHandle`. The existing `cancel`, `timeoutFired` and `teardown` now run against them. It checks:

- `invTempFileHasOneHolder`: a temporary file is held by one transfer or one handle, never both and never by a transfer that has ended;
- `invNoTempFileAtRest`: when no request is flying and no handle is live, every temporary file is removed. This covers a cancel, a timeout, `TooLarge`, `TooManyFiles` and teardown;
- `invHandleOnlyWithAnswer`: a handle is minted in the step that delivers the answer, so a cancelled fetch mints none;
- `invUploadReadsResolvedFile`: an upload sends the file its handle named when the batch was applied, whatever Roc dropped since.

Witness runs to keep: `cancelAfterDownloadFinishedTest` (the file is on disk, the answer not yet delivered), `noFreeSlotRemovesFileTest`, `handleDroppedInSameTurnTest`, `sliceCopyRemovedOnFailureTest`. `host/tests/HttpTransferModelTests.swift` gains the same actions and the four witness runs as cases of the same names, and checks that `TMPDIR` holds no file of the host's after each run that ends at rest.

Validated from captures, as the model already is. This issue's transitions are recorded where they happen: `resolveUpload`, `sliceReady`, `mintAndDeliver` and `dropHandle` on the main thread, `didWriteData` and `didFinishDownloadingTo` on the transfer queue, and `copySlice` on the files queue (`host/Files.swift:219`). The slice copy is a second split crossing: the files queue records `copySlice` when the copy is done, and the main thread records `sliceReady` when the result arrives. Every thread here may wait. `restore` and `matches` gain the temporary files and their holders. Captures come from `tests/apps/http` under `(live-effects http)` for an upload and a fetch against the gate's loopback server, and from Releases' download specs for the staged path.

roc-star. The "http answers" target in `tests/star/services/correctness.roc` gains generators for `UploadProps`, `FetchProps` and a `Fetched` answer. Two properties are added: an upload's encoded request carries the file's token, start and length unchanged for any slice of any size up to 2^63; a `Fetched` answer decodes to the same status, headers and one file handle. `tests/star/services/perf.roc` gains `Bench.workload`s for decoding a `Fetched` with n headers and encoding an upload with n headers, both `max_growth: Linear`.

## Tests

A spec holds both kinds as it holds HTTP. `hold` takes kinds 1, 3 and 4 only (`host/Simulated.swift:64-76`), so without this an upload or a fetch in a spec would reach the network.

- `(stub-http "label" :status 200 :file "tests/fixtures/photo.jpg")` stages a body from a fixture file. A fetch answered with `:body "…"` gets a file of those bytes.
- `(expect-request N :method "PUT" :url "…" :file "report.csv" :size 1204)` reads an upload's file name and length.
- The `effects` observation names the kinds `upload` and `fetch`.
- A fixture of bytes that are not UTF-8 is fetched and digested, and the spec's expected SHA-256 proves they arrive unchanged.
- `host/tests/` covers the file-name rule (a path ending in `/`, an empty path, a percent-encoded segment) and the bound with a lowered `ROC_MAX_FILE_BYTES`.

## Documentation

- `docs/ui.adoc`, "Effects" (reference): `Engine.upload` and `Engine.fetch`, their props and defaults, the 256 MiB bound, the fetched file's name and type, and the two new failure tags.
- `docs/connections.adoc` gains "Download a file" (how-to): fetch into a file, show progress, offer Cancel, digest it, save it. Its code is Releases', and it links to the reference.
- `docs/specs.adoc`, "Effects" (reference): `:file` on `stub-http` and `expect-request`.
- `docs/architecture-services.adoc`, "HTTP" and "Files" (explanation): both sections are revised to describe the three transfer kinds, and the "Not yet" and "Not built" lines go. A Mermaid state diagram shows a temporary file's holders from the download's end to its removal.
- `docs/wire-numbers.adoc` (reference), the chapter "Record the platform's wire numbers in one chapter of the manual" adds: service kinds 12 and 15 and answer tag 21.
- Release notes: "`Engine.upload` sends a file as a request body and `Engine.fetch` downloads a response into a file."

## Examples

Releases (`examples/releases`) is the home for the download. Each release lists its files with their sizes; Download fetches one into a file with a progress bar and Cancel; the row then shows the file's SHA-256 for comparing with the one the release publishes; and Save writes it where the person chooses. A 40 MiB archive never enters the page.

What a reader learns from the new code: how an app holds a large or binary body as a `File` and never as text, how progress and Cancel attach to one request, and how a fetched file is digested and saved with the calls any file takes. The comments say what to change to download from another service.

The README's "Try it" gains one line for Download and links to "Download a file" in the manual, which holds the walkthrough.

The upload ask ships with a fixture and no example. Releases has nothing to send, so the fixture `tests/apps/http` has the upload button and its specs.

## Open questions

- Should a slice be streamed from its file in place of the temporary copy? Recommendation: copy. `uploadTask(with:fromFile:)` leaves reading the file to `URLSession`; a hand-fed stream needs the `needNewBodyStream` delegate method and its own back-pressure, for a case (uploading part of a file) that is rare.
- Should a fetched file take its name from `Content-Disposition`? Recommendation: no. The URL's last segment is what roc-signals uses, and an app that wants another name passes one to `Files.save_file`.

## References

- roc-signals 0.10.0: `platform/FileInternal.roc` (`UploadProps`, `FetchProps`, `Fetched`), `design.md` ("Web service request kinds", kinds 12 and 15; result tag 21), `platform/runtime.mjs` (`urlFileName`, `fetchedPayload`).
- Windows: no precedent; `platform/FileInternal.roc` there has no `upload` or `fetch`.
- https://developer.apple.com/documentation/foundation/urlsession/uploadtask(with:fromfile:)
- https://developer.apple.com/documentation/foundation/urlsession/downloadtask(with:)-1onj
- https://developer.apple.com/documentation/foundation/urlsessiondownloaddelegate/urlsession(_:downloadtask:didfinishdownloadingto:)
