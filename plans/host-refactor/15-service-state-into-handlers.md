---
title: Move each service's state into its handler, and make a request one task
area: host-refactor
kind: refactor
size: M
depends_on: ["Dispatch effects through one table and send every answer from one function", "Take roc-signals engine 0.10.0 and own the platform's services", "Split Host into the app's engine side and a WindowHost per window", "Have the spec driver wait for the host to settle, not for a fixed time", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/effects/TimerService.swift (new), host/effects/HttpService.swift (new), host/effects/StorageService.swift (new), host/effects/FileService.swift (new), host/effects/WorkService.swift (new), host/effects/WindowService.swift (new), host/core/Requests.swift (new), host/interfaces.json, host/app/Host.swift, host/app/App.swift, host/window/WindowHost.swift, host/workers/Workers.swift, host/audio/Audio.swift, host/driver/Simulated.swift, host/tests/ServiceRequestsModelTests.swift, host/tests/TimerServiceTests.swift (new), host/tests/StorageServiceTests.swift (new), host/tests/FileServiceTests.swift (new), host/tests/HttpServiceTests.swift (new), host/tests/WorkServiceTests.swift (new), host/tests/AudioServiceTests.swift (new), models/service_requests.qnt, docs/architecture.adoc, docs/architecture-services.adoc, docs/extending.adoc]
---

A contributor adds a service (the pasteboard, a notification, printing, a socket) by writing one type in one file, and a test can make that type without a `Host`. After "Dispatch effects through one table and send every answer from one function" the dispatch is in one place, and after "Take roc-signals engine 0.10.0 and own the platform's services" every request is a `SERVICE_FX`/`SERVICE_CMD` with a `u16` kind and a 12-byte answer envelope, but each service's state is still a field of `Host` (`timers`, `flights`, `http`, `files`, `work`, `audio`; `host/app/Host.swift:28-39`) and its code is still `extension Host` methods (`host/effects/Http.swift:128-205`, `host/workers/Workers.swift:862-1166`, `fileEffect` in `host/effects/Files.swift`). Nothing records which requests are in flight: the answer is spread over six collections, and a storage read leaves no entry at all (`host/effects/Effects.swift:29-34`), so a cancel has nothing to remove. Each service cancels in its own way: a timer is invalidated, a transfer is cancelled and its two timers stopped, a file job is flagged, and `stop()` and `retire()` repeat the list by hand (`host/app/App.swift:97-121`).

This issue lands after the engine upgrade, `Grants`, and `Pending` on purpose, so the envelope, commands, `Authority` grant checks, and `Audio` transport are already in place and moved once.

## Host work

Each handler becomes a `@MainActor` type that owns its state, in its own file under `host/effects/` (except `AudioService` in `host/audio/Audio.swift`):

| Handler | Owns | Serves |
|---|---|---|
| `TimerService` | the clock (`any Clock<Duration>`, defaulting to `ContinuousClock()`) | timer and interval requests |
| `HttpService` | the flights and the transport | HTTP requests |
| `StorageService` | nothing in memory; local and session storage | storage reads and the storage commands |
| `FileService` | the dedicated file `DispatchQueue` (`qos: .userInitiated, attributes: .concurrent`), active file jobs, and the page's panels (using `weak` `WindowHost` lookup for sheets) | reads, digests, URLs, the save command |
| `WorkService` | the pool, whose insides are the workers area's | worker jobs |
| `AudioService` | the playback session, as now | the audio command and its three subscriptions |
| `WindowService` | `weak` window lookup (never `unowned`) | the title and navigation commands on `WindowHost` |

A handler is given four things when it is made: the `answer` callback, the `request` starter that registers in `Requests` and spawns a task, the `Host`'s `pageHandles` table, and a `weak` `WindowHost` lookup where needed (for sheets/title; never `unowned`, so AppKit sheets or late callbacks cannot trap after reload). It holds no `Host`. `ServiceHandler` keeps `kinds` (with `Authority` on each entry in `ServiceTable` preserved intact from `Grants`), `start`, `command`, and `holds`, while `cancel` and `teardown` keep empty defaults used for non-task state (such as `AudioService`'s playback session, `HttpService`'s `URLSession.invalidateAndCancel()`, or an open panel). Because `deinit` is `nonisolated` on macOS 15.0, every `@MainActor` handler performs all actor-isolated cleanup inside explicit `@MainActor` `teardown()` rather than `deinit`.

### A request is a task

A request that waits on something Swift can await is one `Task` on the main actor, started by `request(id) { … }` from the handler's synchronous `start`. The task waits for whatever the service waits for, and each time it resumes it calls the synchronous `answer`. It holds no engine state across an `await`.

| Service | The task | Replaces |
|---|---|---|
| Timer | sleeps on `clock` (`any Clock<Duration>`, default `ContinuousClock()`) until `deadline`; for an interval advances `deadline += period` (clamping `deadline` to `now + period` if `now > deadline` after sleep/stall so it never fires a burst of catch-up ticks) | a `Timer` for each id and its `invalidate` |
| Storage read | no task: `Host.post` puts the answer one step later | the bare `DispatchQueue.main.async` at `host/effects/Effects.swift:32` |
| File read, digest | keeps `FileService`'s dedicated `DispatchQueue` (`qos: .userInitiated, attributes: .concurrent`) for blocking `pread`/`fstat` in 64 KiB chunks (enforcing `Settings.maxFileBytes` and closing the FD via `defer`), bridged into `FileService`'s `@MainActor` `Task` via `withTaskCancellationHandler` + `withCheckedContinuation` + `Atomic<Bool>` cancel flag | the per-job `FileJob` lock/bookkeeping and two manual `DispatchQueue.main.async` hops (`host/effects/Files.swift:325`, `333`) |
| HTTP | iterates the transport's events; see "Run an HTTP request as one task over a stream of transport events" | the flight's two timers and three hops |
| Worker job | no task. The pool hands the job to the Zig runtime, and the answer returns through the pool's batched drain ("Deliver worker answers in batches and find a pool slot in constant time"), which calls `answer` | nothing here; the entry in `Requests` is what this issue adds for a job |
| Audio subscriptions | sleeps on `ContinuousClock` for the reporting period and reads the session's state | the three `Timer`s (`host/audio/Audio.swift:554`, `670`, `674`) |

A timer as a task wakes as punctually as a `Timer` does: a 5 ms wait was about 1.3 ms late in both forms, 300 waits each. Injecting a clock parameter into `TimerService` also lets unit tests advance a test clock deterministically without waiting on wall time and lets `tooling/14` drive live timers cleanly.

Cancellation is structured through the task. `Requests.cancel(id)` cancels the request's task and removes its entry, synchronously, inside the turn that carries the `CANCEL`. The cancellation reaches what the task awaits: the sleep throws, `FileService`'s `withTaskCancellationHandler` flips the job's `Atomic<Bool>` so the chunk loop closes its FD and exits at its next chunk, and the transport's stream ends and cancels the transfer. A worker job has no task, so for its entry the table calls the pool's cancel, which stops the job through the runtime. After any `await` a task checks `Task.isCancelled` before it answers, because a task that was already resuming when it was cancelled runs once more. Teardown snapshots and cancels every task in `Requests`, calls each handler's explicit `@MainActor` `teardown()`, and decrements `Pending` in one loop.

`FileService` intentionally keeps its dedicated `DispatchQueue` (`qos: .userInitiated, attributes: .concurrent`) for blocking POSIX `pread`/`fstat` calls instead of running them on Swift's cooperative thread pool. Blocking syscalls on slow iCloud or SMB mounts would starve Swift's small cooperative pool (and a synchronous `nonisolated` function called from `@MainActor` stays on the main actor without hopping off-thread at all). Bridging each queued read into `FileService`'s `@MainActor` `Task` with `withTaskCancellationHandler`, `withCheckedContinuation`, and an `Atomic<Bool>` cancellation flag gives structured cancellation and `Requests` ownership without blocking either the main thread or Swift's cooperative pool.

### The table

`Requests`, in `host/core/Requests.swift` (`@MainActor`, Foundation-only), is the single table of requests in flight. `Host` records a request when it dispatches it (rejecting duplicate active `id` via `fatal`, or cancelling prior entry if explicitly allowed) and removes it when `answer` is called with `last == true`, when `cancelEffect(id)` cancels it, or at `teardown`. Each `Flight` entry records `id: UInt32`, `kind: UInt16`, `handler: ServiceHandler`, `startedAt: UInt64`, `generation: UInt64`, `task: Task<Void, Never>?`, and whether it holds a `Pending(.requests)` slot (`true` for jobs, file reads/digests, and loads covered by `await-work`; `false` for timers, intervals, and subscriptions). Three things follow:

- `cancelEffect` looks the request up by `id` in O(1) and cancels its task (and decrements `Pending(.requests)` once if held), instead of asking each handler in turn.
- `answer` checks `flights[id]?.generation == generation`; any answer for an id that is missing, cancelled, or from an earlier generation is dropped in one place. Each service keeps its own check as well (HTTP compares the transfer, `host/effects/Http.swift:171`), and for a storage read this is the first line.
- The observatory and `Probe` read starts and ends from one place, with the kind and the duration.

`Host` loses the six service fields and keeps the list of handlers, `ServiceTable` (with `Authority`), and `Requests`. `stop()` and `retire()` call `Requests.teardown()` and `handlers.forEach { $0.teardown() }` (`host/app/App.swift:97-121`).

Everything here is main-actor state. The parts of a request that run elsewhere are `nonisolated` functions, the transport's delegate and, for a job, the worker runtime's executors, and they hand back `Sendable` values.

The pull requests go one service at a time: timers and storage first, then files, then audio's subscriptions, each leaving the others as they were. The catalog (`host/interfaces.json`) gains the `Task.sleep` / `ContinuousClock` / `Clock` (~14) and cancellation (`Task.cancel`, `Task.isCancelled`, `Task.checkCancellation`, `withTaskCancellationHandler`) symbols from "Add the Swift concurrency runtime to the linker catalog" with the first of them.

## Modelling

Quint: `Requests` is the type `models/service_requests.qnt` describes. That model is validated from captures and is written in "Take roc-signals engine 0.10.0 and own the platform's services" against the effect code inside `Host`, with the actions `effect`, `cancelEffect`, `teardownEffects`, one action for each service's answer, and `turn`. This issue renames nothing in it. It moves the model's two bookkeeping invariants onto the table: nothing reaches the engine for an id after `cancelEffect` or `teardownEffects`, and a frame posted for one use of an id is never delivered to a later use. The witness that matters is the model's own "a cancel and a reuse of the id while a storage answer waits". `host/tests/ServiceRequestsModelTests.swift` then drives `Requests` and the handlers with a recording `answer`, where before this issue it needed a whole `Host`.

What is recorded for the captures does not change in name or thread. The table's own transitions (`effect`, `cancelEffect`, `teardownEffects` and each delivered answer) are recorded on the main thread, in `Requests` and `answer`. The posted half of every crossing stays where the foundation draft puts it: on the URL session's delegate queue for a transfer, on `FileService`'s dedicated file `DispatchQueue` for a file read/digest, and on the executor for a job, recorded under the same action names.

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes, with one exception to look for. A spec holds HTTP requests, timers and intervals (`host/driver/Simulated.swift:64-76`), so those tasks run only under `(live-effects)` and in the unit tests. Storage reads, file requests, worker jobs and audio run for real in a spec: their answers' order is recorded today, the driver waits for a storage read after its step, and `await-work` waits for files and jobs. If the model's storage witness shows a late answer reaching a reused id today, the spec that would show it is new and the fix is this table. One unit test file for each handler under `host/tests/` tests start, cancel, late-completion drop (never calling `answer`), `Pending` count balance across cancel/teardown, and `TimerService` deterministic test-clock intervals (including post-stall deadline clamping).

## Documentation

- `docs/architecture.adoc`, "Effects and threads" (explanation): a handler, the seven of them, and `Requests`, with a Mermaid state diagram of a request (started, answering, last answer, cancelled, torn down). "Host structure": rule 9 loses its mark, and "The directories" lists `host/effects/`.
- `docs/architecture-services.adoc`, each service's section (explanation): its handler's name and what it owns.
- `docs/extending.adoc`, "Add a service" (how-to): the kind's number and where it is recorded (`docs/wire-numbers.adoc`), the handler's file, its `Authority` in the dispatch table, whether a spec holds it, whether `await-work` covers it, and the sentence for each failure.
- Release notes: a line only if the storage case turns out to be a fix.

## Examples

No home among the nine apps and no fixture: no app's code changes.

## Decisions

- **Keep `FileService`'s dedicated `DispatchQueue` for blocking `pread`/`fstat`**: Running blocking filesystem syscalls on Swift's small cooperative pool risks starving cooperative threads on slow iCloud or SMB files, and calling a synchronous `nonisolated` function directly from `@MainActor` does not hop off the main thread. Bridging `DispatchQueue(qos: .userInitiated, attributes: .concurrent)` into `FileService`'s `@MainActor` `Task` with `withTaskCancellationHandler` + `withCheckedContinuation` + `Atomic<Bool>` preserves structured cancellation without blocking cooperative threads.
- **Use `weak` window/host lookups and explicit `@MainActor` `teardown()`**: Never use `unowned` for window/host references in service handlers, and perform all `@MainActor` cleanup in explicit `teardown()` methods (since `deinit` is `nonisolated` on macOS 15.0).

## Acceptance Criteria

- [ ] `host/core/Requests.swift` tracks every in-flight flight with generation checks, `Pending(.requests)` balance, O(1) cancellation, and complete teardown; `Host` removes its six service-state fields.
- [ ] Each of the seven services (`TimerService`, `HttpService`, `StorageService`, `FileService`, `WorkService`, `AudioService`, `WindowService`) lives in its own file without holding `Host`, using `weak` window lookups (never `unowned`) and explicit `@MainActor` `teardown()`, preserving `Authority` checks in `ServiceTable`, dedicated-`DispatchQueue` (`qos: .userInitiated, attributes: .concurrent`) chunked file reads bridged via `withTaskCancellationHandler` + `withCheckedContinuation` + `Atomic<Bool>` with FD cleanup, and non-burst interval deadline clamping on `any Clock<Duration>`.
- [ ] `host/interfaces.json` adds the `ContinuousClock`/`Clock` and `Task` cancellation symbols from `07-concurrency-runtime-in-catalog.md`.
- [ ] `models/service_requests.qnt` invariants and `host/tests/ServiceRequestsModelTests.swift` pass against `Requests` (without `Host`), per-service unit tests pass in plain, ASan, and TSan builds, and capture validation passes on `examples/workers` and `examples/file-inspector`.
- [ ] `blueprint run check` (every stage) and `blueprint run docs` (`docs/architecture.adoc`, `docs/architecture-services.adoc`, `docs/extending.adoc`) pass.

## References

- "Take roc-signals engine 0.10.0 and own the platform's services" (foundation): the envelope, the command kinds, and `models/service_requests.qnt`.
- "Record the platform's wire numbers in one chapter of the manual" (foundation): where a new kind's number goes.
- The observatory area asks for one registry of effects in flight; "Record layout passes, effects and worker jobs in a capture" reads it.
- "Copy text, HTML, images and files to the pasteboard" and "Post notifications with the user's permission" (desktop) each become one handler.
- `roc-native-windows/host/src/effects/`, and `roc-native-windows/models/effect_pool.qnt` for the invariants.
