---
title: Write App Transport Security exceptions and usage strings from macos.json
area: security
kind: tooling
size: M
depends_on: ["Add Grants and refuse services an app did not declare", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [cli/Meta.roc, cli/App.roc, cli/MacOS.roc, host/core/GrantTable.swift, host/app/Grants.swift, host/tests/GrantsModelTests.swift, host/tests/HttpOriginTests.swift, models/grants.qnt, tests/star/tool/, tests/apps/http, docs/tool.adoc, docs/grants.adoc, docs/services.adoc, docs/architecture-services.adoc]
---

An app author names in `macos.json` the hosts the app reaches over plain HTTP and the sentence macOS shows when requesting user consent, and `macos.roc` writes both into `Info.plist`. Today `cli/App.roc` writes fixed bundle keys plus three optional metadata strings and emits neither App Transport Security (ATS) exceptions nor usage strings.

App Transport Security blocks plain `http://` `URLSession` loads in apps linked against macOS 10.11+ SDKs (Roc's linker records macOS 11.0 via `-platform_version macos`). Because existing HTTP specs run against held responses in `Simulated.swift`, plain HTTP behavior on macOS must be measured directly before finalizing loopback defaults.

## Proposed API

Two optional fields in `macos.json`:

```json
{
  "name": "Label Printer",
  "id": "com.example.labels",
  "insecure_http_hosts": ["printer.example.com", "192.168.1.20"],
  "usage": {
    "local_network": "Finds the label printer on your network."
  }
}
```

In `cli/Meta.roc` and `cli/App.roc` (pure Roc, keeping `macos.roc build` functional on Linux and Windows without calling macOS binaries):

```roc
	## A host allowed to load over plain `http://`: an ASCII DNS name or
	## strict dotted IPv4 address (no scheme, port, userinfo, path,
	## wildcard, or leading-zero octets), matching `GrantHost`'s host rule.
	InsecureHost :: Str.{
		from_str : Str -> Try(InsecureHost, [InvalidInsecureHost(Str)])
		from_quote : Str -> Try(InsecureHost, [BadQuotedBytes(Str)])
		to_str : InsecureHost -> Str
		to_inspect : InsecureHost -> Str
		is_eq : _
		to_hash : _
	}

	## macOS privacy usage descriptions written into Info.plist.
	UsageStrings := {
		local_network : Str ?? "",
	}
```

Schema validation rules in `cli/Meta.roc`:

- `insecure_http_hosts`: JSON array of 0 to 64 strings (`> 64` fails with `MetaTooManyHosts`; non-array or non-string element fails with `MetaNotTextList`; duplicate canonical hosts detected in O(N) via `Dict` fail with `MetaDuplicateHost`). Each host uses the exact ASCII DNS / strict IPv4 grammar from `GrantHost` (canonical lower-cased, single trailing dot stripped), rejecting schemes, ports, paths, spaces, wildcards (`*`), brackets, NUL, and non-ASCII bytes.
- `usage`: JSON object allowing known usage keys (`"local_network"` here; unknown keys fail with `MetaUnknownUsageKey`, duplicate keys with `MetaDuplicate`, non-string values with `MetaNotText`). A present `local_network` string must be `1..1024` UTF-8 bytes without control characters (`< 0x20` or `0x7F`); empty or over-long values fail `Meta.check` with `BadField`.
- `App.escape` escapes `&`, `<`, `>`, `"`, and `'` (`&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`) in all emitted `Info.plist` keys and strings.
- For each `InsecureHost`, `App.info_plist` writes under `NSAppTransportSecurity` -> `NSExceptionDomains` -> `<host>`: `NSExceptionAllowsInsecureHTTPLoads: true` and `NSIncludesSubdomains: false` (explicitly preventing subdomain widening). When `usage.local_network` is non-empty, it writes `NSLocalNetworkUsageDescription`. When neither field is set, `App.info_plist` output is byte-identical to today.
- Every validation error maps to a single sentence in `MacOS.explain`.

Windows has no counterpart because Windows enforces HTTP grants directly without bundle-level ATS declarations.

## Host work

### Measurement on macOS

Measure on a real Mac, from both a built `.app` and a bare program, a `GET` to `http://example.com/`, `http://127.0.0.1:<port>/`, `http://localhost:<port>/`, and a local-network address:

1. Determine whether loopback (`127.0.0.1` / `localhost`) requires an ATS exception; if it does, `App.info_plist` writes loopback exceptions only when `insecure_http_hosts` or development defaults ask, or documents the exact rule.
2. Document what a bare program (which lacks an `Info.plist`) can load over plain `http://`, pointing authors to `macos.roc run` (inside `<name>.app`) when ATS blocks bare runs.
3. Align `docs/architecture-services.adoc` ("HTTP") with the measured ATS behavior.

### Cross-check at launch

In `host/core/GrantTable.swift`, add one pure AppKit-free function:

```swift
extension GrantTable {
    /// Returns granted `http://` hosts missing an `NSExceptionAllowsInsecureHTTPLoads`
    /// entry in `atsDict` (excluding hosts macOS exempts by measurement, if any).
    func missingExceptions(atsDict: [String: Any]?) -> [String]
}
```

On `@MainActor` inside `Grants.seal` (`host/app/Grants.swift`), only when running inside a `.app` bundle (`Bundle.main.bundleURL.pathExtension == "app"`), read `Bundle.main.infoDictionary?["NSAppTransportSecurity"] as? [String: Any]` and call `table.missingExceptions(atsDict:)`. If any granted `http://` host lacks an exception, stop via `fatal`:
`Grants.http lists http://<host>, which App Transport Security refuses; add "<host>" to insecure_http_hosts in macos.json`.

Extra `insecure_http_hosts` entries without a matching `Grants.http` origin are harmless and remain blocked at runtime by `ServiceTable` / `GrantTable.admits` (`NotGranted` `253` / HTTP refusal), because `Grants.http` is the narrower authority boundary.

No symbol joins `host/interfaces.json`: `Bundle.main.infoDictionary` uses Foundation APIs already in the catalog.

## Modelling

Quint. Adds no new state machine: `seal` in `models/grants.qnt` gains one more `refuse` condition (a granted `http://` host missing its ATS exception in `.app` mode), covered by `invSealedBeforeFirstWindow`. Adds witness `missingTransportExceptionStopsTest` and its replay case in `host/tests/GrantsModelTests.swift`. `host/tests/HttpOriginTests.swift` tests `GrantTable.missingExceptions` over `http://` (with and without exception, subdomain mismatch, malformed dict types), `https://`, and extra unused exceptions.

roc-star. `tests/star/tool/correctness.roc` adds target `transport-hosts`:

- Every host accepted by `Meta` (`InsecureHost.from_str` and `InsecureHost.from_quote`) matches the canonical host accepted by `GrantHost` inside an origin (`Grants.http`), preventing grammar drift, and `InsecureHost.to_inspect` formats a readable summary.
- Schemes, ports, paths, wildcards, whitespace, control bytes, non-ASCII bytes, and a 65th host are refused; unknown `usage` keys and empty/control `local_network` strings are refused.
- Every accepted host appears once under `NSExceptionDomains` with `NSIncludesSubdomains` `<false/>`, XML-escaped cleanly (`&`, `<`, `>`, `"`, `'`), and a manifest without `insecure_http_hosts`/`usage` produces byte-identical `Info.plist` output.

`tests/star/tool/perf.roc` adds workload `Meta.from_json` + `App.info_plist` across 1 to 64 hosts with `max_growth: Linear`.

## Tests

- `expect`s in `cli/Meta.roc` and `cli/App.roc` pin valid parsing, `InsecureHost.from_quote` / `to_inspect`, error messages, XML escaping, and `Info.plist` output.
- In `bundle` stage (`scripts/check_all.roc`): `tests/apps/http` adds a `macos.json` listing `127.0.0.1` in `insecure_http_hosts`, builds `.app` with it (launches cleanly) and with the host removed (must exit via `fatal` with the launch sentence). No network access occurs.
- `host/tests/GrantsModelTests.swift` and `host/tests/HttpOriginTests.swift` pass in plain, ASan, and TSan builds.

## Documentation

- `docs/tool.adoc` ("Commands", "`macos.json`", reference): document `insecure_http_hosts` (max 64, grammar, `NSIncludesSubdomains: false`) and `usage.local_network`, plus `MacOS.explain` sentences.
- `docs/grants.adoc` ("Select grants", how-to): add steps for granting an `http://` origin and adding `usage.local_network`.
- `docs/services.adoc` ("Grants", reference): note that `http://` origins in `Grants.http` also require matching `insecure_http_hosts` entries in `macos.json`.
- `docs/architecture-services.adoc` ("HTTP", "URLs and redirects", explanation): record measured ATS and bare-binary behavior.
- Release notes: "An app that grants an `http://` origin lists its host in `insecure_http_hosts` in `macos.json`."

## Examples

This ships with the fixture `tests/apps/http` rather than an example app: Releases (`examples/releases`) uses HTTPS (`https://api.github.com`) only.

## Decisions

- **Keep `http://` origins in `Grants.http` with ATS cross-check**: Support `http://` origins alongside `insecure_http_hosts` because local-network hardware commonly lacks TLS certificates, while catching missing ATS plist entries at `.app` launch.
- **Per-host `NSExceptionDomains` only, never `NSAllowsLocalNetworking`**: Emit explicit per-host exception dictionaries with `NSIncludesSubdomains: false` instead of a blanket `NSAllowsLocalNetworking` flag so ATS scope matches `Grants.http` per host.

## Performance

- **What can grow:** hosts in `insecure_http_hosts` (to 64) and granted origins (to 64). No request may pay for either list after launch.
- **Record:** the launch of `tests/apps/http` packaged as an `.app`, with the exception list, against a capture without it. The `Meta.from_json` and `App.info_plist` workload in `tests/star/tool/perf.roc` covers 1 to 64 hosts, linearly.
- **Expected cost:** one pass over the granted origins at seal, before the first window, and only inside a `.app`. No turns, commands, Roc allocations or wakeups are added, and request steps count the same as before.
- **Look for:** `Bundle.main.infoDictionary` read again for each request or host, and a search of every exception for every origin where a set would do.
- **Queries:** `compare`, `summary`, `turns` and `allocations`. The tool's own work runs no code in an app and adds only the suite above to a smoke run.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `cli/Meta.roc` and `cli/App.roc` expose `InsecureHost` (including `from_str`, `from_quote`, `to_str`, `to_inspect`, `is_eq : _`, `to_hash : _`), parse and validate `insecure_http_hosts` (0..64 hosts matching `GrantHost`'s DNS/IPv4 grammar, `Dict` deduplication) and `usage.local_network` (rejecting unknown keys, empty, control chars, `> 1024` bytes), escaping XML cleanly (`&`, `<`, `>`, `"`, `'`) on all OSes (Linux/Windows/macOS).
- [ ] `GrantTable.missingExceptions(atsDict:)` (`host/core/GrantTable.swift`) and `Grants.seal` (`host/app/Grants.swift`) stop via `fatal` when a `.app` bundle grants an `http://` origin missing from `NSExceptionDomains` while leaving extra exceptions blocked by `NotGranted` (`253`).
- [ ] `models/grants.qnt` (`missingTransportExceptionStopsTest`), `host/tests/GrantsModelTests.swift`, and `host/tests/HttpOriginTests.swift` pass in plain, ASan, and TSan builds.
- [ ] `tests/star/tool/{correctness,perf}.roc` (`transport-hosts` and `max_growth: Linear` over 1..64 hosts), `tests/apps/http` launch checks in `bundle`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity
- https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsallowslocalnetworking
- https://developer.apple.com/documentation/security/preventing-insecure-network-connections
- https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy
- roc-lang/roc: `src/target/mod.zig:180` (`linker_version = "11.0"`), `src/cli/linker.zig` (`-platform_version macos`).
