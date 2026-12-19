---
title: Let an app move keyboard focus to a control
area: accessibility
kind: feature
size: S
depends_on: [Keep Tab order in step with the tree and keep focus when a control goes]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Host.swift, host/Focus.swift, models/key_focus.qnt, tests/apps/builders, docs/ui.adoc, docs/architecture-views.adoc, docs/examples.adoc, docs/accessibility.adoc, examples/todos, examples/contacts, host/tests/KeyFocusModelTests.swift]
---

An app can put the caret back in its draft field after adding a to-do, or in the first field of a page it has just shown. The engine already has the request, `Focus` on a reference named with `Engine.ref` (`platform/Engine.roc:618-619`, `1140-1144`), and the host already answers it (`host/Host.swift:380-387`). But no `Ui` builder accepts a reference: each builds its element from fixed attributes (`platform/Ui.roc:488-506` for a text field), and `platform/Ui.roc` never mentions `ref`. So today an app built with `Ui` cannot move focus at all.

## Proposed API

Each control that can hold focus gains one defaulted field:

```roc
## A name the app can send focus to. Names are unique among mounted
## controls; a row's control takes its name from the row.
FocusName(ctx) : [Unnamed, Named(Signal(ctx, Str))]

TextFieldProps(ctx) := {
	# … as today
	focus_name : FocusName(ctx) ?? Unnamed,
}

draft = Ui.text_field(cells.draft.signal(), { label: "New to-do", on_input: typed, focus_name: Named("draft") })

# After the to-do is added, from an effect site:
Engine.watch_changes(added, |_| [Engine.command(Focus("draft"))], Engine.ignore({}))
```

The field is on `TextFieldProps`, `TextAreaProps`, `ButtonProps`, `SubmitProps`, `CheckboxProps`, `SliderProps`, `ChoiceProps`, `FileButtonProps` and `ListProps`. `Named(name)` adds `Engine.ref_s(name)` to the element; `Unnamed` adds nothing. `Focus`, `Blur` and `SelectText` are the engine's commands, unchanged.

Windows has `reference : Str ?? ""` on its controls (`roc-native-windows/platform/Ui.roc:462`), where the empty string means no reference. I kept the capability and changed the shape to a tag, so the absent case is named and a row's control can take a signal.

Windows also has `on_focus`, `on_blur` and `on_focus_change`. They are left for a later issue: an app that only needs to send focus does not need to hear it.

## Host work

The engine resolves the name and sends `REF op node`. With the fixes in "Keep Tab order in step with the tree and keep focus when a control goes", the host makes the node's focusable view first responder for op 1 and op 5, resigns it for op 2, and for op 3 also selects the text: `selectText(_:)` on a text field, `selectAll(_:)` on a text view. Ops 6 and 7 scroll a reference into view and stay parsed and ignored (`host/Host.swift:383-384`); scrolling to a control belongs to an issue of its own.

A `Focus` on a control that is disabled or not yet in the window does nothing, as `makeFirstResponder` refuses it. It runs on the main thread while the batch is applied, so a control mounted in the same turn is focused after `sync()` has put its view in the window: the host collects the turn's `REF` requests and performs them after layout. No new catalog symbols.

This is the one way focus moves without the user. The rule in the builder contract stands: the host never moves focus on its own.

## Modelling

Quint: this issue extends `models/key_focus.qnt` from "Keep Tab order in step with the tree and keep focus when a control goes", which stays replay only: every transition is on the main thread. That model already has `refFocus(view)`, `refBlur` and `pendingRefs`; this issue adds what an app can now do with them.

- State added: `names`, the map from a focus name to the mounted view that holds it, and `selected`, whether the responder's text is selected.
- Actions added, again with `KeyFocus`'s method names: `nameView(view, name)`, `renameView(view, name)`, `refSelect(view)` for op 3, and `refFocus` aimed at a name that no view holds.
- Invariants added. `invRefsAfterSync`: every request in `pendingRefs` is performed after the batch's `sync`, in the order issued, so the last one wins. `invStaleRefIsNoop`: a request for a name no view holds, or for a disabled view, leaves `responder` unchanged. `invNamesReleased`: a forgotten view's name is free in the same batch.
- Witness runs to keep: `focusAfterAddTest` (the draft field is focused in the turn a row is added), `focusThenForgetTest` (a view focused and removed in one batch leaves the fallback), `twoRefsOneTurnTest`.
- Host test: `host/tests/KeyFocusModelTests.swift` replays the new actions in generated traces and gains the three witnesses as cases of the same names.

roc-star: no suite. The Roc is one tag mapped to one attribute, `Named(name)` to `Engine.ref_s(name)` and `Unnamed` to nothing, with an `expect` for each tag. Its cost is one attribute for each control and does not grow with any input.

## Tests

A spec sets and reads the first responder of a window that is never key; nothing else is simulated.

- To-Do (`examples/todos`): press Command-N, which adds a to-do (`examples/todos/src/main.roc:138`), and expect `(expect-focused (text-field "New to-do"))`.
- Contacts (`examples/contacts`): press its new Command-F and expect the search field focused.
- `tests/apps/builders`: `Focus` sent to a control mounted in the same turn focuses it, and `Focus` sent to a disabled button leaves focus where it was.

## Documentation

- `docs/ui.adoc`, reference: `focus_name` in the props table for the nine records, and a new "Focus" section beside "Keys" with `Focus`, `Blur` and `SelectText`.
- `docs/architecture-views.adoc`, explanation: "Keys" gains `REF`, the view a node resolves to, and that requests are performed after layout. The state diagram from the Tab-order issue gains the `refFocus` transition.
- `docs/accessibility.adoc`, how-to: "Make every action work from the keyboard" gains "Move focus for the user", with when to do it (after the user's own action, to where they will type next) and when not to (on a timer, on an answer from the network).
- `docs/examples.adoc`: Contacts' row gains Command-F.
- An author is told that names are unique among mounted controls, that a request for a missing or disabled control does nothing, and that ops 6 and 7, scrolling to a control, are not built.
- Release notes: "Controls take `focus_name`, and an app moves focus with the engine's `Focus`, `Blur` and `SelectText` commands."

## Examples

Two apps show this, and no new one is needed.

- To-Do (`examples/todos`): after Command-N or the Add button, the caret is back in the draft field, so a user types one to-do after another without touching the pointer. The comment at the effect site says why focus moves here, after the user's own action, which is the rule a reader takes away.
- Contacts (`examples/contacts`) gains Command-F, which puts the caret in the search field and selects what is there, as it does in Mail and Finder. It has no shortcut today.

## Open questions

- A prop on each control, or one wrapper, `Ui.focusable(name, elem)`? I recommend the prop. A wrapper would have to reach into its child's element to add the attribute, which a builder's `Elem` does not allow, or add a node to the tree for every named control.

## References

- `roc-native-windows/platform/Ui.roc` (`TextFieldProps.reference`, `on_focus`, `on_blur`).
- roc-signals 0.8.0-rc2 `design.md`, Appendix B, command 18 `REF`.
- https://developer.apple.com/documentation/appkit/nswindow/makefirstresponder(_:)
