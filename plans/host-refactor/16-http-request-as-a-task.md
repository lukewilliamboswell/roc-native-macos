---
title: Run an HTTP request as one task over a stream of transport events
area: host-refactor
kind: refactor
size: M
depends_on: ["Move each service's state into its handler, and make a request one task", "Give HTTP typed failures and a per-request body bound", "Validate logs of real host runs against the Quint models", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/effects/Http.swift, host/effects/HttpService.swift, host/effects/HttpTransport.swift (new), host/core/HttpEvent.swift (new), host/core/Requests.swift, host/interfaces.json, host/tests/HttpTransferModelTests.swift, models/http_transfer.qnt, tests/apps/http/, docs/architecture.adoc, docs/architecture-services.adoc]
---

A test can put a transfer's progress, its completion, its timeout and its cancel in any order and check what reaches the engine, without a network or a run loop. After "Move each service's state into its handler, and make a request one task", `HttpService` (`host/effects/HttpService.swift`) holds the service's flights on `@MainActor` via `Requests` (`host/core/Requests.swift`), while the `URLSession` delegate in `host/effects/Http.swift` still posts progress and completion hops and compares transfer identities with `===` alongside per-flight timers. This refactor collapses each HTTP request into one `@MainActor` task consuming an `AsyncThrowingStream<HttpEvent, Error>` from the transport.

## Host work

### The shape

The transport turns one transfer into one stream (`HttpEvent` in `host/core/HttpEvent.swift`, Foundation-only and `Sendable` so `host/core/` stays AppKit-free):

```swift
enum HttpEvent: Sendable {
    case sent(Int64, of: Int64)
    case received(Int64, of: Int64)
    case done(status: Int, headers: [(String, String)], body: Data)
}

protocol HttpTransporting: Sendable {
    func events(for request: HttpRequest) -> AsyncThrowingStream<HttpEvent, Error>
    func invalidateAndCancel()
}
```

`HttpTransport` (`host/effects/HttpTransport.swift`) keeps its `URLSession` and its delegate (`host/effects/Http.swift`), which is sound as it is: the delegate runs on the session's queue, enforces the `GrantTable.admits` redirect rules (`security/01`) and body limits (`network/01`) there, accumulates chunks in a `Data` buffer, and touches no engine state. Carrying `Data` (`Sendable`, copy-on-write) in `HttpEvent.done` rather than `[UInt8]` and checking UTF-8 validity in a single fast-path pass over its contiguous bytes eliminates up to four 16 MiB body copies across delegate, stream, encoder, and wire serialization. Instead of hopping to `@MainActor`, the delegate yields into the transfer's stream and finishes the stream with the typed failure (`HttpFailure`) when the transfer fails. The stream's `onTermination` cancels the `URLSessionTask`. `HttpTransport.invalidateAndCancel()` calls `URLSession.invalidateAndCancel()`, and `HttpService.teardown()` always invokes it (including on reload and in unit tests) to break the strong `URLSession` -> delegate retain cycle (`URLSession` retains its delegate until invalidated).

`HttpService` runs a request as one `@MainActor` task registered in `Requests` (with `Authority.grant(.http, ...)` checked beforehand in `ServiceTable`):

```swift
request(id) {
    let timeoutTask: Task<Void, Never>? = timeout.map { limit in
        Task { @MainActor in
            try? await clock.sleep(for: limit)
            guard !Task.isCancelled else { return }
            self.timeoutExpired(id: id, generation: generation)
        }
    }
    defer { timeoutTask?.cancel() }
    do {
        for try await event in transport.events(for: http) {
            if Task.isCancelled { return }
            switch event {
            case .sent, .received: sampler.offer(event)        // at most one non-final answer a period
            case .done(let status, let headers, let body): answer(id, encode(status, headers, body), last: true)
            }
        }
    } catch { if !Task.isCancelled { answer(id, failure(error).payload, last: true) } }
}
```

Starting `timeoutTask` inside the request task and cancelling it in `defer { timeoutTask?.cancel() }` guarantees that a completed, failed, or cancelled HTTP request never leaks a sleeping 600 s timeout task. A task group would express the same scope, but pinned Swift `6.2.4` rejects a `withThrowingTaskGroup` whose child task is `@MainActor` with `"pattern that the region based isolation checker does not understand how to check. Please file a bug"`. The scoped `timeoutTask` cancelled in `defer` is the design here, with a comment linking the filed `swiftlang/swift` reproducer.

Three mechanisms go:

- The `===` comparison. Progress and completion arrive through one stream, in order, to the one task (and `generation`) that owns the request, so a completion cannot collide with another transfer.
- The cancel path's bookkeeping. Cancelling via `Requests.cancel(id)` ends the task loop, which runs `onTermination` and cancels the `URLSessionTask`.
- The sampler's `Timer`. The task records the newest progress event and throttles non-final `Host.answer(..., last: false)` emissions to at most one per period, dropping any trailing progress once `.done` or cancel occurs.

In local testing, a 2.6 MiB transfer delivered progress answers then one final answer; cancelling at 150 ms delivered nothing after cancel and closed the server connection; and a 300 ms timeout delivered `Timeout` and closed the connection. Every answer ran on `@MainActor`. The object links 12 `AsyncThrowingStream` symbols declared in `swiftlang/swift` `stdlib/public/Concurrency/AsyncThrowingStream.swift` (added to `host/interfaces.json` if not already present) and nothing new from Foundation.

### Why the delegate and a stream, and not URLSession's `async` calls

`URLSession.bytes(for:delegate:)` is the call that gives a body as it arrives, which the body bound and download progress need. Two measured facts rule it out for this host.

Iterating it on `@MainActor` took 1.8 s for 256 KiB, about 7 microseconds a byte, from actor-hopping per byte. Off `@MainActor` the same loop read 16 MiB in 39 ms. So it would still require a background task forwarding chunks, which the delegate already does (16 MiB arrived as 91 chunks in 8 ms).

Its symbols also lack admissible evidence under `host/PROVENANCE.md`: the object needs seven `libswiftFoundation` symbols (`URLSession.bytes`, `URLSession.AsyncBytes`, `Foundation._AsyncBytesBuffer.reloadBufferAndNext()`) omitted from `swift-corelibs-foundation`'s `URLSession.swift`. `URLSession.data(for:delegate:)` is open source, but buffers the whole body before returning and cannot abort at `max_bytes` or stream progress.

### Staging

One pull request, since the transfer methods are one state machine. `HttpService` runs on `@MainActor`; `HttpTransport`'s delegate runs on the session queue and yields `Sendable` `HttpEvent` values.

## Modelling

Quint, validated from captures: `models/http_transfer.qnt` (from "Give HTTP typed failures and a per-request body bound") checks this state machine unchanged in its action names and threads:

| Action | Recorded on | Before | After |
|---|---|---|---|
| `startHttp`, `cancel`, `teardown`, `runEffect` | `@MainActor` | `HttpService` flight table | `HttpService.start`, `Requests.cancel`, `teardown`, staged answer |
| `didReceiveResponse`, `didReceiveData`, `didCompleteWithError`, `didComplete` | transfer queue | `URLSession` delegate | delegate in `host/effects/Http.swift` |
| `deliver` (posted half of completion) | transfer queue | before `DispatchQueue.main.async` hop | when delegate yields `.done` or fails the stream |
| `finishHttp` (delivered half) | `@MainActor` | hop block | when `HttpService` task handles event and calls `answer` |
| `timeoutFired` | `@MainActor` | flight timer | timeout task resumption |

The crossing stays split (`deliver` / `finishHttp`), so a cancel or timeout landing between yield and task wake (`cancelBeatsCompletionTest`) remains covered. `Observe.transition` / `Observe.snapshot` (`restore` / `matches`) and `scripts/src/Trace.roc` (`ROC_HOST_OBSERVE=lossless`) validate captures from `tests/apps/http/` (`(live-effects http)` against the gate loopback server) and `examples/releases/` (staged path).

This issue adds one action and one invariant for stream-driven progress sampling: `progressHttp` (recorded on `@MainActor` when the task sends a non-final progress answer) and `invProgressBeforeLast` (no progress answer follows a terminal answer), with witness `progressThenCancelTest`.

`host/tests/HttpTransferModelTests.swift` replays generated ITF traces against `HttpService` with a mock `HttpTransporting` stream (no network or run loop), restates all witnesses as cases, verifies `timeoutTask` cancellation on normal completion (no leaked timer tasks), verifies `HttpService.teardown()` calls `invalidateAndCancel()` so `HttpTransport` deallocates cleanly without a `URLSession` retain cycle, and runs a seeded walk in plain, ASan, and TSan builds.

`models/service_requests.qnt` treats HTTP as one more source of answers and is unchanged.

roc-star: no Roc changes, so no suite.

## Tests

A spec holds HTTP requests, so ordinary app specs do not reach `HttpTransport`. Three checks cover it in the gate: `host/tests/HttpTransferModelTests.swift`; `tests/apps/http/`'s live loopback specs and capture validation passing unaltered; and a new spec in `tests/apps/http/` cancelling a request mid-body and asserting no answer arrives and the loopback connection closes.

## Documentation

- `docs/architecture-services.adoc`, "HTTP" (explanation): `HttpTransporting`, `HttpEvent`, the request task and the timeout task, with a Mermaid sequence diagram from the delegate queue to the last answer, a cancel between `deliver` and `finishHttp` included.
- `docs/architecture.adoc`, "Host structure" > "Where Swift concurrency is not used" (explanation): `URLSession.bytes` with the two measurements; rule 10 names `HttpService` and `models/http_transfer.qnt`.
- No line in the release notes.

## Examples

No home among the nine apps: no app's code changes. `tests/apps/http/` gains the mid-body cancel spec.

## Decisions

- **Keep the `host/PROVENANCE.md` evidence rule strict (delegate + stream)**: Do not rely on Apple-only documentation for Swift overlay symbols (`URLSession.bytes`). The `URLSessionDataDelegate` + `AsyncThrowingStream` design requires zero unverified symbols, streams chunks faster (`16 MiB` in `8 ms`), and enforces `max_bytes` mid-body.
- **Break the `URLSession` delegate retain cycle in `HttpService.teardown()`**: Always call `URLSession.invalidateAndCancel()` in `HttpService.teardown()` (including reload paths and unit tests) so `URLSession`'s strong reference to its delegate never leaks sessions or delegates.
- **Scope `timeoutTask` inside the request task with `defer { timeoutTask?.cancel() }`**: Starting the timeout child task inside the request task and cancelling it via `defer` guarantees completed or failed requests never leave sleeping 600 s timer tasks behind.
- **Carry `Data` in `HttpEvent.done` with a fast-path UTF-8 check**: Passing copy-on-write `Sendable` `Data` instead of `[UInt8]` and validating UTF-8 directly over contiguous storage eliminates four redundant 16 MiB body copies on large responses.

## Performance

- **What can grow:** Response bytes, chunks, requests in flight and progress events a second. Work on the main thread must not grow with the chunks, and the body should be copied as few times as the plan says.
- **Record:** The Releases specs and the live loopback specs of `tests/apps/http/`, and a scenario in `bench/app` with bodies of 64 KiB, 1 MiB and 16 MiB and with 1, 8 and 64 requests at once.
- **Expected cost:** 1 terminal answer for each request and at most one progress answer a period. One task and at most one timeout task for each request, and none after it ends. No timer while nothing is in flight. Allocation calls do not follow the number of chunks.
- **Look for:** A main actor wake for every chunk's progress event, a stream buffer that grows behind a slow consumer, the body copied or checked as UTF-8 more than once, and encoding a large answer on the main thread.
- **Queries:** `effects`, `turns`, `allocations`, `slow_ticks` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `HttpEvent` (`Sendable`, AppKit-free in `host/core/HttpEvent.swift`, carrying `Data` in `.done` with a fast-path UTF-8 check to avoid redundant body copies), `HttpTransporting` / `HttpTransport` (`host/effects/HttpTransport.swift`), and task-based `HttpService` (`host/effects/HttpService.swift` via `Requests`) replace transfer `===` checks, manual cancel bookkeeping, and sampler `Timer`s without changing `GrantTable` or `max_bytes` semantics.
- [ ] `HttpService.teardown()` always calls `URLSession.invalidateAndCancel()` (including reloads and unit tests) to break the `URLSession`/delegate retain cycle; `timeoutTask` starts inside the request task and is cancelled in `defer { timeoutTask?.cancel() }` so completed requests never leak sleeping timeout tasks; cancelling via `Requests.cancel` or timeout closes the `URLSessionTask` via `onTermination`, drops trailing progress/completion events by `Requests` generation, and emits at most one terminal answer.
- [ ] `host/interfaces.json` records any `AsyncThrowingStream` symbols from `swiftlang/swift` not yet catalogued; `host/core/` remains AppKit-free under `swiftc -typecheck`.
- [ ] `models/http_transfer.qnt` (with `progressHttp`, `invProgressBeforeLast`, and `progressThenCancelTest`) passes `quint test` and `quint run --mbt`; `host/tests/HttpTransferModelTests.swift` passes in plain, ASan, and TSan builds; `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures from `tests/apps/http/` and `examples/releases/`.
- [ ] `tests/apps/http/` mid-body cancel spec, `docs/architecture.adoc`, `docs/architecture-services.adoc`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Apple, `URLSession.bytes(for:delegate:)`: https://developer.apple.com/documentation/foundation/urlsession/bytes(for:delegate:)
- Apple, `URLSessionDataDelegate`: https://developer.apple.com/documentation/foundation/urlsessiondatadelegate
- swiftlang/swift-corelibs-foundation, `Sources/FoundationNetworking/URLSession/URLSession.swift`.
- `roc-native-windows/host/crates/host-policy` (`http.rs`) with `roc-native-windows/models/http_policy.qnt`, and `roc-native-windows/models/effect_pool.qnt` (`invNoStaleAnswerAfterCancel`, `invAtMostOneTerminalOutcome`).
- "Unit-test the Swift host in the check gate" asks for the flight table drivable with a transport the test supplies; `HttpTransporting` is that.
