---
title: Record run loop passes and input-to-display latency
area: observatory
kind: feature
size: M
depends_on: ["Record layout passes, effects and worker jobs in a capture", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/observe/ObserveRunLoop.swift (new), host/observe/Observe.swift, host/observe/ObserveWriter.swift, host/observe/ObserveSchema.swift, host/observe/ObserveSummary.swift, host/app/Main.swift, host/app/App.swift, host/app/Host.swift, host/window/WindowHost.swift, host/window/Hover.swift, host/interfaces.json, host/PROVENANCE.md, models/run_loop_passes.qnt (new), host/tests/RunLoopPassesModelTests.swift (new), observatory/queries/input_latency.sql, cli/Observe.roc, docs/observatory.adoc, docs/architecture.adoc, docs/releasing.adoc, docs/checking.adoc, docs/captures.adoc, docs/conventions.adoc]
---

An author can ask of a capture how long after a click or a key press the
window showed the result, and see main-thread time that no turn accounts
for: AppKit dispatching the event, laying out and drawing. Today only
`ROC_BENCH=1` measures from an input event, for pointer moves, and it does
so by forcing the window to draw inside the operation
(`host/driver/Bench.swift`, `host/window/Hover.swift`), which changes what it
measures. Without `ROC_BENCH` the host has no record of time spent outside
its own code.

## Host work

The main run loop gets one observer, added in `Main.main` (`host/app/Main.swift`)
only when a capture records (so `host-tests`, which omit `Main.swift`, install
no run loop observer), and removed and invalidated cleanly when `AppDelegate.applicationWillTerminate` (`host/app/App.swift`) calls `stop`
(`CFRunLoopRemoveObserver` / `CFRunLoopObserverInvalidate`). It is created
with `CFRunLoopObserverCreateWithHandler` for the common modes, with the
lowest priority (`CFIndex.max`) so it runs after every other observer of the
same activity, and its handler runs on the main thread.

A pass is one trip round the loop that did work: from `afterWaiting`, or
from `beforeTimers` when the loop did not sleep, to `beforeWaiting`. Each
pass that lasted more than 100 microseconds or held a turn is a tick of
kind `poll`. The ticks the host already records (`deliver`, `paint`) nest
inside it by time. The pass's duration less the nested ticks is the main
thread's time in AppKit and the system, the figure nothing reports today.
`slow_ticks.sql` then lists a pass that stalled the window even when no
turn ran in it.

A modal panel or a menu runs a run loop of its own inside a pass. The
observer sees its `entry` and `exit`, closes the outer pass at `entry` and
opens a new one at `exit`, so an open panel a user leaves up for a minute
is a run of short inner passes and no minute-long stall.

An input row follows one user event through the host. When a `deliver`
tick begins in `Host.send` (`host/app/Host.swift`), the host reads
`NSApp.currentEvent`. A key, mouse button, scroll or pointer event that has
not been seen yet gets an `input` row at `standard` detail (pending input
tracking is capped at 64 in-flight entries; any overflow or a turn with no
`sync` closes cleanly with `sync_id = NULL` at pass end or `stop`):

```sql
CREATE TABLE input (
    id INTEGER PRIMARY KEY,
    window_id INTEGER NOT NULL,
    msg INTEGER NOT NULL,
    os_time_ms INTEGER,
    received_ns INTEGER NOT NULL,
    turn_id INTEGER,
    turn_end_ns INTEGER,
    sync_id INTEGER,
    sync_end_ns INTEGER,
    painted_ns INTEGER
);
```

| Column | Holds |
|---|---|
| `window_id` | the `WindowHost` id associated with the event's window |
| `msg` | the event's type, as `NSEvent.EventType`'s raw value |
| `os_time_ms` | `NSEvent.timestamp` in ms (`NULL` if `<= 0` or after `received_ns`, avoiding negative queue latency) |
| `received_ns` | when the host's handler began |
| `turn_id`, `turn_end_ns` | the first turn it caused (`NULL` if zero turns ran) |
| `sync_id`, `sync_end_ns` | the layout pass that applied it (`NULL` if no sync ran) |
| `painted_ns` | the end of the first run loop pass after that sync (`NULL` on `stop` before pass end or if CA/AppKit commit ordering runs after the observer) |

Reading the current event at one site covers every control's action, the
key monitor (`host/app/Host.swift`) and the pointer tracking
(`host/window/Hover.swift`) without a change to any of them. The row holds
the event's type and times. It holds no key code, character or pointer
position.

`painted_ns` is when the main thread finished the pass in which AppKit laid
out and drew the change. It is earlier than the moment the pixels reach the
screen, which the window server decides. The `input` family's
`measurement_status` reason says so.

`input_latency.sql` (`InputLatency` query tag in `cli/Observe.roc`) is ported
with event type names in place of window message names. It reports queue time
(`received_ns` less the event's time) and the time to the end of the turn,
of the sync and of the pass. The exit summary gains an `input` line with the
50th and 95th percentile to `painted_ns`.

Core Foundation is a new library in `host/interfaces.json`
(`/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation`).
Six symbols join the entry: `_CFRunLoopGetMain`,
`_CFRunLoopObserverCreateWithHandler`, `_CFRunLoopAddObserver`,
`_CFRunLoopRemoveObserver`, `_CFRunLoopObserverInvalidate`, and
`_kCFRunLoopCommonModes`. Each has a page in Apple's Core Foundation
documentation and a declaration in `swiftlang/swift-corelibs-foundation`
(`CFRunLoop.h`).

## Modelling

Quint: `models/run_loop_passes.qnt` (`module run_loop_passes_rules`, `const`
bounds, `step = any { nondet ... }` without `lastAction`, `allInvariants`)
models the observer's bookkeeping. Its state is the stack of run loops with
the pass open at each depth, the ticks open inside the current pass, and
each input row's stages. The actions carry the activities and the host's
names: `afterWaiting`, `beforeTimers`, `beforeWaiting`, `entry`, `exit`,
`send` (a `deliver` tick), `fire` (a `paint` tick), `sync` and `stop`. The
invariants:

- at most one pass is open, and it belongs to the innermost run loop;
- a `deliver` or `paint` tick lies inside exactly one pass;
- an input row's times are in order: event, received, turn end, sync end,
  painted;
- one event gets one input row, however many turns it caused;
- a pass open at `stop` is closed at `stop`, and none is recorded after.

Witness runs worth keeping: `modalPanelInsidePassTest`,
`busyLoopWithoutSleepTest` (passes with no `afterWaiting`) and
`quitInsidePassTest`. The host test, `host/tests/RunLoopPassesModelTests.swift`,
feeds the bookkeeping the same activity sequences, with no run loop
running. The model is replay only: every transition is on the main
thread, so real runs add no order the replay lacks, and nothing is
recorded in the `transitions` family.

roc-star: none. This issue adds no Roc. Input latency is the one figure in
a capture a suite has no counterpart for, since a suite runs no window.

## Tests

The check records the counter's `increment` spec. A driven click has no
`NSEvent`, so the spec proves only that passes are recorded: `ticks` has
`poll` rows and every `deliver` tick lies inside one. Input rows need real
events. The unit test covers their bookkeeping with supplied events, and a
contributor verifies the real path by hand with `dev --observe`.

## Documentation

- `docs/captures.adoc` gains the run loop pass and `input` tables
  (reference), with the stages and the meaning of `painted_ns`: the end of
  the main thread's work, which is earlier than the screen.
- `docs/observatory.adoc` gains "Measure how long a keystroke takes"
  (how-to), written against Contacts (`examples/contacts`) with its
  10,000-card fixture. A driven spec has no input rows, so this is the one
  how-to in the chapter a person follows by hand, and it says so.
- `docs/architecture.adoc`, "Effects and threads" (explanation), notes the
  observer.
- `docs/releasing.adoc`, "Checks by hand" gains "Input latency", and `docs/checking.adoc` links it.
- `docs/conventions.adoc`, "The models" (reference): `models/run_loop_passes.qnt`, replay only.
- Release notes: "A capture records each run loop pass and how long each
  input took to reach the window."

## Examples

Contacts (`examples/contacts`) is the subject of the how-to. No app's code
changes, and nothing is added to a README.

## Decisions

- **Lowest-priority `beforeWaiting` observer for `painted_ns`**: Use a `CFIndex.max` `beforeWaiting` observer as `painted_ns`, verified against `bench/grid`'s forced `displayIfNeeded` timing; if macOS 15+ AppKit/CoreAnimation commits after `beforeWaiting` at that priority, set `painted_ns = NULL` while keeping `poll` pass ticks intact.
- **`NSEvent.timestamp` and `CLOCK_UPTIME_RAW` alignment**: Treat both as the same uptime clock, and write `os_time_ms = NULL` if an event carries a zero or future timestamp (`os_time_ns > received_ns`) rather than recording negative queue latency.

## Acceptance Criteria

- [ ] `host/observe/ObserveRunLoop.swift` registers a `CFIndex.max` `CFRunLoopObserver` from `Main.main` (`host/app/Main.swift`) when recording, splits nested modal/menu loops via `entry`/`exit`, records `poll` ticks (`> 100 us` or containing a turn), and removes/invalidates the observer when `AppDelegate.applicationWillTerminate` (`host/app/App.swift`) stops the recorder.
- [ ] `Host.send` records `input` rows (bounded to 64 pending entries, `os_time_ms = NULL` on invalid/future timestamps, closing cleanly on `sync` or pass end with `sync_id = NULL` when no sync occurred).
- [ ] `observatory/queries/input_latency.sql` (`InputLatency` in `cli/Observe.roc`) runs cleanly under `dqs_dml off` / `dqs_ddl off`, and `ObserveSummary` adds the `input` p50/p95 exit summary line.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `CoreFoundation` with the 6 `CFRunLoop` symbols and public evidence; `blueprint run build -- host --reproduce` passes for both targets.
- [ ] `models/run_loop_passes.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 3 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/RunLoopPassesModelTests.swift` passes under `blueprint run check -- host-tests`.
- [ ] `examples` stage verifies Counter's `increment` capture contains `poll` ticks enclosing `deliver` ticks; `docs/captures.adoc`, `docs/observatory.adoc`, `docs/architecture.adoc`, `docs/releasing.adoc`, `docs/checking.adoc`, and `docs/conventions.adoc` pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- Windows precedent: `host/src/window/recording.rs` (the `input` rows and
  their `painted_ns`); `host/src/observe/schema.sql` (`input`, `ticks`);
  `observatory/queries/input_latency.sql`, `slow_ticks.sql`.
- This repository: `host/driver/Bench.swift` (`Bench.now()` / `eventTime`).
- https://developer.apple.com/documentation/corefoundation/cfrunloopobservercreatewithhandler(_:_:_:_:_:)
- https://developer.apple.com/documentation/corefoundation/cfrunloopactivity
- https://developer.apple.com/documentation/appkit/nsapplication/currentevent
- https://developer.apple.com/documentation/appkit/nsevent/timestamp
