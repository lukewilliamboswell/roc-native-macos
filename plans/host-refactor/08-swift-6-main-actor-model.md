---
title: Adopt Swift 6 mode and the main actor as the page's threading model
area: host-refactor
kind: refactor
size: L
depends_on: ["Add the Swift concurrency runtime to the linker catalog", "Move the host's Swift files into directories by concern", "Read the host's ROC_* variables once, into one Settings value"]
needs_roc_signals_release: no
touches: [host/ (every directory), glue/SwiftGlue.roc, host/RocGlue.swift, scripts/build.roc, scripts/src/Build.roc, host/interfaces.json, host/tests/, docs/architecture.adoc, docs/conventions.adoc, AGENTS.md]
---

The host states its threading rule in Swift's own terms, and the compiler and the runtime both enforce it. Today the invariant "Roc runs on the main thread, or on its own worker thread" is kept by convention: the host has no `@MainActor`, `Sendable` or `nonisolated` anywhere, two run-time checks (`host/abi/Runtime.swift:63`, `119`), and 26 hand-placed `DispatchQueue.main.async` hops in 13 files. Code runs off the main thread on the file queue (`host/effects/Files.swift:219`), the URL session's queue (`host/effects/Http.swift:238`), worker threads, Metal completion handlers and audio callbacks. `swiftc` compiles the host in the Swift 5 language mode (`scripts/src/Build.roc:101-119` passes no `-swift-version`), where none of this is checked.

This issue changes how the rule is written and checked for the main thread and for the threads AppKit, URLSession, Metal and the audio system call the host on. It converts no mechanism: timers stay timers and hops stay hops. The issues that follow replace those with tasks, one service at a time.

Worker jobs are outside it. A worker instance runs on a coroutine of the Zig runtime, and "Where Swift concurrency is the wrong tool" below says why a job cannot be a Swift task.

## Host work

### The model

1. The engine side and everything that touches a view is `@MainActor`: `Host`, `WindowHost`, `EngineInstance`, `Node`, the element kinds, the service handlers, the spec driver, `Bench`.
2. A turn is a synchronous function. `Host.send`, `apply`, `sync`, every engine entry point and every handler's `start`, `cancel` and `answer` are `@MainActor` and none is `async`. Swift rejects `await` in a synchronous function, so a turn has no suspension point. Actor re-entrancy happens at an `await`, and a turn has none, so the compiler rules it out.

   Two ways into a running turn remain that the compiler cannot see, and tasks change neither. AppKit calls back synchronously while a batch is applied: setting a table's rows can report a selection change before the setter returns. And code that runs the run loop inside a turn lets queued main-actor work start: I started a turn from a run-loop timer, ran the run loop inside it for 50 ms, and a `Task { @MainActor }` and a `DispatchQueue.main.async` block posted earlier both ran before the turn ended, with no diagnostic and no failed check. The host has no such loop in a turn today (`fatal`'s alert at `host/abi/Runtime.swift:127` is the only modal loop, and the panels at `host/effects/Files.swift:387` and `428` are sheets). A menu's `popUp`, a modal dialog, a drag session and a print operation each run one, and the roadmap has all four. So the guard in `Host.send` stays: an event that arrives while `applying` is set is queued and drained after the batch (`host/app/Host.swift:155`, `176-183`). "Split Host into the app's engine side and a WindowHost per window" makes that guard a type with a model.
3. `async` code lives at the edges. A task may wait for a transfer, a file or a worker, and when it resumes on the main actor it calls one synchronous entry point (`answer`, `send`). It never holds engine state across an `await`.
4. What crosses threads is `Sendable`: bytes, `FileEntry`, a job's order and its outcome. `RocList` and the Roc boxes stay non-`Sendable`, so the compiler rejects one that is handed to another thread.
5. State that several threads touch from synchronous code is standardized on `Synchronization.Mutex<State>` or `Atomic` for all non-RT, non-signal host locks: the temporary-file registry (`host/workers/Workers.swift:262-268`), `AudioAnalysis` (`host/audio/AudioAnalysis.swift:91-222`), and `halted` (`host/abi/Runtime.swift:112`). Using `Mutex<State>` eliminates inline `var lock = os_unfair_lock()` Swift copy/exclusivity UB and avoids manual heap-allocated `UnsafeMutablePointer<os_unfair_lock>` boilerplate. An actor is the wrong tool there, because the callers are C or real-time callbacks that cannot `await`. A `Mutex` is an unfair lock, so it is never held across a call into Roc on a worker (rule 13 of the standing rules), and real-time audio render callbacks must never spin or block.
6. `deinit` is always `nonisolated` on the macOS 15.0 deployment floor (`isolated deinit` requires macOS 15.4+). Therefore `@MainActor` classes must never touch actor-isolated state or AppKit objects in `deinit`; all `@MainActor` cleanup (cancelling tasks, invalidating observers/timers, detaching delegates, releasing views) happens in explicit `@MainActor` `teardown()`, `retire()`, or `detach()` methods called before the last reference drops.
7. The pool's bookkeeping, the HTTP flights and a spec's held effects are main-actor state, and stay so. A turn reads and writes them synchronously: a `CANCEL` must take effect before the next command of the same batch. An actor of their own would put an `await` inside a turn, which rule 2 forbids. The main actor is the actor that owns them.
8. The Swift that runs on a worker's coroutine is `nonisolated` and synchronous: the instance loop, the guarded call, the allocator and the hosted functions that do not wait. It creates no task and awaits nothing, and rule 13 of the standing rules says what it may hold. No worker is an actor.

### What the Swift 6 mode adds over Swift 5 with complete checking

Measured with the pinned Xcode 26.3 on small objects built with the host's flags:

- The compile-time diagnostics are the same set. Swift 5 mode with `-strict-concurrency=complete` reports them as warnings that each say "this is an error in the Swift 6 language mode".
- Swift 6 mode also checks at run time. It puts an executor check at every place Objective-C can enter main-actor code: an `@objc` action method, a delegate method, a block handed to AppKit, a `DispatchQueue.main.async` closure. Each of those four compiled to the same six new symbols. In Swift 5 mode a `@MainActor` `@objc` method called from another thread ran and printed `pressed on main: false`. In Swift 6 mode the same program stopped with a trap, exit status 133.
- The checks are what the static rule cannot give. The compiler cannot see which thread AppKit, AVFoundation, Metal or a C callback calls the host on.
- One check costs about 65 ns on the main thread (80 ns against 15 ns for a call through an `@objc` thunk, 20 million calls, Apple silicon).
- An object carries `RocHost/<file name>` for the check's report, the module and the file's name with no directory, so the host's bytes stay a function of its sources. Intel links the same six symbols.

### The work, in pull requests that each compile

1. Annotate, in Swift 5 mode with `-strict-concurrency=complete`. With no annotations the host gives 580 warnings and no errors; about 487 are one fact repeated, that `Host` and its helpers touch AppKit without being `@MainActor`, and `host/window/Views.swift` has 222 of them. Marking about 30 types `@MainActor` left about 29 on a copy, and the checker shows more as earlier ones are fixed, so the true remainder is some tens. This goes directory by directory, and the warning count only falls.
2. Fix what is left. Each is a real thread boundary:

| Boundary | Where | Fix |
|---|---|---|
| Block timers, whose closure is `@Sendable` | `host/effects/Effects.swift:18`, `host/effects/Http.swift:142`, `187`, `host/workers/Workers.swift:901`, `1089`, `host/driver/Bench.swift:138`, `host/audio/Audio.swift:554`, `670`, `674` | `MainActor.assumeIsolated` inside the block: a timer on the main run loop fires on the main thread, and this says so and checks it. The service issues later replace most of these with tasks |
| Functions any thread calls | `Files.chunks` and the file statics, `WorkPool.tracing`, `AudioService.describe`, `SurfaceRenderer.choice` | `nonisolated`, taking and returning `Sendable` values |
| Globals read on any thread | `halted`, `pageHeap` (`host/abi/Runtime.swift:46`), the allocation switches | constants in `Settings`; `Atomic` for `halted` |
| Lock-protected statics and `AudioAnalysis` | `TempFile` (`host/workers/Workers.swift:262-268`), `AudioAnalysis` (`host/audio/AudioAnalysis.swift:91-222`) | `Synchronization.Mutex<State>` for non-RT locks (replacing inline/manual `os_unfair_lock`). In `AudioAnalysis`: allocate an unmanaged `UnsafeMutablePointer<RenderState>` (holding the raw buffers, lock, and `Atomic<Int64>` `busy`, fixing the TSan data race on unsynchronized render-thread increments) and pass it as `refcon` so the `AURenderCallback` `notify` never touches a Swift class instance (eliminating the ARC retain/release that `Unmanaged.passUnretained(self)` + `takeUnretainedValue()` can emit, matching `media/04`); replace the 4,096-iteration RT spinloop with a single `withLockIfAvailable` try (or a lock-free SPSC ring); move `onsets.append` outside the render-shared lock so the worker never heap-allocates while holding it; and free `RenderState` plus all 11 raw heap buffers in `AudioAnalysis.deinit` after the render notify is detached (fixing a ~1.2 MiB leak) |
| Deprecated AppKit / background XPC delegates | `host/app/App.swift:50`, `host/abi/Runtime.swift:126`, and any `UNUserNotificationCenterDelegate` | Replace deprecated `NSApp.activate(ignoringOtherApps: true)` with `NSApp.activate()` (macOS 14+, required under `-warnings-as-errors` on macOS 15.0); place `UNUserNotificationCenterDelegate` on a `nonisolated` helper object (since macOS delivers notification callbacks on a background XPC queue, avoiding Swift 6 dynamic isolation traps) |
| `@MainActor` teardown | Every `@MainActor` class owning tasks, timers, delegates, or AppKit state | Move cleanup out of `deinit` (always `nonisolated` on macOS 15.0) into explicit `@MainActor` `teardown()` / `retire()` / `detach()` methods |
| The worker's thread object | `WorkerThread` (`host/workers/Workers.swift:430`, captured at `:455`) | `@unchecked Sendable` with its mailbox protocol stated. "Let a worker job wait without holding a pool slot" replaces the thread and the mailbox with a coroutine and an event, and the mark stays with the new protocol stated: one executor runs an instance at a time |
| Metal completion handlers | `host/drawing/SurfaceShaders.swift:111-120`, `host/drawing/SurfaceMetal.swift:654-702` | the handler copies out `Sendable` values before it hops |
| `Host.scripted` read off the main thread | `host/drawing/` and `host/audio/` | a `Settings` constant |

3. Switch `Build.swiftc_args` (and the standalone `host/core/*.swift` `swiftc -typecheck` in `scripts/build.roc`) to `-swift-version 6` and `-warnings-as-errors` (dropping `-warnings-as-errors` only when `ROC_HOST_TOOLCHAIN=any`, so concurrency or deprecation warnings fail the build under the pinned Xcode). `host/RocGlue.swift:330`, the private global that checks `RocHosted`'s conformance, is rejected in Swift 6 mode; `glue/SwiftGlue.roc` emits it as `nonisolated(unsafe)` and the glue is regenerated. Keep `@MainActor` on hot AppKit overrides (`isFlipped`, `intrinsicContentSize`, table data source) by default; only opt a pure, stateless geometry getter out with `nonisolated` if `bench/rows` or `bench/grid` shows the ~65 ns isolation check breaks its bound. The host links the 12 symbols "Add the Swift concurrency runtime to the linker catalog" adds for this issue.

### Where Swift concurrency is the wrong tool

Each of these stays as it is, for a reason a reader can check:

- The guarded calls (`host/roc_swift_abi.h`, from line 100). A Roc crash unwinds with `_longjmp` to a `_setjmp` taken just before the call. `longjmp` restores a thread's machine stack, and an `async` function's frame is a heap allocation of its task that `longjmp` neither unwinds nor frees. So a guarded call, and every hosted function it can unwind through, is a synchronous function. The jump works on a coroutine's stack as it does on a thread's: in the spike 10,000 stopped jobs each unwound to a jump buffer that had been set on another thread.
- The runtime symbols (`roc_alloc`, `roc_dealloc`, `roc_realloc` and the rest, `host/abi/Runtime.swift`). Roc calls them from C on whichever thread it is running, with no task and no actor. They find their instance through a pthread key today (`host/workers/Workers.swift:138`) and by asking the Zig runtime which instance is running once instances are coroutines, and they stay `nonisolated` C functions.
- A worker job that waits. A job is a synchronous call into compiled Roc, and Roc calls a hosted function synchronously and takes its answer as the return value (`RocHosted`, `host/workers/Workers.swift:719-766`). For a job to wait without holding a thread, Roc's frames must be suspended along with the hosted function's. `async` suspends Swift's own async frames, which are records the compiler put on the task's heap; it cannot suspend the machine frames of Roc beneath them. So a Swift task that ran a job would block its thread for the whole wait. A thread for each waiting job is what the spike measured failing: the process stopped at 4,096 threads, and 5,912 of 10,000 waiting jobs were lost without a message. Suspending a whole machine stack takes a stackful coroutine. Swift has none in the language or its standard library. So jobs run on zio coroutines, the hosted functions that wait are Zig, and the hosted functions that do not wait stay synchronous Swift.
- The audio render callback and the analysis tap (`host/audio/AudioAnalysis.swift:91-222`). A render thread must not allocate, retain/release ARC objects, spin, or wait. Creating a task allocates, and yielding into an `AsyncStream` takes a lock and can allocate. `AudioAnalysis` allocates an unmanaged `UnsafeMutablePointer<RenderState>` (holding the raw buffers, lock, and `Atomic<Int64>` `busy`) and passes it as `refcon` so the `AURenderCallback` `notify` never touches a Swift class instance (zero RT ARC), replaces its 4,096-iteration `os_unfair_lock` spinloop with a single `withLockIfAvailable` try (or a lock-free SPSC ring), moves `onsets.append` off the render-shared lock so the worker never allocates while holding it, and deallocates `RenderState` plus all 11 raw heap buffers in `AudioAnalysis.deinit` after the render notify is detached. The main actor reads the newest values on its own schedule, as now.
- The frame callback (`FrameClock`, `host/drawing/Drawing.swift:1257-1268`). `CADisplayLink` calls a selector on the main thread once a frame, and the work must finish inside that frame. It is a synchronous `@MainActor` method. An `await` there would let a turn run between a frame's start and its drawing.
- AppKit calls that need their answer now: a table's `viewFor:row:`, the key monitor's return value, `windowShouldClose`. They are synchronous by AppKit's contract.
- `fatal` (`host/abi/Runtime.swift:117-131`). It runs an alert's modal loop and exits; nothing resumes.
- `URLSession.bytes(for:)` for a response body. Iterated on the main actor it took 1.8 s for 256 KiB, and its symbols have no open-source declaration to cite. "Run an HTTP request as one task over a stream of transport events" gives both measurements and uses the session's delegate with an `AsyncThrowingStream`.
- An actor of its own for state a turn reads, which is rule 6 above.

### Where this lands in the order

After "Move the host's Swift files into directories by concern" and the `Settings` issue, so the annotations are written once at the files' final paths and the globals the checker flags are already constants. Before "Split Host into the app's engine side and a WindowHost per window", so the compiler checks every field that issue moves between types. Steps 1 to 3 land before the engine upgrade, so the upgrade's new code is written under Swift 6 checking. The changes of mechanism, where a timer or a hop becomes a task, are the later issues and each touches one service or one file: "Replace the hand-placed main-queue hops with main-actor tasks", "Move each service's state into its handler, and make a request one task", and "Run an HTTP request as one task over a stream of transport events". The last two wait for the upgrade, because it rewrites the code they change.

### What a failed check looks like

A run-time check that fails is a trap with a crash report naming the main queue. It does not pass through `fatal`, so it has no `roc-native-macos:` sentence. That is right for what it is: a bug in the host, in the class of an array index out of range, where continuing would be a data race.

### Issue #16

Issue #16 reported that SwiftGlue's `releaseBytes` originally decremented a list's refcount without an atomic operation, risking leaks when released on two threads. "Run the host's unit tests under Thread Sanitizer and Address Sanitizer" (`tooling/05`) already fixes `RocList.releaseBytes` in `glue/SwiftGlue.roc` to use atomic refcount decrements. In this issue, Swift 6 strict concurrency checking additionally proves at compile time that no `RocList` or `RocBox` is sent between instances or to the page, and an instance on a coroutine runs in one place at a time even across thread migrations.

## Modelling

Quint: this issue adds no state machine. It turns the assumption every host model makes, that each action runs on one named thread, into something the compiler and the runtime check.

roc-star: no suite. The change to `glue/SwiftGlue.roc` is one emitted attribute, and the gate's glue check compares the regenerated files with the committed ones. The new flag in `Build.swiftc_args` is covered by its `expect`.

## Tests

No spec or dump changes; every spec passes unaltered, now with the run-time checks on, which makes every spec a test of the threading rule. `bench/rows` and `bench/grid` must hold their bounds with the checks in place.

In `host/tests/`: two files that must fail to compile, each with the diagnostic it expects (a `Host` method called from `DispatchQueue.global()`, and a `RocList` captured across queues), and one child-process case that enters a main-actor method from another thread and expects the trap. "Run the host's unit tests under Thread Sanitizer and Address Sanitizer" covers what `@unchecked Sendable` and `nonisolated(unsafe)` take on trust.

## Documentation

- `docs/architecture.adoc`, "Effects and threads" (explanation): rewritten around the eight points of the model (including `nonisolated` `deinit` and explicit `@MainActor` teardown on macOS 15.0, `Synchronization.Mutex<State>` for non-RT locks, and `nonisolated` helpers for background XPC delegates like `UNUserNotificationCenterDelegate`), with a Mermaid diagram of the threads that call the host and where each crosses to the main actor.
- `docs/architecture.adoc`, "Host structure", "Where Swift concurrency is not used" (explanation): the list above with its reasons. The worker's entry links to the workers' section "Why a job is not an `async` function" and does not repeat it. "Standing rules": rule 11 loses its mark.
- `docs/conventions.adoc`, "Constraints to build with" (reference): the language mode, and that a failed isolation check is a trap.
- `AGENTS.md`: the thread invariant's sentence about the page gains that the compiler and the runtime check it. The sentence about workers is worded by "Let a worker job wait without holding a pool slot".
- No line in the release notes: an author sees no change.

## Examples

No home among the nine apps and no fixture: no app's code changes, and every example's specs now run with the isolation checks on.

## Decisions

- **Mandate explicit `@MainActor` teardown because `deinit` is `nonisolated` on macOS 15.0**: Because `isolated deinit` requires macOS 15.4+, every `@MainActor` type must perform actor-isolated cleanup in `teardown()`/`retire()`/`detach()` rather than `deinit`.
- **Standardize non-RT, non-signal locks on `Synchronization.Mutex<State>`**: Inline `var lock = os_unfair_lock()` violates Swift's address-stability/exclusivity rules; `Mutex<State>` provides safe ownership and scoped locking without manual heap allocation.
- **Fix real-time audio safety and buffer leaks in `AudioAnalysis` during Swift 6 migration**: Allocating an unmanaged `UnsafeMutablePointer<RenderState>` (holding the raw buffers, lock, and `Atomic<Int64>` `busy`) passed as `refcon` so `AURenderCallback` `notify` never touches a Swift class instance (eliminating the ARC retain/release that `Unmanaged.takeUnretainedValue()` can emit), removing the 4,096-iteration RT spinloop, keeping `onsets.append` off the render-shared lock, and freeing `RenderState` plus all 11 raw buffers in `AudioAnalysis.deinit` after detaching the render notify eliminate TSan races, priority inversion, RT ARC traffic, and a ~1.2 MiB leak in one pass.
- **Isolate background XPC delegates and clear macOS 15 deprecation warnings**: Placing `UNUserNotificationCenterDelegate` on a `nonisolated` helper prevents Swift 6 executor traps on XPC callbacks, and replacing `NSApp.activate(ignoringOtherApps: true)` with `NSApp.activate()` keeps `-warnings-as-errors` green on macOS 15.0.

## Acceptance Criteria

- [ ] `Build.swiftc_args` (and the standalone `host/core/*.swift` `swiftc -typecheck` in `scripts/build.roc`) passes `-swift-version 6` and `-warnings-as-errors` (dropping `-warnings-as-errors` only when `ROC_HOST_TOOLCHAIN=any`), `NSApp.activate(ignoringOtherApps: true)` is replaced with `NSApp.activate()`, and `glue/SwiftGlue.roc` + `host/RocGlue.swift` emit `nonisolated(unsafe)` on `rocHostedConformance`.
- [ ] All engine, view, service, and driver types are `@MainActor` with synchronous turns and explicit `@MainActor` `teardown()`/`retire()`/`detach()` (no actor-isolated cleanup in `nonisolated` `deinit`); non-RT/non-signal locks standardize on `Synchronization.Mutex<State>`; `halted` uses `Atomic`; `UNUserNotificationCenterDelegate` lives on a `nonisolated` helper; `RocList`/`RocBox` remain non-`Sendable`.
- [ ] `host/audio/AudioAnalysis.swift` passes an unmanaged `UnsafeMutablePointer<RenderState>` (holding raw buffers, lock, and `Atomic<Int64>` `busy`) as `refcon` so the `AURenderCallback` `notify` never touches a Swift class instance (zero RT ARC, no `Unmanaged.takeUnretainedValue()`), uses a single `withLockIfAvailable` try (zero 4,096-iteration spinloop) or SPSC ring on the RT thread, performs zero heap allocation (`onsets.append`) under the render-shared lock, and frees `RenderState` plus all 11 raw heap buffers in `AudioAnalysis.deinit` after the render notify is detached (verified clean under ASan and TSan).
- [ ] `host/tests/` verifies two expected-fail concurrency compile diagnostics (calling `Host` from a background queue and capturing `RocList` across queues) and a child-process dynamic isolation trap test entering a `@MainActor` method off the main thread.
- [ ] `bench/rows` and `bench/grid` smoke checks stay within performance bounds, all specs pass, `blueprint run check` (including `glue`, `build`, `host-tests`, `examples`, `matrix`, `bundle`), and `blueprint run docs` pass.
- [ ] `docs/architecture.adoc`, `docs/conventions.adoc`, and `AGENTS.md` are updated.

## References

- SE-0423, dynamic actor isolation enforcement: https://github.com/swiftlang/swift-evolution/blob/main/proposals/0423-dynamic-actor-isolation.md
- SE-0433, `Mutex`: https://github.com/swiftlang/swift-evolution/blob/main/proposals/0433-mutex.md
- swiftlang/swift `stdlib/public/Concurrency/Actor.cpp:745-800`: a failed executor check crashes in a program built for Swift 6, and `SWIFT_UNEXPECTED_EXECUTOR_LOG_LEVEL` cannot lower that.
- Swift's migration guide: https://www.swift.org/migration/documentation/swift-6-concurrency-migration-guide/
- Issue #16, "SwiftGlue: releaseBytes decrements refcounts non-atomically, so lists leak when released on two threads".
- `docs/architecture.adoc`, "Effects and threads" and "Workers".
