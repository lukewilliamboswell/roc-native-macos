---
title: Sort a list from its column headers
area: collections
kind: feature
size: S
depends_on: ["Add columns and a header to lists", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/Lists.swift, host/window/Views.swift, host/driver/Spec.swift, host/driver/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, host/interfaces.json, examples/contacts, examples/contacts/logic, examples/contacts/tests/star, bench/rows, tests/apps/builders, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, models/list_columns.qnt, tests/star/collections, host/tests/ListColumnsModelTests.swift]
---

A user clicks a column header to sort by it and clicks again to reverse the order, and the header shows AppKit's sort arrow. The host reports which column and direction the user asked for; the app sorts its rows and says which order it now shows. Today a list has no sort descriptors (`host/elements/Lists.swift`).

## Proposed API

```roc
## The column a list is sorted by, and which way. The app sorts the rows;
## this only says what the header shows.
ColumnSort : [Unsorted, Ascending(Str), Descending(Str)]

Column := {
	key : Str,
	heading : Str,
	width : U32 ?? 120,
	min_width : U32 ?? 40,
	max_width : [Unbounded, AtMost(U32)] ?? Unbounded,
	align : [Leading, Center, Trailing] ?? Leading,
	resize : [Resizable, Locked] ?? Resizable,
	sort : [Unsortable, Sortable] ?? Unsortable,
}

ListProps(ctx) := {
	label : Signal(ctx, Str),
	columns : Columns ?? OneColumn,
	column_order : [Fixed, Reorderable] ?? Fixed,
	remember : [Forget, Remember(Str)] ?? Forget,
	style : ListStyle ?? Inset,
	stripes : [Plain, Striped] ?? Plain,
	sort : Signal(ctx, ColumnSort) ?? Engine.const(Unsorted),
	on_sort : [Ignored, Handled(HandlerOf(ctx, ColumnSort))] ?? Ignored,
	opening_height : U32 ?? 320,
	height : Length ?? AtLeast(120),
	width : Length ?? FillAtLeast(240),
}
```

```roc
Ui.table_list(
	{
		label: "Contacts",
		columns: Columns([
			{ key: "name", heading: "Name", sort: Sortable },
			{ key: "city", heading: "City", sort: Sortable },
		]),
		sort: cells.order.signal(),
		on_sort: Handled(Engine.handle(|asked| [cells.order.set(asked)])),
	},
	cells.contacts,
	{ query: cells.order.signal().map2(cells.search.signal(), |order, search| { order, search }), plan },
	row,
)
```

`ListProps` gains its `ctx` type parameter here (or in `04-list-selection.md`, whichever lands first). `ColumnSort` follows `roc-native-windows/platform/Ui.roc:1909-1911` (`roc-native-windows/docs/ui.adoc` "Report lists"). Unlike Windows' `on_column_press(key)` where the app toggles direction, AppKit already resolves direction on header click, so the host reports the requested `ColumnSort` directly and the app remains free to honor, clamp, or ignore it.

## Wire encoding (`platform/ListWords.roc`)

- Extend column line encoding with `sort` (`"sortable"` or `"unsortable"`).
- `sort_word : ColumnSort -> Str`: `Unsorted` -> `"none"`, `Ascending(k)` -> `"ascending:" ++ k`, `Descending(k)` -> `"descending:" ++ k` (crashing if `k` is empty or contains `\n`).
- `parse_sort_event : Str -> Try(ColumnSort, [BadSortEvent(Str)])`: accepts `"ascending " ++ key` and `"descending " ++ key` (preserving spaces inside `key`, rejecting empty `key` or `\n`).

## Host work

A `Sortable` column receives `column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)`. Clicking a header updates `table.sortDescriptors` and calls `tableView(_:sortDescriptorsDidChange:)`. Inside that delegate method (guarded by `!quiet && !host.applying`):

1. Read `table.sortDescriptors.first`. If present with a valid `key` belonging to a `Sortable` column, send `sort` on the `ui-list` node with `"ascending \(key)"` or `"descending \(key)"`.
2. Immediately restore `table.sortDescriptors` to match the current `sort` attribute (using `quiet = true`) so the header arrow keeps showing the engine's current order until the engine updates `sort` in the turn. (Same echo-prevention pattern as `toggled(_:)` in `host/window/Views.swift`.)

Rules and edge cases:

- Invalid or unsortable `sort` attribute: if the engine writes `ascending:KEY` or `descending:KEY` naming an unknown column, a column in a `OneColumn` list, or an `Unsortable` column, call `fatal` naming the list and key.
- Secondary sort descriptors: AppKit appends prior descriptors; the host reads only `.first` and clears any secondary descriptors when applying `sort` so the header displays at most one arrow.
- Empty lists (`total == 0`): header clicks still emit `sort` so the app can update its active order even while filtered to zero rows.
- Ignored clicks: when `on_sort` is `Ignored` (or handler ignores the request), `sortDescriptors` snaps back to the engine's `sort` attribute without sending/changing anything.
- Cost: sorting a `table_list` updates `query`, which rebuilds the engine view in `O(table)` (`platform/Engine.roc:290-291`); visible views stay bounded by the window. Everything runs on `@MainActor`. `NSSortDescriptor` joins Foundation entries in `host/interfaces.json` with Apple documentation provenance.

## Modelling

Quint. Extend `models/list_columns.qnt` with sort state.

- State added: `arrow` (`Unsorted` or `{ key, dir }`), `sortAttr` (`Unsorted` or `{ key, dir }`), `sortableKeys`.
- Actions added: `pressHeader(key)` (user clicks a sortable column), `reportSort` (host sends `sort` and restores `sortDescriptors`), `engineSort(val)` (engine writes `sort`).
- Invariants added: `invArrowIsEngine` (outside `pressHeader`, `arrow == sortAttr`), `invNoEcho` (restoring `sortDescriptors` emits zero `sort` events), `invSortNamesColumn` (`sortAttr` is `Unsorted` or names a declared `Sortable` column).
- Witness runs: `pressTwiceReversesTest`, `appRefusesSortTest` (handler leaves `sort` untouched and arrow stays at previous state).

Host replay test: `host/tests/ListColumnsModelTests.swift` adds header-click transitions (`pressColumn` / `sortDescriptorsDidChange:`) and both witness runs on `ListBox`. Replay only on `@MainActor`.

roc-star.

- `tests/star/collections/correctness.roc`: add `sort-words` checking round-trip of `ColumnSort` (including keys with spaces and punctuation) through `sort_word` / `parse_sort_event` and rejection of `""`, `"none"`, `"ascending "`, `"descending "`, and newlines.
- `examples/contacts/tests/star/correctness.roc`: `Book.sorted_by` returns a permutation of the contacts for every sortable column and direction, each comparator is a strict total order consistent with equality, and sorting twice is idempotent.
- `examples/contacts/tests/star/perf.roc`: `sorted by company` and `sorted by city` over 250 to 16,000 contacts, `max_growth: NLogN`.

## Tests

Add two spec steps (precedent: `roc-native-windows/docs/spec-runner.adoc:89-96`): `(press-column KEY)` and `(expect-sort KEY DIRECTION)` (with `(expect-sort "")` for `Unsorted`), mirrored across `cli/{Spec,SpecRun}.roc` and `scripts/src/{Spec,SpecRun}.roc`. Dumps show `:sort (key ascending)` only when sorted (omitted when `Unsorted`). Contacts' spec presses a header twice and checks the first row each time. `tests/apps/builders` covers an unsortable column beside a sortable one and an ignored `on_sort`. `bench/rows` adds a spec sorting 200,000 rows bounded to one window of realized rows.

## Documentation

- `docs/ui.adoc`, "Lists" and "Events" (reference): `ColumnSort`, `Column.sort`, `ListProps.sort`, `ListProps.on_sort`, `sort` event, and the rule that the app sorts while the header only reflects `sort`. Add `ColumnSort` to `docs/search-config.tsv`.
- `docs/lists.adoc`, "Show rows in a table" (how-to): add "Sort from a header".
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): `sort` attribute and event.
- `docs/specs.adoc` (reference): `(press-column ...)`, `(expect-sort ...)`, and `:sort` dump field.
- Release note: "A list's header sorts: `Column.sort`, `ListProps.sort`, and `on_sort`."

## Examples

Home: Contacts (`examples/contacts`). Clicking Name, Company, or City sorts the address book and preserves the chosen sort across searches. Comments explain where the order cell lives, how the query reads it alongside the search string, and how to add a new column comparator. `tests/apps/builders` hosts the unsortable-column and refused-sort fixtures.

## Acceptance Criteria

- [ ] `platform/Ui.roc` adds `ColumnSort`, `Column.sort`, and `ListProps(ctx).{sort, on_sort}`; `platform/ListWords.roc` encodes/decodes column sort attributes and events safely (including keys with spaces).
- [ ] `host/elements/Lists.swift` wires `NSSortDescriptor` prototypes on `Sortable` columns, dispatches `sort` and restores `sortDescriptors` without echo, rejects unknown/unsortable `sort` attributes with `fatal`, and passes `host/interfaces.json` audit (`NSSortDescriptor`).
- [ ] `models/list_columns.qnt` passes `quint test` and `quint run --mbt` with all sort invariants and both witnesses, and `host/tests/ListColumnsModelTests.swift` passes plain, ASan, and TSan runs.
- [ ] `tests/star/collections/correctness.roc` (`sort-words`), `examples/contacts/tests/star/{correctness,perf}.roc` (`max_growth: NLogN`), `cli/Spec*.roc` + byte-identical `scripts/src/Spec*.roc`, Contacts specs, `tests/apps/builders` specs, and `bench/rows` 200,000-row sort spec pass.
- [ ] `docs/ui.adoc`, `docs/lists.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc:1909-1952`, `roc-native-windows/docs/ui.adoc` "Report lists", `roc-native-windows/docs/spec-runner.adoc:89-96` (Windows precedent).
- `https://developer.apple.com/documentation/appkit/nstableviewdatasource`, `https://developer.apple.com/documentation/appkit/nstablecolumn`, `https://developer.apple.com/documentation/foundation/nssortdescriptor`.
