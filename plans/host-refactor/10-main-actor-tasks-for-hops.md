---
title: Replace the hand-placed main-queue hops with main-actor tasks
area: host-refactor
kind: refactor
size: S
depends_on: ["Adopt Swift 6 mode and the main actor as the page's threading model"]
needs_roc_signals_release: no
touches: [host/app/App.swift, host/app/Host.swift, host/window/Views.swift, host/elements/Lists.swift, host/audio/Audio.swift, host/drawing/Drawing.swift, host/drawing/SurfaceMetal.swift, host/drawing/SurfaceShaders.swift, host/interfaces.json, host/tests/MainActorOrderTests.swift (new), docs/architecture.adoc, docs/extending.adoc]
---

Work that must run on the main actor after the current turn is written as a task, in one idiom the compiler checks. Today it is written as `DispatchQueue.main.async { … }` at 26 places in 13 files. (A search for `DispatchQueue.main.async` finds 32 lines: these 26, a comment, and five `asyncAfter` waits in the spec driver and the pointer script, which "Have the spec driver wait for the host to settle, not for a fixed time" replaces.) Sixteen of the 26 start on the main thread and only put work off until the current turn is over: a storage read answered one task later (`host/effects/Effects.swift:32`), a file event that waits for a batch to finish (`host/effects/Files.swift:239`), the list's coalesced report of its row window (`host/elements/Lists.swift:121`), the refit after a screen change (`host/app/App.swift:62-63`). The other ten bring a result back from another thread: a file job, a transfer, a worker's reply, a Metal completion handler, the audio file loader.

## Host work

This issue converts all twelve non-service sites—both the seven deferrals and the five returns from another thread—to `Task { @MainActor in … }` so the host keeps one checked idiom: `host/app/App.swift:62`, `63`; `host/app/Host.swift:439`; `host/window/Views.swift:282`; `host/elements/Lists.swift:121`, `236`; `host/audio/Audio.swift:231`, `403`; `host/drawing/Drawing.swift:610`; `host/drawing/SurfaceMetal.swift:653`, `669`; `host/drawing/SurfaceShaders.swift:119`. The other fourteen are in `host/effects/Effects.swift`, `host/effects/Files.swift`, `host/effects/Http.swift`, `host/effects/Ports.swift` and `host/workers/Workers.swift`, inside code the engine upgrade rewrites. Those of the first four go when their service becomes a task in "Move each service's state into its handler, and make a request one task". Those in `Workers.swift` bring a job's reply to the page, and "Deliver worker answers in batches and find a pool slot in constant time" replaces a block for each reply with one drain; a job's side of that hop runs on an executor of the Zig runtime and is no Swift task.

Each site becomes `Task { @MainActor in … }` with the same body. The body stays synchronous: it calls one entry point and has no `await`, so it runs as one piece, as the block does now.

`await MainActor.run { … }` is not used at these sites. It is for an `async` function that is running elsewhere and needs a short main-actor section in its middle, and none of these is an `async` function. It appears where a service's task is written that way, and the simpler form is preferred there too: a task that is `@MainActor` from the start and awaits a `nonisolated` function for the off-thread part, so that no hop is written at all.

What this does to the order of turns: separate `Task { @MainActor in … }` creations inherit the caller's QoS / task priority and do NOT guarantee strict cross-task FIFO ordering in Swift concurrency, even when all tasks target the main actor's executor (`swiftlang/swift` `stdlib/public/Concurrency/DispatchGlobalExecutor.cpp:384`, through `dispatch_async_swift_job` or `dispatch_async_f`, `:86-104`). A higher-priority task created later can overtake a lower-priority task created earlier, and the language does not promise FIFO across distinct `Task` instances. Therefore, the rule for the host is strict: independent, order-insensitive deferrals and one-off returns may spawn `Task { @MainActor in … }` directly, while anywhere arrival order is an invariant must enqueue items into an explicit FIFO buffer drained by one scheduled main-actor task (matching `ReplyQueue` in `workers/15`), never relying on cross-task scheduling order.

A task costs about 0.6 microseconds to post and run against 0.3 for a block (200,000 of each). A turn posts a handful.

A task that outlives its `Host` or view must not keep an old `Host` alive across a reload or deliver to a detached view. Each converted task preserves `[weak self]` / `[weak host]` / `[weak n]` captures and re-checks `!halted && !engine.dropped` (or `n.view != nil`) before sending into the engine.

The catalog (`host/interfaces.json`) gains the task symbols listed in "Add the Swift concurrency runtime to the linker catalog": `swift_task_create`, `swift_task_alloc`, `swift_task_dealloc`, `swift_task_switch`, `TaskPriority`'s two symbols, and the type metadata for `()` (in `libswiftCore`).

Everything here runs on the main thread, as now. A completion handler that Metal or AVFoundation calls on its own thread copies only `Sendable` values before spawning `Task { @MainActor in … }`, and the task's body runs on the main actor.

## Modelling

Quint: no state machine changes and no model. `models/turn_queue.qnt` (replay only, written in "Split Host into the app's engine side and a WindowHost per window") begins at `send`, so the form the work was posted in is outside it; any producer whose arrival order into `send` is an invariant preserves that order through an explicit FIFO buffer drained by one scheduled task rather than assuming cross-task FIFO.

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes. The order of answers is recorded in every spec that has two effects in flight, and those must pass unaltered. `host/tests/MainActorOrderTests.swift` tests the single-drain explicit FIFO buffer under concurrent mixed-QoS producers (verifying strict FIFO arrival without relying on cross-task scheduling order) and exercises `Task { @MainActor in … }` delivery from both the main thread and a background thread.

## Documentation

- `docs/architecture.adoc`, "Effects and threads" (explanation): how work reaches the main actor, the rule that a task's body calls one synchronous entry point, and the ordering rule (separate `Task { @MainActor in … }` instances inherit caller QoS and do not guarantee cross-task FIFO; order-sensitive producers enqueue into an explicit FIFO buffer drained by one scheduled task, matching `ReplyQueue`).
- `docs/extending.adoc`, "Change the host" (how-to): write `Task { @MainActor in … }` for independent work put off or brought back to the main actor, and use an explicit FIFO buffer drained by one scheduled task whenever arrival order is an invariant.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: no app's code changes, and the specs with two effects in flight record the order.

## Decisions

- **Never rely on cross-task FIFO for ordering invariants**: Separate `Task { @MainActor in … }` creations inherit caller QoS and have no language-level cross-task FIFO guarantee. Independent deferrals and single returns use `Task { @MainActor in … }`, while any stream or producer where arrival order matters enqueues into an explicit FIFO buffer drained by one scheduled main-actor task (matching `workers/15`'s `ReplyQueue`).

## Acceptance Criteria

- [ ] All 12 non-service `DispatchQueue.main.async` sites are converted to `Task { @MainActor in … }` with `[weak self]`/`[weak host]` guards across reloads and detached views, and any site whose arrival order is an invariant drains an explicit FIFO buffer from one scheduled task rather than assuming cross-task FIFO.
- [ ] `host/interfaces.json` adds the task symbols (`swift_task_create`, `swift_task_alloc`, `swift_task_dealloc`, `swift_task_switch`, `TaskPriority` descriptors, `()` metadata) with `swiftlang/swift` evidence.
- [ ] `host/tests/MainActorOrderTests.swift` passes in plain, ASan, and TSan builds, verifying strict FIFO delivery through an explicit single-drain buffer under mixed-QoS producers as well as main-actor task delivery from main and background threads.
- [ ] All existing specs, `blueprint run check` (`build`, `host-tests`, `examples`, `matrix`, `bundle`), and `blueprint run docs` pass without dump changes.
- [ ] `docs/architecture.adoc` and `docs/extending.adoc` are updated.

## References

- swiftlang/swift `stdlib/public/Concurrency/DispatchGlobalExecutor.cpp`.
- "Split Host into the app's engine side and a WindowHost per window": the turn queue the posted work enters.
- `docs/architecture.adoc`, "Effects and threads".
