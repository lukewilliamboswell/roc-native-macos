---
title: Have the spec driver wait for the host to settle, not for a fixed time
area: host-refactor
kind: refactor
size: M
depends_on: ["Replace the hand-placed main-queue hops with main-actor tasks", "Unit-test the Swift host in the check gate", "Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [host/interfaces.json, host/driver/Spec.swift, host/driver/Simulated.swift, host/driver/Script.swift, host/app/Host.swift, host/core/Pending.swift (new), host/tests/PendingModelTests.swift (new), models/pending.qnt (new), scripts/src/Build.roc, examples/*/tests/specs, docs/specs.adoc, docs/test.adoc, docs/architecture.adoc, docs/conventions.adoc]
---

A spec's next step runs when the host has finished its own deferred work for the last one, and `await-work` returns the moment the last job or file operation answers. Today the driver waits by the clock: 0.2 s before the first step and 0.1 s after every step (`host/Spec.swift:162`, `130`, `160`), and `await-work` polls every 10 ms for up to 30 s (`host/Spec.swift:135-150`) on a property that reads four collections (`workDone`, `host/Simulated.swift:187`). The repository's 70 runnable specs take 1,058 steps, which by that arithmetic is about 120 s of waiting whatever the machine's speed; I did not time the gate. Where the host does real work the driver cannot see, the spec's author added a wait by hand: 67 `(wait n)` steps in 19 specs, for an audio file to load (`examples/player/tests/specs/asset.scm:9`), a file to be inspected (`examples/file-inspector/tests/specs/inspect.scm:6`), a list's deferred selection (`examples/contacts/tests/specs/search-select.scm:6`). A fixed wait is too long on a fast machine and can be too short on a loaded one.

## Host work

### What makes a spec's output deterministic

A spec's output is a function of the order in which things happen on the main actor. Three sources feed that order.

The driver's own steps and a spec's held effects run synchronously on the main actor, in the order the spec lists them.

Work the host posts to itself (a deferred refit, the opportunity turn after a batch, a list's coalesced report) is delivered in the order it was posted. With tasks that order held in every run I made, 20,000 items at a time (measured in "Replace the hand-placed main-queue hops with main-actor tasks"). It finishes without anything outside the main actor, so the driver can wait for all of it after every step.

Work that takes real time off the main thread (a worker's job, a file digest, an audio file's load, a shader compile) arrives when it arrives, and a spec sometimes acts while it is in flight: `examples/workers/tests/specs/cancel.scm:13-17` starts a drawing, expects one job running and seven queued, clicks Cancel and only then waits. So the driver does not wait for this kind after every step. The spec says when, with `await-work`, as it does now.

### Two counts

`Pending`, in `host/core/`, holds two counts and the continuations waiting on them:

| Count | `begin` | `end` | Who waits |
|---|---|---|---|
| `posted` | `Host.post { … }` puts a body on the main actor | the body returns | the driver, after every step |
| `requests` | a job is sent to the pool, a file operation or a load starts off the main thread | its answer has been sent, or it was cancelled | `await-work` |

`settled(_:) async` returns at once when the counts asked for are zero, and otherwise when they next are. `Host` owns one `Pending`. It is main-actor state: `begin` is called where the work is started, which is on the main actor, and `end` where its result lands, also there. A job's side of the pool runs on an executor of the Zig runtime and never touches the count.

`requests` is what `workDone` computes by scanning today, so `await-work` waits for what it waited for, plus the loads the 67 hand-written waits covered once each is counted.

Two entry points wrap the counts, and the standing rules require them. `Host.post { … }` is `begin`, then `Task { @MainActor in body(); end() }`. `Host.request(_:) async` wraps an off-thread operation the same way. After this issue no file under `host/` writes `Task {` outside those two and the driver, and the layout check in `scripts/src/Build.roc` says so in a sentence.

A spec's held effects do not count. They wait for a step of the spec, so counting them would never settle.

### The driver

`run(spec:)` becomes one main-actor task:

```swift
for line in steps.lines where line.k != 0 {
    switch perform(line) {              // synchronous, as now
    case .awaitWork: await host.settled(.requests)
    …
    }
    await host.settled(.posted)
    window.contentView?.layoutSubtreeIfNeeded()
}
```

`perform` stays synchronous, and it is a turn or several, so no step is interleaved with another. The `await` sits between steps, where today's `asyncAfter` sits. `await-work` keeps its meaning and its 30 s bound and loses its poll: a wait that has not ended in 30 s fails with the sentence it prints now and the pool's summary.

`(wait n)` stays, for real time: a demo paces a recording with it, and a test may let an animation run. Each of the 67 that waits for the host's own work goes in this issue. One that waited for posted work is deleted, and one that waited for a load or a file becomes `(await-work)`; in both cases the spec's recorded dump must be the same without the wait.

I ran this shape as a sketch: a host with a count, a driver that takes 200 steps, each posting a chain of three tasks and every other one starting an off-thread request that answers after 5 to 25 ms. Five runs gave the same 900 lines of output, compared by hash.

### What the driver does not wait for

AppKit's own deferred work is outside the counts: an animation, a table's coalesced reload, a window's ordering. Today's 0.1 s covers whatever of that the specs depend on, and I could not find out which specs do without running them with the wait removed. The pull request therefore has two commits. The first replaces the poll with the counts and leaves the 0.1 s, and every dump must be unchanged, which proves the counts. The second removes the fixed waits, and each spec whose dump changes shows a piece of deferred AppKit work, which is then either counted or forced before the dump, as `layoutSubtreeIfNeeded` is at `host/Spec.swift:289`.

### The bench

A turn is synchronous, so the bench's timing of a turn brackets the same code as before. What `bench/rows` and `bench/grid` report must stay inside their bounds; a posted task costs about 0.3 microseconds more than a block. The scripted pointer sweep (`host/Script.swift:17`) posts a move every interval with `asyncAfter` and becomes a task that sleeps on a clock. A 5 ms wait woke about 1.3 ms late in each of four forms I timed 300 times: `asyncAfter`, a run-loop `Timer`, `Task.sleep` with zero tolerance and `Task.sleep` with the default.

The catalog gains three symbols for the checked continuation `settled()` waits on, and the clock's symbols for the sweep, from the rows in "Add the Swift concurrency runtime to the linker catalog".

Everything here runs on the main actor.

## Modelling

Quint: this issue writes `models/pending.qnt`. Replay only: every transition is on the main thread, since `begin` and `end` are both called there whatever thread did the work between them. The actions are the type's transitions under their own names, `begin(kind)`, `end(kind)`, `wait(kinds)` and `resume`, called directly inside `any { … }` in `step` with `nondet` names equal to the parameter names. The invariants: `invNeverNegative`; `invResumeOnlyAtZero`, a waiter resumes only in a state where every count it asked for is zero; `invPostedDoesNotHoldRequests`, a waiter on `posted` alone resumes while a request is in flight. The temporal property is that every `begin` is followed by an `end`, which is the one a cancelled request can break. Witnesses: `cancelledRequestEndsTest`, `twoWaitersTest`, `bodyPostsMoreTest`.

`host/tests/PendingModelTests.swift` replays the model's traces against `Pending`, restates the three witnesses as cases of the same names, and runs a seeded walk.

`models/held_effects.qnt`, replay only, from "Fire due timers when a spec's clock advances, and run chosen effects live", gains the statement that a held effect is in neither count.

roc-star: `cli/Spec.roc` does not change, since no step joins or leaves the grammar. No suite.

## Tests

Every spec's recorded dump is unchanged after the first commit. After the second, each change is reviewed as described above. The gate's wall time for the `examples` stage is recorded before and after in the pull request.

The cancel spec is the case that pins the two counts apart: its `expect-workers :running 1 :queued 7` must still see a job in flight, so the step before it must not have waited for jobs.

## Documentation

- `docs/specs.adoc`, the entries for `await-work` and `wait` (reference): a step runs when the host's posted work has finished; `await-work` waits for every job, file operation and load in flight, at most 30 s, with its failure sentence; `wait` is for real time.
- `docs/test.adoc`, "Test your app" (how-to): replace "add a `(wait n)` when the host needs time" with "use `(await-work)` after a step that starts a job, a file read or a load".
- `docs/architecture.adoc`, "Host structure", "Standing rules" (explanation): `Host.post` and `Host.request` as the two ways work is started, under rule 11.
- `docs/conventions.adoc`, "The models" (reference): the row for `models/pending.qnt`, replay only.
- Release notes: "A spec no longer waits 0.1 s between steps. `(await-work)` also waits for an asset or a file that is loading, so a `(wait n)` written for that can become `(await-work)`."

## Examples

No home among the nine apps and no fixture, and no app's code changes. The specs of the apps that exist when this lands lose the `(wait n)` steps that waited for the host, as described above; today that is 67 steps in 19 specs.

## Open questions

- Whether the driver also waits one frame after the posted work settles. I recommend no, and to count or force each piece of deferred AppKit work that the second commit turns up, so that the driver never waits on the clock.

## References

- `roc-native-windows/host/src/spec/plan.rs:269`: Windows' plan has an `await-work` step with the same meaning.
- "Fire due timers when a spec's clock advances, and run chosen effects live", which changes the same driver's held effects.
- "Give ROC_TRACE, ROC_BENCH and the observatory one set of timing points": the observatory's count of effects in flight reads the same `begin` and `end`.
- "Deliver worker answers in batches and find a pool slot in constant time": the pool's running count that `requests` reads for jobs.
