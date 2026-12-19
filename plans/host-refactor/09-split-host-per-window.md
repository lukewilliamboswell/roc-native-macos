---
title: Split Host into the app's engine side and a WindowHost per window
area: host-refactor
kind: refactor
size: L
depends_on: ["Collect the AppKit-free logic in host/core and compile it alone", "Adopt Swift 6 mode and the main actor as the page's threading model", "Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [host/app/Host.swift, host/app/App.swift, host/core/TurnQueue.swift (new), host/window/WindowHost.swift (new), host/window/Views.swift, host/window/Frames.swift, host/window/Hover.swift, host/window/Keys.swift, host/effects/Files.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/driver/Bench.swift, host/drawing/Drawing.swift, host/tests/TurnQueueModelTests.swift (new), host/tests/HostSplitTests.swift (new), models/turn_queue.qnt (new), docs/architecture.adoc, docs/conventions.adoc]
---

The host has one object for the app's engine and one for each window, so a second window, a sheet or a dialog has a place to keep its state. Today both live in `Host`: its initialiser takes the one `NSWindow` (`host/Host.swift:75`), `AppDelegate` holds one `Host` and makes it with `Host(window:)` (`host/App.swift:21`, `37`, `79`), and the engine's fields sit beside the window's page, document and layout flags (`host/Host.swift:23-73`). The page's file handles are a process global (`fileHandles`, `host/Files.swift:175`), so an engine abandoned by `reload()` keeps its slots in a 64-slot table that is never reset. This issue divides the state and still makes exactly one window.

## Host work

`Host` keeps what there is one of for each engine. `WindowHost` takes what a window has. The division follows the one "Open several windows over one store with Ui.windows" asks for:

| Stays in `Host` | Moves to `WindowHost` |
|---|---|
| `engine`, the turn queue (`applying`, `queued`) | `window`, `page`, `document` |
| `nodes`, `refs`, `templates`, `root` | the top stack's fill constraints (`host/Host.swift:102-120`) |
| `byView`, `dirty`, `documentKeys` | `flexible`, `relayout` |
| `constraints`, `framedViews` | `hovered` and the content view's tracking area |
| `timers`, `flights`, `http`, `files`, `work`, `ports`, `audio` | `windowRoom`, `refit` and the measuring half of `sync` (`host/Views.swift:860-932`) |
| the page's `HandleTable`, moved from the global | the window's dump (`host/Dump.swift:15`) |
| `specSteps`, `held`, `bench`, `keyMonitor` | panels' parent window (`host/Files.swift:387`, `428`) |

`Host` holds `windows: [WindowHost]` with one element, and a function `window(of: Node) -> WindowHost` that answers it. Every site that reads `self.window` today asks that function with the node it is working on, or uses the window of the event it is handling, as the key path does for its first responder (`host/Host.swift:146-149`, `host/Keys.swift:140-141`). With one window both answers are the window there is now. `sync` keeps grouping dirty nodes by their nearest element with a view (`host/Views.swift:889-907`) and then hands each group to its window, so a later second window is measured only when one of its nodes is dirty.

What belongs to the app and to no window stays with `Host`, and its files go in `host/app/`: the key monitor today, and the menu bar, the Dock menu and status items when the menu issues add them. There is one key monitor for the app. It finds the `WindowHost` of `event.window`, where it compares that with the one window now (`host/Host.swift:147`).

`AppDelegate` makes the `Host`, and the `Host` makes its window. `reload()` makes a fresh `Host` in the same `NSWindow`, as it does now (`host/App.swift:76-85`); the fresh `Host` has a fresh handle table, which ends the leaked slots. `roc_dealloc` on the main thread offers an address to the table of the `Host` that is live, where it names the global now (`host/Runtime.swift:56-66`); an abandoned engine is never run again and frees nothing. The page's table stays Swift's and stays found from the main thread. The main thread is no executor of the worker runtime, so nothing here changes when worker instances move onto coroutines. `SpecScreen.room` stays one value: every driven window is on the spec's one virtual screen.

The turn queue becomes a type, `TurnQueue`, in `host/core/`. It holds `applying`, `queued`, and whether the engine is halted or dropped, and it decides; `Host.send` does what it says. Its transitions, named for what `host/Host.swift:153-183` does today:

- `send(event)` answers `run` when no batch is being applied and the engine is live, `queued` when one is, and `dropped` when the engine is halted or dropped;
- `beginApply` and `endApply` bracket `Host.apply`;
- `acknowledge` puts the startup acknowledgement ahead of everything queued (`host/Host.swift:437`);
- `drain` answers the oldest queued event, or nothing;
- `retire` ends it, for a halt, a drop and a reload alike.

These are the action names of `models/turn_queue.qnt`. An effect answered from another thread is posted to the main actor and then calls `Host.send`, so it enters by `send` like an AppKit event, whether it was posted as a block or as a task.

`Host`, `WindowHost` and `TurnQueue` are `@MainActor`, and every transition is a synchronous function. The queue is still needed under Swift concurrency. The compiler rules out a second turn starting at an `await`, since a turn has none, but it cannot see a synchronous callback from AppKit during a batch, or a run loop run inside a turn by a menu, a modal dialog or a drag (measured in "Adopt Swift 6 mode and the main actor as the page's threading model"). `TurnQueue` is the host's answer to both.

Three turns do not go through `send` today: the mount (`host/Host.swift:139`), a file event (`host/Files.swift:260`) and a work answer that carries files (`host/Workers.swift:1070`). The two file turns wait for a batch to finish by re-posting themselves, and none of the three drains the queue afterwards, so an event queued during one waits for the next `send`. `deliverFiles` has no `halted` check of its own (`host/Files.swift:237-260`). `TurnQueue` gives these their own transition, `sendDirect`, that keeps today's order exactly, so that the difference is written down in one place.

Everything here runs on the main actor. No wire, attribute or event changes, and nothing joins `host/interfaces.json`.

## Modelling

Quint: this issue writes `models/turn_queue.qnt`, as "Check host state machines with Quint models in the gate" assigns it. Replay only: every transition is on the main thread. An answer from another thread enters the machine at `send`, after its hop, so no crossing is part of it. The actions are `TurnQueue`'s transitions under their own names (`send`, `beginApply`, `endApply`, `drain`, `acknowledge`, `retire`, and `sendDirect` for the three turns that bypass `send`). `step` calls each inside `any { … }` with `nondet` names equal to the action's parameter names, and there is no `lastAction` variable.

One invariant is false without `sendDirect`. `invQueueEmptyWhenIdle` does not hold for the host as it stands: after a mount whose batch carries a `STARTUP_ACK`, or after a file turn that queued one, the queue holds an event and nothing is running. The model states the invariant for turns that entered by `send`, and keeps the other case as a witness, `strandedAfterMountTest`, until the open question below is decided. The other four invariants (`invOneTurnAtATime`, `invQueuedInArrivalOrder`, `invAcknowledgeFirst`, `invNoTurnAfterRetire`) hold as written.

`host/tests/TurnQueueModelTests.swift` replays the traces the model generates against `TurnQueue`, restates each witness as a case of the same name, and runs a seeded walk. The queue can be made and stepped with an engine that only records what it is given.

The state one window owns is not modelled in this issue, because one window cannot interleave with another. The model of windows opening and closing against turns belongs to "Open several windows over one store with Ui.windows".

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes: every spec runs against one `Host` with one `WindowHost` and must pass untouched. Two new unit cases in `host/tests/HostSplitTests.swift` use what the split makes possible. One makes a `Host` with no Roc program, using the engine stub from "Unit-test the Swift host in the check gate", applies a recorded batch and compares `dumpWindow()`. The other makes two `Host`s in turn, as `reload()` does, and checks that the second starts with 64 free handle slots.

`bench/rows/run.sh --smoke` and `bench/grid`'s specs must hold their bounds, since `sync` is on the path of every turn.

## Documentation

- `docs/architecture.adoc`, "How it fits together" (explanation): the two objects and which state each holds.
- `docs/architecture.adoc`, "Effects and threads" (explanation): the turn queue's states and transitions as a Mermaid state diagram, with the two ways into a running turn that it exists for.
- `docs/architecture.adoc`, "Host structure", "The directories" (explanation): `WindowHost` and `TurnQueue`. "Boot": a reload starts with an empty handle table.
- `docs/conventions.adoc`, "The models" (reference): the row for `models/turn_queue.qnt`, replay only.
- Release notes: "A development reload no longer uses up file-handle slots."

## Examples

No home among the nine apps and no fixture: one window is made as before and no app's code changes.

## Open questions

- Whether the mount and the two file turns should drain the queue like any other turn. I recommend yes, as a second commit in this issue with a spec that shows the change, once the maintainer confirms the wait is unintended. I could not tell from the code or the manual whether roc-signals' engine expects the startup acknowledgement before the first event or only with it.
- Moving `fileHandles` into `Host` changes one observable thing: after a reload, files held by the abandoned engine no longer count against the 64. I recommend doing it here. It is the only way the table can belong to the engine, and the old behaviour is a leak nobody relies on.
- Whether `constraints` and `framedViews` should be per window. I recommend leaving them per engine, keyed by view as they are: a view is in one window, and moving them buys nothing until a window is closed, when its views' entries go with their nodes.

## References

- "Open several windows over one store with Ui.windows" (windows): its table of the places that assume one window is the list this issue routes through `window(of:)`.
- The menus area asks for a home for the menu bar at app level, key routing by `event.window` and a way from a node to its window; `Host`, the key monitor above and `window(of:)` are those.
- "Take roc-signals engine 0.10.0 and own the platform's services" changes the batch loop's opcodes and nothing this issue divides, so the two can land in either order; this one first keeps the upgrade's diff out of a file that is being split.
- `roc-native-windows/docs/ui.adoc`, "Windows and dialogs": one store, several windows.
- `roc-native-windows/models/host_pump.qnt` and `roc-native-windows/models/window_ownership.qnt`, as precedent.
