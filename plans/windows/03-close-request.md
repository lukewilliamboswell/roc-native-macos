---
title: Let a window hear its close request, and hold quit while work is unsaved
area: windows
kind: feature
size: M
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Ask a question in a native alert with Ui.alert", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Take roc-signals engine 0.10.0 and own the platform's services"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/App.roc, platform/main.roc, host/App.swift, host/Host.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, examples/starter, docs/ui.adoc, docs/windows.adoc, docs/specs.adoc, docs/architecture.adoc, models/window_ownership.qnt, examples/starter/logic, examples/starter/tests/star, cli/Bundle.roc]
---

An app can decide what happens when the user closes its window or quits: save first, ask, or refuse. Today closing the window always ends the app, because the delegate answers `applicationShouldTerminateAfterLastWindowClosed` with `true` and implements neither `windowShouldClose` nor `applicationShouldTerminate` (`host/App.swift:20-68`). `Engine.guard_leave` is exposed to apps (`platform/Engine.roc:965-967`), but the host reads the `GUARD` command it produces and drops it (`host/Host.swift:409-410`).

## Proposed API

```roc
WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	close : [UseDefaultClose, Handle(HandlerOf(ctx, {}))] ?? UseDefaultClose,
}

## In a new module, `App`.
## Ask the app to quit, as Command-Q does. A guard holds it.
quit : {} -> Engine.Command
## Quit now, whatever guard is on: the answer to "Don't Save".
force_quit : {} -> Engine.Command
```

```roc
view = ||
	Engine.when(
		cells.window.signal().map(|window| window == Open),
		|| Ui.window({ close: Handle(Engine.handle_by(cells.draft.signal(), closing)) }, content),
		|| Engine.text(""),
	)

closing : [Saved, Unsaved], {} -> List(Engine.Write(_))
closing = |draft, {}|
	match draft {
		Saved => [cells.window.set(Closed)]
		Unsaved => [cells.asking.set(Presented)]
	}
```

`close` keeps its Windows name and shape (roc-native-windows `platform/Ui.roc:99`). With `UseDefaultClose` the window closes and the app ends, as today. With `Handle`, the close button delivers the request to the handler and the window stays open. The app accepts by removing its `Ui.window` from the tree. When no `Ui.window` is mounted, the host closes the window and ends the app once the turn settles, which is the rule `Ui.windows` uses for its last window on Windows (roc-native-windows `docs/ui.adoc:42-47`).

`Engine.guard_leave(unsaved)` gets a macOS meaning, and no new API. While any guard reads true, the window shows the edited dot in its close button and Quit is held: the host cancels the quit and sends the close request to the key window's handler, so the app can ask with a `Ui.alert` (see "Ask a question in a native alert with Ui.alert"). With no guard, Quit ends the app at once, whether or not a window has a close handler. Windows gives a guarded quit the same meaning (roc-native-windows `docs/guide-desktop-integration.adoc:85`).

`App.quit` and `App.force_quit` are `Tray.quit` and `Tray.force_quit` on Windows (roc-native-windows `platform/Tray.roc:40-50`), in a module of their own because this platform has no `Tray`. An app needs `force_quit` once it has several windows: a held quit asks one window, and after "Don't Save" the app must end, where removing that window would only close it. An app sends either with `Engine.command` from a watch, as on Windows (roc-native-windows `docs/guide-desktop-integration.adoc:83-85`).

Windows's `on_minimize` is not ported: minimizing a macOS window needs no decision from the app.

## Host work

The window's delegate implements `windowShouldClose(_:)`. When the `ui-window` node has a `close-request` listener, it returns `false` and dispatches `close-request` at that node with an empty payload, one engine turn through `Host.send`. Without a listener it returns `true`. `Ui.window` installs the listener with `Engine.on("close-request", …)`, the way `Ui.hover` installs `hover` (`platform/Ui.roc:807`).

Removing the `ui-window` node (a `REMOVE` or `CLEAR` in a batch) closes its `NSWindow` after the batch is applied. If no `ui-window` is mounted then, the host calls `NSApp.terminate(nil)` after the turn, which reaches today's teardown (`host/App.swift:68`, `:97-104`). An app with no `Ui.window` at all is not affected: its window belongs to the root, as today.

The delegate implements `applicationShouldTerminate(_:)`:

- no guard is on: `.terminateNow`;
- a guard is on and the window shows a sheet or alert: `.terminateCancel`, and nothing is dispatched. The app is already asking, or the user is part way through a form. `windowShouldClose` makes the same check and answers `false`;
- a guard is on and the key window (or, with none key, the first window) has a `close-request` listener: `.terminateCancel`, then the window is brought forward and the request is dispatched;
- a guard is on and no window has a listener: `.terminateNow`, since nothing could ask. `docs/ui.adoc` says a guard needs a close handler.

`App.quit` and `App.force_quit` are service commands, which the platform owns on engine 0.10.0 (see "Take roc-signals engine 0.10.0 and own the platform's services"); their kind numbers join the platform's table. The host performs them after the batch that carries them, on the main thread. `quit` calls `NSApp.terminate(nil)`, so it passes through `applicationShouldTerminate` like Command-Q. `force_quit` sets the flag that makes `applicationShouldTerminate` answer `.terminateNow`, then terminates.

A spec's end and a fatal error must still quit. Both call `NSApp.terminate(nil)` or `exit` directly (`host/Spec.swift:125`, `host/Runtime.swift:117-131`); the spec's path sets a flag that makes `applicationShouldTerminate` answer `.terminateNow`.

`GUARD on:u8` (opcode 25) is decoded and kept as the host's guard flag, and sets `isDocumentEdited` on the window. Apple documents that `windowShouldClose` is not called when the user quits, which is why Quit needs the application delegate's method.

Command-W is the File menu's Close Window item, which sends `performClose(_:)` to the key window. Apple documents that `performClose(_:)` asks `windowShouldClose(_:)` as the close button does, so the handler here sits behind the menu item with no further work. The host has no File menu today (`host/App.swift:130-139`); "Give every app the standard App, File, Edit, View, Window and Help menus" adds it.

All of this runs on the main thread. A close request that arrives while a batch is being applied queues like any other event (`host/Host.swift:156`).

No new symbols are expected in `host/interfaces.json`: the delegate methods are the host's own, and `NSWindow` and `NSApplication` are in the catalog.

## Modelling

Quint. `models/window_ownership.qnt` gains the close request and the held quit. Its state is the set of mounted `ui-window`s, whether each has a `close-request` listener, the guard flag, each window's edited dot, whether a window shows a sheet or alert, the events waiting for the batch in progress (`queued`, `host/Host.swift:156`), whether a spec is ending, and whether the app has exited. Its actions are `windowShouldClose`, `dispatchCloseRequest` with the handler declining or accepting, `unmountWindow`, `turnSettles`, `setGuard`, `applicationShouldTerminate`, `quitCommand`, `forceQuitCommand` and `terminate`. It checks:

- `invLastWindowEndsApp`: when no turn is pending, an app that uses `Ui.window` has exited exactly when no `ui-window` is mounted;
- `invNoDispatchAfterExit`: no event reaches Roc once `terminate` has begun;
- `invNoCloseRequestUnderSheet`: a window showing a sheet or alert is never sent `close-request`;
- `invQuitHeldOnlyWithGuardAndHandler`: a quit is cancelled only while a guard is on and a window can ask;
- `invEditedDotMatchesGuard`: the dot shows exactly while a guard is on;
- `invForcedQuitNeverHeld`: `force_quit`, a spec's end and a fatal error are never held.

The witness runs are `closeDeclinedThenAcceptedTest`, `closeWithoutHandlerEndsAppTest`, `guardedQuitAsksThenQuitsTest`, `guardWithNoHandlerQuitsTest`, `secondQuitUnderAlertTest`, `forceQuitAfterHeldQuitTest` and `closeArrivesDuringBatchTest`. `host/tests/WindowOwnershipModelTests.swift` gains the new actions and witness cases, and drives the two delegate methods and the unmount rule against a host made without a real window. Replay only: every transition is on the main thread.

roc-star. The decision this issue asks an app to make is pure, so the `logic/` package of Music (`examples/starter`) gains it as a machine: the events are Edit, Save, CloseRequest, Quit and the alert's three answers, and the state is the draft, the saved preset and whether the window is open. `examples/starter/tests/star/correctness.roc` searches it with `Model.explore_exact_target` and walks longer paths with `Model.walk_target`. Its rules are that the window closes only with nothing unsaved or after Discard, that the guard is on exactly while the draft differs from the saved preset, and that a held quit sometimes ends in an exit. `examples/starter/tests/star/perf.roc` measures the guard's comparison, which runs on every edit, over presets of 1 to 64 layers with `max_growth: Linear`. `Ui.window`'s own change is one listener, covered by an `expect` in `platform/Ui.roc`.

## Tests

Three spec additions, following the Windows spec runner (roc-native-windows `docs/spec-runner.adoc:252-259`):

- `(close-window)` requests a close as the close button does;
- `(quit)` requests a quit as Command-Q does, through `applicationShouldTerminate`;
- `(expect-exit)`, as a spec's last line, expects the app to have ended by itself. Without it, an app that exits before the last step fails the spec, as it does today.

`cli/SpecRun.roc` judges `(expect-exit)`; the host prints a line when it ends through the last window's close so the tool can tell that from a crash. A dump's window line gains `:edited #t` while a guard is on.

Music's specs cover a close with nothing unsaved (the app exits), a close with an edited preset (the window stays and the alert shows), each of the alert's three answers, and a held quit. Nothing here needs a real window server: the steps call the delegate's methods directly.

## Documentation

- `docs/ui.adoc`, "The window" (reference): `close` and its default; `App.quit` and `App.force_quit`; that the app accepts by removing its `Ui.window`; what `Engine.guard_leave` means on macOS; that a guard needs a close handler; that a quit under a sheet or alert is cancelled; that logging out is refused while a guard is on.
- `docs/windows.adoc` (how-to): a new section, "Ask before closing with unsaved work", that walks through Music's guard, its close handler and the alert's three answers, and links to the reference.
- `docs/architecture.adoc`, "Boot and lifecycle" (explanation, which says closing the window calls `roc_engine_drop` once): the two delegate methods, the `GUARD` command and the order of teardown, with a Mermaid flowchart of a quit: no guard, a guard under a sheet, a guard with a handler, and the two quit commands.
- `docs/specs.adoc`, "Steps", "Expectations" and "Dumps" (reference): the two steps, `(expect-exit)` and `:edited`.
- Release notes: "A window can handle its close request, `Engine.guard_leave` holds Quit and shows the edited dot, and `App.quit` and `App.force_quit` end the app from Roc."

## Examples

Music (`examples/starter`) takes this. An edited preset that has not been saved is real unsaved work: the editor's draft is live while it is open (`examples/starter/src/Editor.roc:8-19`). The app guards while the draft differs from the saved preset, and closing the window or quitting then asks "Save changes to “Aurora”?" with Save, Don't Save and Cancel, through `Ui.alert`.

A reader of the new code learns the three parts and how they meet: the guard is a signal computed from the store, the close handler only records that the user asked, and the answer decides whether the window goes. The decision itself is in `logic/`, where the comments say which of its cases an app with several documents would change.

`cli/Bundle.roc` is regenerated; see "Ask a question in a native alert with Ui.alert" for adopting the starter's three window changes together. The starter's `README.md` links to "Ask before closing with unsaved work".

## Open questions

- The module name for the two quit commands. I recommend `App`, which can also hold later app-wide commands such as hiding the app. The alternative is `Ui.quit`, but `Ui` holds builders and no commands today.
- When a guard is on and the user logs out or restarts, the system asks the app to quit and `.terminateCancel` refuses that too. I recommend accepting that: it is what a document app with unsaved changes does.

## References

- roc-native-windows: `platform/Ui.roc:99`, `:303-306`, `:3592-3593`; `host/src/surfaces.rs:682-689`; `host/src/window/mod.rs:980-993`, `:1258-1289`.
- https://developer.apple.com/documentation/appkit/nswindowdelegate/windowshouldclose(_:)
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldterminate(_:)
- https://developer.apple.com/documentation/appkit/nsapplication/terminatereply/terminatecancel
- https://developer.apple.com/documentation/appkit/nswindow/isdocumentedited
- https://developer.apple.com/documentation/appkit/nswindow/performclose(_:)
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldterminateafterlastwindowclosed(_:)
