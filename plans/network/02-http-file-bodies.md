---
title: Send a file as an HTTP request body
area: network
kind: feature
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Answer an HTTP request with a file, and give its failures types"]
needs_roc_signals_release: no
touches: [platform/HostEffects.roc, platform/FileInternal.roc, platform/Engine.roc, host/effects/Http.swift, host/effects/HttpService.swift, host/effects/Effects.swift, host/effects/Files.swift, host/workers/Workers.swift, host/driver/Simulated.swift, host/tests/, models/http_transfer.qnt, tests/star/services/, cli/Spec.roc, scripts/src/Spec.roc, examples/releases, tests/apps/http, docs/connections.adoc, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc, docs/search-config.tsv]
---

An app can upload a file the user picked or a job built, and its bytes never enter the page. Today `Engine.http` sends a `Str`, so a request can carry neither a large body nor bytes that are not UTF-8. "Answer an HTTP request with a file, and give its failures types" already makes every response a file, so this change is the other direction.

## Proposed API

Windows has no such ask, so the shape follows roc-signals' Web platform (`platform/FileInternal.roc` at 0.10.0). It joins this platform's `FileInternal.roc` and is exposed as `Engine.upload`.

```roc
## How a file is sent. The method is one that carries a body.
UploadProps := {
	url : Str,
	method : ServiceWire.UploadMethod ?? "POST",
	headers : List((Str, Str)) ?? [],
	timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
	credentials : Credentials ?? SameOrigin,
	## The most bytes of response body this request accepts.
	max_bytes : U64 ?? 8_388_608,
}

## Send `file`, or the slice of one it is, as the request body.
upload : File, UploadProps -> Engine.Ask(Response, HttpFailure)
```

```roc
send = Engine.upload(report, { url: "https://example.com/reports", method: "PUT" })
```

`HttpFailure` gains one tag, `FileUnreadable`, for an upload whose file has gone or changed. Text that a job makes, such as a large JSON document, goes the same way: the job builds a file and the page uploads it.

## Host work

An upload is `SERVICE_FX` kind 12, with the file's handle in the request's handle list and the slice's `start:u64` and `length:u64` in its body beside the `UploadProps` fields. The number is roc-signals' (`docs/wire-numbers.adoc`). It is decoded on the main actor into a plain Swift value, as `HttpRequest` is, and runs on the transfer queue `roc-native-macos.http`. `CANCEL`, timeout and teardown follow the rules `HttpService` already keeps.

- The handle is resolved to its `FileEntry` while the batch is applied, as a save's is, so a handle Roc drops in the same turn still names its file.
- Bounds are checked with overflow-safe arithmetic (`slice.start <= entry.size && slice.length <= entry.size - slice.start`); an out-of-range slice answers `FileUnreadable` at once. `Files.queue` then compares the descriptor's `fstat` with the entry's snapshot, and a file that changed answers `FileUnreadable` before any connection.
- A whole file (or a 0-byte slice, uploaded with `Content-Length: 0` and no temp file) goes to `URLSession.uploadTask(with:fromFile:)` at the path `Files.path(of:)` gives. A non-empty slice is copied in chunks to a temporary `TempFile` (`0600`) in `TMPDIR` on `Files.queue` (`host/effects/Files.swift`), then uploaded from there and removed as soon as the request finishes, cancels, or tears down.
- The answer is `http`'s, bounded by `max_bytes`. Sending progress works through `didSendBodyData`, sampled as receiving progress is.

`HttpTransport` (`host/effects/Http.swift`) holds data tasks today. It gains upload tasks, and redirects, the origin check, the bound and the response's file apply to both through the same path.

No new library or symbol is needed.

## Modelling

Quint. `models/http_transfer.qnt` gains the upload. New state: for each request its kind (`Text`, `Upload`), and `Slice(id)` as one more holder of a temporary file. New actions, named as the host's: `resolveUpload`, `copySlice` and `sliceReady`. The existing `cancel`, `timeoutFired` and `teardown` now run against them, and `invTempFileHasOneHolder` and `invNoTempFileAtRest` cover the slice's copy. It checks as well:

- `invUploadReadsResolvedFile`: an upload sends the file its handle named when the batch was applied, whatever Roc dropped since.

Witness runs to keep: `handleDroppedInSameTurnTest`, `sliceCopyRemovedOnFailureTest`. `host/tests/HttpTransferModelTests.swift` gains the same actions and both witness runs as cases of the same names, and checks that `TMPDIR` holds no file of the host's after each run that ends at rest.

Validated from captures, as the model already is. Transitions are recorded through `Observe.transition` under `ROC_HOST_OBSERVE=lossless`: `resolveUpload` and `sliceReady` on the main thread, and `copySlice` on `Files.queue` (`host/effects/Files.swift`). The slice copy is a second split crossing: `Files.queue` records `copySlice` when the copy is done, and the main thread records `sliceReady` when the result arrives. Every thread here may wait. Captures come from `tests/apps/http` under `(live-effects http)`, against the gate's loopback server.

roc-star. The "http answers" target in `tests/star/services/correctness.roc` gains a generator for `UploadProps` and one property: an upload's encoded request carries the file's token, start and length unchanged for any slice up to `I64.max`. `tests/star/services/perf.roc` gains one `Bench.workload`, encoding an upload with n headers, `max_growth: Linear` over 64 to 65,536.

## Tests

A spec holds kind 12 as it holds HTTP (`host/driver/Simulated.swift`), so without `(live-effects http)` an upload in a spec never reaches the network.

- `(expect-request N :method "PUT" :url "…" :file "report.csv" :size 1204)` reads an upload's file name and length.
- The `effects` observation names the kind `upload`.
- A fixture of bytes that are not UTF-8 is uploaded to the loopback server, which answers with its SHA-256.
- `expect`s with `##` doc comments beside `FileInternal.roc` and `ServiceWire.roc` test `UploadProps` and `FileUnreadable`.
- `host/tests/HttpFileTransferTests.swift` covers empty and out-of-range slices, a file that changed since it was picked, and the removal of a slice's copy.

## Documentation

- `docs/services.adoc`, "Effects" (reference): `Engine.upload`, its props and defaults, and `FileUnreadable`.
- `docs/connections.adoc` gains "Upload a file" (how-to), with its code from `tests/apps/http`: send a file the user picked, and one a job built.
- `docs/specs.adoc`, "Effects" (reference): `:file` and `:size` on `expect-request`.
- `docs/architecture-services.adoc`, "HTTP" (explanation): the upload, and who holds a slice's copy.
- `docs/wire-numbers.adoc` (reference): service kind 12 moves from reserved to active, and kind 15 stays unused.
- `docs/search-config.tsv`: add a `term` row for `Engine.upload`.
- Release notes: "`Engine.upload` sends a file as a request body."

## Examples

The upload ask ships with a fixture and no example. Releases has nothing to send, so the fixture `tests/apps/http` has the upload button and its specs.

## Decisions

- Copy non-empty file slices to a temporary file on `Files.queue` and call `URLSession.uploadTask(with:fromFile:)` instead of implementing a streaming `needNewBodyStream` delegate. `uploadTask(with:fromFile:)` leaves disk streaming and back-pressure to `URLSession` for a rare sub-slice case, while whole files upload directly without copying.

## Performance

- **What can grow:** bytes uploaded, transfers in flight and progress samples. The page's work and memory must not depend on the file's size.
- **Record:** `tests/apps/http` under `(live-effects http)`. The fetch scenario in `bench/app` also uploads 64 KiB, 4 MiB and 64 MiB to the loopback server, whole and as a slice.
- **Expected cost:** one request and one answer turn for each transfer. Command bytes, Roc allocations and `roc_live_bytes` are equal at all sizes. Progress turns are bounded by the sampling rate. A whole file uploads with no copy, and a slice is copied once, on `Files.queue`.
- **Look for:** the file read into memory to send it, a wake of the main thread for each `didSendBodyData` (`main-wake`), and a slice copied on the main actor.
- **Queries:** `effects` with its counts, `turns`, `allocations` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/FileInternal.roc` and `platform/Engine.roc` expose `Engine.upload`, `UploadProps` and `FileUnreadable`.
- [ ] `host/effects/Http.swift` and `HttpService.swift` handle `SERVICE_FX` kind 12, check a slice's bounds without overflow, send a whole file with no copy, and remove a slice's copy on every end of the request.
- [ ] `host/driver/Simulated.swift`, `cli/Spec.roc` and `scripts/src/Spec.roc` (byte-identical) hold kind 12 and support `:file` in `expect-request`.
- [ ] `models/http_transfer.qnt` passes with the upload, `host/tests/HttpTransferModelTests.swift` leaves no temporary file, and capture validation passes on `tests/apps/http`.
- [ ] The roc-star suites, the specs of `tests/apps/http`, the documentation above, `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-signals 0.10.0: `platform/FileInternal.roc` (`UploadProps`), `design.md` ("Web service request kinds", kind 12).
- Windows: no precedent; `platform/FileInternal.roc` there has no `upload`.
- https://developer.apple.com/documentation/foundation/urlsession/uploadtask(with:fromfile:)
