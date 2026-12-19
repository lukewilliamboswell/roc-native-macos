---
title: Add Ui.secure_field, Ui.search_field and Ui.combo_box
area: controls
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/Views.swift, host/Dump.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, tests/star/controls, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, examples/contacts, tests/apps/builders]
---

An author can take a password in a field that hides it, give a list a search field with the system's magnifying glass and clear button, and offer a text field that suggests values. Today the one single-line input is `Ui.text_field`, an `NSTextField` (`platform/Ui.roc:474-506`, `host/Views.swift:217-220`), and `makeView` has no case for the other three (`host/Views.swift:195-293`). `examples/contacts` builds its search box by hand, a magnifying-glass image beside a rounded text field (`examples/contacts/src/main.roc:40-41`).

## Proposed API

```roc
## A field for a secret: it shows a bullet for each character typed.
SecureFieldProps(ctx) := {
	label : Signal(ctx, Str),
	on_input : Handler(ctx),
	placeholder : Str ?? "",
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
	width : Length ?? AtLeast(220),
	squeeze : Squeeze ?? Standard,
}

## A secure field holding `value`. Its text never appears in a dump.
secure_field : Signal(ctx, Str), SecureFieldProps(ctx) -> Elem(ctx)

## A search field; `on_input` receives the text on every edit, and the
## empty text when the user clears it.
SearchFieldProps(ctx) := {
	label : Signal(ctx, Str),
	on_input : Handler(ctx),
	placeholder : Str ?? "",
	# enabled, size, width and squeeze as above
}

search_field : Signal(ctx, Str), SearchFieldProps(ctx) -> Elem(ctx)

## A text field with a list of suggested values. The user may type any
## text; `on_input` receives it, and a suggestion's text when one is chosen.
ComboBoxProps(ctx) := {
	label : Signal(ctx, Str),
	suggestions : Signal(ctx, List(Str)),
	on_input : Handler(ctx),
	placeholder : Str ?? "",
	# enabled, size, width and squeeze as above
}

combo_box : Signal(ctx, Str), ComboBoxProps(ctx) -> Elem(ctx)
```

```roc
Ui.search_field(cells.search.signal(), { label: "Search contacts", on_input: Engine.handle(|typed| [cells.search.set(typed)]) })
```

`label` names each field to VoiceOver and to specs and draws nothing. An empty `placeholder` leaves the field's default. Return in any of the three submits the enclosing `Ui.form`, as it does in a text field (`host/Views.swift:1086-1090`).

Three choices differ from Windows.

- Windows makes a password field with `input_mode: Password` on `text_field` and offers a reveal button (`roc-native-windows/platform/Ui.roc:442-467`). AppKit has a separate class, and the host decides a view's class once from the element's name (`host/Views.swift:191-195`), so this is a separate builder. `NSSecureTextField` has no reveal button, and none is added.
- Windows calls the search control `search_box` and gives it `on_submit` (`roc-native-windows/platform/Ui.roc:1229-1248`). Here it is `search_field`, after `text_field` and `NSSearchField`, and it submits its form.
- Windows' `combo_box` selects one of a fixed list (`roc-native-windows/platform/Ui.roc:1454-1482`). That control is `Ui.dropdown` here. `Ui.combo_box` is AppKit's combo box, whose value is free text. A Windows `combo_box` call doesn't compile against these props, so a port fails loudly.

## Host work

`ui-secure-field` is an `NSSecureTextField`, `ui-search-field` an `NSSearchField`, `ui-combo-box` an `NSComboBox`. All three are `NSTextField` subclasses with the host as delegate, so the existing cases for `value`, `placeholder`, `size` and `enabled` apply (`host/Views.swift:437-440`, `471-480`), and `controlTextDidChange` already sends `input` with the whole text (`host/Views.swift:1081-1084`). Each sets `setAccessibilityLabel` from `label`. Everything runs on the main thread.

The subclassing has three hazards, and each needs a guard keyed on the element's name:

- `host/Dump.swift:85-86` prints any other `NSTextField`'s string, and `Host.shown` returns it (`host/Spec.swift:488`). A secure field prints `(secure-field "Password" :filled #t)` and shows the empty text, so a password never reaches a recorded dump or a failure message. AppKit's accessibility API has a secure text field subrole for this control; the pull request confirms with VoiceOver that typed characters are not spoken.
- The search field's clear button may empty the text without the delegate's edit notification. The host also sets the field's action and sends `input` from it when the text differs from the `value` attribute, so the app hears a clear exactly once whichever route reports it.
- Choosing a suggestion is reported by `comboBoxSelectionDidChange(_:)`. The host conforms to `NSComboBoxDelegate` and sends `input` with the chosen item's text, again only when it differs from the `value` attribute.

The combo box's `suggestions` attribute is one suggestion a line, parsed by `Host.choices` (`host/Views.swift:537-540`). The host replaces the items with `removeAllItems()` and `addItems(withObjectValues:)` and sets `completes`, so typing completes to the first match.

The catalog gains `_OBJC_CLASS_$_NSSecureTextField`, `_OBJC_CLASS_$_NSSearchField` and `_OBJC_CLASS_$_NSComboBox`, all in AppKit.

"Report and set a text field's selection, and never write over marked text" builds on these three fields. It changes how the host writes every text control and when a control sends `input`: after an edit, once, when the text differs from what the engine last heard and no text is being composed. The two once-only rules above are cases of that rule, and that issue replaces the `value` attribute in them with what the engine last heard. Nothing else here changes: the three builders, their props and the secure field's dump stay as they are, and no selection is offered on any of the three.

Limits: no recent-searches menu on the search field, and no reveal button on the secure field. A secure field's text still crosses to the app as an attribute and an event, like any field's, so "Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE" must leave a `ui-secure-field`'s `value` and `input` text out of a capture.

The line references here are to today's layout. Once "Give each element kind one file for its view, attributes and events" and "Move each element kind's dump and spec steps beside its view" have landed, each element in this issue is one file under `host/elements/`.

## Modelling

Quint: none. The fields keep no host state beyond AppKit's own editing state, and each edit is one `input` event sent from the main thread. The rule that a clear is sent once is a comparison with the `value` attribute. `models/text_field.qnt`, which "Report and set a text field's selection, and never write over marked text" adds, covers these three with every other text control.

roc-star: the `suggestions` attribute is a list joined by newlines, so a suggestion containing a newline would arrive as two. `UiWords.lines` replaces a line break inside an item with a space before joining. `tests/star/controls/correctness.roc` gains the target `line-lists`: it generates lists of strings over an alphabet that includes `\n` and `\r`, and holds that splitting the word on newlines gives as many items as the list has, and the same items when none held a line break. `tests/star/controls/perf.roc` gains the workload `suggestion lines`, encoding 16 to 4096 suggestions of 12 bytes, with `max_growth: Linear`.

## Tests

Spec grammar, in `cli/Spec.roc` and its copy: `(secure-field "Password")`, `(search-field "Search contacts")` and `(combo-box "City")` locate by label. `fill` and `submit` accept all three (`host/Spec.swift:189-206`). `(choose (combo-box "City") "Paris")` picks a suggestion without opening the list, and `(clear (search-field "Search contacts"))` does what the clear button does. `expect-text` on a secure field is a spec error that says its text is never shown; `expect-tree` shows `:filled`.

The Contacts spec fills the search field, expects the filtered rows, clears it and expects them all back. The fixture `tests/apps/builders` has a secure field and a combo box. Its spec fills the secure field and expects the dump to say `:filled #t`, then chooses a suggestion and fills a value outside the list.

## Documentation

- `docs/ui.adoc`, "Builders", "Props" and "Events" (reference): rows for the three. It says a secure field's text is in the app's own state like any other and is kept out of dumps, that a search field reports a clear as the empty text, that a combo box accepts text outside its suggestions, and what VoiceOver is given for each.
- `docs/lists.adoc` gains "Filter a list from a search field" (how-to): hold the query in a cell, give it to the list, and let a clear arrive as the empty text. Its code is Contacts', and it links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): three rows, and the rule that a host case for `NSTextField` names the element when a subclass differs.
- `docs/specs.adoc`, "Dumps", "Locators" and "Steps" (reference): the three locators, `clear`, and the `:filled` form.
- Release notes: "New: `Ui.secure_field`, `Ui.search_field`, `Ui.combo_box`."

## Examples

Home for the search field: Contacts (`examples/contacts`). Its hand-built search box, an image beside a rounded text field (`examples/contacts/src/main.roc:40-41`), becomes `Ui.search_field`, which brings the clear button and Escape to clear.

What a reader learns from the new code: that a search field is one builder, and that a clear arrives as the empty text through the handler typing uses, so the app has no second path for it.

The combo box's home is the same app: "City" in the contact editor, which suggests the cities already in the address book and accepts a new one. The secure field's home is Releases (`examples/releases`), where a GitHub access token raises the request limit and is sent in the `Authorization` header. The editor is built by "Polish contacts into an address book" and Releases by "Replace http-fetch with Releases, a browser of a project's releases", so the second of each pair to land writes the use. This issue covers both controls in the fixture `tests/apps/builders`. No README changes.

## Open questions

- Is `combo_box` the right name, given the Windows builder of that name selects only? I recommend keeping it. It is AppKit's and the Human Interface Guidelines' name for this control, and the props differ enough that a mistaken port doesn't compile.

## References

- `roc-native-windows/platform/Ui.roc:442-467`, `1229-1248`, `1454-1482`
- https://developer.apple.com/documentation/appkit/nssecuretextfield
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/subrole/securetextfield
- https://developer.apple.com/documentation/appkit/nssearchfield
- https://developer.apple.com/documentation/appkit/nssearchfielddelegate
- https://developer.apple.com/documentation/appkit/nscombobox
- https://developer.apple.com/documentation/appkit/nscomboboxdelegate
