---
title: Add columns and a header to lists
area: collections
kind: feature
size: L
depends_on: ["Separate a list's row model from its table view", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Lists.swift, host/Views.swift, host/Dump.swift, host/interfaces.json, examples/contacts, bench/rows, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, platform/ListWords.roc, models/list_columns.qnt, tests/star/collections, docs/contributing.adoc, tests/apps/builders, host/tests/ListColumnsModelTests.swift, platform/test.roc]
---

An app author can give `Ui.list` and `Ui.table_list` named columns with a header, and the user can resize the columns and drag them into another order. Today a list is one headerless column: `ListBox` adds a single `NSTableColumn`, removes the header view and fixes the style to inset (`host/Lists.swift:75-81`), and a row's whole view is that column's cell (`host/Lists.swift:257-281`). An app that wants a table of names, cities and addresses lays each row out as a stack and has no headings.

## Proposed API

```roc
## One column of a list. `key` names it to `sort` and to what the list
## remembers; `heading` is its header's title. Widths are points.
Column := {
	key : Str,
	heading : Str,
	width : U32 ?? 120,
	min_width : U32 ?? 40,
	max_width : [Unbounded, AtMost(U32)] ?? Unbounded,
	align : [Leading, Center, Trailing] ?? Leading,
	resize : [Resizable, Locked] ?? Resizable,
}

## A list's columns: the one headerless column a plain list has, or named
## columns under a header.
Columns : [OneColumn, Columns(List(Column))]

## How AppKit draws the table (NSTableView.Style). `Automatic` follows
## where the list sits, so a list in a sidebar is drawn as a source list.
ListStyle : [Automatic, Inset, FullWidth, Plain, SourceList]

ListProps := {
	columns : Columns ?? OneColumn,
	column_order : [Fixed, Reorderable] ?? Fixed,
	remember : [Forget, Remember(Str)] ?? Forget,
	style : ListStyle ?? Inset,
	stripes : [Plain, Striped] ?? Plain,
	# and opening_height, height and width, as today
}
```

With `Columns`, the children of each `Ui.row` are its cells, one per column in the order the columns are declared:

```roc
Ui.table_list(
	{
		columns: Columns([
			{ key: "name", heading: "Name", width: 180 },
			{ key: "city", heading: "City" },
			{ key: "email", heading: "Email", width: 220 },
		]),
		remember: Remember("contacts"),
	},
	cells.contacts,
	{ query: cells.search.signal(), plan },
	|key, contact| Ui.row(
		{ on_select: picked(key) },
		[
			Ui.text(contact.signal().map(|c| c.name), {}),
			Ui.text(contact.signal().map(|c| c.city), { color: SecondaryLabel }),
			Ui.text(contact.signal().map(|c| c.email), { color: SecondaryLabel }),
		],
	),
)
```

Windows has two builders for this. `Ui.list_view` takes a signal of the whole list as text cells, and `Ui.data_grid` takes a table and a renderer per column (roc-native-windows `platform/Ui.roc:1952`, `platform/FluentDataGrid.roc:682-700`). Here a row's children are already arbitrary elements and both are one `NSTableView`, so one prop on the existing builders covers both. Windows keeps column widths and order in a `GridController` cell the app owns (roc-native-windows `docs/guide-shells-and-grids.adoc:223-229`). AppKit keeps them itself and saves them under a name, so `remember` replaces the controller. Windows' `ColumnWidth` (`Auto`, `FitContent`, `Fill`, `Weighted`) has no `NSTableColumn` counterpart: a column has a width with a minimum and a maximum, and the table shares spare room between resizable columns.

## Host work

`columns` crosses as one attribute on `ui-list`, one column a line, its fields separated by tabs with the heading last. The host builds an `NSTableColumn` per line, identified by its key, and gives the table a header view. `OneColumn` keeps today's single column and no header.

- A cell. `tableView(_:viewFor:row:)` returns, for a column, the view of the row's element child at that column's declared index, wrapped in an `NSTableCellView` and kept per row and column. The declared index comes from the column's identifier, so the user reordering columns changes nothing in the node tree. In a list with columns a `ui-row` has no stack of its own.
- A row whose element children do not number the columns is a fatal error that names the list and both counts.
- Rows still wait to be built. A template row is hole values until the table asks for its first cell, when `Host.realize` builds every cell of the row.
- Row heights stay automatic (`usesAutomaticRowHeights`), and the first drawn row still sets the estimate for placeholders.
- `column_order: Reorderable` sets `allowsColumnReordering`; `resize` sets each column's resizing mask; `min_width` and `max_width` set `minWidth` and `maxWidth`.
- `remember: Remember(name)` sets `autosaveName` and `autosaveTableColumns`, so AppKit keeps the widths and the order in `UserDefaults`. A spec run ignores it, so a dump never depends on an earlier run.
- `style` sets `NSTableView.style` (macOS 11; the host's deployment target is 15.0, `docs/contributing.adoc:74`). `stripes` sets `usesAlternatingRowBackgroundColors`.
- Columns wider than the list scroll sideways: the list's scroll view gets a horizontal scroller.

The cost model does not change. The engine draws the window's rows, each row is one small node until shown, and the host makes views for the visible rows, now one per column. Resizing and reordering columns are AppKit's work alone and cost no turn.

Everything runs on the main thread. The class `NSTableHeaderView` joins AppKit's entries in `host/interfaces.json`, with whatever else the build's audit names.

## Modelling

Quint. This issue adds `models/list_columns.qnt`, the one model of a list's columns: their order here, the header's arrow and the open editor in the issues that add them. The precedent is `roc-native-windows/models/grid_columns.qnt`.

- State: `declared`, the column keys in the order the app declares them; `shown`, the order on screen; `width`, a width per key; `saved`, what AppKit has autosaved under the list's name, or nothing.
- Actions: `reorder` (the user drags a header), `resize`, `save`, `restore` (a launch that finds saved state) and `redeclare` (the next launch declares different columns, as after an update of the app).
- Invariants: `invPermutation`, `shown` is a permutation of `declared`; `invCellFollowsKey`, the cell under a column is the row's child at that key's declared index, whatever the order on screen; `invWidthInBounds`; `invRestoreKnownOnly`, a saved column the app no longer declares is dropped and a new one is appended.
- Witness runs: `reorderThenResizeTest` and `restoreAfterColumnRemovedTest`.

Its host test is `host/tests/ListColumnsModelTests.swift`. It replays the model's traces against a `ListBox` with three columns, moving a column with `moveColumn(_:toColumn:)` and checking that `tableView(_:viewFor:row:)` still returns each row's child for its key; it restates both witness runs and runs a seeded walk. Replay only: every transition is on the main thread.

roc-star. `tests/star/collections/correctness.roc` gains the target `column-words` over the encoder in `platform/ListWords.roc`: the attribute has one line per column and the same number of tabs on every line whatever a heading holds, so a tab or a newline in a heading cannot shift a field; widths survive unchanged; an empty column list is refused. `tests/star/collections/perf.roc` starts here with the workload `column words`, which encodes 4 to 256 columns and must grow linearly.

## Tests

A spec in Contacts expects the header's titles and the cells of a row found with `(list-row "Ada A. Liskov")`. The dump of a list gains `:columns (name city email)` in displayed order, and a step `(move-column "email" 0)` reorders as a drag does, so a spec can check that cells follow their columns. `tests/apps/builders` holds the cases an address book has no use for: every `ListStyle`, striped rows, a locked column, and a row with the wrong number of cells, whose spec expects the one-sentence failure. `bench/rows` gains a three-column mode run by its specs, so its bound (a mount creates at most 150 rows) is checked with columns too. A spec run never reads or writes autosaved state.

## Documentation

- `docs/ui.adoc`, "Lists" and "Props" (reference): columns, what a row's children are with them, `Column`, `Columns`, `ListStyle` and `remember`, with their defaults. The limits go here: widths and order are the user's and are saved per `remember` name, a row's children must number the columns or the app stops with a message, and `style: Automatic` follows where the list sits.
- `docs/lists.adoc` (how-to): a new section, "Show rows in a table", which builds Contacts' table step by step: declare the columns, give a row its cells, name what to remember. The later list issues add their steps to it.
- `docs/architecture-views.adoc`, "Lists" (explanation) says how a row's children become cells and why reordering costs no turn; "The vocabulary on the wire" (reference) gains `columns`, `column-order`, `remember`, `style` and `stripes`.
- `docs/specs.adoc` (reference): the dump's `:columns` and the `move-column` step.
- Release note: "Lists take columns with a header; `ListProps` gains `columns`, `column_order`, `remember`, `style` and `stripes`."

## Examples

Home: Contacts (`examples/contacts`). The address book shows its people under Name, Company, City and Email columns the user can resize and reorder, remembered between launches. A reader of the new code learns from its comments why a row's children are in column order, what `remember` names, and what to change to add a column. `README.md` links to "Show rows in a table" and gains no walkthrough.

`tests/apps/builders` gets the contrived cases. The long list stays where "Polish contacts into an address book" puts it, the 10,000-card import fixture, and in `bench/rows`.

## Open questions

- A separate builder, or a prop? I recommend the prop: the view is the same `NSTableView`, the rows are the same rows, and every later list feature then applies to both shapes without a second set of props.
- Should `columns` be a signal, so an app can show and hide columns? I recommend a plain value now. `NSTableColumn.isHidden` makes hiding cheap to add later, and a list has no `_s` form today (`docs/ui.adoc:54-56`).

## References

- roc-native-windows `platform/Ui.roc:1880-1952` (`Column`, `list_view`), `platform/FluentDataGrid.roc:682-785`, `docs/ui.adoc` "Report lists".
- https://developer.apple.com/documentation/appkit/nstableview
- https://developer.apple.com/documentation/appkit/nstablecolumn
- https://developer.apple.com/documentation/appkit/nstableview/style-swift.enum
- https://developer.apple.com/documentation/appkit/nstableview/autosavename-swift.property
