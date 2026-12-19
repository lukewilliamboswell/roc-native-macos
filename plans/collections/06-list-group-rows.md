---
title: Group a list's rows under section headers
area: collections
kind: feature
size: M
depends_on: ["Let the app own which list row is selected", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/Rows.swift, host/elements/Lists.swift, host/window/Views.swift, host/driver/Spec.swift, host/driver/Dump.swift, examples/contacts, examples/contacts/logic, examples/contacts/tests/star, tests/apps/builders, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, models/list_selection.qnt, tests/star/collections, host/tests/ListSelectionModelTests.swift]
---

An app author can put section headers among a list's rows: the letters of an address book or the dates of a log. AppKit renders them as group rows that span all columns, refuse selection, and optionally float at the top of the table while their section scrolls underneath. Today every `Ui.row` (`platform/Ui.roc:372-379`) is selectable and `ListBox` does not implement `tableView(_:isGroupRow:)`.

## Proposed API

```roc
## Whether a row in a list is an item or a section header.
RowKind : [Item, SectionHeader]

RowProps(ctx) := {
	kind : Signal(ctx, RowKind) ?? Engine.const(Item),
	selected : Signal(ctx, RowSelection),
	on_select : HandlerOf(ctx, SelectChange), # or Handler(ctx) prior to multi-selection
	on_activate : [Ignored, Handled(Handler(ctx))] ?? Ignored,
	spacing : U32 ?? 8,
	padding : Insets ?? Zero,
	align : VerticalAlign ?? Center,
}

## Whether the active section header stays pinned at the top of the list.
## `Auto` floats in `Ui.list` (all rows held) and scrolls in `Ui.table_list`
## (windowed rows).
SectionHeaders : [Auto, Floating, Scrolling]

ListProps(ctx) := {
	section_headers : SectionHeaders ?? Auto,
	# and existing ListProps(ctx) fields
}
```

```roc
Ui.table_list(
	{ label: "Contacts" },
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

`kind` is a signal because a `table_list` uses one row template whose root element is `ui-row`. The app's table holds header entries alongside items (`Letter` and `Person`).

Unlike `roc-native-windows/platform/Ui.roc:1989-1998` and `roc-native-windows/platform/FluentCollections.roc:99-107`, which nest items inside `Ui.list_group(key, heading, rows)`, a windowed table is flat; modelling headers as rows in the sequence matches `NSTableView`.

## Wire encoding (`platform/ListWords.roc`)

- `row_kind_word : RowKind -> Str`: `Item` -> `"item"`, `SectionHeader` -> `"section"`.
- `section_headers_word : SectionHeaders -> Str`: `Auto` -> `"auto"`, `Floating` -> `"floating"`, `Scrolling` -> `"scrolling"`.
- Corresponding decoders `parse_row_kind` and `parse_section_headers` for `tests/star/collections`.

## Host work

- `kind` attribute on `ui-row`: `"item"` or `"section"` (`fatal` on any other non-nil value).
- Group row delegate & view:
  - `tableView(_:isGroupRow:)`: returns `true` when `node(at: row)?.attrs["kind"] == "section"`. Placeholders outside the held window always return `false`.
  - `tableView(_:shouldSelectRow:)`: returns `false` for group rows. Group rows ignore `selected` (never triggering the multi-selected fatal check in `One` mode, never highlighted, never sending `select`, and never participating in Shift-click ranges).
  - `tableView(_:viewFor:row:)`: AppKit passes `tableColumn == nil` for group rows. Return the cached cell wrapping the row's single element child (in a multi-column list, a `SectionHeader` row with `0` or `>= 2` element children calls `fatal` naming the list and counts).
  - When a held row's `kind` attribute changes (`"item"` <-> `"section"`), reload that row index (`table.reloadData(forRowIndexes:columnIndexes:)`) in `RowModel.finish`. If a currently selected row flips to `"section"`, drop it from AppKit's selection and `anchorRow` under `quiet = true` without emitting `select` or `deselect`.
- Floating headers: `section_headers` sets `table.floatsGroupRows`: `true` for `Floating`, `false` for `Scrolling`, and for `Auto`, `!rowModel.windowed`. (`Floating` on `Ui.table_list` floats a header only while `rowModel` holds it in the window; once a section exceeds the window and its header becomes a placeholder, AppKit unfloats it.)
- Cost & threading: A header is one row in the window with zero extra engine overhead. Everything runs on `@MainActor`. No `host/interfaces.json` changes.

## Modelling

Quint. Extend `models/list_selection.qnt` with row kinds and floating headers.

- State added: `kind` per held row (`Item` | `Section`), `floating` (`None` | held section index), `floatsPolicy` (`Auto` | `Floating` | `Scrolling`).
- Actions added: `engineSetKind`, `userSelect` targeting a section row (rejected), `scroll`, `windowDropsRows`.
- Invariants added:
  - `invSectionNeverHighlighted`: no `Section` row is ever in `highlight`, even if `wants == true`.
  - `invNoSelectAtSection`: `select` is never emitted at a `Section` row.
  - `invFloatingIsHeld`: if `floating` is present, that row is held and has `kind == Section`.
  - `invPlaceholderIsItem`: every unheld row is treated as non-group (`Item`).
- Witness runs: `selectedRowBecomesSectionTest` (highlight drops with zero echo events), `headerLeavesWindowTest` (floating clears when section header leaves held window).

Host replay test: `host/tests/ListSelectionModelTests.swift` adds `kind` transitions and both witness runs on `ListBox` (`@MainActor`).

roc-star.

- `tests/star/collections/correctness.roc`: `kind-words` round-trips `RowKind` and `SectionHeaders` and rejects invalid strings.
- `examples/contacts/tests/star/correctness.roc`: `Book.sectioned` over sorted contacts satisfies: every `SectionHeader` is followed by at least one `Person` belonging to that letter, contacts preserve their sorted order, and each distinct leading letter has exactly one header.
- `examples/contacts/tests/star/perf.roc`: `sectioned` over 250 to 16,000 contacts, `max_growth: Linear`.

## Tests

`(list-row "L")` locates a section header by text, and `(select (list-row "L"))` fails with a clear message explaining that section headers cannot be selected. Dumps mark a section row `:section #t` and mark a list `:floating "L"` when a header is floating. Contacts' spec scrolls into the `L` section and verifies `:floating "L"` (or non-floating in the windowed fixture). `tests/apps/builders` covers a `table_list` whose section exceeds the window (expecting `:floating` absent once the header scrolls out) and a multi-column group row with `2` children (expecting the `fatal` failure).

## Documentation

- `docs/ui.adoc`, "Lists" (reference): `RowKind`, `SectionHeaders`, flat-row representation, non-selectability of headers, and `Auto` vs `Floating` behavior in windowed tables. Add `RowKind`, `SectionHeaders` to `docs/search-config.tsv`.
- `docs/lists.adoc`, "Show rows in a table" (how-to): add "Group rows under headers" showing `Book.sectioned` and `kind`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): `kind` on `ui-row` and `section-headers` on `ui-list`.
- `docs/specs.adoc` (reference): `:section #t` and `:floating` dump fields and selection error on headers.
- Release note: "List rows take `kind: SectionHeader`; lists take `section_headers`."

## Examples

Home: Contacts (`examples/contacts`). When sorted by name, Contacts groups people under letter headers (`A`, `B`, ...) that stay pinned while scrolling (or scroll cleanly in windowed mode). Comments explain `Book.sectioned` and why headers sit in the same row stream. `tests/apps/builders` hosts the long-section windowed fixture and invalid multi-child header test.

## Decisions

- Do not float headers after they leave a `table_list` window: Pinning an off-window header would require `roc-signals` to retain arbitrary pinned keys outside the window; keep `Auto` scrolling in `table_list` and document `Floating` as best-effort for sections within the window.

## Acceptance Criteria

- [ ] `platform/Ui.roc` adds `RowKind`, `SectionHeaders`, `RowProps(ctx).kind`, and `ListProps(ctx).section_headers`; `platform/ListWords.roc` encodes/decodes them cleanly.
- [ ] `host/elements/Lists.swift` implements `tableView(_:isGroupRow:)`, refuses selection on group rows, ignores `selected` on headers, clears selection cleanly when an item turns into a header, rejects `!= 1`-child multi-column group rows with `fatal`, and configures `floatsGroupRows`.
- [ ] `models/list_selection.qnt` passes `quint test` and `quint run --mbt` with all section invariants and both witnesses, and `host/tests/ListSelectionModelTests.swift` passes plain, ASan, and TSan runs.
- [ ] `tests/star/collections/correctness.roc` (`kind-words`), `examples/contacts/tests/star/{correctness,perf}.roc` (`sectioned`, `max_growth: Linear`), Contacts specs, and `tests/apps/builders` specs pass.
- [ ] `docs/ui.adoc`, `docs/lists.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc:1989-1998`, `roc-native-windows/platform/FluentCollections.roc:99-107` (Windows precedent).
- `platform/Ui.roc:372-379` (`row`), `host/elements/Lists.swift`.
- `https://developer.apple.com/documentation/appkit/nstableview/floatsgrouprows`, `https://developer.apple.com/documentation/appkit/nstableviewdelegate`.
