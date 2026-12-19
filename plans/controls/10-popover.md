---
title: Add Ui.popover to show content in an NSPopover beside an element
area: controls
kind: feature
size: L
depends_on: ["Add Ui.empty for a branch that shows nothing", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/elements/Popover.swift (new), host/window/WindowHost.swift, host/window/Views.swift, host/window/Hover.swift, host/window/Keys.swift, host/app/Host.swift, host/app/App.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, models/popover.qnt (new), host/tests/PopoverModelTests.swift (new), cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/specs.adoc, docs/search-config.tsv, examples/todos, tests/apps/builders]
---

An author can show a small panel of content beside the element that opened it, the way Reminders shows an item's details from its info button. The app holds whether it is open, and hears when the user dismisses it by clicking elsewhere or pressing Escape. Today the host has no way to show content outside a window's view tree: no host file uses `NSPopover`, and `NSPopover` and `NSViewController` are not in `host/interfaces.json`.

## Proposed API

```roc
## The edge of its anchor a popover prefers. AppKit moves it to another
## edge when there is no room.
PopoverEdge : [Above, Below, Leading, Trailing]

## Whether a popover is shown beside its anchor.
PopoverPresentation : [Presented, Dismissed]

## A popover's state, accessible name, and content builder.
PopoverProps(ctx) := {
	presentation : Signal(ctx, PopoverPresentation),
	on_dismiss : HandlerOf(ctx, {}),
	label : Signal(ctx, Str),
	content : () -> Elem(ctx),
	edge : PopoverEdge ?? Below,
}

## `anchor`, with a popover that shows `content()` beside it while
## `presentation` is `Presented`. The popover stays open until
## `presentation` becomes `Dismissed`: `on_dismiss` runs when the user
## clicks outside it or presses Escape, and the app decides.
popover : PopoverProps(ctx), Elem(ctx) -> Elem(ctx)
```

```roc
Ui.popover(
	{
		presentation: cells.details.signal().map(|shown| if (shown == Shown(id)) Presented else Dismissed),
		on_dismiss: Engine.handle(|_| [cells.details.set(Hidden)]),
		label: "Details",
		content: || details_form(todo),
	},
	Ui.button("Details", { on_press: Engine.handle(|_| [cells.details.set(Shown(id))]), icon: Symbol("info.circle"), title_display: Hidden, bezel: Borderless }),
)
```

Windows has `Ui.flyout` (`roc-native-windows/platform/Ui.roc:923-952`). Three things differ: the name matches AppKit (`popover`), the anchor is the wrapped element (`Elem(ctx)`, like `Ui.hover`), and `presentation` uses `PopoverPresentation : [Presented, Dismissed]` (matching `Ui.alert` and `Ui.sheet`) with `on_dismiss : HandlerOf(ctx, {})` rather than a `Bool` signal/handler. `content` is `() -> Elem(ctx)` (zero-arg thunk, never `{}`), so closed popovers build no views.

## Host work

All host work runs `@MainActor` on the main thread (`host/elements/Popover.swift`, `host/window/`, `host/app/`, `host/driver/`).

`ui-popover` has no view of its own. Its first element child is the anchor, whose view stands in its place via `shownNode` (`host/window/Hover.swift`), `makeView` (`host/window/Views.swift`), and `Dump.swift`. Its second element child is the content, mounted by `Ui.roc` with `Engine.when(props.presentation.map(|p| p == Presented), props.content, || Ui.empty())`. Its attributes are `presentation` (`"presented"` or `"dismissed"`, rejecting any other word with `fatal`), `edge` (`"above"`, `"below"`, `"leading"`, or `"trailing"`), and `label` (setting `accessibilityLabel` on the popover's content container); its event is `dismiss` (empty payload mapped to `{}` in `Ui.roc`).

`host/elements/Popover.swift` defines a per-node popover controller (`PopoverHost`) wrapping `NSPopover` (`behavior = .transient`, `animates = false` under `ROC_SPEC` or Reduce Motion) and a plain `NSViewController` holding the content's `shownView` (recursively via `shownNode` so wrapped content such as `Ui.tooltip` or `Ui.hover` works inside a popover).

- Batching and `WindowHost` ownership: `presentation`, `anchor`, and `content` can arrive in any order during a batch. `PopoverHost` reconciles after `WindowHost.sync()` (`host/window/WindowHost.swift`), so the anchor already has its final frame and window attachment. Never call `NSPopover.show(relativeTo:of:preferredEdge:)` unless `presentation == .presented`, `contentView != nil`, `anchorView.window != nil`, `!anchorView.bounds.isEmpty`, and `!driven` (`Settings.current` / `Host.driven`). Calling `show` when `anchorView.window == nil` throws an Objective-C exception in AppKit.
- Controlled dismissal (`NSPopoverDelegate`): `popoverShouldClose(_:)` returns `false` and dispatches `dismiss` (which queues through `TurnQueue` if a batch is applying and drops silently if the node is dead). When `presentation` becomes `"dismissed"`, the host closes the `NSPopover` directly (`delegate = nil`, `close()`, `delegate = self`) without dispatching `dismiss`.
- Detachment, target removal, reload, and window close: removing `ui-popover` (`Host.forget`), unmounting or swapping the anchor out of its `WindowHost` (`anchorView.window == nil` on `sync()`), `WindowHost` close, `AppDelegate.reload()`, or `Host.stop()` immediately closes the `NSPopover` (`delegate = nil`, `close()`), removes any hover tracking area, and releases the view controller without dispatching `dismiss`.
- Layout, hover, and keys: the content sits outside the window's `document`, so `WindowHost.sync()` measures the content's fitting size (bounded to `windowHost.windowRoom()`) and updates `popover.contentSize`. The popover's view controller installs a tracking area forwarding pointer moves/exits to `windowHost.hover(...)` (`host/window/Hover.swift`). Key routing (`host/window/Keys.swift`) maps `popover.contentViewController?.view.window` back to the owning `WindowHost` so `Ui.shortcut` and form submission work while the popover is key.
- Driven runs (`ROC_SPEC`): never call `NSPopover.show` in a driven run (so a spec never steals focus). Keep the content view in an unattached holder at its fitting size so locators, steps, and dumps inspect it normally.

Catalog (`host/interfaces.json`): add `_OBJC_CLASS_$_NSPopover` and `_OBJC_CLASS_$_NSViewController` in AppKit (`/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit`) with Apple developer documentation as evidence.

## Modelling

Quint: `models/popover.qnt` (`module popover_rules` with `const` bounds imported by `module popover`, `step = any { nondet ... }` without `lastAction`, and `allInvariants`) models one popover node between the engine, AppKit, `WindowHost`, and the user (replay only: every transition runs on `@MainActor`).

- State: `presentationAttr` (`Presented` / `Dismissed`), `showing`, `anchorMounted`, `anchorInWindow`, `contentMounted`, `alive`, `dismissDispatched`, `awaitingAnswer`, `driven`.
- Actions, named as the host's: `applyPresentation`, `mountContent`, `unmountContent`, `mountAnchor`, `unmountAnchor`, `detachAnchorFromWindow`, `batchEnds`, `popoverShouldClose`, `engineCloses`, `engineIgnores`, `removeNode`, `reload`, `closeWindow`.
- Invariants:
  - `invShowingFollowsPresentation`: when settled after `batchEnds`, `showing` is true iff `alive && presentationAttr == Presented && anchorMounted && anchorInWindow && contentMounted && !driven`.
  - `invOneDismissPerRequest`: a user dismissal dispatches at most one `dismiss` while awaiting an answer; host-driven closes (`presentationAttr == Dismissed`, detachment, `removeNode`, `reload`, `closeWindow`) dispatch zero `dismiss` events.
  - `invNothingAfterRemoval`: after `removeNode`, `reload`, or `closeWindow`, `!showing` and no `dismiss` is dispatched.
  - `invContentHasOneParent`: mounted content sits in the popover's holder and never inside the window tree.
- Witness runs: `openDismissCloseTest`, `ignoredDismissStaysOpenTest`, `openBeforeContentTest`, `anchorRemovedWhileOpenTest`, `anchorDetachedWhileOpenTest`, `reloadWhileOpenTest`, `drivenNeverShowsTest`.

`host/tests/PopoverModelTests.swift` drives `PopoverHost` (`host/elements/Popover.swift`) behind a `PopoverPresenting` protocol seam that records `show` and `close`, replaying generated Quint traces, all 7 witness runs, and a seeded walk, plus a real `NSPopover` off-screen window smoke test verifying detachment and `reload()` cleanup under plain, ASan, and TSan `host-tests`.

roc-star: none. `Ui.roc` adds closed `PopoverPresentation` (`"presented" | "dismissed"`) and `PopoverEdge` (`"above" | "below" | "leading" | "trailing"`) encoders covered by `expect`s.

## Tests

Spec grammar, in `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`):

- `(popover "Details")` locates an open popover by `label` (plus `(popover)` and `(popover K)`), usable in `within`, `expect-visible`, and `expect-absent`.
- `(dismiss (popover "Details"))` invokes the host's `popoverShouldClose` path and dispatches `dismiss`.
- Dumps (`host/driver/Dump.swift`) print `(popover :presentation presented (button "Details") (vstack …))`, anchor first.
- Specs: To-Do opens a task's details popover, fills notes via `(within (popover "Details") (text-area))`, dismisses it, and asserts it closes with notes preserved; a second To-Do spec opens a popover, deletes its task while open, and asserts the popover closes cleanly without errors. `tests/apps/builders` covers all four edges and an app refusing `on_dismiss`.
- Release walkthrough (`docs/releasing.adoc`, "Checks by hand"): add a manual check for real `NSPopover` visual placement and dismissal (since driven specs never call `NSPopover.show`).

## Documentation

- `docs/ui.adoc`, "Builders", "Props", and "Events" (reference): `popover`, `PopoverProps`, `PopoverPresentation`, and `PopoverEdge`. State that the app owns `presentation`, `on_dismiss` is a request the app may refuse, content is disposed on close, AppKit may flip edges when constrained, focus moves into and out of the popover, and VoiceOver announcements.
- `docs/windows.adoc`: add "Show details in a popover" (how-to, against To-Do with `// spec:` and `include::`): hold `presentation` in a cell, open on button press, close on `on_dismiss`, and refuse dismissal while input is unsaved.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" and new section "Popovers" (explanation, with Mermaid state diagram): `ui-popover`, `presentation`, `dismiss`, second view tree under `WindowHost`, anchor/detachment guards, and why driven runs hold content off-window.
- `docs/conventions.adoc`, "The models" (reference): add `models/popover.qnt` (replay only).
- `docs/specs.adoc`, "Locators", "Steps", and "Dumps" (reference): `(popover ...)`, `dismiss`, and the `(popover :presentation ...)` dump format.
- `docs/search-config.tsv`: add `term` rows for `Ui.popover`, `Ui.PopoverPresentation`, and `Ui.PopoverEdge`.
- Release notes: "New: `Ui.popover`."

## Examples

Home: To-Do (`examples/todos`), adding an info button at the trailing edge of each task row that opens a details popover holding the task's notes in a `text_area`. No README changes.

## Decisions

- **Controlled dismissal via `popoverShouldClose`**: Refuse AppKit's automatic close in `popoverShouldClose(_:)` and dispatch `on_dismiss` instead of closing immediately and notifying afterward. That keeps screen state aligned with the engine's `presentation` signal and lets an app guard unsaved input.
- **Non-detachable popovers**: Leave `detachableWindow(for:)` unimplemented; multi-window promotion belongs with `Ui.window` / `Ui.windows`.

## Acceptance Criteria

- [ ] `platform/Ui.roc` exports `PopoverEdge`, `PopoverPresentation`, `PopoverProps`, and `popover` with `##` doc comments and `##`-documented `expect`s for `PopoverEdge` and `PopoverPresentation` wire words.
- [ ] `host/elements/Popover.swift`, `host/window/WindowHost.swift`, `host/window/Hover.swift`, `host/window/Keys.swift`, and `host/app/Host.swift` implement `ui-popover` under `@MainActor`, rejecting unknown `presentation` words via `fatal`, deferring `show` until `sync()` confirms non-empty `anchorView.window != nil`, handling `popoverShouldClose` cleanly, and closing silently without `dismiss` on `removeNode`, anchor detachment, `WindowHost` close, and `reload()`.
- [ ] `host/interfaces.json` adds `_OBJC_CLASS_$_NSPopover` and `_OBJC_CLASS_$_NSViewController` with AppKit Apple documentation evidence.
- [ ] `models/popover.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 7 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/PopoverModelTests.swift` passes under plain, ASan, and TSan `host-tests`.
- [ ] `cli/Spec.roc` (byte-identical copy in `scripts/src/Spec.roc`), `host/driver/Dump.swift`, and `host/driver/Spec.swift` support `(popover ...)`, `dismiss`, and `(popover :presentation ...)` dumps; To-Do and `tests/apps/builders` specs pass.
- [ ] `docs/{ui,windows,architecture-views,conventions,specs,releasing}.adoc` and `docs/search-config.tsv` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/platform/Ui.roc:923-952`; `roc-native-windows/docs/ui.adoc`, "Flyouts and tooltips"; `roc-native-windows/models/scene_overlay.qnt`
- https://developer.apple.com/documentation/appkit/nspopover
- https://developer.apple.com/documentation/appkit/nspopover/behavior-swift.enum
- https://developer.apple.com/documentation/appkit/nspopoverdelegate/popovershouldclose(_:)
- https://developer.apple.com/documentation/appkit/nsviewcontroller
