---
title: Keep Tab order in step with the tree and keep focus when a control goes
area: accessibility
kind: feature
size: M
depends_on: [Check host state machines with Quint models in the gate, Unit-test the Swift host in the check gate, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [host/core/KeyFocus.swift (new), host/window/Focus.swift (new), host/app/App.swift, host/app/Host.swift, host/window/WindowHost.swift, host/window/Views.swift, host/elements/Lists.swift, host/effects/Files.swift, host/driver/Spec.swift, host/driver/Script.swift, models/key_focus.qnt (new), cli/Spec.roc, scripts/src/Spec.roc, tests/star/spec, tests/apps/builders, docs/specs.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/examples.adoc, docs/accessibility.adoc, docs/releasing.adoc, examples/todos, examples/starter, host/tests/KeyFocusModelTests.swift (new), cli/Bundle.roc]
---

This fixes defects in today's host, read from code and not yet seen on a Mac. A keyboard user can Tab through an app's controls in layout order regardless of how the tree changed since launch, and focus moves to the next control when the focused one is removed, hidden, or disabled. Today the host does neither. No file in `host/` sets `autorecalculatesKeyViewLoop`, calls `recalculateKeyViewLoop()`, or sets `initialFirstResponder` or `nextKeyView`, while every turn adds and removes views (`host/window/Views.swift`, `host/elements/Lists.swift`). Removing a subtree drops its views with no thought for the first responder (`Host.forget` in `host/app/Host.swift`). And no spec can see focus: a driven run never takes it (`host/app/App.swift`), and `press` delivers a key as if nothing had it (`host/driver/Script.swift`).

## What is wrong

- AppKit builds a window's key view loop once, when the window first needs one, from the views it then holds. A window recalculates it for added views only when `autorecalculatesKeyViewLoop` is true or the app calls `recalculateKeyViewLoop()`. The host does neither, so a control mounted later (a page of `Ui.tabs`, a row, anything under `Engine.when`, or a pane of `Ui.split`) may be skipped by Tab or visited out of order.
- When the focused control is removed, hidden, or inside a collapsed split pane or scrolled-out table row (such as the Remove button of a to-do row pressed by Space in `examples/todos`), AppKit leaves the window as first responder. The next Tab restarts from the top of the window.
- The engine's `Focus` request reaches the host as `REF` op 1, 3 or 5, and the host calls `window.makeFirstResponder(view)` with the node's view (`host/app/Host.swift`). For a text area that view is the `NSScrollView` around the `NSTextView`, and for a list the `NSScrollView` around the `NSTableView`, neither of which takes focus. Op 2 (blur) is read and dropped.
- The open and save panels are sheets on a `WindowHost` (`host/effects/Files.swift`). A turn can remove or disable the opener while a sheet is up, and the host notes no fallback for that case either.

## Proposed API

Three forms in the spec grammar (`cli/Spec.roc`, copied byte-identically to `scripts/src/Spec.roc`), and one changed step:

```scheme
(focus (text-field "New to-do"))       ; make it first responder
(expect-focused (text-field "New to-do"))
(expect-tab-order                     ; the controls Tab visits, in order
  (text-field "New to-do") (button "Add") (checkbox "Buy milk") (button "Remove"))
(press "ArrowRight")                  ; now delivered to the focused control
```

```roc
## Spec steps and expectations added to `cli/Spec.roc`.
Step : [
	# … existing steps …
	Focus(Locator),
]

Expectation : [
	# … existing expectations …
	ExpectFocused(Locator),
	ExpectTabOrder(List(Locator)),
]

parse_focus_step : List(Sx), Pos -> Try(Step, Spec.Problem)
parse_tab_order : List(Sx), Pos -> Try(Expectation, Spec.Problem)
```

`focus` calls `window.makeFirstResponder`, which works in a window that is not key, so a driven run still never takes the user's real keyboard. `press` then targets the focused node, and sets `inText` when it is an `NSTextView` (including a field editor), where today it always passes no target (`host/driver/Script.swift`).

`expect-tab-order` reports the loop itself: the host starts `nextKeyView` traversal at `window.initialFirstResponder ?? window.contentView?.nextKeyView` (falling back to the first focusable control in depth-first view order if neither is set, so `NSSplitViewController` and `recalculateKeyViewLoop()` loops that do not keep `contentView` in the ring are never missed), tracks visited `ObjectIdentifier`s in a `Set` to terminate on cycles, and lists the mounted, visible, enabled control views (`NSTextField` editable, `NSTextView` editable, `NSTableView`, `NSButton`, `NSSlider`, `NSPopUpButton`, `NSSegmentedControl`, etc.) in traversal order. It does not call `nextValidKeyView`, because AppKit filters `nextValidKeyView` by the user's macOS Keyboard navigation setting (`NSApplication.isFullKeyboardAccessEnabled`), and a spec must produce the same result on every Mac. When `focus` moves to a control inside a `ScrollBox`, `ListBox`, or `NSSplitView`, the host calls `scrollToVisible(_:)` so the focused view is in sight.

## Host work

The pure focus state machine lives in `host/core/KeyFocus.swift` (Foundation-only, no AppKit imports, checked by `Build.core_import_check`) behind a small `FocusWindow` protocol so `KeyFocusModelTests` can step it deterministically without an `NSWindow`. AppKit integration lives in `host/window/Focus.swift` on `WindowHost`, and the rest of the host calls `WindowHost.focus` rather than calling `makeFirstResponder` directly:

- `window.autorecalculatesKeyViewLoop = true` when a `WindowHost` creates its `NSWindow` (`host/app/App.swift` / `host/window/WindowHost.swift`), and `window.recalculateKeyViewLoop()` runs at the end of `WindowHost.sync()` when structure, visibility, or `enabled` state changed (`loopDirty = true`).
- Before a batch removes a subtree (`forget`), hides/collapses a view (e.g. `Ui.split` collapse or `ListBox` recycling a focused row view), or disables the current first responder, `KeyFocus` records the next focusable key view outside the affected subtree as `fallback` (or the next visible row / control after a list when a row goes). After `sync()` updates `loop`, if the previous responder is no longer mounted, visible, or `canBecomeKeyView`, `KeyFocus` makes `fallback` first responder (or `window` if none remains).
- The same rule covers sheets and open/save panels on `WindowHost`: `beginSheet` records the opener; `endSheet` restores the opener if still mounted, visible, and enabled, else `fallback` (never pulling focus away while a sheet is still presented).
- A node resolves to the view that actually takes focus: the `NSTextView` of `ui-text-area`, the `NSTableView` of `ui-list`, the control otherwise (excluding `NSScrollView` wrappers and `NSStackView` containers). `REF` op 1/5 focuses that view; op 2 calls `makeFirstResponder(nil)`.
- A list row's controls join the loop when `ListBox` realizes the row's views (`host/elements/Lists.swift`), checked on a real Mac in the VoiceOver audit.

Everything runs synchronously on `@MainActor`, in or after `apply`. The host never steals focus on its own: an engine update to a control's value leaves the first responder alone.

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
- The file panel is not opened in a spec (`host/effects/Files.swift`), so focus after a sheet is covered by the host test, and by hand in the release walkthrough.
- `cli/Spec.roc` parses and lowers the three forms (`parse_focus_step`, `parse_tab_order`), with `##`-documented `expect`s (including negative `expect`s for `(expect-tab-order)` with zero locators), and is copied byte-identically to `scripts/src/Spec.roc`.
- `tests/apps/builders` verifies `focus` inside `Ui.scroll`, `Ui.split`, and `ListBox` rows, `expect-focused`, disabled/hidden responder fallback, and `expect-tab-order` (including after `recalculateKeyViewLoop()` and inside `Ui.split` / `NSSplitViewController` where `contentView` is not in the key view ring).

## Documentation

- `docs/specs.adoc`, reference. "Steps": `focus`, and `press` now going to the focused control. "Expectations": `expect-focused` and `expect-tab-order`, with the note that the order is the one Keyboard navigation gives.
- `docs/architecture-views.adoc`, explanation. "Keys" gains the key view loop, the fallback when a focused view goes, and `REF` ops 1, 2, 3 and 5, with a Mermaid state diagram of where focus is: on a view, on the window, or held for a sheet, and the transitions `forget`, `sync` and `endSheet` between them.
- `docs/accessibility.adoc`, how-to: "Make every action work from the keyboard" gains the walkthrough of To-Do without the pointer (add a to-do, complete it, remove it, carry on down the list), each step one the `keyboard` spec performs.
- `docs/releasing.adoc`, "Checks by hand" > `[#accessibility-by-hand]`: add three steps: Tab through each app with Keyboard navigation on; remove a focused row; cancel a file panel. `docs/conventions.adoc`, reference: rules 3 and 4 of "What a builder must meet" name `expect-tab-order` and `expect-focused` as their checks, and "The models" table adds `models/key_focus.qnt`.
- `docs/examples.adoc`: To-Do's row lists its keys.
- An author is told that Tab order is layout order and cannot be set, and that focus moves to the next control when the focused one is removed.
- Release notes: "Tab order follows the layout after the tree changes, and focus moves to the next control when the focused one is removed. Specs gain `focus`, `expect-focused` and `expect-tab-order`, and `press` goes to the focused control."

## Examples

Two apps show this, and no new one is needed.

- To-Do (`examples/todos`) becomes usable from the keyboard: a user can Tab to a row, remove it with Space and carry on down the list, where by the code each removal sends focus back to the top of the window. The app's code does not change for this; its `keyboard` spec is what a reader learns from, and its comments say why each step is a `focus` or a `press` and never a `click`.
- Music (`examples/starter`): the panels shown by its segmented control (`examples/starter/src/Player.roc:49-50`) are mounted after launch, so their controls are the ones a stale loop would skip. Its `keyboard` spec plays a track and changes an EQ band by keys alone. Music is what `macos.roc init` writes, so the spec ships to every new project and `cli/Bundle.roc` is regenerated.

The walkthrough of To-Do from the keyboard is in the manual (`docs/accessibility.adoc`), and neither README gains a section.

## Decisions

- **Advance focus to the next key view when the focused control goes**: When a row or button is removed (or disabled/hidden), moving focus forward to the next key view lands naturally on the replacement row's first control rather than jumping backward or resetting to the window.
- **Anchor `expect-tab-order` at `initialFirstResponder ?? contentView?.nextKeyView`**: `recalculateKeyViewLoop()` and `NSSplitViewController` connect focusable controls into a ring without necessarily linking `window.contentView` into it, so starting at `window.initialFirstResponder ?? window.contentView?.nextKeyView` (with a depth-first first-focusable fallback) captures the full loop reliably.
- **Defer raw Tab keystroke simulation in specs**: A real Tab event reads macOS's `AppleKeyboardUIMode` user default; `focus` + `expect-tab-order` verify the window's key view loop deterministically across every Mac.

## Acceptance Criteria

- [ ] `host/core/KeyFocus.swift` (Foundation-only, passing `Build.core_import_check`) and `host/window/Focus.swift` enable `autorecalculatesKeyViewLoop`, call `recalculateKeyViewLoop()` on structural/visibility/`enabled` changes, resolve focusable inner views (`NSTextView`, `NSTableView`), scroll focused views inside `ScrollBox`/`ListBox`/`NSSplitView` into sight, and restore `fallback` or `sheet` opener when a focused subtree is removed, disabled, hidden, or scrolled out.
- [ ] `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`) and `host/driver/{Spec,Script}.swift` support `focus`, `expect-focused`, and `expect-tab-order` (starting traversal at `window.initialFirstResponder ?? window.contentView?.nextKeyView` with depth-first first-focusable fallback, cycle-safe, independent of `isFullKeyboardAccessEnabled`) and route `press` to the focused control.
- [ ] `models/key_focus.qnt` passes `quint test` and `quint run --mbt` (all six invariants and six witnesses), and `host/tests/KeyFocusModelTests.swift` replays generated traces and a 60-view walk cleanly in plain, ASan, and TSan runs.
- [ ] `tests/star/spec/correctness.roc` (`focus-forms`) and `tests/star/spec/perf.roc` (`Linear` up to 1,024 controls) pass via `macos.roc star`.
- [ ] `examples/todos`, `examples/starter` (with `cli/Bundle.roc` regenerated), `tests/apps/builders`, `docs/{specs,architecture-views,conventions,examples,accessibility,releasing}.adoc`, and `blueprint run check` pass.

## References

- `roc-native-windows/models/window_ownership.qnt` (focus restored when a modal ends), `roc-native-windows/wip/30-accessibility-verification.md` (focus return and the "no focus theft" checks), `roc-native-windows/docs/accessibility.adoc` (Tier 2 of the probe).
- https://developer.apple.com/documentation/appkit/nswindow/recalculatekeyviewloop()
- https://developer.apple.com/documentation/appkit/nswindow/autorecalculateskeyviewloop
- https://developer.apple.com/documentation/appkit/nsview/canbecomekeyview
- https://developer.apple.com/documentation/appkit/nsapplication/isfullkeyboardaccessenabled
- https://developer.apple.com/documentation/appkit/nswindow/makefirstresponder(_:)
