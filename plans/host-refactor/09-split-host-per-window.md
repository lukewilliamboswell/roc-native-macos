---
title: Split Host into the app's engine side and a WindowHost per window
area: host-refactor
kind: refactor
size: L
depends_on: ["Collect the AppKit-free logic in host/core and compile it alone", "Adopt Swift 6 mode and the main actor as the page's threading model", "Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [host/app/Host.swift, host/app/App.swift, host/core/TurnQueue.swift (new), host/window/WindowHost.swift (new), host/window/Views.swift, host/window/Frames.swift, host/window/Hover.swift, host/window/Keys.swift, host/effects/Files.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/driver/Bench.swift, host/drawing/Drawing.swift, host/tests/TurnQueueModelTests.swift (new), host/tests/HostSplitTests.swift (new), models/turn_queue.qnt (new), docs/architecture.adoc, docs/conventions.adoc]
---

The host has one object for the app's engine and one for each window, so a second window, a sheet or a dialog has a place to keep its state. Today both live in `Host`: its initialiser takes the one `NSWindow` (`host/app/Host.swift:75`), `AppDelegate` holds one `Host` and makes it with `Host(window:)` (`host/app/App.swift:21`, `37`, `79`), and the engine's fields sit beside the window's page, document and layout flags (`host/app/Host.swift:23-73`). The page's file handles (`pageHandles` after "Give the host's handle table a kind for each resource", originally `fileHandles` at `host/effects/Files.swift:175`) are a process global, so an engine abandoned by `reload()` keeps its slots in a 64-slot table that is never reset. This issue divides the state and still makes exactly one window.

## Host work

`Host` keeps what there is one of for each engine. `WindowHost` takes what a window has. The division follows the one "Open several windows over one store with Ui.windows" asks for:

| Stays in `Host` | Moves to `WindowHost` |
|---|---|
| `engine`, `turnQueue: TurnQueue` | `window`, `page`, `document` |
| `nodes`, `refs`, `templates`, `root` | the top stack's fill constraints (`host/app/Host.swift:102-120`) |
| `byView`, `dirty`, `documentKeys` | `flexible`, `relayout` |
| `constraints`, `framedViews` | `hovered` and the content view's tracking area |
| `timers`, `flights`, `http`, `files`, `work`, `ports`, `audio` | `windowRoom`, `refit` and the measuring half of `sync` (`host/window/Views.swift:860-932`) |
| `pageHandles: HandleTable`, moved from the global | the window's dump (`host/driver/Dump.swift:15`) |
| `specSteps`, `held`, `bench`, `keyMonitor` | panels' parent window (`host/effects/Files.swift:387`, `428`) |

`Host` holds `windows: [WindowHost]` with one element, and `window(of: Node) -> WindowHost` answers it (falling back to the primary window for detached or root nodes). Every site that reads `self.window` today asks `window(of:)` with the node it is working on, or uses the window of the event it is handling, as the key path does for its first responder (`host/app/Host.swift:146-149`, `host/window/Keys.swift:140-141`). With one window both answers are the window there is now. `sync` keeps grouping dirty nodes by their nearest element with a view (`host/window/Views.swift:889-907`) and then hands each group to its window, so a later second window is measured only when one of its nodes is dirty.

What belongs to the app and to no window stays with `Host`, and its files go in `host/app/`: the key monitor today, and the menu bar, the Dock menu and status items when the menu issues add them. There is one key monitor for the app. It finds the `WindowHost` of `event.window`, where it compares that with the one window now (`host/app/Host.swift:147`).

`AppDelegate` makes the `Host`, and the `Host` makes its `WindowHost`. `reload()` retires the old `Host`, creates a fresh `Host` in the same `NSWindow` (`host/app/App.swift:76-85`), and installs a fresh 64-slot `pageHandles` table, which ends the leaked slots from abandoned engines. `roc_dealloc` on the main thread offers an address to the `pageHandles` table of the live `Host` (`host/abi/Runtime.swift:56-66`); an abandoned engine never runs again and frees nothing. `constraints` and `framedViews` stay on `Host`, keyed by `ObjectIdentifier(view)` and pruned when a node's view is removed or the `Host` retires. The main thread is no executor of the worker runtime, so nothing here changes when worker instances move onto coroutines. `SpecScreen.room` stays one value: every driven window is on the spec's one virtual screen.

The turn queue becomes `TurnQueue` in `host/core/TurnQueue.swift` (Foundation-only, `@MainActor`), holding `applying: Bool`, `queued: [QueuedEvent]` (where `QueuedEvent` is `(node: UInt32, handler: UInt32, payload: [UInt8])`), and `retired: Bool`:

- `send(event)` answers `.run` when `!applying && !retired`, `.queued` when `applying && !retired`, and `.dropped` when `retired` (covering halt, drop, and reload);
- `beginApply()` and `endApply()` bracket `Host.apply` (`beginApply()` traps/fatals if already applying);
- `acknowledge()` inserts the startup acknowledgement `(EngineInstance.effectNode, 0, [254])` at index 0 of `queued` (`host/app/Host.swift:437`);
- `drain()` pops and returns the oldest `QueuedEvent`, or `nil` when empty or `retired`;
- `retire()` marks `retired = true` and clears `queued` (for halt, drop, and reload).

These are the action names of `models/turn_queue.qnt`. An effect answered from another thread is posted to the main actor and then calls `Host.send`, so it enters by `send` like an AppKit event, whether it was posted as a block or as a task.

`Host`, `WindowHost` and `TurnQueue` are `@MainActor`, and every transition is a synchronous function. The queue is still needed under Swift concurrency: the compiler rules out a second turn starting at an `await`, since a turn has none, but it cannot see a synchronous callback from AppKit during a batch or a run loop run inside a turn by a menu, modal dialog, or drag. `TurnQueue` is the host's answer to both.

Three turns do not go through `send` today: the mount (`host/app/Host.swift:139`), a file event (`host/effects/Files.swift:260`), and a work answer that carries files (`host/workers/Workers.swift:1070`). The two file turns wait for a batch to finish by re-posting themselves, and none of the three drains the queue afterwards, so an event queued during one waits for the next `send`. `TurnQueue` keeps `sendDirect` with today's exact order so this split refactor changes zero turn order and zero spec dumps (changing mount/file-turn draining is deferred out of scope).

Everything here runs on the main actor. No wire, attribute or event changes, and nothing joins `host/interfaces.json`.

## Modelling

Quint: this issue writes `models/turn_queue.qnt`, as "Check host state machines with Quint models in the gate" assigns it. Replay only: every transition is on the main thread. An answer from another thread enters the machine at `send`, after its hop, so no crossing is part of it. The actions are `TurnQueue`'s transitions under their own names (`send`, `beginApply`, `endApply`, `drain`, `acknowledge`, `retire`, and `sendDirect` for the three turns that bypass `send`). `step` calls each inside `any { … }` with `nondet` names equal to the action's parameter names, and there is no `lastAction` variable.

One invariant is false without `sendDirect`. `invQueueEmptyWhenIdle` does not hold for the host as it stands: after a mount whose batch carries a `STARTUP_ACK`, or after a file turn that queued one, the queue holds an event and nothing is running. The model states the invariant for turns that entered by `send`, and keeps the other case as a witness, `strandedAfterMountTest`, matching `sendDirect`'s settled behaviour. The other four invariants (`invOneTurnAtATime`, `invQueuedInArrivalOrder`, `invAcknowledgeFirst`, `invNoTurnAfterRetire`) hold as written.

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

## Acceptance Criteria

- [ ] `Host` (`host/app/Host.swift`) owns engine state, `TurnQueue` (`host/core/TurnQueue.swift`), `windows: [WindowHost]`, `window(of:)`, and `pageHandles: HandleTable`; `WindowHost` (`host/window/WindowHost.swift`) owns `window`, `page`, `document`, layout flags, `hovered`, `windowRoom`, `refit`, and `dumpWindow()`.
- [ ] `AppDelegate.reload()` retires the old `Host` and constructs a fresh `Host` with a fresh 64-slot `pageHandles` table in the same `WindowHost`/`NSWindow`.
- [ ] `models/turn_queue.qnt` (`invOneTurnAtATime`, `invQueuedInArrivalOrder`, `invAcknowledgeFirst`, `invNoTurnAfterRetire`, `invQueueEmptyWhenIdle` for `send`, witness `strandedAfterMountTest`) passes `quint test` and `quint run`.
- [ ] `host/tests/TurnQueueModelTests.swift` replays generated traces and `strandedAfterMountTest`; `host/tests/HostSplitTests.swift` checks engine-stub batch application + `dumpWindow()` and reload handle-table reset; all pass in plain, ASan, and TSan builds.
- [ ] `bench/rows` and `bench/grid` smoke checks stay within bounds, all specs and `blueprint run check` pass without dump changes, and `docs/architecture.adoc` + `docs/conventions.adoc` build via `blueprint run docs`.

## References

- "Open several windows over one store with Ui.windows" (windows): its table of the places that assume one window is the list this issue routes through `window(of:)`.
- The menus area asks for a home for the menu bar at app level, key routing by `event.window` and a way from a node to its window; `Host`, the key monitor above and `window(of:)` are those.
- "Take roc-signals engine 0.10.0 and own the platform's services" changes the batch loop's opcodes and nothing this issue divides, so the two can land in either order; this one first keeps the upgrade's diff out of a file that is being split.
- `roc-native-windows/docs/ui.adoc`, "Windows and dialogs": one store, several windows.
- `roc-native-windows/models/host_pump.qnt` and `roc-native-windows/models/window_ownership.qnt`, as precedent.
