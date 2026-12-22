---
title: Give HTTP a `NotGranted` tag, header rules and redirects a spec can drive
area: network
kind: feature
size: M
depends_on: ["Add Grants and refuse services an app did not declare", Give HTTP typed failures and a per-request body bound, Send a file as an HTTP body and fetch a response body into a file]
needs_roc_signals_release: no
touches: [platform/ServiceWire.roc, host/effects/Http.swift, host/effects/HttpService.swift, host/effects/Effects.swift, host/driver/Simulated.swift, host/tests/, models/http_transfer.qnt, tests/star/services/, cli/Spec.roc, scripts/src/Spec.roc, examples/releases, tests/apps/http, docs/connections.adoc, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/security.adoc, docs/wire-numbers.adoc]
---

An app matches `NotGranted` when a request or a redirect leaves its granted origins, a request cannot name another virtual host or smuggle a second header line, and the redirect rule is checked in the gate with no network. "Add Grants and refuse services an app did not declare" adds the origin check itself, and closes three gaps left until `HttpFailure` was reshaped. Its denial was `Network` with a fixed sentence so `HttpFailure` would only change once after "Give HTTP typed failures and a per-request body bound". Its redirect rule had no spec, because a held request never reaches `URLSession` (`host/driver/Simulated.swift`). And headers set by an app were passed through unread (`host/effects/Http.swift`).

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

Windows answers both as `Network` with a sentence (`roc-native-windows/host/src/effects/http.rs:100-112`, `582-586`), because its union has no tag for either. `NotGranted` is the name every other granted module uses there, and uses answer tag `253` (`docs/wire-numbers.adoc`) when denied at `ServiceTable` (and failure class `253` when denied mid-transfer on redirect, both decoded by `ServiceWire.http_answer` into `NotGranted`).

## Host work

The redirect decision becomes one pure function in `GrantTable` (`host/core/GrantTable.swift`) or `Http` (`host/effects/Http.swift`), `Http.redirectDecision(from:to:hops:grants:)`, which answers one of five things: follow, answer the 3xx, `NotGranted`, `Redirect(NotHttp)` or `Redirect(TooMany)`. `willPerformHTTPRedirection` calls it on the transfer queue (`host/effects/Http.swift`), and the spec step below calls it on the main thread, so a spec tests the code a real redirect runs:

- If `to` is `nil` or has an empty/unparseable URL, return `InvalidUrl` (or `NotGranted` if `to` carries `user:password@` userinfo).
- If `to`'s scheme is not `http` or `https`, return `Redirect(NotHttp)`.
- If `to` has the same canonical origin (`scheme`, canonical lower-cased `host` with trailing dot stripped, explicit/default `port`) as `from`, increment `hops`; if `hops > 20`, return `Redirect(TooMany({ limit: 20 }))`, otherwise follow.
- If `to` has a different canonical origin that is admitted by `grants` (`Grants.http`), answer the 3xx response directly through `completionHandler(nil)` without following, so `Authorization`, `Cookie`, and all first-origin headers never reach the second origin.
- Any other origin returns `NotGranted` and cancels the transfer (`completionHandler(nil)` + `task.cancel()`).

The header rule is one pure function too, run on the main thread when the request is decoded, before a spec holds it (`host/effects/Effects.swift`) and before the origin check's answer:

- a name is one or more RFC 9110 `tchar` bytes (no `:`, whitespace, control bytes, or non-ASCII);
- a value has no CR (`0x0D`), LF (`0x0A`), or NUL (`0x00`);
- `Host` and `Proxy-Authorization` are refused in any ASCII case: the first would address a virtual host other than the origin that was checked, and the second is the system's to set;
- names and values together are at most 256 KiB (262,144 bytes, checked without integer overflow; the header whose addition crosses the limit triggers `RefusedHeader({ name })`).

A refusal is answered one main-actor task later through the tracked path a bad URL takes (`host/effects/HttpService.swift` / `Http.swift`), so a `CANCEL` later in the same batch still wins.

The origin check, the header rule and the redirect decision apply to `upload` and `fetch` through the same code as `http`.

No system symbol is new, and the threads are those HTTP has.

## Modelling

Quint. `models/http_transfer.qnt` gains hops and the grant (`Grants.http`). New state: the sealed grant, chosen at `init` from six small sets over five origins (two granted hosts, one port variant, one scheme downgrade, one third party); for each request its current origin and hop count; and two ghost sets, the origins a connection was opened to and the origins that received the request's headers (`Authorization`, `Cookie`). New actions: `checkRequest` (the header rule and the origin check inside `startHttp`), `willPerformHTTPRedirection` and `redirectHttp` (the spec step), both of which take their outcome from the one decision. It checks:

- `invOnlyGrantedOriginsContacted`: no connection is opened to an origin outside the grant;
- `invHeadersStayAtFirstOrigin`: a request's headers reach its own origin and no other (cross-origin redirects never follow and never forward `Authorization`/`Cookie`);
- `invDeniedTouchesNothing`: a refused request has no transfer, consumes no staged answer and is answered once (unless cancelled before delivery);
- `invHopsBounded`: no request is followed more than 20 times (two in the model);
- `invSpecAndLiveAgree`: for one origin, target, hop count and grant, `redirectHttp` and `willPerformHTTPRedirection` reach the same phase.

Witness runs to keep: `sameOriginRedirectFollowedTest`, `otherGrantedOriginAnswers3xxTest`, `redirectOutsideGrantDeniedTest`, `schemeDowngradeDeniedTest`, `lastHopTest`, `refusedHeaderBeforeHoldTest`. `host/tests/HttpTransferModelTests.swift` gains the hop actions and the six witness runs as cases of the same names; `host/tests/HttpHeaderRuleTests.swift` checks the header rule over generated names and values (including CRLF injection, NUL bytes, mixed-case `Host` / `Proxy-Authorization`, and the 256 KiB total limit) against a reference written from RFC 9110's token grammar. The precedent is `roc-native-windows/models/http_policy.qnt` (`invOriginAllowlistAndNoCredentialLeak`, `invFailClosedDenial`). `models/http_transfer.qnt` imports or shares `admits` from `models/grants.qnt`.

Validated from captures, as the model already is. `checkRequest` and `redirectHttp` are recorded on the main thread and `willPerformHTTPRedirection` on the transfer queue (`ROC_HOST_OBSERVE=lossless`), each with the request's id, the hop count, the decision, and the two origins as their indexes in the sealed grant, or `-1` for an origin outside it, so no host name enters a capture. A redirect adds no crossing: the decision is made and recorded on the thread that asks. `restore` and `matches` gain the grant, each request's origin and its hops. Captures come from `tests/apps/http` under `(live-effects http)`, where the gate's loopback server answers the redirects, and from Releases' specs through `redirect-http`.

roc-star. The "http answers" target in `tests/star/services/correctness.roc` gains `NotGranted` and `RefusedHeader` in its failure generator, so the round-trip property covers envelope tag `253` as well as failure class bytes `253` and `RefusedHeader({ name })` (including invalid UTF-8 rejection). No workload is added: the Roc here is two arms in a decoder that `tests/star/services/perf.roc` already measures.

## Tests

A staged answer never reaches `URLSession`, so a spec presents a redirect to the decision directly:

- `(redirect-http N "https://other.example/next" :status 302)` presents effect `N` with a redirect. The effect stays pending at its new URL when the redirect is followed, answers the 3xx response when the target is another granted origin, and answers `NotGranted` otherwise.
- `(expect-request N :url "…")` reads the URL a followed request now has.
- A request with a refused header answers `RefusedHeader` with nothing held: `(expect-pending-effects 0)`.
- The grants issue's `(expect-denied N)` keeps its meaning; the app now shows the sentence it wrote for `NotGranted`.
- `expect`s with `##` doc comments beside `ServiceWire.roc` verify envelope tag `253` (`NotGranted`) and `RefusedHeader` decoding.

Specs cover a same-origin redirect, a redirect to a second granted origin, a redirect outside the grant, a downgrade to `http`, the 21st hop, and the same cases for a fetch.

## Documentation

- `docs/services.adoc`, "Effects" (reference): `NotGranted` (`253`) and `RefusedHeader`, the header rules (256 KiB total, forbidden names), and what a redirect does in each of the three cases.
- `docs/connections.adoc` gains "Follow a redirect to another origin" (how-to): a second granted origin answers the 3xx, and the app reads `Location` and asks again without forwarding first-origin credentials. Its code is included from `examples/releases/` with `// spec:`.
- `docs/specs.adoc`, "Effects" (reference): `redirect-http`.
- `docs/architecture-services.adoc`, "HTTP", "URLs and redirects" (explanation): the order of the checks (headers, origin, hold, transfer, each hop) and the one decision function, with a Mermaid flowchart of the decision.
- `docs/security.adoc` (explanation): why a request's headers stay at its own origin across redirects, and why `Host`, `Proxy-Authorization`, CR, LF, and NUL are refused.
- `docs/wire-numbers.adoc`: link `NotGranted` (`253`) to `HttpFailure`.
- Release notes: "A request outside `Grants.http` answers `NotGranted`, where it answered `Network`. A request may not set `Host`, `Proxy-Authorization`, or headers with line breaks or NUL bytes."

## Examples

Releases (`examples/releases`) is the home, and it shows the rule in real use. It grants GitHub's API origin, `https://github.com` and GitHub's asset host. A download asks `github.com`, which answers 302 to the asset host; the app receives the 3xx, reads `Location` and fetches that URL with none of the first request's headers.

What a reader learns from the new code: why a download is two requests, written as a comment where the second one is made; how to word `NotGranted` for a person; and which line to change when a service moves its files to another host. Resolving `Location` against the request's URL is pure and joins the app's `logic/` package, with a property in `examples/releases/tests/star/correctness.roc`: an absolute `Location` is returned unchanged, and a relative one keeps the request's origin.

The README's "What the app may do" lists the three origins and links to "Follow a redirect to another origin" in the manual. The refused headers and the redirect cases Releases never meets (a downgrade to `http`, the 21st hop) are specs of the fixture `tests/apps/http`.

## Decisions

- Return refused headers as `RefusedHeader({ name })` rather than crashing at the host seam. Header names or values can come from user input or untrusted data, so an app handles a refused header as a typed `HttpFailure` rather than taking a fatal host crash.

## Performance

- **What can grow:** granted origins (to 64), header bytes (to 256 KiB), redirect hops and requests in flight. Checking a request must be linear in its headers and not repeat for each origin or hop.
- **Record:** the redirect, denied and header specs in `tests/apps/http`, and the Releases download. Add a scenario in `bench/app` that sends a request with 4, 64 and 1,024 headers under a grant of 64 origins.
- **Expected cost:** one pass over the headers and one origin lookup for each request, one more lookup for each hop, and no extra turn when a redirect is followed. A refusal is one turn and opens nothing. A followed redirect sends nothing to the page.
- **Look for:** the grant's origins parsed or canonicalised again for each check, the header total recomputed for each header, and the checks run twice, once when held and again at transfer.
- **Queries:** `effects`, `turns`, `allocations` and `compare` with a capture from before the checks.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `HttpFailure` in `platform/ServiceWire.roc` includes `NotGranted` (tag `253` / class `253`) and `RefusedHeader({ name })`, with `expect`s verifying decoding and malformed-UTF-8 rejection.
- [ ] `host/effects/Http.swift` / `HttpService.swift` enforce the RFC 9110 `tchar` header-name rule, reject CR/LF/NUL values, reject `Host` and `Proxy-Authorization` in any case, and cap total header bytes at 256 KiB before `Simulated` holds the request, across `http`, `upload`, and `fetch`.
- [ ] `Http.redirectDecision(from:to:hops:grants:)` is shared by `willPerformHTTPRedirection` and `Simulated.swift` `(redirect-http ...)`, following same-origin redirects up to 20 hops, returning 3xx without forwarding headers for other granted origins, rejecting scheme downgrades/userinfo/ungranted origins with `NotGranted`, and rejecting non-HTTP schemes with `Redirect(NotHttp)`.
- [ ] `models/http_transfer.qnt` passes `quint test` and `quint run --mbt` (`invOnlyGrantedOriginsContacted`, `invHeadersStayAtFirstOrigin`, `invDeniedTouchesNothing`, `invHopsBounded`, `invSpecAndLiveAgree`, and the 6 witnesses); `host/tests/HttpTransferModelTests.swift` and `host/tests/HttpHeaderRuleTests.swift` pass under plain/ASan/TSan; capture validation passes on `tests/apps/http` and `examples/releases`.
- [ ] `tests/star/services/correctness.roc`, `tests/apps/http` (including downgrade, 21st hop, CRLF/Host refusal), `examples/releases` (`logic/` `Location` resolution + star property), and `docs/` (`services`, `connections`, `specs`, `architecture-services`, `security`, `wire-numbers`) pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `host/src/effects/http.rs` (`target`, `Hop`, the redirect tests), `host/crates/host-policy/src/http.rs`, `roc-native-windows/models/http_policy.qnt`, `docs/security.adoc` ("Choose a network grant") in roc-native-windows.
- https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/urlsession(_:task:willperformhttpredirection:newrequest:completionhandler:)
- RFC 9110, section 5.6.2 (tokens): https://www.rfc-editor.org/rfc/rfc9110#section-5.6.2
