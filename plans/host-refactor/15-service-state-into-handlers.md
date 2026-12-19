---
title: Move each service's state into its handler, and make a request one task
area: host-refactor
kind: refactor
size: M
depends_on: ["Dispatch effects through one table and send every answer from one function", "Take roc-signals engine 0.10.0 and own the platform's services", "Split Host into the app's engine side and a WindowHost per window", "Have the spec driver wait for the host to settle, not for a fixed time", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/effects/ (one file a service), host/core/Requests.swift (new), host/interfaces.json, host/app/Host.swift, host/app/App.swift, host/workers/, host/audio/Audio.swift, host/driver/Simulated.swift, host/tests/ServiceRequestsModelTests.swift, host/tests/ (one file a handler), models/service_requests.qnt, docs/architecture.adoc, docs/architecture-services.adoc, docs/contributing.adoc]
---

A contributor adds a service (the pasteboard, a notification, printing, a socket) by writing one type in one file, and a test can make that type without a `Host`. After "Dispatch effects through one table and send every answer from one function" the dispatch is in one place, but each service's state is still a field of `Host` (`timers`, `flights`, `http`, `files`, `work`, `audio`; `host/Host.swift:28-39`) and its code is still `extension Host` methods (`host/Http.swift:128-205`, `host/Workers.swift:862-1166`, `fileEffect` in `host/Files.swift`). Nothing records which requests are in flight: the answer is spread over six collections, and a storage read leaves no entry at all (`host/Effects.swift:29-34`), so a cancel has nothing to remove. Each service cancels in its own way: a timer is invalidated, a transfer is cancelled and its two timers stopped, a file job is flagged, and `stop()` and `retire()` repeat the list by hand, twice for the timers (`host/App.swift:100-101`, `114-115`).

This issue waits for the engine upgrade on purpose. The upgrade rewrites the envelope, the commands and the audio transport inside these files, and moving them first would mean moving them twice.

## Host work

Each handler becomes a type that owns its state, in its own file under `host/effects/`:

| Handler | Owns | Serves |
|---|---|---|
| `TimerService` | the timers by id | timer and interval requests |
| `HttpService` | the flights and the transport | HTTP requests |
| `StorageService` | nothing in memory; local and session storage | storage reads and the storage commands |
| `FileService` | the file jobs and the page's panels | reads, digests, URLs, the save command |
| `WorkService` | the pool, whose insides are the workers area's | worker jobs |
| `AudioService` | the playback session, as now | the audio command and its three subscriptions |
| `WindowService` | nothing | the title and navigation commands |

A handler is given three things when it is made: the function `answer`, the function `request` that starts a task, and the page's handle table. It holds no `Host`. The handler protocol keeps `start` and `holds`, with the `command` method the upgrade added. `cancel` and `teardown` stay only for what a handler holds outside any request (the playback session, an open panel), with empty defaults.

### A request is a task

A request that waits on something Swift can await is one `Task` on the main actor, started by `request(id) { … }` from the handler's synchronous `start`. The task waits for whatever the service waits for, and each time it resumes it calls the synchronous `answer`. It holds no engine state across an `await`.

| Service | The task | Replaces |
|---|---|---|
| Timer | sleeps on `ContinuousClock` until the due time, answers, and for an interval adds the period to the due time and sleeps again | a `Timer` for each id and its `invalidate` |
| Storage read | no task: `Host.post` puts the answer one step later | the bare `DispatchQueue.main.async` at `host/Effects.swift:32` |
| File read, digest | awaits a `nonisolated` function that reads in chunks and calls `Task.checkCancellation()` between them | the concurrent queue and its two hops (`host/Files.swift:219`, `325`, `333`) |
| HTTP | iterates the transport's events; see "Run an HTTP request as one task over a stream of transport events" | the flight's two timers and three hops |
| Worker job | no task. The pool hands the job to the Zig runtime, and the answer returns through the pool's batched drain ("Deliver worker answers in batches and find a pool slot in constant time"), which calls `answer` | nothing here; the entry in `Requests` is what this issue adds for a job |
| Audio subscriptions | sleeps for the reporting period and reads the session's state | the three `Timer`s (`host/Audio.swift:554`, `670`, `674`) |

A timer as a task wakes as punctually as a `Timer` does: a 5 ms wait was about 1.3 ms late in both forms, 300 waits each. An interval adds its period to the due time, so it does not drift.

Cancellation is structured through the task. `Requests.cancel(id)` cancels the request's task and removes its entry, synchronously, inside the turn that carries the `CANCEL`. The cancellation reaches what the task awaits: the sleep throws, the file function stops at its next chunk, the transport's stream ends and cancels the transfer. A worker job has no task, so for its entry the table calls the pool's cancel, which stops the job through the runtime. After any `await` a task checks `Task.isCancelled` before it answers, because a task that was already resuming when it was cancelled runs once more. Teardown cancels every task in the table, in one loop.

A file read blocks a thread of Swift's shared pool for the length of one chunk's `read`. The engine's in-flight limit bounds how many do so at once, as it bounds the concurrent queue today.

### The table

`Requests`, in `host/core/`, is the one table of requests in flight. `Host` records a request when it dispatches it and closes it when `answer` is called with `last` true, when it is cancelled, and at teardown. Each entry has the id, the kind, the handler, the time it started, which use of the id it is, and the request's task if it has one. An entry of a kind `await-work` covers (a job, a file operation, a load) holds one `requests` count of `Pending`. A timer, an interval and a subscription hold none, since an interval never ends. Three things follow:

- `cancelEffect` looks the request up by id and cancels its task, in place of asking each handler in turn.
- `answer` for an id that is not in flight, or that was posted for an earlier use of the id, is dropped in one place. Each service keeps its own check as well (HTTP compares the transfer, `host/Http.swift:171`), so this is a second line and changes nothing that is already right. For a storage read it is the first line.
- The observatory and the probe read starts and ends from one place, with the kind and the duration.

`Host` loses the six fields and keeps the list of handlers and `Requests`. `stop()` and `retire()` call `teardown` on each (`host/App.swift:97-121`).

Everything here is main-actor state. The parts of a request that run elsewhere are `nonisolated` functions, the transport's delegate and, for a job, the worker runtime's executors, and they hand back `Sendable` values.

The pull requests go one service at a time: timers and storage first, then files, then audio's subscriptions, each leaving the others as they were. The catalog gains the rows for `Task.sleep` on a clock and for cancellation from "Add the Swift concurrency runtime to the linker catalog" with the first of them.

## Modelling

Quint: `Requests` is the type `models/service_requests.qnt` describes. That model is validated from captures and is written in "Take roc-signals engine 0.10.0 and own the platform's services" against the effect code inside `Host`, with the actions `effect`, `cancelEffect`, `teardownEffects`, one action for each service's answer, and `turn`. This issue renames nothing in it. It moves the model's two bookkeeping invariants onto the table: nothing reaches the engine for an id after `cancelEffect` or `teardownEffects`, and a frame posted for one use of an id is never delivered to a later use. The witness that matters is the model's own "a cancel and a reuse of the id while a storage answer waits". `host/tests/ServiceRequestsModelTests.swift` then drives `Requests` and the handlers with a recording `answer`, where before this issue it needed a whole `Host`.

What is recorded for the captures does not change in name or thread. The table's own transitions (`effect`, `cancelEffect`, `teardownEffects` and each delivered answer) are recorded on the main thread, in `Requests` and `answer`. The posted half of a crossing stays where the foundation draft puts it: on the URL session's delegate queue for a transfer, and on the executor for a job. A file read's posted half moves from the file queue to the `nonisolated` function that reads, which runs on a thread of Swift's pool, and is recorded there under the same action name.

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes, with one exception to look for. A spec holds HTTP requests, timers and intervals (`host/Simulated.swift:64-76`), so those tasks run only under `(live-effects)` and in the unit tests. Storage reads, file requests, worker jobs and audio run for real in a spec: their answers' order is recorded today, the driver waits for a storage read after its step, and `await-work` waits for files and jobs. If the model's storage witness shows a late answer reaching a reused id today, the spec that would show it is new and the fix is this table. One unit case for each handler in `host/tests/`: start, cancel, deliver the late completion, and check that `answer` was not called. The timer's cases take a clock the test advances, so they do not wait on real time.

## Documentation

- `docs/architecture.adoc`, "Effects and threads" (explanation): a handler, the seven of them, and `Requests`, with a Mermaid state diagram of a request (started, answering, last answer, cancelled, torn down). "Host structure": rule 9 loses its mark, and "The directories" lists `host/effects/`.
- `docs/architecture-services.adoc`, each service's section (explanation): its handler's name and what it owns.
- `docs/contributing.adoc`, "Add a service" (how-to): the kind's number and where it is recorded, the handler's file, its line in the list, whether a spec holds it, whether `await-work` covers it, and the sentence for each failure.
- Release notes: a line only if the storage case turns out to be a fix.

## Examples

No home among the nine apps and no fixture: no app's code changes.

## Open questions

- Whether file reads may block threads of Swift's shared pool. I recommend yes, in chunks, under the engine's in-flight limit. The alternative that keeps them off the pool is an actor whose executor is a serial dispatch queue; `DispatchSerialQueue`'s conformance to `SerialExecutor` is in Apple's Dispatch overlay, and I found no declaration of it in swift-corelibs-libdispatch (`src/swift/Queue.swift`), so its symbols have no admissible evidence under the provenance rules today.
- Whether a timer's task takes its clock as a parameter in shipping code or only in tests. I recommend a parameter with `ContinuousClock` as the default: it is what lets "Fire due timers when a spec's clock advances, and run chosen effects live" drive real timers from a spec's clock.

## References

- "Take roc-signals engine 0.10.0 and own the platform's services" (foundation): the envelope, the command kinds, and `models/service_requests.qnt`.
- "Record the platform's wire numbers in one chapter of the manual" (foundation): where a new kind's number goes.
- The observatory area asks for one registry of effects in flight; "Record layout passes, effects and worker jobs in a capture" reads it.
- "Copy text, HTML, images and files to the pasteboard" and "Post notifications with the user's permission" (desktop) each become one handler.
- `roc-native-windows/host/src/effects/`, and `roc-native-windows/models/effect_pool.qnt` for the invariants.
