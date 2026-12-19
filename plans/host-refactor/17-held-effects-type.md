---
title: Give a spec's held effects one type with its rules, apart from the driver
area: host-refactor
kind: refactor
size: S
depends_on: ["Collect the AppKit-free logic in host/core and compile it alone", "Fire due timers when a spec's clock advances, and run chosen effects live", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/core/HeldEffects.swift (new), host/driver/Simulated.swift, host/tests/HeldEffectsModelTests.swift, models/held_effects.qnt, docs/architecture.adoc, docs/conventions.adoc]
---

A test can hold an effect, cancel it, stage an answer and run it in any order, and check what a spec's step would send, without a window or an engine. This issue lands after "Take roc-signals engine 0.10.0 and own the platform's services", so `HeldEffects` uses `UInt16` service kinds and protocol 26's 12-byte answer envelope (`[32, terminal, tag_lo, tag_hi, nhandles(0), len, body...]`). Today a spec's held effects are a plain class with their states and the staged answer (`host/driver/Simulated.swift:13-59`), and every rule about them is inside `extension Host` methods that also parse a step's fields and call `send` (`host/driver/Simulated.swift:61-188`).

## Host work

`HeldEffects` moves to `host/core/HeldEffects.swift` (Foundation-only, `@MainActor`, synchronous) and owns its transition methods:

- `hold(id: UInt32, kind: UInt16, _ r: inout Reader) -> Bool` (holding kinds `1` HTTP, `3` timer, `4` interval unless marked live in `liveKinds: Set<UInt16>`),
- `cancelHeld(id: UInt32) -> Bool`,
- `stage(url: String, payload: [UInt8]) -> Result` (used by `stub-http` and `fail-http`; refuses if an answer is already staged),
- `runEffect(index: Int, at clock: Int64) -> Outcome` (checks 1-based bounds `1...issued.count`, `.pending` state, staged answer presence and matching URL for HTTP, and refuses `.interval`),
- `tickInterval(ms: UInt32, at clock: Int64) -> Outcome` (checks `ms > 0` and at least one pending interval of `ms`),
- `fireTimer(ms: UInt32, at clock: Int64) -> Outcome` (checks `ms > 0` and a pending timer of `ms`),
- `advanceTime(by delta: Int64) -> [Delivery]` (refuses `delta < 0` with `"advance-time needs a non-negative number of milliseconds"`, snapshots pending due HTTP timeouts and due one-shot timers with `issuedAt + ms <= clock` before returning them so any timer issued during delivery waits for the next `advance-time`).

Each method returns the envelope-wrapped payload(s) to send and the effect id, or the failure sentence `performEffect` emits. `performEffect` in `host/driver/Simulated.swift` keeps parsing a step's fields and calling `Host.send` (`host/driver/Simulated.swift:93-188`). Failure sentences do not change.

Swift concurrency adds nothing here and is not used: a held effect waits for a step of the spec, never for time or another thread, so there is nothing to `await`. A held effect is in neither count of `Pending`, for the same reason.

Nothing changes on the wire or in the catalog.

## Modelling

Quint: `models/held_effects.qnt` is written by "Fire due timers when a spec's clock advances, and run chosen effects live", with `hold`, `advanceTime`, `fireTimer`, `tickInterval`, `runEffect` and `cancelHeld`. Replay only: every transition is on the main thread. This issue changes no existing transition, adds `stage` with the invariant `invStagedUsedOnceAtMatchingUrl` (a staged answer is consumed by at most one `runEffect` whose request matches its URL, or empty URL for `fail-http`), adds witness `stagedMismatchRejectedTest`, and makes `host/tests/HeldEffectsModelTests.swift` drive `HeldEffects` directly without a `Host`.

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes. Every spec with `stub-http`, `fail-http`, `run-effect`, `tick-interval` or `fire-timer` runs unaltered, and their failure sentences are compared as recorded. `host/tests/HeldEffectsModelTests.swift` covers `stage` conflicts, out-of-bounds indices, negative `advanceTime`, URL mismatches, and timers issued during `advanceTime` delivery waiting for the next step.

## Documentation

- `docs/architecture.adoc`, "Host structure", "The directories" (explanation): `HeldEffects` under `host/core/`, with its model.
- `docs/conventions.adoc`, "The models" (reference): the row for `models/held_effects.qnt` names `host/core/HeldEffects.swift`.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: no app's code changes, and every spec that holds an effect runs unaltered.

## Acceptance Criteria

- [ ] `host/core/HeldEffects.swift` imports Foundation only, compiles in the `host/core/` `-typecheck` step without AppKit, and handles `UInt16` kinds, protocol 26 answer envelopes, negative `advanceTime` refusal, staged-answer conflict/mismatch refusal, and snapshot-before-delivery for due timers.
- [ ] `host/driver/Simulated.swift` keeps step parsing and `Host.send` calls while delegating all held-effect state transitions to `HeldEffects`.
- [ ] `models/held_effects.qnt` adds `stage`, `invStagedUsedOnceAtMatchingUrl`, and `stagedMismatchRejectedTest`; `quint test` and `quint run` pass.
- [ ] `host/tests/HeldEffectsModelTests.swift` drives `HeldEffects` without `Host` and passes in plain, ASan, and TSan builds; all specs and `blueprint run check` pass without dump changes.
- [ ] `docs/architecture.adoc` and `docs/conventions.adoc` are updated and `blueprint run docs` builds cleanly.

## References

- `roc-native-windows/host/src/spec/effects.rs`, the same table on Windows, with its own unit tests in the file.
- "Fire due timers when a spec's clock advances, and run chosen effects live", which extends the same rules.
