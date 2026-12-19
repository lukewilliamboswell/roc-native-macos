---
title: Pair a canvas with a data table, and copy or export it
area: pure-roc
kind: feature
size: M
depends_on: ["Add Canvas for layered, zoomable, pickable drawings in world coordinates", "Port Charts on Canvas", "Show a Viz.Plan on a surface with Viz.view", "Export a drawing surface as a PNG or PDF file", "Add columns and a header to lists", "Sort a list from its column headers", "Let the app own which list row is selected", "Select several rows of a list", "Add Ui.split for two panes with a divider the user drags", "Copy text, HTML, images and files to the pasteboard", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Canvas.roc, platform/Charts.roc, platform/Viz.roc, platform/GeoMap.roc, platform/test.roc, tests/star/canvas, docs/data.adoc, examples/business-dashboard, docs/visualize.adoc, docs/accessibility.adoc, tests/apps/viz]
---

An app can put the table behind a chart or map beside it, so that selecting a row selects its mark and selecting a mark selects its row, and can copy the picture or export it. The table is also the accessible form of a dense drawing: a surface with more than 1,024 named marks is one image to VoiceOver, and its rows are how a person reads every value. Windows has `Canvas.data_table`, `Canvas.with_table`, `Canvas.copy_button`, `Canvas.export_png` and `Charts.chart_card` (`platform/Canvas.roc:172-539`, `platform/Charts.roc:1461` there). Each rests on a control or service another area brings to macOS, so this issue is the glue and has no Swift of its own.

## Proposed API

```roc
Canvas := [].{
	...
	TableColumn(ctx) := {
		key : Str,
		heading : Str,
		values : Signal(ctx, List(Str)),
		align : [Leading, Center, Trailing] ?? Leading,
		width : U32 ?? 120,
	}

	## Row keys are the mark ids, so a table's selection and a canvas's
	## mark events name the same things.
	DataTableProps(ctx) := {
		label : Str,
		columns : List(TableColumn(ctx)),
		ids : [ByPosition, Ids(Signal(ctx, List(U32)))] ?? ByPosition,
		selection : TableSelection(ctx),
		height : Ui.Length ?? Fill,
	}

	TableSelection(ctx) : [
		One({ selected : Signal(ctx, [NoRow, Row(U32)]), on_select : HandlerOf(ctx, [NoRow, Row(U32)]) }),
		Many({ selected : Signal(ctx, List(U32)), on_select : HandlerOf(ctx, List(U32)) }),
	]

	data_table : DataTableProps(ctx) -> Elem(ctx)

	## A canvas and its table in a split view the user can resize.
	WithTableProps := {
		placement : [TableBelow, TableBeside] ?? TableBelow,
		canvas_min : U32 ?? 240,
		table_min : U32 ?? 160,
	}
	with_table : WithTableProps, Elem(ctx), Elem(ctx) -> Elem(ctx)

	export : Ui.ExportProps -> Engine.Ask(Engine.File, Ui.ExportError)
	copy_picture : { reference : Str } -> Engine.Ask({}, CopyError)
}

Viz := [].{
	...
	## A plan's rows as a table whose selection is the view's `Pick`.
	table : TableProps(ctx) -> Elem(ctx)
}

Charts := [].{
	...
	## A titled frame for a chart: its legend, Reset Zoom, Copy, Export,
	## and a table the user can show or hide.
	chart_card : ChartCardProps(ctx), Elem(ctx) -> Elem(ctx)
}
```

```roc
Canvas.with_table({ placement: TableBeside }, map, Canvas.data_table({ label: "Regions", columns, ids: Ids(region_ids), selection: Many({ selected, on_select }) }))
```

Names follow Windows. What changes:

- `data_table` is the list control with columns that the collections area adds, and it takes that control's selection model. Windows builds its own from `Ui.list_view` with search and pinned footers (`docs/guide-graphics-charts-maps.adoc:344-345` there); search is left to the app, with a `Ui.text_field` over the table.
- `with_table` is `Ui.split`, a native split view. Windows cycles focus between the panes with F6 through `Engine.on_document_key` (`platform/Canvas.roc:437` there); on macOS both panes are in the window's key view loop and the split view's divider is AppKit's.
- `copy_picture` is an ask an app puts behind its own button or its Edit menu's Copy. Windows has a Fluent `copy_button` (`platform/Canvas.roc:209` there). It exports the surface as PNG and PDF and puts both on the pasteboard.
- `export` forwards to `Ui.export_surface`; Windows has `export_png` alone.
- `Viz.table` is new as a named function. On Windows an app wires a plan's rows to a table by hand (`docs/chart-activation.adoc`).
- `GeoMap.map` gains `table : [NoTable, TableBeside(…), TableBelow(…)]`, Windows' `table_twin`, with `on_zoom_to_feature` calling `Geometry.viewport_for_bounds`.

## Host work

None in this issue. It uses the columns, sorting and selection of the collections issues, their split view, the surface export, and the pasteboard's image copy.

## Modelling

Quint: this issue adds no host state. Table selection is modelled where the list control is, and export where the surface is.

roc-star: `tests/star/canvas/correctness.roc` gains a `Model` machine of the linked selection, the one piece of logic here: events `markClicked(id)`, `rowSelected(ids)`, `dataReplaced(ids)` and `cleared`. Rules: the table's selected rows and the canvas's highlighted marks are always the same set; a selected id that leaves the data leaves the selection; in `One` mode the set has at most one member. A second target checks that `data_table`'s rows are in the order of `ids` and that every column shorter than `ids` shows empty cells and never shifts a row.

`perf.roc`: building a table's rows is `Linear` in rows for 64 to 16,384, and applying a selection of k ids to n marks is `Linear` in n and no worse.

## Tests

`tests/apps/viz` pairs a twelve-bar chart with its table.

- `(select (list-row "March"))` highlights the March bar: a probe finds the selection outline.
- A click on the May bar selects the May row: `(expect-tree …)` shows it selected.
- Sorting the table by value keeps the selection on the same months.
- A Copy button, then the pasteboard expectation the desktop area's issue adds, finds a PNG and a PDF.
- Hiding the table in a `chart_card` and showing it again keeps the selection.

## Documentation

- `docs/data.adoc`, "Canvas", "Viz" and "Charts" (reference): `Canvas.data_table`, `Canvas.with_table`, `Canvas.copy_picture`, `Viz.table` and `Charts.chart_card`, with the two placements.
- `docs/visualize.adoc` (how-to): "Put a table beside a drawing", with the shared ids, copy and export. It says why to pair them: the table is how a person who can't use the picture reads it.
- `docs/accessibility.adoc`, "Lists and drawing surfaces": its rule on dense drawings links to that how-to.
- Release note: "`Canvas.data_table`, `Canvas.with_table`, `Viz.table` and `Charts.chart_card` pair a drawing with its data."

## Examples

Harbourline (`examples/business-dashboard`) pairs each plot with its table, as the Windows app does with `Canvas.with_table` (`examples/business-dashboard/src/Service.roc:122` there), and gains Copy in its Edit menu. On its Territories screen the table of regions sits beside the map, and Return on a row zooms the map to that region.

This issue writes the pairing on each screen, and the Copy command, into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds. If the shell has not landed when this issue does, this issue is covered by `tests/apps/viz` and that issue writes the code.

The reader learns that one id names a mark and its row, so a selection made in either shows in both.

A twelve-bar chart with its table, for the specs, goes to `tests/apps/viz`.

## Open questions

- Should the pasteboard carry PDF, PNG or both? Recommendation: both. Keynote and Pages take the PDF and stay sharp; chat apps take the PNG.
- Should search and pinned footers come over from Windows' table? Recommendation: no. A filter field above a list is ordinary app code here, and totals rows are a collections feature if they are wanted.

## References

- Windows: `platform/Canvas.roc` (`DataTableProps`, `with_table`, `copy_button`, `export_png`), `platform/Charts.roc` (`chart_card`), `docs/guide-graphics-charts-maps.adoc` ("Pair the map with a table", "Export to PNG, clipboard, and SVG"), `docs/chart-activation.adoc`.
