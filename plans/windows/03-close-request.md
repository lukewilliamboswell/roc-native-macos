---
title: Let a window hear its close request, and hold quit while work is unsaved
area: windows
kind: feature
size: M
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Ask a question in a native alert with Ui.alert", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Take roc-signals engine 0.10.0 and own the platform's services"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/App.roc (new), platform/main.roc, platform/test.roc, platform/Wire.roc, platform/ServiceWire.roc, host/app/App.swift, host/app/Host.swift, host/window/WindowHost.swift, host/effects/Effects.swift, host/abi/Runtime.swift, host/core/TurnQueue.swift, host/driver/Spec.swift, host/driver/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, examples/starter/, examples/starter/logic/, examples/starter/tests/star/, cli/Bundle.roc, docs/ui.adoc, docs/services.adoc, docs/windows.adoc, docs/specs.adoc, docs/architecture.adoc, docs/wire-numbers.adoc, docs/search-config.tsv, models/window_ownership.qnt, host/tests/WindowOwnershipModelTests.swift]
---

An app can decide what happens when the user closes its window or quits: save first, ask, or refuse. Today `AppDelegate` returns `true` from `applicationShouldTerminateAfterLastWindowClosed(_:)` and implements neither `windowShouldClose(_:)` nor `applicationShouldTerminate(_:)` (`host/app/App.swift`), while the host decodes `GUARD` (opcode `25`) and drops it (`host/app/Host.swift`).

## Proposed API

```roc
## How a window handles a user close request (close button or Command-W).
WindowClose(ctx) : [UseDefaultClose, Handle(HandlerOf(ctx, {}))]

WindowProps(ctx) := {
	# … the fields of `Ui.window` …
	close : WindowClose(ctx) ?? UseDefaultClose,
	edited : Signal(ctx, Bool) ?? Engine.const(Bool.False),
}

## The running app (`platform/App.roc`).
App := [].{
	## Ask the app to quit, as Command-Q does. A leave guard holds it.
	quit : () -> Engine.Command

	## Quit immediately, ignoring any leave guard (the answer to "Don't Save").
	quit_now : () -> Engine.Command

	## Cancel a held quit (`applicationShouldTerminate`), telling macOS not to
	## terminate (the answer to "Cancel" or a failed save). No-op when no quit
	## is pending.
	cancel_quit : () -> Engine.Command
}
```

```roc
view = ||
	Engine.when(
		cells.window.signal().map(|window| window == Open),
		||
			Ui.window(
				{
					close: Handle(Engine.handle_by(cells.draft.signal(), |draft, _payload| closing(draft))),
					edited: cells.draft.signal().map(|draft| draft == Unsaved),
				},
				content,
			),
		|| Ui.empty(),
	)

closing : [Saved, Unsaved] -> List(Engine.Write(_))
closing = |draft|
	match draft {
		Saved => [cells.window.set(Closed)]
		Unsaved => [cells.asking.set(Presented)]
	}
```

`Ui.window`'s `close` follows `roc-native-windows`. With `UseDefaultClose`, closing the window closes it and ends the app. With `Handle`, the close button and Command-W (`performClose:`) dispatch `close-request` and keep the window open; the app accepts by removing `Ui.window` from the tree, and when no `Ui.window` remains mounted at the end of a turn, the host closes the window and ends the app.

`WindowProps.edited` drives each window's edited dot (`NSWindow.isDocumentEdited`), so clean windows never show a red edited dot when another window has unsaved work. `Engine.guard_leave(unsaved)` holds Quit: `applicationShouldTerminate(_:)` returns `.terminateLater` and routes `close-request` to the first edited window with a close handler (rather than blindly targeting a clean key window) so the app can present a `Ui.alert` ("Save", "Don't Save", "Cancel"). The host finishes the quit with `NSApp.reply(toApplicationShouldTerminate: true)` once `App.quit_now()` runs or the last window unmounts, or calls `NSApp.reply(toApplicationShouldTerminate: false)` when `App.cancel_quit()` runs (for example, on Cancel or a failed save) or when the close handler declines with no alert/sheet or in-flight save, so macOS logout/restart waits cleanly across async saves instead of aborting immediately. Without a guard, Quit ends the app at once whether or not a window has a close handler.

`App.quit`, `App.quit_now`, and `App.cancel_quit` use zero-argument `() -> Engine.Command` signatures (no `{}` argument); `quit` and `quit_now` correspond to `Tray.quit` and `Tray.force_quit` on Windows (`quit_now` avoids colliding with macOS "Force Quit" for hung processes), and `cancel_quit` explicitly resolves a `.terminateLater` quit with `false` (no-op when no quit is pending). All three are sent with `Engine.command` and also serve menu bar apps later (`desktop/10`). Windows' `on_minimize` is omitted.

## Host work

### Close requests (`close-request`)

`Ui.window` installs `Engine.on("close-request", ...)` when `close` is `Handle(...)`. In `windowShouldClose(_:)`, if the window's `ui-window` node has `close-request` and currently shows an attached sheet or alert (`hasAttachedSheet`), it returns `false` and dispatches nothing (`invNoCloseRequestUnderSheet`). Otherwise it returns `false` and dispatches `close-request` (`{}` payload) through `Host.send` (which queues in `TurnQueue` if `applying` is true, and respects `retired` / `halted`). Without a `close-request` listener, it returns `true`.

### Unmounting `ui-window`

Every programmatic `HostWindow` sets `window.isReleasedWhenClosed = false` immediately after construction so closing never double-releases under ARC. Removing `ui-window` (`REMOVE`/`CLEAR`) closes its `NSWindow` after detaching `delegate = nil` so closing never recurses into `windowShouldClose`. If no `ui-window` remains mounted when the turn settles (for apps using `Ui.window`), the host completes any pending termination via `NSApp.reply(toApplicationShouldTerminate: true)` (if `terminationPending` is true), or sets `forceQuit = true` and calls `NSApp.terminate(nil)`. Apps with no `Ui.window` at all are unaffected.

### Quit holds (`applicationShouldTerminate(_:)`) and `GUARD`

`applicationShouldTerminate(_:)` resolves in this order:

- Return `.terminateNow` unconditionally when `forceQuit` is true (`App.quit_now`, last-window unmount, spec end, or `halted`/`fatal` in `host/abi/Runtime.swift`), ensuring forced exits are never held (`invForcedQuitNeverHeld`).
- When `guardOn` is false, return `.terminateNow`.
- When `terminationPending` is already true or the target window already has an attached sheet or alert, return `.terminateCancel` and dispatch nothing (the app is already asking or mid-sheet; a second Command-Q never queues a duplicate ask).
- Target selection on guarded `⌘Q`: pick the first window whose `edited` attribute is `"true"` and that has a `close-request` listener (preferring the key window if it is edited, otherwise the first edited window in window order; falling back to the key/first window with a `close-request` listener only if `guardOn` is true while no window set `edited`). Clean windows are skipped when another window is edited.
- If no window can handle `close-request`, return `.terminateNow` (nothing can ask).
- Otherwise, set `terminationPending = true`, bring the target window forward, dispatch `close-request`, and return `.terminateLater` so macOS system logout/restart waits for the user's answer rather than aborting immediately.
- Completing a pending termination (`terminationPending == true`):
  - When `App.quit_now()` (`SERVICE_CMD` `233`) executes or the last `ui-window` unmounts at `turnSettles`, clear `terminationPending = false` and call `NSApp.reply(toApplicationShouldTerminate: true)`.
  - When `App.cancel_quit()` (`SERVICE_CMD` `231`) executes, clear `terminationPending = false` and call `NSApp.reply(toApplicationShouldTerminate: false)` (a no-op when `!terminationPending`).
  - Automatic `NSApp.reply(toApplicationShouldTerminate: false)` runs ONLY when the *initial* `close-request` turn settles with no alert/sheet opened and no in-flight file save or save panel started (or as a safety fallback once all alerts/sheets AND all in-flight file saves/panels finish with no `quit_now` called). This prevents clicking "Save" in a Save/Don't Save/Cancel alert from aborting macOS logout/quit before async `Files.replace_file` or `NSSavePanel` finishes and calls `App.quit_now()`.
  - On `Host.retire()` / `reload()`, clear `terminationPending` and reply `false`; on `fatal`, clear `terminationPending` and reply `true`.

`App.quit` (`SERVICE_CMD` `232`), `App.quit_now` (`SERVICE_CMD` `233`), and `App.cancel_quit` (`SERVICE_CMD` `231`) are recorded in `docs/wire-numbers.adoc` and `ServiceTable` (`Authority.free`). `Host` runs them on `@MainActor` after the batch is applied (`232` calls `NSApp.terminate(nil)`, passing through `applicationShouldTerminate`; `233` clears `terminationPending` and calls `NSApp.reply(toApplicationShouldTerminate: true)` if a termination is pending, otherwise sets `forceQuit = true` and calls `NSApp.terminate(nil)`; `231` clears `terminationPending` and calls `NSApp.reply(toApplicationShouldTerminate: false)` if a termination is pending, and is a no-op otherwise). `WindowProps.edited` writes an `edited` (`"true"`/`"false"`) attribute on `ui-window` that sets `window.isDocumentEdited` for that window alone; `GUARD` (opcode `25`) updates `guardOn` on `Host` (`guardOn = false` on `Host.retire()` / `reload()`) and drives `isDocumentEdited` only on a bare-root default window with no `Ui.window`.

No new symbols join `host/interfaces.json`.

## Modelling

Quint: `models/window_ownership.qnt` (`module window_ownership_rules` + `module window_ownership`, replay only on `@MainActor`) adds close requests, guard state, and quit commands.

- State added: mounted `ui-window`s with `hasCloseHandler`, per-window `edited`, `isDocumentEdited`, `guardOn`, `terminationPending`, `hasSheet`, `inFlightSave` (tracking active async file saves and save panels), `TurnQueue` `queued` events, `specEnding` / `forceQuit`, and `exited`.
- Actions added (`step = any { nondet ... }` for `--mbt`): `windowShouldClose`, `dispatchCloseRequest` (decline or accept), `unmountWindow`, `turnSettles`, `setGuard`, `setWindowEdited`, `applicationShouldTerminate`, `startAsyncSave`, `finishAsyncSave`, `cancelQuit` (`App.cancel_quit` / `SERVICE_CMD` `231`), `replyToTerminate`, `appQuit`, `appQuitNow`, `terminate`.
- Invariants (`allInvariants`):
  - `invLastWindowEndsApp`: at rest, an app using `Ui.window` has exited iff no `ui-window` is mounted.
  - `invNoDispatchAfterExit`: no event reaches Roc once `terminate` has started.
  - `invNoCloseRequestUnderSheet`: a window showing a sheet or alert never receives `close-request`.
  - `invQuitHeldOnlyWithGuardAndHandler`: a quit returns `.terminateLater` only when `guardOn` is true and a window can ask (or `.terminateCancel` if already pending or under a sheet).
  - `invQuitRoutesToEditedWindow`: when any mounted window is `edited` with a close handler, guarded quit targets an edited window rather than a clean key window.
  - `invEditedDotMatchesWindow`: each `ui-window`'s `isDocumentEdited` equals its own `edited` flag (clean windows never show the red dot).
  - `invTerminateReplyBalanced`: every `.terminateLater` receives exactly one `reply(toApplicationShouldTerminate:)` (`true` on `quit_now` or last-window unmount, `false` on `cancelQuit`, initial refusal with no alert/sheet/in-flight save, or fallback once all alerts/sheets and in-flight saves finish without `quit_now`), and never automatically replies `false` while `inFlightSave` is active.
  - `invForcedQuitNeverHeld`: `appQuitNow`, spec completion, and `fatal` never cancel.
- Witnesses: `closeDeclinedThenAcceptedTest`, `closeWithoutHandlerEndsAppTest`, `guardedQuitAsksThenQuitsTest`, `guardedQuitCancelRepliesFalseTest` (exercising `cancelQuit`), `asyncSaveOnQuitWaitsThenQuitsTest` (alert Save button dismisses alert, starts async save/panel while holding `terminationPending`, then finishes with `quit_now` and `reply(true)`), `guardedQuitRoutesToEditedWindowTest`, `guardWithNoHandlerQuitsTest`, `secondQuitUnderAlertTest`, `quitNowAfterHeldQuitTest`, `closeArrivesDuringBatchTest`.
- Host test: `host/tests/WindowOwnershipModelTests.swift` replays generated traces and all ten witnesses against the host's close/quit state machine without needing a live `NSWindow`.

roc-star: Music's `logic/` package models the draft/save/close/quit decision machine (`Edit`, `Save`, `CloseRequest`, `Quit`, alert answers `SaveAndClose`/`Discard`/`Cancel`). `examples/starter/tests/star/correctness.roc` runs `Model.explore_exact_target` and `Model.walk_target`, checking that the window closes only when clean or after `Discard`/`SaveAndClose`, `guardOn` matches `draft != saved`, and a held quit can finish in exit. `examples/starter/tests/star/perf.roc` benchmarks preset comparison over 1 to 64 layers with `max_growth: Linear`.

## Tests

- Spec additions (`cli/Spec.roc`, `cli/SpecRun.roc`, copied to `scripts/src/`, `host/driver/Spec.swift`):
  - `(close-window)` triggers `windowShouldClose`.
  - `(quit)` triggers `applicationShouldTerminate`.
  - `(expect-exit)` (valid only as a spec's final step) passes when the app exited cleanly through last-window close or `quit`/`quit_now` (host prints a clean-exit marker distinguishable from a crash); exiting early without `(expect-exit)` remains a failure.
  - `Host.dumpWindow()` (`host/driver/Dump.swift`) adds `:edited #t` on the `(window ...)` line when that window's `edited` state is true (clean windows omit `:edited`).
- Music (`examples/starter`) specs: close clean (exits), close dirty (window stays and alert shows), all three alert responses, and held quit.
- `platform/Ui.roc` and `platform/App.roc`: `##`-documented `expect`s for `close` listener and `App.quit` / `App.quit_now` / `App.cancel_quit` command encoding.

## Documentation

- `docs/ui.adoc`, "The window" (reference): `close` and `edited` props and defaults, `Ui.window` removal to accept close, `Engine.guard_leave` behavior, per-window edited dots and edited-window quit routing, requirement for a close handler when guarding, sheet blocking, and `.terminateLater` logout continuation. Add `WindowClose` to `docs/search-config.tsv`.
- `docs/services.adoc`, new `App` section (reference): `App.quit : () -> Engine.Command`, `App.quit_now : () -> Engine.Command`, and `App.cancel_quit : () -> Engine.Command` (explicitly cancelling a held quit, no-op when no quit is pending). Add `App.quit`, `App.quit_now`, and `App.cancel_quit` to `docs/search-config.tsv`.
- `docs/windows.adoc` (how-to): new section "Ask before closing with unsaved work", walking through Music's `edited` prop, `guard_leave`, close handler, three-button alert, `App.cancel_quit()` on Cancel/save failure, and async Save-on-Quit completing with `App.quit_now()`.
- `docs/architecture.adoc`, "Boot and lifecycle" (explanation): `isReleasedWhenClosed = false`, `windowShouldClose`, `applicationShouldTerminate` (`.terminateLater` + `reply(toApplicationShouldTerminate:)` + `App.cancel_quit` and async save/panel tracking), `GUARD`, teardown order, and Mermaid flowchart for quit paths.
- `docs/specs.adoc`, "Steps", "Expectations", and "Dumps" (reference): `(close-window)`, `(quit)`, `(expect-exit)`, and `:edited`.
- `docs/wire-numbers.adoc`, "Service kinds": record `SERVICE_CMD` `231` (`App.cancel_quit`), `232` (`App.quit`), and `233` (`App.quit_now`).
- Release notes: "A window can handle its close request and report its edited state, `Engine.guard_leave` holds Quit across logout/restart and async saves until confirmed or cancelled, and `App.quit`, `App.quit_now`, and `App.cancel_quit` manage termination from Roc."

## Examples

Music (`examples/starter`) sets `WindowProps.edited` and `Engine.guard_leave` whenever the editor's draft differs from the saved preset (`examples/starter/src/Editor.roc`), and closing or quitting asks "Save changes to “Aurora”?" with Save, Don't Save, and Cancel via `Ui.alert`. Comments explain the pattern (`edited`, `guard_leave`, close handler recording intent, alert buttons deciding outcome). Regenerate `cli/Bundle.roc` and link `examples/starter/README.md` to "Ask before closing with unsaved work".

## Decisions

The module is named `App` (`platform/App.roc`) with `quit`, `quit_now`, and `cancel_quit` taking `()`: this keeps `Ui` limited to builders, reserves `App` for app-wide lifecycle commands (reused when menu bar apps land), and uses `quit_now` rather than `force_quit` to avoid confusion with macOS's Force Quit dialog. Per-window `WindowProps.edited` owns `NSWindow.isDocumentEdited` so clean windows never show a red edited dot in multi-window apps, and guarded `⌘Q` routes `close-request` to the first edited window rather than blindly asking a clean key window. `applicationShouldTerminate(_:)` returns `.terminateLater` and finishes via `NSApp.reply(toApplicationShouldTerminate:)`: `App.quit_now()` (`SERVICE_CMD` `233`) or last-window unmount replies `true`, and `App.cancel_quit()` (`SERVICE_CMD` `231`, no-op when `!terminationPending`) lets a Cancel button or failed save reply `false` explicitly. Automatic `reply(false)` fires only when the initial `close-request` turn opens no alert/sheet and starts no in-flight file save/panel (or as a safety fallback once all alerts/sheets and in-flight file saves/panels finish with no `quit_now`), preventing premature logout/quit cancellation when the user clicks Save and triggers async `Files.replace_file` or `NSSavePanel` before calling `App.quit_now()`. Every `HostWindow` sets `isReleasedWhenClosed = false` immediately after construction so closing never double-releases under ARC.

## Acceptance Criteria

- [ ] `platform/Ui.roc` exposes `WindowClose`, `WindowProps.close`, and per-window `WindowProps.edited`; `platform/App.roc` exposes `quit : () -> Engine.Command`, `quit_now : () -> Engine.Command`, and `cancel_quit : () -> Engine.Command` (`SERVICE_CMD` `231`, `232`, and `233`, all `Authority.free`), wired through `ServiceWire` and `platform/{main,test}.roc`, with `##`-documented `expect`s.
- [ ] Host sets `window.isReleasedWhenClosed = false` on every `HostWindow`, implements `windowShouldClose(_:)`, syncs `NSWindow.isDocumentEdited` per window from `edited` (clean windows stay unedited), routes guarded `⌘Q` to the first edited window with a close handler, returns `.terminateLater`, calls `NSApp.reply(toApplicationShouldTerminate: true)` on `App.quit_now()`/last-window unmount and `reply(false)` on `App.cancel_quit()` (no-op when `!terminationPending`), restricts automatic `reply(false)` to an initial `close-request` turn that opens no alert/sheet and starts no in-flight file save/panel (or safety fallback once all alerts/sheets and in-flight file saves/panels finish without `quit_now`) so async Save-on-Quit (`Files.replace_file` / `NSSavePanel`) never aborts quit prematurely, returns `.terminateNow` for `quit_now`/spec end/`fatal`/unguarded, resets `guardOn` on `reload()`, and blocks close requests under sheets/alerts.
- [ ] `models/window_ownership.qnt` passes `quint test` and `quint run --mbt` (all close/quit invariants, `cancelQuit`, and 10 witnesses including `asyncSaveOnQuitWaitsThenQuitsTest`); `host/tests/WindowOwnershipModelTests.swift` passes trace replay, witnesses, and seeded walk under plain, ASan, and TSan builds.
- [ ] `examples/starter/tests/star/{correctness,perf}.roc` (`Model` exploration + `Linear` preset comparison) pass; `(close-window)`, `(quit)`, `(expect-exit)`, per-window `:edited`, and Music specs pass.
- [ ] `docs/ui.adoc`, `docs/services.adoc`, `docs/windows.adoc`, `docs/architecture.adoc`, `docs/specs.adoc`, `docs/wire-numbers.adoc`, `docs/search-config.tsv`, and `cli/Bundle.roc` are updated; `blueprint run check` and `blueprint run docs` pass.

## References

- `roc-native-windows`: `platform/Ui.roc` (`close`), `platform/Tray.roc` (`quit`, `force_quit`), `host/src/surfaces.rs`, `host/src/window/mod.rs`.
- `NSWindowDelegate.windowShouldClose(_:)`: https://developer.apple.com/documentation/appkit/nswindowdelegate/windowshouldclose(_:)
- `NSApplicationDelegate.applicationShouldTerminate(_:)`: https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldterminate(_:)
- `NSApplication.TerminateReply.terminateLater`: https://developer.apple.com/documentation/appkit/nsapplication/terminatereply/terminatelater
- `NSApplication.reply(toApplicationShouldTerminate:)`: https://developer.apple.com/documentation/appkit/nsapplication/reply(toapplicationshouldterminate:)
- `NSWindow.isDocumentEdited`: https://developer.apple.com/documentation/appkit/nswindow/isdocumentedited
- `NSWindow.isReleasedWhenClosed`: https://developer.apple.com/documentation/appkit/nswindow/isreleasedwhenclosed
- `NSWindow.performClose(_:)`: https://developer.apple.com/documentation/appkit/nswindow/performclose(_:)
- `NSApplicationDelegate.applicationShouldTerminateAfterLastWindowClosed(_:)`: https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldterminateafterlastwindowclosed(_:)
