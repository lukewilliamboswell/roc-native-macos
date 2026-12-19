---
title: Add columns and a header to lists
area: collections
kind: feature
size: L
depends_on: ["Separate a list's row model from its table view", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/Lists.swift, host/window/Views.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, examples/contacts, bench/rows, tests/apps/builders, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/conventions.adoc, docs/search-config.tsv, models/list_columns.qnt, tests/star/collections, host/tests/ListColumnsModelTests.swift, platform/test.roc]
---

An app author can give `Ui.list` and `Ui.table_list` named columns with a header, and the user can resize the columns and drag them into another order. Today a list is one headerless column: `ListBox.init` (`host/elements/Lists.swift`) adds a single `NSTableColumn`, removes the header view, and sets `.inset`, and `tableView(_:viewFor:row:)` treats the row's view as that column's cell.

## Proposed API

```roc
## One column of a list. `key` names it to `sort` and to what the list
## remembers; `heading` is its header's title. Widths are in points.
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
## where the list sits, so a list in a sidebar draws as a source list.
ListStyle : [Automatic, Inset, FullWidth, Plain, SourceList]

ListProps := {
	columns : Columns ?? OneColumn,
	column_order : [Fixed, Reorderable] ?? Fixed,
	remember : [Forget, Remember(Str)] ?? Forget,
	style : ListStyle ?? Inset,
	stripes : [Plain, Striped] ?? Plain,
	opening_height : U32 ?? 320,
	height : Length ?? AtLeast(120),
	width : Length ?? FillAtLeast(240),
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

For Windows precedent, `roc-native-windows/platform/Ui.roc:1952` and `roc-native-windows/platform/FluentDataGrid.roc:682-700` provide `Ui.list_view` and `Ui.data_grid` backed by a `GridController` cell (`roc-native-windows/docs/guide-shells-and-grids.adoc:223-229`). Here each row's children are already arbitrary elements inside one `NSTableView`, so a prop on `Ui.list` and `Ui.table_list` covers both shapes, and AppKit saves widths and order via `remember`.

## Wire encoding (`platform/ListWords.roc`)

Add pure encoders/decoders to `platform/ListWords.roc` using an escaped line format so arbitrary `heading` text (tabs, newlines, backslashes) never corrupts fields:

- `columns_word : Columns -> Try(Str, [EmptyColumns, InvalidColumnKey(Str), DuplicateColumnKey(Str)])`:
  - `OneColumn` -> `"one"`.
  - `Columns([])` -> `Err(EmptyColumns)`.
  - Each `Column` encodes on its own line (`"\n"`-separated after `"many\n"`): `key \t width \t min_width \t max_width \t align \t resize \t escaped_heading`.
  - `key` must be non-empty and contain no control characters (`\t`, `\n`, `\r`); duplicate keys are rejected in `O(N)` via `Set`/`Dict`.
  - `min_width` is clamped to `>= 1`; if `max_width` is `AtMost(m)` with `m < min_width`, `m` is raised to `min_width`; `width` is clamped into `[min_width, max_width]`.
  - `escaped_heading` escapes `\`, `\t`, `\n`, `\r` (`\\`, `\t`, `\n`, `\r`), reversible by `parse_columns`.
- `Ui.list` / `Ui.table_list` crash with `"Ui.list: <reason>"` if `columns_word` returns `Err(...)` or if `remember` is `Remember("")` (empty autosave name).
- `column_order_word` (`"fixed"`, `"reorderable"`), `remember_word` (`"forget"`, `"remember:" ++ name`), `style_word` (`"automatic"`, `"inset"`, `"full-width"`, `"plain"`, `"source-list"`), and `stripes_word` (`"plain"`, `"striped"`).

## Host work

- `columns` attribute on `ui-list`: parse lines and build one `NSTableColumn` per column with `identifier = NSUserInterfaceItemIdentifier(key)` and header `title = unescapedHeading`. `OneColumn` keeps the single column and `table.headerView = nil`. Duplicate keys, empty column lists, or malformed lines call `fatal`.
- Cells: `tableView(_:viewFor:row:)` looks up the declared index `colIndex` for `tableColumn.identifier` in an `[NSUserInterfaceItemIdentifier: Int]` dictionary kept by `ListBox`, and returns the cell view wrapping `row.elementChildren[colIndex]`, cached per `(ObjectIdentifier(row), colIndex)`. Reordering displayed columns changes nothing in the node tree. In a multi-column list, `ui-row` uses no outer stack (`NSStackView`).
- Child count check: When a row in a `Columns` list is realized (or its children change), if its element child count does not equal the column count, call `fatal` naming the list, expected column count, and actual child count.
- Lazy rows & row height: Template rows stay deferred (`LazyRow`) until the table requests their first visible cell, when `Host.realize` builds every child cell of the row. `usesAutomaticRowHeights` stays `true`, and `estimate` uses the maximum fitting height across the first realized row's cells.
- Column behavior: `column_order` sets `allowsColumnReordering`; `resize` sets `.userResizingMask` vs `.none`; `min_width` / `max_width` set `minWidth` / `maxWidth`; `align` sets the header cell's alignment (`NSTextAlignment`) and cell child horizontal constraint alignment.
- Persistence: `remember: Remember(name)` sets `table.autosaveName` and `table.autosaveTableColumns = true` only when `Settings.current.specPath == nil` (spec runs never read or write `UserDefaults`). Before setting `autosaveName`, drop any unknown saved column keys or clamp saved widths to `[minWidth, maxWidth]`.
- Style & horizontal scroll: `style` sets `NSTableView.style` (deployment target is macOS 15.0, `docs/conventions.adoc` "Constraints to build with"); `stripes` sets `usesAlternatingRowBackgroundColors`. With `Columns`, enable `hasHorizontalScroller = true` so tables wider than the viewport scroll horizontally.

The cost model holds: the engine draws only the window's rows, resizing/reordering columns happens purely in AppKit with zero turns, and cell lookup is `O(1)`. Everything runs on `@MainActor`. `NSTableHeaderView` (plus any symbols named by `host/interfaces.json` audit with Apple docs evidence) joins AppKit in `host/interfaces.json`.

## Modelling

Quint. Add `models/list_columns.qnt` (`module list_columns_rules`). Precedent: `roc-native-windows/models/grid_columns.qnt`.

- State: `declared` (column keys in declared order), `shown` (displayed order), `width` (per key with `min`, `max`), `saved` (`None` or saved order + widths).
- Actions: `reorder`, `resize`, `save`, `restore`, `redeclare` (schema changes across launches).
- Invariants: `invPermutation` (`shown` is a permutation of `declared`), `invCellFollowsKey` (cell under any displayed column resolves to `declared` index of that key), `invWidthInBounds`, `invRestoreKnownOnly` (dropped keys removed, newly declared keys appended).
- Witness runs: `reorderThenResizeTest`, `restoreAfterColumnRemovedTest`.

Host replay test: `host/tests/ListColumnsModelTests.swift` replays generated traces and both witnesses against a real `ListBox` with three columns, invoking `table.moveColumn(_:toColumn:)` and checking `tableView(_:viewFor:row:)`, plus a seeded walk. Replay only: every transition runs on `@MainActor`.

roc-star. `tests/star/collections/correctness.roc` gains `column-words`: round-trips `ListWords.parse_columns(ListWords.columns_word(cols))` for headings with `\t`, `\n`, `\r`, `\\`, and Unicode; clamps widths; refuses empty column lists, duplicate keys, and control-char keys. `tests/star/collections/perf.roc` starts with workload `column words` encoding and decoding 4 to 256 columns with `max_growth: Linear`.

## Tests

A spec in `examples/contacts` verifies the header titles and the cells of `(list-row "Ada A. Liskov")`. Dump lines for `ui-list` gain `:columns (name city email)` in displayed order when `Columns` is set (omitted for `OneColumn` so existing dumps stay unchanged). Spec step `(move-column "email" 0)` reorders columns in `ListBox` as a user drag does. `tests/apps/builders` covers every `ListStyle`, striped rows, a locked column, horizontal scrolling, and a row with the wrong child count (expecting the one-sentence failure). `bench/rows` adds a three-column mode verifying its mount bound (`<= 150` rows created) holds with columns. Spec runs never read or write `UserDefaults`.

## Documentation

- `docs/ui.adoc`, "Lists" and "Props" (reference): `Column`, `Columns`, `ListStyle`, `remember`, `column_order`, `stripes`, and rules (`OneColumn` vs `Columns` row children, fatal error on child count mismatch, `Automatic` resolving inside sidebars). Add `term` rows to `docs/search-config.tsv` (`Column`, `Columns`, `ListStyle`).
- `docs/lists.adoc` (how-to): add "Show rows in a table" building Contacts' table step by step.
- `docs/architecture-views.adoc`, "Lists" (explanation) and "The vocabulary on the wire" (reference): explain cell-index mapping, zero-turn column resize/reorder, and document `columns`, `column-order`, `remember`, `style`, and `stripes`.
- `docs/specs.adoc` (reference): document `:columns` in dumps and `(move-column KEY INDEX)`.
- Release note: "Lists take columns with a header; `ListProps` gains `columns`, `column_order`, `remember`, `style`, and `stripes`."

## Examples

Home: Contacts (`examples/contacts`). The address book displays Name, Company, City, and Email columns that the user can resize and reorder, remembered between launches. Comments explain why row children match declared column order and what `remember` saves. `tests/apps/builders` holds the style, locked-column, and child-count-error fixtures.

## Decisions

- Add `columns` as a prop on `Ui.list` and `Ui.table_list` rather than a separate builder: Both share `NSTableView`, `RowModel`, and every subsequent list capability (selection, sort, groups, editing, drag); keeping one builder avoids duplicating `ListProps` across two widget families.
- Keep `columns` a static value rather than a `Signal`: A static `Columns` keeps cell-index validation unambiguous; dynamic show/hide via `NSTableColumn.isHidden` can be added as an explicit column prop later without breaking callers.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `Column`, `Columns`, `ListStyle`, and the five new `ListProps` fields with `??` defaults; `platform/ListWords.roc` encodes/decodes them safely and rejects empty column lists, duplicate/invalid keys, and empty `Remember("")`.
- [ ] `host/elements/Lists.swift` creates `NSTableColumn`s + header view, maps cells by column identifier across reorders, fails with a one-sentence error on row child-count mismatch, clamps widths, ignores `UserDefaults` during specs, and passes `host/interfaces.json` audit (`NSTableHeaderView`).
- [ ] `models/list_columns.qnt` passes `quint test` and `quint run --mbt` (all 4 invariants and 2 witnesses), and `host/tests/ListColumnsModelTests.swift` passes plain, ASan, and TSan runs.
- [ ] `tests/star/collections/{correctness,perf}.roc` (`column-words`, `max_growth: Linear`), `examples/contacts` specs, `tests/apps/builders` specs, and `bench/rows` 3-column mode pass.
- [ ] `docs/ui.adoc`, `docs/lists.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass cleanly.

## References

- `roc-native-windows/platform/Ui.roc:1880-1952`, `roc-native-windows/platform/FluentDataGrid.roc:682-785`, `roc-native-windows/docs/ui.adoc` "Report lists", `roc-native-windows/docs/guide-shells-and-grids.adoc:223-229` (Windows precedent).
- `https://developer.apple.com/documentation/appkit/nstableview`, `https://developer.apple.com/documentation/appkit/nstablecolumn`, `https://developer.apple.com/documentation/appkit/nstableview/style-swift.enum`, `https://developer.apple.com/documentation/appkit/nstableview/autosavename-swift.property`.
