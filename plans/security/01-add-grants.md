---
title: Add Grants and refuse services an app did not declare
area: security
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Grants.roc, platform/GrantHost.roc, platform/main.roc, platform/Audio.roc, platform/Worker.roc, glue/SwiftGlue.roc, host/roc_swift_abi.h, host/RocGlueCore.swift (new), host/RocGlueWorkers.swift (new), host/RocGlue.swift (removed), host/abi/Runtime.swift, host/core/GrantTable.swift (new), host/core/ServicePolicy.swift (new), host/app/Grants.swift (new), host/app/App.swift, host/app/Host.swift, host/drawing/SurfaceSource.swift (new), host/effects/Effects.swift, host/effects/TempFile.swift (new), host/effects/Http.swift, host/audio/Audio.swift, host/workers/Workers.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/tests/GrantsModelTests.swift, host/tests/ServiceRequestsModelTests.swift, host/tests/HttpOriginTests.swift, models/grants.qnt, models/service_requests.qnt, tests/star/grants/, tests/star/host/Hosted.roc, tests/apps/grants/, examples/http-fetch, examples/workers, examples/file-inspector, examples/starter, examples/, tests/apps/, tests/matrix/, bench/, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, scripts/build.roc, scripts/src/Build.roc, cli/Bundle.roc, scripts/check_all.roc, docs/grants.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/services.adoc, docs/architecture.adoc, docs/extending.adoc]
---

An app exports `grants` beside `main`: the list of optional services it and its dependencies may use. The host reads the list once, before the window opens, and refuses any service request whose kind needs a grant the list lacks. Three services the host already has take a grant here: HTTP, worker tasks and audio. A request to an HTTP origin the app did not list is answered as a failure, and no connection is made.

Today an app exports `main` alone (`platform/main.roc:22-24`) and the host has no notion of permission. `Engine.http` fetches any absolute `http` or `https` URL (`host/effects/Http.swift:76-79`) and follows a redirect to any other (`host/effects/Http.swift:309-323`), so one dependency that builds a request can send the app's data to any server.

This is written on the base "Take roc-signals engine 0.10.0 and own the platform's services" leaves: every effect and command is a service request with a `u16` kind, and the host picks a handler by kind in one table. The grant check sits in that table. It lands right after the engine upgrade so the check is one column in one table rather than spread across legacy opcodes (`FX`, `PORT`, `SAVE`) that the upgrade deletes.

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
	## and port. List at most 64. An empty `origins` list is valid and
	## admits no URLs.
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
	].{
		is_eq : _
	}

	## Check a configuration as the host does at launch, so an `expect` in
	## the app fails `roc test` on any system:
	## `expect Grants.check(grants) == Ok({})`.
	check : Config -> Try({}, Problem)
}
```

The names and the origin grammar are the Windows ones (`roc-native-windows/platform/Grants.roc`), so an app's `grants` reads the same on both platforms. Like Windows, macOS uses grant-driven registration so the linker drops every optional service the app did not grant, while keeping validation 100% pure in Roc.

`roc-lang/roc` already links symbol-ABI platform archives lazily (`.lazy_platform_archives = true` in `src/cli/main.zig` for both LLVM release builds and dev builds, and in `src/cli/fast_dev_link.zig`) and always passes `-dead_strip` to `ld64.lld` (`src/cli/linker.zig:673`); it does not pass `-force_load` for `roc-native-macos`. `scripts/src/Build.roc` also compiles Swift with `-Xfrontend -disable-force-load-symbols` and `-Xfrontend -disable-autolink-frameworks`. The reason a `Grants.none` app like `examples/counter/counter` currently links roughly 900 KB of unused host code (Audio, HTTP, Workers, Metal) is the host's own static reference graph in `Host.swift`, `Effects.swift`, and `Spec.swift`, not `-force_load`.

Breaking those static references lets `ld64.lld` dead-strip every ungranted service `.o` file from `libhost.a` while preserving two properties that differ from Windows:

- Validation stays pure in Roc: Windows validates a grant in a Rust crate (`roc-native-windows/host/crates/host-policy/src/http.rs`), whereas here the grammar lives in `platform/GrantHost.roc` as a pure function (`->`), so `Grants.check` runs in `roc test` and `roc-star` on any OS. Each `GrantHost.Grant` carries both its pure grant data and a `register! : () => {}` thunk, and `Grants.check` / `GrantHost.seal` inspect only the pure data.
- Shipped binaries keep the core spec driver ("test what you fly"): `Spec.swift` stays linked in every app binary so `macos.roc test` tests the exact executable an author ships, while service-specific spec steps attach through `ServiceRegistry` and dead-strip alongside ungranted services.

Two upstream `roc-lang/roc` linker improvements remain tracked as compiler follow-ups per `AGENTS.md` without blocking this plan: passing `-dead_strip_dylibs` in `src/cli/linker.zig` (`discoverAndLinkFrameworks`) so unused sysroot `.tbd` framework `LC_LOAD_DYLIB` entries drop alongside dead-stripped `.o` files (negligible disk cost at ~100 bytes per load command since Apple frameworks live in the dyld shared cache, though dropping them also avoids dyld init work), and Mach-O local symbol stripping for `--opt=size` release links (saving 400 KB+ of `__LINKEDIT`).

An ungranted HTTP request answers `Network` with a fixed sentence, as it does on Windows (`roc-native-windows/host/src/effects/http.rs:582-586`). "Give HTTP a `NotGranted` tag, header rules and redirects a spec can drive" gives it a tag of its own, after "Give HTTP typed failures and a per-request body bound" has reshaped the failure union, so the union changes once.

## Host work

### Roc

`platform/GrantHost.roc` is not exposed by the platform, as `Hosted.roc` is not, so app code can neither build a `Grant`, read one, nor invoke a hosted registration symbol directly. It holds the opaque `Grant` and `Config` types (`::`), the origin grammar, `seal : Config -> Try(List(U8), Problem)`, `register! : Config => {}`, and `explain : Problem -> Str`. Each `GrantHost.Grant` pairs its pure grant data with a `register! : () => {}` thunk that calls that service's hosted registration symbol (`roc_grant_register_http`, `roc_grant_register_workers`, `roc_grant_register_audio`, bound in `platform/main.roc`'s `hosted` block). `Grants.check` calls `GrantHost.seal(config).map_ok(|_| {})` and never touches the `register!` thunks, so there is one 100% pure (`->`) validation path for both `roc test` and runtime sealing.

The origin grammar matches Windows with strict validation at the door. The scheme is `http` or `https` in any ASCII case, followed by `://`. No authority extras or suffixes are allowed: no userinfo (`@`), no path (`/`, including a bare trailing `/` like `https://example.com/`), no query (`?`), no fragment (`#`), no percent-encoding (`%`), and no whitespace, NUL, or control/non-ASCII bytes.

The host is either a strict dotted IPv4 address of four decimal parts `0..255` with no leading zeros (`0177.0.0.1`, `127.1`, `0x7f000001`, `2130706433` are `NotAnOrigin`), or an ASCII DNS name (after stripping at most one trailing `.`, 1..253 bytes total, dot-separated labels of 1..63 bytes matching `[A-Za-z0-9]` at start/end and `[A-Za-z0-9-]` inside, with a non-all-digit final label so numeric IPv4 shorthands cannot pose as DNS names). IPv6 brackets (`[`, `]`, `:`), leading dots, and double dots (`..`) are `NotAnOrigin`.

The port is an optional `:<digits>` (`1..65535`, no leading zeros so `:0` and `:080` are `NotAnOrigin`); an omitted port canonicalizes to `80` for `http` and `443` for `https`. Scheme and host are lower-cased, one trailing dot is dropped, and the canonical port is written out. `origins` accepts `0..64` entries (`origins: []` is valid and seals to 0 admitted origins, while still counting as the single `Grants.http` entry). Duplicate canonical origins within one `Grants.http` call are checked in O(N) via a `Dict` (`RepeatedOrigin`); more than 64 is `TooManyOrigins`; a feature listed twice in `Grants.use` is `ListedTwice` (checked via a `Dict`). No wildcard origins exist in `Grants.http`.

The platform root requires `grants : Grants.Config` and provides two entry points (with glue regenerated via `blueprint run build -- glue`):

- `roc_engine_grants : () -> List(U8)` (pure, same shape as `roc_engine_keys` at `platform/main.roc:117-118`): answers byte `0` followed by the sealed table, or byte `1` followed by the UTF-8 sentence from `explain`. The table is `n:u32 (feature:u8 len:u32 body)*` in ascending feature order, and the HTTP body is `n:u32 (secure:u8 host:str port:u16)*` in canonical form.
- `roc_engine_register_grants! : () => {}` (effectful): runs each grant's `register!` thunk from `grants`, invoking only the `roc_grant_register_*` hosted symbols whose builders appear in the app's `grants` configuration. Unused thunks are dead-stripped by Roc and `ld64.lld`, so `libhost.a` members for ungranted services are never linked into the app binary.

The table is its own entry point and is not a declaration section. A declaration is read each time an instance starts, from `main`. The seal and registration must happen once for the process, before `main` is evaluated at all.

### The seal

`GrantTable` (an immutable, `Sendable`, AppKit-free struct in `host/core/GrantTable.swift`) decodes the sealed bytes and implements `admits(url:)`. `Grants` (`host/app/Grants.swift`) orchestrates sealing and one-time service registration on `@MainActor`:

- `Grants.seal` runs on `@MainActor` in `applicationDidFinishLaunching`, before the first `Host` is created (`host/app/App.swift:23-38`), so before `roc_engine_keys` and the mount.
- It calls `roc_engine_grants` first. On byte `1` it stops with `fatal` and the sentence, for example `grants entry 1, Grants.http, cannot be sealed: "https://api.github.com/repos" is not an exact origin; write a scheme, a host and an optional port, such as "https://api.github.com"`.
- On byte `0` it decodes the table and stores both the raw sealed bytes and the decoded `GrantTable` once. An unknown feature number, duplicate/out-of-order feature, invalid UTF-8, or trailing bytes is a fatal error, as an unknown declaration section is (`host/app/Boot.swift:35-39`). Nothing writes the value again, so the HTTP transfer queue and worker threads read it without a lock.
- Immediately after `GrantTable` is stored, `Grants.seal` sets a write-once `@MainActor` `sealingActive = true` guard, calls `roc_engine_register_grants!`, and clears `sealingActive = false` (marking registration closed) before any `Host` is constructed.
- Each optional service defines its `@_cdecl("roc_grant_register_<feature>")` entry point in its own `.swift`/`.o` file (`host/effects/Http.swift`, `host/workers/Workers.swift`, `host/audio/Audio.swift`). When called, it verifies `@MainActor` and `sealingActive == true` and registers that service's handler factory into `ServiceRegistry`. Calling any `roc_grant_register_*` after sealing has closed stops via `fatal`; calling one from a worker job fails with `WrongContext` (`254`, never mutating main-actor state).
- On Reload (`host/app/App.swift:76-85`) `Grants.verifyReload()` calls `roc_engine_grants` again and compares the raw sealed bytes byte-for-byte with the sealed ones without re-calling `roc_engine_register_grants!`; if they differ (or return byte `1`), it stops via `fatal("grants cannot change across a reload; restart the app")`. Reload exists only in a bare development program (`host/app/App.swift:91`).

A worker instance never calls either grant entry point. No environment variable, flag or file beside the program is read for grants.

### The check, in the service table

After the upgrade the host reads `SERVICE_FX` and `SERVICE_CMD`, looks the kind up in one table and calls its handler ("Dispatch effects through one table and send every answer from one function" builds `ServiceHandler` / `ServiceRegistry`, and the upgrade keys `ServiceTable` by `u16`). To allow dead-stripping without losing static policy coverage, policy is split cleanly from live handler factories:

- `ServicePolicy` (`[UInt16: Authority]` in `host/core/ServicePolicy.swift`, Foundation-only, zero references to any service implementation) maps every known `SERVICE_FX` and `SERVICE_CMD` kind to its `Authority`.
- `ServiceRegistry` (`host/effects/Effects.swift`) holds the live `ServiceHandler` factories registered at boot: free core handlers (timers, storage, files, window/title) register unconditionally, while optional services (`Http`, `Workers`, `Audio`) register only when their `@_cdecl("roc_grant_register_*")` entry point runs during `Grants.seal`.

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

On dispatch, `ServiceTable` checks `ServicePolicy` first, before any handler runs and before a spec holds the request. An entry cannot be added to `ServicePolicy` without an authority, so adding a service means stating what it needs. `answer` is for a request whose Roc type can say it was refused: any service added later answers its `NotGranted` tag with byte `253` (matching Windows). `stop` is for a command and for a subscription that cannot fail, where a silent skip is the only other choice and is not allowed: `Audio.send needs Grants.audio in the app's grants`. A denied request is answered one main-actor task later through `Host.answer`, as a bad URL is today (`host/effects/Http.swift:134-140`), so a `CANCEL` later in the same batch still wins. Because `ServicePolicy` runs before looking up a handler in `ServiceRegistry`, an ungranted request produces the exact same `NotGranted` or `stop` refusal without linking `Http.o`, `Workers.o`, or `Audio.o` into the binary.

The policy table after this issue:

| Kind | Authority |
|---|---|
| HTTP (1) | `http`, answers `Network("… is not an origin this app grants in Grants.http")` |
| Worker job (8) | `workers`, stops |
| Audio command and its three subscriptions (340–343) | `audio`, stops |
| Timer (3), interval (4), storage reads (2, 17), storage/title commands (102–106), file read/digest/URL (11, 13, 14), file save command (107) | free |

The check is on the main thread, where the batch is read. It is the host's, and `EngineHost.with_service_check` is not used for it: that runs in Roc before a request is sent, and the boundary is enforced on the host's side of it.

Two checks are finer than a kind and stay decoupled from ungranted services:

HTTP origins. `GrantTable.admits(url)` is a pure function in `host/core/GrantTable.swift`. It compares the scheme, the explicit/default port, and the host (lower-cased with at most one trailing dot dropped, rejecting userinfo and non-canonical IPv4 spellings so `http://127.1/` does not match `http://127.0.0.1`).

1. The HTTP handler calls it on the main thread, after `ServicePolicy` passes and before a spec holds the request. It builds the `URL` it will give URLSession, refuses one with a user name or password, and takes the scheme, host and port from that same `URL` (via `NSURL`, as `host/effects/Files.swift:430` reads `path`, adding no symbol to `host/interfaces.json`), so the check and the connection read one parse.
2. `willPerformHTTPRedirection` calls it on the transfer queue (`host/effects/Http.swift:309-323`). If `newRequest.url` is `nil`, has userinfo, or uses a non-`http`/`https` scheme, it fails with the denial sentence. If the redirect has the same canonical origin as the initial request, it is followed up to the existing limit of 20 redirects. If it targets a different origin that is granted in `GrantTable`, `completionHandler(nil)` returns the 3xx response directly to the app without forwarding the first request's headers. Any other redirect origin cancels the transfer and answers the `Network(...)` failure.

Worker declarations. An app that declares tasks with `with_workers` and lacks `Grants.workers` stops when its declarations are read in `Host`/`Boot` using `GrantTable` alone (zero static reference to `Workers.o`), before the window shows: `the app declares worker tasks, which need Grants.workers in its grants`. The `ServicePolicy` entry for kind 8 is the backstop.

"Test what you fly" and spec steps. `Spec.swift` stays linked in every shipped binary so behaviour specs run against the exact executable shipped to users. `Spec.swift` (`setUp` and `perform`) carries zero static references to `HttpService`/`HttpTransport`, `AudioService`, or `Workers`/`WorkPool`: it routes service-specific setup and step verbs (`stub-http`, `fail-http`, `pool`, `workers`, `audio-clock`, and audio steps) through registered handlers' `specStep(_:host:)` hooks in `ServiceRegistry`. A small static verb-to-feature map in `ServicePolicy` lets `Spec.swift` diagnose a spec step whose service was not registered with a clear one-sentence error naming the missing grant (for example, `stub-http needs Grants.http in the app's grants`).

In a spec, a denied request takes its number in the ledger with a new state `denied` (`host/driver/Simulated.swift:15`), so the numbers of later effects do not depend on the grant list. `run-effect` on it fails with a sentence.

### Breaking static reference chains for dead-stripping

`ld64.lld` dead-strips unreferenced `.o` members from `libhost.a` only when no always-linked object holds a static reference into an optional service. Four existing static chains would otherwise pull optional services into every `Grants.none` binary and are broken here:

1. **Runtime allocator and worker hooks (`host/abi/Runtime.swift`)**: `Runtime.swift` must not reference `WorkerContext` or `zl_current()` directly. Instead it defines a `nonisolated(unsafe)` nullable hook table of C function pointers initialized to `nil` in BSS (for worker context lookup, allocation/deallocation routing, and crash unwinding). `roc_alloc`, `roc_dealloc`, `roc_realloc`, and crash paths pay one predicted-not-taken null check when workers are ungranted; `roc_grant_register_workers` populates the hook table once during `Grants.seal`.
2. **Split generated glue (`glue/SwiftGlue.roc`)**: `glue/SwiftGlue.roc` splits `host/RocGlue.swift` into core engine glue (`host/RocGlueCore.swift`) and per-hosted-module glue (`host/RocGlueWorkers.swift`, and analogous files for future hosted modules), updating `scripts/build.roc` and `scripts/src/Build.roc` to emit, check, and typecheck the split files. `RocGlueCore.o` never references `RocHosted` or `roc_task_*`, so apps without `Grants.workers` drop `RocGlueWorkers.o` and `Workers.o`.
3. **Inverted audio surface source registry (`host/drawing/SurfaceSource.swift`)**: `AudioSurfaceSources` is inverted into a small protocol/closure registry in `host/drawing/SurfaceSource.swift` (also introduced on the dispatch seam in `host-refactor/05`). `AudioService` registers its sources in `init` and unregisters them in `teardown()`, removing the direct `AudioSurfaceSources.unregister()` call from `host/effects/Effects.swift`.
4. **Independent temporary-file registry (`host/effects/TempFile.swift`)**: `TempFile` moves out of `host/workers/` into its own `host/effects/TempFile.swift`, so core file/effect teardown never pulls `Workers.o` into a binary.
5. **Mach-O `__DATA,__objc_classlist` file isolation**: `ld64.lld` treats ObjC class metadata in `__DATA,__objc_classlist` as live whenever any symbol in the same `.o` file is referenced. Every optional `@objc` / `NSObject` subclass (`HttpTransport`, `AudioService`, and future optional service delegates) must live in its own `.swift` file, never sharing a translation unit with an always-linked symbol.

Rule for all future M4–M7 gated services (`files`, `tcp`, `sqlite`, `serial`, `hid`, `video`, `telemetry`, `notifications`, `print`, `login_item`, `clipboard`): every gated service follows one recipe so `Host.swift`, `Runtime.swift`, `RocGlueCore.swift`, `Effects.swift`, and `Spec.swift` never statically reference optional services:

1. Add a builder in `platform/Grants.roc`, a feature number, pure sealing body, and `register!` thunk in `platform/GrantHost.roc`, and the `roc_grant_register_<feature>` hosted declaration in `platform/main.roc` (plus a stub in `tests/star/host/Hosted.roc`, and a separate `host/RocGlue<Module>.swift` emitted by `glue/SwiftGlue.roc` if the service adds hosted callbacks).
2. Add the feature decoder in `host/core/GrantTable.swift` and the kind's `Authority` (plus any spec-verb-to-feature entries) in `host/core/ServicePolicy.swift`.
3. Define `@_cdecl("roc_grant_register_<feature>")` and any `@objc`/`NSObject` delegate subclasses inside the service's own `.swift`/`.o` file (obeying Mach-O `__DATA,__objc_classlist` isolation) to register its `ServiceHandler` factory into `ServiceRegistry`, and attach any service-specific spec setup/steps via `ServiceHandler.specStep(_:host:)`.
4. Add the model action in `models/grants.qnt` and a row in the manual's reference.

No framework, library or symbol joins `host/interfaces.json`.

## Modelling

Quint.

`models/grants.qnt` is new and covers the life of the grant table, one-time service registration, and the check at the service table. Its state is the table (`Unsealed`, `Sealing`, `Sealed` with a set of features, or `Refused`), the set of registered services, the windows opened, the engine entry points called, the worker instances running, and for each of four request kinds (one free, one that answers, one that stops, one with no entry) what happened to a request of it. Its actions carry the host's names: `seal`, `registerService`, `registerAfterSeal`, `registerFromWorker`, `refuse`, `openWindow`, `readDeclarations`, `startWorker`, `reload` with the same or a changed list, and `dispatch` of a kind, which ends in `runHandler`, `hold`, `deny` or `stop`. `step` calls each of them directly, as the tooling issue asks. Its invariants:

- `invSealedBeforeFirstWindow`: no window opens and no other engine entry point is called while the table is `Unsealed`, `Sealing`, or `Refused`.
- `invWriteOnce`: once `Sealed`, the table's value and registered service set never change.
- `invRegisterOnlyDuringSeal`: a `roc_grant_register_*` call registers a service only on `@MainActor` while `sealingActive` is true; calling it after sealing stops via `fatal` and calling it from a worker returns `WrongContext` without mutating state.
- `invReloadCannotWiden`: after any run of reloads the table equals the first seal without re-running registration, or the app has stopped.
- `invCheckBeforeHandler`: no handler runs and no spec holds a request whose kind needs a feature outside the table.
- `invEveryKindHasAuthority`: a kind with no entry stops the app, and every entry in `ServicePolicy` is free or names one feature.
- `invWorkerNeverSeals`: a worker instance reads the table and never writes it or registers services.

Witness runs to keep: `sealThenOpenTest`, `malformedStopsBeforeWindowTest`, `registerAfterSealStopsTest`, `reloadWithChangedGrantsStopsTest`, `deniedBeforeSpecHoldsTest`, `declaredWorkersWithoutGrantStopsTest`.

Its checking is replay only: every transition is on the main thread. The transfer queue and worker threads read the sealed value and change nothing, which `invWriteOnce` covers. `host/tests/GrantsModelTests.swift` replays the traces the model generates against `Grants`, `GrantTable`, `ServicePolicy`, and `ServiceRegistry`, restates each witness run as a case of the same name, and runs a seeded walk. It also walks every entry of `ServicePolicy` and fails on one whose authority differs from the manual's reference. The cases that must end in `fatal` run in a child process.

The model also defines `admits`, the origin rule as a pure definition over a scheme, a host and a port. It has no state. "Give HTTP a `NotGranted` tag, header rules and redirects a spec can drive" takes it from here when it adds hops and the grant to `models/http_transfer.qnt`, the model of one request's life, which is where the redirect on the transfer queue against a cancel belongs. Until that issue lands, the redirect rule is covered as a function: `host/tests/HttpOriginTests.swift` checks `admits` and the three redirect outcomes over a table of cases and the hostile spellings `roc-native-windows/host/crates/host-policy/tests/http_policy_model.rs` uses, among them `EXAMPLE.com.`, `127.1`, `0177.0.0.1`, `0x7f000001`, `user:pass@example.com`, `example.com@evil.test`, `[::1]`, port 0 and port 65536.

`models/service_requests.qnt`, which the upgrade writes, gains one action, `deny`: a final frame posted for a request one task later. That model is validated from captures, as the upgrade's issue has it. `deny` is recorded on the main thread through `Observe.transition`, with the request's id and kind, and its delivery is the frame action the model already has, also on the main thread, so it adds no crossing between threads. The captures that hold it come from the denial specs of `examples/http-fetch` (moved into `tests/apps/http` in milestone 4). Its invariants then cover a denial: at most one final frame, nothing after `cancelEffect`, and no frame delivered to a later use of the id. One witness is added, `cancelBeforeDenialDeliveredTest`, and `host/tests/ServiceRequestsModelTests.swift` gains the case of the same name. A spec's ledger number for a denied request joins that model's log, with the invariant that numbering is the same whatever the table holds.

roc-star, one family, `tests/star/grants/`, importing `GrantHost` from the staged copy of `platform/` that "Check pure Roc with roc-star correctness and performance suites" sets up (with `tests/star/host/Hosted.roc` stubbing `roc_grant_register_*`, which `Grants.check` and `GrantHost.seal` never call).

`correctness.roc` has two targets. `grant-origins` generates origin text from parts (scheme spellings, host spellings, ports, and tails such as `/`, `?q`, `#f`, `user@`) and holds these properties:

- canonicalising a canonical origin changes nothing;
- an accepted origin, written back from its canonical form, parses to the same origin;
- two spellings that differ only in case, one trailing dot or a default port have one canonical form, and listing both is `RepeatedOrigin`;
- text with a path, a query, a fragment, a user name, brackets, a non-ASCII byte, a leading-zero address part, port 0 or a port above 65535 is `NotAnOrigin`;
- no text makes the parser crash.

`grant-tables` generates lists of grants and holds: `check` answers `Ok({})` exactly when `seal` answers `Ok(_)`; `Grants.http({ origins: [] })` seals with zero origins and admits nothing; sealed bytes decode back to the same set of features and origins; the bytes are the same for any order of the list; and every `Problem` has an `explain` sentence of one non-empty line.

`perf.roc` has two workloads in a `Star.suite`: parsing one origin over host lengths 16 to 253 bytes, and sealing 1 to 64 origins. Both declare `max_growth: Linear`, so finding a repeated origin uses a `Dict` and never compares every pair.

## Tests

`tests/apps/grants` is a new fixture, after `roc-native-windows/tests/forged-registration/`. Its `src/main.roc` is a control app that checks. Beside it, `forged/` holds five app files that must not: a record shaped like `Config`, a record shaped like `Grant`, a list holding a closure, an app that unwraps a `Grant`, and an app with no `grants` export. The `test` stage runs `roc check` on each and requires the control to pass and the forgeries to fail. `stops/` holds two app files that are run under a one-step spec and must exit with status 1 and their sentence: one declares a worker task with `Grants.none`, and one sends an audio command with `Grants.none`.

The denial is a spec of `examples/http-fetch` (whose denial specs milestone 4 later splits into `tests/apps/http`). It grants `https://example.com` and `http://127.0.0.1:9`, which its existing specs use. A new spec there requests `https://example.org/` and expects the failure text, a new expectation `(expect-denied 1)`, and `(expect-pending-effects 0)`. A second stubs effect 2 after a denied effect 1, which shows the numbering holds. `expect-denied` is added to `cli/Spec.roc` and copied to `scripts/src/Spec.roc`. Nothing in either spec reaches a network.

`expect`s in `platform/GrantHost.roc` pin the exact sealed bytes of one table and the sentence for each `Problem`, as documentation of the format.

**Dead-stripping gate check**: `scripts/check_all.roc` (in the `examples` stage) inspects the linked `Grants.none` binary (`examples/counter/counter`) with `nm -U` and asserts that zero `HttpTransport`/`HttpService`, `AudioService`, or `Workers`/`WorkPool` symbols are linked in, while asserting that `SpecSteps` symbols are present ("test what you fly"). This fails CI immediately if a change accidentally reintroduces a static reference from `Host.swift`, `Effects.swift`, or `Spec.swift` into an optional service.

## Documentation

- `docs/grants.adoc` gains "Select grants", a how-to: export `grants`, list an origin, add `expect Grants.check(grants) == Ok({})`, read the sentence launch prints for a misspelt origin, and see what a request outside the list answers. Its code is `examples/http-fetch`'s `grants` (later updated to `examples/releases` in milestone 4). It links to the reference and to the explanation below and repeats neither.
- `docs/specs.adoc`, "Effects", reference: `expect-denied`, plus the one-sentence failure when a spec invokes a step whose service was not granted.
- `docs/services.adoc` gains "Grants", reference: each builder and what it covers, the origin grammar (including `origins: []` and the limit of 64), each `Problem` with its sentence, and what a request without its grant does for each service (`NotGranted` byte 253 for answer-based services, `fatal` for commands/subscriptions). The sections on `Workers` and on `Audio` in `docs/services.adoc` each name their grant and link there.
- `docs/architecture-services.adoc` gains "Grants", explanation: `roc_engine_grants`, `roc_engine_register_grants!`, `roc_grant_register_*` dead-stripping through lazy `libhost.a` + `-dead_strip`, the four broken static reference chains (`Runtime.swift` nullable C hook table, split `RocGlueCore.swift`/`RocGlueWorkers.swift`, `SurfaceSource.swift` registry inversion, standalone `TempFile.swift`), Mach-O `__DATA,__objc_classlist` file isolation for optional `@objc`/`NSObject` subclasses, why `ServicePolicy` is separate from `ServiceRegistry`, why `Spec.swift` stays in shipped binaries ("test what you fly") while service spec handlers dead-strip, why the table is not a declaration, where the value lives (`GrantTable` / `Grants`), `sealingActive` write-once guard, reload invariance, and why workers never seal. It carries two Mermaid diagrams: the table's states from `Unsealed` through `Sealing` to `Sealed` or `Refused`, and a request's path through `ServicePolicy` and `ServiceRegistry` to a handler, a held effect, a denial or a stop. `docs/architecture.adoc`, "Effects and threads" gains the authority column in its table of kinds, and `docs/architecture-services.adoc`, "HTTP", "URLs and redirects" states the redirect rule.
- `docs/extending.adoc` gains "Put a service behind a grant", a how-to: the four-step recipe above (including `ServicePolicy`, `@_cdecl("roc_grant_register_<feature>")`, `ServiceRegistry`, `specStep`, split glue for hosted modules, and keeping `@objc`/`NSObject` subclasses in their own files for `__DATA,__objc_classlist` dead-stripping).
- Release notes: "Every app exports `grants`. Ungranted optional services are dead-stripped from the app binary while the core spec driver stays linked. `Engine.http` reaches only the origins in `Grants.http`, and a redirect to another origin is no longer followed. Worker tasks need `Grants.workers` and audio needs `Grants.audio`."

## Examples

Every example exports `grants` and lists what it uses when this lands: Music (`examples/starter`) `Grants.audio` and `Grants.workers`, `examples/workers` (later replaced by Mandelbrot in milestone 4) `Grants.workers`, and `examples/http-fetch` (later replaced by Releases in milestone 4) `Grants.http` (`https://example.com` and `http://127.0.0.1:9`, plus `https://api.github.com` once Releases replaces it). An app that uses none of the three writes `Grants.none`, as Counter, To-Do, Contacts, Stopwatch, and `examples/file-inspector` do. An app that later gains a worker task or a sound adds the grant in the change that adds the feature. `cli/Bundle.roc` is regenerated for the starter (`blueprint run check -- tool --update`). Every fixture under `tests/apps/`, every bench harness and every matrix fixture exports `grants` too.

`examples/http-fetch` is the app the how-to starts on (until milestone 4's Releases replaces it with `https://api.github.com` as the live showcase); comments in `src/main.roc` explain why each origin is there, what a request to any other server receives, and how to add a second origin. When "Send a file as an HTTP body and fetch a response body into a file" adds downloads in milestone 6, the file's bytes come from a second origin by redirect, showing the rule at work: the origin joins the list, the redirect is answered as a 3xx, and the app makes the second request itself.

## Decisions

- **Use registration-based dead-stripping while keeping `Grants.check` 100% pure**: Pair pure grant data with a `register! : () => {}` thunk inside opaque `GrantHost.Grant`, exposed via `roc_engine_grants` (pure) and `roc_engine_register_grants!` (called once under `@MainActor`'s `sealingActive` guard). Because `roc-lang/roc` already links symbol-ABI `libhost.a` lazily with `-dead_strip`, splitting `ServicePolicy` from `ServiceRegistry` lets `ld64.lld` drop ungranted service `.o` files while `Grants.check` still runs in `roc test` and `roc-star` on any OS.
- **Break all static reference chains and isolate `__DATA,__objc_classlist` files**: Decouple `Runtime.swift` via a `nonisolated(unsafe)` BSS C-function-pointer hook table populated only by `roc_grant_register_workers`, split `SwiftGlue` into `RocGlueCore.swift` plus per-hosted-module glue (`RocGlueWorkers.swift`), invert `AudioSurfaceSources` into `host/drawing/SurfaceSource.swift`, move `TempFile` into `host/effects/TempFile.swift`, and keep optional `@objc`/`NSObject` classes in dedicated `.swift` files so no always-linked `.o` pins optional services or ObjC class metadata.
- **Keep core `Spec.swift` in every shipped binary ("test what you fly")**: Shipped executables keep `SpecSteps` and core UI/clock spec steps so `macos.roc test` tests the real release binary, while service-specific spec verbs attach via `ServiceHandler.specStep` in `ServiceRegistry` and dead-strip when their service is ungranted.
- **Track upstream linker cleanups separately**: File `-dead_strip_dylibs` (for `discoverAndLinkFrameworks`) and `--opt=size` Mach-O local-symbol stripping against `roc-lang/roc` as follow-up issues per `AGENTS.md` without blocking `Grants`, since unused framework `.tbd` load commands live in the OS dyld shared cache (~100 bytes each).

## Acceptance Criteria

- [ ] `platform/Grants.roc` and `platform/GrantHost.roc` define opaque `Grant`/`Config` (carrying pure grant data plus `register! : () => {}` thunks), `Grants.none`, `Grants.use`, `Grants.http`, `Grants.workers`, `Grants.audio`, pure `Grants.check`, `Problem` (with `is_eq : _`), and `platform/main.roc` provides `roc_engine_grants : () -> List(U8)` and `roc_engine_register_grants! : () => {}` plus hosted `roc_grant_register_{http,workers,audio}` (glue regenerated via `blueprint run build -- glue`).
- [ ] `GrantHost.seal` and `GrantTable.admits` agree on every origin rule (`http`/`https`, strict IPv4 vs DNS labels, ports `1..65535`, empty `origins: []` valid and admitting nothing, max 64 origins, O(N) duplicate detection via `Dict`, canonical lower-cased encoding).
- [ ] `Grants.seal` runs on `@MainActor` before the first `Host` opens, decodes `GrantTable`, and runs `roc_engine_register_grants!` once under `sealingActive` (calling `roc_grant_register_*` after sealing stops via `fatal` and from a worker returns `WrongContext`); `Grants.verifyReload()` checks byte-for-byte equality without re-registering; `ServicePolicy` (`host/core/ServicePolicy.swift`, Foundation-only) maps every kind to `Authority` (`.free` or `.grant(Feature, denied: Denial)` with `NotGranted` byte 253 or `.stop`) independently of `ServiceRegistry`; HTTP redirect rules and `with_workers` declaration check (via `GrantTable` alone) are enforced.
- [ ] `Runtime.swift` uses a `nonisolated(unsafe)` BSS-initialized nullable C-function-pointer hook table populated only by `roc_grant_register_workers`; `glue/SwiftGlue.roc` emits separate `host/RocGlueCore.swift` and `host/RocGlueWorkers.swift` (`RocGlueCore.o` never references `RocHosted` or `roc_task_*`); `AudioSurfaceSources` is inverted into `host/drawing/SurfaceSource.swift` (registered/unregistered by `AudioService`); `TempFile` lives in `host/effects/TempFile.swift`; optional `@objc`/`NSObject` subclasses live in their own `.swift` files for Mach-O `__DATA,__objc_classlist` dead-stripping.
- [ ] `Spec.swift` stays linked in every binary and routes service-specific spec steps through `ServiceRegistry` / `ServiceHandler.specStep` (zero static references to optional service classes), failing with a one-sentence missing-grant error for ungranted service steps; the gate runs `nm -U` on `examples/counter/counter` (`Grants.none`) confirming zero `HttpTransport`/`HttpService`, `AudioService`, or `Workers`/`WorkPool` symbols and confirming `SpecSteps` is present.
- [ ] `models/grants.qnt` (including `sealingActive` and `invRegisterOnlyDuringSeal`) and `models/service_requests.qnt` (`deny` action) pass `quint test`, `quint run`, `host/tests/GrantsModelTests.swift`, `host/tests/ServiceRequestsModelTests.swift`, `host/tests/HttpOriginTests.swift`, and capture validation on `examples/http-fetch`.
- [ ] `tests/star/grants/{correctness,perf}.roc` pass all origin/table properties and `max_growth: Linear` benchmarks; `tests/apps/grants` control/forged/stop checks and `(expect-denied ...)` specs in `examples/http-fetch` pass; all examples, fixtures, bench harnesses, and `cli/Bundle.roc` export `grants`.
- [ ] `blueprint run check` (every stage) and `blueprint run docs` (`docs/grants.adoc`, `docs/services.adoc`, `docs/specs.adoc`, `docs/architecture.adoc`, `docs/architecture-services.adoc`, `docs/extending.adoc`) pass.

## References

- `roc-native-windows`: `docs/security.adoc` ("Declare grants before the first window opens", "Choose a network grant"), `docs/architecture.adoc` ("Authority at the application boundary", "Link native features at startup"), `platform/Grants.roc`, `platform/GrantHost.roc`, `platform/ProgramCore.roc:140-144` (`with_service_check`, used there for worker names), `host/src/grants.rs`, `host/crates/host-policy/src/grants.rs`, `host/crates/host-policy/src/http.rs`, `host/crates/host-policy/tests/http_policy_model.rs`, `host/src/effects/http.rs`, `tests/forged-registration/`, `tests/star/charts/correctness.roc`, `tests/star/charts/perf.roc`, `scripts/build.roc:571-573`.
- `roc-native-windows/models/http_policy.qnt` and `roc-native-windows/models/README.md`, as precedent for the origin invariants and for tying a model to a host test.
- roc-lang/roc: `src/cli/main.zig` (`.lazy_platform_archives = true`), `src/cli/fast_dev_link.zig`, and `src/cli/linker.zig` (`-dead_strip`, `discoverAndLinkFrameworks`).
- https://lukewilliamboswell.github.io/roc-star/api/ (`Fuzz.target_with`, `Bench.workload`, `Star.suite`)
- https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/urlsession(_:task:willperformhttpredirection:newrequest:completionhandler:)
