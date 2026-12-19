---
title: Align a form's labels and controls in columns with Ui.form_grid
area: collections
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/Grid.swift, host/Views.swift, host/Frames.swift, host/Dump.swift, host/interfaces.json, tests/star/collections, examples/contacts, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, tests/apps/builders]
---

An app author can lay a form out as macOS forms are laid out: labels in one column, right-aligned against their controls in the next, with each label on its control's text baseline. Today a form is a vertical stack (`Ui.form` is a `ui-form` stack with a submit event, `platform/Ui.roc:222-247`), so each row is its own `hstack` and the columns line up only if the author gives every label the same fixed width, which breaks when a label is translated or the user changes the text size.

## Proposed API

```roc
## Where a column's cells sit across its width.
ColumnPlacement : [Leading, Center, Trailing, Fill]

## Rows of cells in aligned columns, for forms. `columns` gives each
## column's placement, first to last; a row may have fewer cells than
## columns, and its last cell then spans the rest.
FormGridProps := {
	columns : List(ColumnPlacement) ?? [Trailing, Leading],
	row_spacing : U32 ?? 8,
	column_spacing : U32 ?? 8,
	baseline : [FirstBaseline, LastBaseline, Unaligned] ?? FirstBaseline,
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

The rows are elements, so a row can sit under an `Engine.when` and come and go.

Windows has no counterpart: its `Ui.grid` is equal-width tracks for cards (roc-native-windows `platform/Ui.roc:612-632`), which is a different thing and keeps that name here ("Add Ui.wrap and Ui.grid for content that flows onto new lines"). This builder is named for what it is for, and it goes inside a `Ui.form` when the form submits.

## Host work

A new element, `ui-form-grid`, drawn by an `NSGridView`, with `ui-form-row` children. A child that is not a row is a fatal error.

- A row's element children are the views of one grid row, added with `insertRow(at:with:)` at the row's index among its siblings and removed with `removeRow(at:)`, so rows that come and go keep the others in place. A `ui-form-row` has no view of its own.
- `columns` sets each `NSGridColumn`'s `xPlacement`; `baseline` sets the grid's `rowAlignment`; the two spacings set `rowSpacing` and `columnSpacing`.
- A row with fewer cells than columns merges its last cell across the rest with `mergeCells(inHorizontalRange:verticalRange:)`. A row with more cells than columns is a fatal error naming the grid and both counts.
- The grid is laid out by Auto Layout and is not a fixed-size child, so a framed stack places it as it places a list (`host/Frames.swift:184-212`).

A form grid is for tens of rows. Every cell has a view and every column is a set of constraints, so it has no cost model like a list's and must not be used as a table: the manual says to use a list with columns for data.

Everything runs on the main thread. `NSGridView` joins AppKit's entries in `host/interfaces.json`, with `NSGridCell`, `NSGridRow` and `NSGridColumn` if the build's audit names them.

## Modelling

Quint. This issue adds no host state machine: a grid's rows are a pure function of the element's children, the commands that change them arrive in order on the main thread, and nothing else writes the grid.

roc-star. `tests/star/collections/correctness.roc` gains `form-grid-words`: every `ColumnPlacement` and every `baseline` tag has its own word, and the `columns` attribute of n placements has n words. Nothing here grows beyond the number of columns, so it adds no performance workload.

## Tests

The dump shows `(form-grid :columns (trailing leading) …)` with its rows. A spec in `tests/apps/builders` checks that every label's trailing edge is at one x, that a row shown by a checkbox appears between its neighbours, that a short row's last cell spans the rest, and that a row with too many cells is the one-sentence failure; the dump's frames give the first three. Contacts' `add-edit-delete` spec fills the form.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): `form_grid` and `form_row`, with the default columns (labels trailing, controls leading), the rule that a short row's last cell spans the rest, the failure for a row with too many cells, and the limit that a form grid is not for data.
- `docs/controls.adoc` (how-to): a new section, "Lay out a form", which builds Contacts' New Contact form and says when a grid is the right container and when nested stacks are.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): the two elements and their attributes.
- Release note: "`Ui.form_grid` and `Ui.form_row` align a form's labels and controls."

## Examples

Home: Contacts (`examples/contacts`). New Contact, and editing a card, show a form laid out as the system's Contacts lays it out: Name, Company, Email, Phone and City labels in a right-aligned column, their fields beside them, and a Note row that spans both. The form sits in the card until "Present a sheet on a window with Ui.sheet" lands and moves it into a sheet. A reader learns from the new code how a row's cells line up across rows and how a row appears only while editing. `README.md` gains nothing.

`tests/apps/builders` gets the contrived cases: three columns, a merged row and the failure.

## Open questions

Should the name be `Ui.form_grid`, or `Ui.grid` after `NSGridView`? I recommend `form_grid`. `Ui.grid` means card tracks on Windows, and an author who reads both manuals should not find one name with two meanings.

## References

- roc-native-windows `platform/Ui.roc:612-632` (the other `grid`).
- https://developer.apple.com/documentation/appkit/nsgridview
- https://developer.apple.com/documentation/appkit/nsgridcell/placement
- https://developer.apple.com/documentation/appkit/nsgridview/mergecells(inhorizontalrange:verticalrange:)
