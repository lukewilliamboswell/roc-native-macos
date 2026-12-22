---
title: Give HTTP typed failures and a per-request body bound
area: network
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/HostEffects.roc, platform/ServiceWire.roc, platform/Engine.roc, host/effects/Http.swift, host/effects/HttpService.swift, host/driver/Simulated.swift, host/tests/, models/http_transfer.qnt, models/README.md, tests/star/services/, cli/Spec.roc, scripts/src/Spec.roc, examples/releases, tests/apps/http, docs/connections.adoc, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/conventions.adoc, docs/search-config.tsv]
---

An app can match on why an HTTP request failed, and can say how large a response body it accepts. Previously, a failure arrived as `Network(Str)` (`roc-signals` 0.8.0-rc2 `platform/Core.roc:1950`, re-exported at `platform/Engine.roc:419` before the 0.10.0 upgrade), and the text came from `error.localizedDescription`, which changes with the user's language (`host/effects/Http.swift`), or one of four English sentences composed by the host. The body bound was a constant 16 MiB for every request (`maxHttpBodyBytes` in `host/effects/Http.swift`), and a body over it became one more `Network` message, so an app could tell "too large" from "no connection" only by reading the string.

"Take roc-signals engine 0.10.0 and own the platform's services" moves HTTP into `platform/HostEffects.roc` and `platform/ServiceWire.roc` ported from `roc-native-windows`, and keeps the 16 MiB cap until this change adds `max_bytes`, `TooLarge`, and the typed `HttpFailure` tags. This work needs nothing from the engine package.

## Proposed API

```roc
## Request options for `Engine.http`. `max_bytes` defaults to 8 MiB and is
## capped at the host's file bound (256 MiB).
HttpProps := {
	url : Str,
	method : ServiceWire.Method ?? "GET",
	headers : List((Str, Str)) ?? [],
	body : Str ?? "",
	timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
	cache : Cache ?? Default,
	credentials : Credentials ?? SameOrigin,
	## The most bytes of response body this request accepts. The host
	## also holds every body to `Settings.current.maxFileBytes` (256 MiB).
	max_bytes : U64 ?? 8_388_608,
}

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
	## The body is longer than `max_bytes`, or than the host's bound.
	TooLarge({ limit : U64 }),
	Timeout,
	## The in-flight bound turned the request away.
	Refused,
	## Any other failure, as macOS names it: an error domain and code.
	Unavailable({ domain : Str, code : I64 }),
]
```

```roc
export = Engine.http({ url: "https://api.example.com/export.csv", max_bytes: 64 * 1024 * 1024 })

describe : HttpFailure -> Str
describe = |failure| match failure {
	Offline => "You're offline."
	TooLarge({ limit }) => "The export is over ${limit.to_str()} bytes."
	Timeout => "The server took too long."
	_ => "The export failed."
}
```

Windows keeps `[Network(Str), Timeout, Refused]` (`roc-native-windows/platform/ServiceWire.roc:48`) and a fixed 16 MiB (`roc-native-windows/host/src/effects/http.rs:15`). `max_bytes` and `TooLarge` follow roc-signals' Web platform at 0.10.0 (`platform/WebEffects.roc`, `platform/WebServiceWire.roc:15`). Splitting `Network` into tags follows the style guide's rule that an error is a tag an app can match, and that the words a person reads come from Roc.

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

On the wire, the request is `SERVICE_FX` kind 1 with `max_bytes:u64` appended after `progress_ms:u32` (or in the service body after `credentials` per `ServiceWire`), matching roc-signals' Web layout. `timeout_ms` is clamped to `maxHttpTimeoutMs` (600,000 ms). A failure is one final answer (`tag = 2`, `terminal = 1`) whose body is a class byte and its operands (a `u64` limit for `Redirect(TooMany)` and `TooLarge`, or a length-prefixed UTF-8 domain string and an `i64` code for `Unavailable`). `ServiceWire.http_answer` decodes the envelope at the door into `HttpFailure` and crashes (`crash "ServiceWire.http_answer: unknown failure class ..."`) on any unknown class byte or truncated operand. The host builds no message.

The effective body bound for a request is `min(request.max_bytes, Settings.current.maxFileBytes)` (256 MiB by default, lowerable in tests via `ROC_MAX_FILE_BYTES`). Edge cases:

- `max_bytes == 0` is valid: a 0-byte body (such as `204 No Content` or `HEAD`) succeeds, while `Content-Length > 0` or any non-empty chunk cancels immediately with `TooLarge({ limit: 0 })`.
- In `didReceive response`, an `expectedContentLength` of `-1` (chunked or unknown length) is allowed through and bounded incrementally; any non-negative `expectedContentLength` is compared as `UInt64(expectedContentLength) > effectiveLimit` and cancels via `completionHandler(.cancel)` before buffering.
- In `didReceive data`, overflow-safe arithmetic checks `UInt64(data.count) > effectiveLimit || UInt64(transfer.body.count) > effectiveLimit - UInt64(data.count)` before appending, then calls `dataTask.cancel()` so memory never grows beyond `effectiveLimit` plus one chunk.
- One helper computes `effectiveLimit` and checks `body.count > effectiveLimit`, and a spec's `run-effect` staged answer (`host/driver/Simulated.swift`) goes through the same check so staged bodies over `max_bytes` also answer `TooLarge({ limit })`.

A text body is still decoded as UTF-8 with replacement (`Str.from_utf8_lossy`) after dropping a leading `0xEF 0xBB 0xBF` BOM (`host/effects/Http.swift`), because `ServiceWire`'s response decoder expects valid UTF-8 text. A response that is not text belongs in a file: see "Send a file as an HTTP body and fetch a response body into a file".

Threads stay unchanged (`host/effects/HttpService.swift` and `host/effects/Http.swift` on `@MainActor`, `HttpTransport` on `roc-native-macos.http`). The transfer queue classifies and encodes plain bytes, and the main thread checks `Requests` generation tracking before delivering them. No new system symbol is needed, since an error's domain and code are read through Objective-C messages; the build's symbol audit verifies this.

## Modelling

Quint. `models/http_transfer.qnt` is new and models one HTTP request's life in `host/effects/HttpService.swift` and `HttpTransport` (`host/effects/Http.swift`), which this change updates with the bound and the failure class. The rules every service request shares are checked by `models/service_requests.qnt` from the engine upgrade; this model restates the two it leans on and adds what HTTP adds. Its state is, for each of three request ids, a phase (`Held`, `Flying`, `Answered`, `Cancelled`), the bytes received, the request's limit and the answer delivered, plus the set of ids the main thread tracks. Its actions carry the host's names: `startHttp`, `didReceiveResponse` (with a content length), `didReceiveData`, `didCompleteWithError`, `didComplete`, `timeoutFired`, `cancel`, `runEffect` (a spec's staged answer), `deliver` (the queue posts the encoded answer), `finishHttp` (the main thread sends it) and `teardown`. The model's `step` calls each action directly inside `any { … }`, with `nondet` parameter names matching the action parameters, and the transfer queue's actions and the main thread's interleave freely. It checks:

- `invOneAnswer`: a tracked id is answered at most once, and never after `cancel` or `teardown`;
- `invBoundHolds`: an id answered with a response received no more than its limit, and an id that received more is answered `TooLarge` with that limit;
- `invFirstTerminalWins`: the answer's class is that of the first terminal event, so a timeout that fires after the last byte does not replace the response;
- `invStagedIsBounded`: a staged answer longer than the limit is `TooLarge`, as a real one is.

Witness runs to keep: `oversizeByContentLengthTest`, `oversizeMidBodyTest`, `cancelBeatsCompletionTest`, `timeoutRacesLastByteTest`, `stagedBodyOverLimitTest`. `host/tests/HttpTransferModelTests.swift` replays traces the model generates against the real flight table, with a transport the test supplies, restates the five witness runs as cases of the same names and runs a seeded walk. The precedent is `roc-native-windows/models/http_policy.qnt` (`invCeilingsEnforced`, `timeoutVsWorkerCompletionRaceTest`).

Validated from captures. The transfer queue is off the main thread, so real runs are checked too, through "Validate logs of real host runs against the Quint models". Under `ROC_HOST_OBSERVE=lossless`, the host records `startHttp`, `cancel`, `timeoutFired`, `runEffect`, `finishHttp` and `teardown` on the main thread, and `didReceiveResponse`, `didReceiveData`, `didCompleteWithError`, `didComplete` and `deliver` on the transfer queue, each through `Observe.transition` with the request's id and its byte counts as integers. The completion is the crossing that is split: the queue records `deliver` as the posted half before it hops to the main actor (`host/effects/Http.swift`), and the main thread records `finishHttp` when the hop runs, so a cancel or a timeout that lands between the two is a trace the model allows. Both threads may wait for the recorder, so nothing is handed off. The model takes its bounds (`MAX_FILE_BYTES` and `MAX_IDS`) as constants and defines `restore` and `matches` (plus `Observe.snapshot`). Captures come from the fixture `tests/apps/http`, whose specs run with `(live-effects http)` against the gate's loopback server and so exercise the queue, and from Releases' specs, which exercise the staged path.

roc-star. The engine upgrade adds `tests/star/services/correctness.roc` with an "http answers" target, and this change extends it. A generator makes any `HttpFailure`, any response head (status, up to 64 headers with repeated names and mixed case) and any `HttpProps` (including `max_bytes: 0` and boundary sizes). The target holds three properties: a failure written by a reference encoder in the suite decodes to the same tag, and unknown class bytes or truncated buffers fail explicitly; a response's status, header order, header case and body boundary survive the decoder; an encoded request read back by an independent reader in the suite has the same method, URL, headers, body and `max_bytes`. `tests/star/services/perf.roc` has a "response head" workload already; this change adds two `Bench.workload`s beside it, decoding a body of n bytes and encoding a request with n headers, each `max_growth: Linear` over 64 to 65,536.

## Tests

A spec holds every HTTP request and answers it from the spec's text unless `(live-effects http)` is set, so the gate reaches no external network (`host/driver/Simulated.swift`).

- `fail-http` names the tag in place of a message: `(fail-http "label" :kind offline)`, `(fail-http "label" :kind tls :detail untrusted-certificate)`, `(fail-http "label" :kind unavailable :domain "NSURLErrorDomain" :code -1005)`. `:kind timeout` stays. `:kind network :detail "…"` goes.
- `(expect-request N :max-bytes 8388608)` reads the bound a request asked for, and a `stub-http` body longer than `min(max_bytes, maxFileBytes)` answers `TooLarge`.
- `expect`s with `##` doc comments beside the decoder in `ServiceWire.roc` cover every failure class byte, truncated frames, `max_bytes: 0`, and boundary limits.
- `host/tests/HttpFailureTests.swift` has one case for each row of the `URLError` table above, built from an `NSError` with that domain and code, plus `Content-Length > effectiveLimit`, streaming chunk cutoff, `max_bytes == 0`, and `expectedContentLength == -1` chunked transfer checks.
- The fixture `tests/apps/http` stages the tags Releases has no natural way to meet: `InsecureLoadBlocked`, `Redirect` and `Unavailable`.

## Documentation

- `docs/services.adoc`, "Effects" (reference): `HttpProps.max_bytes` and its 8 MiB default (256 MiB ceiling), each `HttpFailure` tag with one line, and the rule that a body that is not UTF-8 text is fetched into a file.
- `docs/connections.adoc` gains "Handle a failed request" (how-to): match the tags, word each for a person in Roc, decide which to retry. Its code is included from `examples/releases/` with `// spec:` and links to the reference for the full list.
- `docs/specs.adoc`, "Effects" (reference): the new `fail-http` forms and `:max-bytes`.
- `docs/architecture-services.adoc`, "HTTP" (explanation): "Body size", "Text" and "Timeout" are revised to the bound rule, the failure classes on the wire and the table above. A Mermaid sequence diagram shows one request crossing from the main thread to the transfer queue and back, with where the bound is checked and where a cancel can land.
- `docs/conventions.adoc`, "The models" (reference), and `models/README.md`: `http_transfer.qnt` joins the list of models and what its captures come from.
- `docs/search-config.tsv`: add `term` rows for `HttpFailure` and `HttpProps.max_bytes`.
- Release notes: "HTTP failures are tags. `Network(Str)` is gone; match `Offline`, `NameNotFound`, `Tls(…)`, `TooLarge(…)` and the rest. A request accepts 8 MiB of body unless its `max_bytes` says otherwise; the bound was 16 MiB."

## Examples

Releases (`examples/releases`) is the home, as "Replace http-fetch with Releases, a browser of a project's releases" plans. This change gives it failures a person can act on: a banner that says "You're offline" with Try Again, another sentence when GitHub took too long or answered 403 for the rate limit, and a list request held to 2 MiB with `max_bytes`.

What a reader learns from the new code: `logic/` gains one function from `HttpFailure` to a sentence and a retry decision, with comments that say why each tag is worded as it is, which failures are worth a retry, and which arms to change for another API. Its properties join `examples/releases/tests/star/correctness.roc`: every tag has a sentence, and no sentence shows a code to the person.

The README stays a front door: its "What the app may do" names the bound, and it links to "Handle a failed request" in the manual, where the walkthrough lives. Tags that Releases cannot meet in use are staged in the fixture `tests/apps/http`, which `examples/http-fetch` becomes.

## Decisions

- Remove `Network(Str)` immediately rather than keeping a compatibility variant beside the new `HttpFailure` tags. Breaking changes are allowed before 1.0, and removing the untyped string error forces every call site to match concrete failure tags cleanly.
- Enforce the 256 MiB ceiling on page-held text bodies by bounding every request to `min(max_bytes, Settings.current.maxFileBytes)` (`256 MiB` default), matching `roc-signals` 0.10.0 (`maxFileBytes`). Larger or binary bodies belong on disk via `Engine.fetch`.

## Performance

- **What can grow:** body bytes (to `max_bytes`, 256 MiB at most), requests in flight and response headers. A failure must cost the same however much arrived, and the host must never hold much more than the limit.
- **Record:** the Releases request specs and `tests/apps/http` under `(live-effects http)`. Add a scenario in `bench/app` that fetches text bodies of 64 KiB, 1 MiB and 8 MiB, and one that passes its limit. The body and header workloads in `tests/star/services/perf.roc` check linear growth.
- **Expected cost:** one request and one answer turn for each request. Command bytes for a request do not depend on `max_bytes`. The body is appended once on the transfer queue, encoded once there and decoded once by the page. An oversize answer is a few bytes. No timer of the host's own polls a transfer.
- **Look for:** the body copied again for the BOM, the lossy decode or the envelope; the decode of a large body on the main thread; and partial bytes encoded or kept after `TooLarge`.
- **Queries:** `effects` (bytes, run, delivery), `turns` for the answer turn's time and allocations, `allocations`, `resources` and `slow_ticks`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `HttpProps` exposes `max_bytes : U64 ?? 8_388_608` and `HttpFailure` replaces `Network(Str)` with typed tags (`InvalidUrl`, `Offline`, `NameNotFound`, `ConnectFailed`, `ConnectionLost`, `Tls(...)`, `InsecureLoadBlocked`, `Redirect(...)`, `TooLarge({ limit })`, `Timeout`, `Refused`, `Unavailable({ domain, code })`), with `ServiceWire.http_answer` decoding every class byte and crashing on unknown wire classes.
- [ ] `host/effects/Http.swift` / `HttpService.swift` and `host/driver/Simulated.swift` share one bound check clamping `max_bytes` to `Settings.current.maxFileBytes` (256 MiB), handling `max_bytes == 0`, rejecting oversize `Content-Length`, stopping streaming chunks without integer overflow, and treating `expectedContentLength == -1` as chunked.
- [ ] `models/http_transfer.qnt` passes `quint test` and `quint run --mbt` (all four invariants and five witnesses), `host/tests/HttpTransferModelTests.swift` and `host/tests/HttpFailureTests.swift` pass in plain, ASan, and TSan builds, and capture validation passes on `tests/apps/http` under `(live-effects http)` and `examples/releases`.
- [ ] `tests/star/services/correctness.roc` and `tests/star/services/perf.roc` (`max_growth: Linear` for body decode and header encode) pass, `cli/Spec.roc` and `scripts/src/Spec.roc` remain byte-identical with updated `fail-http` / `:max-bytes`, and `tests/apps/http` and `examples/releases` specs pass.
- [ ] `docs/services.adoc`, `docs/connections.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, `docs/conventions.adoc`, `models/README.md`, `docs/search-config.tsv`, and release notes are updated, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/HostEffects.roc`, `platform/ServiceWire.roc`, `host/src/effects/http.rs` in roc-native-windows, and `roc-native-windows/models/http_policy.qnt`.
- roc-signals 0.10.0: `platform/WebEffects.roc` (`HttpProps.max_bytes`), `platform/WebServiceWire.roc` (`HttpFailure`).
- https://developer.apple.com/documentation/foundation/urlerror/code
- https://developer.apple.com/documentation/foundation/urlerror/apptransportsecurityrequiressecureconnection
- https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/urlsession(_:task:didcompletewitherror:)
