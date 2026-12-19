---
title: Replace the hand-placed main-queue hops with main-actor tasks
area: host-refactor
kind: refactor
size: S
depends_on: ["Adopt Swift 6 mode and the main actor as the page's threading model"]
needs_roc_signals_release: no
touches: [host/app/App.swift, host/app/Host.swift, host/window/Views.swift, host/elements/Lists.swift, host/audio/Audio.swift, host/drawing/Drawing.swift, host/drawing/SurfaceMetal.swift, host/drawing/SurfaceShaders.swift, host/interfaces.json, host/tests/MainActorOrderTests.swift (new), docs/architecture.adoc, docs/contributing.adoc]
---

Work that must run on the main actor after the current turn is written as a task, in one idiom the compiler checks. Today it is written as `DispatchQueue.main.async { … }` at 26 places in 13 files. (A search for `DispatchQueue.main.async` finds 32 lines: these 26, a comment, and five `asyncAfter` waits in the spec driver and the pointer script, which "Have the spec driver wait for the host to settle, not for a fixed time" replaces.) Sixteen of the 26 start on the main thread and only put work off until the current turn is over: a storage read answered one task later (`host/Effects.swift:32`), a file event that waits for a batch to finish (`host/Files.swift:239`), the list's coalesced report of its row window (`host/Lists.swift:121`), the refit after a screen change (`host/App.swift:62-63`). The other ten bring a result back from another thread: a file job, a transfer, a worker's reply, a Metal completion handler, the audio file loader.

## Host work

This issue converts the twelve sites outside the services, seven deferrals and five returns from another thread: `host/App.swift:62`, `63`; `host/Host.swift:439`; `host/Views.swift:282`; `host/Lists.swift:121`, `236`; `host/Audio.swift:231`, `403`; `host/Drawing.swift:610`; `host/SurfaceMetal.swift:653`, `669`; `host/SurfaceShaders.swift:119`. The other fourteen are in `Effects.swift`, `Files.swift`, `Http.swift`, `Ports.swift` and `Workers.swift`, inside code the engine upgrade rewrites. Those of the first four go when their service becomes a task in "Move each service's state into its handler, and make a request one task". Those in `Workers.swift` bring a job's reply to the page, and "Deliver worker answers in batches and find a pool slot in constant time" replaces a block for each reply with one drain; a job's side of that hop runs on an executor of the Zig runtime and is no Swift task.

Each site becomes `Task { @MainActor in … }` with the same body. The body stays synchronous: it calls one entry point and has no `await`, so it runs as one piece, as the block does now.

`await MainActor.run { … }` is not used at these sites. It is for an `async` function that is running elsewhere and needs a short main-actor section in its middle, and none of these is an `async` function. It appears where a service's task is written that way, and the simpler form is preferred there too: a task that is `@MainActor` from the start and awaits a `nonisolated` function for the off-thread part, so that no hop is written at all.

What this does to the order of turns: nothing, as far as I could measure. The main actor's executor puts each job on the main dispatch queue (swiftlang/swift `stdlib/public/Concurrency/DispatchGlobalExecutor.cpp:384`, through `dispatch_async_swift_job` or `dispatch_async_f`, `:86-104`), which is the queue the blocks go to now. I posted 20,000 items alternately as `Task { @MainActor }` at three priorities and as `DispatchQueue.main.async` blocks, from a second thread and then from the main thread, three runs each, and every run delivered them in the order they were posted. The language does not promise that order in writing, so the rule for the host is narrower than "tasks are ordered": two pieces of work whose order matters are posted by the same code path in the same form, and the specs record the order.

A task costs about 0.6 microseconds to post and run against 0.3 for a block (200,000 of each). A turn posts a handful.

A task that outlives its `Host` must not keep it alive across a reload. The blocks capture `self` weakly at some sites and strongly at others today; each task captures what the block did.

The catalog gains the rows for tasks from "Add the Swift concurrency runtime to the linker catalog": `swift_task_create`, `swift_task_alloc`, `swift_task_dealloc`, `swift_task_switch`, `TaskPriority`'s two symbols and the metadata for `()`. The audit names any other.

Everything here runs on the main thread, as now. A completion handler that Metal or AVFoundation calls on its own thread creates the task there, and the task's body runs on the main actor.

## Modelling

Quint: no state machine changes and no model. `models/turn_queue.qnt` (replay only, written in "Split Host into the app's engine side and a WindowHost per window") begins at `send`, so the form the work was posted in is outside it; it assumes arrival in posting order, which is what was measured.

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes. The order of answers is recorded in every spec that has two effects in flight, and those must pass unaltered. One unit case in `host/tests/MainActorOrderTests.swift` posts a numbered sequence in both forms from a second thread and checks the order, so a compiler or system that changes it fails the gate.

## Documentation

- `docs/architecture.adoc`, "Effects and threads" (explanation): how work reaches the main actor, the rule that a task's body calls one synchronous entry point, and the measured ordering with its caveat.
- `docs/contributing.adoc`, "Change the host" (how-to): write `Task { @MainActor in … }` for work put off or brought back to the main actor.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: no app's code changes, and the specs with two effects in flight record the order.

## Open questions

- Whether to keep `DispatchQueue.main.async` for the deferrals, where nothing crosses a thread. I recommend converting them: one idiom is easier to check than two, and the measured order is the same. If the maintainer wants the order to rest on a written guarantee, the deferrals are the ones to leave on the queue.

## References

- swiftlang/swift `stdlib/public/Concurrency/DispatchGlobalExecutor.cpp`.
- "Split Host into the app's engine side and a WindowHost per window": the turn queue the posted work enters.
- `docs/architecture.adoc`, "Effects and threads".
