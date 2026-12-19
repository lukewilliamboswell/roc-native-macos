---
title: Show a popover from a status item
area: desktop
kind: feature
size: M
depends_on: ["Show a status item with a menu in the menu bar", "Split Host into the app's engine side and a WindowHost per window"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/StatusItem.swift, host/Host.swift, host/Views.swift, host/Spec.swift, host/Dump.swift, host/interfaces.json, docs/ui.adoc, docs/specs.adoc, docs/architecture-views.adoc, models/status_items.qnt, host/tests/, cli/Spec.roc, scripts/src/Spec.roc, examples/stopwatch]
---

A status item can open a small panel of the app's own controls under the menu bar, for a readout with its controls or a short form, where a menu can hold only items. After "Show a status item with a menu in the menu bar" an item's content is a menu or a press handler, and every other element the app builds lands in its one window (`host/App.swift:23-39`).

## Proposed API

`StatusItemContent` gains a third tag:

```roc
	## How a popover closes: `Transient` closes on a click anywhere
	## else, `Sticky` stays until the item is clicked again.
	PopoverDismissal : [Transient, Sticky]

	## A popover's content sizes it, within these bounds, in points.
	PopoverProps(ctx) := {
		width : Length ?? Auto,
		height : Length ?? Auto,
		dismissal : PopoverDismissal ?? Transient,
		on_open_change : [Ignore, Run(HandlerOf(ctx, [Opened, Closed]))] ?? Ignore,
	}

	StatusItemContent(ctx) : [
		Menu(List(Elem(ctx))),
		Press(HandlerOf(ctx, Engine.Click)),
		Popover(PopoverProps(ctx), Elem(ctx)),
	]
```

```roc
Ui.status_item(
	{ icon: Engine.const(Symbol("stopwatch")), title: cells.elapsed_ms.signal().map(Clock.short) },
	Popover({ width: Fixed(280) }, clock_controls),
)
```

Windows has no popover on its tray; its closest thing is the app showing its window at the cursor. This is new, for a pattern macOS menu bar apps use often.

## Host work

The popover's element is the `ui-status-item` node's one child. The host builds its views as it builds any subtree, but hosts them in an `NSPopover` whose `contentViewController` owns the subtree's root view. A click on the item's button calls `show(relativeTo:of:preferredEdge:)` against the button, and a second click closes it. `Transient` maps to `NSPopover.Behavior.transient` and `Sticky` to `applicationDefined`. The popover's delegate reports `Opened` and `Closed` as an event at the node. All of it is on the main thread.

Today the host lays out one tree and sizes one window to it (`docs/ui.adoc`, "The window"). A popover is a second root: its content is measured on its own and sets `contentSize`, within `width` and `height`. This is why the issue depends on "Split Host into the app's engine side and a WindowHost per window", which is where the host first lays out more than one root.

A node removed while its popover is open closes the popover first and reports nothing to the removed node. A reload closes every popover.

Controls in a popover behave as in a window: their events are turns, and focus moves into the popover when it opens.

`host/interfaces.json` gains the AppKit classes `NSPopover` and `NSViewController`. No new library. The bundle declares nothing and the user is asked nothing.

## Modelling

Quint: this issue extends `models/status_items.qnt` with the popover.

- State added: for each item with a popover, whether it is open, and `reported`, the open changes sent to its node in order.
- Actions added: `clickItem(item)`, `clickElsewhere` and `controlEvent(item)` for a control inside the popover. The existing `unmount`, `reload` and `teardown` can now run with a popover open.
- Invariants: `reported` alternates `Opened` and `Closed` and starts with `Opened`; a `Transient` popover is closed after `clickElsewhere` and a `Sticky` one stays open; no control inside a popover delivers an event while the popover is closed; an `unmount` or `reload` with a popover open leaves none open and sends the removed node nothing.
- Witness runs: `openCloseOpenTest`; `unmountWhileOpenTest`; `stickyStaysOpenTest`; `submitClosesTest`, a handler inside the popover removes the item and the popover closes once.

`host/tests/StatusItemsModelTests.swift` gains the same actions and witnesses, over a recording popover.

The additions are replay only: every transition is on the main thread, where AppKit calls the popover's delegate.

roc-star: none. The builder adds one content tag and four props with no logic, and `expect`s in `Ui.roc` cover the attribute words. Stopwatch's popover shows state its `logic/` already computes, so the example adds no pure function either.

## Tests

`(click (status-item))` opens and closes the popover in a spec. Locators search an open popover's content as they search the window's, and a dump shows the content under its status item, with `open` or `closed`. `(click-away)` is a new step that stands for a click outside the popover.

A spec in Stopwatch opens the popover, presses Start in it, advances the clock and expects the readout, then clicks away and expects it closed. A second spec stops the clock from the window while the popover is open, which unmounts the status item.

## Documentation

- `docs/ui.adoc`, "The menu bar" (reference): the third content tag and its props, that a popover is laid out on its own and sized by its content within `width` and `height`, what `Transient` and `Sticky` do, that its content is mounted with the status item and keeps its state while closed, and that a status item has a menu or a popover and never both.
- `docs/desktop.adoc`, "Show state in the menu bar" (how-to): a part that replaces the item's menu with a popover of controls, with Stopwatch as the code.
- `docs/specs.adoc`, "Steps" and "Dumps" (reference): `click-away`, and how a popover appears in a dump.
- `docs/architecture-views.adoc`, "Layout" (explanation): the second root and how it is measured.

Release notes: "`Ui.status_item` can show a popover of the app's own controls."

## Examples

Stopwatch (`examples/stopwatch`) carries it. A click on its time in the menu bar opens a popover with the large readout, Start or Stop, Lap and Reset, and the last lap, so a person can run the clock without bringing the window forward. The popover replaces the status menu of "Show a status item with a menu in the menu bar", and Show Stopwatch and Quit move to a pull-down button at its foot.

A reader learns from the code that a popover's content is ordinary elements over the same cells as the window, with nothing copied: the readout in the popover and the one in the window are the same function called twice. Stopwatch's `README.md` needs no new line.

## Open questions

- Whether the app should be able to open and close the popover itself, with an `open` signal. I recommend adding it only when an app needs it: the click covers the usual case, and a signal makes the app keep state AppKit already keeps.

## References

- Windows: none; `platform/Tray.roc` has a menu only.
- https://developer.apple.com/documentation/appkit/nspopover
- https://developer.apple.com/documentation/appkit/nsstatusitem/button
