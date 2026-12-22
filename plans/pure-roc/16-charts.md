---
title: Port Charts on Canvas
area: pure-roc
kind: feature
size: L
depends_on: ["Add Canvas for layered, zoomable, pickable drawings in world coordinates", "Show a Viz.Plan on a surface with Viz.view", "Port the Viz plan model, ChartCore and SVG export", "Port the plot, comparison and scorecard planners", "Port Diagrams and add the roc-graph-layout package", "Port Format with its locale presets", "Add Ui.wrap and Ui.grid for content that flows onto new lines", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Charts.roc, platform/ChartCore.roc, platform/main.roc, platform/test.roc, tests/star/charts, docs/data.adoc, examples/business-dashboard, docs/visualize.adoc, docs/search-config.tsv, tests/apps/viz]
---

An app can show a line, area, bar, histogram, scatter, bubble, donut, pie, heatmap, waterfall, box, or Gantt chart with one builder each, plus five small charts that fit a table cell: sparkline, spark bar, bullet, mini histogram, and win-loss bars. An author declares a chart with one pure function from the app's data, and the platform makes and draws it in a job. The page shows it, follows the pointer with a crosshair and a readout, and zooms to a brushed range. Today an author draws every chart by hand from `Ui.surface` marks. `Charts` is copied from `roc-native-windows` (`roc-native-windows/platform/Charts.roc`, 4,877 lines over `Canvas`), written here against the macOS `Canvas`; sharing it between the two platforms is later work.

## Proposed API

A first bar chart is a complete app:

```roc
app [grants, main] { pf: platform "https://…" }

import pf.Charts
import pf.Engine
import pf.Grants

grants = Grants.use([Grants.workers])

sales = Charts.chart({
	name: "example.org/sales",
	build: |values| Charts.bar_chart({
		label: "Sales by month",
		categories: ["Jan", "Feb", "Mar", "Apr", "May", "Jun"],
		series: [{ key: "sold", label: "Sold", values }],
	}),
})

main : Engine.Program
main =
	Engine.program(|| sales.view(Engine.const([12, 18, 9, 22, 30, 27]), {}))
		.with_workers([sales.registration()])
```

The same chart on Windows:

```roc
Charts.bar_chart({
	description: Described({ label: Engine.const("Sales by month") }),
	categories: Engine.const(["Jan", "Feb", "Mar", "Apr", "May", "Jun"]),
	series: Engine.const([{ key: "sold", label: "Sold", values: [12, 18, 9, 22, 30, 27] }]),
})
```

The macOS form adds a name, one line of registration and a grant. In exchange one signal carries the data where Windows takes one for each prop, and no chart of any size is laid out on the main thread. `Charts.chart` behaves as `Viz.plot` does ("Show a Viz.Plan on a surface with Viz.view"): it asks when the data changes, keeps the last picture, drops stale answers, shows a failure in the chart's place, and takes data up to 64 KiB, with long series as `Column`s.

```roc
Charts := [].{
	## A chart declared once: how to build it from the app's own data.
	Declared(data, error) :: { .. }.{
		registration : Declared(data, error) -> Worker.Registration
		view : Declared(data, error), Signal(ctx, data), ViewProps(ctx, error) -> Elem(ctx)
	}
	chart : { name : Str, build : data -> Try(Chart, error) } -> Declared(data, error)
		where [data.Wire.Sendable, data.is_eq : data, data -> Bool, error.Wire.Sendable, error.explain : error -> Str]

	DecimateMode : [AutoDecimate, NoDecimate, DecimateTo(U32)]
	ScaleKind : [LinearScale, TimeScale, LogScale]
	PointsMode : [NoPoints, Points]
	Orientation : [Vertical, Horizontal]
	BarLayout : [Grouped, Stacked, Normalized]

	SeriesData := { key : Str, label : Str, x : List(F64), y : List(F64), ink : Viz.Ink ?? Series(1) }
	BoxSummary := { min : F64, q1 : F64, median : F64, q3 : F64, max : F64, outliers : List(F64) }
	BarError := [EmptyData, DuplicateCategory(Str), NonFiniteValue({ key : Str, field : Str }), NegativeNormalized({ key : Str })].{ explain : BarError -> Str }

	## Micro charts for table cells. Each takes at most 256 values, so the
	## job that answers a page of rows reduces longer ones with `reduce`.
	sparkline : SparklineProps(ctx) -> Elem(ctx)
	spark_bar : SparkBarProps(ctx) -> Elem(ctx)
	bullet_chart : BulletProps(ctx) -> Elem(ctx)
	mini_histogram : MiniHistogramProps(ctx) -> Elem(ctx)
	win_loss_bars : WinLossProps(ctx) -> Elem(ctx)
	reduce : Iter(F64), U64 -> List(F64)

	## A chart as data: its layers, axes, scales and the samples that the
	## crosshair stops at. Every builder is a pure function. It takes
	## `label : Str`, a `palette` and closed tag unions for all discrete
	## options, and checks its data. `draw!` decimates and lays out, because
	## that depends on the frame and the range.
	Chart :: { .. }
	Frame := { width : F32, height : F32 }
	line_chart : LineData -> Try(Chart, ChartError)
	area_chart : AreaData -> Try(Chart, ChartError)
	bar_chart : BarData -> Try(Chart, BarError)
	histogram : HistogramData -> Try(Chart, ChartError)
	scatter_plot : ScatterData -> Try(Chart, ChartError)
	bubble_chart : BubbleData -> Try(Chart, ChartError)
	donut_chart : DonutData -> Try(Chart, ChartError)
	pie_chart : PieData -> Try(Chart, ChartError)
	heatmap_matrix : HeatmapData -> Try(Chart, ChartError)
	waterfall_chart : WaterfallData -> Try(Chart, ChartError)
	box_plot : BoxPlotData -> Try(Chart, ChartError)
	gantt_timeline : GanttData -> Try(Chart, ChartError)
	custom_plot : PlotData, List(Canvas.LayerData) -> Try(Chart, ChartError)

	## In a job, for data that the job loads: draw a chart. A `Picture` holds a drawing for each series
	## and one for the axes, the scales, and the drawn samples' positions, at
	## most two for each point of width.
	draw! : Chart, { frame : Frame, range : Range ?? Charts.whole } => Try(Picture, Drawing.DrawingError)

	ViewProps(ctx, error) := {
		failure : [InPlace, Handled(HandlerOf(ctx, Viz.Failure(error)))] ?? InPlace,
		hidden_series : Signal(ctx, List(Str)) ?? Engine.const([]),
		crosshair : [NoCrosshair, Crosshair] ?? Crosshair,
		format : { x : F64 -> Str, y : F64 -> Str } ?? Charts.plain,
		range : [WholeRange, Controlled({ value : Signal(ctx, Range), on_change : HandlerOf(ctx, Range) })] ?? WholeRange,
		## The width in steps of 64 points, for the `Frame` of the app's own
		## task. A declared chart sees to it itself.
		on_width : [Ignored, Handled(HandlerOf(ctx, F32))] ?? Ignored,
		on_mark : [Ignored, Handled(HandlerOf(ctx, Canvas.MarkEvent))] ?? Ignored,
		width : Ui.Length ?? Fill,
		height : Ui.Length ?? Fixed(320),
	}
	view : Signal(ctx, [Waiting, Shown(Picture)]), ViewProps(ctx, error) -> Elem(ctx)
	legend : LegendProps(ctx) -> Elem(ctx)

	## The same charts as data, for a test, a table or an SVG file.
	bar_plan : BarSceneProps -> Try(Viz.Plan, BarError)
	bar_scene : BarSceneProps -> ChartCore.VectorScene
	line_scene : LineSceneProps -> ChartCore.VectorScene
	compute_box_summary : List(F64) -> Try(BoxSummary, [Empty])
	ChartError := [Empty, NonFiniteValue({ key : Str, field : Str }), DuplicateSeries(Str)].{ explain : ChartError -> Str }
}
```

```roc
# A series that a job loads. In the app's own task:
orders = Charts.line_chart({ label: "Daily orders", series: load_series!(range)?, x_scale: TimeScale, y_title: "Orders" })?
Charts.draw!(orders, { frame, range })

# On the page:
Charts.view(cells.orders.signal(), { range: Controlled({ value: range, on_change: zoom_to }) })
```

Builder names and the full set of prop fields (`SparklineProps`, `LineData` for `LineChartProps`, `BarData` for `BarChartProps`, `BarSceneProps`, `LineSceneProps`, `LegendProps`, etc.) follow `roc-native-windows` (`roc-native-windows/platform/Charts.roc:135-1782`), with plain values where Windows has signals. What changes:

- A builder gives a `Chart` and not an element. Filtering, decimation, ticks and layout cost what the samples do, so they run in the job. The page has one view for all twelve.
- The crosshair stops at the samples that are drawn. The picture has their positions, sorted, and the view finds the nearest by binary search. `Canvas.on_pointer` tells it where the pointer is. The readout formats that one sample.
- A brushed range moves the view at once. When the brush ends, a declared chart asks its job for the range, which decimates the samples in it and answers a sharper picture. It asks again for a new width in steps of 64 points. An app with a task of its own hears both and asks.
- The positions of the drawn samples cross to the page as `Column`s.
- Every builder takes `label : Str` (for VoiceOver and specs), as `Canvas.view` does, where `roc-native-windows` takes `description : Ui.GraphicDescription(ctx)` (`roc-native-windows/platform/Charts.roc:438`).
- The hover readout is drawn in the chart, as a box and text on a `Screen` layer beside the crosshair. `roc-native-windows` floats a Fluent tooltip (`Ui.anchored_tooltip`). Drawing it keeps the readout in an exported picture and needs no popover control.
- `legend` is native checkboxes with a colour swatch, one per series, in a `Ui.wrap` so a long legend flows onto a second line.
- Six functions of `ChartCore` typed by its canvas join `ChartCore` with this issue: `crosshair_layers`, `step_brush`, `viewport_for_brush`, `viewport_for_brush_clamped`, `clamp_viewport_zoom`, and `series_channel`.
- All 17 `Bool` props become closed tag unions: e.g., `show_points : Bool` (`roc-native-windows/platform/Charts.roc:406`) becomes `points : PointsMode`, `decimate : DecimateMode`, `orientation : Orientation`, `layout : BarLayout`, `x_scale : ScaleKind`.
- `GanttTask` and `GanttDependency` are `DiagramSchedule`'s types, defined in "Port Diagrams and add the roc-graph-layout package". The Gantt chart's VoiceOver text formats each task's days with `roc-time`'s `GregorianDate.to_text`, where `roc-native-windows` calls `Format.date_iso` (`roc-native-windows/platform/Charts.roc:4333`).
- `Charts` re-exports no planner (`ComparisonPlots` keeps the six comparison builders).
- `chart_card` lands in "Pair a canvas with a data table, and copy or export it".

### Edge cases, degenerate series, and point budgets

Empty series render axes and an empty state cleanly (`bar_plan` returns `Err(EmptyData)`, `compute_box_summary` returns `Err(Empty)`). Single-point or constant-value (`min == max`) series expand domain bounds symmetrically (`[v - 1, v + 1]` or `[0, 1]`) so axis and viewport transforms never divide by zero.

`compute_box_summary`, `line_scene`, `histogram`, `scatter_plot`, and `bubble_chart` filter out `NaN`/`Inf` samples (returning `Err(Empty)` when zero finite samples remain in `compute_box_summary`); `bar_plan` rejects non-finite values with `Err(NonFiniteValue({ key, field }))` and rejects duplicate category keys in `O(N)` via `Dict` (`Err(DuplicateCategory(key))`). Negative values in `pie_chart`, `donut_chart`, or `Normalized` bars are rejected (`NegativeNormalized`) or omitted cleanly without corrupting totals. `histogram` with `bin_count == 0` clamps to `1`, and `width <= 0` or `height <= 0` clamps to `1`.

`line_chart` and `area_chart` default to `decimate: AutoDecimate`: a chart `w` points wide emits at most `c * w + d` points (`2 * w + 16`), so a picture's size follows the width and not the samples. `NoDecimate` is bounded by a drawing's limit.

## Host work

None. `Charts.chart` is `Viz.plot`'s machine with the frame and the range beside the data. `Charts.view` is a `Canvas.view` whose layers are the picture's drawings, one for each series and one for the axes, with the crosshair, the readout and the brush on `Screen` layers of the page's own marks. A legend checkbox hides its series' layer. Hot pure-Roc series paths (non-finite filtering, `AutoDecimate` sampling, `line_scene`/`bar_scene`/`bar_plan` mark building, and `compute_box_summary`) use fused `.iter()` pipelines (up to 16 fused ops, backed by `Iter.custom` with `Ok(exact_count)` when the output length is known) instead of chained allocating `List.map`/`List.keep_if` calls.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: `tests/star/charts/`, a port of what remains of `roc-native-windows/tests/star/charts/correctness.roc` (500 lines) and `perf.roc` (126 lines) once the plan model and the comparisons have taken their shares.

`correctness.roc`:

- Each bar's rectangle equals an independent calculation of its start and end from the data, for `Grouped`, `Stacked`, and `Normalized` layouts in both orientations; in a `Normalized` stack the plot spans zero to one.
- A bar plan keeps every mark, every row, and the revision, and each bar keeps the key of its row; the table holds the original values.
- Invalid bar data (`EmptyData`, `DuplicateCategory`, `NonFiniteValue`, `NegativeNormalized`) is refused with the typed `BarError` naming the fault.
- A line's projection matches the scale, and clipping a line to the plot gives one clipped path with the same points inside.
- `compute_box_summary` matches quartiles and Tukey fences computed directly from the sorted finite sample, and returns `Err(Empty)` when no finite sample exists.
- A `Model` machine of the brush: `step_brush` over `Began`, `Changed`, `Ended`, and `Cancelled` ends in a selection only after `Ended`; the nearest drawn sample found by binary search equals the one a walk over all of them finds; `viewport_for_brush_clamped` returns a zoom inside its limits and a view containing the brushed range.
- A chart's layers for `n` samples at width `w` hold at most `c * w + d` points when `decimate` is `AutoDecimate`, checked for `n` up to 100,000.

`perf.roc` ports the `roc-native-windows` workloads with their limits: normalized bars `Linear` for 64 to 2,048 categories; line scene and box summary `Linear` for 64 to 65,536 samples; building `line_chart` layers `Linear` in samples and bounded in emitted points. The display-list bound comes too: a bar plan of `n` rows has at most `3n + 32` marks.

## Tests

`tests/apps/viz` shows a line chart and a bar chart over fixed data. The complete app above is a fixture of its own, so it compiles as printed.

- Changing one of the six values asks one job, and the old bars stay until the new ones are drawn.
- A category that comes twice shows "The category Jan comes twice." in the chart's place.

- Moving the pointer along the line chart moves the crosshair to the nearest sample, and the readout's text, read from `expect-dump`, is that sample's formatted value.
- A shift-drag over a range zooms to it; "Reset zoom" restores the rest view.
- Unchecking a series in the legend removes its line: a probe on the line finds the background, and no job runs.
- A brush over a tenth of the samples asks one job, and a peak that decimation had hidden appears.
- A click on a bar reports its row.
- A sparkline 80 by 20 points in a list row draws without clipping its last point.
- Dark appearance: gridlines and labels use the dark palette.

## Documentation

- `docs/data.adoc`, a new section "Charts" (reference): `Charts.chart` and its limit, each builder, shared props (axes, formats, `DecimateMode`, crosshair, brush), degenerate/non-finite handling, the legend and series visibility, and `custom_plot`.
- `docs/visualize.adoc` (how-to): `[#first-chart]` "Draw a first chart", which is the complete app, `[#choose-a-chart]` "Choose a chart", `[#zoom-chart-range]` "Zoom a chart to a range", and `[#keep-large-series-responsive]` "Keep a large series responsive" (restating the `roc-native-windows` guidance on `AutoDecimate`, in a job, written with `// spec:` and `include::` from Harbourline's Finance screen).
- `docs/search-config.tsv`: `term` rows for `Charts` builders.
- Release note: "New module `Charts`: twelve charts and five micro charts on `Canvas`."

## Examples

Harbourline (`examples/business-dashboard`) gets its Finance screen, which takes what the proposed `ledger` app was for. The app has a ledger in its logic already. The screen shows the balance over the quarter as a line the user brushes to zoom, spending by category as bars, the spread of order values as a histogram, and a sparkline for each depot in the depots table. Amounts use `Format.currency` in the user's conventions. The app also gets its "Inspect depot" bar chart, the screen of the `roc-native-windows` app that calls `Charts.bar_chart`.

This issue writes the chart code of both screens into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds. If the shell has not landed when this issue does, this issue is covered by `tests/apps/viz` and that issue writes the code.

The ledger is in the store, so each chart is declared with `Charts.chart`. The balance has the most points and passes them as a `Column`. The reader learns that a chart is one declaration and one signal, and how the brushed range is kept in the store so a second chart can follow it. The comments say what to change for another series.

Charts over fixed data, for the specs, go to `tests/apps/viz`.

## Decisions

- **Draw the hover readout on a `Screen` layer instead of a native popover**: Keeping the readout inside `Canvas` ensures exports (`Viz.svg` / `Ui.export_surface`) preserve the readout, tracks the pointer without a child window, and avoids coupling `Charts` to popover controls.
- **Keep `Charts` as one module matching `roc-native-windows`**: Preserve one entry-point module for authors and verify in "Check that unused visualization modules add nothing to an app" (`21-visualization-cost.md`) whether type-check time warrants splitting micro-charts out later.

## Performance

- **What can grow:** Samples per series (the plan checks 100,000), the bytes of a declared chart's data, series, categories, charts on one screen and pointer moves. A hover must not filter, decimate or lay out the series, and drawn points must depend on the chart's width, not on the samples.
- **Record:** The `tests/apps/viz` chart specs, and a scenario in `bench/app` with 1,000, 10,000 and 100,000 samples that a job loads, and that hovers, appends one point and zooms. A declared line chart does the same with 100, 1,000 and 4,000 samples in two `Column`s. `tests/star/charts/perf.roc` as the plan says.
- **Expected cost:** A hover is one turn that changes the crosshair and readout layers only, with the same command bytes and allocations at all three sizes. The nearest sample is a binary search over at most `2 * width + 16` positions. One new point, a new range and a new width step each ask one job, linear in the samples of the range, and its answer is bounded by the width. A legend toggle is one attribute.
- **The cost that stays:** a declared chart sends its data whole for each change, each finished brush and each width step: 16 bytes for a sample in two `Column`s, linear and 64 KiB at most, which is about 4,000 samples. A longer series, or one that grows many times a second, belongs in the app's own task, which loads the range it needs. Records with text cost more, as "Show a Viz.Plan on a surface with Viz.view" says.
- **Look for:** Samples answered to the page. A job asked for each brush step or each point of a resize. Sparklines drawn again in every row when one row changed. The crosshair sharing a layer with the data.
- **Queries:** `growth`, `turns` and `allocations` for hover and append, `syncs` for which layers changed, `workers` for the jobs, `input_latency` for moves.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The complete app at the top of this plan runs as written, and `Charts.chart` handles width, range, waiting, stale answers and failures with no code of the author's.
- [ ] The twelve builders are pure and `Charts.draw!` runs in a job. No sample that is not drawn reaches the page.
- [ ] `platform/Charts.roc` and the six canvas-typed `ChartCore` functions (`crosshair_layers`, `step_brush`, `viewport_for_brush`, `viewport_for_brush_clamped`, `clamp_viewport_zoom`, `series_channel`) are exposed, converting all 17 `Bool` props to closed tag unions (`DecimateMode`, `ScaleKind`, `PointsMode`, `Orientation`, `BarLayout`) and reusing `DiagramSchedule` Gantt types + `roc-time` formatting.
- [ ] Empty, single-point, zero-variance, `NaN`/`Inf`, duplicate-category (`O(N)` via `Dict`), negative-normalized, and `bin_count == 0` inputs return typed errors (`BarError`, `[Empty]`) or clamp safely without division by zero; `AutoDecimate` bounds rendered points to `c * w + d`.
- [ ] `tests/star/charts/{correctness,perf}.roc` pass under `macos.roc star`, including the `step_brush` `Model` machine, `AutoDecimate` 100k-sample bound, `3n + 32` bar-plan bound, and all `Linear` workloads.
- [ ] `tests/apps/viz` specs, `docs/data.adoc`, `docs/visualize.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Charts.roc`, `platform/ChartCore.roc` (crosshair and brush, `:1212-1412`), `tests/star/charts/`, `docs/guide-graphics-charts-maps.adoc` ("Statistical and micro charts with `Charts`", "Keeping large datasets responsive"), `examples/business-dashboard`.
