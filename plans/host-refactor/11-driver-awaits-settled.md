---
title: Have the spec driver wait for the host to settle, not for a fixed time
area: host-refactor
kind: refactor
size: M
depends_on: ["Replace the hand-placed main-queue hops with main-actor tasks", "Unit-test the Swift host in the check gate", "Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [host/interfaces.json, host/driver/Spec.swift, host/driver/Simulated.swift, host/driver/Script.swift, host/app/Host.swift, host/core/Pending.swift (new), host/core/MainActorHop.swift (new), host/tests/PendingModelTests.swift (new), models/pending.qnt (new), scripts/src/Build.roc, examples/*/tests/specs, docs/specs.adoc, docs/test.adoc, docs/architecture.adoc, docs/conventions.adoc]
---

A spec's next step runs when the host has finished its own deferred work for the last one, and `await-work` returns the moment the last job or file operation answers. Today the driver waits by the clock: 0.2 s before the first step and 0.1 s after every step (`host/driver/Spec.swift:162`, `130`, `160`), and `await-work` polls every 10 ms for up to 30 s (`host/driver/Spec.swift:135-150`) on a property that reads four collections (`workDone`, `host/driver/Simulated.swift:187`). The repository's 70 runnable specs take 1,058 steps, which by that arithmetic is about 120 s of waiting whatever the machine's speed; I did not time the gate. Where the host does real work the driver cannot see, the spec's author added a wait by hand: 67 `(wait n)` steps in 19 specs, for an audio file to load (`tests/apps/audio/tests/specs/asset.scm:9`, moved from `examples/player` in milestone 1), a file to be inspected (`examples/file-inspector/tests/specs/inspect.scm:6`), a list's deferred selection (`examples/contacts/tests/specs/search-select.scm:6`). A fixed wait is too long on a fast machine and can be too short on a loaded one.

## Host work

### What makes a spec's output deterministic

A spec's output is a function of the order in which things happen on the main actor. Three sources feed that order.

The driver's own steps and a spec's held effects run synchronously on the main actor, in the order the spec lists them.

Work the host posts to itself (a deferred refit, the opportunity turn after a batch, a list's coalesced report) is delivered in the order it was posted. With tasks that order held in every run I made, 20,000 items at a time (measured in "Replace the hand-placed main-queue hops with main-actor tasks"). It finishes without anything outside the main actor, so the driver can wait for all of it after every step.

Work that takes real time off the main thread (a worker's job, a file digest, an audio file's load, a shader compile) arrives when it arrives, and a spec sometimes acts while it is in flight: `examples/workers/tests/specs/cancel.scm:13-17` starts a drawing, expects one job running and seven queued, clicks Cancel and only then waits. So the driver does not wait for this kind after every step. The spec says when, with `await-work`, as it does now.

### Two counts

`Pending`, in `host/core/Pending.swift` (`@MainActor`, Foundation-only), holds two non-negative `Int` counts (`posted`, `requests`) and active waiters keyed in `[UInt64: Waiter]` by a monotonically increasing `waiterID: UInt64` (each `Waiter` holding its requested `WorkSet` mask and `CheckedContinuation<Void, Never>`):

| Count | `begin` | `end` | Who waits |
|---|---|---|---|
| `posted` | `Host.post { … }` puts a body on the main actor | the body returns (or cancels) | the driver, after every step |
| `requests` | a job is sent to the pool, a file operation or a load starts off the main thread | its answer has been sent, or it was cancelled | `await-work` |

`settled(_ kinds: WorkSet) async` returns immediately when every requested count is zero, and otherwise allocates a unique `waiterID` and suspends inside `withTaskCancellationHandler` wrapping `withCheckedContinuation`. Both `end(_:)` (when a requested mask reaches zero) and the cancellation handler's `onCancel` (`Task { @MainActor in pending.cancelWaiter(id) }`) atomically claim the waiter via `waiters.removeValue(forKey: id)` on `@MainActor` and resume its `CheckedContinuation` only if they won removal. Checking `Task.isCancelled` right before inserting the waiter closes the pre-suspension cancel window as well, so a `CheckedContinuation` can never trap from a double resume or leak unresumed on timeout/cancel. Calling `end` when a count is already `0` calls `fatal` rather than going negative. When `Host.retire()` or `Host.stop()` runs (reload or quit), `Pending.cancelAllWaiters()` drains `waiters` by removing and resuming every remaining continuation once so no task leaks across teardown. `Host` owns one `Pending`. It is main-actor state: `begin` is called where work starts on the main actor, and `end` where its result lands via `defer` so cancellation never leaves a count non-zero. A worker job's coroutine never touches `Pending`.

`requests` tracks what `workDone` computes by scanning today, plus asset/audio loads and file operations that the 67 hand-written waits covered.

Two entry points wrap the counts, and the standing rules require them: `Host.post { … }` calls `begin(.posted)` and starts `Task { @MainActor in defer { pending.end(.posted) }; body() }`; `Host.request(_:) async` wraps an off-thread operation with `begin(.requests)` and `defer { pending.end(.requests) }`. For off-thread callbacks that need to hop onto `@MainActor` without referencing `Host` directly (`Notifications`, `LoginItem`, `VideoKind`, `HostedStreams`, `WorkPool`, `ScopedAccess`), a small helper `MainActorHop.post(_ body: @escaping @MainActor @Sendable () -> Void)` in `host/core/MainActorHop.swift` wraps `Task { @MainActor in body() }` in one auditable place. After this issue, no file under `host/` writes `Task {` outside `Host.post`, `Host.request`, `host/core/MainActorHop.swift`, `host/core/Pending.swift` (`onCancel`), `host/effects/HttpService.swift` (`timeoutTask`), `host/driver/Spec.swift`, `host/driver/Script.swift`, and `host/tests/`; a pure check in `scripts/src/Build.roc` enforces this allowlist in one sentence naming the offending file.

A spec's held effects do not count. They wait for a step of the spec, so counting them would never settle.

### The driver

`run(spec:)` becomes one main-actor task:

```swift
for line in steps.lines where line.k != 0 {
    switch perform(line) {              // synchronous, as now
    case .awaitWork: await host.awaitWorkOrTimeout()  // 30 s deadline via ContinuousClock
    …
    }
    await host.settled(.posted)
    window.contentView?.layoutSubtreeIfNeeded()
}
```

`perform` stays synchronous, and it is a turn or several, so no step is interleaved with another. The `await` sits between steps, where today's `asyncAfter` sits. `await-work` keeps its 30 s bound using a `ContinuousClock` timeout race: if `settled(.requests)` does not finish in 30 s, the waiter entry is cancelled/removed cleanly from `Pending` (no leaked continuation) and the driver fails with today's sentence and pool summary.

`(wait n)` stays, for real time: a demo paces a recording with it, and a test may let an animation run. Each of the 67 that waits for the host's own work goes in this issue. One that waited for posted work is deleted, and one that waited for a load or a file becomes `(await-work)`; in both cases the spec's recorded dump must be the same without the wait.

I ran this shape as a sketch: a host with a count, a driver that takes 200 steps, each posting a chain of three tasks and every other one starting an off-thread request that answers after 5 to 25 ms. Five runs gave the same 900 lines of output, compared by hash.

### What the driver does not wait for

AppKit's own deferred work is outside the counts: an animation, a table's coalesced reload, a window's ordering. Today's 0.1 s covers whatever of that the specs depend on. The pull request therefore lands in two commits. The first replaces the poll and `asyncAfter` with `Pending` while leaving the 0.1 s delay intact, and every dump must be unchanged. The second removes the fixed waits (never adding a per-frame wait on the clock), and any spec whose dump changes reveals deferred AppKit work that is counted or forced synchronously before the dump (as `layoutSubtreeIfNeeded` is at `host/driver/Spec.swift:289`).

### The bench

A turn is synchronous, so the bench's timing of a turn brackets the same code as before. What `bench/rows` and `bench/grid` report must stay inside their bounds; a posted task costs about 0.3 microseconds more than a block. The scripted pointer sweep (`host/driver/Script.swift:17`) posts a move every interval with `asyncAfter` and becomes a task that sleeps on `ContinuousClock`. A 5 ms wait woke about 1.3 ms late in each of four forms I timed 300 times: `asyncAfter`, a run-loop `Timer`, `Task.sleep` with zero tolerance and `Task.sleep` with the default.

The catalog (`host/interfaces.json`) gains the 3 `CheckedContinuation` symbols (`withCheckedContinuation`, async function pointer, `CheckedContinuation.resume(returning:)`, plus `withTaskCancellationHandler` if not yet added) and the `ContinuousClock`/`Clock` symbols from "Add the Swift concurrency runtime to the linker catalog".

Everything here runs on the main actor.

## Modelling

Quint: this issue writes `models/pending.qnt`. Replay only: every transition is on the main thread, since `begin`, `end`, and `cancelWaiter` are all called there whatever thread did the work between them. The actions are the type's transitions under their own names, `begin(kind)`, `end(kind)`, `wait(id, kinds)`, `cancelWaiter(id)` and `resume(id)`, called directly inside `any { … }` in `step` with `nondet` names equal to the parameter names. The invariants: `invNeverNegative`; `invResumeOnlyAtZero`, a waiter resumed by `end` only resumes in a state where every count it asked for is zero; `invResumeAtMostOnce`, every registered waiter ID is removed and resumed at most once across `end`, `cancelWaiter`, and teardown (never double-resumed or leaked); `invPostedDoesNotHoldRequests`, a waiter on `posted` alone resumes while a request is in flight. The temporal property is that every `begin` is followed by an `end`, which is the one a cancelled request can break. Witnesses: `cancelledRequestEndsTest`, `cancelledWaiterResumesOnceTest`, `twoWaitersTest`, `bodyPostsMoreTest`.

`host/tests/PendingModelTests.swift` replays the model's traces against `Pending`, restates the four witnesses as cases of the same names (including racing `end()` against `onCancel` / timeout on a waiter ID), and runs a seeded walk.

Later in milestone 3, "Fire due timers when a spec's clock advances, and run chosen effects live" writes `models/held_effects.qnt` (replay only) and records that held effects are excluded from both `Pending` counts.

roc-star: `cli/Spec.roc` does not change, since no step joins or leaves the grammar. `tests/star/scripts/correctness.roc` gains a property check on the `Task {` placement rule in `scripts/src/Build.roc`.

## Tests

Every spec's recorded dump is unchanged after the first commit. After the second, each change is reviewed as described above. The gate's wall time for the `examples` stage is recorded before and after in the pull request.

The cancel spec is the case that pins the two counts apart: its `expect-workers :running 1 :queued 7` must still see a job in flight, so the step before it must not have waited for jobs.

## Documentation

- `docs/specs.adoc`, the entries for `await-work` and `wait` (reference): a step runs when the host's posted work has finished; `await-work` waits for every job, file operation and load in flight, at most 30 s, with its failure sentence; `wait` is for real time.
- `docs/test.adoc`, "Test your app" (how-to): replace "add a `(wait n)` when the host needs time" with "use `(await-work)` after a step that starts a job, a file read or a load".
- `docs/architecture.adoc`, "Host structure", "Standing rules" (explanation): `Host.post`, `Host.request`, and `MainActorHop.post` (for off-thread callback hops) as the auditable ways tasks are started, under rule 11.
- `docs/conventions.adoc`, "The models" (reference): the row for `models/pending.qnt`, replay only.
- Release notes: "A spec no longer waits 0.1 s between steps. `(await-work)` also waits for an asset or a file that is loading, so a `(wait n)` written for that can become `(await-work)`."

## Examples

No home among the nine apps and no fixture, and no app's code changes. The specs of the apps that exist when this lands lose the `(wait n)` steps that waited for the host, as described above; today that is 67 steps in 19 specs.

## Decisions

- **Key `Pending` waiters in `[UInt64: Waiter]` with single-winner removal**: Storing each suspended waiter under a unique `waiterID` and having both `end()` and `withTaskCancellationHandler`'s `onCancel` (`Task { @MainActor in pending.cancelWaiter(id) }`) race through `waiters.removeValue(forKey: id)` guarantees every `CheckedContinuation` is resumed exactly once, eliminating double-resume traps and continuation leaks under timeout or teardown.
- **Centralize off-thread hops in `MainActorHop.post` and align `Build`'s `Task {` allowlist**: Routing off-thread callback hops (`Notifications`, `LoginItem`, `VideoKind`, `HostedStreams`, `WorkPool`, `ScopedAccess`) through `host/core/MainActorHop.swift` and explicitly allowlisting `host/core/MainActorHop.swift`, `host/core/Pending.swift` (`onCancel`), and `host/effects/HttpService.swift` (`timeoutTask`) alongside `Host.post`/`Host.request` and `driver`/`tests` keeps the `Task {` lint strict without contradicting `Pending` or off-thread services.

## Acceptance Criteria

- [ ] `host/core/Pending.swift` tracks `posted` and `requests` counts, keys waiters in `[UInt64: Waiter]` by unique `waiterID` with single-winner `removeValue(forKey:)` across `end()`, `withTaskCancellationHandler`'s `onCancel` (`Task { @MainActor in pending.cancelWaiter(id) }`), and teardown (zero double-resume traps or leaked continuations under 30 s `await-work` timeout), and traps via `fatal` on underflow; `Host.post` and `Host.request` wrap tracked async starts/ends, and `host/core/MainActorHop.swift` (`MainActorHop.post`) wraps off-thread callback hops (`Notifications`, `LoginItem`, `VideoKind`, `HostedStreams`, `WorkPool`, `ScopedAccess`).
- [ ] `scripts/src/Build.roc` rejects `Task {` outside `Host.post`, `Host.request`, `host/core/MainActorHop.swift`, `host/core/Pending.swift`, `host/effects/HttpService.swift`, `host/driver/{Spec,Script}.swift`, and `host/tests/`, verified by `expect`s and `tests/star/scripts/correctness.roc`.
- [ ] `host/interfaces.json` adds the `CheckedContinuation`, `withTaskCancellationHandler`, and `ContinuousClock` symbols; `host/driver/Spec.swift` removes fixed `0.1 s`/`0.2 s` delays and the 10 ms poll, and the 67 host-wait `(wait n)` steps across 19 specs are deleted or replaced with `(await-work)` with unchanged dumps (including `examples/workers/tests/specs/cancel.scm` `:running 1 :queued 7`).
- [ ] `models/pending.qnt` passes `quint test` and `quint run` (`invNeverNegative`, `invResumeOnlyAtZero`, `invResumeAtMostOnce`, `invPostedDoesNotHoldRequests`, `cancelledRequestEndsTest`, `cancelledWaiterResumesOnceTest`, `twoWaitersTest`, `bodyPostsMoreTest`), and `host/tests/PendingModelTests.swift` passes in plain, ASan, and TSan builds.
- [ ] `bench/rows` and `bench/grid` smoke checks stay within bounds, `examples` gate wall time before/after is recorded, `blueprint run check` and `blueprint run docs` pass.

## References

- `roc-native-windows/host/src/spec/plan.rs:269`: Windows' plan has an `await-work` step with the same meaning.
- "Fire due timers when a spec's clock advances, and run chosen effects live", which changes the same driver's held effects.
- "Give ROC_TRACE, ROC_BENCH and the observatory one set of timing points": the observatory's count of effects in flight reads the same `begin` and `end`.
- "Deliver worker answers in batches and find a pool slot in constant time": the pool's running count that `requests` reads for jobs.
