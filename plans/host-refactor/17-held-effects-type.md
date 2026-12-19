---
title: Give a spec's held effects one type with its rules, apart from the driver
area: host-refactor
kind: refactor
size: S
depends_on: ["Collect the AppKit-free logic in host/core and compile it alone", "Fire due timers when a spec's clock advances, and run chosen effects live", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/core/HeldEffects.swift (new), host/driver/Simulated.swift, host/tests/HeldEffectsModelTests.swift, models/held_effects.qnt, docs/architecture.adoc, docs/conventions.adoc]
---

A test can hold an effect, cancel it, stage an answer and run it in any order, and check what a spec's step would send, without a window or an engine. The line numbers below are today's; the engine upgrade changes the answers' envelope in these methods and none of their rules. Today a spec's held effects are a plain class with their states and the staged answer (`host/Simulated.swift:13-59`), and every rule about them is inside `extension Host` methods that also parse a step's fields and call `send` (`host/Simulated.swift:61-188`).

## Host work

`HeldEffects` moves to `host/core/` and gains its transitions as methods: `hold`, `cancelHeld`, `stage` (for `stub-http` and `fail-http`), `runEffect`, `tickInterval`, `fireTimer` and `advanceTime`, with the set of live kinds that "Fire due timers when a spec's clock advances, and run chosen effects live" gave it. Each answers the payload to send and the effect it is for, or the sentence the step fails with. `performEffect` keeps the parsing of a step's fields and the call to `send` (`host/Simulated.swift:93-188`). The failure sentences move with the rules and do not change.

The type is main-actor state, its methods are synchronous, and it takes the spec's clock as an argument. Swift concurrency adds nothing here and is not used: a held effect waits for a step of the spec, never for time or another thread, so there is nothing to `await`. A held effect is in neither count of `Pending`, for the same reason.

Nothing changes on the wire or in the catalog.

## Modelling

Quint: `models/held_effects.qnt` is written by "Fire due timers when a spec's clock advances, and run chosen effects live", with `hold`, `advanceTime`, `fireTimer`, `tickInterval`, `runEffect` and `cancelHeld`. Replay only: every transition is on the main thread. This issue changes no transition. It adds one action the model lacks, `stage`, with the invariant that a staged answer is used by exactly one `runEffect` whose request has its URL, and it makes `host/tests/HeldEffectsModelTests.swift` drive the `HeldEffects` type alone, where before it needed a `Host`.

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes. Every spec with `stub-http`, `fail-http`, `run-effect`, `tick-interval` or `fire-timer` runs unaltered, and their failure sentences are compared as recorded.

## Documentation

- `docs/architecture.adoc`, "Host structure", "The directories" (explanation): `HeldEffects` under `host/core/`, with its model.
- `docs/conventions.adoc`, "The models" (reference): the row for `models/held_effects.qnt` names the type's file.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: no app's code changes, and every spec that holds an effect runs unaltered.

## References

- `roc-native-windows/host/src/spec/effects.rs`, the same table on Windows, with its own unit tests in the file.
- "Fire due timers when a spec's clock advances, and run chosen effects live", which extends the same rules.
