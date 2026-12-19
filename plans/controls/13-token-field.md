---
title: Add Ui.token_field to edit a list of tokens in an NSTokenField
area: controls
kind: feature
size: L
depends_on: ["Report and set a text field's selection, and never write over marked text", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Check pure Roc with roc-star correctness and performance suites", "Polish contacts into an address book"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/TokenField.swift (new), host/Views.swift, host/Dump.swift, host/Spec.swift, host/interfaces.json, models/token_field.qnt (new), host/tests/TokenFieldModelTests.swift (new), tests/star/controls, cli/Spec.roc, scripts/src/Spec.roc, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/conventions.adoc, docs/specs.adoc, examples/contacts, tests/apps/builders]
---

An author can let a user build a list of short texts in one field, the way Mail takes recipients. Each text becomes a token the user can select, delete, cut, paste and drag to a new place, and the app can offer completions as the user types. Today the platform has no control that holds a list of texts: `platform/Ui.roc` has no builder for one (`platform/Ui.roc:29-53`), `makeView` has no case (`host/Views.swift:195-293`), and `NSTokenField` is not in `host/interfaces.json`. An app that wants tags builds them from a text field, a button and a row of boxes.

## Proposed API

```roc
## Completions for the token a user is typing.
TokenCompletions(ctx) := {
	## The completions to list, best first.
	matches : Signal(ctx, List(Str)),
	## Receives the text of the token being typed, on every edit to it.
	on_typing : Handler(ctx),
}

TokenFieldProps(ctx) := {
	label : Signal(ctx, Str),
	## Receives the list the user asks for, whenever they add, remove,
	## move, cut or paste a token.
	on_change : HandlerOf(ctx, List(Str)),
	completions : [NoCompletions, Completing(TokenCompletions(ctx))] ?? NoCompletions,
	placeholder : Str ?? "",
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
	width : Length ?? FillAtLeast(220),
	squeeze : Squeeze ?? Standard,
}

## A field showing `tokens`, each drawn as a token. It shows exactly the
## list the app holds: `on_change` receives what the user asks for, and
## the app writes what it accepts.
token_field : Signal(ctx, List(Str)), TokenFieldProps(ctx) -> Elem(ctx)
```

```roc
Ui.token_field(
	cells.tags.signal(),
	{
		label: "Tags",
		on_change: Engine.handle(|asked| [cells.tags.set(Tags.accepted(asked))]),
		completions: Completing({
			matches: cells.tag_matches.signal(),
			on_typing: Engine.handle_by(cells.known_tags.signal(), |known, typed| [cells.tag_matches.set(Tags.matching(known, typed))]),
		}),
	},
)
```

A token is its text. The text has no line break and no space at either end, and it is never empty; `Ui.roc` cleans the app's list to that before it sends it. Validation is the app's `on_change`: `Tags.accepted` above lower-cases each tag, drops one the list already has and stops at ten, and the field then shows that list.

Windows has this as `Forms.tag_picker`, drawn in Roc from a text field, chips and a popup list (`roc-native-windows/platform/FormsChoice.roc:881-887`). Three things differ.

- A Windows tag is a `TagItem(k)` with a key, a label, an icon, a tone and a `removable` flag (`roc-native-windows/platform/FormsChoice.roc:62-73`). Here a token is a `Str`. AppKit moves a token between fields and apps as its string unless the delegate writes its own objects to the pasteboard, so text is the identity that survives a cut, a paste and a drag.
- `freeform`, `max_tags`, `delimiters`, `backspace_mode` and `collapse_unfocused` (`roc-native-windows/platform/FormsChoice.roc:135-156`) have no props. The first two are what `on_change` decides. Ending a token and deleting one are AppKit's.
- The name is AppKit's.

## Host work

`ui-token-field` is an `NSTokenField` with the host as its `NSTokenFieldDelegate`, in a new `host/TokenField.swift`. That protocol extends `NSTextFieldDelegate`, which `Host` adopts (`host/Host.swift:22`). `NSTokenField` is an `NSTextField` subclass, so the text field's cases in `applyAttr`, the dump and `shown` are each guarded by the element's name (`host/Views.swift:437-447`, `host/Dump.swift:85-86`, `host/Spec.swift:488`), the hazard "Add Ui.secure_field, Ui.search_field and Ui.combo_box" describes.

Attributes: `tokens` and `completions`, each one text a line and parsed by `Host.choices` (`host/Views.swift:537-540`); `label`, set with `setAccessibilityLabel`; `placeholder`, `enabled` and `size`, as a text field's. Events: `change`, whose payload is the asked list, one token a line; and `typing`, whose payload is the text of the token being typed.

Each token in the field is a `TokenText`, a small `NSObject` of the host's that `tokenField(_:representedObjectForEditing:)` returns for the string the user ended. The field's committed tokens are then the `TokenText` elements of `objectValue`. A plain string in that array is text still being typed, and the host never reports it.

A change travels in one of two ways.

- An add. AppKit hands the tokens it is about to insert to `tokenField(_:shouldAdd:at:)`, whether they came from a comma, Return, tabbing out, a paste or a drop. The host sends `change` with the committed tokens and the new ones at `index`. `send` runs the engine inside the call (`host/Host.swift:154-160`), so the turn has finished before the delegate method returns. While the method is on the stack the `tokens` attribute is recorded and the control is left alone. The host then answers from the engine's list: the same tokens for an accepted add, none for a refused one, and different ones when the app rewrote them. When the app changed other tokens as well, the host returns none and writes the whole list once the method has returned.
- A removal, a cut or a move by drag. No delegate method announces these. On `controlTextDidChange` and `controlTextDidEndEditing` the host compares the committed tokens with the engine's list and sends `change` when they differ. If the engine's list after that turn is not what the field shows, the host writes it.

A write sets `objectValue` to an array of `TokenText`. Setting it on a control that is being edited aborts the edit, so after a write to a focused field the host makes the field first responder again with the insertion point at the end. A write waits while the field holds text not yet made into a token, or marked text, as "Report and set a text field's selection, and never write over marked text" has every text control wait. The one exception is the write that answers a removal or a move the engine refused: it lands at once, and a half-typed token goes with it.

With `Completing`, the host answers `tokenField(_:completionsForSubstring:indexOfToken:indexOfSelectedItem:)` by sending `typing` with the substring, letting the turn run, and returning the lines of the `completions` attribute as they then stand. It writes -1 through `indexOfSelectedItem`, so a comma keeps exactly what was typed.

The host intercepts Return in every text control to submit the enclosing form (`host/Views.swift:1086-1090`). For a token field it returns `false`, so that Return ends a token, and the field's action submits the form. VoiceOver is given the `label` and AppKit's own description of the field and its tokens, and the pull request records what it reads.

Every delegate call and every turn here runs on the main thread. The catalog gains `_OBJC_CLASS_$_NSTokenField` in AppKit, with Apple's page for the class as evidence. The host leaves `tokenizingCharacterSet` at its default, the comma, so it needs no character set from Foundation.

Limits: a token has no key, icon, colour or menu, and cannot be marked as fixed. Two tokens with the same text are the same token to the app.

The line references here are to today's layout. Once "Give each element kind one file for its view, attributes and events" and "Move each element kind's dump and spec steps beside its view" have landed, this element is one file under `host/elements/`.

## Modelling

Quint: `models/token_field.qnt` models one token field between the user, AppKit and the engine. It is replay only: every transition is on the main thread.

- State: the engine's list; the field's committed tokens; whether the field holds text not yet a token, and whether that text is marked; whether a write is waiting; whether a delegate method is on the stack; the events sent.
- Actions, named as the host's: `applyTokens`, `reconcile`; `shouldAdd(tokens, index)`, answered inside the call by `engineAccepts`, `engineRefuses` or `engineRewrites`; `controlTextDidChange(committed)`, which finds a removal or a move; `completionsForSubstring(typed)`; `controlTextDidEndEditing`; `engineWrites`, a turn the field did not start; `removeNode`. `step` calls each inside `any { … }`, with `nondet` values named as the action's parameters.
- Invariants: `invSettledShowsEngine`, with no untokenized text, nothing waiting and no turn running, the field's tokens are the engine's list. `invNothingEntersUnasked`, every token in the field when `shouldAdd` returns is in the engine's list. `invOneChangePerUserChange`, each add, removal and move sends one `change`, and a host write sends none. `invNoWriteInsideDelegate`. `invTypedTextKept`, untokenized text is discarded only by the write that answers a refused removal or move.
- Witness runs to keep: `addAcceptedTest`, `addRefusedTest`, `addRewrittenTest`, `duplicateDroppedTest`, `pasteThreeTest`, `removeAcceptedTest`, `removeRefusedIsWrittenBackTest`, `moveTest`, `appSortsOnAddTest`, `engineWriteWaitsForTypingTest`, `removedWhileTypingTest`.

`host/tests/TokenFieldModelTests.swift` builds a real `NSTokenField` in an off-screen window, replays the traces the model generates, restates the witness runs as cases of the same names, and runs a seeded walk. Apple's pages do not say when a token field's value changes, so its first cases pin what the design assumes:

- that `objectValue`, read while a token is half typed, holds that text as a plain string beside the `TokenText` objects;
- that `controlTextDidChange` is sent when a token is deleted, cut or dropped in a new place;
- that the field edits normally after `objectValue` is set and it is made first responder again;
- that Return, tabbing out and a paste each reach `shouldAdd`.

The design cannot do without the first. If it does not hold, the pull request stops there and reports what `objectValue` does show, so the rule for removals can be drawn again.

roc-star: `platform/UiWords.roc` gains the token list's word and its decoder. `tests/star/controls/correctness.roc` gains the target `token-lists`. It generates lists of strings over an alphabet with commas, spaces, `\n` and `\r`. It holds that the decoded word has as many tokens as the list has strings that are not empty once trimmed, that no token holds a line break or a space at either end, and that a list that was already clean comes back unchanged. `tests/star/controls/perf.roc` gains the workload `token lines`, encoding and decoding 16 to 4096 tokens of 12 bytes, with `max_growth: Linear`.

## Tests

Spec grammar, in `cli/Spec.roc` and its copy:

- `(token-field "Tags")` locates by label.
- `(add-token LOC "text")` does what typing the text and a comma does: it runs the host's `shouldAdd` path and applies its answer. `(remove-token LOC "text")` does what selecting that token and pressing Delete does, and `(move-token LOC "text" INDEX)` what dragging it does.
- `(type LOC "wo")` on a token field runs the host's completions path with that text. `(choose LOC "work")` adds the completion with that text.
- `(expect-tokens LOC "family" "work")` and `(expect-completions LOC "work" "workshop")`.
- A dump prints `(token-field "Tags" :tokens ("family" "work"))`.
- `fill` on a token field is a spec error that names `add-token`. `submit` accepts one.

The Contacts specs add "climbing" and expect it; add " Work " and expect "work"; add "work" again and expect one; type "cl" and expect the completions "climbing" and "cleaning"; remove a tag and move another. The fixture `tests/apps/builders` has two fields no real app wants: one whose app refuses every removal, and one whose app sorts its tokens, which takes the whole-list write.

A spec never types into the real field editor's token machinery, so the pull request lists a check by hand: a comma, Return and Tab each end a token; Delete removes one; a drag reorders; a cut and a paste move tokens between two fields; a Japanese composition inside a token survives an app update; and VoiceOver's readout.

## Documentation

- `docs/ui.adoc`, "Builders", "Props" and "Events" (reference): `token_field`, `TokenFieldProps` and `TokenCompletions`. It says the app owns the list and validates in `on_change`; that a token is its text, trimmed, with no line break; that `matches` is shown as given and `on_typing` is where the app narrows it; that a comma or Return ends a token and Return in a field with nothing typed submits the form; and what VoiceOver is given.
- `docs/controls.adoc` gains "Edit a list of tags" (how-to): hold the list in a cell, accept or change what the user asks for in one function, and complete from the tags already in use. Its code is Contacts', and it links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): `ui-token-field`, its two list attributes and its two events. "Text editing" (explanation) gains the rule that the engine is asked inside `shouldAdd` and the control is never written inside a delegate call. `docs/conventions.adoc`, "The models" (reference): a row for `models/token_field.qnt`.
- `docs/specs.adoc`, "Locators", "Steps", "Expectations" and "Dumps" (reference): the locator, the three token steps, the two expectations and the dump form.
- Release notes: "New: `Ui.token_field`."

## Examples

Home: Contacts (`examples/contacts`). The contact editor that "Polish contacts into an address book" builds gains a "Tags" token field, which completes from the tags the address book already uses. A card shows the same tags as chips that wrap, from "Add Ui.wrap and Ui.grid for content that flows onto new lines", so this field is where those tags come from. Tags are lower-cased, a duplicate is dropped, and a contact holds at most ten.

What a reader learns from the new code: that the app owns the list and decides what enters it in one pure function. `Tags.accepted` is in the app's `logic/` package, and the comment on `on_change` says the field shows whatever that function returns.

`examples/contacts/tests/star/correctness.roc` gains a target over `Tags.accepted`: its result has no duplicate, no upper-case letter and at most ten tags, and accepting an accepted list changes nothing. Contacts' README gains no section: the walkthrough is the how-to in the manual.

## Open questions

- Should a token carry a key, as a `Choice` does? I recommend no. With a key the host must write its own objects to the pasteboard through two more delegate methods, or a token loses its key when it is cut, pasted or dragged. An app with keys whose labels are unique maps them in Roc.
- Should the first completion be chosen as the user types, as Mail does for recipients? I recommend no. For free text such as tags, a comma should keep what was typed.

## References

- `roc-native-windows/platform/FormsChoice.roc:62-73`, `135-156`, `328-351`, `881-887`; `roc-native-windows/platform/Forms.roc:629-649`
- https://developer.apple.com/documentation/appkit/nstokenfield
- https://developer.apple.com/documentation/appkit/nstokenfielddelegate
- https://developer.apple.com/documentation/appkit/nstokenfielddelegate/tokenfield(_:shouldadd:at:)
- https://developer.apple.com/documentation/appkit/nstokenfielddelegate/tokenfield(_:completionsforsubstring:indexoftoken:indexofselecteditem:)
- https://developer.apple.com/documentation/appkit/nstokenfielddelegate/tokenfield(_:representedobjectforediting:)
- https://developer.apple.com/documentation/appkit/nscontrol/objectvalue
- https://developer.apple.com/design/human-interface-guidelines/token-fields
- https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/TokenField_Guide/Introduction/Introduction.html, with its chapters "How Token Fields Work", "Displaying the Completion List" and "Returning Represented Objects"
