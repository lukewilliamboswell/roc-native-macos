---
title: Dispatch effects through one table and send every answer from one function
area: host-refactor
kind: refactor
size: S
depends_on: ["Move the host's Swift files into directories by concern"]
needs_roc_signals_release: no
touches: [host/effects/Effects.swift, host/effects/Http.swift, host/effects/Files.swift, host/workers/Workers.swift, host/driver/Simulated.swift, host/app/App.swift, docs/architecture.adoc, docs/architecture-services.adoc, docs/contributing.adoc, host/tests/ServiceTableTests.swift (new)]
---

The host has one place that maps an effect's kind to the code that serves it, and one function through which every answer goes back to the engine. Today `Host.effect` is a switch over 18 kinds (`host/Effects.swift:8-50`), `cancelEffect` asks six owners in turn whether an id is theirs (`host/Effects.swift:54-61`), and `teardownEffects` stops each by name (`host/Effects.swift:64-72`). Answers are sent from where they are produced: 15 calls of `send(EngineInstance.effectNode, id, …)` in 6 files, and a separate path for a work answer that carries files (`host/Workers.swift:1070`). `stop()` and `retire()` each invalidate the timers a second time after `teardownEffects` has done it (`host/App.swift:100-101`, `114-115`).

"Take roc-signals engine 0.10.0 and own the platform's services" replaces the `FX` opcode with service requests: a `u16` kind, a handle list, and one envelope around every answer that says whether it is the last. It rewrites this dispatch and asks for the seam to exist first. This issue is that seam and nothing more, so that the upgrade changes one table's key type and one function's body. It moves no state out of `Host` and restructures nothing inside `Http.swift`, `Files.swift`, `Ports.swift` or `Workers.swift`, because the upgrade rewrites those and deletes `Ports.swift`.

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
}
```

`Host` builds an ordered list of handlers and a table from kind to handler in its initialiser. `effect` looks the kind up, and a kind with no handler is the fatal error it is now. `cancelEffect` asks the handlers in today's order, held effects first, and `teardownEffects` calls them in today's order. `stop()` and `retire()` lose their second timer loop.

The handlers are thin in this issue. Each is a few lines that hold the `Host` and call the method that serves the kind today (`startHttp`, `fileEffect`, `startWork`, `ports.call`, `ports.subscribe`, the timer and storage cases). The seven: timers (kinds 3 and 4), HTTP (1), storage reads (2 and 17), files (11, 13 and 14), work (8), ports (9 and 10), and the subscriptions this host never fires (5, 6, 7, 16, 18, 20 and 22). The state stays where it is.

Every answer goes through one function:

```swift
/// Send an answer for request `id`. `last` is false for an interval's
/// tick, a progress report and a subscription's value.
func answer(_ id: UInt32, _ payload: [UInt8], last: Bool, as kind: Bench.Kind = .event)
```

Its body is `send(EngineInstance.effectNode, id, payload, as: kind)`, and the 15 call sites become calls of it. A work answer with files gets a second form, `answer(_:record:handles:last:)`, whose body is today's `apply(engine.files(…))`. `last` is unused in this issue. It is the `terminal` byte of the upgrade's envelope, and each site states it now, while the code that knows the answer is being read anyway.

`hold` (`host/Simulated.swift:64-76`) asks the handler's `holds` in place of its literal `case 1`, `3` and `4`.

The commands with their own opcodes (`NAV` 15, `STORAGE` 16, `TITLE` 17, `PORT` 19, `SAVE` 20; `host/Host.swift:373-391`) stay in the batch loop. The upgrade turns them into command kinds and gives the handler protocol a `command` method then.

Everything here runs on the main thread. A transfer or a file operation that finishes on another thread hops to the main queue before it calls `answer`, as each does before `send` today, and so does a worker job's reply, whether it comes from a worker's thread as now or from an executor of the Zig runtime later. `answer` is a synchronous function and stays one: when "Move each service's state into its handler, and make a request one task" turns a waiting request into a task, the task calls this same `answer` each time it resumes.

## Modelling

Quint: this issue changes no transition and writes no model. The state machine it draws a line around is the life of a request, and its model is `models/service_requests.qnt`, which "Take roc-signals engine 0.10.0 and own the platform's services" writes with the actions `effect`, `cancelEffect`, `teardownEffects` and the answers of each service. That draft labels it validated from captures, because a transfer finishes on the URL session's delegate queue and a job off the main thread. Its host test, `host/tests/ServiceRequestsModelTests.swift`, drives the effect code through a recording engine, and after this issue the recording engine replaces one function, `answer`. `answer` is also the one place the delivered half of every answer is recorded with `Observe.transition`, where today it would be 15.

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes. The specs that hold effects (`stub-http`, `fail-http`, `run-effect`, `tick-interval`, `fire-timer`), the worker specs and the `reload` steps cover start, cancel and teardown. A unit case in `host/tests/ServiceTableTests.swift` builds the table and asserts that every kind the switch served has exactly one handler.

## Documentation

- `docs/architecture.adoc`, "Effects and threads" (explanation): the table from kind to handler and the one `answer`, in place of the description of the switch.
- `docs/architecture.adoc`, "Host structure", "Standing rules" (explanation): rule 9 is marked as holding for dispatch, with the state to follow in "Move each service's state into its handler, and make a request one task".
- `docs/contributing.adoc`, new section "Add a service" (how-to): write a handler, give its kinds, answer through `answer`. Foundation's "Add a host service" covers the Roc side and the two link to each other.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: no app's code changes, and the specs that hold effects run unaltered.

## Open questions

- Whether this seam is this issue's or the engine upgrade's. I recommend landing it here, first. It is about a day's work against code the gate already covers, and it takes the mechanical half (the call sites and the table) out of a change that is already a week or more.

## References

- "Take roc-signals engine 0.10.0 and own the platform's services" (foundation): "Swift: the envelope" lists the answer sites this issue gathers.
- `host/Ports.swift:50-62`, `PortService`: the shape of a handler, in the file the upgrade deletes.
- `roc-native-windows/host/src/effects/` and `roc-native-windows/docs/architecture.adoc`, "Host callbacks".
