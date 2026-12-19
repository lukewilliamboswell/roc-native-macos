---
title: Keep Tab order in step with the tree and keep focus when a control goes
area: accessibility
kind: feature
size: M
depends_on: [Check host state machines with Quint models in the gate, Unit-test the Swift host in the check gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [host/Focus.swift (new), host/App.swift, host/Host.swift, host/Views.swift, host/Lists.swift, host/Files.swift, host/Spec.swift, host/Script.swift, models/key_focus.qnt (new), cli/Spec.roc, scripts/src/Spec.roc, tests/star/spec, tests/apps/builders, docs/specs.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/examples.adoc, docs/accessibility.adoc, docs/contributing.adoc, examples/todos, examples/starter, host/tests/KeyFocusModelTests.swift (new), cli/Bundle.roc]
---

This fixes defects in today's host, read from code and not yet seen on a Mac. A keyboard user can Tab through an app's controls in the order they are laid out, however the tree has changed since launch, and focus stays somewhere useful when the focused control is removed. Today the host does nothing about either. No file in `host/` sets `autorecalculatesKeyViewLoop`, calls `recalculateKeyViewLoop()` or sets `initialFirstResponder` or `nextKeyView`, while every turn adds and removes views (`host/Views.swift:991-1041`, `host/Lists.swift:257-281`). Removing a subtree drops its views with no thought for the first responder (`host/Host.swift:507-521`). And no spec can see focus: a driven run never takes it (`host/App.swift:43-46`), and `press` delivers a key as if nothing had it (`host/Script.swift:43-44`).

## What is wrong

- AppKit builds a window's key view loop once, when the window first needs one, from the views it then holds. Apple's documentation says a window recalculates it for added views only when `autorecalculatesKeyViewLoop` is true or the app calls `recalculateKeyViewLoop()`. The host does neither, so a control mounted later (a page of `Ui.tabs`, a row, anything under `Engine.when`) may be skipped by Tab or visited out of order.
- When the focused control is removed, as the Remove button of a to-do row is by its own press (`examples/todos/src/main.roc:172`), AppKit leaves the window as first responder. The next Tab starts again from the top of the window.
- The engine's `Focus` request reaches the host as `REF` op 1, 3 or 5, and the host calls `window.makeFirstResponder(view)` with the node's view (`host/Host.swift:380-387`). For a text area that view is the scroll view around the text (`host/Views.swift:221-232`), and for a list the scroll view around the table (`host/Lists.swift:84`), neither of which takes focus. Op 2, blur, is read and dropped.
- The open and save panels are sheets on the window (`host/Files.swift:387`, `428`). A turn can remove the control that had focus while one is up, and the host notes no fallback for that case either.

## Proposed API

No Roc API. Three forms in the spec grammar, and one changed step:

```scheme
(focus (text-field))                  ; make it first responder
(expect-focused (text-field))         ; the first responder is this control
(expect-tab-order                     ; the controls Tab visits, in order
  (text-field) (button "Add") (checkbox "Buy milk") (button "Remove"))
(press "ArrowRight")                  ; now delivered to the focused control
```

`focus` calls `window.makeFirstResponder`, which works in a window that is not key, so a driven run still never takes the user's keyboard. `press` then targets the focused node, and sets `inText` when it is a text view, where today it always passes no target (`host/Script.swift:43`).

`expect-tab-order` reports the loop itself: the host walks `nextKeyView` from the content view and lists the nodes whose view accepts first responder and is enabled and shown. It does not use `nextValidKeyView`, because that depends on the user's Keyboard navigation setting (`NSApplication.isFullKeyboardAccessEnabled`), and a spec must read the same on every Mac. The order is the one a user with the setting on gets; with it off, AppKit visits the text fields and lists among them. If a control's `acceptsFirstResponder` turns out to follow the setting too, the host lists by the control's class instead.

## Host work

A new `host/Focus.swift` holds the one rule for where focus is, so the rest of the host asks it and never calls `makeFirstResponder` itself. The rule is a type, `KeyFocus`, whose methods carry the names of the model's actions below. It reaches the window through a small protocol, so a test can construct it and step it on one thread with no window.

- `window.autorecalculatesKeyViewLoop = true` when the window is made (`host/App.swift:23-27`), and `recalculateKeyViewLoop()` at the end of `sync()` (`host/Views.swift:883`) when the batch changed structure, so removals and moves are covered too. The loop AppKit computes follows the geometric order of the views, which for a stack layout is reading order.
- Before a batch removes the view that is first responder, or a view containing it, `forget` (`host/Host.swift:507`) notes the next key view outside the removed subtree. After the batch's `sync()`, `apply` makes it first responder; with none, the window.
- The same rule covers a sheet. When a panel ends and the view that had focus is gone, focus goes to the noted fallback.
- A node resolves to the view that takes focus: the `NSTextView` of a text area, the `NSTableView` of a list, the control otherwise. `REF` focus uses it, and op 2 calls `makeFirstResponder(nil)`.
- A list row's controls join the loop when the table makes the row's views, which is AppKit's own behaviour for a view-based table. The audit checks it.

Everything runs on the main thread, in or after `apply`. The host never moves focus for any other reason: an engine update to a control's value leaves the first responder alone, as it does today (`host/Views.swift:437-438` writes a field only when the text differs).

No new catalog symbols are expected; the calls are Objective-C messages on classes already linked. The build's audit confirms it.

## Modelling

Quint: `models/key_focus.qnt`, under "Check host state machines with Quint models in the gate". It models focus against a tree that changes under it, and it is replay only: every transition is on the main thread. The panel's completion handler, the engine's batch and the user's Tab all run there, so the host records nothing for it in a capture.

- Bounds are constants of `module key_focus_rules`: four views, two parents and one sheet in simulation.
- State: `mounted`, the focusable views in layout order, each with its parent chain and whether it is enabled; `loop`, the key view loop AppKit holds, which may be stale; `responder`, a view or `Window`; `fallback`, the view noted by `forget`; `sheet`, `NoSheet` or `Sheet(opener)`; `pendingRefs`, the turn's focus requests.
- Actions, with `KeyFocus`'s method names: `mount(view, parent)`, `forget(subtree)`, `sync` (recalculates `loop`, then restores focus from `fallback`), `setEnabled(view, on)`, `applyAttr(view)` for a value update, `tab`, `backTab`, `refFocus(view)`, `refBlur`, `beginSheet`, `endSheet`, and `removeRow(row)`, which is `forget` of a row's subtree with the rows below moving up. `step` calls each one directly inside `any { … }`, with every `nondet` named as the parameter it fills.
- Invariants, each a named `val` joined in `allInvariants`:
  - `invResponderMounted`: after `sync`, `responder` is `Window` or a mounted, enabled view.
  - `invLoopMatchesTree`: after `sync`, `loop` is exactly the mounted focusable views in layout order.
  - `invNoFocusTheft`: `applyAttr` and `mount` never change `responder`.
  - `invFallbackIsNext`: when the responder's subtree is forgotten, the responder after `sync` is the first view after that subtree in the old loop, or `Window` when no view is left.
  - `invSheetReturns`: after `endSheet`, `responder` is the opener when it is still mounted, else the fallback.
  - `invRefAfterLayout`: a `refFocus` on a view mounted in the same batch takes effect.
- Witness runs to keep: `removeFocusedRowTest` (focus moves to the row that takes its place), `removeLastRowTest` (focus goes to the list's next neighbour), `switchTabsTest` (a page mounted after launch is in the loop), `openerRemovedUnderSheetTest`, `focusMountedSameTurnTest`, `forgetWholeTreeTest` (a reload leaves `Window`).
- Host test: `host/tests/KeyFocusModelTests.swift`. It replays the traces the model generates against `KeyFocus`, calling the method each step names and comparing `responder`, `loop` and `fallback` with the trace; it restates the six witnesses as cases of the same names; and it runs a seeded walk over sixty views, a size the simulation's constants do not reach.

`KeyFocus` stands apart from AppKit, so the replay cannot show that AppKit's own key loop agrees with it. The specs under Tests cover that, on a real window.

"Present a sheet on a window with Ui.sheet" and "Open several windows over one store with Ui.windows" extend this model: a sheet with a key loop of its own, and one loop for each window.

roc-star: `tests/star/spec/correctness.roc` gains a target `focus-forms`. `focus`, `expect-focused` and `expect-tab-order` with generated locator lists print and parse back to themselves, and an `expect-tab-order` with no locator is refused with a position inside the form. `tests/star/spec/perf.roc` gains a workload that judges a tab order of `n` controls, `n` from 16 to 1,024, with `max_growth: Linear`.

## Tests

A spec sets focus without taking the real keyboard: the driven window is never key, and `focus` sets its first responder directly.

- To-Do (`examples/todos`): focus a row's Remove button, press Space, and expect focus on the next row's first control; remove the last row and expect focus on the control after the list.
- Music (`examples/starter`): record `expect-tab-order`, switch the panel from Queue to EQ, and expect the EQ's sliders in the order.
- `tests/apps/builders`: a text area and a list row each take `focus` and pass `expect-focused`.
- The file panel is not opened in a spec (`host/Files.swift:380-383`), so focus after a sheet is covered by the host test, and by hand in the release walkthrough.
- `cli/Spec.roc` parses and lowers the three forms, with `expect`s, and is copied to `scripts/src/Spec.roc`.

## Documentation

- `docs/specs.adoc`, reference. "Steps": `focus`, and `press` now going to the focused control. "Expectations": `expect-focused` and `expect-tab-order`, with the note that the order is the one Keyboard navigation gives.
- `docs/architecture-views.adoc`, explanation. "Keys" gains the key view loop, the fallback when a focused view goes, and `REF` ops 1, 2, 3 and 5, with a Mermaid state diagram of where focus is: on a view, on the window, or held for a sheet, and the transitions `forget`, `sync` and `endSheet` between them.
- `docs/accessibility.adoc`, how-to: "Make every action work from the keyboard" gains the walkthrough of To-Do without the pointer (add a to-do, complete it, remove it, carry on down the list), each step one the `keyboard` spec performs.
- `docs/contributing.adoc`, how-to: "Accessibility by hand" gains three steps: Tab through each app with Keyboard navigation on; remove a focused row; cancel a file panel. `docs/conventions.adoc`, reference: rules 3 and 4 of "What a builder must meet" name `expect-tab-order` and `expect-focused` as their checks.
- `docs/examples.adoc`: To-Do's row lists its keys.
- An author is told that Tab order is layout order and cannot be set, and that focus moves to the next control when the focused one is removed.
- Release notes: "Tab order follows the layout after the tree changes, and focus moves to the next control when the focused one is removed. Specs gain `focus`, `expect-focused` and `expect-tab-order`, and `press` goes to the focused control."

## Examples

Two apps show this, and no new one is needed.

- To-Do (`examples/todos`) becomes usable from the keyboard: a user can Tab to a row, remove it with Space and carry on down the list, where by the code each removal sends focus back to the top of the window. The app's code does not change for this; its `keyboard` spec is what a reader learns from, and its comments say why each step is a `focus` or a `press` and never a `click`.
- Music (`examples/starter`): the panels shown by its segmented control (`examples/starter/src/Player.roc:49-50`) are mounted after launch, so their controls are the ones a stale loop would skip. Its `keyboard` spec plays a track and changes an EQ band by keys alone. Music is what `macos.roc init` writes, so the spec ships to every new project and `cli/Bundle.roc` is regenerated.

The walkthrough of To-Do from the keyboard is in the manual (`docs/accessibility.adoc`), and neither README gains a section.

## Open questions

- Where should focus go when the focused control is removed: the next key view, or the previous one? I recommend the next, which for a removed row is the row that takes its place.
- Should a spec be able to press Tab itself? I recommend not yet. A real Tab follows the user's Keyboard navigation setting, which the host can only override through an undocumented default (`AppleKeyboardUIMode`).

## References

- `roc-native-windows/models/window_ownership.qnt` (focus restored when a modal ends), `roc-native-windows/wip/30-accessibility-verification.md` (focus return and the "no focus theft" checks), `roc-native-windows/docs/accessibility.adoc` (Tier 2 of the probe).
- https://developer.apple.com/documentation/appkit/nswindow/recalculatekeyviewloop()
- https://developer.apple.com/documentation/appkit/nswindow/autorecalculateskeyviewloop
- https://developer.apple.com/documentation/appkit/nsview/canbecomekeyview
- https://developer.apple.com/documentation/appkit/nsapplication/isfullkeyboardaccessenabled
- https://developer.apple.com/documentation/appkit/nswindow/makefirstresponder(_:)
