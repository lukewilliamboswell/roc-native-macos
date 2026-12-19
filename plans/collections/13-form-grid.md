---
title: Align a form's labels and controls in columns with Ui.form_grid
area: collections
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/Grid.swift, host/window/Views.swift, host/window/Frames.swift, host/driver/Dump.swift, host/interfaces.json, tests/star/collections, examples/contacts, tests/apps/builders, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/search-config.tsv]
---

An app author can lay a form out as macOS forms are laid out: labels in one column right-aligned against controls in the next, with each label aligned on its control's text baseline. Today `Ui.form` (`platform/Ui.roc:222-247`) is a plain vertical stack, forcing authors to hardcode label widths that break under localization or dynamic text sizes.

## Proposed API

```roc
## Where a column's cells sit across its width.
ColumnPlacement : [Leading, Center, Trailing, Fill]

## Vertical text baseline alignment within each form grid row.
GridBaseline : [FirstBaseline, LastBaseline, Unaligned]

## Rows of cells in aligned columns, for forms. `columns` gives each
## column's placement, first to last; a row with fewer cells than columns
## spans its last cell across the remaining columns.
FormGridProps := {
	columns : List(ColumnPlacement) ?? [Trailing, Leading],
	row_spacing : U32 ?? 8,
	column_spacing : U32 ?? 8,
	baseline : GridBaseline ?? FirstBaseline,
	width : Length ?? Auto,
}

form_grid : FormGridProps, List(Elem(ctx)) -> Elem(ctx)

## One row of a `form_grid`.
form_row : List(Elem(ctx)) -> Elem(ctx)
```

```roc
Ui.form_grid(
	{},
	[
		Ui.form_row([Ui.text("Name:", {}), Ui.text_field(name, { on_input: set_name })]),
		Ui.form_row([Ui.text("Company:", {}), Ui.text_field(company, { on_input: set_company })]),
		Ui.form_row([Ui.divider()]),
		Ui.form_row([Ui.text("Birthday:", {}), Ui.text_field(birthday, { on_input: set_birthday, width: Fixed(120) })]),
	],
)
```

Because rows are elements, conditional rows work naturally under `Engine.when`.

For Windows precedent, `roc-native-windows/platform/Ui.roc:612-632` uses `Ui.grid` for equal-width card tracks (kept as `Ui.grid` in `14-wrap-grid.md`). Naming this builder `Ui.form_grid` keeps both manuals consistent and allows placing `Ui.form_grid` directly inside `Ui.form` when submission is needed.

## Wire encoding (`platform/ListWords.roc`)

- `column_placement_word : ColumnPlacement -> Str`: `"leading"`, `"center"`, `"trailing"`, `"fill"`.
- `columns_placement_word : List(ColumnPlacement) -> Try(Str, [EmptyFormGridColumns])`: space-separated placements; `[]` returns `Err(EmptyFormGridColumns)` and `Ui.form_grid` crashes with `"Ui.form_grid: columns must not be empty"`.
- `baseline_word : GridBaseline -> Str`: `"first-baseline"`, `"last-baseline"`, `"unaligned"`.
- Decoders `parse_columns_placement` and `parse_baseline` for `tests/star/collections`.

## Host work

Add `ui-form-grid` (`GridBox` in `host/elements/Grid.swift`, wrapping `NSGridView`) and `ui-form-row` (viewless row grouping element).

- Child validation:
  - Every element child of `ui-form-grid` must be a `ui-form-row`; any other element child calls `fatal` naming the grid and element name.
  - Empty `ui-form-grid` (`0` rows) is valid and renders with zero rows (`0` height).
  - Empty `columns` attribute calls `fatal`.
  - Each `ui-form-row` inserts its element children as views via `insertRow(at:with:)` at its index among element siblings and removes via `removeRow(at:)`.
  - A `ui-form-row` with `0` element children (such as a row whose conditional content is hidden) inserts placeholder `NSGridCell.emptyContentView` cells (or spans an empty hidden placeholder) so row indices stay aligned without crashing.
  - A `ui-form-row` with `1 <= k < columns.count` element children merges the last cell across columns `k-1 ..< columns.count` via `mergeCells(inHorizontalRange:verticalRange:)`.
  - A `ui-form-row` with `> columns.count` element children calls `fatal` naming the grid, column count, and cell count.
- Configuration & layout:
  - `columns` configures each `NSGridColumn.xPlacement`.
  - `baseline` sets `grid.rowAlignment` (`.firstBaseline`, `.lastBaseline`, `.none`).
  - `row_spacing` and `column_spacing` set `rowSpacing` and `columnSpacing`.
  - `GridBox` uses Auto Layout (not fixed-size frame placement in `host/window/Frames.swift`), placed as a flexible/intrinsic-sized control.
- Scale & threading: Designed for tens of form rows (the manual directs tabular data to `Ui.list` / `Ui.table_list`). Everything runs on `@MainActor`. `NSGridView` (plus `NSGridCell`, `NSGridRow`, `NSGridColumn` if named by the build audit) joins AppKit in `host/interfaces.json` with Apple documentation provenance.

## Modelling

Quint. None: grid row membership is a deterministic projection of element children applied synchronously on `@MainActor` with no independent state machine.

roc-star. `tests/star/collections/correctness.roc` adds `form-grid-words` testing `ColumnPlacement` and `GridBaseline` round-trips, `n`-column word count preservation, and rejection of empty `columns: []` and unknown tokens. Nothing scales with `N` beyond column count, so no performance workload is added.

## Tests

Dumps show `(form-grid :columns (trailing leading) ...)` with child `(form-row ...)` nodes. `tests/apps/builders` verifies matching trailing `x` coordinates across labels from dumped frames, conditional `Engine.when` row insertion between neighbors, horizontal merge on a 1-cell divider row, empty `0`-row grid, 3-column grid, and the `fatal` error when a row exceeds `columns.count`. Contacts' `add-edit-delete` spec fills the form.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): `ColumnPlacement`, `GridBaseline`, `FormGridProps`, `form_grid`, `form_row`, default `[Trailing, Leading]`, short-row span rule, overfull-row fatal rule, and form-scale guidance (use `Ui.list` for data tables). Add new symbols to `docs/search-config.tsv`.
- `docs/controls.adoc` (how-to): add "Lay out a form" using Contacts' New Contact form.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): `ui-form-grid`, `ui-form-row`, and attributes.
- Release note: "`Ui.form_grid` and `Ui.form_row` align a form's labels and controls."

## Examples

Home: Contacts (`examples/contacts`). New Contact and editing a card use `Ui.form_grid` with right-aligned Name, Company, Email, Phone, and City labels beside their fields and a spanning Note row (later moved into a sheet by `windows/07-sheet.md`). `tests/apps/builders` covers the three-column, merged-row, and error fixtures.

## Decisions

- Name the builder `Ui.form_grid` instead of `Ui.grid`: `Ui.grid` means equal-width flowing card tracks (`14-wrap-grid.md`, matching `roc-native-windows`), so `Ui.form_grid` avoids naming collision and clearly signals Auto Layout form semantics.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `ColumnPlacement`, `GridBaseline`, `FormGridProps`, `form_grid`, and `form_row`; `platform/ListWords.roc` encodes/decodes them and rejects `columns: []`.
- [ ] `host/elements/Grid.swift` implements `ui-form-grid` and `ui-form-row` over `NSGridView`, handles empty grids and conditional rows cleanly, merges short rows, rejects invalid child kinds or `cells > columns` with `fatal`, and passes `host/interfaces.json` audit.
- [ ] `tests/star/collections/correctness.roc` (`form-grid-words`), `tests/apps/builders` form-grid specs, and Contacts' `add-edit-delete` spec pass.
- [ ] `docs/ui.adoc`, `docs/controls.adoc`, `docs/architecture-views.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc:612-632` (Windows `Ui.grid` precedent).
- `platform/Ui.roc:222-247` (`Ui.form`), `host/window/Frames.swift`.
- `https://developer.apple.com/documentation/appkit/nsgridview`, `https://developer.apple.com/documentation/appkit/nsgridcell/placement`, `https://developer.apple.com/documentation/appkit/nsgridview/mergecells(inhorizontalrange:verticalrange:)`.
