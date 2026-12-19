---
title: Add Ui.popover to show content in an NSPopover beside an element
area: controls
kind: feature
size: L
depends_on: ["Add Ui.empty for a branch that shows nothing", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Popover.swift (new), host/Views.swift, host/Hover.swift, host/Dump.swift, host/Spec.swift, host/App.swift, host/interfaces.json, models/popover.qnt (new), host/tests/PopoverModelTests.swift (new), cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/specs.adoc, examples/todos, tests/apps/builders]
---

An author can show a small panel of content beside the element that opened it, the way Reminders shows an item's details from its info button. The app holds whether it is open, and hears when the user dismisses it by clicking elsewhere or pressing Escape. Today the host has one window and no way to show content outside its view tree: `AppDelegate` makes a single `HostWindow` (`host/App.swift:23-29`), no host file uses `NSPopover`, and the class is not in `host/interfaces.json`.

## Proposed API

```roc
## The edge of its anchor a popover prefers. AppKit moves it to another
## edge when there is no room.
PopoverEdge : [Above, Below, Leading, Trailing]

## A popover's state, name and content.
PopoverProps(ctx) := {
	open : Signal(ctx, Bool),
	on_dismiss : HandlerOf(ctx, {}),
	label : Signal(ctx, Str),
	content : () -> Elem(ctx),
	edge : PopoverEdge ?? Below,
}

## `anchor`, with a popover that shows `content()` beside it while `open`.
## The popover stays open until `open` is `False`: `on_dismiss` runs when
## the user clicks outside it or presses Escape, and the app decides.
popover : PopoverProps(ctx), Elem(ctx) -> Elem(ctx)
```

```roc
Ui.popover(
	{
		open: cells.details.signal().map(|shown| shown == Shown(id)),
		on_dismiss: Engine.handle(|_| [cells.details.set(Hidden)]),
		label: "Details",
		content: || details_form(todo),
	},
	Ui.button("Details", { on_press: Engine.handle(|_| [cells.details.set(Shown(id))]), icon: Symbol("info.circle"), title_display: Hidden, bezel: Borderless }),
)
```

Windows has this as `Ui.flyout`, with `trigger`, `content`, `open`, `on_open_change`, `label` and `placement` in one record (`roc-native-windows/platform/Ui.roc:923-952`). Three things change. The name is AppKit's. The anchor is the wrapped element, as `Ui.hover` wraps its content (`platform/Ui.roc:803-809`). And `on_open_change : HandlerOf(ctx, Bool)`, which on Windows only ever receives `False` (`roc-native-windows/platform/Ui.roc:936`), is `on_dismiss : HandlerOf(ctx, {})`. `open` stays a `Bool` signal, as there.

## Host work

`ui-popover` has no view. Its first element child is the anchor, whose view stands in its place, so it joins `ui-hover` in the `makeView` guard, `shownNode` and the dump (`host/Views.swift:193`, `host/Hover.swift:93-96`, `host/Dump.swift:51`). Its second element child is the content, which `Ui.roc` mounts with `Engine.when(props.open, props.content, || Ui.empty())`. Its attributes are `open`, `edge` and `label`; its one event is `dismiss`, a text event with an empty payload that `Ui.roc` maps to `{}`.

A new `host/Popover.swift` keeps one `NSPopover` per open `ui-popover` node, with `behavior = .transient` and a plain `NSViewController` whose view holds the content's view.

When `open` is `true`, the anchor's view is in the window and the content's view exists, the host calls `show(relativeTo:of:preferredEdge:)` with the anchor's bounds. The three can arrive in any order within a batch, so the host decides once the batch is applied.

The host is the popover's delegate. `popoverShouldClose(_:)` answers `false` and dispatches `dismiss`, so a click outside never closes the popover behind the engine's back; Apple documents that the delegate may override a close. The popover closes when `open` becomes `false`, and the host's own close dispatches nothing.

The content is outside the window's content view, so the layout pass that follows a batch also sizes each open popover's content and sets `contentSize` to what fits. Removing the node, a reload (`host/App.swift:76-85`) and closing the window each close the popover without a `dismiss`.

Controls inside a popover work as they do in the window, through their action methods. The content's holder installs the hover tracking the window's content view has (`host/Hover.swift`), and key handling, which resolves its target from the window's first responder (`host/Keys.swift:130-150`), is given the popover's window when it is key.

Showing a popover moves key focus into it and back when it closes. That is AppKit's behaviour for the control; the app opens one only in answer to the user.

In a driven run the host never calls `show`, because a driven run never takes focus (`host/Spec.swift:6-8`). It holds the content's view in an unattached holder at its fitting size, so locators, steps and dumps reach the content as they reach the window's.

Everything runs on the main thread, including the delegate callbacks. The catalog gains `_OBJC_CLASS_$_NSPopover` and `_OBJC_CLASS_$_NSViewController`, both in AppKit.

The line references here are to today's layout. Once "Give each element kind one file for its view, attributes and events" and "Move each element kind's dump and spec steps beside its view" have landed, each element in this issue is one file under `host/elements/`.

## Modelling

Quint: `models/popover.qnt` models one popover node between the engine, AppKit and the user. It is replay only: every transition is on the main thread.

- State: the `open` attribute, whether AppKit is showing the popover, whether the anchor and the content are mounted, whether the node is alive, the `dismiss` events dispatched and whether one awaits the engine's answer, and whether the run is driven.
- Actions, named as the host's: `applyOpen`, `mountContent`, `unmountContent`, `mountAnchor`, `batchEnds`, `popoverShouldClose` (a user's click outside or Escape), `engineCloses`, `engineIgnores`, `removeNode`, `reload`, `closeWindow`. `step` calls each inside `any { … }`, with a `nondet` value named as the action's parameter.
- Invariants: `invShowingFollowsOpen`, between batches the popover is showing exactly when `open` is true, both views are mounted and the run is not driven. `invOneDismissPerRequest`, a user's dismissal dispatches one `dismiss` and the host's own close dispatches none. `invNothingAfterRemoval`, nothing is showing and nothing is dispatched after `removeNode`, `reload` or `closeWindow`. `invContentHasOneParent`, the content's view is in the popover's holder and never in the window's tree.
- Witness runs to keep: `openDismissCloseTest`, `ignoredDismissStaysOpenTest`, `openBeforeContentTest`, `anchorRemovedWhileOpenTest`, `reloadWhileOpenTest`, `drivenNeverShowsTest`.

`host/tests/PopoverModelTests.swift` drives `Popover.swift` with a stand-in for `NSPopover` that records `show` and `close`. It replays the traces the model generates, restates the six witness runs as cases of the same names, and runs a seeded walk.

roc-star: none. The Roc is a builder and one edge word with its `expect`; it has no function over generated input.

## Tests

Spec grammar, in `cli/Spec.roc` and its copy: `(popover "Details")` locates an open popover by label, for `within` and `expect-visible`. `(dismiss (popover "Details"))` does what a click outside does: it dispatches `dismiss`. A dump prints `(popover :open #t (button "Details") (vstack …))`, anchor first.

The To-Do spec clicks a task's details button, expects the popover, fills its notes field through `(within (popover "Details") (text-area))`, dismisses it and expects it absent and the notes kept. A second spec opens a popover, removes its task and expects no popover and no error. The fixture `tests/apps/builders` has a popover on each edge and one whose app refuses `on_dismiss`.

No spec shows a real popover. "Take a screenshot in a spec, and one when a spec fails" can't picture one for that reason, and the release walkthrough gains a manual line for it.

## Documentation

- `docs/ui.adoc`, "Builders", "Props" and "Events" (reference): `popover`, `PopoverProps` and `PopoverEdge`. It says the app owns `open`; that `on_dismiss` is a request the app may refuse; that content is built on open and disposed on close, with its state; that AppKit may move the popover to another edge; that focus moves into it; and what VoiceOver is given.
- `docs/windows.adoc` gains "Show details in a popover" (how-to): hold `open` in a cell, open it from a button, close it in `on_dismiss`, and refuse the dismissal while input is unsaved. Its code is To-Do's, and it links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): `ui-popover` and the `dismiss` event. A new section "Popovers" (explanation) says how an element with no view holds a second view tree and why a driven run never shows one, with a Mermaid state diagram of closed, waiting for content, showing and asked to close. `docs/conventions.adoc`, "The models" (reference): a row for `models/popover.qnt`.
- `docs/specs.adoc`, "Locators" and "Steps" (reference): the locator and `dismiss`.
- Release notes: "New: `Ui.popover`."

## Examples

Home: To-Do (`examples/todos`). Each task gains a details popover, opened from an info button at the row's trailing edge, as Reminders has. It holds the task's notes in a text area.

What a reader learns from the new code: that the app owns whether a popover is open. The comment on `on_dismiss` says that a click outside is a request, and shows the one line that grants it.

To-Do's README gains no section: the walkthrough is the how-to in the manual.

## Open questions

- Should a click outside close the popover at once, with the app told afterwards? I recommend the controlled form above. It keeps the engine's `open` true to what is on screen, as every control here puts the engine's value back before it dispatches, and it lets an app keep a popover open over unsaved input.
- Should a popover be detachable into its own window? I recommend no. AppKit supports it through `detachableWindow(for:)`, and a second window belongs with the window work in "Add Ui.window to set a window's title, size limits and starting placement".

## References

- `roc-native-windows/platform/Ui.roc:923-952`; `roc-native-windows/docs/ui.adoc`, "Flyouts and tooltips"; `roc-native-windows/models/scene_overlay.qnt`
- https://developer.apple.com/documentation/appkit/nspopover
- https://developer.apple.com/documentation/appkit/nspopover/behavior-swift.enum
- https://developer.apple.com/documentation/appkit/nspopoverdelegate/popovershouldclose(_:)
- https://developer.apple.com/documentation/appkit/nsviewcontroller
