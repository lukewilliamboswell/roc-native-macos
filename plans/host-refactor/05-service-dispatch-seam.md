---
title: Dispatch effects through one table and send every answer from one function
area: host-refactor
kind: refactor
size: S
depends_on: ["Move the host's Swift files into directories by concern"]
needs_roc_signals_release: no
touches: [host/effects/Effects.swift, host/effects/Http.swift, host/effects/Files.swift, host/drawing/SurfaceSource.swift, host/audio/Audio.swift, host/audio/AudioSurfaceSources.swift, host/workers/Workers.swift, host/driver/Simulated.swift, host/driver/Spec.swift, host/app/App.swift, host/app/Host.swift, docs/architecture.adoc, docs/architecture-services.adoc, docs/extending.adoc, host/tests/ServiceTableTests.swift (new)]
---

The host has one place that maps an effect's kind to the code that serves it, and one function through which every answer goes back to the engine. Today `Host.effect` is a switch over 18 kinds (`host/effects/Effects.swift:8-50`), `cancelEffect` asks six owners in turn whether an id is theirs (`host/effects/Effects.swift:54-61`), and `teardownEffects` stops each by name (`host/effects/Effects.swift:64-72`). Answers are sent from where they are produced: 15 calls of `send(EngineInstance.effectNode, id, …)` in 6 files, and a separate path for a work answer that carries files (`host/workers/Workers.swift:1070`). `stop()` and `retire()` each invalidate the timers a second time after `teardownEffects` has done it (`host/app/App.swift:100-101`, `114-115`).

"Take roc-signals engine 0.10.0 and own the platform's services" replaces the `FX` opcode with service requests: a `u16` kind, a handle list, and one envelope around every answer that says whether it is the last. This issue creates that dispatch seam first, so the engine upgrade changes one table's key type and one function's body. It moves no state out of `Host` and restructures nothing inside `Http.swift`, `Files.swift`, `Ports.swift` or `Workers.swift`, because the upgrade rewrites those and deletes `Ports.swift`.

## Host work

```swift
protocol ServiceHandler: AnyObject {
    /// The request kinds this handler serves.
    var kinds: [UInt8] { get }
    /// A request: start `id`. The reader is at the request's operands.
    func start(id: UInt32, kind: UInt8, _ r: inout Reader)
    /// CANCEL: true when `id` was this handler's. Nothing it would have
    /// answered reaches the engine afterwards.
    func cancel(_ id: UInt32) -> Bool
    /// Quit or reload: stop everything in flight.
    func teardown()
    /// Whether a spec holds this kind for its steps to answer.
    func holds(_ kind: UInt8) -> Bool
    /// Perform a service-specific spec setup line (`k == 0`) or step (`k >= 1`),
    /// or return `nil` if `line.verb` belongs to another handler or core `Spec`.
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed?
}

extension ServiceHandler {
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? { nil }
}
```

`ServiceRegistry` (`host/effects/Effects.swift`) holds the registered handler factories (`(Host) -> ServiceHandler`) that `Host` instantiates when building `handlers: [ServiceHandler]` and `serviceTable: [UInt8: ServiceHandler]` in its initialiser. In this issue all seven existing handlers register at startup through `ServiceRegistry` (preserving today's behaviour), establishing the seam that M3's `Grants` will drive via `roc_grant_register_*` so `Host.swift` and `Spec.swift` carry zero static references to optional service classes and `ld64.lld` can dead-strip ungranted services from `libhost.a`.

Registering two handlers for the same `kind` is a fatal error checked at table construction (`ServiceTableTests.swift` asserts this). `effect` looks `kind` up in O(1) via `serviceTable`; a `kind` with no handler calls `fatal("effect kind \(kind) is not supported by this host")`, matching today. `cancelEffect` asks `cancelHeld(id:)` first, then walks `handlers` in today's order (`timers`, `files`, `work`, `ports`, `http`) stopping at the first `true`. `teardownEffects` calls `teardown()` on every handler once, removing the duplicate timer loops from `stop()` and `retire()`.

To keep `Effects.swift` free of static references into optional services, `AudioSurfaceSources` is inverted into a small protocol/closure registry in `host/drawing/SurfaceSource.swift` (holding no reference to `AudioService` or `AudioAnalysis`). `AudioService` registers its surface sources during initialization and unregisters them inside `AudioService.teardown()`, removing the direct `AudioSurfaceSources.unregister()` call from `teardownEffects` (`host/effects/Effects.swift:71`).

`Spec.swift` (`setUp` and `perform`) routes service-specific spec setup and step verbs through `handlers` via `specStep(_:host:)` before failing on an unknown verb, keeping core UI/window/clock steps in `Spec.swift` while allowing optional service spec verbs (`stub-http`, `fail-http`, `pool`, `workers`, `audio-clock`, and audio steps) to move with their handlers.

The handlers are thin wrappers in this issue. Each holds the `Host` and calls the method that serves the kind today (`startHttp`, `fileEffect`, `startWork`, `ports.call`, `ports.subscribe`, and the timer and storage cases). The seven handlers cover all 18 kinds: timers (3, 4), HTTP (1), storage reads (2, 17), files (11, 13, 14), work (8), ports (9, 10), and the unsupported-in-macOS subscriptions (5, 6, 7, 16, 18, 20, 22; consuming the string operand with `_ = r.str()` on kinds 16 and 18 so the `Reader` position stays valid for any remaining batch commands). The state stays where it is until "Move each service's state into its handler, and make a request one task".

Every answer goes through one function on `Host`:

```swift
/// Send an answer for request `id`. `last` is false for an interval's
/// tick, a progress report and a subscription's value.
func answer(_ id: UInt32, _ payload: [UInt8], last: Bool, as kind: Bench.Kind = .event)
```

Its body is `send(EngineInstance.effectNode, id, payload, as: kind)`, and the 15 call sites become calls of it. A work answer with files gets a second form, `answer(_:record:handles:last:)`, whose body is today's `apply(engine.files(…))`. `last` is unused in this issue; it becomes the `terminal` byte of the upgrade's envelope, and each site states it now (`last: false` for interval ticks, HTTP progress, and port subscriptions; `last: true` for one-shot timers, storage reads, HTTP completions/failures, file results, worker results, and port calls). Both `answer` methods preserve `send`'s `!halted && !engine.dropped` guard so answers after stop/reload are dropped.

`hold` (`host/driver/Simulated.swift:64-76`) asks the handler's `holds` in place of its literal `case 1`, `3` and `4`.

The commands with their own opcodes (`NAV` 15, `STORAGE` 16, `TITLE` 17, `PORT` 19, `SAVE` 20; `host/app/Host.swift:373-391`) stay in the batch loop. The upgrade turns them into command kinds and gives `ServiceHandler` a `command` method.

Everything here runs on the main thread. A transfer or a file operation that finishes on another thread hops to the main queue before it calls `answer`, as each does before `send` today, and so does a worker job's reply, whether it comes from a worker's thread as now or from an executor of the Zig runtime later. `answer` is a synchronous function and stays one: when "Move each service's state into its handler, and make a request one task" turns a waiting request into a task, the task calls this same `answer` each time it resumes.

## Modelling

Quint: this issue changes no transition and writes no model. The state machine it draws a line around is the life of a request, and its model is `models/service_requests.qnt`, which "Take roc-signals engine 0.10.0 and own the platform's services" writes with the actions `effect`, `cancelEffect`, `teardownEffects` and the answers of each service. That draft labels it validated from captures, because a transfer finishes on the URL session's delegate queue and a job off the main thread. Its host test, `host/tests/ServiceRequestsModelTests.swift`, drives the effect code through a recording engine, and after this issue the recording engine replaces one function, `answer`. `answer` is also the one place the delivered half of every answer is recorded with `Observe.transition`, where today it would be 15.

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes. The specs that hold effects (`stub-http`, `fail-http`, `run-effect`, `tick-interval`, `fire-timer`), the worker specs and the `reload` steps cover start, cancel and teardown. `host/tests/ServiceTableTests.swift` builds the table through `ServiceRegistry` and asserts: (1) every one of the 18 kinds has exactly one handler; (2) an unmapped kind (such as 99) fails in a child process with the fatal sentence; (3) duplicate kind registration fails at construction; (4) `holds` returns `true` for kinds 1, 3, and 4 and `false` for the rest; and (5) `specStep` defaults to `nil` and dispatches to a handler that overrides it.

## Documentation

- `docs/architecture.adoc`, "Effects and threads" (explanation): `ServiceRegistry`, the table from kind to handler, `specStep` delegation, and the one `answer`, in place of the description of the switch.
- `docs/architecture.adoc`, "Host structure", "Standing rules" (explanation): rule 9 is marked as holding for dispatch, with the state to follow in "Move each service's state into its handler, and make a request one task".
- `docs/extending.adoc`, new section "Add a service" (how-to): write a handler, register it with `ServiceRegistry`, give its kinds and optional `specStep`, and answer through `answer`. Foundation's "Add a host service" covers the Roc side and the two link to each other.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: no app's code changes, and the specs that hold effects run unaltered.

## Decisions

- **Introduce `ServiceRegistry` and `ServiceHandler.specStep` before `Grants`**: Putting the factory registry and optional spec-step hook on `ServiceHandler` now costs a handful of lines while keeping startup behaviour unchanged, and ensures that when M3 adds grant-driven registration, neither `Host.swift` nor `Spec.swift` statically references optional service implementations.
- **Invert `AudioSurfaceSources` into `host/drawing/SurfaceSource.swift`**: Replacing the direct `AudioSurfaceSources.unregister()` call in `Effects.swift` with a closure/protocol registry that `AudioService` owns in `init`/`teardown()` removes the static link from core effect teardown into audio code so `Audio.o` can dead-strip cleanly under `Grants.none`.

## Acceptance Criteria

- [ ] `ServiceHandler` (including the optional `specStep(_:host:)` defaulting to `nil`), `ServiceRegistry`, and the O(1) kind-to-handler dispatch table cover all 18 existing effect kinds (consuming string operands on kinds 16 and 18), preserve `cancelEffect` and `teardownEffects` order, and remove the duplicate timer loops in `stop()` and `retire()`.
- [ ] `AudioSurfaceSources` is inverted into a protocol/closure registry in `host/drawing/SurfaceSource.swift`; `AudioService` unregisters its sources in `teardown()`, and `Effects.swift` (`teardownEffects`) no longer references `AudioSurfaceSources` directly.
- [ ] All 15 effect answer call sites and file-carrying worker answers route through `Host.answer(_:_:last:as:)` / `Host.answer(_:record:handles:last:)` with explicit `last` flags (`false` for interval ticks, HTTP progress, and port subscriptions; `true` otherwise).
- [ ] `Host.hold` delegates to `ServiceHandler.holds(_:)`, `Spec.swift` routes service-specific spec verbs through registered handlers' `specStep(_:host:)`, and unknown kinds / duplicate handler registrations fail via `fatal`.
- [ ] `host/tests/ServiceTableTests.swift` passes in plain, ASan, and TSan builds; all specs and `blueprint run check` pass without dump changes.
- [ ] `docs/architecture.adoc` and `docs/extending.adoc` are updated and `blueprint run docs` builds cleanly.

## References

- "Take roc-signals engine 0.10.0 and own the platform's services" (foundation): "Swift: the envelope" lists the answer sites this issue gathers.
- `host/effects/Ports.swift:50-62`, `PortService`: the shape of a handler, in the file the upgrade deletes.
- `roc-native-windows/host/src/effects/` and `roc-native-windows/docs/architecture.adoc`, "Host callbacks".
