---
title: Group a list's rows under section headers
area: collections
kind: feature
size: M
depends_on: ["Let the app own which list row is selected", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Lists.swift, host/Views.swift, host/Spec.swift, host/Dump.swift, examples/contacts, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, platform/ListWords.roc, models/list_selection.qnt, tests/star/collections, examples/contacts/logic, examples/contacts/tests/star, tests/apps/builders, host/tests/ListSelectionModelTests.swift]
---

An app author can put section headers among a list's rows: the letters of a contact list, the days of a log. AppKit draws them as group rows, which span the columns, cannot be selected, and stay at the top of the list while their section scrolls under them. Today every child of a list is a selectable row: `Ui.row` is the only row builder (`platform/Ui.roc:372-379`), and the host implements no `tableView(_:isGroupRow:)`.

## Proposed API

```roc
## What a row is in its list: one of its items, or the header of the
## section that follows.
RowKind : [Item, SectionHeader]

RowProps(ctx) := {
	kind : Signal(ctx, RowKind) ?? Engine.const(Item),
	# and the fields it has
}

## Whether the header of the section being read stays at the top of the
## list. `Auto` floats it where the list holds every row, and scrolls it
## with the rows in a `table_list`.
SectionHeaders : [Auto, Floating, Scrolling]

ListProps(ctx) := {
	section_headers : SectionHeaders ?? Auto,
	# and the fields it has
}
```

```roc
Ui.table_list(
	{},
	cells.lines,
	{ query, plan },
	|_key, line|
		Ui.row(
			{
				kind: line.signal().map(|l| match l { Letter(_) => SectionHeader, Person(_) => Item }),
				selected: Engine.const(Unselected),
				on_select: Engine.handle(|_| []),
			},
			[Ui.text(line.signal().map(title_of), {})],
		),
)
```

`kind` is a signal because every row of a `table_list` comes from one template, and a template's root element has one name. The app's table therefore holds the headers as rows of their own, as this one does with `Letter` and `Person`.

Windows nests rows in groups: `Ui.list_group(key, heading, rows)` (roc-native-windows `platform/Ui.roc:1989-1998`), which fits a list handed whole as data. A windowed table is flat, so here a header is a row among rows, which is also how `NSTableView` models it.

## Host work

`kind` crosses as the attribute `kind` on `ui-row`, `item` or `section`.

- `tableView(_:isGroupRow:)` answers from the attribute of the row at that index, and `tableView(_:shouldSelectRow:)` refuses a group row. A group row sends no `select`, and its `selected` attribute is ignored. A placeholder is never a group row.
- In a list with columns, a group row's first element child is its view and spans the columns; other children are a fatal error naming the list.
- `section_headers` sets `floatsGroupRows`. A floating header is the last group row above the visible rows, and AppKit can only float a row the table holds. In a `table_list` a section longer than the window scrolls its header out of the window, the row becomes a placeholder, and nothing floats. So `Auto` floats in `Ui.list` and scrolls in `Ui.table_list`, and `Floating` on a `table_list` is honoured only while the window holds the header.
- A row whose `kind` changes is reloaded at its index.

The cost model does not change: a header is one more row of the window.

The delegate calls run on the main thread. No catalog change.

## Modelling

Quint. This issue extends `models/list_selection.qnt` with a row's kind, since a section header changes what can be selected.

- State added: `kind` per held row, item or section; `floating`, the row AppKit floats, or none.
- Actions added: `engineSetKind`, `userSelect` on a section, `scroll`, and `windowDropsRows` taking a header with it.
- Invariants added: `invSectionNeverHighlighted`, no section row is in the highlight whatever its `selected` attribute says; `invNoSelectAtSection`, no `select` event is sent at one; `invFloatingIsHeld`, the floating row is a held section row; `invPlaceholderIsItem`.
- Witness runs: `selectedRowBecomesSectionTest`, where the highlight is dropped and nothing is sent, and `headerLeavesWindowTest`, where nothing floats.

`host/tests/ListSelectionModelTests.swift` gains these actions and both runs. Replay only: every transition is on the main thread.

roc-star. `examples/contacts/tests/star/correctness.roc` gains a target over `Book.sectioned`, which turns sorted contacts into lines: every header is followed by at least one contact that belongs under it, the contacts keep their order, and there is one header per distinct first letter. `examples/contacts/tests/star/perf.roc` gains `sectioned`, linear in contacts. `tests/star/collections/correctness.roc` gains `kind-words`.

## Tests

`(list-row "L")` finds a header by its text, and `(select (list-row "L"))` fails with a message that the row is a section header. The dump marks a header row `:section true` and a list `:floating "L"` when a header floats. Contacts' spec scrolls into the L's and expects the floating header. `tests/apps/builders` holds the same rows in a `table_list` with a window shorter than a section, where the spec expects no floating header.

## Documentation

- `docs/ui.adoc`, "Lists" (reference): `RowKind` and `SectionHeaders`, with the rules that the app's table holds the headers as rows, that a header is never selected, and that a header floats in `Ui.list` but scrolls away in `Ui.table_list` once its section is longer than the window.
- `docs/lists.adoc`, "Show rows in a table" (how-to) gains the step "Group rows under headers": the lines an app derives and the row template's `kind`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): `kind` and `section-headers`.
- `docs/specs.adoc` (reference): the locator and the dump fields.
- Release note: "List rows take `kind: SectionHeader`; lists take `section_headers`."

## Examples

Home: Contacts (`examples/contacts`). Sorted by name, the address book shows a header for each letter, as the system's Contacts does, and the letter stays at the top while its people scroll. A reader learns from the new code how `Book.sectioned` puts headers among the rows and why a header is a row of its own. `README.md` gains nothing.

`tests/apps/builders` gets the windowed case.

## Open questions

Should a floating header work in a `table_list` whose sections are longer than the window? It would take the engine drawing one row outside the window, the header of the first visible row, which is a roc-signals change (a view that keeps named keys drawn whatever the window). I recommend shipping without it and opening that request when an app needs it.

## References

- roc-native-windows `platform/Ui.roc:1989-1998`, `platform/FluentCollections.roc:99-107`.
- https://developer.apple.com/documentation/appkit/nstableview/floatsgrouprows
- https://developer.apple.com/documentation/appkit/nstableviewdelegate
