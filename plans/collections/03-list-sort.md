---
title: Sort a list from its column headers
area: collections
kind: feature
size: S
depends_on: ["Add columns and a header to lists", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Lists.swift, host/Views.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, host/interfaces.json, examples/contacts, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, platform/ListWords.roc, models/list_columns.qnt, tests/star/collections, examples/contacts/logic, examples/contacts/tests/star, bench/rows, tests/apps/builders, host/tests/ListColumnsModelTests.swift]
---

A user clicks a column header to sort by it and clicks again to reverse the order, and the header shows AppKit's sort arrow. The host reports which column and direction the user asked for; the app sorts its rows and says which order it now shows. This needs the header from "Add columns and a header to lists"; today a list has no header (`host/Lists.swift:78`).

## Proposed API

```roc
## The column a list is sorted by, and which way. The app sorts the rows;
## this only says what the header shows.
ColumnSort : [Unsorted, Ascending(Str), Descending(Str)]

Column := {
	sort : [Unsortable, Sortable] ?? Unsortable,
	# and the fields it has
}

ListProps(ctx) := {
	sort : Signal(ctx, ColumnSort) ?? Engine.const(Unsorted),
	on_sort : [Ignored, Handled(HandlerOf(ctx, ColumnSort))] ?? Ignored,
	# and the fields it has
}
```

```roc
Ui.table_list(
	{
		columns: Columns([{ key: "name", heading: "Name", sort: Sortable }, { key: "city", heading: "City", sort: Sortable }]),
		sort: cells.order.signal(),
		on_sort: Handled(Engine.handle(|asked| [cells.order.set(asked)])),
	},
	cells.contacts,
	{ query: cells.order.signal().map2(cells.search.signal(), |order, search| { order, search }), plan },
	row,
)
```

`ColumnSort` is Windows' type unchanged (roc-native-windows `platform/Ui.roc:1909-1911`). The event differs. Windows sends the pressed column's key in `on_column_press` and the app works out the direction (roc-native-windows `docs/ui.adoc`, "Report lists"). AppKit already decides the direction of a header click, so the host reports the whole request, `Ascending("name")`, and the app may still answer with any order it likes. `ListProps` gains a `ctx` parameter here, since it now holds a signal and a handler.

## Host work

A `Sortable` column gets a `sortDescriptorPrototype` whose key is the column's key. A header click then changes the table's `sortDescriptors`, and AppKit calls the data source's `tableView(_:sortDescriptorsDidChange:)`. The host:

1. reads the first descriptor and sends a `sort` event on the list, with the text `ascending KEY` or `descending KEY`;
2. sets `sortDescriptors` back to what the `sort` attribute says, so the arrow keeps showing the engine's order until the engine answers in that turn. A checkbox does the same with its state (`host/Views.swift:1054-1060`).

The `sort` attribute is `none`, `ascending:KEY` or `descending:KEY`. A key that names no column is a fatal error. The host sorts nothing itself. AppKit keeps earlier descriptors as secondary keys; the host reports only the first, and sorting by several columns is left out.

The cost is the app's query. For a `table_list`, a new sort is a new query, which rebuilds the engine's view in the size of the table, as a new filter does (`platform/Engine.roc:290-291`). The rows drawn stay the window's.

The event and the delegate call run on the main thread. `NSSortDescriptor` is a Foundation class the catalog does not hold yet: it joins Foundation's entries in `host/interfaces.json`.

## Modelling

Quint. This issue extends `models/list_columns.qnt` with the header's arrow.

- State added: `arrow`, what the header shows; `sort`, the engine's `sort` attribute.
- Actions added: `pressHeader` (AppKit changes its sort descriptors and calls the data source), `reportSort` (the host sends `sort` and puts the descriptors back) and `engineSort` (the engine writes the attribute).
- Invariants added: `invArrowIsEngine`, outside the delegate call the arrow equals the attribute; `invNoEcho`, the host putting the descriptors back sends no second `sort` event; `invSortNamesColumn`, the attribute names a declared, sortable column or nothing.
- Witness runs: `pressTwiceReversesTest`, and `appRefusesSortTest`, where the handler writes nothing and the arrow stays where it was.

`host/tests/ListColumnsModelTests.swift` gains these actions and runs: it sets `sortDescriptors` on a `ListBox` as a click does and checks the event sent and the descriptors afterwards. Replay only: every transition is on the main thread.

roc-star. `tests/star/collections/correctness.roc` gains `sort-words`: `ColumnSort` to its attribute word and back is the identity for any key, including keys with spaces, and the payload decoder accepts exactly `ascending KEY` and `descending KEY`. The growth that matters is the app's sort. Contacts' suites, which "Polish contacts into an address book" starts over `logic/Book.roc`, gain the orders a header can ask for: `examples/contacts/tests/star/correctness.roc` checks that `Book.sorted_by` gives a permutation of the book for every column and direction, that each comparator is a total order consistent with equality, and that sorting twice gives the same list; `examples/contacts/tests/star/perf.roc` measures `sorted by company` and `sorted by city` from 250 to 16,000 contacts, `max_growth: NLogN`. The engine's own cost of a new query is the size of the table (`platform/Engine.roc:290-291`); a `bench/rows` spec holds it.

## Tests

Two spec steps, named as Windows names them (roc-native-windows `docs/spec-runner.adoc:89-96`): `(press-column "name")` presses that column's header in the one list that has it, and `(expect-sort "name" ascending)` checks the arrow, with `(expect-sort "")` for none. The dump shows `:sort (name ascending)`. Contacts' spec presses a header twice and expects the first row each time. A `bench/rows` spec sorts 200,000 rows and bounds the rows created at one window.

## Documentation

- `docs/ui.adoc`, "Lists" (reference): `Column.sort`, `ListProps.sort` and `on_sort`, with the rule that the app sorts and the header only shows it, that a sort is a new query and costs a pass over the table, and that only the first sort key is reported. "Events" gains `sort`.
- `docs/lists.adoc`, "Show rows in a table" (how-to) gains the step "Sort from a header": the cell that holds the order and the query that reads it.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): the `sort` attribute and event.
- `docs/specs.adoc` (reference): the two steps and the dump field.
- Release note: "A list's header sorts: `Column.sort`, `ListProps.sort` and `on_sort`."

## Examples

Home: Contacts (`examples/contacts`). A click on Name, Company or City sorts the address book, and the order is kept while the user searches. A reader learns from the new code that one cell holds the order, that the query reads it beside the search text, and where to add a column's comparator. `README.md` gains nothing.

`tests/apps/builders` gets an unsortable column beside a sortable one and a handler that refuses a sort.

## References

- roc-native-windows `platform/Ui.roc:1909-1952`, `docs/ui.adoc` "Report lists".
- https://developer.apple.com/documentation/appkit/nstableviewdatasource
- https://developer.apple.com/documentation/appkit/nstablecolumn
- https://developer.apple.com/documentation/foundation/nssortdescriptor
