---
title: Add Ui.split for two panes with a divider the user drags
area: collections
kind: feature
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Split.swift, host/Views.swift, host/Frames.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, host/interfaces.json, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, platform/ListWords.roc, models/split_panes.qnt, tests/star/collections, tests/apps/builders, host/tests/SplitPanesModelTests.swift]
---

An app author can put two panes side by side or one above the other with a divider the user drags, and can collapse one of them. Today the nearest thing is a stack with a fixed-width child: `examples/contacts` gives its list `width: Fixed(300)` beside the detail (`examples/contacts/src/main.roc:50`), and the user cannot change it. The host has no `NSSplitView`.

## Proposed API

```roc
## Which pane of a split is hidden, if either.
SplitCollapse : [Expanded, FirstCollapsed, SecondCollapsed]

## Two panes and a divider. Sizes are points along the split's axis and
## bound the first pane (`primary`) and the second (`secondary`).
SplitProps(ctx) := {
	axis : [SideBySide, Stacked] ?? SideBySide,
	opening_primary : U32 ?? 260,
	min_primary : U32 ?? 140,
	min_secondary : U32 ?? 180,
	divider : [Thin, Thick, PaneSplitter] ?? Thin,
	remember : [Forget, Remember(Str)] ?? Forget,
	collapsed : Signal(ctx, SplitCollapse) ?? Engine.const(Expanded),
	on_collapse : [Ignored, Handled(HandlerOf(ctx, SplitCollapse))] ?? Ignored,
	width : Length ?? Fill,
	height : Length ?? Fill,
}

split : SplitProps(ctx), Elem(ctx), Elem(ctx) -> Elem(ctx)
```

```roc
Ui.split(
	{ opening_primary: 300, remember: Remember("contacts-split") },
	Ui.table_list({ width: Fill }, cells.contacts, { query, plan }, row),
	detail,
)
```

This is Windows' `split_pane` with two changes (roc-native-windows `platform/Ui.roc:635-658`). `initial_primary` is `opening_primary`, after this platform's `opening_height`. And the divider's position is never the app's: Windows' `controlled_split_pane` sends the position as a `SplitValue` on every change and takes it back as a signal (roc-native-windows `platform/Ui.roc:674-706`), where `NSSplitView` holds the position and saves it under a name itself, so `remember` replaces the value and its handler. Collapse stays the app's to control, with Windows' `SplitCollapse`, because an app often has a button or a menu item that hides a pane.

## Host work

A new element, `ui-split`, drawn by an `NSSplitView` with two arranged subviews, one for each element child. A third child, or a split with one, is a fatal error.

- `axis` sets `isVertical` (`SideBySide` is a vertical divider). `divider` sets `dividerStyle`.
- Each pane is a plain view with the child pinned to its edges and a constraint for its minimum size along the axis. `opening_primary` is applied once, with `setPosition(_:ofDividerAt:)`, after the first layout pass gives the split a size. When the split is resized the second pane takes the change: the first has the higher holding priority.
- `remember: Remember(name)` sets `autosaveName`, and a saved position wins over `opening_primary`. A spec run ignores it.
- `collapsed` is an attribute, `expanded`, `first` or `second`. The host collapses the named pane by hiding its view, and shows it again at its last size.
- The delegate allows the user to collapse a pane by dragging the divider past its minimum only when `on_collapse` is `Handled` (`splitView(_:canCollapseSubview:)`). When `splitViewDidResizeSubviews(_:)` finds a pane collapsed or restored against the attribute, the host sends `collapse` with the new state, and applies the attribute again after the turn, so the pane follows the app's answer.
- A split is not a fixed-size child, so a framed stack places it with Auto Layout, as it does a list (`host/Frames.swift:184-212`).

A split costs no turns while the divider moves. The panes' content is laid out by AppKit on each step of a drag, which is the cost of a window resize.

Everything runs on the main thread. `NSSplitView` joins AppKit's entries in `host/interfaces.json`, with whatever the build's audit names.

## Modelling

Quint. This issue adds `models/split_panes.qnt`. The divider is AppKit's and the collapse is the app's, and a drag can cross from one to the other.

- State: `wants`, the `collapsed` attribute; `actual`, which pane AppKit has collapsed; `position`, the divider's; `extent`, the split's size along its axis; `dragging`; `saved`, an autosaved position or none; `handled`, whether the app listens for `collapse`.
- Actions: `beginDrag`, `dragTo`, `endDrag`, `engineSetCollapsed`, `resize`, `restoreSaved`, and `finish`, where the host applies the attribute after a turn.
- Invariants: `invActualIsEngine`, after `finish` and outside a drag the collapsed pane is the one the attribute names; `invNoEcho`, the host collapsing or restoring a pane sends no `collapse`; `invUserCollapseNeedsHandler`, a drag cannot collapse a pane when the app does not listen; `invPositionInBounds`, with both panes shown and room for both minimums the divider respects them; `invOpeningOnce`, `opening_primary` is applied at most once and never over a saved position.
- Witness runs: `dragPastMinimumCollapsesTest`, `appKeepsPaneOpenTest` (the handler writes nothing and the pane comes back), `collapseDuringDragTest` (the engine collapses a pane while the user drags), and `resizeBelowMinimumsTest`.

Its host test is `host/tests/SplitPanesModelTests.swift`. It replays the model's traces against the real `NSSplitView` subclass, with `setPosition(_:ofDividerAt:)` for the user's side and attribute writes for the engine's, restates the four witness runs, and runs a seeded walk. Replay only: every transition is on the main thread.

roc-star. `tests/star/collections/correctness.roc` gains `split-words`: `SplitCollapse` to its word and back is the identity, and the event decoder accepts exactly the three words. Nothing in this Roc grows with input, so it adds no performance workload.

## Tests

`(drag-divider LOC POINTS)` sets the divider's position in points from the split's leading or top edge, clamped as a drag is; `(expect-split LOC :primary 300)` and `(expect-split LOC :collapsed first)` read it. `LOC` is `(split 1)`, by order in the page. The dump shows `(split :axis side-by-side :primary 300 :collapsed expanded …)`. Specs in `tests/apps/builders` drag the divider below the minimum and expect the minimum, collapse a pane from a button and expect the other to take the width, and do both in a stacked split. Contacts' spec of its divider is written by "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar". A spec run never reads a saved position.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): `split` and `SplitCollapse`, with the rules that the divider's position is the user's and is saved under `remember`, that the second pane takes the change when the split is resized, that a drag collapses a pane only when `on_collapse` is handled, and that a split takes exactly two children. "Events" gains `collapse`.
- `docs/windows.adoc` (how-to): a new section, "Lay out a window in panes", which starts here with "Put a divider between two panes".
- `docs/architecture-views.adoc`, "Layout" (explanation): how a framed stack places a split and who owns the divider. "The vocabulary on the wire" (reference) gains the element and its attributes.
- `docs/specs.adoc` (reference): the steps.
- Release note: "`Ui.split` puts two panes either side of a divider the user drags."

## Examples

Home: Contacts (`examples/contacts`), in a change this issue does not make. The feature is covered in the fixture `tests/apps/builders`, and Contacts takes it in "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar", where the list and the card sit either side of a divider the user drags, remembered between launches. This issue adds nothing to Contacts. A reader of that code learns which pane is primary, what `remember` saves, and what to change to stack the panes. `README.md` gains nothing.

`tests/apps/builders` gets a side-by-side split, a stacked one and a collapsible pane.

## Open questions

- Should the app hear the divider's position, as on Windows? I recommend not. AppKit keeps and restores it, a turn per pointer move buys nothing, and an app that needs a pane's size to choose its content is better served by a size report on any element than by one on splits.
- More than two panes in one split? I recommend nesting: `NSSplitView` takes any number, but two keeps `SplitCollapse` and the size props simple, and a sidebar with an inspector is its own builder ("Add a sidebar and an inspector to the window").

## References

- roc-native-windows `platform/Ui.roc:635-706`, `platform/FluentLayout.roc:125-138`, `docs/ui.adoc` "Flyouts, tooltips, menus, and controlled split panes".
- https://developer.apple.com/documentation/appkit/nssplitview
- https://developer.apple.com/documentation/appkit/nssplitviewdelegate
- https://developer.apple.com/documentation/appkit/nssplitview/autosavename-swift.property
