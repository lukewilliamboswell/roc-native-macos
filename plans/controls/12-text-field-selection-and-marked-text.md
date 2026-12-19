---
title: Report and set a text field's selection, and never write over marked text
area: controls
kind: feature
size: L
depends_on: ["Add Ui.secure_field, Ui.search_field and Ui.combo_box", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/TextEditing.swift (new), host/Views.swift, host/Host.swift, host/Dump.swift, host/Spec.swift, host/interfaces.json, models/text_field.qnt (new), host/tests/TextFieldModelTests.swift (new), tests/star/controls, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/specs.adoc, tests/apps/builders]
---

An author can reformat a text field while the user types in it and say where the caret goes: a phone number gains its spaces and the caret stays after the digit just typed. A user composing Japanese, or an accent with a dead key, never loses the composition to an app's update. Today neither holds. The host sets a field's `stringValue` whenever it differs from the engine's value (`host/Views.swift:437-438`), and Apple documents that setting `stringValue` on a control that is being edited aborts the edit, so the caret and any marked text are lost. The one event a field sends is `input` with the whole text (`host/Views.swift:1081-1084`), and `TextFieldProps` has no prop for a caret (`platform/Ui.roc:474-484`). A handler that leaves its value as it was causes no write at all, because the engine sends an attribute only when its value changes (`platform/Engine.roc:521-524`), so the field keeps showing text the app refused.

## Proposed API

```roc
## A range of a text field's text, counted in Unicode scalars from the
## start. A caret is a range whose `start` and `end` are equal.
TextRange := { start : U64, end : U64 }

## A caret before the scalar at `offset`.
caret_at : U64 -> TextRange

## A text field's text with its selection.
TextState := { text : Str, selection : TextRange }

CaretFieldProps(ctx) := {
	label : Signal(ctx, Str),
	## Receives the text and the selection after each edit: typing,
	## deleting, a paste, a drop, Undo, and text an input method commits.
	on_edit : HandlerOf(ctx, TextState),
	## Receives the selection when it moves with no edit. A handler that
	## ignores it pins the caret where `state` has it.
	on_select : HandlerOf(ctx, TextRange),
	placeholder : Str ?? "",
	# enabled, bezel, size, width, height and squeeze as `TextFieldProps`
}

## A single-line text field showing `state`: its text and, while the user
## is editing it, its selection. After `on_edit` or `on_select` has run,
## the field shows what `state` then holds.
caret_field : Signal(ctx, TextState), CaretFieldProps(ctx) -> Elem(ctx)
```

```roc
Ui.caret_field(
	cells.phone.signal(),
	{
		label: "Phone",
		on_edit: Engine.handle_by(cells.phone.signal(), |shown, typed| [cells.phone.set(Phone.regroup({ shown, typed }))]),
		on_select: Engine.handle(|range| [cells.phone.update(|state| { ..state, selection: range })]),
	},
)
```

Every text control changes with no new prop: `Ui.text_field`, `Ui.text_area`, `Ui.secure_field`, `Ui.search_field` and `Ui.combo_box`. After an edit a control shows its app's value, so an edit the app refuses no longer stays on screen. Text an input method is composing is not sent until it is committed. An app's update keeps the caret and the composition. This is a breaking change with no switch.

The selection is a second builder and not a new shape for `Ui.text_field`. One field whose value always carried a selection would put a `TextState` in the store for every field of every app, run a turn for every caret move, and pin the caret of any app that ignored `on_select`. A selection belongs in an app's state only when the app sets it, which a mask does and a name field does not. An optional prop on `Ui.text_field` cannot do it either: the edit must arrive as one event with the text and the selection together, so the handler's payload and the subject's type both differ. Neither builder is the old form of the other. Both are the same element in the host.

Windows has this as a `selection_range` attribute and an `on_selection_change` event on its `text_edit` primitive (`roc-native-windows/platform/AdvancedPrimitives.roc:548-567`), and its masked field resets the range to `Unset` after every event so that the same caret asked twice counts as a change (`roc-native-windows/platform/FormsMask.roc:252-306`). Here the host reconciles the field after every turn the field starts, so no `Unset` is needed. Windows' range is `anchor` and `focus` (`roc-native-windows/platform/Primitive.roc:482-489`); AppKit's `selectedRange` has no direction, so the range here is `start` and `end`. Offsets count Unicode scalars on both.

## Host work

An `NSTextField` has no selection of its own. While it is first responder the window lends it the field editor, one `NSTextView` shared by every field in the window, and the selection is that view's `selectedRange`. `currentEditor()` returns the editor, or `nil` when the field is not being edited. The editor makes the field its delegate, which the key handler already relies on (`host/Keys.swift:144-145`).

A new `host/TextEditing.swift` holds the rules. For each text control it keeps `told`, the text and selection the engine last heard in an event or last wrote, and `waiting`, which is set when a write found marked text.

A caret field is a `ui-text-field` with a `selection` attribute that listens for `edit` and `select` in place of `input`.

- `edit` is sent from `controlTextDidChange` (`host/Views.swift:1081-1084`) when the editor holds no marked text and its text differs from `told`. Its payload is the selection as `start,end`, a line break, then the text. A payload `Ui.roc` cannot read is a crash that names `Ui.caret_field`, as a malformed window is for `Ui.table_list` (`platform/Ui.roc:357`). Every other text control sends `input` with the text alone, under the same two conditions.
- `select` carries `start,end`. The host observes `NSTextView.didChangeSelectionNotification` and sends `select` when the notifying view is the editor of a caret field, holds no marked text, shows the text `told` has, and has a range `told` does not. One keystroke is therefore one `edit`.

The host converts between AppKit's UTF-16 offsets and scalars.

`value` and `selection` arrive in either order inside a batch, so `applyAttr` only records them and marks the field. The host reconciles each marked field once: after the batch is applied (`host/Host.swift:434-436`), and after the turn of any event the field itself sent, even when that turn's batch names no attribute.

1. The field is not being edited. The host sets `stringValue` when it differs, as today, and keeps the selection attribute for when editing begins.
2. The editor holds marked text. The host writes nothing and sets `waiting`.
3. Otherwise the host replaces the editor's text if it differs, sets the selected range, scrolls it into view, and sets `told` to what the field now shows. A flag is up while it does, so its own notifications send nothing.

In step 3 a caret field takes the `selection` attribute. The host orders the pair, clamps it to the text, and moves an offset inside a composed character sequence to the sequence's end, because `setSelectedRange(_:)` requires a range that does not split a base character from its marks. Any other text control keeps its caret the same distance from the end of the text, so a character the app refuses leaves the caret where it was. The host writes through the editor and never through `stringValue` while the field is being edited.

The editor answers `hasMarkedText()`. While it is true the host sends no event and writes nothing. When a later `controlTextDidChange` finds no marked text, the host sends the event if the text differs from `told`, and the reconcile after that turn applies what was waiting, so the engine has heard the committed text before its own update lands. The host also reconciles a waiting field on the selection notification and on `controlTextDidEndEditing`.

The same rules cover `ui-text-area`, whose `NSTextView` is its own editor (`host/Views.swift:430-431`, `1102-1105`), and the three fields from "Add Ui.secure_field, Ui.search_field and Ui.combo_box". That issue's two once-only rules, for a search field's clear button and a combo box's chosen suggestion, become this one: `input` is sent when the text differs from `told`. `Ui.caret_field` is the plain field only, and a secure field's text still never reaches a dump.

A write that replaces the text cannot be undone, so after it the host empties the editor's undo manager with `removeAllActions()`. An edit the app takes as typed causes no write and leaves AppKit's Undo alone. Undo and Redo are edits, and the host sends the event for them.

No engine change is needed: the reconcile after a turn is the host's. Everything runs on the main thread. The catalog gains `_NSTextViewDidChangeSelectionNotification` in AppKit and `_OBJC_CLASS_$_NSNotificationCenter` in Foundation, each with Apple's page as evidence, and any Swift overlay symbol the build's audit names for the observer call.

The line references here are to today's layout. Once "Give each element kind one file for its view, attributes and events" has landed, these rules sit beside the text field's file under `host/elements/`.

## Modelling

Quint: `models/text_field.qnt` models one text control between the user, the input method and the engine. It is replay only: every transition is on the main thread.

- State: the engine's `value` and `selection` attributes; the editor's text, its selection and whether it holds marked text; whether the field is being edited; `told`; `waiting`; the attributes of the current batch not yet reconciled; the events sent.
- Actions, named as the host's: `applyValue`, `applySelection`, `reconcile`; `controlTextDidChange`, answered by `engineAccepts`, `engineRewrites` or `engineIgnores`; `selectionDidChange`; `setMarkedText`, `unmarkText`, `cancelMarkedText`; `beginEditing`, `endEditing`; `engineWrites`, a turn the field did not start; `removeNode`. `step` calls each inside `any { … }`, with `nondet` values named as the action's parameters.
- Invariants: `invNoWriteWhileMarked`. `invSettledShowsEngine`, with no marked text, nothing unreconciled and no turn running, the editor's text is the engine's value, and a caret field being edited has the engine's selection, clamped. `invNoComposingTextSent`. `invOneEventPerEdit`, each edit that ends with no marked text sends one event, and a host write sends none. `invWaitingNeverDropped`, `waiting` is cleared only by a reconcile that wrote or by `removeNode`.
- Witness runs to keep: `acceptedEditWritesNothingTest`, `rewriteSetsCaretTest`, `ignoredEditSnapsBackTest`, `selectionBeforeValueInBatchTest`, `caretMoveCorrectedByAppTest`, `writeWaitsForCompositionTest`, `commitIsHeardBeforeWaitingWriteTest`, `cancelledCompositionAppliesWaitingWriteTest`, `timerWriteWhileEditingTest`, `removedWhileComposingTest`.

`host/tests/TextFieldModelTests.swift` builds a real `NSTextField` in an off-screen window and makes it first responder so that it has its editor. It replays the traces the model generates, restates the witness runs as cases of the same names, and runs a seeded walk. It also pins four things Apple's pages leave open: that `controlTextDidChange` is sent when marked text changes, is committed and is cancelled; that setting the editor's `string` and range leaves the field first responder; that `removeAllActions()` leaves Command-Z with nothing to undo; and that a secure field's, a search field's and a combo box's editors answer the same calls.

roc-star: `platform/UiWords.roc` gains the selection word and the two payload decoders. `tests/star/controls/correctness.roc` gains the target `text-states`. It generates a `TextState` whose text ranges over multi-byte scalars, digits, commas and line breaks. It holds that decoding the payload the host would send gives the state back, and that a payload with no line break, a missing comma or an offset that is not a number is refused. `tests/star/controls/perf.roc` gains the workload `edit payloads`, decoding texts of 16 to 4096 bytes, with `max_growth: Linear`.

## Tests

Spec grammar, in `cli/Spec.roc` and its copy:

- `(type LOC "text")` makes the field first responder in the driven window, which is never key, and inserts the text at the selection through the editor, as a keystroke or a paste does.
- `(select-text LOC START END)` sets the editor's selection, as a click or a drag does.
- `(compose LOC "text")` sets marked text, and with an empty text cancels it. `(commit LOC "text")` replaces the marked text with committed text.
- `(expect-text-range LOC START END)` reads the editor's selection in scalars.
- `fill` keeps its meaning (`host/Spec.swift:189-202`): it replaces the whole text, now through the path `type` uses.
- A dump prints `(text-field "0412 345 678" :selection (4 4))` for a caret field that is first responder. No other control's dump changes, so no recorded dump is recorded again.

The fixture `tests/apps/builders` gets four fields and their specs.

- A caret field that groups digits in fours. Typing `12345` shows `1234 5` with the caret at 6. Selecting 2 to 2 and typing `9` shows `1293 45` with the caret at 3.
- A caret field that keeps digits only, and a text field that upper-cases. Typing in the middle of either leaves the caret where a user expects it.
- A text field holding `abc` beside a button that clears it. With `に` composed after the `c`, clicking the button changes nothing on screen, and cancelling the composition then empties the field.

The pull request lists a check by hand with a Japanese and a Korean input source, a dead key, the press-and-hold accent menu, the emoji picker and dictation, and of Undo before and after a rewrite.

## Documentation

- `docs/ui.adoc`, "Builders", "Props" and "Events" (reference): `caret_field`, `TextRange` and `TextState`. The paragraph on a control's state (`docs/ui.adoc:540-543`) says that a text control shows its app's value after every edit; that text being composed is not sent until it is committed; that offsets count Unicode scalars; that an ignored `on_select` pins the caret; and what a rewrite does to Undo.
- `docs/controls.adoc` gains "Format text as the user types" (how-to): hold a `TextState`, rewrite it in `on_edit`, and say where the caret goes. Its code groups digits in fours, and it links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): the `selection` attribute and the `edit` and `select` events with their payloads. A new section "Text editing" after "Keys" (explanation) describes the field editor, `told`, the reconcile after a turn and the marked-text rule, with a Mermaid sequence diagram of one refused keystroke. `docs/conventions.adoc`, "The models" (reference): a row for `models/text_field.qnt`.
- `docs/specs.adoc`, "Steps", "Expectations" and "Dumps" (reference): the four steps, `expect-text-range` and the `:selection` form.
- Release notes: "New: `Ui.caret_field`. Changed: every text control shows its app's value after an edit, sends composed text only once it is committed, and keeps its caret and its composition when the app updates it."

## Examples

No example gains a caret field here, and the builder ships with the fixture `tests/apps/builders`. Its use in an app is the phone number in the editor of Contacts (`examples/contacts`), which "Build Forms fields, masked input and wizards on AppKit controls" adds as a masked field over this builder.

Every text control in the nine apps gets the behaviour change with no change to its source. A person sees it first in Contacts: typing Korean or Japanese into the search field while the list updates.

## Open questions

- Should an app hear text that is still being composed? I recommend no. A value the app holds is then always text the user has entered, and a mask never sees half a syllable. Windows does the same (`roc-native-windows/host/crates/host-scene/src/text_edit.rs:1138-1199`). The cost is that a live search in Korean or Japanese updates when a syllable is committed.
- Should a rewrite keep Undo? I recommend emptying the history. Making the host's write an undoable edit would have Undo step back through text the app rewrites again as it reappears, unless AppKit groups the keystroke with the rewrite, which Apple's pages don't say.
- Unicode scalars or UTF-8 bytes for offsets? I recommend scalars. They are Windows' unit, and its mask counts them (`roc-native-windows/platform/FormsMask.roc:252-306`), so a port of that mask takes the same numbers. Bytes are cheaper to slice in Roc.

## References

- `roc-native-windows/platform/AdvancedPrimitives.roc:548-567`, `roc-native-windows/platform/Primitive.roc:482-497`, `roc-native-windows/platform/FormsMask.roc:252-306`
- `roc-native-windows/host/crates/host-scene/src/text_edit.rs:548-624` and `1202-1235` (a value and a selection deferred while composing), `roc-native-windows/models/scene_input.qnt`
- https://developer.apple.com/documentation/appkit/nscontrol/stringvalue
- https://developer.apple.com/documentation/appkit/nscontrol/currenteditor()
- https://developer.apple.com/documentation/appkit/nstextview/didchangeselectionnotification
- https://developer.apple.com/documentation/appkit/nstextview/setselectedrange(_:)
- https://developer.apple.com/documentation/foundation/nsstring/rangeofcomposedcharactersequence(at:)
- https://developer.apple.com/documentation/foundation/undomanager/removeallactions()
- https://developer.apple.com/documentation/foundation/notificationcenter
- https://developer.apple.com/library/archive/documentation/TextFonts/Conceptual/CocoaTextArchitecture/TextEditing/TextEditing.html
