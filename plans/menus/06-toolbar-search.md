---
title: Add a search field to the toolbar
area: menus
kind: feature
size: S
depends_on: ["Add a window toolbar with Ui.toolbar", "Give each element kind one file for its view, attributes and events", "Open several windows over one store with Ui.windows", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/window/Toolbar.swift, host/elements/ToolbarSearchKind.swift (new), host/app/Menus.swift, host/window/Keys.swift, host/window/WindowHost.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, host/PROVENANCE.md, cli/Spec.roc, scripts/src/Spec.roc, models/toolbar_items.qnt, host/tests/ToolbarItemsModelTests.swift, tests/star/menus/, tests/apps/menus/, docs/ui.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv]
---

An app puts a search field at the trailing edge of its toolbar, and Command-F (Edit > Find…) reveals the toolbar if hidden and focuses the field. Text and edits work like `Ui.text_field`.

## Proposed API

```roc
## Grey placeholder text inside an empty toolbar search field.
SearchPlaceholder : [SystemPlaceholder, Placeholder(Str)]

## A toolbar search field's handler, identifier, and placeholder.
ToolbarSearchProps(ctx) := {
	on_input : Handler(ctx),
	key : Str ?? "search",
	placeholder : SearchPlaceholder ?? SystemPlaceholder,
}

## A search field in the toolbar showing `value`; `on_input` receives the
## whole text on every edit, and `""` when cleared.
toolbar_search : Signal(ctx, Str), ToolbarSearchProps(ctx) -> Elem(ctx)
```

```roc
Ui.toolbar({}, [
	Ui.toolbar_button(new_contact, { key: "new" }),
	Ui.toolbar_flexible_space(),
	Ui.toolbar_search(cells.query.signal(), { on_input: cells.query.set_value(|_, text| text) }),
])
```

`toolbar_search` follows `Ui.text_field`'s signature and `on_input` behavior (`platform/Ui.roc`).

## Host work

`ui-toolbar-search` is a viewless child of `ui-toolbar` handled through `ElementKind` (`host/elements/ToolbarSearchKind.swift`) and `host/window/Toolbar.swift`, with attributes `key`, `value`, and optional `placeholder`, plus an `input` listener. Mounting more than one `ui-toolbar-search` in one toolbar, an empty `key`, or a duplicate `key` stops with `fatal`.

- `NSSearchToolbarItem` and IME safety: `ToolbarDelegate` builds an `NSSearchToolbarItem`, which AppKit sizes automatically, widens on focus, and collapses to a button when narrow. The host acts as `NSSearchFieldDelegate`: `controlTextDidChange` sends `input` through `Host.send` (entering `TurnQueue` if `applying` is true). Updating `value` skips `searchField.stringValue` writes while the field editor has IME marked text (`hasMarkedText()`) or already matches `stringValue`. Clicking the field's cancel button clears it and fires `input` with `""`.
- Edit > Find… (`Cmd-F`): while the key `WindowHost`'s toolbar has a mounted `ui-toolbar-search`, Edit > Find… (`Cmd-F`, enabled via `NSMenuItemValidation` only when mounted and no sheet/alert is attached) targets the host: if the toolbar is hidden (`!toolbar.isVisible`), it sets `toolbar.isVisible = true`, then makes `searchItem.searchField` the key window's `firstResponder`.
- Key dispatch: a focused search field sets `inText = true` in `Host.key(_:)` (`host/window/Keys.swift`), so plain-key shortcuts and non-Command/Control menu equivalents yield while typing.

Catalog (`host/interfaces.json`, `host/PROVENANCE.md`): add `_OBJC_CLASS_$_NSSearchToolbarItem` (and `_OBJC_CLASS_$_NSSearchField` if referenced directly by `swiftc`) under `AppKit` with `https://developer.apple.com/documentation/appkit/nssearchtoolbaritem` as evidence.

## Modelling

Quint: extends `models/toolbar_items.qnt` (`module toolbar_items_rules` + `module toolbar_items`, replay only on `@MainActor`).

- State added: `hasSearchField` per toolbar, and `focusedView`.
- Actions added (`step = any { nondet ... }` for `--mbt`): `focusSearch` (Edit > Find…), with `removeChild` and `toggleToolbarShown` able to remove or hide the search field.
- Invariants added (`allInvariants`): `invFindOnlyWithField`, `invFindShowsThenFocuses`, `invFocusNeverOnGoneField`.
- Witnesses added: `findWhileToolbarHiddenTest`, `fieldRemovedWhileFocusedTest`.
- Host test: `host/tests/ToolbarItemsModelTests.swift` adds `focusSearch` and both witnesses to trace replay and seeded walks.

roc-star: extends `tests/star/menus/correctness.roc` (`toolbar` target): `SystemPlaceholder` omits `placeholder`, `Placeholder(text)` preserves `text` (including `""`), and `value` matches input text byte for byte. No performance workload (`1` search field per toolbar; list filtering lives in Contacts' `perf.roc`).

## Tests

- `(toolbar-search)` locator (`cli/Spec.roc`, copied to `scripts/src/Spec.roc`, `host/driver/Spec.swift`) works with `fill` and `expect-text`.
- `Host.dumpWindow()` (`host/driver/Dump.swift`) prints `(search "ada")` (adding `:placeholder "..."` when set).
- `expect-menu-bar` shows Edit > Find… (`cmd+f`) only while a search field is mounted; `(press "cmd+f")` focuses it even if the toolbar was hidden.
- `tests/apps/menus`: filling and clearing `toolbar-search`, `SystemPlaceholder` vs `Placeholder("")`, hidden toolbar revealed by `Cmd-F`, and `fatal` on duplicate `ui-toolbar-search`.
- `platform/Ui.roc`: `##`-documented `expect`s for `toolbar_search` placeholder variants.

## Documentation

- `docs/ui.adoc`, "Toolbars" (reference): `toolbar_search`, `ToolbarSearchProps`, `SearchPlaceholder`, automatic sizing/collapse, Edit > Find… / Command-F, and showing hidden toolbars. Add `toolbar_search`, `ToolbarSearchProps`, `SearchPlaceholder` to `docs/search-config.tsv`.
- `docs/architecture-views.adoc`: "The vocabulary on the wire" (`ui-toolbar-search`) and "Toolbars" (`NSSearchFieldDelegate` and Find…).
- `docs/specs.adoc`: `(toolbar-search)` locator and dump form.
- Release notes: "Add `Ui.toolbar_search`."

## Examples

Tested in `tests/apps/menus` here. Contacts (`examples/contacts`) moves its search field into the toolbar in "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar".

## Performance

- **What can grow:** The length of the text, keys a second and the data the app filters with it. The field's own cost must not depend on the data or on other toolbar items.
- **Record:** The `tests/apps/menus` search spec, and a scenario in `bench/app` that types into the field while filtering 1,000, 16,000 and 128,000 rows.
- **Expected cost:** A key is 1 turn, and no `value` command comes back for text the app accepted. No window layout, no toolbar item rebuilt and no timer. Command-F costs no turn. Commands for a filter follow the rows in sight.
- **Look for:** The value echoed back on every key, the toolbar rebuilt when `value` changes, and the app's filter running over all its data on the page for each key.
- **Queries:** `turns`, `syncs` (`attr-apply`, `layout-pass`, `command-bytes`), `allocations` and `input_latency`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` exposes `SearchPlaceholder`, `ToolbarSearchProps`, and `toolbar_search` with `##`-documented `expect`s.
- [ ] `host/elements/ToolbarSearchKind.swift` and `host/window/Toolbar.swift` build `NSSearchToolbarItem`, guard IME marked text on `value` sync, handle `Cmd-F` / Edit > Find… per key `WindowHost` (revealing hidden toolbars and guarding on no attached sheet), set `inText = true` on focus, and stop `fatal` on duplicate `ui-toolbar-search` or duplicate/empty `key`.
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` add `_OBJC_CLASS_$_NSSearchToolbarItem` (and `_OBJC_CLASS_$_NSSearchField` if referenced) from Apple documentation without reading SDK `.tbd`s or headers.
- [ ] `models/toolbar_items.qnt` passes `quint test` and `quint run --mbt` (all search invariants and witnesses); `host/tests/ToolbarItemsModelTests.swift` passes under plain, ASan, and TSan builds.
- [ ] `tests/star/menus/correctness.roc`, `(toolbar-search)`, `tests/apps/menus` specs, `docs/`, `docs/search-config.tsv`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `NSSearchToolbarItem`: https://developer.apple.com/documentation/appkit/nssearchtoolbaritem
- `NSToolbarItem`: https://developer.apple.com/documentation/appkit/nstoolbaritem
- Human Interface Guidelines, Toolbars & Keyboards: https://developer.apple.com/design/human-interface-guidelines/toolbars, https://developer.apple.com/design/human-interface-guidelines/keyboards
