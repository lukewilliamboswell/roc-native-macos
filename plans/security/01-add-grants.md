---
title: Add Grants and refuse services an app did not declare
area: security
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, platform/Audio.roc, platform/Worker.roc, host/roc_swift_abi.h, host/RocGlue.swift, host/Grants.swift, host/App.swift, host/Effects.swift, host/Http.swift, host/Audio.swift, host/Workers.swift, host/Simulated.swift, host/tests/GrantsModelTests.swift, host/tests/ServiceRequestsModelTests.swift, host/tests/HttpOriginTests.swift, models/grants.qnt, models/service_requests.qnt, tests/star/grants/, tests/apps/grants/, tests/apps/http, tests/apps/, tests/matrix/, bench/, examples/releases, examples/starter, examples/mandelbrot, examples/, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, cli/Bundle.roc, scripts/check_all.roc, docs/grants.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/ui.adoc, docs/architecture.adoc, docs/contributing.adoc]
---

An app exports `grants` beside `main`: the list of optional services it and its dependencies may use. The host reads the list once, before the window opens, and refuses any service request whose kind needs a grant the list lacks. Three services the host already has take a grant here: HTTP, worker tasks and audio. A request to an HTTP origin the app did not list is answered as a failure, and no connection is made.

Today an app exports `main` alone (`platform/main.roc:22-24`) and the host has no notion of permission. `Engine.http` fetches any absolute `http` or `https` URL (`host/Http.swift:76-79`) and follows a redirect to any other (`host/Http.swift:309-323`), so one dependency that builds a request can send the app's data to any server.

This is written on the base "Take roc-signals engine 0.10.0 and own the platform's services" leaves: every effect and command is a service request with a `u16` kind, and the host picks a handler by kind in one table. The grant check sits in that table.

## Proposed API

An app's header and its declaration:

```roc
app [main, grants] { pf: platform "…" }

import pf.Grants

grants = Grants.use([
	Grants.http({ origins: ["https://api.github.com"] }),
	Grants.workers,
])
```

An app that needs no optional service writes `grants = Grants.none`.

```roc
## Declare which optional services your app and its dependencies can use.
##
## Every app exports `grants : Grants.Config` beside `main`. The host reads
## it once, before the window opens, and nothing widens it afterwards.
Grants := [].{

	## One permission. Only this module's functions build one.
	Grant : GrantHost.Grant

	## The type of the `grants` value an app exports.
	Config : GrantHost.Config

	## Grant nothing. Controls, drawing surfaces, timers, storage and
	## packaged assets need no grant.
	none : Config

	## Grant each listed permission. A permission listed twice stops the app
	## at launch, whatever its arguments.
	use : List(Grant) -> Config

	## Let `Engine.http` reach exactly the `origins` listed. An origin is
	## `http` or `https`, an ASCII DNS name or an IPv4 address, and an
	## optional port, such as `"https://api.example.com"`; an omitted port
	## is the scheme's default. It covers every path at that scheme, host
	## and port. List at most 64.
	##
	## A request to any other origin fails before a connection opens. A
	## redirect within one origin is followed; a redirect to another
	## granted origin answers the 3xx response; a redirect to any other
	## origin fails.
	http : { origins : List(Str) } -> Grant

	## Run the tasks the app declares with `with_workers` on background
	## Roc workers.
	workers : Grant

	## Play packaged tracks and files the app already holds.
	audio : Grant

	## Why a configuration cannot be sealed. `entry` counts from 1.
	Problem : [
		ListedTwice({ entry : U64, grant : Str }),
		TooManyOrigins({ entry : U64, count : U64 }),
		NotAnOrigin({ entry : U64, origin : Str }),
		RepeatedOrigin({ entry : U64, origin : Str }),
	]

	## Check a configuration as the host does at launch, so an `expect` in
	## the app fails `roc test` on any system:
	## `expect Grants.check(grants) == Ok({})`.
	check : Config -> Try({}, Problem)
}
```

The names and the origin grammar are the Windows ones (`roc-native-windows/platform/Grants.roc`), so an app's `grants` reads the same on both platforms. Two things underneath differ.

A Windows grant wraps its own hosted registration function, which a startup pass runs (`roc-native-windows/platform/GrantHost.roc:12-31`, `roc-native-windows/host/src/grants.rs`). Here a grant is plain data in an opaque type, and the platform root hands the host the checked table through one pure entry point. Windows needs the registration functions so its linker can drop a service the app did not grant. Roc's macOS link cannot: it loads every member of `libhost.a` with `-force_load` and links every framework stub in the sysroot (roc-lang/roc `src/cli/linker.zig`, `appendPlatformFile` and `discoverAndLinkFrameworks`). This platform's page entry points are also pure, and its hosted functions are refused outside a worker job (`docs/architecture.adoc`, "Hosted effects").

Windows validates a grant in the host, in a Rust crate (`roc-native-windows/host/crates/host-policy/src/http.rs`). Here the grammar lives in `platform/GrantHost.roc` as a pure function, so it runs in `roc test` and in a roc-star campaign on any system, and it gives authors `Grants.check`, which Windows cannot offer. The host keeps the half that must sit beside the connection: matching a request's URL against the sealed list.

An ungranted HTTP request answers `Network` with a fixed sentence, as it does on Windows (`roc-native-windows/host/src/effects/http.rs:582-586`). "Give HTTP a `NotGranted` tag, header rules and redirects a spec can drive" gives it a tag of its own, after "Give HTTP typed failures and a per-request body bound" has reshaped the failure union, so the union changes once.

## Host work

### Roc

`platform/GrantHost.roc` is not exposed by the platform, as `Hosted.roc` is not, so app code can neither build a `Grant` nor read one. It holds the opaque `Grant` and `Config`, the origin grammar, `seal : Config -> Try(List(U8), Problem)` and `explain : Problem -> Str`.

The origin grammar is the Windows one. The scheme is `http` or `https` in any case. The host is an ASCII DNS name (labels of letters, digits and hyphens, 1 to 63 bytes each, 253 in all) or a dotted IPv4 address of four decimal parts with no leading zeros. The port is 1 to 65535. Nothing follows the port: a path, a query, a user name, an IPv6 address and a non-ASCII label are each `NotAnOrigin`. The canonical form is lower case with one trailing dot dropped and the port written out, and two entries with one canonical form are `RepeatedOrigin`.

The platform root requires `grants : Grants.Config` and provides `roc_engine_grants`, a pure `() -> List(U8)` like `roc_engine_keys` (`platform/main.roc:117-118`), so the glue is regenerated with no new shape. Its answer is byte 0 and the sealed table, or byte 1 and the sentence from `explain`. The table is `n:u32 (feature:u8 len:u32 body)*` in ascending feature order, and the HTTP body is `n:u32 (secure:u8 host:str port:u16)*` in canonical form.

The table is its own entry point and is not a declaration section. A declaration is read each time an instance starts, from `main`. The seal must happen once for the process, before `main` is evaluated at all.

### The seal

A new `host/Grants.swift` holds `GrantTable`, an immutable value decoded from the sealed bytes, and `Grants`, the one place that seals it.

- `Grants.seal` calls `roc_engine_grants` on the main thread in `applicationDidFinishLaunching`, before the first `Host` is made (`host/App.swift:23-38`), so before `roc_engine_keys` and the mount.
- On byte 1 it stops with `fatal` and the sentence, for example `grants entry 1, Grants.http, cannot be sealed: "https://api.github.com/repos" is not an exact origin; write a scheme, a host and an optional port, such as "https://api.github.com"`.
- On byte 0 it decodes the table and stores it once. An unknown feature number or trailing bytes is a fatal error, as an unknown declaration section is (`host/Boot.swift:35-39`). Nothing writes the value again, so the HTTP transfer queue and worker threads read it without a lock.
- On Reload (`host/App.swift:76-85`) it calls the entry point again and stops with one sentence if the bytes differ from the sealed ones. Reload exists only in a bare development program (`host/App.swift:91`).

A worker instance never calls the entry point. No environment variable, flag or file beside the program is read for it.

### The check, in the service table

After the upgrade the host reads `SERVICE_FX` and `SERVICE_CMD`, looks the kind up in one table and calls its handler ("Dispatch effects through one table and send every answer from one function" builds that table, and the upgrade keys it by `u16`). Each entry of the table gains an authority, and the lookup checks it before the handler runs and before a spec holds the request:

```swift
enum Authority {
    /// Needs no grant: timers, storage, the title, a read of a file the app holds.
    case free
    /// Needs `feature`. Without it the request gets `denied`.
    case grant(Feature, denied: Denial)
}

enum Denial {
    /// Answer the request with these bytes, the service's own refusal.
    case answer([UInt8])
    /// The request has no error an app could match on: stop with one sentence.
    case stop
}
```

An entry cannot be written without an authority, so adding a service means stating what it needs. `answer` is for a request whose Roc type can say it was refused. A service added later answers its `NotGranted` with byte 253, the byte Windows uses. `stop` is for a command and for a subscription that cannot fail, where a silent skip is the only other choice and is not allowed: `Audio.send needs Grants.audio in the app's grants`. A denied request is answered one main-queue task later through the table's one answer function, as a bad URL is today (`host/Http.swift:134-140`), so a `CANCEL` later in the same batch still wins.

The table after this issue:

| Kind | Authority |
|---|---|
| HTTP (1) | `http`, answers `Network("… is not an origin this app grants in Grants.http")` |
| Worker job (8) | `workers`, stops |
| Audio command and its three subscriptions | `audio`, stops |
| Timer, interval, storage reads and writes, title, file read, digest and URL | free |

The check is on the main thread, where the batch is read. It is the host's, and `EngineHost.with_service_check` is not used for it: that runs in Roc before a request is sent, and the boundary is enforced on the host's side of it.

Two checks are finer than a kind and stay with their service.

HTTP origins. `GrantTable.admits(url)` is a pure function. It compares the scheme, the port and the host as it is written in the URL, lower-cased and with one trailing dot dropped, so `http://127.1/` does not match a grant of `http://127.0.0.1`.

1. The HTTP handler calls it on the main thread, after the table's check and before a spec holds the request. It builds the `URL` it will give URLSession, refuses one with a user name or password, and takes the scheme, host and port from that same `URL`, so the check and the connection read one parse. It reads them through `NSURL`, as `host/Files.swift:430` reads `path`, which adds no symbol to `host/interfaces.json`.
2. `willPerformHTTPRedirection` calls it on the transfer queue (`host/Http.swift:309-323`). The same origin is followed, up to the existing 20. Another granted origin calls `completionHandler(nil)`, which makes URLSession return the redirect response itself, and the app receives the 3xx. Any other origin fails with the sentence. Today any `http` or `https` redirect is followed, so this is a behaviour change, and it matches Windows (`roc-native-windows/host/src/effects/http.rs:312-318`).

Worker declarations. An app that declares tasks with `with_workers` and lacks `Grants.workers` stops when its declarations are read, before the window shows: `the app declares worker tasks, which need Grants.workers in its grants`. The table's entry for kind 8 is the backstop.

In a spec, a denied request takes its number in the ledger with a new state `denied` (`host/Simulated.swift:15`), so the numbers of later effects do not depend on the grant list. `run-effect` on it fails with a sentence.

A feature added later follows one recipe: a builder in `platform/Grants.roc`, a feature number and body in `platform/GrantHost.roc`, a case in the table decoder, the authority on its entries in the service table, an action in `models/grants.qnt`, and a row in the manual's reference.

No framework, library or symbol joins `host/interfaces.json`.

## Modelling

Quint.

`models/grants.qnt` is new and covers the life of the grant table and the check at the service table. Its state is the table (`Unsealed`, `Sealed` with a set of features, or `Refused`), the windows opened, the engine entry points called, the worker instances running, and for each of four request kinds (one free, one that answers, one that stops, one with no entry) what happened to a request of it. Its actions carry the host's names: `seal`, `refuse`, `openWindow`, `readDeclarations`, `startWorker`, `reload` with the same or a changed list, and `dispatch` of a kind, which ends in `runHandler`, `hold`, `deny` or `stop`. `step` calls each of them directly, as the tooling issue asks. Its invariants:

- `invSealedBeforeFirstWindow`: no window opens and no other engine entry point is called while the table is `Unsealed` or `Refused`.
- `invWriteOnce`: once `Sealed`, the table's value never changes.
- `invReloadCannotWiden`: after any run of reloads the table equals the first seal, or the app has stopped.
- `invCheckBeforeHandler`: no handler runs and no spec holds a request whose kind needs a feature outside the table.
- `invEveryKindHasAuthority`: a kind with no entry stops the app, and every entry is free or names one feature.
- `invWorkerNeverSeals`: a worker instance reads the table and never writes it.

Witness runs to keep: `sealThenOpenTest`, `malformedStopsBeforeWindowTest`, `reloadWithChangedGrantsStopsTest`, `deniedBeforeSpecHoldsTest`, `declaredWorkersWithoutGrantStopsTest`.

Its checking is replay only: every transition is on the main thread. The transfer queue and worker threads read the sealed value and change nothing, which `invWriteOnce` covers. `host/tests/GrantsModelTests.swift` replays the traces the model generates against `Grants`, `GrantTable` and the service table, restates each witness run as a case of the same name, and runs a seeded walk. It also walks every entry of the real table and fails on one whose authority differs from the manual's reference. The cases that must end in `fatal` run in a child process.

The model also defines `admits`, the origin rule as a pure definition over a scheme, a host and a port. It has no state. "Give HTTP a `NotGranted` tag, header rules and redirects a spec can drive" takes it from here when it adds hops and the grant to `models/http_transfer.qnt`, the model of one request's life, which is where the redirect on the transfer queue against a cancel belongs. Until that issue lands, the redirect rule is covered as a function: `host/tests/HttpOriginTests.swift` checks `admits` and the three redirect outcomes over a table of cases and the hostile spellings `roc-native-windows/host/crates/host-policy/tests/http_policy_model.rs` uses, among them `EXAMPLE.com.`, `127.1`, `0177.0.0.1`, `0x7f000001`, `user:pass@example.com`, `example.com@evil.test`, `[::1]`, port 0 and port 65536.

`models/service_requests.qnt`, which the upgrade writes, gains one action, `deny`: a final frame posted for a request one task later. That model is validated from captures, as the upgrade's issue has it. `deny` is recorded on the main thread through `Observe.transition`, with the request's id and kind, and its delivery is the frame action the model already has, also on the main thread, so it adds no crossing between threads. The captures that hold it come from the denial specs of `tests/apps/http`. Its invariants then cover a denial: at most one final frame, nothing after `cancelEffect`, and no frame delivered to a later use of the id. One witness is added, `cancelBeforeDenialDeliveredTest`, and `host/tests/ServiceRequestsModelTests.swift` gains the case of the same name. A spec's ledger number for a denied request joins that model's log, with the invariant that numbering is the same whatever the table holds.

roc-star, one family, `tests/star/grants/`, importing `GrantHost` from the staged copy of `platform/` that "Check pure Roc with roc-star correctness and performance suites" sets up.

`correctness.roc` has two targets. `grant-origins` generates origin text from parts (scheme spellings, host spellings, ports, and tails such as `/`, `?q`, `#f`, `user@`) and holds these properties:

- canonicalising a canonical origin changes nothing;
- an accepted origin, written back from its canonical form, parses to the same origin;
- two spellings that differ only in case, one trailing dot or a default port have one canonical form, and listing both is `RepeatedOrigin`;
- text with a path, a query, a fragment, a user name, brackets, a non-ASCII byte, a leading-zero address part, port 0 or a port above 65535 is `NotAnOrigin`;
- no text makes the parser crash.

`grant-tables` generates lists of grants and holds: `check` answers `Ok` exactly when `seal` does; sealed bytes decode back to the same set of features and origins; the bytes are the same for any order of the list; and every `Problem` has an `explain` sentence of one non-empty line.

`perf.roc` has two workloads in a `Star.suite`: parsing one origin over host lengths 16 to 253 bytes, and sealing 1 to 64 origins. Both declare `max_growth: Linear`, so finding a repeated origin uses a `Dict` and never compares every pair.

## Tests

`tests/apps/grants` is a new fixture, after `roc-native-windows/tests/forged-registration/`. Its `src/main.roc` is a control app that checks. Beside it, `forged/` holds five app files that must not: a record shaped like `Config`, a record shaped like `Grant`, a list holding a closure, an app that unwraps a `Grant`, and an app with no `grants` export. The `test` stage runs `roc check` on each and requires the control to pass and the forgeries to fail. `stops/` holds two app files that are run under a one-step spec and must exit with status 1 and their sentence: one declares a worker task with `Grants.none`, and one sends an audio command with `Grants.none`.

The denial is a spec of `tests/apps/http`, the fixture whose screen sends a request to any URL typed into it. It grants `https://example.com` and `http://127.0.0.1:9`, which its three specs already use. A new spec there requests `https://example.org/` and expects the failure text, a new expectation `(expect-denied 1)`, and `(expect-pending-effects 0)`. A second stubs effect 2 after a denied effect 1, which shows the numbering holds. `expect-denied` is added to `cli/Spec.roc` and copied to `scripts/src/Spec.roc`. Nothing in either spec reaches a network.

`expect`s in `platform/GrantHost.roc` pin the exact sealed bytes of one table and the sentence for each `Problem`, as documentation of the format.

## Documentation

- `docs/grants.adoc` gains "Select grants", a how-to: export `grants`, list an origin, add `expect Grants.check(grants) == Ok({})`, read the sentence launch prints for a misspelt origin, and see what a request outside the list answers. Its code is Releases' `grants`. It links to the reference and to the explanation below and repeats neither.
- `docs/specs.adoc`, "Effects", reference: `expect-denied`.
- `docs/ui.adoc` gains "Grants", reference: each builder and what it covers, the origin grammar and the limit of 64, each `Problem` with its sentence, and what a request without its grant does for each service. The sections on workers and on `Audio` each name their grant and link there.
- `docs/architecture-services.adoc` gains "Grants", explanation: the entry point, the sealed bytes, why the table is not a declaration, where the value lives and why workers never seal. It carries two Mermaid diagrams: the table's states from `Unsealed` to `Sealed` or `Refused`, and a request's path through the service table to a handler, a held effect, a denial or a stop. `docs/architecture.adoc`, "Effects and threads" gains the authority column in its table of kinds, and `docs/architecture-services.adoc`, "HTTP", "URLs and redirects" states the redirect rule.
- `docs/contributing.adoc` gains "Put a service behind a grant", a how-to: the recipe above.
- Release notes: "Every app exports `grants`. `Engine.http` reaches only the origins in `Grants.http`, and a redirect to another origin is no longer followed. Worker tasks need `Grants.workers` and audio needs `Grants.audio`."

## Examples

Every one of the nine apps exports `grants` and lists what it uses when this lands: Music (`examples/starter`) `Grants.audio` and `Grants.workers`, Mandelbrot (`examples/mandelbrot`) `Grants.workers`, Releases (`examples/releases`) `Grants.http`. An app that uses none of the three writes `Grants.none`, as Counter and To-Do do. An app that later gains a worker task or a sound adds the grant in the change that adds the feature. `cli/Bundle.roc` is regenerated for the starter. Every fixture under `tests/apps/`, every bench harness and every matrix fixture exports `grants` too.

Releases is the app the how-to is written on. It reaches one origin, `https://api.github.com`, so its `grants` is the smallest real list. The comments above that line in `src/main.roc` say why the origin is there, what a request to any other server receives, and what to change to add a second origin. When "Send a file as an HTTP body and fetch a response body into a file" adds downloads, the file's bytes come from a second origin by redirect, and the reader sees the rule at work: the origin joins the list, the redirect is answered as a 3xx, and the app makes the second request itself. `examples/releases/README.md` keeps its short "What the app may do" and links to "Select grants".

A request to an ungranted origin is not something a finished app shows, so that case lives in the fixture `tests/apps/http`.

## Open questions

- Whether this lands with the engine upgrade or after it. I recommend after it, as the first issue that follows. Before the upgrade the check would be written three times over code the upgrade deletes: the `FX` switch (`host/Effects.swift:11-14`), the `PORT` and `SAVE` opcodes (`host/Host.swift:373-392`), and the port table (`host/Ports.swift:99-102`). Inside the upgrade it would put a behaviour change into a diff whose value is that every re-recorded spec is a pure migration. After it, the check is one column in one table, and none of the issues that depend on this one is held back, because each of them needs service requests too.
- Plain data or registration functions. I recommend plain data, for the reasons above. If Roc's macOS link later loads `libhost.a` lazily, each builder can gain a reference to its feature's symbol without changing an app.
- `Grants.workers`. An app already names its tasks in `with_workers`, so the grant adds no information the host lacks. I recommend keeping it, as Windows does. With the check in the table it costs one row, an app's `grants` then reads the same on both platforms, and the worker modules and their documentation are ported without a difference to explain. `Grants.audio` is not in question: after the upgrade audio declares nothing in `main`.
- A wildcard origin. I recommend none, as on Windows. A general network tool can use a wildcard endpoint in `Grants.tcp` when that exists.
- Redirects across origins. Fetch follows them and Windows does not. I recommend the Windows rule, so an app's headers never reach a second origin and both platforms behave alike.

## References

- roc-native-windows: `docs/security.adoc` ("Declare grants before the first window opens", "Choose a network grant"), `docs/architecture.adoc` ("Authority at the application boundary", "Link native features at startup"), `platform/Grants.roc`, `platform/GrantHost.roc`, `platform/ProgramCore.roc:140-144` (`with_service_check`, used there for worker names), `host/src/grants.rs`, `host/crates/host-policy/src/grants.rs`, `host/crates/host-policy/src/http.rs`, `host/crates/host-policy/tests/http_policy_model.rs`, `host/src/effects/http.rs`, `tests/forged-registration/`, `tests/star/charts/correctness.roc`, `tests/star/charts/perf.roc`, `scripts/build.roc:571-573`.
- `roc-native-windows/models/http_policy.qnt` and `roc-native-windows/models/README.md`, as precedent for the origin invariants and for tying a model to a host test.
- roc-lang/roc: `src/cli/linker.zig` (`-force_load` for a macOS platform archive, every sysroot framework stub linked).
- https://lukewilliamboswell.github.io/roc-star/api/ (`Fuzz.target_with`, `Bench.workload`, `Star.suite`)
- https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/urlsession(_:task:willperformhttpredirection:newrequest:completionhandler:)
