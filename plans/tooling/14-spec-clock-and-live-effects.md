---
title: Fire due timers when a spec's clock advances, and run chosen effects live
area: tooling
kind: feature
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [host/Simulated.swift, host/Spec.swift, host/Effects.swift, host/Boot.swift, cli/Spec.roc, scripts/src/Spec.roc, docs/specs.adoc, docs/test.adoc, examples/stopwatch/tests/specs, tests/apps/http]
---

A spec moves time and the app's timers follow: `(advance-time 2300)` fires every one-shot timer that falls due, in order, so a spec reads as what a person waits for. A spec can also run HTTP for real against a loopback server while its timers stay virtual, and can seed session storage. Today `advance-time` moves the clock and times out HTTP requests, and no timer fires (`host/Simulated.swift:140-148`): each timer needs its own `(fire-timer MS)` or `(run-effect N)`, so the spec has to know the delays the app chose. `(live-effects)` is all or nothing: it drops the whole table of held effects (`host/Spec.swift:92`), and the parser takes no argument (`cli/Spec.roc:720-721`). Setup seeds local storage only (`host/Spec.swift:104-106`).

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

| Form | Does |
|---|---|
| `(advance-time MS)` | moves the clock; then, in issue order, answers `Timeout` to each HTTP request whose timeout has passed and fires each one-shot timer whose delay has passed since it was issued. A timer issued while one of those is delivered waits for the next `advance-time`. |
| `(fire-timer MS)` | fires the first pending timer of that delay early, as now. |
| `(tick-interval MS)` | unchanged: intervals tick only when told. |
| `(live-effects)` | every held kind runs for real on the real clock, as now. |
| `(live-effects http)` | HTTP requests go out; timers and intervals stay held on the virtual clock. |
| `(live-effects time)` | timers and intervals run on the real clock; HTTP stays held. |
| `(session-storage "key" "value")` | a pair in session storage at mount. |

These are the Windows runner's rules (`roc-native-windows/docs/spec-runner.adoc:303-310`, `:353-354`, `:265-270`). Two Windows forms are left out because this host has nothing behind them: `(set-wall-time)`, since the host has one clock and no monotonic reading for Roc, and `(tick-interval MS coalesced)`, since each tick here is already its own turn (`host/Simulated.swift:86-90`).

The first row changes what a spec means: one that advances past a timer's delay and then names the timer with `fire-timer` fails with "no timer of N ms is pending", and drops that line. No committed spec should change. `advance-time` appears only in the specs of Stopwatch and of http-fetch, which Releases replaces; they time out requests and tick intervals, and `fire-timer` only in `bench/grid`, which never advances the clock.

## Host work

Main-thread code, under `ROC_SPEC` only.

- `HeldEffect` already records `issuedAt` and its delay (`host/Simulated.swift:20`, `:46-51`). `advance-time` collects the pending timers with `issuedAt + ms <= clock` before it delivers any, then fires them in issue order through `tick`.
- `HeldEffects` gains the set of kinds it holds. `Host.hold` (`host/Simulated.swift:64-76`) returns false for a kind that is live, and the effect then takes the real path in `Host.effect` (`host/Effects.swift:13-29`). A live timer under `(live-effects time)` stamps the real time, as it does outside a spec.
- `setUp` (`host/Spec.swift:97-117`) reads `live` with its optional kinds and a `session-storage` line, which writes `SessionStorage.values` (`host/Boot.swift:74-76`) before boot section 11 reads it.

No new system symbol.

## Modelling

Quint: `models/held_effects.qnt` covers the table of held effects (`HeldEffects`, `host/Simulated.swift:13-90`), where a turn can issue an effect while another is being answered. State: the virtual clock, the held effects with their kind, issue time and delay or timeout, and the set of live kinds. Actions, named as the host's: `hold`, `advanceTime`, `fireTimer`, `tickInterval`, `runEffect`, `cancelHeld`. Invariants: `invFiresInIssueOrder`; `invNeverFiresEarly`; `invIssuedDuringDeliveryWaits`, a timer issued by a turn that `advanceTime` caused is not fired by that same step; `invLiveKindNeverHeld`; `invOneAnswerPerEffect`. Witnesses: a timer whose handler starts a timer of 0 ms; a request that times out at the same instant a timer falls due. `host/tests/HeldEffectsModelTests.swift` replays the model's generated traces against `HeldEffects` and restates the two witnesses. Replay only: every transition is on the main thread, so no log is validated.

roc-star: `tests/star/spec/correctness.roc` gains the setup forms: `(live-effects)` with zero or one kind and `(session-storage …)` parse and lower to the lines the host reads, and any other kind is refused with the kinds there are.

## Tests

`cli/Spec.roc` `expect`s for the three `live-effects` forms and `session-storage`. A spec passes a timer's delay in two `advance-time` steps, as the example above does. One spec runs under `(live-effects time)` with a real 50 ms timer and a `(wait 300)`, while an HTTP request it issued stays held and is counted by `(expect-pending-effects 1)`; that shows the two kinds apart without a server. The first is Stopwatch's countdown spec; the second runs against the fixture `tests/apps/http`.

## Documentation

- `docs/specs.adoc`, "Effects" (reference): `advance-time` fires due timers and in what order, `fire-timer` fires one early, and intervals tick only when told. "Setup" (reference): the two `live-effects` kinds and `session-storage`. `docs/test.adoc` (how-to) gains "Test something that waits", written against Stopwatch's countdown spec.
- Release notes: "In a spec, `(advance-time)` now fires the timers that fall due; drop a `(fire-timer)` that followed it. `(live-effects http)` and `(live-effects time)` run one kind for real."

## Examples

Stopwatch (`examples/stopwatch`) is the home. Its countdown gets a spec that advances the clock past zero in two steps and checks that it finished, with no `fire-timer`, and the spec's comments say why a spec moves time itself. The `live-effects` kinds are covered in the fixture `tests/apps/http`.

## Open questions

- Whether intervals should tick with `advance-time` too. I'd keep `tick-interval`, as Windows does: an interval that ticks 60 times in one `advance-time` makes 60 turns the spec did not ask for.

## References

- `roc-native-windows/docs/spec-runner.adoc`, "Simulate and run effects"
- `docs/apps.adoc` today, "Effects" and "Setup"
