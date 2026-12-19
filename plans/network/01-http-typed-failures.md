---
title: Give HTTP typed failures and a per-request body bound
area: network
kind: feature
size: M
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/HostEffects.roc, platform/ServiceWire.roc, platform/Engine.roc, host/Http.swift, host/Simulated.swift, host/tests/, models/http_transfer.qnt, tests/star/services/, cli/Spec.roc, scripts/src/Spec.roc, examples/releases, tests/apps/http, docs/connections.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/conventions.adoc, docs/ui.adoc]
---

An app can match on why a request failed, and can say how large a response body it accepts. Today a failure is `Network(Str)` (`platform/Engine.roc:419`, defined in roc-signals 0.8.0-rc2 `platform/Core.roc:1950`), and the text is whatever the host composed: `error.localizedDescription`, which changes with the user's language (`host/Http.swift:337`), or one of four English sentences of the host's own (`host/Http.swift:137`, `314`, `316`, `345`). The body bound is a constant 16 MiB for every request (`host/Http.swift:27`), and a body over it is one more `Network` message, so an app can tell "too large" from "no connection" only by reading the string.

The engine package of roc-signals 0.8.0-rc2 defines both, so neither can change while the platform pins it. "Take roc-signals engine 0.10.0 and own the platform's services" makes HTTP a service this platform owns, in `platform/HostEffects.roc` and `platform/ServiceWire.roc` ported from Windows, and leaves `max_bytes` and `TooLarge` as a follow-up in its open questions. This issue is that follow-up, and it needs nothing from the engine.

## Proposed API

```roc
HttpProps := {
	url : Str,
	method : ServiceWire.Method ?? "GET",
	headers : List((Str, Str)) ?? [],
	body : Str ?? "",
	timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
	cache : Cache ?? Default,
	credentials : Credentials ?? SameOrigin,
	## The most bytes of response body this request accepts. The host
	## also holds every body to 256 MiB.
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

Windows keeps `[Network(Str), Timeout, Refused]` (`platform/ServiceWire.roc:48`) and a fixed 16 MiB (`host/src/effects/http.rs:15`). `max_bytes` and `TooLarge` follow roc-signals' own web platform, which has both at 0.10.0 (`platform/WebEffects.roc`, `platform/WebServiceWire.roc:15`). Splitting `Network` into tags is new here. The reason is the style guide's rule that an error is a tag an app can match, and that the words a person reads come from Roc.

`Tls` has no name-mismatch case because `URLSession` reports a certificate for another name with the same code as an untrusted one.

## Host work

The classification happens where the failure is known, in `urlSession(_:task:didCompleteWithError:)` on the transfer queue (`host/Http.swift:330-343`), from the `NSError`'s domain and code. For `NSURLErrorDomain`:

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

`URLSession`'s own idle timeout becomes `Timeout`; today it is a `Network` error (`docs/architecture.adoc`, "HTTP", "Timeout"). The host's own refusals become tags too: a URL that is not absolute `http(s)` is `InvalidUrl`, a redirect to another scheme is `Redirect(NotHttp)`, and the 21st redirect is `Redirect(TooMany({ limit: 20 }))`.

On the wire the request is service kind 1 with `max_bytes:u64` after its body, the layout roc-signals' Web platform uses. A failure is one final answer whose body is a class byte and its operands (a `u64` limit, or a domain string and an `i64` code). `ServiceWire.http_answer` turns it into the tag. The host builds no message.

The bound for a request is the smaller of its `max_bytes` and the host's file bound (`Files.maxFileBytes`, 256 MiB, `host/Files.swift:209`). It is checked against `Content-Length` and again as bytes arrive, as the constant is today (`host/Http.swift:281-297`). One function decides it, and a spec's staged answer goes through the same function; today `run-effect` sends a staged body unchecked (`host/Simulated.swift:116-121`).

A text body is still decoded as UTF-8 with replacement and without a leading BOM (`host/Http.swift:367-369`), because the answer decoder requires UTF-8. A response that is not text belongs in a file: see "Send a file as an HTTP body and fetch a response body into a file".

Threads don't change. The transfer queue classifies and encodes plain bytes, and the main thread delivers them only while the request's id is still tracked. No new system symbol is expected, since an error's domain and code are read through Objective-C messages; the build's audit decides.

## Modelling

Quint. `models/http_transfer.qnt` is new and models one HTTP request's life in `host/Http.swift`, which this issue changes by adding the bound and the failure class. The rules every service request shares are checked by `models/service_requests.qnt` from the engine upgrade; this model restates the two it leans on and adds what HTTP adds. Its state is, for each of three request ids, a phase (`Held`, `Flying`, `Answered`, `Cancelled`), the bytes received, the request's limit and the answer delivered, plus the set of ids the main thread tracks. Its actions carry the host's names: `startHttp`, `didReceiveResponse` (with a content length), `didReceiveData`, `didCompleteWithError`, `didComplete`, `timeoutFired`, `cancel`, `runEffect` (a spec's staged answer), `deliver` (the queue posts the encoded answer), `finishHttp` (the main thread sends it) and `teardown`. The model's `step` calls each action directly inside `any { … }`, and the transfer queue's actions and the main thread's interleave freely. It checks:

- `invOneAnswer`: a tracked id is answered at most once, and never after `cancel` or `teardown`;
- `invBoundHolds`: an id answered with a response received no more than its limit, and an id that received more is answered `TooLarge` with that limit;
- `invFirstTerminalWins`: the answer's class is that of the first terminal event, so a timeout that fires after the last byte does not replace the response;
- `invStagedIsBounded`: a staged answer longer than the limit is `TooLarge`, as a real one is.

Witness runs to keep: `oversizeByContentLengthTest`, `oversizeMidBodyTest`, `cancelBeatsCompletionTest`, `timeoutRacesLastByteTest`, `stagedBodyOverLimitTest`. `host/tests/HttpTransferModelTests.swift` replays traces the model generates against the real flight table, with a transport the test supplies, restates the five witness runs as cases of the same names and runs a seeded walk. The precedent is `roc-native-windows/models/http_policy.qnt` (`invCeilingsEnforced`, `timeoutVsWorkerCompletionRaceTest`).

Validated from captures. The transfer queue is off the main thread, so real runs are checked too, through "Validate logs of real host runs against the Quint models". The host records `startHttp`, `cancel`, `timeoutFired`, `runEffect`, `finishHttp` and `teardown` on the main thread, and `didReceiveResponse`, `didReceiveData`, `didCompleteWithError`, `didComplete` and `deliver` on the transfer queue, each through `Observe.transition` with the request's id and its byte counts as integers. The completion is the crossing that is split: the queue records `deliver` as the posted half before it hops with `DispatchQueue.main.async` (`host/Http.swift:264`), and the main thread records `finishHttp` when the hop runs, so a cancel or a timeout that lands between the two is a trace the model must allow. Both threads may wait for the recorder, so nothing is handed off. The model takes its bounds (the host's file bound and the number of request ids) as constants and defines `restore` and `matches`. Captures come from the fixture `tests/apps/http`, whose specs run with `(live-effects http)` against the gate's loopback server and so exercise the queue, and from Releases' specs, which exercise the staged path.

roc-star. The engine upgrade adds `tests/star/services/correctness.roc` with an "http answers" target, and this issue extends it. A generator makes any `HttpFailure`, any response head (status, up to 64 headers with repeated names and mixed case) and any `HttpProps`. The target holds three properties: a failure written by a reference encoder in the suite decodes to the same tag; a response's status, header order, header case and body boundary survive the decoder; an encoded request read back by an independent reader in the suite has the same method, URL, headers, body and `max_bytes`. `tests/star/services/perf.roc` has a "response head" workload already; this issue adds two `Bench.workload`s beside it, decoding a body of n bytes and encoding a request with n headers, each `max_growth: Linear` over 64 to 65,536.

## Tests

A spec holds every HTTP request and answers it from the spec's text, so the gate reaches no network (`host/Simulated.swift:64-76`).

- `fail-http` names the tag in place of a message: `(fail-http "label" :kind offline)`, `(fail-http "label" :kind tls :detail untrusted-certificate)`, `(fail-http "label" :kind unavailable :domain "NSURLErrorDomain" :code -1005)`. `:kind timeout` stays. `:kind network :detail "…"` goes.
- `(expect-request N :max-bytes 8388608)` reads the bound a request asked for, and a `stub-http` body longer than it answers `TooLarge`.
- `expect`s beside the decoder cover every class byte, and an unknown class is a crash that names the function.
- `host/tests/` has one case for each row of the table above, built from an `NSError` with that domain and code.
- The fixture `tests/apps/http` stages the tags Releases has no natural way to meet: `InsecureLoadBlocked`, `Redirect` and `Unavailable`.

## Documentation

- `docs/ui.adoc`, "Effects" (reference): `HttpProps.max_bytes` and its default, each `HttpFailure` tag with one line, and the rule that a body that is not text is fetched into a file.
- `docs/connections.adoc` gains "Handle a failed request" (how-to): match the tags, word each for a person in Roc, decide which to retry. Its code is Releases' and it links to the reference for the full list.
- `docs/specs.adoc`, "Effects" (reference): the new `fail-http` forms and `:max-bytes`.
- `docs/architecture-services.adoc`, "HTTP" (explanation): "Body size", "Text" and "Timeout" are revised to the bound rule, the failure classes on the wire and the table above. A Mermaid sequence diagram shows one request crossing from the main thread to the transfer queue and back, with where the bound is checked and where a cancel can land.
- `docs/conventions.adoc`, "The models" (reference): `http_transfer.qnt` joins the list of models and what its captures come from.
- Release notes: "HTTP failures are tags. `Network(Str)` is gone; match `Offline`, `NameNotFound`, `Tls(…)`, `TooLarge(…)` and the rest. A request accepts 8 MiB of body unless its `max_bytes` says otherwise; the bound was 16 MiB."

## Examples

Releases (`examples/releases`) is the home, as "Replace http-fetch with Releases, a browser of a project's releases" plans. This issue gives it failures a person can act on: a banner that says "You're offline" with Try Again, another sentence when GitHub took too long or answered 403 for the rate limit, and a list request held to 2 MiB with `max_bytes`.

What a reader learns from the new code: `logic/` gains one function from `HttpFailure` to a sentence and a retry decision, with comments that say why each tag is worded as it is, which failures are worth a retry, and which arms to change for another API. Its properties join `examples/releases/tests/star/correctness.roc`: every tag has a sentence, and no sentence shows a code to the person.

The README stays a front door: its "What the app may do" names the bound, and it links to "Handle a failed request" in the manual, where the walkthrough lives. Tags that Releases cannot meet in use are staged in the fixture `tests/apps/http`, which `examples/http-fetch` becomes.

## Open questions

- Should `Network(Str)` stay beside the tags for a release? Recommendation: no. Breaking changes are fine before 1.0, and a string an app can't match is what this issue removes.
- Should the 256 MiB bound apply to a text body, which is held whole on the page? Recommendation: yes, as roc-signals bounds it by `maxFileBytes`. The default of 8 MiB is what an app gets without asking.

## References

- Windows precedent: `platform/HostEffects.roc`, `platform/ServiceWire.roc`, `host/src/effects/http.rs` in roc-native-windows, and `roc-native-windows/models/http_policy.qnt`.
- roc-signals 0.10.0: `platform/WebEffects.roc` (`HttpProps.max_bytes`), `platform/WebServiceWire.roc` (`HttpFailure`).
- https://developer.apple.com/documentation/foundation/urlerror/code
- https://developer.apple.com/documentation/foundation/urlerror/apptransportsecurityrequiressecureconnection
- https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/urlsession(_:task:didcompletewitherror:)
