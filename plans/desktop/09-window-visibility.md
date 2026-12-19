---
title: Hide a window without closing it, and show it again
area: desktop
kind: feature
size: S
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Let a window hear its close request, and hold quit while work is unsaved", "Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/App.swift, host/Host.swift, host/Views.swift, host/Dump.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, models/window_ownership.qnt, host/tests/, examples/stopwatch, docs/ui.adoc, docs/specs.adoc, docs/architecture.adoc, tests/apps/windows, docs/desktop.adoc, docs/index.adoc]
---

An app can take its window off screen and keep running, then bring it back: closing the window of a timer or a sync tool leaves it working, and its status item or its Dock icon shows the window again. Today the window is shown once at launch and never ordered out (`host/App.swift:44-50`), and closing it ends the app (`host/App.swift:65`).

## Proposed API

One prop added to the `WindowProps` of "Add Ui.window to set a window's title, size limits and starting placement".

```roc
	## Whether the window is on screen. `Hidden` takes it off screen and
	## keeps its content mounted, so timers, effects and subscriptions go
	## on. A window whose first value is `Hidden` is not shown at launch.
	WindowVisibility : [Visible, Hidden]

	WindowProps(ctx) := {
		# … the fields of `Ui.window` …
		visibility : Signal(ctx, WindowVisibility) ?? Engine.const(Visible),
	}
```

```roc
Ui.window(
	{
		visibility: cells.window.signal(),
		close: Handle(Engine.handle(|_| [cells.window.set(Hidden)])),
	},
	content,
)
```

`close` is the handler "Let a window hear its close request, and hold quit while work is unsaved" adds. With it the close button delivers a request and the window stays mounted, so hiding on close is that handler writing `Hidden`.

This is Windows' `visibility` prop on `Ui.window` with two of its three tags. Windows' `Minimized` is a window state here, which "Open a window minimized, zoomed or full screen, and report its state" covers.

## Host work

`visibility` is an attribute of the `ui-window` element, `visible` or `hidden`. On `hidden` the host calls `orderOut(nil)` on the window. On `visible` after `hidden` it calls `makeKeyAndOrderFront(nil)` and `NSApp.activate`, so the window comes to the front of the app that asked for it. At launch the host reads the attribute from the mount batch before it shows the window, and skips `makeKeyAndOrderFront` when it is `hidden`. All of it is on the main thread, applied after the batch like the window's other attributes.

Ordering a window out is not closing it. AppKit does not ask `applicationShouldTerminateAfterLastWindowClosed`, the `ui-window` stays mounted, and the app stays open. The engine, its timers and its effects go on as before; the display link of a drawing surface already stops while its view is not in a visible window (`platform/Ui.roc:892`).

A reload mounts a fresh engine in the same window (`host/App.swift:75-85`), and the window then follows the new engine's first value.

A hidden window needs a way back, and the host offers none of its own: the signal is the app's. The two ways are a status item ("Show a status item with a menu in the menu bar") and the `Reopened` event of "Deliver the URLs and files macOS asks an app to open", which reports a click on the Dock icon. This issue can land before either.

No new catalog symbols are expected. The bundle declares nothing and the user is asked nothing.

## Modelling

Quint: this issue extends `models/window_ownership.qnt`, which the windows issues create and "Let a window hear its close request, and hold quit while work is unsaved" extends with the close request.

- State added: for each mounted `ui-window`, `wanted`, the attribute's last value, and `onScreen`, whether AppKit shows the window.
- Actions added: `setVisibility(window, value)`, `applyBatch`, `launchShows` and `reload`.
- Invariants: `invOnScreenFollowsWanted`, after each applied batch a window is on screen exactly when its `wanted` is visible; `invHiddenAtMountNeverShown`, a window mounted hidden is not on screen at any step before its first visible value; `invHidingNeverExits`, the app has not exited while a `ui-window` is mounted, hidden or not, which keeps the existing `invLastWindowEndsApp` true; `invReloadFollowsNewEngine`.
- Witness runs: `hideOnCloseTest`, a close request whose handler writes `Hidden` leaves the app running with the window off screen; `mountedHiddenTest`; `hideThenShowActivatesTest`; `reloadWhileHiddenTest`.

The model's host test, `host/tests/WindowOwnershipModelTests.swift`, gains the same actions and witnesses, against a host made without a real window.

These additions are replay only: every transition is on the main thread.

roc-star: none. The prop is one attribute with two words and no logic; an `expect` in `platform/Ui.roc` covers the words. The example adds no pure logic either: its handler writes one cell.

## Tests

`(expect-window visible)` and `(expect-window hidden)` check whether the window is on screen, and a dump's `window` line says `hidden` when it is. In a spec a hidden window still takes steps: controls are driven directly and never needed the window to be key.

The fixture `tests/apps/windows` gains a Hide button and a timer that shows the window again. Its spec hides the window, expects it hidden and the timer still firing, and expects it back; a second spec starts the fixture with its window hidden at mount. A spec in Stopwatch closes the window while a clock runs and brings it back from the status menu.

## Documentation

`docs/desktop.adoc` is the "Work with the desktop" how-to chapter this area adds. The first of its issues to land creates it and includes it in `docs/index.adoc` at its row in the chapter map.

- `docs/ui.adoc`, "The window" (reference): the prop, that a hidden window's content stays mounted and its effects keep running, and that the host never shows a hidden window by itself.
- `docs/desktop.adoc`, "Keep running with the window closed" (how-to): hide on close by writing `Hidden` from the close handler, and give the user a way back, a status item or `Reopened` for a click on the Dock icon, with Stopwatch as the code.
- `docs/specs.adoc`, "Expectations" (reference): `expect-window`.
- `docs/architecture.adoc`, "Boot and lifecycle" (explanation): when the attribute is read at launch, and that ordering out is not a close.

Release notes: "`Ui.window` gains `visibility`: a window can be hidden while the app keeps running."

## Examples

Stopwatch (`examples/stopwatch`) carries it, once it has the status item of "Show a status item with a menu in the menu bar". Closing its window while a clock runs hides the window and leaves the time counting in the menu bar, and Show Stopwatch in the item's menu brings the window back; closing it while nothing runs quits, as today. A click on the Dock icon also brings it back once "Deliver the URLs and files macOS asks an app to open" reports `Reopened`.

A reader learns from the code that the close handler decides between hiding and quitting from the app's own state, in four lines with a comment on each branch.

Before the status item lands, Stopwatch has no way back to offer, so this issue ships first with the fixture `tests/apps/windows` and no example.

## Open questions

- Whether the host should show a hidden window by itself when the Dock icon is clicked and the app listens for nothing. I recommend no: the host would then disagree with the app's own signal. The manual says a Dock app that hides its window handles `Reopened`.

## References

- Windows: `platform/Ui.roc` (`visibility`, `on_minimize` on `Ui.window`), `docs/guide-desktop-integration.adoc` ("System tray icon and menu").
- https://developer.apple.com/documentation/appkit/nswindow/orderout(_:)
- https://developer.apple.com/documentation/appkit/nswindow/makekeyandorderfront(_:)
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldterminateafterlastwindowclosed(_:)
