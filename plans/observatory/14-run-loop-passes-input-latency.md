---
title: Record run loop passes and input-to-display latency
area: observatory
kind: feature
size: M
depends_on: ["Record layout passes, effects and worker jobs in a capture", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/ObserveRunLoop.swift (new), host/Observe.swift, host/ObserveWriter.swift, host/ObserveSummary.swift, host/Host.swift, host/App.swift, host/interfaces.json, host/PROVENANCE.md, models/run_loop_passes.qnt (new), host/tests/RunLoopPassesModelTests.swift (new), observatory/queries/input_latency.sql, docs/observatory.adoc, docs/architecture.adoc, docs/contributing.adoc, docs/captures.adoc]
---

An author can ask of a capture how long after a click or a key press the
window showed the result, and see main-thread time that no turn accounts
for: AppKit dispatching the event, laying out and drawing. Today only
`ROC_BENCH=1` measures from an input event, for pointer moves, and it does
so by forcing the window to draw inside the operation
(`host/Bench.swift:84-104`, `host/Hover.swift:87`), which changes what it
measures. Without `ROC_BENCH` the host has no record of time spent outside
its own code.

## Host work

The main run loop gets one observer, added in `Main.main` only when a
capture records. It is created with `CFRunLoopObserverCreateWithHandler`
for the common modes, with the lowest priority so it runs after every other
observer of the same activity, and its handler runs on the main thread.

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
tick begins in `Host.send` (`host/Host.swift:154`), the host reads
`NSApp.currentEvent`. A key, mouse button, scroll or pointer event that has
not been seen yet gets an `input` row at `standard` detail:

| Column | Holds |
|---|---|
| `msg` | the event's type, as `NSEvent.EventType`'s raw value |
| `os_time_ms` | `NSEvent.timestamp`, when the system took the event |
| `received_ns` | when the host's handler began |
| `turn_id`, `turn_end_ns` | the first turn it caused |
| `sync_id`, `sync_end_ns` | the layout pass that applied it |
| `painted_ns` | the end of the first run loop pass after that sync |

Reading the current event at one site covers every control's action, the
key monitor (`host/Host.swift:146`) and the pointer tracking
(`host/Hover.swift:35-36`) without a change to any of them. The row holds
the event's type and times. It holds no key code, character or pointer
position.

`painted_ns` is when the main thread finished the pass in which AppKit laid
out and drew the change. It is earlier than the moment the pixels reach the
screen, which the window server decides. The `input` family's
`measurement_status` reason says so.

`input_latency.sql` is ported with event type names in place of window
message names. It reports queue time (`received_ns` less the event's time)
and the time to the end of the turn, of the sync and of the pass. The exit
summary gains an `input` line with the 50th and 95th percentile to
`painted_ns`.

Core Foundation is a new library in the catalog. Four symbols join
`host/interfaces.json`: `_CFRunLoopGetMain`,
`_CFRunLoopObserverCreateWithHandler`, `_CFRunLoopAddObserver` and
`_kCFRunLoopCommonModes`. Each has a page in Apple's Core Foundation
documentation and a declaration in swiftlang/swift-corelibs-foundation
(`CFRunLoop.h`).

## Modelling

Quint: `models/run_loop_passes.qnt` models the observer's bookkeeping. Its
state is the stack of run loops with the pass open at each depth, the
ticks open inside the current pass, and each input row's stages. The
actions carry the activities and the host's names: `afterWaiting`,
`beforeTimers`, `beforeWaiting`, `entry`, `exit`, `send` (a `deliver` tick),
`fire` (a `paint` tick), `sync` and `stop`. Its `step` calls each action
directly inside `any { … }`. The invariants:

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
- `docs/contributing.adoc` gains "Check input latency by hand" (how-to).
- Release notes: "A capture records each run loop pass and how long each
  input took to reach the window."

## Examples

Contacts (`examples/contacts`) is the subject of the how-to. No app's code
changes, and nothing is added to a README.

## Open questions

- Does AppKit finish its layout and drawing before a lowest-priority
  `beforeWaiting` observer runs? Apple documents the observer's ordering
  and says nothing of where AppKit hooks its display cycle. Recommendation:
  build it, then compare `painted_ns` with the figure `ROC_BENCH` gets by
  forcing `displayIfNeeded` on `bench/grid`. If they disagree, record
  `painted_ns` as NULL and keep the pass ticks, which do not depend on the
  answer.
- Do `NSEvent.timestamp` and `CLOCK_UPTIME_RAW` agree across a sleep? Both
  are documented as time since startup, and `Bench` already subtracts one
  from the other (`host/Bench.swift:101`). Recommendation: treat them as one
  clock and drop an input row whose event time is later than its receipt.

## References

- Windows precedent: `host/src/window/recording.rs` (the `input` rows and
  their `painted_ns`); `host/src/observe/schema.sql` (`input`, `ticks`);
  `observatory/queries/input_latency.sql`, `slow_ticks.sql`.
- https://developer.apple.com/documentation/corefoundation/cfrunloopobservercreatewithhandler(_:_:_:_:_:)
- https://developer.apple.com/documentation/corefoundation/cfrunloopactivity
- https://developer.apple.com/documentation/appkit/nsapplication/currentevent
- https://developer.apple.com/documentation/appkit/nsevent/timestamp
