---
title: Write App Transport Security exceptions and usage strings from macos.json
area: security
kind: tooling
size: M
depends_on: ["Add Grants and refuse services an app did not declare", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/Meta.roc, cli/App.roc, cli/MacOS.roc, host/Grants.swift, host/tests/GrantsModelTests.swift, host/tests/HttpOriginTests.swift, models/grants.qnt, tests/star/tool/, tests/apps/http, scripts/bundle.roc, docs/tool.adoc, docs/grants.adoc, docs/architecture-services.adoc, docs/ui.adoc]
---

An app author names in `macos.json` the hosts the app reaches over plain HTTP and the sentence macOS shows when it asks a person for consent, and the tool writes both into `Info.plist`. Today the tool writes nine fixed keys and three optional ones (`cli/App.roc:330-355`) and has no way to say either.

Plain HTTP probably does not work at all today. The manual says any absolute `http` URL is fetched (`docs/architecture.adoc`, "HTTP", "URLs and redirects"), but App Transport Security requires HTTPS of every URLSession load in an app linked against the macOS 10.11 SDK or later, and Roc's linker records macOS 11.0 as the SDK of every program (roc-lang/roc `src/target/mod.zig:180`, passed as `-platform_version macos` in `src/cli/linker.zig`). Nobody has measured it: every HTTP spec holds its request, so none reaches URLSession (`host/Simulated.swift:64-76`).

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

`insecure_http_hosts` lists at most 64 hosts the app may load over `http://`. Each is an ASCII DNS name or an IPv4 address, with no scheme, port or path. The tool writes one `NSExceptionDomains` entry per host with `NSExceptionAllowsInsecureHTTPLoads` true, under `NSAppTransportSecurity`. Apple's documentation says that from macOS 14 an IP address needs its own entry there. "Give HTTP a `NotGranted` tag, header rules and redirects a spec can drive" names the same field, and this issue is where it is built.

`usage` holds the sentences macOS shows in a consent alert. This issue adds one key, `local_network`, written as `NSLocalNetworkUsageDescription`. From macOS 15 an app's first connection to an address on the local network raises that alert, and the sentence tells the person why. A later feature that needs consent, such as a microphone, adds its key to the same object.

Windows has no counterpart. Its `Grants.http` is the whole declaration, because Windows asks nothing more. On macOS the bundle must say these things before the app runs, and `macos.roc build` cannot ask the app: it only writes files and runs `roc`, and `roc` has no command that prints a value an app exports.

## Host work

Measure first, on a Mac, from a built `.app` and from the bare program: a `GET` to `http://example.com/`, to a listener on `http://127.0.0.1:<port>/`, on `http://localhost:<port>/`, and on a local network address. Record which loads App Transport Security refuses and when the local network alert appears. The result decides three things.

1. Whether a loopback origin needs an entry. If it does, the tool writes one for `127.0.0.1` and `localhost` by default, since a loopback server is the common development case.
2. What a bare program can do. It has no `Info.plist`, so it can carry no exception. If plain HTTP to a public host is refused there, the manual says so and points to `roc macos.roc run`, which runs the program inside its `.app`.
3. What the manual's "HTTP" section says about plain HTTP today, which is corrected either way.

`cli/Meta.roc` decodes `insecure_http_hosts` and `usage` once into validated types, with a sentence in `MacOS.explain` for each refusal. `macos.json` values must all be text today (`cli/Meta.roc:78`), so this needs lists and one nested object. "Declare URL schemes and document types in `macos.json`" needs the same, and whichever lands first adds it. `App.info_plist` writes the keys. This is file writing only, so it works on Linux and Windows.

In the host, after the grants are sealed and only when the program runs from an `.app`, `host/Grants.swift` reads `NSAppTransportSecurity` from the bundle's info dictionary on the main thread. For each granted `http://` origin that the measurement showed needs an exception and that has none, the host stops with one sentence: `Grants.http lists http://printer.example.com, which App Transport Security refuses; add "printer.example.com" to insecure_http_hosts in macos.json`. An exception with no matching origin is left alone, because the grant is the narrower of the two. The comparison is a pure function of the sealed table and a dictionary, `GrantTable.missingExceptions`, so a unit test calls it with no bundle.

Nothing joins `host/interfaces.json`: the dictionary is read through `NSBundle`, which the host already uses.

## Modelling

Quint. This issue adds no state machine: the cross-check is one pass over two values that are fixed before the window opens. It becomes one more way the `seal` action of `models/grants.qnt` can end in `refuse`, which `invSealedBeforeFirstWindow` already covers, with a witness `missingTransportExceptionStopsTest`. That model stays replay only: every transition is on the main thread. `host/tests/GrantsModelTests.swift` gains the case of the same name, and `host/tests/HttpOriginTests.swift` gains plain cases for `missingExceptions`: an `http://` origin with and without its entry, an `https://` origin, and an entry with no origin.

roc-star. `tests/star/tool/correctness.roc` gains a target, `transport-hosts`, over generated host text and usage sentences. Its properties:

- a host `Meta` accepts is a host `Grants.http` accepts inside an origin, with the same canonical form, so the two grammars cannot drift apart;
- text with a scheme, a port, a path, a space or a non-ASCII byte is refused, and so is a 65th host;
- every accepted host appears exactly once in the plist, and a plist written with neither field is byte-identical to the one written today;
- a usage sentence holding `&`, `<` or `>` appears escaped.

`tests/star/tool/perf.roc` gains one workload: `Meta.from_json` followed by `App.info_plist` over 1 to 64 hosts, with `max_growth: Linear`.

## Tests

`expect`s in `cli/Meta.roc` pin one accepted file and the sentence for each refusal, and `expect`s in `cli/App.roc` pin the exact plist text for one host and one usage sentence.

The launch check has the host tests above and one run in the gate's `bundle` stage. `tests/apps/http` grants `http://127.0.0.1:9` and gains a `macos.json` that lists the host. The stage builds its `.app` twice, with the file and with the host removed from it, and the second must stop with the sentence. No request is made, so the gate needs no network.

The measurement is recorded in the pull request with the macOS version it ran on. If it shows that a loopback listener loads, `tests/apps/http` gains a spec against a listener the gate starts, using the live HTTP that "Fire due timers when a spec's clock advances, and run chosen effects live" adds.

## Documentation

- `docs/tool.adoc`, "Commands", "`macos.json`", reference: both fields, their limits and the sentence for each refusal.
- `docs/grants.adoc`, "Select grants", how-to: one step for an app that grants an `http://` origin (add the host to `insecure_http_hosts`, and what launch prints when it is missing), and one for an app that reaches a local address (`usage.local_network`).
- `docs/ui.adoc`, "Grants", reference: the `http` entry says an `http://` origin also needs its host in `macos.json`, and links to the metadata table.
- `docs/architecture-services.adoc`, "HTTP", "URLs and redirects", explanation: what App Transport Security allows, from the measurement, and what a bare program can load.
- Release notes: "An app that grants an `http://` origin lists its host in `insecure_http_hosts` in `macos.json`."

## Examples

This ships with a fixture and no example. None of the nine apps uses plain HTTP or reaches a device on the local network: Releases (`examples/releases`) talks to `https://api.github.com` alone. The fixture is `tests/apps/http`, whose loopback origin is the case the fields exist for, and it is the only app here with `insecure_http_hosts` in its `macos.json`.

If an app that talks to a local device joins the set later, its `macos.json` lists the device's host and a `usage.local_network` sentence, with a comment in its `grants` that points at both.

## Open questions

- Whether to accept `http://` origins in `Grants.http` at all. I recommend keeping them, as Windows does, with this cross-check, since a device on a local network often has no certificate.
- Whether to offer `NSAllowsLocalNetworking` as one switch in place of per-address entries. I recommend per-address entries only. They name what the app reaches, as the grant does.

## References

- https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity
- https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsallowslocalnetworking
- https://developer.apple.com/documentation/security/preventing-insecure-network-connections
- https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy
- roc-lang/roc: `src/target/mod.zig:180` (`linker_version = "11.0"`), `src/cli/linker.zig` (`-platform_version macos`, with the deployment version as the SDK version).
