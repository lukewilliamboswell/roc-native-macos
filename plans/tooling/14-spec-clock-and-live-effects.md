---
title: Fire due timers when a spec's clock advances, and run chosen effects live
area: tooling
kind: feature
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [host/driver/Simulated.swift, host/driver/Spec.swift, host/effects/Effects.swift, host/app/Boot.swift, models/held_effects.qnt (new), host/tests/HeldEffectsModelTests.swift (new), cli/Spec.roc, scripts/src/Spec.roc, docs/specs.adoc, docs/test.adoc, examples/stopwatch/tests/specs, tests/apps/http]
---

A spec moves time and the app's timers follow: `(advance-time 2300)` fires every one-shot timer that falls due, in order, so a spec reads as what a person waits for. A spec can also run HTTP for real against a loopback server while its timers stay virtual, and can seed session storage. Today `advance-time` moves the clock and times out HTTP requests, and no timer fires (`host/driver/Simulated.swift`): each timer needs its own `(fire-timer MS)` or `(run-effect N)`, so the spec has to know the delays the app chose. `(live-effects)` is all or nothing: it drops the whole table of held effects (`host/driver/Spec.swift`), and the parser takes no argument (`cli/Spec.roc:720-721`). Setup seeds local storage only (`host/driver/Spec.swift`).

## Proposed API

```scheme
(test "a toast clears after three seconds"
  (setup
    (session-storage "draft" "Buy milk")
    (live-effects http))
  (steps
    (click (button "Save"))
    (expect-visible (text "Saved"))
    (advance-time 2999)
    (expect-visible (text "Saved"))
    (advance-time 1)
    (expect-absent (text "Saved"))))
```

```roc
## Which held effect kinds run for real in a spec.
LiveEffects : [None, All, HttpOnly, TimeOnly]
```

| Form | Does |
|---|---|
| `(advance-time MS)` | moves the clock by non-negative `MS`; then, in issue order, answers `Timeout` to each pending HTTP request whose timeout has passed and fires each pending one-shot timer whose delay has passed since it was issued. A timer issued while one of those is delivered waits for the next `advance-time`. |
| `(fire-timer MS)` | fires the first pending timer of that delay early, as now. |
| `(tick-interval MS)` | unchanged: intervals tick only when told. |
| `(live-effects)` | every held kind runs for real on the real clock, as now (`All`). |
| `(live-effects http)` | HTTP requests go out (`HttpOnly`); timers and intervals stay held on the virtual clock. |
| `(live-effects time)` | timers and intervals run on the real clock (`TimeOnly`); HTTP stays held. |
| `(session-storage "key" "value")` | seeds a pair in session storage at mount. |

`cli/Spec.roc` enforces three parse-time constraints:
- `(advance-time MS)` rejects negative `MS` and values that would overflow `I64` milliseconds.
- `(live-effects ...)` accepts zero arguments or one argument (`http` or `time`); any unknown kind or extra argument is a parse error naming `http` and `time`.
- `(session-storage KEY VALUE)` rejects non-string keys/values; repeated keys overwrite earlier pairs in order so the last value wins.

These follow the Windows runner's rules (`roc-native-windows/docs/spec-runner.adoc`), minus `(set-wall-time)` (no separate wall vs monotonic reading for Roc here) and `(tick-interval MS coalesced)` (each tick here is already its own turn).

A spec that advances past a timer's delay and then calls `(fire-timer MS)` fails with `"no timer of N ms is pending"` and drops that line. No committed spec breaks (`advance-time` is used only in Stopwatch and `http-fetch`, and `fire-timer` only in `bench/grid`, which never advances the clock).

## Host work

`@MainActor` code in the spec driver, active only under `ROC_SPEC` (`scripts/src/Spec.roc` kept byte-identical to `cli/Spec.roc`):

- `HeldEffect` already records `issuedAt` and its delay (`host/driver/Simulated.swift`). Before delivering any turn during `advance-time`, `advance-time` updates `steps.clock` using overflow-checked addition (`Int64.max` ceiling, failing cleanly on overflow) and snapshots the pending HTTP timeouts (`timeoutMs > 0 && issuedAt + Int64(timeoutMs) <= steps.clock`) and due one-shot timers (`issuedAt + Int64(delay) <= steps.clock`) in issue order. Before delivering each entry in the snapshot, it re-checks `effect.state == .pending` so an earlier turn in the same `advance-time` batch that cancelled a later effect prevents delivery. Any effect issued during delivery gets the new `steps.clock` and waits for a later step.
- Post-M3 #30 (`05-engine-0-10-0.md`), `Host.hold` takes `kind: UInt16` and answers via `Host.answer(id, payload, last: ..., as: .timer)` (`last: true` for HTTP/one-shot timers, `last: false` for interval ticks).
- `HeldEffects` stores `live: LiveEffects` (held as a closed Swift enum `.none`, `.all`, `.httpOnly`, `.timeOnly`). `Host.hold` returns `false` for a kind covered by `live`, letting `Host.effect` (`host/effects/Effects.swift`) take the real path. Under `timeOnly`, real timers stamp real wall time as outside a spec.
- `setUp` (`host/driver/Spec.swift`) reads `live` (`all`, `http`, `time`) and `session-storage` lines, writing `SessionStorage.values` (`host/app/Boot.swift`) before boot section 11 reads it. `Spec.lower` maps `LiveEffects` to `0\tlive` / `0\tlive\thttp` / `0\tlive\ttime`.

No new system symbol joins `host/interfaces.json`.

## Modelling

Quint: `models/held_effects.qnt` covers `HeldEffects` (`host/driver/Simulated.swift`), where a turn can issue or cancel an effect while `advanceTime` is delivering another. State: the virtual clock, the ordered list of held effects (`id`, `kind`, `issuedAt`, `ms`, `state`), and `live` (`None | All | HttpOnly | TimeOnly`). Actions match the Swift names: `hold`, `advanceTime`, `fireTimer`, `tickInterval`, `runEffect`, `cancelHeld`. Invariants:
- `invFiresInIssueOrder`
- `invNeverFiresEarly`
- `invIssuedDuringDeliveryWaits` (a timer issued during a turn triggered by `advanceTime` is not fired in that same `advanceTime` step)
- `invLiveKindNeverHeld`
- `invOneAnswerPerEffect` (except repeating intervals)

Witnesses: `zeroMsTimerDuringAdvanceTest` (a timer whose handler starts a 0 ms timer waits for the next `advanceTime`), `cancelLaterDueTimerTest` (a due timer cancelled by an earlier turn in the same `advanceTime` batch is not fired), and `timeoutAndTimerSameInstantTest` (an HTTP request and timer due at the same millisecond fire in issue order). `host/tests/HeldEffectsModelTests.swift` replays generated traces against `HeldEffects` and restates the witnesses. Replay only: every transition is on the main thread, so no capture log is validated.

roc-star: `tests/star/spec/correctness.roc` covers `(live-effects)` (zero or one kind) and `(session-storage ...)`: valid forms round-trip through `Spec.parse` and `Spec.lower`, and invalid kinds, extra arguments, or negative `advance-time` values are refused without crashing.

## Tests

`cli/Spec.roc` `expect`s cover all three `live-effects` forms, `session-storage`, and negative tests for `(live-effects foo)`, `(live-effects http time)`, and `(advance-time -1)`. Stopwatch's countdown spec advances the clock past zero in two steps (`2999`, then `1`) without `fire-timer`. A spec in `tests/apps/http` runs under `(live-effects time)` with a real 50 ms timer and `(wait 300)` while an HTTP request stays held (`(expect-pending-effects 1)`), proving the two kinds separate without a server.

## Documentation

- `docs/specs.adoc`, "Effects" and "Setup" (reference): `advance-time` firing due timers in issue order, `fire-timer` early firing, intervals staying manual, `live-effects` forms, and `session-storage`.
- `docs/test.adoc` (how-to): add "Test something that waits", written against Stopwatch's countdown spec.
- Release notes: "In a spec, `(advance-time)` now fires the timers that fall due; drop any `(fire-timer)` that followed it. `(live-effects http)` and `(live-effects time)` run one kind for real, and `(session-storage)` seeds session storage."

## Examples

Stopwatch (`examples/stopwatch`) gains a countdown spec that advances the clock past zero in two steps and verifies completion without `fire-timer`, with comments explaining why specs advance virtual time. `live-effects` kinds are covered in the fixture `tests/apps/http`.

## Decisions

- **Keep intervals out of `advance-time`**: Intervals continue to tick only on `(tick-interval MS)`, matching Windows. Auto-ticking intervals on `advance-time` would inject dozens or thousands of unwanted turns when advancing past an HTTP timeout.

## Acceptance Criteria

- [ ] `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`) parses and lowers `(live-effects)`, `(live-effects http)`, `(live-effects time)`, and `(session-storage "key" "value")`, rejecting unknown `live-effects` kinds, multi-kind lists, and negative `advance-time` delays.
- [ ] `host/driver/Simulated.swift` snapshots due timers and HTTP timeouts in issue order before delivering turns during `advance-time`, skips entries cancelled mid-batch, defers newly issued timers to the next step, guards against `Int64` clock overflow, and honors `LiveEffects` per kind.
- [ ] `models/held_effects.qnt` passes `quint test` and `quint run --mbt` with all five invariants and three witnesses, and `host/tests/HeldEffectsModelTests.swift` replays generated traces against `HeldEffects`.
- [ ] `tests/star/spec/correctness.roc`, Stopwatch specs, and `tests/apps/http` specs pass; `docs/specs.adoc` and `docs/test.adoc` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/docs/spec-runner.adoc`, "Simulate and run effects"
- `docs/specs.adoc` ("Effects" and "Setup")
