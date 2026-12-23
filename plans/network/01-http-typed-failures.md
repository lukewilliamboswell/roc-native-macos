---
title: Answer an HTTP request with a file, and give its failures types
area: network
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Hold files by descriptor and raise the handle cap to 4096", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/HostEffects.roc, platform/ServiceWire.roc, platform/Engine.roc, platform/Worker.roc, platform/WorkerRuntime.roc, host/effects/WorkService.swift, host/effects/Files.swift, host/core/HttpFailure.swift, host/core/HttpRequest.swift, host/effects/Http.swift, host/effects/HttpService.swift, host/effects/TempFile.swift, host/driver/Simulated.swift, host/tests/, models/http_transfer.qnt, models/README.md, tests/star/services/, cli/Spec.roc, scripts/src/Spec.roc, examples/releases, tests/apps/http, docs/connections.adoc, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc, docs/conventions.adoc, docs/search-config.tsv]
---

An app fetches data with one declaration: a name and a function that decodes the text. The host makes the request, a worker decodes the answer, and the page gets the value or a typed reason, whatever the size of the body. An app that wants the body itself, such as a download, gets it as a `File`.

Today the body is a `Str`: the host decodes it, encodes it into the answer, and the page decodes it again on the main thread, so a response of a few megabytes stops the window. An app that knows this sends the text to a worker, which makes two asks and a second copy. A failure arrives as `Network(Str)`, with text from `error.localizedDescription`, which changes with the user's language, or a sentence composed by the host. The bound is a constant 16 MiB (`maxHttpBodyBytes` in `host/effects/Http.swift`), and a body over it is one more `Network` message.

Raising the bound on a `Str` would only make the longest turn longer. So the bytes never enter the page. The host holds the body, and the page has a value a job made or a handle. This needs nothing from the engine package.

## Proposed API

**Fetch data.**

```roc
## GitHub's list of releases, decoded off the main thread.
releases : Worker.HttpTask(List(Release), Release.DecodeError)
releases = Worker.http({ name: "releases/decode", decode: Release.decode })

load = |url| releases.ask({ url, headers, timeout: Ms(10_000) })
```

That is all of it, with `releases.registration()` in the program's `with_workers`, as for any task. Today Releases has a `request`, a `decoder` task over the text, and a job state that goes from `Fetch` to `Decode` so that the page can hand the text on. Its `Decode` state, `Received` reply and second ask go.

```roc
## A request whose body a worker decodes. `decode` is pure and gets the
## body as text, without a byte-order mark.
HttpTaskProps(output, error) := {
	name : Str,
	decode : Str -> Try(output, error),
}

http : HttpTaskProps(output, error) -> HttpTask(output, error)

## `HttpTask` has `registration`, `name` and:
ask : HttpTask(output, error), Engine.HttpProps -> Engine.Ask(output, HttpError(error))

HttpError(error) : [
	## No response came.
	Http(Engine.HttpFailure),
	## The status was not from 200 to 299. Nothing was decoded. The body
	## is there for a service that explains its refusals in it.
	Status(Engine.Response),
	NotUtf8,
	## What `decode` answered, or why its job has no answer.
	Decode(Worker.Error(error)),
]
```

The value crosses to the page as any job's answer does, so `decode` keeps what the window shows. A timeout covers the request and the decoding. Progress works as for `http`.

**Get the body.** `Engine.http` answers with the response, and its body is a `File`. That is for a download, a body that is not text, or an app that reads a header of a success.

```roc
## Request options for `Engine.http`. `max_bytes` defaults to 8 MiB.
HttpProps := {
	url : Str,
	method : ServiceWire.Method ?? "GET",
	headers : List((Str, Str)) ?? [],
	body : Str ?? "",
	timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
	cache : Cache ?? Default,
	credentials : Credentials ?? SameOrigin,
	## The most bytes of response body this request accepts, so that a
	## server cannot fill the disk.
	max_bytes : U64 ?? 8_388_608,
}

## A response at any status. The body is a file with the bytes as they
## were sent. Give it to a worker job to decode.
Response : { status : U16, headers : List((Str, Str)), body : File }

http : HttpProps -> Engine.Ask(Response, HttpFailure)

## Why a request has no response.
HttpFailure : [
	## The URL is not an absolute `http` or `https` URL.
	InvalidUrl,
	## The Mac has no network connection.
	Offline,
	NameNotFound,
	## No connection was made: nothing listens there, or the server
	## cannot be reached.
	ConnectFailed,
	## The connection dropped before the response ended.
	ConnectionLost,
	Tls([UntrustedCertificate, CertificateDate, HandshakeFailed]),
	## App Transport Security refused a cleartext `http://` load.
	InsecureLoadBlocked,
	Redirect([NotHttp, TooMany({ limit : U64 })]),
	## The body is longer than `max_bytes`.
	TooLarge({ limit : U64 }),
	Timeout,
	## The page already holds as many files as it may.
	TooManyFiles({ limit : U64 }),
	## The body could not be written, because the disk is full.
	DiskFull,
	## The in-flight bound turned the request away.
	Refused,
	## Any other failure, as macOS names it: an error domain and code.
	Unavailable({ domain : Str, code : I64 }),
]
```

```roc
export = Engine.http({ url: "https://api.example.com/export.csv", max_bytes: 64 * 1024 * 1024 })
```

Windows keeps `Network(Str)` and a `Str` body with a fixed 16 MiB (`roc-native-windows/platform/ServiceWire.roc`). The answer here is the shape of roc-signals' `fetch` (`platform/FileInternal.roc`), which answers with a file. A page that needs only the status pays nothing for the body.

`Tls` has no name-mismatch case because `URLSession` reports a certificate for another name with the same `NSURLError` code (`serverCertificateUntrusted`) as an untrusted one.

## Host work

The classification runs where the failure is known, in `urlSession(_:task:didCompleteWithError:)` on the transfer queue (`host/effects/Http.swift`), from the `NSError`'s domain and code:

| `URLError` code | Tag |
|---|---|
| `badURL`, `unsupportedURL` | `InvalidUrl` |
| `notConnectedToInternet` | `Offline` |
| `cannotFindHost`, `dnsLookupFailed` | `NameNotFound` |
| `cannotConnectToHost` | `ConnectFailed` |
| `networkConnectionLost` | `ConnectionLost` |
| `serverCertificateUntrusted`, `serverCertificateHasUnknownRoot` | `Tls(UntrustedCertificate)` |
| `serverCertificateHasBadDate`, `serverCertificateNotYetValid` | `Tls(CertificateDate)` |
| `secureConnectionFailed` | `Tls(HandshakeFailed)` |
| `appTransportSecurityRequiresSecureConnection` | `InsecureLoadBlocked` |
| `httpTooManyRedirects` | `Redirect(TooMany)` |
| `timedOut` | `Timeout` |
| anything else, and every other domain | `Unavailable({ domain, code })` |

`URLSession`'s own idle timeout becomes `Timeout` (`docs/architecture-services.adoc`, "HTTP", "Timeout"). The host's own refusals become tags too: a URL that is not an absolute `http(s)` URL (or nil from `URL(string:)`, or non-HTTP/HTTPS scheme, or missing host) is `InvalidUrl`, a redirect to another scheme is `Redirect(NotHttp)`, and the 21st redirect is `Redirect(TooMany({ limit: 20 }))`.

On the wire, the request is `SERVICE_FX` kind 1 with `max_bytes:u64` appended after `progress_ms:u32`. `timeout_ms` is clamped to `maxHttpTimeoutMs` (600,000 ms). A response is one final answer with tag 21, the number roc-signals gives a fetched file, whose body is the status and the headers, with the file's record and its handle in the answer's handle list. A failure is one final answer (`tag = 2`) whose body is a class byte and its operands (a `u64` limit for `Redirect(TooMany)`, `TooLarge` and `TooManyFiles`, or a length-prefixed UTF-8 domain string and an `i64` code for `Unavailable`). `ServiceWire.http_answer` decodes both and crashes on an unknown class byte or a truncated operand. The host builds no message.

**The body.** The delegate stays on the transfer queue. A body of at most 64 KiB, which is nearly every answer of a web API, stays in memory and touches no disk. When a byte more arrives, the queue makes a `TempFile`, writes what it has, and writes each further chunk there as it comes. `URLSession` gives the next chunk when the delegate returns, so memory holds one chunk whatever the size. At the end the queue has a `FileEntry`. It posts the head and the entry to the main thread, which mints one handle and answers. With no free slot the answer is `TooManyFiles`. A failure, a cancel, a timeout or teardown drops the entry, and its bytes or its file go with the last owner. A full disk is `DiskFull`.

An author sees one kind of `File`. In the host a `FileEntry` owns an open descriptor, by "Hold files by descriptor and raise the handle cap to 4096", or the bytes themselves, and few functions know which:

- `FileEntry.read(into:at:counting:)`, through which every digest, save, store and read of a job already goes, copies the bytes of a memory entry in place of a `pread`, and `FileEntry.isUnchanged` has no stamp to check. A job's read of a memory entry needs no place in `FileJobs`, because it can't wait for a volume;
- `Files.path(of:)`, for the few users that need a path (`object_url`, `Audio`, an upload, a drag out, Quick Look), is a plain function that may be called on a queue only, which it checks. For a file it asks the descriptor. For bytes it writes them out to a `TempFile` the first time, under the entry's lock, and the entry keeps that file for as long as it lives.

Closing is the last reference going, for both. So no service asks which kind it has.

**The decoding request.** `HttpTask.ask` is one `SERVICE_FX` of a new kind, with the next free number beside `Worker.stream`'s. Its payload is the request of kind 1 and a worker request without input. The host makes both under one request id. At a status from 200 to 299, `HttpService` gives the entry to `WorkService` as the job's one input, on the main actor and with no turn of the page and no handle minted there. The job reads the text, decodes it and answers as a task does (tag 10). Any other status is tag 21 and a failure is tag 2, as above. `CANCEL` and the timeout reach whichever of the two runs. It needs `Grants.http` and `Grants.workers`.

The file's name is the last segment of the URL's path, percent-decoded, or `download` when that is empty, `.`, `..`, or has a `/` or NUL in it, and is cut to 255 bytes of UTF-8. Its media type is the response's `Content-Type`.

**Text.** The host no longer decodes text, drops a byte-order mark or reads `charset`. A decoding job drops the mark and answers `NotUtf8` for other bytes.

The bound is `max_bytes` alone. Edge cases:

- `max_bytes == 0` is valid: a 0-byte body (such as `204 No Content` or `HEAD`) succeeds, while `Content-Length > 0` or any non-empty chunk cancels immediately with `TooLarge({ limit: 0 })`.
- In `didReceive response`, an `expectedContentLength` of `-1` (chunked or unknown length) is allowed through and bounded incrementally; any non-negative `expectedContentLength` is compared as `UInt64(expectedContentLength) > effectiveLimit` and cancels via `completionHandler(.cancel)` before buffering.
- In `didReceive data`, overflow-safe arithmetic checks `UInt64(data.count) > effectiveLimit - written` before writing, then calls `dataTask.cancel()`, so the file never grows past the limit.
- A spec's staged answer (`host/driver/Simulated.swift`) goes through the same check and makes the same entry, so a staged body over `max_bytes` answers `TooLarge({ limit })` too.

Threads stay unchanged (`host/effects/HttpService.swift` and `host/effects/Http.swift` on `@MainActor`, `HttpTransport` on `roc-native-macos.http`). The transfer queue classifies failures and holds or writes the body, and the main thread checks `Requests` generation tracking before delivering them. No new system symbol is needed, since an error's domain and code are read through Objective-C messages; the build's symbol audit verifies this.

## Modelling

Quint. `models/http_transfer.qnt` is new and models one HTTP request's life in `host/effects/HttpService.swift` and `HttpTransport` (`host/effects/Http.swift`), which this change updates with the bound and the failure class. The rules every service request shares are checked by `models/service_requests.qnt` from the engine upgrade; this model restates the two it leans on and adds what HTTP adds. Its state is, for each of three request ids, a phase (`Held`, `Flying`, `Answered`, `Cancelled`), the bytes written, the request's limit and the answer delivered, plus the set of ids the main thread tracks, the holder of each body (`Transfer(id)`, `Job(id)`, `Handle(slot)` or `Removed`), whether it is in memory or a temporary file, and the free handle slots, two in the model. Its actions carry the host's names: `startHttp`, `didReceiveResponse` (with a content length), `didReceiveData`, `didCompleteWithError`, `didComplete`, `timeoutFired`, `cancel`, `runEffect` (a spec's staged answer), `deliver` (the queue posts the encoded answer), `finishHttp` (the main thread mints the handle and sends the answer), `startDecode` (it gives the body to the job instead), `finishDecode`, `spill`, `dropHandle` and `teardown`. The model's `step` calls each action directly inside `any { … }`, with `nondet` parameter names matching the action parameters, and the transfer queue's actions and the main thread's interleave freely. It checks:

- `invOneAnswer`: a tracked id is answered at most once, and never after `cancel` or `teardown`;
- `invBoundHolds`: an id answered with a response received no more than its limit, and an id that received more is answered `TooLarge` with that limit;
- `invFirstTerminalWins`: the answer's class is that of the first terminal event, so a timeout that fires after the last byte does not replace the response;
- `invStagedIsBounded`: a staged answer longer than the limit is `TooLarge`, as a real one is;
- `invTempFileHasOneHolder`: a body is held by one transfer, one job or one handle, and never by a transfer that has ended;
- `invNoTempFileAtRest`: when no request is flying and no handle is live, every temporary file is removed;
- `invOneAnswer`: a decoding request has one final answer, from the transfer or from the job;
- `invHandleOnlyWithAnswer`: a handle is minted in the step that delivers the answer, so a cancelled request mints none.

Witness runs to keep: `oversizeByContentLengthTest`, `oversizeMidBodyTest`, `cancelBeatsCompletionTest`, `timeoutRacesLastByteTest`, `stagedBodyOverLimitTest`, `cancelAfterLastByteRemovesFileTest`, `noFreeSlotRemovesFileTest`, `cancelBetweenTransferAndJobTest`. `host/tests/HttpTransferModelTests.swift` replays traces the model generates against the real flight table, with a transport the test supplies, restates the witness runs as cases of the same names, checks that no temporary file is left, and runs a seeded walk. The precedent is `roc-native-windows/models/http_policy.qnt` (`invCeilingsEnforced`, `timeoutVsWorkerCompletionRaceTest`).

Validated from captures. The transfer queue is off the main thread, so real runs are checked too, through "Validate logs of real host runs against the Quint models". Under `ROC_HOST_OBSERVE=lossless`, the host records `startHttp`, `cancel`, `timeoutFired`, `runEffect`, `finishHttp` and `teardown` on the main thread, and `didReceiveResponse`, `didReceiveData`, `didCompleteWithError`, `didComplete` and `deliver` on the transfer queue, each through `Observe.transition` with the request's id and its byte counts as integers. The completion is the crossing that is split: the queue records `deliver` as the posted half before it hops to the main actor (`host/effects/Http.swift`), and the main thread records `finishHttp` when the hop runs, so a cancel or a timeout that lands between the two is a trace the model allows. Both threads may wait for the recorder, so nothing is handed off. The model takes its bounds (`MAX_FILES` and `MAX_IDS`) as constants and defines `restore` and `matches` (plus `Observe.snapshot`). Captures come from the fixture `tests/apps/http`, whose specs run with `(live-effects http)` against the gate's loopback server and so exercise the queue, and from Releases' specs, which exercise the staged path.

roc-star. The engine upgrade adds `tests/star/services/correctness.roc` with an "http answers" target, and this change extends it. A generator makes any `HttpFailure`, any response head (status, up to 64 headers with repeated names and mixed case) and any `HttpProps` (including `max_bytes: 0` and boundary sizes). The target holds three properties: a failure written by a reference encoder in the suite decodes to the same tag, and unknown class bytes or truncated buffers fail explicitly; a response's status, header order and header case survive the decoder, with exactly one file; an encoded request read back by an independent reader in the suite has the same method, URL, headers, body and `max_bytes`. `tests/star/services/perf.roc` has a "response head" workload already; this change adds one `Bench.workload` beside it, encoding a request with n headers, `max_growth: Linear` over 64 to 65,536.

## Tests

A spec holds every HTTP request and answers it from the spec's text unless `(live-effects http)` is set, so the gate reaches no external network (`host/driver/Simulated.swift`).

- `fail-http` names the tag in place of a message: `(fail-http "label" :kind offline)`, `(fail-http "label" :kind tls :detail untrusted-certificate)`, `(fail-http "label" :kind unavailable :domain "NSURLErrorDomain" :code -1005)`. `:kind timeout` stays. `:kind network :detail "…"` goes.
- `(expect-request N :max-bytes 8388608)` reads the bound a request asked for, and a `stub-http` body longer than `max_bytes` answers `TooLarge`.
- `(stub-http "label" :status 200 :file "tests/fixtures/photo.jpg")` stages a body from a fixture. A fixture whose bytes are not UTF-8 is fetched and digested, and the expected SHA-256 shows that they arrive unchanged.
- A decoding task answers the value, `Status` for a 404 with its body, `NotUtf8`, `Decode(Failed(…))` for text its function refuses, and `Decode(Lost(AppCrash))`. A cancel while it decodes stops the job.
- A body of 65,536 bytes makes no temporary file and one of 65,537 makes one. Both digest, save and reach a job alike.
- `expect`s with `##` doc comments beside the decoder in `ServiceWire.roc` cover every failure class byte, truncated frames, a missing or extra handle, and `max_bytes: 0`.
- `host/tests/HttpFailureTests.swift` has one case for each row of the `URLError` table above, built from an `NSError` with that domain and code, plus `Content-Length > effectiveLimit`, streaming chunk cutoff, `max_bytes == 0`, `expectedContentLength == -1` for a chunked transfer, the file name rule, and `TooManyFiles` with the table full.
- The fixture `tests/apps/http` stages the tags Releases has no natural way to meet: `InsecureLoadBlocked`, `Redirect` and `Unavailable`.

## Documentation

- `docs/services.adoc`, "Effects" and "Workers" (reference): `Worker.http`, `HttpError`, `Response` and its file, `HttpProps.max_bytes` and its 8 MiB default, the file's name and media type, and each `HttpFailure` tag with one line.
- `docs/connections.adoc`, "Fetch from a web API" (how-to), becomes the declaration above, with its code from Releases. It gains "Handle a failed request": match the tags, word each for a person in Roc, decide which to retry. The code is included from `examples/releases/` with `[specs=…]`.
- `docs/specs.adoc`, "Effects" (reference): the new `fail-http` forms and `:max-bytes`.
- `docs/architecture-services.adoc`, "HTTP" (explanation): "Body size", "Text" and "Timeout" are revised to the file, the bound, the failure classes on the wire and the table above. `docs/wire-numbers.adoc`: answer tag 21. A Mermaid sequence diagram shows one request crossing from the main thread to the transfer queue and back, with where the bound is checked and where a cancel can land.
- `docs/conventions.adoc`, "The models" (reference), and `models/README.md`: `http_transfer.qnt` joins the list of models and what its captures come from.
- `docs/search-config.tsv`: add `term` rows for `HttpFailure` and `HttpProps.max_bytes`.
- Release notes: "`Worker.http` makes a request and decodes its answer on a worker. The body of `Engine.http` is a `File`. HTTP failures are tags. `Network(Str)` is gone; match `Offline`, `NameNotFound`, `Tls(…)`, `TooLarge(…)` and the rest. A request accepts 8 MiB of body unless its `max_bytes` says otherwise."

## Examples

Releases (`examples/releases`) is the home, as "Replace http-fetch with Releases, a browser of a project's releases" plans. This change gives it failures a person can act on: a banner that says "You're offline" with Try Again, another sentence when GitHub took too long or answered 403 for the rate limit, and a list request held to 2 MiB with `max_bytes`. Its request and its decoder become one `Worker.http`, and the phase between them goes. Downloads use `Engine.http`: Download fetches a file with a progress bar and Cancel, the row shows its SHA-256, and Save writes it where the person chooses. `docs/connections.adoc` gains "Download a file" from that code.

What a reader learns from the new code: `logic/` gains one function from `HttpFailure` to a sentence and a retry decision, with comments that say why each tag is worded as it is, which failures are worth a retry, and which arms to change for another API. Its properties join `examples/releases/tests/star/correctness.roc`: every tag has a sentence, and no sentence shows a code to the person.

The README stays a front door: its "What the app may do" names the bound, and it links to "Handle a failed request" in the manual, where the walkthrough lives. Tags that Releases cannot meet in use are staged in the fixture `tests/apps/http`, which `examples/http-fetch` becomes.

## Decisions

- Remove `Network(Str)` immediately rather than keeping a compatibility variant beside the new `HttpFailure` tags. Breaking changes are allowed before 1.0, and removing the untyped string error forces every call site to match concrete failure tags cleanly.
- Answer every request with a file rather than a text on the page beside a second ask for files. A text answer needs a limit that some user's data will pass one day, and an app would have to change its code to grow.
- Take a decode function and not a job function in `Worker.http`. A job that also waits, reads other files or keeps state is a task over the `File`.
- Keep a small body in memory. It is hidden behind the one `File`, and only the read and the path functions know it. 64 KiB is the size of an update and of a kept input, so 4,096 such files hold a bounded amount.

## Performance

- **What can grow:** body bytes, requests in flight, response headers and files held. The page's work, its memory and the host's must not depend on the size of a body.
- **Record:** the Releases request and download specs and `tests/apps/http` under `(live-effects http)`. Add a scenario in `bench/app` that fetches bodies of 64 KiB, 4 MiB and 64 MiB from the loopback server and decodes each with `Worker.http`, and one that passes its limit.
- **Expected cost:** one request and one answer turn for each request, decoded or not. Command bytes, Roc allocations, `roc_live_bytes` and the bytes of a `File` answer are equal at all sizes. `file-open` is 0 to 64 KiB and 1 above. The job's allocations grow with the body it decodes. Progress turns are bounded by the sampling rate. An oversize answer is a few bytes.
- **Look for:** a body over 64 KiB gathered in memory before it is written, a handle or a turn between the request and its decoding, the file opened again by path for the job, a wake of the main thread for each chunk (`main-wake`), and a file kept after its job has read it.
- **Queries:** `effects` with its counts, `turns`, `workers`, `allocations`, `resources` and `slow_ticks`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `HttpProps` exposes `max_bytes : U64 ?? 8_388_608`, `Worker.http` makes and decodes a request with one ask and one answer turn, `Response.body` is a `File`, and `HttpFailure` replaces `Network(Str)` with typed tags (`InvalidUrl`, `Offline`, `NameNotFound`, `ConnectFailed`, `ConnectionLost`, `Tls(...)`, `InsecureLoadBlocked`, `Redirect(...)`, `TooLarge({ limit })`, `TooManyFiles({ limit })`, `DiskFull`, `Timeout`, `Refused`, `Unavailable({ domain, code })`), with `ServiceWire.http_answer` decoding every class byte and crashing on unknown wire classes.
- [ ] `host/effects/Http.swift` and `host/driver/Simulated.swift` hold a body to 64 KiB in memory and write a longer one to a `TempFile`, on the transfer queue and through one bound check, which handles `max_bytes == 0`, an oversize `Content-Length`, a length of `-1` and the last chunk without overflow. No body byte reaches the main thread, and only `FileEntry` and `Files.path(of:)` know which storage an entry has.
- [ ] `models/http_transfer.qnt` passes `quint test` and `quint run --mbt` (every invariant and witness above), `host/tests/HttpTransferModelTests.swift` and `host/tests/HttpFailureTests.swift` pass in plain, ASan, and TSan builds, and capture validation passes on `tests/apps/http` under `(live-effects http)` and `examples/releases`.
- [ ] `tests/star/services/correctness.roc` and `tests/star/services/perf.roc` (`max_growth: Linear` for header encode) pass, `cli/Spec.roc` and `scripts/src/Spec.roc` remain byte-identical with updated `fail-http` / `:max-bytes`, and `tests/apps/http` and `examples/releases` specs pass.
- [ ] `docs/services.adoc`, `docs/connections.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, `docs/conventions.adoc`, `models/README.md`, `docs/search-config.tsv`, and release notes are updated, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/HostEffects.roc`, `platform/ServiceWire.roc`, `host/src/effects/http.rs` in roc-native-windows, and `roc-native-windows/models/http_policy.qnt`.
- roc-signals 0.10.0: `platform/WebEffects.roc` (`HttpProps.max_bytes`), `platform/WebServiceWire.roc` (`HttpFailure`).
- https://developer.apple.com/documentation/foundation/urlerror/code
- https://developer.apple.com/documentation/foundation/urlerror/apptransportsecurityrequiressecureconnection
- https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/urlsession(_:task:didcompletewitherror:)
