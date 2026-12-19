---
title: Give HTTP a `NotGranted` tag, header rules and redirects a spec can drive
area: network
kind: feature
size: M
depends_on: ["Add Grants and refuse services an app did not declare", Give HTTP typed failures and a per-request body bound, Send a file as an HTTP body and fetch a response body into a file]
needs_roc_signals_release: no
touches: [platform/ServiceWire.roc, host/Http.swift, host/Effects.swift, host/Simulated.swift, host/tests/, models/http_transfer.qnt, tests/star/services/, cli/Spec.roc, scripts/src/Spec.roc, examples/releases, tests/apps/http, docs/connections.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/ui.adoc, docs/security.adoc]
---

An app matches `NotGranted` when a request or a redirect leaves its granted origins, a request cannot name another virtual host or smuggle a second header line, and the redirect rule is checked in the gate with no network. "Add Grants and refuse services an app did not declare" adds the origin check itself, and leaves three gaps that this issue closes. Its denial is `Network` with a fixed sentence, because "Give HTTP typed failures and a per-request body bound" reshapes the failure union and a tag added before that would be added twice. This issue adds the tag to the reshaped union. Its redirect rule has no spec, because a held request never reaches `URLSession` (`host/Simulated.swift:64-76`). And every header an app sets is passed through unread today (`host/Http.swift:82`).

## Proposed API

`HttpFailure` gains two tags:

```roc
HttpFailure : [
	## The request's origin is not in the app's `Grants.http`, or a
	## redirect led to one that is not.
	NotGranted,
	## The request set a header it may not: `Host`,
	## `Proxy-Authorization`, a name that is not a token, or a value
	## with a line break or a NUL in it.
	RefusedHeader({ name : Str }),
	...
]
```

```roc
profile = Engine.http({ url: "https://api.example.com/me", headers: [("Authorization", token)] })

describe = |failure| match failure {
	NotGranted => "This app is not allowed to reach that server."
	RefusedHeader({ name }) => "The ${name} header can't be sent."
	_ => "The request failed."
}
```

Windows answers both as `Network` with a sentence (`host/src/effects/http.rs:100-112`, `582-586`), because its union has no tag for either. `NotGranted` is the name every other granted module uses there.

## Host work

The redirect decision becomes one pure function, `Http.redirectDecision(from:to:hops:grants:)`, which answers one of five things: follow, answer the 3xx, `NotGranted`, `Redirect(NotHttp)` or `Redirect(TooMany)`. `willPerformHTTPRedirection` calls it on the transfer queue (`host/Http.swift:309-323`), and the spec step below calls it on the main thread, so a spec tests the code a real redirect runs. The rule is the one the grants issue states: the same origin is followed, at most 20 times; another granted origin answers the 3xx response through `completionHandler(nil)`; any other origin is `NotGranted`. A change of scheme or port is a change of origin, so `https` to `http` on one host is never followed.

The header rule is one function too, run on the main thread when the request is decoded, before a spec holds it (`host/Effects.swift:11`) and before the origin check's answer:

- a name is one or more HTTP token characters;
- a value has no CR, LF or NUL;
- `Host` and `Proxy-Authorization` are refused in any case. The first would address a virtual host other than the origin that was checked, and the second is the system's to set;
- names and values together are at most 256 KiB, the bound Windows has.

A refusal is answered one task later through the tracked path a bad URL takes (`host/Http.swift:134-139`), so a `CANCEL` later in the same batch still wins.

The origin check, the header rule and the redirect decision apply to `upload` and `fetch` through the same code as `http`.

No system symbol is new, and the threads are those HTTP has.

## Modelling

Quint. `models/http_transfer.qnt` gains hops and the grant. New state: the sealed grant, chosen at `init` from six small sets over five origins (two granted hosts, one port variant, one scheme downgrade, one third party); for each request its current origin and hop count; and two ghost sets, the origins a connection was opened to and the origins that received the request's headers. New actions: `checkRequest` (the header rule and the origin check inside `startHttp`), `willPerformHTTPRedirection` and `redirectHttp` (the spec step), both of which take their outcome from the one decision. It checks:

- `invOnlyGrantedOriginsContacted`: no connection is opened to an origin outside the grant;
- `invHeadersStayAtFirstOrigin`: a request's headers reach its own origin and no other;
- `invDeniedTouchesNothing`: a refused request has no transfer, consumes no staged answer and is answered once;
- `invHopsBounded`: no request is followed more than 20 times, two in the model;
- `invSpecAndLiveAgree`: for one origin, target, hop count and grant, `redirectHttp` and `willPerformHTTPRedirection` reach the same phase.

Witness runs to keep: `sameOriginRedirectFollowedTest`, `otherGrantedOriginAnswers3xxTest`, `redirectOutsideGrantDeniedTest`, `schemeDowngradeDeniedTest`, `lastHopTest`, `refusedHeaderBeforeHoldTest`. `host/tests/HttpTransferModelTests.swift` gains the hop actions and the six witness runs as cases of the same names; `host/tests/HttpHeaderRuleTests.swift` checks the header rule over generated names and values against a reference written from RFC 9110's token grammar. The precedent is `roc-native-windows/models/http_policy.qnt` (`invOriginAllowlistAndNoCredentialLeak`, `invFailClosedDenial`). If the grants issue adds a model of the origin grammar, this model takes its `admits` from there.

Validated from captures, as the model already is. `checkRequest` and `redirectHttp` are recorded on the main thread and `willPerformHTTPRedirection` on the transfer queue, each with the request's id, the hop count, the decision, and the two origins as their indexes in the sealed grant, or -1 for an origin outside it, so no host name enters a capture. A redirect adds no crossing: the decision is made and recorded on the thread that asks. `restore` and `matches` gain the grant, each request's origin and its hops. Captures come from `tests/apps/http` under `(live-effects http)`, where the gate's loopback server answers the redirects, and from Releases' specs through `redirect-http`.

roc-star. The "http answers" target in `tests/star/services/correctness.roc` gains the two tags in its failure generator, so the round-trip property covers them. No workload is added: the Roc here is two arms in a decoder that `tests/star/services/perf.roc` already measures.

## Tests

A staged answer never reaches `URLSession`, so a spec presents a redirect to the decision directly:

- `(redirect-http N "https://other.example/next" :status 302)` presents effect `N` with a redirect. The effect stays pending at its new URL when the redirect is followed, answers the 3xx response when the target is another granted origin, and answers `NotGranted` otherwise.
- `(expect-request N :url "…")` reads the URL a followed request now has.
- A request with a refused header answers `RefusedHeader` with nothing held: `(expect-pending-effects 0)`.
- The grants issue's `(expect-denied N)` keeps its meaning; the app now shows the sentence it wrote for `NotGranted`.

Specs cover a same-origin redirect, a redirect to a second granted origin, a redirect outside the grant, a downgrade to `http`, the 21st hop, and the same four for a fetch.

## Documentation

- `docs/ui.adoc`, "Effects" (reference): `NotGranted` and `RefusedHeader`, and what a redirect does in each of the three cases.
- `docs/connections.adoc` gains "Follow a redirect to another origin" (how-to): a second granted origin answers the 3xx, and the app reads `Location` and asks again. Its code is Releases' download.
- `docs/specs.adoc`, "Effects" (reference): `redirect-http`.
- `docs/architecture-services.adoc`, "HTTP", "URLs and redirects" (explanation): the order of the checks (headers, origin, hold, transfer, each hop) and the one decision function, with a Mermaid flowchart of the decision.
- `docs/security.adoc` (explanation), the chapter "Add a security chapter that states what grants protect and what they do not" adds: why a request's headers stay at its own origin, and why `Host` and `Proxy-Authorization` are refused.
- Release notes: "A request outside `Grants.http` answers `NotGranted`, where it answered `Network`. A request may not set `Host` or `Proxy-Authorization`."

## Examples

Releases (`examples/releases`) is the home, and it shows the rule in real use. It grants GitHub's API origin, `https://github.com` and GitHub's asset host. A download asks `github.com`, which answers 302 to the asset host; the app receives the 3xx, reads `Location` and fetches that URL with none of the first request's headers.

What a reader learns from the new code: why a download is two requests, written as a comment where the second one is made; how to word `NotGranted` for a person; and which line to change when a service moves its files to another host. Resolving `Location` against the request's URL is pure and joins the app's `logic/` package, with a property in `examples/releases/tests/star/correctness.roc`: an absolute `Location` is returned unchanged, and a relative one keeps the request's origin.

The README's "What the app may do" lists the three origins and links to "Follow a redirect to another origin" in the manual. The refused headers and the redirect cases Releases never meets (a downgrade to `http`, the 21st hop) are specs of the fixture `tests/apps/http`.

## Open questions

- Should a refused header be a crash, as a malformed request at the seam is? Recommendation: a tag. A header's value can come from what a person typed, so it is a state an app handles.

## References

- Windows precedent: `host/src/effects/http.rs` (`target`, `Hop`, the redirect tests), `host/crates/host-policy/src/http.rs`, `roc-native-windows/models/http_policy.qnt`, `docs/security.adoc` ("Choose a network grant") in roc-native-windows.
- https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/urlsession(_:task:willperformhttpredirection:newrequest:completionhandler:)
- RFC 9110, section 5.6.2 (tokens): https://www.rfc-editor.org/rfc/rfc9110#section-5.6.2
