---
title: Run an HTTP request as one task over a stream of transport events
area: host-refactor
kind: refactor
size: M
depends_on: ["Move each service's state into its handler, and make a request one task", "Give HTTP typed failures and a per-request body bound", "Validate logs of real host runs against the Quint models", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/effects/Http.swift, host/effects/HttpTransport.swift (new), host/core/HttpEvent.swift (new), host/interfaces.json, host/tests/HttpTransferModelTests.swift, models/http_transfer.qnt, tests/apps/http, docs/architecture.adoc, docs/architecture-services.adoc]
---

A test can put a transfer's progress, its completion, its timeout and its cancel in any order and check what reaches the engine, without a network or a run loop. The line numbers below are today's; the engine upgrade changes the answers' envelope in these methods and none of their rules. Today those rules are written into the code that arms timers. `startHttp`, `cancelHttp`, `expireHttp`, `finishHttp` and `progressHttp` each read and write `flights`, create or invalidate a `Timer`, and call `send` (`host/Http.swift:128-205`). A flight holds its `URLSessionTask` and two timers (`host/Http.swift:106-126`). The delegate posts each result to the main queue with the transfer it belongs to (`host/Http.swift:264`, `274`), and `finishHttp` compares transfers with `===` to drop a completion that arrives after a cancel (`host/Http.swift:171`).

## Host work

### The shape

The transport turns one transfer into one stream:

```swift
enum HttpEvent: Sendable {
    case sent(Int64, of: Int64)
    case received(Int64, of: Int64)
    case done(status: Int, headers: [(String, String)], body: [UInt8])
}

protocol HttpTransporting: Sendable {
    func events(for request: HttpRequest) -> AsyncThrowingStream<HttpEvent, Error>
}
```

`HttpTransport` keeps its `URLSession` and its delegate (`host/Http.swift:211-346`), which is sound as it is: the delegate runs on the session's queue, enforces the redirect and body limits there, and touches no engine state. In place of a hop to the main queue it yields into the transfer's stream, and it finishes the stream with the typed failure when the transfer fails. The stream's `onTermination` cancels the `URLSessionTask`.

`HttpService` runs a request as one main-actor task:

```swift
request(id) {
    do {
        for try await event in transport.events(for: http) {
            if Task.isCancelled { return }
            switch event {
            case .sent, .received: sampler.offer(event)        // at most one answer a period
            case .done(let status, let headers, let body): answer(id, encode(status, headers, body), last: true)
            }
        }
    } catch { if !Task.isCancelled { answer(id, failure(error).payload, last: true) } }
}
```

A timeout is a second task that sleeps and then cancels the first and answers with the timeout payload, if the request is still in the table. A task group would say the same thing in one scope, but the pinned Swift 6.2.4 refuses a `withThrowingTaskGroup` whose child task is `@MainActor` with "pattern that the region based isolation checker does not understand how to check. Please file a bug". That is worth a report to swiftlang/swift with the ten-line reproducer. The two tasks are the design here, with a comment that links the report.

Three of today's mechanisms go:

- The `===` comparison. Progress and completion come through one stream, in order, to the one task that owns the request, so a completion cannot be taken for another transfer's.
- The cancel path's bookkeeping. Cancelling the task ends the loop, which ends the stream, which cancels the transfer.
- The sampler's timer. The task notes the newest progress event and answers at most once a period.

I ran this shape against a local server. A request with a 2.6 MiB body gave its progress answers and then one last answer. A request cancelled after 150 ms gave no answer after the cancel, and the server saw the connection close. A request with a 300 ms timeout gave the timeout answer and the server saw that connection close too. Every answer ran on the main thread. The object links 12 `AsyncThrowingStream` symbols, all declared in swiftlang/swift `stdlib/public/Concurrency/AsyncThrowingStream.swift`, and nothing new from Foundation.

### Why the delegate and a stream, and not URLSession's `async` calls

`URLSession.bytes(for:delegate:)` is the call that gives a body as it arrives, which the body bound and download progress need. Two measured facts rule it out for this host.

Iterating it on the main actor took 1.8 s for 256 KiB, about 7 microseconds a byte, which is the cost of crossing from the main actor to the sequence's executor and back for every byte. Off the main actor the same loop read 16 MiB in 39 ms. So the loop would have to run off the main actor and send its results back, which is what the delegate already does, in chunks: 16 MiB arrived as 91 chunks in 8 ms.

Its symbols have no admissible evidence. The object needs seven from `libswiftFoundation`, among them `URLSession.bytes(for:delegate:)`, `URLSession.AsyncBytes` and `Foundation._AsyncBytesBuffer.reloadBufferAndNext()`. swift-corelibs-foundation declares `data(for:delegate:)`, `upload(for:from:delegate:)` and `download(for:delegate:)` (`Sources/FoundationNetworking/URLSession/URLSession.swift:735-867`) and no `bytes`. Apple documents `bytes(for:delegate:)`, and the provenance rules ask for an open-source declaration for a Swift symbol. This is evidence that is missing, which is the maintainer's question below; the symbols themselves exist.

`URLSession.data(for:delegate:)` has its declaration in the open source and is the simplest call there is. It returns the whole body at once, so it cannot stop a body at its bound or report a download's progress.

The `async` calls did behave as documented where I tried them: cancelling the task made `bytes` throw `NSURLErrorCancelled` within 1 ms and the server saw the connection close, leaving the loop at a 1 MiB bound closed it too, and a per-task delegate received `didSendBodyData` for a 32 MiB upload.

### Staging

One pull request, since the five methods are one state machine. The transport's delegate changes only in where it sends its results.

Everything in `HttpService` runs on the main actor; the delegate runs on the session's queue and yields `Sendable` events.

## Modelling

Quint: `models/http_transfer.qnt`, written by "Give HTTP typed failures and a per-request body bound" and validated from captures, is the model of this code, and this issue is checked against it as it stands. Its actions keep their names and are recorded on the same threads; what changes is the code each one names.

| Action | Recorded on | Before | After |
|---|---|---|---|
| `startHttp`, `cancel`, `teardown`, `runEffect` | the main thread | the flight table's methods | `HttpService.start`, `Requests.cancel`, teardown, the spec's staged answer |
| `didReceiveResponse`, `didReceiveData`, `didCompleteWithError`, `didComplete` | the transfer queue | the delegate | the delegate, unchanged |
| `deliver`, the posted half of the completion | the transfer queue | before the `DispatchQueue.main.async` hop (`host/Http.swift:264`) | when the delegate yields the last event into the stream or finishes it with a failure |
| `finishHttp`, the delivered half | the main thread | when the hop's block runs | when the request's task takes that event and calls `answer` |
| `timeoutFired` | the main thread | the flight's timer | the timeout task's resumption |

The crossing stays split in two, so a cancel or a timeout that lands between `deliver` and `finishHttp` is still a trace the model allows; under the stream it is the task that was cancelled while already resuming, and the witness `cancelBeatsCompletionTest` covers it. Neither thread must never wait, so nothing is handed off. The model takes its bounds as constants and defines `restore` and `matches`, as that draft says. Captures come from the runs it names: the fixture `tests/apps/http`, whose specs run with `(live-effects http)` against the gate's loopback server, and Releases' specs (`examples/releases`) for the staged path.

This issue adds one action and one invariant, because it changes how progress is sampled: `progressHttp`, recorded on the main thread when the task answers progress, and `invProgressBeforeLast`, that no progress answer follows a request's last answer. The witness is `progressThenCancelTest`.

`host/tests/HttpTransferModelTests.swift` replays the model's traces against the real `HttpService` with a transport whose stream the test feeds, restates the witnesses as cases of the same names and runs a seeded walk. It needs no network and no run loop.

`models/service_requests.qnt` treats HTTP as one more source of answers and is not changed here.

roc-star: no Roc changes, so no suite.

## Tests

A spec holds HTTP requests, so no app's ordinary specs reach this code. Three things cover it in the gate: the model test above; the fixture `tests/apps/http`, whose live specs against the loopback server must pass unaltered, with their captures validated against the model; and a new spec in that fixture that cancels a request while its body is arriving and expects no answer.

## Documentation

- `docs/architecture-services.adoc`, "HTTP" (explanation): the stream, the request's task and the timeout task, with a Mermaid sequence diagram of one transfer from the delegate queue to the last answer, a cancel between the two halves included.
- `docs/architecture.adoc`, "Host structure", "Where Swift concurrency is not used" (explanation): `URLSession.bytes`, with the two measurements. "Standing rules": rule 10 names `HttpService` and its model.
- No line in the release notes.

## Examples

No home among the nine apps: no app's code changes. The fixture `tests/apps/http`, which "Give HTTP typed failures and a per-request body bound" creates, gains one spec, the cancel during a body.

## Open questions

- Whether Apple's public documentation is enough evidence for a Swift symbol of Apple's Foundation overlay that the open source does not declare. This issue does not need the answer, since the stream design links none. I recommend leaving the rule as it is: the design that needs no exception is also the faster one.

## References

- Apple, `URLSession.bytes(for:delegate:)`: https://developer.apple.com/documentation/foundation/urlsession/bytes(for:delegate:)
- Apple, `URLSessionDataDelegate`: https://developer.apple.com/documentation/foundation/urlsessiondatadelegate
- swiftlang/swift-corelibs-foundation, `Sources/FoundationNetworking/URLSession/URLSession.swift`.
- `roc-native-windows/host/crates/host-policy` (`http.rs`) with `roc-native-windows/models/http_policy.qnt`, and `roc-native-windows/models/effect_pool.qnt` (`invNoStaleAnswerAfterCancel`, `invAtMostOneTerminalOutcome`).
- "Unit-test the Swift host in the check gate" asks for the flight table drivable with a transport the test supplies; `HttpTransporting` is that.
