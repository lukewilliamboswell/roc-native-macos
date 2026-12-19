---
title: Port Charts on Canvas
area: pure-roc
kind: feature
size: L
depends_on: ["Add Canvas for layered, zoomable, pickable drawings in world coordinates", "Show a Viz.Plan on a surface with Viz.view", "Port the Viz plan model, ChartCore and SVG export", "Port the plot, comparison and scorecard planners", "Port Diagrams and add the roc-graph-layout package", "Port Format with its locale presets", "Add Ui.wrap and Ui.grid for content that flows onto new lines", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Charts.roc, platform/ChartCore.roc, platform/main.roc, platform/test.roc, tests/star/charts, docs/data.adoc, examples/business-dashboard, docs/visualize.adoc, tests/apps/viz]
---

An app can show a line, area, bar, histogram, scatter, bubble, donut, pie, heatmap, waterfall, box or Gantt chart with one builder each, plus five small charts that fit a table cell: sparkline, spark bar, bullet, mini histogram and win-loss bars. Each takes signals, draws axes and gridlines, follows the pointer with a crosshair and a readout, and zooms to a brushed range. Today an author draws every chart by hand from `Ui.surface` marks. `Charts` is a copy of the Windows platform's module, 4,877 lines over `Canvas` there (`platform/Charts.roc`), written here against the macOS `Canvas`, and sharing it between the two platforms is later work.

## Proposed API

```roc
Charts := [].{
	sparkline : SparklineProps(ctx) -> Elem(ctx)
	spark_bar : SparkBarProps(ctx) -> Elem(ctx)
	bullet_chart : BulletProps(ctx) -> Elem(ctx)
	mini_histogram : MiniHistogramProps(ctx) -> Elem(ctx)
	win_loss_bars : WinLossProps(ctx) -> Elem(ctx)

	line_chart : LineChartProps(ctx) -> Elem(ctx)
	area_chart : AreaChartProps(ctx) -> Elem(ctx)
	bar_chart : BarChartProps(ctx) -> Elem(ctx)
	histogram : HistogramProps(ctx) -> Elem(ctx)
	scatter_plot : ScatterPlotProps(ctx) -> Elem(ctx)
	bubble_chart : BubbleChartProps(ctx) -> Elem(ctx)
	donut_chart : DonutChartProps(ctx) -> Elem(ctx)
	pie_chart : PieChartProps(ctx) -> Elem(ctx)
	heatmap_matrix : HeatmapProps(ctx) -> Elem(ctx)
	waterfall_chart : WaterfallProps(ctx) -> Elem(ctx)
	box_plot : BoxPlotProps(ctx) -> Elem(ctx)
	gantt_timeline : GanttProps(ctx) -> Elem(ctx)

	legend : LegendProps(ctx) -> Elem(ctx)
	custom_plot : CustomPlotProps(ctx), List(Canvas.Layer(ctx)) -> Elem(ctx)

	## The same charts as data, for a test, a table or an SVG file.
	bar_plan : BarSceneProps -> Try(Viz.Plan, BarError)
	bar_scene : BarSceneProps -> ChartCore.VectorScene
	line_scene : LineSceneProps -> ChartCore.VectorScene
	compute_box_summary : List(F64) -> Try(BoxSummary, [Empty])
}
```

```roc
Charts.line_chart({ label: "Daily orders", series: model.map(order_series), x_scale: TimeX, y_title: "Orders" })
```

Builder names and the shape of their props are Windows' (`platform/Charts.roc:135-1782` there). What changes:

- Every builder takes a `label`, as `Canvas.view` does, where Windows takes a `description : Ui.GraphicDescription(ctx)` (`platform/Charts.roc:438` there).
- The hover readout is drawn in the chart, as a box and text on a screen layer beside the crosshair. Windows floats a Fluent tooltip (`Ui.anchored_tooltip`, used once in `Charts.roc`). Drawing it keeps the readout in an exported picture and needs no popover control.
- `legend` is native checkboxes with a colour swatch, one per series, in a `Ui.wrap` so a long legend flows onto a second line. Windows wraps Fluent buttons.
- Six functions of Windows' `ChartCore` are typed by its canvas, so they join `ChartCore` with this issue: `crosshair_layers`, `step_brush`, `viewport_for_brush`, `viewport_for_brush_clamped`, `clamp_viewport_zoom` and `series_channel`.
- The 17 `Bool` props become tags: `show_points : Bool` (`platform/Charts.roc:406` there) is `points : [NoPoints, Points]`.
- `GanttTask` and `GanttDependency` are `DiagramSchedule`'s types, defined in "Port Diagrams and add the roc-graph-layout package". The Gantt chart's VoiceOver text writes each task's days with roc-time's `GregorianDate.to_text`, where Windows calls `Format.date_iso` (`platform/Charts.roc:4333` there).
- `Charts` re-exports no planner. Windows re-exports the six comparison planners (`platform/Charts.roc:47-67` there); here each has one name, in `ComparisonPlots`.
- `chart_card` is left for "Pair a canvas with a data table, and copy or export it", which owns its copy button and table.

`line_chart` keeps `decimate: AutoDecimate`: a chart 640 points wide draws at most a few points per horizontal point, whatever the series holds, so a 100,000-sample series stays far under a frame's 65,536 points.

## Host work

None. Every chart is a `Canvas.view` with layers.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: `tests/star/charts/`, a port of what is left of Windows' `tests/star/charts/correctness.roc` (500 lines) and `perf.roc` (126 lines) once the plan model and the comparisons have taken their shares.

`correctness.roc`:

- Each bar's rectangle equals an independent calculation of its start and end from the data, for grouped, stacked and normalized layouts in both orientations; in a normalized stack the plot spans zero to one.
- A bar plan keeps every mark, every row and the revision, and each bar keeps the key of its row; the table holds the original values.
- Invalid bar data is refused with the error that names the fault.
- A line's projection matches the scale, and clipping a line to the plot gives one clipped path with the same points inside.
- `compute_box_summary` matches quartiles and Tukey fences computed directly from the sorted sample.
- A `Model` machine of the brush: `step_brush` over `Began`, `Changed`, `Ended` and `Cancelled` ends in a selection only after `Ended`; `viewport_for_brush_clamped` returns a zoom inside its limits and a view that contains the brushed range.
- A chart's layers for n samples at width w hold at most `c·w + d` points when decimation is automatic, checked for n up to 100,000.

`perf.roc` ports the Windows workloads with their limits: normalized bars `Linear` for 64 to 2,048 categories; line scene and box summary `Linear` for 64 to 65,536 samples. It adds building a `line_chart`'s layers `Linear` in samples, and the same with a fixed width expected `Linear` in input and bounded in output. The Windows bound comes too: a bar plan of n rows has at most `3n + 32` marks.

## Tests

`tests/apps/viz` shows a line chart and a bar chart over fixed data.

- Moving the pointer along the line chart moves the crosshair to the nearest sample, and the readout's text, read from `expect-dump`, is that sample's formatted value.
- A shift-drag over a range zooms to it; "Reset zoom" restores the rest view.
- Unchecking a series in the legend removes its line: a probe on the line finds the background.
- A click on a bar reports its row.
- A sparkline 80 by 20 points in a list row draws without clipping its last point.
- Dark appearance: gridlines and labels use the dark palette.

## Documentation

- `docs/data.adoc`, a new section "Charts" (reference): each builder, the shared props (axes, formats, decimation, crosshair, brush), the legend and series visibility, and custom plots.
- `docs/visualize.adoc` (how-to): "Choose a chart", "Zoom a chart to a range" and "Keep a large series responsive". The last carries the Windows guidance on large data, restated for layers. Each is written against Harbourline's Finance screen.
- Release note: "New module `Charts`: twelve charts and five micro charts on `Canvas`."

## Examples

Harbourline (`examples/business-dashboard`) gets its Finance screen, which takes what the proposed `ledger` app was for. The app has a ledger in its logic already. The screen shows the balance over the quarter as a line the user brushes to zoom, spending by category as bars, the spread of order values as a histogram, and a sparkline for each depot in the depots table. Amounts use `Format.currency` in the user's conventions. The app also gets its "Inspect depot" bar chart, the one screen of the Windows app that calls `Charts.bar_chart`.

This issue writes the chart code of both screens into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds. If the shell has not landed when this issue does, this issue is covered by `tests/apps/viz` and that issue writes the code.

The reader learns that each chart is one builder over signals, and how the brushed range is kept in the store so a second chart can follow it. The comments say what to change for another series.

Charts over fixed data, for the specs, go to `tests/apps/viz`.

## Open questions

- Should the hover readout be a native popover once the controls area has one? Recommendation: keep it drawn. It exports with the chart, follows the pointer without a window, and needs nothing from another area.
- `Charts` is the largest module in this area. Should it be split so an app that wants a sparkline doesn't type-check a Gantt chart? Recommendation: keep one module as Windows has, and let "Check that unused visualization modules add nothing to an app" show whether the build time is a problem.

## References

- Windows: `platform/Charts.roc`, `platform/ChartCore.roc` (crosshair and brush, `:1212-1412`), `tests/star/charts/`, `docs/guide-graphics-charts-maps.adoc` ("Statistical and micro charts with `Charts`", "Keeping large datasets responsive"), `examples/business-dashboard`.
