---
title: Let an app move keyboard focus to a control
area: accessibility
kind: feature
size: S
depends_on: [Keep Tab order in step with the tree and keep focus when a control goes]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/app/Host.swift, host/window/WindowHost.swift, host/core/KeyFocus.swift, host/window/Focus.swift, models/key_focus.qnt, tests/apps/builders, docs/ui.adoc, docs/architecture-views.adoc, docs/examples.adoc, docs/accessibility.adoc, docs/search-config.tsv, examples/todos, examples/contacts, host/tests/KeyFocusModelTests.swift]
---

An app can put the caret back in its draft field after adding a to-do, or in the first field of a page it has just shown. The engine already has the request, `Focus` on a reference named with `Engine.ref` (`platform/Engine.roc`), and the host already reads `REF` (`host/app/Host.swift`). But no `Ui` builder accepts a reference: each builds its element from fixed attributes (`platform/Ui.roc`), and `platform/Ui.roc` never mentions `ref`. Today an app built with `Ui` cannot move focus at all.

## Proposed API

Each control that can hold focus gains one defaulted field:

```roc
## A name the app can send focus to. Names are unique among mounted
## controls; a row's control takes its name from the row.
FocusName(ctx) : [Unnamed, Named(Signal(ctx, Str))]

focus_attrs : FocusName(ctx) -> List(Engine.Attribute(ctx))
focus_attrs = |focus_name|
	match focus_name {
		Unnamed => []
		Named(name) => [Engine.ref_s(name)]
	}

TextFieldProps(ctx) := {
	# … as today
	focus_name : FocusName(ctx) ?? Unnamed,
}

draft = Ui.text_field(cells.draft.signal(), { label: "New to-do", on_input: typed, focus_name: Named("draft") })

# After the to-do is added, from an effect site:
Engine.watch_changes(added, |_| [Engine.command(Focus("draft"))], Engine.ignore({}))
```

The field is on `TextFieldProps`, `TextAreaProps`, `ButtonProps`, `SubmitProps`, `CheckboxProps`, `SliderProps`, `ChoiceProps`, `FileButtonProps`, and `ListProps` (plus any other focusable Milestone 4 controls such as `SecureFieldProps`, `SearchFieldProps`, `ComboBoxProps`, `StepperProps`, `DatePickerProps`, `TimePickerProps`, `ToggleSwitchProps`, `RadioGroupProps`, `ColorWellProps`, `TokenFieldProps`, and `CaretFieldProps`). `Named(name)` adds `Engine.ref_s(name)` to the element; `Unnamed` (or an empty string from a dynamic signal) adds nothing. `Focus`, `Blur`, and `SelectText` are the engine's commands, unchanged.

Windows has `reference : Str ?? ""` on its controls (`roc-native-windows/platform/Ui.roc:462`), where `""` means no reference. Here the absent case is `Unnamed` and a row's control can take a signal (e.g., `Named(key.map(|k| "row-${k}"))`). `on_focus`, `on_blur`, and `on_focus_change` remain out of scope for a separate follow-up.

## Host work

The engine resolves the name and sends `REF op node`. Building on `accessibility/06` (`host/core/KeyFocus.swift`, `host/window/Focus.swift`), `Host` queues the turn's `REF` requests per `WindowHost` and executes them after `sync()` has laid out newly mounted views:

| `REF` op | Target resolution & host action |
| --- | --- |
| `1`, `5` (`Focus`) | Resolve `target` to its focusable view (`NSTextView` for `ui-text-area`, `NSTableView` for `ui-list`, the control otherwise) in `Host.window(of: target)`. Skip if the view is unmounted, hidden (`isHiddenOrHasHiddenAncestor`), disabled (`!isEnabled`), inside a collapsed `NSSplitView` pane, or inside an owner window while a `Ui.sheet` is attached on that `WindowHost` (never stealing focus out from under a modal sheet). Otherwise call `makeFirstResponder` and `scrollToVisible(_:)` (for controls inside `ScrollBox`, `ListBox`, or `NSSplitView`). |
| `2` (`Blur`) | Call `window.makeFirstResponder(nil)` on the target node's `WindowHost` only if that node's view (or its field editor) currently holds first responder. |
| `3` (`SelectText`) | Performs `Focus`, then selects all text when the target view is an `NSTextField` (`selectText(_:)`) or `NSTextView` (`selectAll(_:)`) and syncs `TextEditing` state if the control is a `Ui.caret_field`. On non-text focusable controls (e.g., a button), Op 3 focuses without failing. |
| `6`, `7` (scroll) | Stay parsed and ignored (`host/app/Host.swift`), reserved for a separate scroll-to-reference issue. |

All runs on `@MainActor`. No new catalog symbols. The builder contract stands: the host never steals focus on its own; focus moves only when the user moves it or the app sends `Focus`/`Blur`/`SelectText`.

## Modelling

Quint: this issue extends `models/key_focus.qnt` from "Keep Tab order in step with the tree and keep focus when a control goes", which stays replay only: every transition is on the main thread. That model already has `refFocus(view)`, `refBlur` and `pendingRefs`; this issue adds what an app can now do with them.

- State added: `names`, the map from a focus name to the mounted view that holds it, and `selected`, whether the responder's text is selected.
- Actions added, again with `KeyFocus`'s method names: `nameView(view, name)`, `renameView(view, name)`, `refSelect(view)` for op 3, and `refFocus` aimed at a name that no view holds.
- Invariants added. `invRefsAfterSync`: every request in `pendingRefs` is performed after the batch's `sync`, in the order issued, so the last one wins. `invStaleRefIsNoop`: a request for a name no view holds, or for a disabled view, leaves `responder` unchanged. `invNamesReleased`: a forgotten view's name is free in the same batch.
- Witness runs to keep: `focusAfterAddTest` (the draft field is focused in the turn a row is added), `focusThenForgetTest` (a view focused and removed in one batch leaves the fallback), `twoRefsOneTurnTest`.
- Host test: `host/tests/KeyFocusModelTests.swift` replays the new actions in generated traces and gains the three witnesses as cases of the same names.

roc-star: no suite. `focus_attrs` maps `[Unnamed, Named(Signal(ctx, Str))]` to zero or one `Engine.ref_s` attribute and is covered by `##`-documented `expect`s in `platform/Ui.roc` for both tags and across the focusable builders. Its cost is O(1) per control.

## Tests

A spec sets and reads the first responder of a window that is never key; nothing else is simulated.

- To-Do (`examples/todos`): press Command-N, which adds a to-do (`examples/todos/src/main.roc`), and expect `(expect-focused (text-field "New to-do"))`.
- Contacts (`examples/contacts`): press Command-F and expect the search field focused with its text selected.
- `tests/apps/builders`: `Focus` sent to a control mounted in the same turn focuses it; `Focus` inside a `ScrollBox` scrolls it into view; `Focus` sent to a disabled, hidden, or sheet-covered control leaves focus untouched; `SelectText` on a non-text button focuses without error; `Blur` resigns focus only when that control holds it.

## Documentation

- `docs/ui.adoc` (reference): `focus_name` in the props table for the focusable records, `FocusName`, and a new `[#focus]` section beside "Keys" with `Focus`, `Blur`, and `SelectText`; add `FocusName` to `docs/search-config.tsv`.
- `docs/architecture-views.adoc` (explanation, "Keys"): document `REF` ops 1, 2, 3, and 5, focusable view resolution, `WindowHost` routing, and post-`sync()` execution. Extend the Mermaid state diagram from `accessibility/06` with `refFocus`.
- `docs/accessibility.adoc` (how-to): `[#make-every-action-work-from-the-keyboard]` gains "Move focus for the user", explaining when to move focus (after the user's own action, to where they will type next) and when not to (on a timer or background response).
- `docs/examples.adoc`: Contacts' row gains Command-F.
- Release notes: "Controls take `focus_name`, and an app moves focus with the engine's `Focus`, `Blur` and `SelectText` commands."

## Examples

Two apps show this, and no new one is needed.

- To-Do (`examples/todos`): after Command-N or the Add button, the caret returns to the draft field so a user can type one to-do after another without touching the pointer. The comment at the effect site explains why moving focus after the user's own action is right here.
- Contacts (`examples/contacts`) gains Command-F, putting focus in the search field and selecting its text (`SelectText`), matching Mail and Finder.

## Decisions

- **Add `focus_name` as a prop on focusable controls instead of a `Ui.focusable` wrapper**: A wrapper cannot inject attributes into a child `Elem` without adding an extra node to the view tree for every named control, and a prop restricts `focus_name` at compile time to controls that actually accept focus.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `FocusName(ctx)`, `focus_attrs` (with `expect`s), and adds `focus_name : FocusName(ctx) ?? Unnamed` to all focusable control props.
- [ ] `host/app/Host.swift`, `host/window/WindowHost.swift`, `host/core/KeyFocus.swift`, and `host/window/Focus.swift` queue `REF` ops 1, 2, 3, and 5 per turn, run them post-`sync()` on `Host.window(of:)`, scroll revealed targets into view, ignore disabled/hidden/sheet-covered targets, and safely handle `SelectText` on non-text controls.
- [ ] `models/key_focus.qnt` passes `quint test` and `quint run --mbt` with `names`, `selected`, the three new invariants (`invRefsAfterSync`, `invStaleRefIsNoop`, `invNamesReleased`), and the three new witnesses; `host/tests/KeyFocusModelTests.swift` replays them cleanly in plain, ASan, and TSan runs.
- [ ] `examples/todos`, `examples/contacts`, `tests/apps/builders`, `docs/{ui,architecture-views,examples,accessibility}.adoc`, `docs/search-config.tsv`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc` (`TextFieldProps.reference`, `on_focus`, `on_blur`).
- roc-signals 0.10.0 `design.md`, Appendix B, command 18 `REF`.
- https://developer.apple.com/documentation/appkit/nswindow/makefirstresponder(_:)
