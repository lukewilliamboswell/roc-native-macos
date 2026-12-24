---
title: Show a popover from a status item
area: desktop
kind: feature
size: M
depends_on: ["Show a status item with a menu in the menu bar", "Split Host into the app's engine side and a WindowHost per window", "Hide a window without closing it, and show it again"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/elements/StatusItemKind.swift, host/app/Host.swift, host/window/Layout.swift, host/window/Keys.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, docs/ui.adoc, docs/specs.adoc, docs/architecture-views.adoc, docs/desktop.adoc, docs/search-config.tsv, models/popover.qnt, host/tests/PopoverModelTests.swift, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/menus]
---

A status item can open an `NSPopover` holding arbitrary Roc controls below the menu bar, supporting live readouts, buttons, and forms where a menu only holds menu items. Today `StatusItemContent` supports only `Menu` and `Press`, and layout roots live solely in `WindowHost` (`host/window/WindowHost.swift`).

## Proposed API

`StatusItemContent` in `platform/Ui.roc` adds a third tag:

```roc
	## How a popover closes: `Transient` closes on a click outside the
	## popover, `Sticky` stays open until the status item is clicked again.
	PopoverDismissal : [Transient, Sticky]

	## Open-state event delivered to `PopoverProps.on_open_change`.
	PopoverChange : [Opened, Closed]

	## Popover sizing and dismissal behavior. `width` and `height` bound
	## content layout in points (`Auto` sizes to content).
	PopoverProps(ctx) := {
		width : Length ?? Auto,
		height : Length ?? Auto,
		dismissal : PopoverDismissal ?? Transient,
		on_open_change : [Ignore, Run(HandlerOf(ctx, PopoverChange))] ?? Ignore,
	}

	StatusItemContent(ctx) : [
		Menu(List(Elem(ctx))),
		Press(HandlerOf(ctx, Engine.Click)),
		Popover(PopoverProps(ctx), Elem(ctx)),
	]
```

```roc
Ui.status_item(
	"Stopwatch",
	{ icon: Engine.const(Symbol("stopwatch")), title: cells.elapsed_ms.signal().map(Clock.short) },
	Popover({ width: Fixed(280) }, clock_controls),
)
```

## Host work

In `host/elements/StatusItemKind.swift` and `host/window/Layout.swift`, on `@MainActor`:

The popover's child `Elem` mounts as the `ui-status-item` node's single child. `StatusItem` (`host/window/StatusItems.swift`) holds an `NSPopover` and an `NSViewController` owning that subtree's root view. Its layout runs independently through the multi-root layout pipeline (`host/window/Layout.swift`), measuring the subtree within `width` and `height` (clamped between `80` points minimum width / `40` points minimum height and the active screen's `visibleFrame` bounds; non-positive, non-finite, or `max < min` sizes clamp safely with `max` raised to `min`).

When the popover is closed (`!popover.isShown`), its layout root is not `isOnScreen`, so the rule of "Hide a window without closing it, and show it again" applies: updates change attributes and mark the root as due, with no constraint solve, measuring or row building. Layout runs right before `show(relativeTo:of:preferredEdge:)` opens the popover and on turns while open.

Clicking the status item button toggles the popover cleanly while handling all four classic AppKit menu-bar popover pitfalls:

1. **Notched/crowded menu bar guard**: Before calling `popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)`, verify `button.window != nil` (a status item clipped behind a MacBook notch or crowded menu bar has a `nil` button window, where `show(relativeTo:of:preferredEdge:)` throws or opens at a bogus screen origin).
2. **Activation and cross-app `.transient` dismissal**: When opening outside spec mode (`!driven`), call `NSApp.activate()` so text inputs inside the popover can become key (especially in `.accessory` menu bar apps). For `Transient` (`NSPopover.Behavior.transient`), also install an `NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown])` while the popover is shown to call `popover.performClose(nil)` when the user clicks in another app, removing the monitor on `popoverDidClose`, unmount, `reload()`, and `teardownEffects` so it never leaks. `Sticky` maps to `.applicationDefined` with no global monitor.
3. **Prevent re-click bounce on `mouseDown`/`mouseUp`**: Clicking the status item button while a `.transient` popover is open otherwise closes the popover on `mouseDown` and immediately re-opens it on `mouseUp`. Configure the status item button with `sendAction(on: [.leftMouseDown])` (or track the closing event number / `popoverShouldClose` suppression) so one click on the status item while open closes the popover without bouncing back open.
4. **Key, focus, and edit routing for `_NSPopoverWindow`**: Register the popover's window (`popover.contentViewController?.view.window`, i.e. `_NSPopoverWindow`) in `Host`'s window/key routing on `popoverDidShow` (and unregister on `popoverDidClose`/unmount) so `Host.keyMonitor`, `Ui.shortcut`, `REF` focus, and `Ui.edit_command` treat controls inside the popover identically to a host window.

`NSPopoverDelegate` (`popoverDidShow`, `popoverDidClose`) dispatches `Opened` / `Closed` via `TurnQueue.send` (queuing cleanly if a batch is applying). Controls inside the popover participate in keyboard focus, shortcuts, edit commands, and `TurnQueue` turns identically to a window.

If a control inside the popover triggers a turn that unmounts the `ui-status-item` (or triggers `reload()` / `teardownEffects`), `StatusItemKind` marks `closingFromHost = true`, clears `popover.delegate = nil`, closes the popover, clears `contentViewController = nil`, and never dispatches `Closed` to the removed node (`invNoEventToRemovedNode`).

`host/interfaces.json` adds AppKit `NSPopover` and `NSViewController` (with Apple doc provenance). No `Info.plist` key or entitlement is needed.

## Modelling

Quint: extends `models/popover.qnt`, which has the popovers of a window, with a status item's popover lifecycle and re-entrant unmount.

- State added: per `Popover` status item, `popoverOpen` boolean and `reported` sequence of `[Opened, Closed]` events.
- Actions added: `clickItem(item)`, `clickElsewhere`, `controlEvent(item)`; existing `unmount`, `reload`, and `teardown` also close any open popover.
- Invariants: `invOpenedClosedAlternates` (`reported` starts with `Opened` and strictly alternates), `invTransientClosesOnClickElsewhere`, `invStickyIgnoresClickElsewhere`, `invNoControlEventWhenClosed`, `invNoEventToRemovedNode` (unmount or reload leaves no popover open and emits nothing to the removed node).
- Witness runs: `openCloseOpenTest`, `unmountWhileOpenTest`, `stickyStaysOpenTest`, `submitClosesTest` (control inside popover unmounts the status item).

`host/tests/PopoverModelTests.swift` adds these actions and witnesses over a recording popover double. Replay-only: all popover delegate callbacks and turns run on `@MainActor`.

roc-star: none. `PopoverProps` adds four defaulted props and one content tag with zero branching logic; `expect`s in `platform/Ui.roc` cover attribute encoding.

## Tests

Spec steps and dump updates in `cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, `host/driver/{Spec,Dump}.swift`:

- `(click (status-item "Stopwatch"))` toggles the popover; `(click-away)` simulates an external click (closing `Transient`, keeping `Sticky` open).
- Locators resolve controls inside an open popover just like window controls.
- `(expect-dump ...)` includes the status item's popover subtree with `open` or `closed`.

Specs of `tests/apps/menus` open the popover, press a button in it, advance the spec clock, verify that a text updates, click away (`click-away`), and verify unmount while the popover is open from the window. Host unit tests also cover `button.window == nil` safe no-op, `.transient` global mouse monitor install/removal, re-click bounce suppression, and `_NSPopoverWindow` registration for `Host.keyMonitor`/`Ui.shortcut`/`REF` focus/`Ui.edit_command`.

## Documentation

- `docs/ui.adoc`, "The menu bar": document `Popover`, `PopoverProps`, `PopoverDismissal`, `PopoverChange`, layout bounds, mounted state retention while closed, and mutual exclusion with `Menu`.
- `docs/desktop.adoc`, "Show state in the menu bar": say when a popover is right in place of a menu, with the source of `tests/apps/menus`.
- `docs/specs.adoc`, "Steps" and "Dumps": document `click-away` and popover dump output.
- `docs/architecture-views.adoc`, "Layout": document multi-root popover measurement, closed-popover layout deferral, `closingFromHost` re-entrancy guard, `button.window != nil` guard, `NSApp.activate()` + `.transient` global click monitor, `.leftMouseDown` bounce prevention, and `_NSPopoverWindow` key/focus/edit registration.
- `docs/search-config.tsv`: add `PopoverProps` / `PopoverDismissal`.

Release notes: "`Ui.status_item` can show a `Popover` of native controls."

## Examples

Stopwatch keeps its menu, since a menu holds its commands. The fixture `tests/apps/menus` has the popover, unless an example by then has a function in the menu bar that is too complex for a menu.

## Decisions

- **Stopwatch keeps its menu**: Apple's page on the menu bar says to show a menu and not a popover, unless the function is too complex for a menu (https://developer.apple.com/design/human-interface-guidelines/the-menu-bar#Menu-bar-extras). The commands of a clock fit one. The manual says this where it describes `Popover`.
- **Omit a programmatic `open` signal on `PopoverProps`**: Click toggling plus `Transient`/`Sticky` dismissal covers standard menu bar popovers without forcing the app to mirror AppKit's open/close state.
- **Handle AppKit status-item popover quirks directly in `StatusItemKind`**: Guard `button.window != nil`, activate via `NSApp.activate()` + install/remove a global mouse monitor for cross-app `.transient` dismissal, toggle on `.leftMouseDown` (or event-number tracking) to prevent re-click bounce, and register `_NSPopoverWindow` with `Host` so shortcuts, focus, and edit commands work inside popovers.

## Performance

- **What can grow:** Views in the popover, turns a second while it is closed or open, and how often it is opened. A closed popover must cost no layout or measuring, whatever it holds.
- **Record:** The popover specs, and a scenario in `bench/app` with 16, 128 and 1,024 views in a popover, ticking closed, then opening, ticking and closing.
- **Expected cost:** While closed, a tick applies its changed attributes and runs no layout pass and asks no size. Opening does one layout pass. Closing and opening again create no views. The click monitor exists only while a transient popover is shown.
- **Look for:** Constraint solves for a closed popover, the subtree mounted again on each open, a second copy of the window's readout computed for the popover, and a monitor left installed after close.
- **Queries:** `turns`, `syncs` (`layout-pass`, `fitting-size`, `view-create`) and `resources`. A popover is a layout root of its own, so its passes are counted under its window id in `syncs`, as a window's are.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` exposes `PopoverDismissal`, `PopoverChange`, `PopoverProps`, and `StatusItemContent.Popover`.
- [ ] `host/elements/StatusItemKind.swift`, `host/app/Host.swift`, `host/window/Keys.swift`, and `host/window/Layout.swift` host the popover subtree in `NSPopover` + `NSViewController`, guard `button.window != nil`, call `NSApp.activate()` on open (outside `driven` specs), install and remove an `NSEvent` global mouse monitor for `.transient` dismissal, prevent re-click bounce on `mouseDown`/`mouseUp`, register `_NSPopoverWindow` in `Host` key/focus/edit routing (`Host.keyMonitor`, `Ui.shortcut`, `REF` focus, `Ui.edit_command`), clamp layout sizes safely, skip off-screen layout passes while closed, dispatch `Opened`/`Closed` and control events through `TurnQueue.send`, and guard `unmount`/`reload`/`teardown` with `closingFromHost` so removed nodes receive no `Closed` event.
- [ ] `host/interfaces.json` adds `NSPopover` and `NSViewController` with Apple doc provenance; `blueprint run build -- host --reproduce` passes.
- [ ] `models/popover.qnt` (all popover invariants and 4 witnesses) and `host/tests/PopoverModelTests.swift` pass in plain, ASan, and TSan runs.
- [ ] `platform/Ui.roc` `expect`s and the popover specs (`click`, `click-away`, unmount while open) pass.
- [ ] `docs/ui.adoc`, `docs/desktop.adoc`, `docs/specs.adoc`, `docs/architecture-views.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- https://developer.apple.com/documentation/appkit/nspopover
- https://developer.apple.com/documentation/appkit/nsstatusitem/button
