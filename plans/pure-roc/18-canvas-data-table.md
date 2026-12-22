---
title: Pair a canvas with a data table, and copy or export it
area: pure-roc
kind: feature
size: M
depends_on: ["Add Canvas for layered, zoomable, pickable drawings in world coordinates", "Declare bar and line charts with Charts.chart", "Show a Viz.Plan on a surface with Viz.view", "Export a drawing surface as a PNG or PDF file", "Add columns and a header to lists", "Sort a list from its column headers", "Let the app own which list row is selected", "Select several rows of a list", "Add Ui.split for two panes with a divider the user drags", "Copy text, HTML, images and files to the pasteboard", "Check pure Roc with roc-star correctness and performance suites", "Keep a SQLite database open between jobs"]
needs_roc_signals_release: no
touches: [platform/Canvas.roc, platform/Charts.roc, platform/Viz.roc, platform/GeoMap.roc, platform/test.roc, host/effects/Pasteboard.swift, host/drawing/SurfaceExport.swift, host/interfaces.json, models/surface_export.qnt, tests/star/canvas, tests/star/clipboard, docs/data.adoc, docs/wire-numbers.adoc, examples/business-dashboard, docs/visualize.adoc, docs/accessibility.adoc, docs/search-config.tsv, tests/apps/viz]
---

An app can put the table behind a chart or map beside it, so that selecting a row selects its mark and selecting a mark selects its row, and can copy the picture or export it. The table is also the quick way through a dense drawing. VoiceOver can reach every named mark of a surface, but a person who looks for one value among thousands sorts and searches rows. `roc-native-windows` has `Canvas.data_table`, `Canvas.with_table`, `Canvas.copy_button`, `Canvas.export_png`, and `Charts.chart_card` (`roc-native-windows/platform/Canvas.roc:172-539`, `roc-native-windows/platform/Charts.roc:1461`). Each rests on a control or service another area brings to macOS, so this issue wires those builders and adds the dual-format pasteboard service for `Canvas.copy_picture`.

## Proposed API

```roc
Canvas := [].{
	...
	TableColumn := {
		key : Str,
		heading : Str,
		align : [Leading, Center, Trailing] ?? Leading,
		width : U32 ?? 120,
	}

	## One row as a job answers it. Its id is the mark's id, so a table's
	## selection and a canvas's mark events name the same things.
	TableRow := { id : U32, cells : List(Str) }

	## The rows near those in sight. A job holds the table and answers pages.
	TablePage := { start : U64, total : U64, rows : List(TableRow) }

	## `on_range` says which rows the list will show next. The app asks its
	## job for them.
	PagedRows(ctx) := { page : Signal(ctx, TablePage), on_range : HandlerOf(ctx, { start : U64, len : U64 }) }

	DataTableProps(ctx) := {
		label : Str,
		columns : List(TableColumn),
		## Rows that the page has already, such as the twelve behind a small
		## chart, or pages that a job answers.
		rows : [Held(Signal(ctx, List(TableRow))), Paged(PagedRows(ctx))],
		on_sort : [Ignored, Handled(HandlerOf(ctx, { column : Str, order : [Ascending, Descending] }))] ?? Ignored,
		selection : TableSelection(ctx),
		height : Ui.Length ?? Fill,
	}

	## In a job: one page of a table, from its rows in the order shown.
	table_page : Iter(TableRow), { start : U64, len : U64, total : U64 } -> TablePage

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
	with_table : WithTableProps, { canvas : Elem(ctx), table : Elem(ctx) } -> Elem(ctx)

	CopyError : [NotGranted, NotFound, EmptyBounds, TooLarge, EncodeFailed, Unavailable, Refused]

	export : Ui.ExportProps -> Engine.Ask(Engine.File, Ui.ExportError)
	copy_picture : { reference : Str } -> Engine.Ask({}, CopyError)
}

Viz := [].{
	...
	TableProps(ctx) := {
		label : Str,
		rows : Canvas.PagedRows(ctx),
		columns : List(Canvas.TableColumn),
		selection : [Local, Controlled({ value : Signal(ctx, Pick), on_change : HandlerOf(ctx, Pick) })] ?? Local,
		height : Ui.Length ?? Fill,
	}

	## A plan's rows as a table whose selection is the view's `Pick`.
	table : TableProps(ctx) -> Elem(ctx)

	## The same for a declared plot. Its job plans once for each change of
	## the data and answers the picture and pages of the plan's rows.
	Plot(data, error) :: { .. }.{
		...
		table : Plot(data, error), Signal(ctx, data), { columns : List(Canvas.TableColumn), selection : [Local, Controlled({ value : Signal(ctx, Pick), on_change : HandlerOf(ctx, Pick) })] ?? Local, height : Ui.Length ?? Fill } -> Elem(ctx)
	}

	## In a job: one page of a plan's rows.
	table_page : Plan, { start : U64, len : U64 } -> Canvas.TablePage
}

Charts := [].{
	...
	ChartCardProps(ctx) := {
		title : Str,
		reference : Str,
		table : [NoTable, WithTable(Canvas.DataTableProps(ctx))] ?? NoTable,
		table_visibility : [AlwaysShown, Toggleable({ initial : [Shown, Hidden] })] ?? AlwaysShown,
		legend : [NoLegend, WithLegend(LegendProps(ctx))] ?? NoLegend,
		on_reset_zoom : [NoReset, ResetZoom(Handler(ctx))] ?? NoReset,
		export_formats : List(Ui.ExportFormat) ?? [Png({ scale: 2 }), Pdf],
	}

	## A titled frame for a chart: its legend, Reset Zoom, Copy, Export,
	## and a table the user can show or hide.
	chart_card : ChartCardProps(ctx), Elem(ctx) -> Elem(ctx)
}

GeoMap := [].{
	...
	TableMode(ctx) : [
		NoTable,
		TableBeside({ rows : Canvas.DataTableProps(ctx), on_zoom_to_feature : HandlerOf(ctx, U32) }),
		TableBelow({ rows : Canvas.DataTableProps(ctx), on_zoom_to_feature : HandlerOf(ctx, U32) }),
	]
}
```

```roc
Canvas.with_table(
	{ placement: TableBeside },
	{
		canvas: map,
		table: Canvas.data_table({ label: "Regions", columns, rows: Paged({ page, on_range: ask_rows }), selection: Many({ selected, on_select }) }),
	},
)
```

Names follow `roc-native-windows`, with `with_table` taking `{ canvas, table }` in a record so the two panes cannot be swapped. What changes:

- `data_table` is the list control with columns from the collections area and uses its `One`/`Many` selection model. `roc-native-windows` builds its own from `Ui.list_view` with search and pinned footers (`roc-native-windows/docs/guide-graphics-charts-maps.adoc:344-345`); search stays in the app with a `Ui.text_field` above the table.
- `Held` is for rows that the page has for another reason, as with a declared chart. The list builds views for the rows in sight, and sorting them is the app's. It is for the few hundred rows that such a chart takes.
- A table of any size is a paged list, as Contacts' is ("Keep a SQLite database open between jobs"). Its rows, their order and their search stay in the job that also draws the chart. The page holds the rows near those in sight. `roc-native-windows` takes whole columns on the page.
- `with_table` wraps `Ui.split`, a native split view. Both panes join the window's key view loop and AppKit handles the divider.
- `copy_picture` exports the referenced surface via `Ui.export_surface` and writes both PNG and PDF to `NSPasteboard` (requiring `Grants.clipboard`; missing grant returns `Err(NotGranted)`). `roc-native-windows` has `Canvas.copy_button`.
- `export` forwards to `Ui.export_surface` (`09-surface-export.md`), answering `Engine.Ask(Engine.File, Ui.ExportError)` in memory without a grant; saving the returned `Engine.File` to disk uses `Files.save_file`, which checks `Grants.files`.
- `Viz.table` is a named builder (in `roc-native-windows`, apps wire a plan's rows manually, `roc-native-windows/docs/chart-activation.adoc`).
- `GeoMap.map` gains `table : TableMode(ctx) ?? NoTable`, calling `Geometry.viewport_for_bounds` on `on_zoom_to_feature`.

### Short rows and CSV formula-injection guard

A row with fewer cells than the table has columns shows `""` in the rest, and one with more shows the first ones. An id that comes twice in a page keeps its first row. A page that answers an older question or range is dropped.

A CSV export is one job that writes the rows, a row at a time, through `roc-parser`'s `CSV.encode` into a file it builds, and answers with the file. No CSV text and no whole table reaches the page. Every cell of a table's rows (or a frozen `Reports.table`) whose trimmed text begins with `=`, `+`, `-`, `@`, `\t`, or `\r` is prefixed with `'` (matching `pure-roc/00-packages.md` and `Reports`) so spreadsheet apps never evaluate formulas.

## Host work

The split view, columns, selection, and `Canvas.export` (`Ui.export_surface`) need no new host code. `Canvas.copy_picture` adds one `SERVICE_FX` handler (`kind = 241`, recorded in `docs/wire-numbers.adoc` under the `200..299` desktop/clipboard range) with `Authority.grant(.clipboard, denied: .answer([253]))` in `ServiceTable`, returning `NotGranted` when `Grants.clipboard` is missing:

- On `@MainActor`, `host/effects/Pasteboard.swift` decodes `{ reference : Str }` and calls `host/drawing/SurfaceExport.swift` for a snapshot of the mounted surface (`appearance: Light`, `background: SurfaceBackground`), returning `NotFound`, `EmptyBounds`, or `TooLarge` immediately on invalid references or bounds.
- Off the main thread on the export queue, it draws the snapshot and encodes both a `2x` PNG (`NSBitmapImageRep.representation(using: .png, properties: [:])`) and a vector PDF (`CGContext` PDF data).
- Hops back to `@MainActor` via `Host.answer`; if the request was cancelled before delivery, the buffers are discarded without touching the pasteboard. Otherwise it writes both representations in one `clearContents()` call (`setData(_:forType: .png)` and `setData(_:forType: NSPasteboardTypePDF)`) to `NSPasteboard.general` (or the spec runner's private `NSPasteboard.withUniqueName()`), updates `Pasteboard.lastOwnCount`, and answers `Ok({})`.

`host/interfaces.json` adds `_NSPasteboardTypePDF` under `AppKit` with Apple's `NSPasteboard.PasteboardType.pdf` documentation page as `PROVENANCE.md` evidence; `NSPasteboard`, `NSPasteboardTypePNG`, `NSBitmapImageRep`, and Core Graphics PDF contexts are already cataloged.

## Modelling

Quint: table selection is modelled where the list control is, and dual-format surface export/cancel-before-delivery for `copy_picture` (`SERVICE_FX` `241`) extends `models/surface_export.qnt` (sharing its `exportAsked`, `snapshotTaken`, `encodeFinished`, `answerDelivered`, `scopeEnded`, `surfaceRemoved` state machine and `Observatory` capture rules).

roc-star: `tests/star/canvas/correctness.roc` gains a `Model` machine of the linked selection: events `markClicked(id)`, `rowSelected(ids)`, `dataReplaced(ids)`, and `cleared`. Rules: the table's selected rows and the canvas's highlighted marks are always the same set, for rows on the page and off it; a selected id that the job says has left the data leaves the selection; in `One` mode the set has at most one member. A second target checks that pages of any size, put together, are the job's rows in order, that a short row is padded, and that the export neutralizes CSV formula-prefix characters (`=`, `+`, `-`, `@`, `\t`, `\r`). `tests/star/clipboard/correctness.roc` gains round-trip wire tests for `SERVICE_FX` `241` (`copy_picture` payload and `CopyError` tags).

`perf.roc`: `table_page` is `Linear` in the rows before the page's end and allocates for the page alone, and the CSV job is `Linear` in rows for 64 to 16,384 with a `Constant` largest live allocation. A selection of `k` ids is sent as `k` ids: the host has a map from an id to its group, and the list one from an id to its row on the page. Row construction and CSV formula-prefix sanitization use fused `.iter()` pipelines (up to 16 fused ops, backed by `Iter.custom` with `Ok(row_count)` when row count is known) instead of chained allocating `List.map`/`List.keep_if` calls.

## Tests

`tests/apps/viz` pairs a twelve-bar chart with its table.

- `(select (list-row "March"))` highlights the March bar: a probe finds the selection outline.
- A click on the May bar selects the May row: `(expect-tree …)` shows it selected.
- Sorting the table by value keeps the selection on the same months.
- A click on a bar whose row is not on the page scrolls to it: the app asks the job for the row's place.
- A CSV export of 10,000 rows is one job, and its answer is a file.
- Clicking Copy places both PNG and PDF on the spec pasteboard (`expect-clipboard-types` / pasteboard check); Export returns a file handle that saves via `Files.save_file`.
- The twelve rows are `Held`. A second table with 10,000 rows is `Paged`, and both keep a selection across a sort.
- Hiding the table in a `chart_card` and showing it again keeps the selection.

## Documentation

- `docs/data.adoc`, "Canvas", "Viz", and "Charts" (reference): `Canvas.data_table`, `Canvas.with_table`, `Canvas.export`, `Canvas.copy_picture`, `Viz.table`, `Charts.chart_card`, `GeoMap` `TableMode`, short rows, CSV formula neutralization, and grants (`Grants.clipboard` for copy, `Grants.files` when saving an exported handle).
- `docs/wire-numbers.adoc`: record `SERVICE_FX` kind `241` for `Canvas.copy_picture`.
- `docs/visualize.adoc` (how-to): `[#pair-table-drawing]` "Put a table beside a drawing" (`[specs=…]` and `include::` from Harbourline), covering shared ids, copy, export, and why dense drawings pair with a table.
- `docs/accessibility.adoc`, "Lists and drawing surfaces": link its dense-drawing rule to that how-to.
- `docs/search-config.tsv`: `term` rows for `Canvas.data_table`, `Canvas.with_table`, `Canvas.export`, `Canvas.copy_picture`, `Viz.table`, and `Charts.chart_card`.
- Release note: "`Canvas.data_table`, `Canvas.with_table`, `Viz.table` and `Charts.chart_card` pair a drawing with its data."

## Examples

Harbourline (`examples/business-dashboard`) pairs each declared plot with its `table`, as in `roc-native-windows` (`roc-native-windows/examples/business-dashboard/src/Service.roc:122`), updates its `grants` export to `Grants.use([Grants.clipboard, Grants.files])` (alongside any existing grants), and gains Copy in its Edit menu plus CSV export with formula-prefix sanitization. On its Territories screen the table of regions sits beside the map, and Return on a row zooms the map to that region.

This issue writes the pairing on each screen, and the Copy command, into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds. If the shell has not landed when this issue does, this issue is covered by `tests/apps/viz` and that issue writes the code.

The reader learns that one id names a mark and its row, so a selection made in either shows in both.

A twelve-bar chart with its table, for the specs, goes to `tests/apps/viz`.

## Decisions

- **Put both PDF and PNG on the pasteboard in `Canvas.copy_picture`**: Keynote and Pages paste the vector PDF sharply while chat apps take the PNG.
- **Keep search and pinned totals rows outside `Canvas.data_table`**: Apps place a `Ui.text_field` above the table to filter and compute totals in app state rather than duplicating table machinery.

## Performance

- **What can grow:** Rows, columns, selected ids and picture size. A selection must not rebuild rows, the drawing must not be lowered again for a selection, and only the rows in view may be built as views.
- **Record:** The paired-table specs of `tests/apps/viz`, and a scenario in `bench/app` with 1,000, 10,000 and 100,000 rows that selects a row, selects a mark and changes one cell. `tests/star/canvas/perf.roc` as the plan says.
- **Expected cost:** Selecting a row is one turn, the list's selection and one highlighted id, with the same `row-materialize`, `attr-apply`, command bytes and page allocations at all three sizes. A scroll is one job and one page of rows. One changed cell updates one row (`list-row-reload`, not `list-reload`) and draws the chart again in the job. CSV export is one job that streams its rows. `copy_picture` takes a snapshot on the main thread, and draws and encodes off it.
- **Look for:** Whole columns answered to the page. A walk over all rows for one click. CSV text built on each data change instead of on the export command. The hidden table of a `chart_card` asking for pages.
- **Queries:** `growth`, `turns`, `syncs` and `allocations` for selection and cell edits, `workers` for pages and CSV, `effects` for copy and export.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Canvas.data_table`, `Canvas.with_table` (taking `{ canvas, table }`), `Canvas.export`, `Canvas.copy_picture` (`SERVICE_FX` `241` via `host/effects/Pasteboard.swift` + `host/drawing/SurfaceExport.swift`, `NSPasteboardTypePDF` in `host/interfaces.json`, `Authority.grant(.clipboard, denied: .answer([253]))`), `Viz.table`, `Charts.chart_card`, and `GeoMap`'s `TableMode` are implemented with complete prop and error types.
- [ ] `data_table` shows rows the page holds or pages that a job answers, a declared plot has its `table` from the same declaration, pads short rows with `""`, sends a selection as its ids alone, the CSV export streams from a job to a file and neutralizes CSV formula prefixes (`=`, `+`, `-`, `@`, `\t`, `\r`), and `examples/business-dashboard` declares `Grants.clipboard` and `Grants.files` in `grants`.
- [ ] `models/surface_export.qnt` + `host/tests/SurfaceExportModelTests.swift` cover cancel-before-pasteboard-write, and `tests/star/{canvas,clipboard}/{correctness,perf}.roc` pass under `macos.roc star` (`SERVICE_FX` `241` codec, linked-selection `Model`, short-row/CSV properties, `Linear` row building and selection application).
- [ ] `tests/apps/viz` paired-table specs, `docs/data.adoc`, `docs/wire-numbers.adoc`, `docs/visualize.adoc`, `docs/accessibility.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Canvas.roc` (`DataTableProps`, `with_table`, `copy_button`, `export_png`), `platform/Charts.roc` (`chart_card`), `docs/guide-graphics-charts-maps.adoc` ("Pair the map with a table", "Export to PNG, clipboard, and SVG"), `docs/chart-activation.adoc`.
