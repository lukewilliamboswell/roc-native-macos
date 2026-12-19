---
title: Add Ui.secure_field, Ui.search_field and Ui.combo_box
area: controls
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/window/Views.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, tests/star/controls/, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, examples/contacts, tests/apps/builders]
---

An author can take a password in a field that hides it, give a list a search field with the system's magnifying glass and clear button, and offer a text field that suggests values. Today the only single-line input is `Ui.text_field`, an `NSTextField` (`platform/Ui.roc:474-506`, `host/window/Views.swift:217-220`), and `makeView` has no case for the other three (`host/window/Views.swift:195-293`). `examples/contacts` builds its search box by hand, a magnifying-glass image beside a rounded text field (`examples/contacts/src/main.roc:40-41`).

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
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
	width : Length ?? AtLeast(220),
	squeeze : Squeeze ?? Standard,
}

## A search field holding `value`, with a search icon and clear button.
search_field : Signal(ctx, Str), SearchFieldProps(ctx) -> Elem(ctx)

## A text field with a list of suggested values. The user may type any
## text; `on_input` receives it, and a suggestion's text when one is chosen.
ComboBoxProps(ctx) := {
	label : Signal(ctx, Str),
	suggestions : Signal(ctx, List(Str)),
	on_input : Handler(ctx),
	placeholder : Str ?? "",
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
	width : Length ?? AtLeast(220),
	squeeze : Squeeze ?? Standard,
}

## A combo box showing `value` with autocomplete suggestions.
combo_box : Signal(ctx, Str), ComboBoxProps(ctx) -> Elem(ctx)
```

```roc
Ui.search_field(cells.search.signal(), { label: "Search contacts", on_input: Engine.handle(|typed| [cells.search.set(typed)]) })
```

`label` names each field to VoiceOver and to specs and draws nothing (`paintOnly`). An empty `placeholder` clears the placeholder hint. Return in any of the three submits the enclosing `Ui.form` (`host/window/Views.swift:1086-1090`).

Three design choices differ from Windows:

- Windows makes a password field with `input_mode: Password` on `text_field` and offers a reveal button (`roc-native-windows/platform/Ui.roc:442-467`). AppKit has a separate class, and the host chooses a view's class once from the element name, so `secure_field` is a separate builder with `NSSecureTextField` and no reveal button.
- Windows calls the search control `search_box` with `on_submit` (`roc-native-windows/platform/Ui.roc:1229-1248`). Here `search_field` follows `text_field` and `NSSearchField` and submits its form.
- Windows' `combo_box` selects from a fixed list (`roc-native-windows/platform/Ui.roc:1454-1482`, which is `Ui.dropdown` here). `Ui.combo_box` is AppKit's free-text `NSComboBox`.

## Host work

All host work runs `@MainActor` on the main thread (`host/window/Views.swift`, `host/driver/Dump.swift`, `host/driver/Spec.swift`, or per-kind files under `host/elements/` once the `ElementKind` split lands).

`ui-secure-field` is an `NSSecureTextField`, `ui-search-field` an `NSSearchField`, and `ui-combo-box` an `NSComboBox`. All three are `NSTextField` subclasses with the host (or kind) as delegate, so `value`, `placeholder`, `size`, and `enabled` apply and `controlTextDidChange` sends `input` with the full text. Each sets `setAccessibilityLabel` from `label`.

Because all three inherit from `NSTextField`, every `NSTextField` switch in `Views.swift`, `Dump.swift`, and `Spec.swift` checks the element name (`n.name`) and guards three behaviors:

- Secret redaction (`ui-secure-field`): `host/driver/Dump.swift` prints `(secure-field "Password" :filled #t)` (or `:filled #f` when `stringValue.isEmpty`) and `Host.shown` returns `""` so password text never enters a dump or failure message. `Observe` records only byte counts and never `value`/`input` strings in SQLite captures (`observatory/02`). Verify with VoiceOver that characters typed into `ui-secure-field` are spoken as bullets rather than plaintext.
- Search clear button (`ui-search-field`): clicking `NSSearchField`'s cancel button can clear the field via its action without firing `controlTextDidChange`. Set `searchField.target` and `searchField.action` to a handler that dispatches `input` only when `field.stringValue != (n.attrs["value"] ?? "")` (and keep `control(_:textView:doCommandBy:)` returning `true` for `insertNewline` to submit the enclosing form without duplicate `input` events), so clearing fires `input("")` once regardless of route.
- Combo box selection (`ui-combo-box`): conform to `NSComboBoxDelegate` and implement `comboBoxSelectionDidChange(_:)`. Because AppKit updates `indexOfSelectedItem` before `stringValue` in that callback, read `comboBox.itemObjectValue(at: idx) as? String ?? comboBox.stringValue` for `idx >= 0` and dispatch `input` only when it differs from `n.attrs["value"] ?? ""`. When `suggestions` arrives, parse via `Host.choices`, call `removeAllItems()`, and if non-empty call `addItems(withObjectValues:)`, setting `completes = true` and `usesDataSource = false`.

Catalog (`host/interfaces.json`): add `_OBJC_CLASS_$_NSSecureTextField`, `_OBJC_CLASS_$_NSSearchField`, and `_OBJC_CLASS_$_NSComboBox` in AppKit (`/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit`) with Apple developer documentation as evidence.

"Report and set a text field's selection, and never write over marked text" updates all three fields cleanly to use `TextEditing`'s `told` + `hasMarkedText()` protection while leaving their builders, props, and `:filled` dump redaction unchanged.

Limits: no recent-searches menu on `search_field`, and no reveal button on `secure_field`.

## Modelling

Quint: none. These fields keep no host state outside AppKit's editing session and compare against `value` on the main thread. `models/text_field.qnt` (added by "Report and set a text field's selection, and never write over marked text") models marked-text and echo protection for all text controls including these three.

roc-star: `UiWords.lines` sanitizes `List(Str)` by replacing `\n` and `\r` with spaces and filtering empty items (matching `Host.choices`'s newline splitting) so suggestions never split across lines or leave trailing blank items.

- `tests/star/controls/correctness.roc`: add target `line-lists`, generating `List(Str)` over bytes containing `\n`, `\r`, and empty strings. Verify that splitting `UiWords.lines(xs)` on `\n` (when non-empty) equals the count of non-empty items in `xs`, contains no `\n`/`\r`, and returns clean non-empty lists unchanged.
- `tests/star/controls/perf.roc`: add workload `suggestion lines` encoding 16 to 4096 12-byte suggestions with `max_growth: Linear`.

## Tests

Spec grammar, in `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`):

- `(secure-field "Password")`, `(search-field "Search contacts")`, and `(combo-box "City")` locate by `label` (plus `(kind)` and `(kind K)` forms).
- `fill` and `submit` accept all three; `Host.controls` (`host/driver/Spec.swift`) includes `"ui-secure-field"`, `"ui-search-field"`, and `"ui-combo-box"` for `expect-disabled`.
- `(choose (combo-box "City") "Paris")` picks a matching suggestion without opening the popup list (failing with candidate suggestions if absent).
- `(clear (search-field "Search contacts"))` clears the text and triggers the clear action.
- `expect-text` targeting a `secure-field` fails with an explicit spec error stating its text is never exposed (`expect-tree` inspects `:filled`).
- Specs: Contacts fills the search field, expects filtered rows, clears it, and expects all rows back. `tests/apps/builders` tests a secure field (`:filled #t` / `:filled #f`, disabled state, `expect-text` refusal) and a combo box (choosing a suggestion and filling custom text outside `suggestions`).
- `platform/UiWords.roc` keeps `##`-documented `expect`s for `UiWords.lines`.

## Documentation

- `docs/ui.adoc`, "Builders", "Props", and "Events" (reference): document `secure_field`, `search_field`, and `combo_box`, noting secret dump redaction, empty-string clear behavior, free-text input outside `suggestions`, and VoiceOver behavior.
- `docs/lists.adoc`: add "Filter a list from a search field" (how-to, against Contacts with `// spec:` and `include::`): hold the query in a cell and handle clear as `""` through `on_input`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): add the three elements and the rule that `NSTextField` subclass handling checks element kind.
- `docs/specs.adoc`, "Dumps", "Locators", and "Steps" (reference): document the three locators, `clear`, and `:filled`.
- `docs/search-config.tsv`: add `term` rows for `Ui.secure_field`, `Ui.search_field`, and `Ui.combo_box`.
- Release notes: "New: `Ui.secure_field`, `Ui.search_field`, `Ui.combo_box`."

## Examples

Home for `search_field`: Contacts (`examples/contacts`), replacing its hand-built search field (`examples/contacts/src/main.roc:40-41`). `combo_box` lands in Contacts' contact editor ("City" field), and `secure_field` lands in Releases (`examples/releases`) for a GitHub token (whichever lands second writes the example use; `tests/apps/builders` covers all three immediately). No README changes.

## Decisions

- **Keep `combo_box` for AppKit's free-text `NSComboBox`**: Keep AppKit's and Apple HIG's name rather than renaming to `suggest_field`; fixed-list selection is already `Ui.dropdown`, and the incompatible `ComboBoxProps` record prevents silent misports from Windows.

## Acceptance Criteria

- [ ] `platform/Ui.roc` exports `SecureFieldProps`, `secure_field`, `SearchFieldProps`, `search_field`, `ComboBoxProps`, and `combo_box`, and `platform/UiWords.roc` implements `lines` with `##`-documented `expect`s.
- [ ] Host implements `ui-secure-field` (redacted dumps/shown/captures), `ui-search-field` (clear button single-fire `input`), and `ui-combo-box` (`comboBoxSelectionDidChange` reading `itemObjectValue(at:)` and `completes = true`) under `@MainActor`.
- [ ] `host/interfaces.json` adds `_OBJC_CLASS_$_NSSecureTextField`, `_OBJC_CLASS_$_NSSearchField`, and `_OBJC_CLASS_$_NSComboBox` with AppKit Apple documentation evidence.
- [ ] `cli/Spec.roc` (byte-identical copy in `scripts/src/Spec.roc`) and `host/driver/Spec.swift` support the three locators, `clear`, `choose` on `combo-box`, `Host.controls` membership, and `expect-text` refusal on `secure-field`.
- [ ] `tests/star/controls/{correctness,perf}.roc` verify `line-lists` and `Linear` `suggestion lines` growth; Contacts and `tests/apps/builders` specs pass; `docs/{ui,lists,architecture-views,specs}.adoc` and `docs/search-config.tsv` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/platform/Ui.roc:442-467`, `1229-1248`, `1454-1482`
- https://developer.apple.com/documentation/appkit/nssecuretextfield
- https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/subrole/securetextfield
- https://developer.apple.com/documentation/appkit/nssearchfield
- https://developer.apple.com/documentation/appkit/nssearchfielddelegate
- https://developer.apple.com/documentation/appkit/nscombobox
- https://developer.apple.com/documentation/appkit/nscomboboxdelegate
