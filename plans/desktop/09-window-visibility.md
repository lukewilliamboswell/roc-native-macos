---
title: Hide a window without closing it, and show it again
area: desktop
kind: feature
size: M
depends_on: ["Add Ui.window to set a window's title, size limits and starting placement", "Let a window hear its close request, and hold quit while work is unsaved", "Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/app/App.swift, host/app/Host.swift, host/window/WindowHost.swift, host/window/Layout.swift, host/elements/WindowKind.swift, host/drawing/Drawing.swift, host/driver/Dump.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, models/window_ownership.qnt, host/tests/WindowOwnershipModelTests.swift, examples/stopwatch, docs/ui.adoc, docs/specs.adoc, docs/architecture-views.adoc, docs/desktop.adoc, docs/index.adoc, tests/apps/windows]
---

An app can hide its window while continuing to run timers, effects, and subscriptions, then show the window again when the user clicks its status item or Dock icon. Today a window is shown once at launch and never ordered out (`host/app/App.swift`), and closing it ends the app (`applicationShouldTerminateAfterLastWindowClosed`).

## Proposed API

One prop added to `WindowProps` in `platform/Ui.roc`:

```roc
	## Whether the window is on screen. `Hidden` orders it off screen while
	## keeping its subtree mounted, so timers, effects, and subscriptions
	## continue running. A window whose initial value is `Hidden` is not
	## shown at launch.
	WindowVisibility : [Visible, Hidden]

	WindowProps(ctx) := {
		# … existing fields of `Ui.window` …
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

With a `close` handler installed ("Let a window hear its close request, and hold quit while work is unsaved"), clicking the close button delivers the request and keeps the window mounted, so hiding on close writes `Hidden` into the visibility cell. Unlike Windows (`[Visible, Minimized, Hidden]`), `Minimized` stays in `window_state` ("Open a window minimized, zoomed or full screen, and report its state").

## Host work

`WindowKind` (`host/elements/WindowKind.swift`, `@MainActor`) handles the `visibility` attribute (`"visible"` or `"hidden"`; any other value calls `fatal` naming the attribute) on the target `WindowHost` (`host.window(of: node)`).

At mount, the host reads `visibility` from the mount batch before ordering the window on screen. If `Hidden`, `WindowHost` skips `makeKeyAndOrderFront` / `orderFrontRegardless` and records `isVisible = false`.

On `Visible` -> `Hidden`, the host handles any active `attachedSheet` explicitly before calling `windowHost.window.orderOut(nil)` and setting `isVisible = false`: because ordering out a window with an active AppKit modal sheet can leave AppKit's sheet session stuck on re-show, the host ends the sheet session (`window.endSheet(sheet)` while keeping the Roc `ui-sheet` node mounted and recording its sheet state) before `orderOut(nil)` and re-presents the mounted sheet (`beginSheet`) on `Hidden` -> `Visible` (verified by a host unit test and spec covering hide/show with an active sheet).

On `Hidden` -> `Visible`, outside spec mode (`!driven`), the host calls `windowHost.window.makeKeyAndOrderFront(nil)`, `NSApp.activate()` (macOS 14+ API, avoiding deprecated `NSApp.activate(ignoringOtherApps: true)` which fails `-warnings-as-errors`), and `windowHost.refit()`, then re-presents any mounted sheet if one was suspended across the hide. Under `ROC_SPEC` (`driven`), it calls `windowHost.window.orderFrontRegardless()` without stealing keyboard focus from the terminal or test runner.

Calling `orderOut(nil)` does not close the window, so AppKit does not invoke `applicationShouldTerminateAfterLastWindowClosed`, the `ui-window` remains mounted, and all timers, effects, and subscriptions keep running.

**A window that is off screen is not laid out.** Its turns still apply their attributes, and create and remove views, so nothing is lost. But `WindowHost.sync` for a window that is hidden or minimized only keeps its set of changed nodes and marks the window as due. It runs no layout, asks no size, and builds no list or table rows. When the window comes back, one `refit()` before `makeKeyAndOrderFront` does the layout for everything that changed. A window mounted `Hidden` is first laid out when it is first shown. The rule is one property of a layout root, `isOnScreen`, in `host/window/Layout.swift`, so that "Show a popover from a status item" uses it for a closed popover. Spec steps still find controls in a hidden window, because they act on nodes, and a dump of one gives no frames.

`DrawingSurface.updateTicking()` (`host/drawing/Drawing.swift`) cannot rely solely on `window != nil && !isHiddenOrHasHiddenAncestor`, because `orderOut(nil)` and `miniaturize(nil)` leave both conditions true while the window is off screen. Update `DrawingSurface.updateTicking()` to require `window.isVisible && !window.isMiniaturized` in all modes, and additionally require `window.occlusionState.contains(.visible)` only when `!Host.scripted && !Settings.current.driven` so occluded interactive runs pause while headless macOS CI and scripted `(frame-clock display)` / `ROC_AV_TIMING=1` specs keep ticking. Rather than observing uncataloged `NSWindow.*Notification` constants, `WindowHost` forwards directly from its `NSWindowDelegate` callbacks (`windowDidChangeOcclusionState(_:)`, `windowDidMiniaturize(_:)`, `windowDidDeminiaturize(_:)`) to its owned `DrawingSurface` views' `updateTicking()`, and also re-evaluates ticking immediately after `orderOut(nil)` and `makeKeyAndOrderFront(nil)` / `orderFrontRegardless()` (requiring zero new `host/interfaces.json` symbols).

Add `Reopened([Visible, NoneVisible])` to `App.Event`: the person activated the running app from Finder or the Dock. It waits in `OpenRequests` with the links and files, and a spec makes one with `(reopen)`. `AppDelegate` implements `applicationShouldHandleReopen(_:hasVisibleWindows:)`: return `true` when any non-hidden (`visibility == Visible`) `WindowHost` is `isMiniaturized` (so Dock un-minimize works) or when no `App.events` subscriber is mounted and no window is intentionally `Hidden`; return `false` when a window is intentionally `Hidden` so AppKit does not reveal it behind the `visibility` signal.

`Ui.status_item` never brings the app forward by itself, and an app cannot ask for it today: `Engine.command(Focus(name))` orders a window to the front of the app's own windows, behind those of another app. So this plan also lets a choice in a status item bring a window forward that is visible but behind another app, with the same `NSApp.activate()`.

The menu bar and the menus of status items refuse every command while the active window has a sheet or an alert. A window that was hidden with one would refuse "Show Window" too, so a hidden window must not count as the active one there.

On `AppDelegate.reload()`, the freshly mounted engine applies its initial `visibility` value to the existing `WindowHost`.

No new `host/interfaces.json` symbol, `Info.plist` key, or user prompt is required.

## Modelling

Quint: extends `models/window_ownership.qnt` with `WindowVisibility`.

- State added: per mounted `ui-window`, `wanted` (`Visible` or `Hidden`), `onScreen` (boolean tracking AppKit visibility) and `due` (its layout waits).
- Actions added: `setVisibility(window, value)`, `applyBatch`, `launchShows`, `reload`.
- Invariants: `invOnScreenFollowsWanted` (after every applied batch, `onScreen` matches `wanted`), `invHiddenAtMountNeverShown`, `invHidingNeverExits` (hiding never triggers app exit while any `ui-window` is mounted, preserving `invLastWindowEndsApp`), `invReloadFollowsNewEngine`, `invShownIsLaidOut` (`onScreen` implies not `due`).
- Witness runs: `hideOnCloseTest`, `mountedHiddenTest`, `hideThenShowActivatesTest`, `reloadWhileHiddenTest`.

`host/tests/WindowOwnershipModelTests.swift` adds these actions and witnesses against a headless `WindowHost` / `Host` stub. Replay-only: every transition runs on `@MainActor`.

roc-star: none. `WindowVisibility` serializes a two-tag attribute with no pure state logic; `expect`s in `platform/Ui.roc` cover `"visible"` and `"hidden"`.

## Tests

In specs (`cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, `host/driver/{Spec,Simulated,Dump}.swift`):

- `(expect-window visible)` and `(expect-window hidden)` verify `WindowHost.isVisible`.
- A dump's `window` line includes `:hidden #t` (or `hidden`) when hidden.
- Controls inside a hidden window remain targetable by spec steps because spec drivers invoke element handlers without requiring a key window.

`tests/apps/windows` adds specs covering hiding a window while a timer runs and bringing it back, mounting a window `Hidden` at launch, a tick while hidden with `(expect-work (roc-turn = 1) (layout-pass = 0) (fitting-size = 0) (row-materialize = 0))`, the changed text in its place after the window returns, and hiding/re-showing a window that has an active sheet. Host unit tests also verify `DrawingSurface.updateTicking()` pauses on `orderOut`, `windowDidMiniaturize(_:)`, and `windowDidChangeOcclusionState(_:)` when `!Host.scripted && !Settings.current.driven` (while keeping ticking when occluded under `Host.scripted` or `Settings.current.driven` so headless CI `(frame-clock display)` / `ROC_AV_TIMING=1` specs stay deterministic), resumes on show/deminiaturize/visible occlusion, and verify `applicationShouldHandleReopen` returns `true` for miniaturized non-hidden windows. Stopwatch adds a spec closing its window while a timer runs and reopening it from the status menu.

## Documentation

- `docs/ui.adoc`, "The window" (reference): document `WindowVisibility` and `visibility`, noting that hidden windows keep their state and effects running and are never shown automatically by the host.
- `docs/desktop.adoc`, "Keep running with the window closed" (how-to): hide on close via `Hidden` and reopen via `Ui.status_item` or `App.events` (`Reopened`), using Stopwatch as the worked example.
- `docs/specs.adoc`, "Expectations" and "Dumps": document `expect-window` and the hidden-window dump field.
- `docs/architecture-views.adoc` / `docs/architecture.adoc`, "Boot and lifecycle": explain mount-batch visibility evaluation and `orderOut` vs close.

Release notes: "`Ui.window` gains `visibility` (`Visible` or `Hidden`) so an app can hide its window while continuing to run."

## Examples

Stopwatch (`examples/stopwatch`) hides its window on close whenever a clock is running (keeping the time ticking in its status item) and quits as normal when idle. Reopening is wired through its status menu ("Show Stopwatch") and `App.events` (`Reopened`). Before `Ui.status_item` lands, the feature is tested solely in `tests/apps/windows`.

## Decisions

- **Do not auto-show a hidden window on Dock click if the app ignores `Reopened`, while preserving Dock un-minimize**: Showing an intentionally `Hidden` window behind Roc's back would contradict the `visibility` signal, so `applicationShouldHandleReopen` returns `false` for `Hidden` windows while still returning `true` when any non-hidden window is `isMiniaturized` (as `DocumentWindows.showWindowForRequest` does for a link). Apps that want Dock-click reopening for hidden windows subscribe to `App.events` and update their visibility cell on `Reopened`.
- **Defer layout and still apply attributes**: Holding back the commands themselves would keep a log that grows for as long as a window stays hidden. Applying them costs what changed.
- **Suspend and re-present attached sheets across `Hidden` / `Visible`**: Calling `orderOut(nil)` while an AppKit sheet is attached can break AppKit's modal sheet session on re-show; ending the sheet on hide and re-presenting the still-mounted `ui-sheet` on show keeps both Roc state and AppKit sheet modality clean.
- **Gate `DrawingSurface` display-link ticking via `WindowHost` delegate forwarding and scripted/driven occlusion exemption**: `orderOut` and `miniaturize` keep a view attached and unhidden, so `updateTicking()` requires `window.isVisible && !window.isMiniaturized` in all modes and gates `window.occlusionState.contains(.visible)` on `!Host.scripted && !Settings.current.driven` so headless macOS CI `(frame-clock display)` / `ROC_AV_TIMING=1` specs keep ticking. Forwarding from `WindowHost`'s `NSWindowDelegate` methods (`windowDidChangeOcclusionState(_:)`, `windowDidMiniaturize(_:)`, `windowDidDeminiaturize(_:)`) avoids observing uncataloged `NSWindow.*Notification` constants and adds zero symbols to `host/interfaces.json`.

## Performance

- **What can grow:** Views in a hidden window, and the turns a second that keep running while it is hidden. A hidden window must cost no layout, measuring or drawing, whatever it holds.
- **Record:** Stopwatch's close-while-running spec, and a scenario in `bench/app` that hides a window of 64, 512 and 4,096 views, ticks it and shows it again.
- **Expected cost:** Hiding and showing are 1 command each and create and remove no views. While hidden, a tick keeps its turns, with no layout pass, no fitting size asked and no surface frame. Showing does at most one layout pass for all that changed. An app with no timer of its own makes no turns.
- **Look for:** Layout run on every tick for a window nobody sees, a display link left running after `orderOut`, and a remount or a full refit of every view on show.
- **Queries:** `turns`, `syncs` (`layout-pass`, `fitting-size`, `view-create`) and `frames`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` exposes `WindowVisibility : [Visible, Hidden]` and `WindowProps.visibility ?? Engine.const(Visible)`.
- [ ] `host/elements/WindowKind.swift`, `host/window/WindowHost.swift`, `host/app/App.swift`, and `host/drawing/Drawing.swift` evaluate `visibility` before initial window display, end and re-present any active `attachedSheet` across `Hidden`/`Visible`, call `orderOut(nil)` on `Hidden`, restore via `makeKeyAndOrderFront` + `NSApp.activate()` (macOS 14+, no deprecated `ignoringOtherApps:`) (or `orderFrontRegardless` in `driven` specs) + `refit` on `Visible`, run no layout, measuring or row building for a window that is off screen, update `DrawingSurface.updateTicking()` to require `window.isVisible && !window.isMiniaturized` in all modes plus `window.occlusionState.contains(.visible)` gated on `!Host.scripted && !Settings.current.driven` (forwarded from `WindowHost`'s `windowDidChangeOcclusionState(_:)`, `windowDidMiniaturize(_:)`, `windowDidDeminiaturize(_:)` delegate methods and show/hide calls with zero new `host/interfaces.json` symbols), align `applicationShouldHandleReopen` with `desktop/04` (returning `true` for miniaturized non-hidden windows), and call `fatal` on invalid attribute strings.
- [ ] `models/window_ownership.qnt` (all new invariants and 4 witnesses) and `host/tests/WindowOwnershipModelTests.swift` pass in plain, ASan, and TSan runs.
- [ ] `platform/Ui.roc` `expect`s, `tests/apps/windows` hide/mount-hidden specs, and Stopwatch close-while-running specs pass.
- [ ] `docs/ui.adoc`, `docs/desktop.adoc`, `docs/specs.adoc`, and `docs/architecture.adoc` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `roc-native-windows/platform/Ui.roc` (`visibility` on `Ui.window`).
- https://developer.apple.com/documentation/appkit/nswindow/orderout(_:)
- https://developer.apple.com/documentation/appkit/nswindow/makekeyandorderfront(_:)
- https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldterminateafterlastwindowclosed(_:)
