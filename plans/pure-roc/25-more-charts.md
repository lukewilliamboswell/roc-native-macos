---
title: Add the other charts and the micro charts to Charts
area: pure-roc
kind: feature
size: L
depends_on: ["Draw bar and line charts with Charts", "Port Diagrams and add the roc-graph-layout package", "Add Canvas for layered, zoomable, pickable drawings in world coordinates"]
needs_roc_signals_release: no
touches: [platform/Charts.roc, platform/test.roc, tests/star/charts, docs/data.adoc, docs/visualize.adoc, docs/search-config.tsv, examples/business-dashboard, tests/apps/viz, bench/app]
---

An app can also show an area, histogram, scatter, bubble, donut, pie, heatmap, waterfall, box or Gantt chart, and a small chart in a table cell. "Draw bar and line charts with Charts" has bars, lines, the axes, the legend and the view. This plan adds the rest.

**What is taken over, and what is new.** From `roc-native-windows/platform/Charts.roc` come the builders' names and fields, and the arithmetic of bins, quartiles, fences, slices and cells. New is each chart's drawing, with a part for each series, with its samples and its names for VoiceOver. The micro charts are written new, on one surface of the page's own marks each.

## Proposed API

```roc
Charts := [].{
	...
	area_chart : AreaData -> Try(Chart, ChartError)
	histogram : HistogramData -> Try(Chart, ChartError)
	scatter_plot : ScatterData -> Try(Chart, ChartError)
	bubble_chart : BubbleData -> Try(Chart, ChartError)
	donut_chart : DonutData -> Try(Chart, ChartError)
	pie_chart : PieData -> Try(Chart, ChartError)
	heatmap_matrix : HeatmapData -> Try(Chart, ChartError)
	waterfall_chart : WaterfallData -> Try(Chart, ChartError)
	box_plot : BoxPlotData -> Try(Chart, ChartError)
	gantt_timeline : GanttData -> Try(Chart, ChartError)

	## An app's own layers with the axes, the crosshair and the zoom of a chart.
	custom_plot : PlotData, List(Canvas.LayerData) -> Try(Chart, ChartError)

	BoxSummary := { min : F64, q1 : F64, median : F64, q3 : F64, max : F64, outliers : List(F64) }
	compute_box_summary : List(F64) -> Try(BoxSummary, [Empty])

	## Micro charts for table cells. Each takes at most 256 values, which is
	## more than a cell has points, so the job that answers a page of rows
	## reduces longer ones with `reduce`.
	sparkline : SparklineProps(ctx) -> Elem(ctx)
	spark_bar : SparkBarProps(ctx) -> Elem(ctx)
	bullet_chart : BulletProps(ctx) -> Elem(ctx)
	mini_histogram : MiniHistogramProps(ctx) -> Elem(ctx)
	win_loss_bars : WinLossProps(ctx) -> Elem(ctx)
	reduce : Iter(F64), U64 -> List(F64)
}
```

```roc
spread = Charts.chart({
	name: "example.org/order-values",
	build: |orders| Charts.histogram({ label: "Order values", values: orders.to_list(), bin_count: 20 }),
})

spread.view(order_values, {})
```

- A donut or a pie has no crosshair and no range. Its builder says so in the `Chart`, and the view then draws neither. The author sets nothing.
- A scatter of more marks than the plot has room for keeps one mark in each small square of the plot, and its size says how many it stands for. A zoom shows them apart. The number drawn follows the frame.
- `GanttTask` and `GanttDependency` are `DiagramSchedule`'s types. The chart's VoiceOver text formats each task's days with `roc-time`'s `GregorianDate.to_text`.
- `Charts` re-exports no planner (`ComparisonPlots` keeps the six comparison builders).

Bars and lines gain what the first charts leave out:

- `scale : [Linear, Log, Time]` for an axis, with ticks at whole powers or at whole hours, days and months in the user's time zone.
- `layout : [Grouped, Stacked, Normalized]` and `orientation : [Vertical, Horizontal]` for bars. A negative value in a normalized chart is an error.
- `hidden_series` and a legend of checkboxes, one for each series, that hides and shows it.
- `Charts.chart({ name, build })`, a chart declared once with a job of its own, as `Viz.plot` is, for an author who doesn't want to write the job. The API below assumes it. Decide first whether `reduce` in the app's own job is enough, which it is for bars and lines. The history of `plans/pure-roc/16-charts.md` has its design.

**Edge cases.** `compute_box_summary`, `histogram`, `scatter_plot` and `bubble_chart` leave out `NaN` and infinite samples, and answer `Empty` when none is left. Negative values in a pie or a donut are refused, since a share can't be negative. `bin_count: 0` is one bin. A box plot's outliers are thinned like a scatter's marks.

## Host work

None. A `Chart` from any builder goes through `Charts.view`. If one needs a change there, the change is made for every chart.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: `tests/star/charts/correctness.roc` gains:

- `compute_box_summary` matches quartiles and Tukey fences computed from the sorted finite sample, and answers `Err(Empty)` when there is none.
- A histogram's bins hold every finite sample once. A pie's shares add up to the whole. A waterfall's last bar ends at the sum.
- A thinned scatter's marks stand for every sample once, and their number is within the frame's bound, for up to 100,000 samples.
- `reduce` keeps the first, the last, the least and the greatest value.
- Every builder gives finite coordinates for empty, constant and single values.

`perf.roc`: each builder is `Linear` for 64 to 65,536 samples, and the box summary at most `NLogN`.

## Tests

`tests/apps/viz` shows each new chart over fixed data in one window, so a dump holds the titles, the labels and the names of its marks.

- A click on a slice, a cell and a task reports its key.
- A donut's view has no crosshair layer.
- A sparkline 80 by 20 points in a list row draws without clipping its last point.
- One changed row in a list of 1,000 draws one sparkline again.

## Documentation

- `docs/data.adoc`, "Charts" (reference): each builder, the micro charts and `custom_plot`.
- `docs/visualize.adoc` (how-to): `[#choose-a-chart]` "Choose a chart", and "Put a small chart in a table cell".
- `docs/search-config.tsv`: `term` rows for the builders.
- Release note: "`Charts` gains ten charts, five micro charts and `custom_plot`."

## Examples

Harbourline's Finance screen gets the spread of order values as a histogram and a sparkline for each depot in the depots table. If its shell has not landed, `tests/apps/viz` covers this and the Harbourline issue writes the code. Charts that Harbourline has no use for stay in the fixture.

## Performance

- **What can grow:** samples of a chart, slices, cells, tasks and rows with a micro chart. What is drawn must follow the frame and not the samples. A row's micro chart must be drawn again only for that row.
- **Record:** a scenario in `bench/app` for scatter, histogram, heatmap and box plot with 1,000, 10,000 and 100,000 samples that a job loads, and one that scrolls a list of 1,000, 10,000 and 100,000 rows with a sparkline each.
- **Expected cost:** each builder and `draw!` are linear in samples, in the job. The answer and `mark-decode` are bounded by the frame, except for a heatmap and a Gantt chart, whose cells and tasks are what they show. A scroll step makes the sparklines of the rows that came into view, each a surface with at most 256 points. One changed row is one `surface-draw`.
- **Look for:** samples sorted twice for quartiles and fences, a list of marks held beside the drawing, `reduce` on the page, and sparklines drawn again in every row when one changed.
- **Queries:** `growth`, `workers`, `syncs`, `idle_work` and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The ten builders, `custom_plot`, the five micro charts and `reduce` are exposed with closed tag unions for every option and typed errors.
- [ ] No builder needed a branch of its own in `Charts.view`.
- [ ] Log and time scales, stacked and normalized bars and hidden series have expects and a spec.
- [ ] A scatter and a box plot of 100,000 samples draw a number of marks that the frame bounds.
- [ ] `tests/star/charts/{correctness,perf}.roc` pass under `macos.roc star`.
- [ ] `tests/apps/viz` and the documentation above are updated, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Charts.roc` (`:135-1782`), `docs/guide-graphics-charts-maps.adoc` ("Statistical and micro charts with `Charts`").
