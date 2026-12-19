---
title: Add a search field to the toolbar
area: menus
kind: feature
size: S
depends_on: ["Add a window toolbar with Ui.toolbar", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Toolbar.swift, host/Menus.swift, host/Views.swift, host/Spec.swift, host/Dump.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, models/toolbar_items.qnt, host/tests/ToolbarItemsModelTests.swift, tests/star/menus/, tests/apps/menus, docs/ui.adoc, docs/architecture-views.adoc, docs/specs.adoc]
---

An app puts a search field at the trailing edge of its toolbar, where Mail, Notes and Finder have theirs, and Command-F moves the caret into it. The field's text is a signal and each edit is one event, as with `Ui.text_field`. Today an app's only text entry is a `Ui.text_field` or `Ui.text_area` inside the content (`platform/Ui.roc:474-523`), and after "Add a window toolbar with Ui.toolbar" a toolbar holds buttons, menus and spaces.

## Proposed API

```roc
## The grey text an empty search field shows: the system's "Search", or
## the app's own.
SearchPlaceholder : [SystemPlaceholder, Placeholder(Str)]

## A toolbar search field's handler and identity.
ToolbarSearchProps(ctx) := {
	on_input : Handler(ctx),
	key : Str ?? "search",
	placeholder : SearchPlaceholder ?? SystemPlaceholder,
}

## A search field in the toolbar showing `value`; `on_input` receives the
## whole text on every edit, and the empty text when the field is cleared.
toolbar_search : Signal(ctx, Str), ToolbarSearchProps(ctx) -> Elem(ctx)
```

```roc
Ui.toolbar({}, [
	Ui.toolbar_button(new_contact, { key: "new" }),
	Ui.toolbar_flexible_space(),
	Ui.toolbar_search(cells.query.signal(), { on_input: cells.query.set_value(|_, text| text) }),
])
```

The subject and `on_input` match `Ui.text_field` (`platform/Ui.roc:474-506`). roc-native-windows has no toolbar search field; its `Ui.search_box` is a control in the content (`platform/Ui.roc:1229-1238`).

## Host work

`ui-toolbar-search` is a child of `ui-toolbar` with the attributes `key`, `value` and `placeholder` and an `input` listener. The toolbar's delegate builds an `NSSearchToolbarItem` for it. AppKit sizes the field, widens it when it takes focus, and collapses it to a button when the toolbar is short of room.

The host is the delegate of the item's `searchField`. `controlTextDidChange` sends the node's `input` event with the field's text, the path a text field takes (`host/Views.swift:1081-1084`), on the main thread and one turn an edit. The `value` attribute sets `stringValue` when it differs from what the field shows. The field's cancel button clears it, which arrives as an edit to the empty text.

While a search field is mounted the Edit menu gains Find… with Command-F, targeted at the host, which makes the field the window's first responder. When the person has hidden the toolbar, Find… shows it first. Without a search field the item is absent.

A focused search field is text entry, so the key order treats it as any text field: element keymaps restricted to outside text skip it (`host/Keys.swift:139-146`).

The catalog gains `_OBJC_CLASS_$_NSSearchToolbarItem`, an AppKit symbol with its Apple documentation page as evidence, and any `NSSearchField` symbol the build's audit names. `NSSearchToolbarItem` needs macOS 11, below the platform's floor of macOS 15.

## Modelling

Quint: this issue extends `models/toolbar_items.qnt` from "Add a window toolbar with Ui.toolbar", which stays replay only: every transition is on the main thread. The field's text follows the path a `Ui.text_field` takes and adds no state. What it adds is Find…, an item of the menu bar that exists only while a search field is mounted and that acts on the toolbar.

- State added: whether a search field is among the children, and which view has focus.
- Actions added: `focusSearch` (Edit > Find…), with `removeChild` and `toggleToolbarShown` now able to take the field away.
- Invariants added. `invFindOnlyWithField`: Find… is in the bar exactly while a search field is mounted. `invFindShowsThenFocuses`: after `focusSearch` the toolbar is shown and the field has focus. `invFocusNeverOnGoneField`: focus is never on a field that was removed.
- Witnesses added: `findWhileToolbarHiddenTest`; `fieldRemovedWhileFocusedTest`.
- Host test: `host/tests/ToolbarItemsModelTests.swift` gains the action in its replay and its walk, and the two witnesses as cases of the same names.

roc-star: this issue extends the `menus` family.

- `tests/star/menus/correctness.roc`, target `toolbar`, gains the search field among its children. `SystemPlaceholder` renders no `placeholder` attribute, and `Placeholder(text)` renders that text for any text, the empty one included. The field's `value` is the signal's text, byte for byte.
- Performance: no workload. A toolbar has one search field, so there is no size to grow. Filtering the list is Contacts' logic, and "Polish contacts into an address book" has its suite.

## Tests

A new locator, `(toolbar-search)`, finds the field. `fill` sets its text as typing would and `expect-text` reads it, so a spec needs no keyboard focus. The toolbar's dump shows it as `(search "ada")`, with `:placeholder` when the app set one. `expect-menu-bar` shows Find… while the field is mounted, and `(press "cmd+f")` is heard.

`tests/apps/menus` has a spec that fills the field and expects the text the app received, and one that clears it. Contacts' `toolbar-search` spec is written by "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar".

## Documentation

- `docs/ui.adoc`, "Toolbars" (reference): the builder and its props, that AppKit sizes the field and collapses it to a button when the toolbar is short of room, that Edit > Find… and Command-F focus it, and that a hidden toolbar is shown first.
- `docs/architecture-views.adoc` (explanation): "The vocabulary on the wire" gains the element, and "Toolbars" the field's delegate and Find….
- `docs/specs.adoc` (reference): "Locators" gains `toolbar-search` and "Dumps" the form.
- Release notes: "Add `Ui.toolbar_search`."

## Examples

Contacts (`examples/contacts`) is the home. The feature is covered in the fixture `tests/apps/menus`, and Contacts takes it in "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar". There its search field moves from the top of its sidebar (`examples/contacts/src/main.roc:41`) into the toolbar, where a Mac user looks for it, and Command-F reaches it. The comment on the field says the text is still one signal that feeds the list's query, so moving the field changed no logic. The search itself and its roc-star suite belong to "Polish contacts into an address book".

This issue does not edit Contacts.

## References

- `NSSearchToolbarItem`: https://developer.apple.com/documentation/appkit/nssearchtoolbaritem
- `NSToolbarItem`, on search fields in toolbars: https://developer.apple.com/documentation/appkit/nstoolbaritem
- Toolbars, which place a search field at the trailing edge: https://developer.apple.com/design/human-interface-guidelines/toolbars
- Standard keyboard shortcuts (Find is Command-F): https://developer.apple.com/design/human-interface-guidelines/keyboards
