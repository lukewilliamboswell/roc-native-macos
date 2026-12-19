---
title: Port the plot, comparison and scorecard planners
area: pure-roc
kind: feature
size: L
depends_on: ["Port the Viz plan model, ChartCore and SVG export", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Plots.roc, platform/PlotFrame.roc, platform/PlotProjection.roc, platform/PlotRisk.roc, platform/PlotLifecycle.roc, platform/PlotMap.roc, platform/PlotMarket.roc, platform/PlotFlow.roc, platform/PlotDistribution.roc, platform/PlotTrend.roc, platform/Comparisons.roc, platform/ComparisonPlots.roc, platform/Scorecards.roc, platform/main.roc, platform/test.roc, tests/star/plots, tests/star/comparisons, docs/data.adoc, examples/business-dashboard/logic, docs/visualize.adoc, tests/apps/viz]
---

An app can turn keyed observations into any of 33 analytical plots, each a `Viz.Plan` with its table: a tornado, a waterfall bridge, a funnel, a Pareto, a treemap, a Sankey, a forecast fan, a scorecard. A planner validates its input and answers a typed error that names the offending key. Today the platform has none (`platform/main.roc:25`). The thirteen modules are copies of the Windows platform's, 3,366 lines there, and sharing them between the two platforms is later work. They import `Viz`, `Format`, `Radix` and each other, and none calls a host function, so they need only the plan model.

## Proposed API

```roc
Plots := [].{
	Error : PlotFrame.Error
	## Title, size in points, locale and revision for every plot family.
	Frame : PlotFrame.Frame

	tornado : SensitivityProps -> Try(Viz.Plan, Error)
	scenario_ranges : SensitivityProps -> Try(Viz.Plan, Error)
	forest : ForestProps -> Try(Viz.Plan, Error)
	break_even : BreakEvenProps -> Try(Viz.Plan, Error)
	candles : CandleProps -> Try(Viz.Plan, Error)
	funnel : FunnelProps -> Try(Viz.Plan, Error)
	retention : RetentionProps -> Try(Viz.Plan, Error)
	survey : SurveyProps -> Try(Viz.Plan, Error)
	pareto : ParetoProps -> Try(Viz.Plan, Error)
	marimekko, treemap, nested_shares : MixProps -> Try(Viz.Plan, Error)
	cost_curve : CostCurveProps -> Try(Viz.Plan, Error)
	violin, strip, beeswarm : SampleProps -> Try(Viz.Plan, Error)
	cumulative, quantile : EmpiricalProps -> Try(Viz.Plan, Error)
	calendar : CalendarProps -> Try(Viz.Plan, Error)
	trend : TrendProps -> Try(Viz.Plan, Error)
	sankey, alluvial : FlowProps -> Try(Viz.Plan, Error)
	flow_map : FlowMapProps -> Try(Viz.Plan, Error)
	choropleth : ChoroplethProps -> Try(Viz.Plan, Error)
	scorecard : ScorecardProps -> Try(Viz.Plan, Error)
	kpi_strip : KpiProps -> Try(Viz.Plan, Error)
	small_multiples : MultipleProps -> Try(Viz.Plan, Error)
}

ComparisonPlots := [].{
	dumbbell, slope, lollipop, variance, ranking : PairProps -> Try(Viz.Plan, Error)
	bridge : BridgeProps -> Try(Viz.Plan, Error)
}
```

```roc
plan = Plots.tornado({ frame: { title: "Margin sensitivity" }, baseline: 0.14, scenarios })?
```

Names, props and error tags are Windows' (`platform/Plots.roc:33-263`, `platform/ComparisonPlots.roc:26-46`, `platform/PlotFrame.roc:7-25` there). The errors already say what went wrong and carry the key (`DuplicateKey(Str)`, `Unbalanced(Str)`, `NoIntersection`), so they stay. Four things change in the port:

- A calendar heatmap's day is a date. Windows' `CalendarDay` carries `unix_day : I64`, days since 1970 (`platform/PlotDistribution.roc:38` there). Here it is `{ key : Str, date : GregorianDate, value : [Value(F64), Missing(Str), Suppressed] }`, and the planner takes the row from roc-time's `GregorianDate.weekday`. `PlotDistribution` imports roc-time, which the platform already names.
- Every `token: "@viz.…"` becomes an `ink`, as the plan model defines it.
- Doc comments that say DIPs say points.
- On Windows `Charts` re-exports the six comparison planners (`platform/Charts.roc:47-67` there), so each has two names. Here each has one: an author calls `ComparisonPlots.bridge`, and `Charts` re-exports nothing.

## Host work

None.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: two families. `tests/star/plots/` is a port of Windows' `tests/star/plots/correctness.roc` (621 lines) and `perf.roc` (426 lines). `tests/star/comparisons/` takes the comparison and bridge checks from Windows' `tests/star/charts/correctness.roc`.

`plots/correctness.roc` holds, for every family, that no table row is dropped and every mark's geometry is finite and inside the frame (Windows: "Catch dropped table entries and unrenderable geometry in every family"). Then, per family, the Windows properties:

- Treemap, marimekko and nested shares: a random split keeps the gross area under all three partition strategies, and partition areas add up to the segment volumes.
- Tornado and cost curve: signed blocks share one zero line, and driver ranks use total swing.
- Break-even: an integer contribution margin gives an exact crossing, and one unit less capacity puts the crossing outside the drawing.
- Forest and candles: marker areas track sample size, and swapping open and close doesn't change a candle's body.
- Funnel and retention: denominators exclude unavailable periods; a zero-sized stage makes conversion from it undefined.
- Survey and Pareto: neutral responses straddle the midpoint whatever the nonresponse count, and cumulative shares end at 100%.
- Cumulative and quantile: ties consume their whole probability mass and both tied members keep their identities.
- Calendar: the date seven days later, by `GregorianDate.add_days`, is exactly one column over in the same row; missing and suppressed dates are distinct entries.
- Choropleth: doubling population and halving the count quarters the rate, and a symbol's area falls by four.
- Sankey, alluvial and flow map: each transfer balances before drawing, and route and ribbon widths conserve shipments.
- Trend: a missing measurement breaks the line and the forecast starts at the next observed point.
- Scorecard: ties keep arrival order and consume two ranks.

`comparisons/correctness.roc`: a comparison keeps every key and reports the right difference; a dumbbell's endpoints share one baseline and a connector joins both; a slope's sides share one axis; a ranking descends by the second value; a bridge's ledger reconciles to the cent and a one-cent error is refused.

`plots/perf.roc` ports all 28 Windows workloads, every one with `max_growth: Linear` in observations, over 64 to 1,024 rows and up to 4,096 for the forecast and ranking cases. `comparisons/perf.roc` ports the five paired-endpoint workloads and the ledger bridge, also `Linear`. The Windows bound on display-list size comes with them: a dumbbell of n rows has at most `3n + 8` marks and a bridge at most `2n + 6`.

## Tests

The planners' own `expect`s come with them (38 across the thirteen modules) and run in the gate's `test` stage. No spec is needed.

## Documentation

- `docs/data.adoc`, new sections "Plots", "ComparisonPlots" and "Scorecards" (reference): each planner's input and errors, and the frame's size limits (240 by 160 to 100,000 points a side).
- `docs/visualize.adoc` (how-to): "Choose a plot", after Windows' `docs/visual-reviews.adoc`: a table from the question a person is asking to the planner that answers it.
- Release note: "New planners: `Plots`, `ComparisonPlots` and `Scorecards` build 33 plots as `Viz.Plan`s."

## Examples

These planners are what Harbourline (`examples/business-dashboard`) is made of. The Windows app calls all 27 `Plots` constructors, `Charts.bridge` and `Charts.dumbbell`, and shows each beside its table.

The app's `logic/` package and its `tests/star/correctness.roc` are pure Roc and port with this issue, so the quarter's rules are under test before a screen exists. "Add Harbourline, the one example that reads data from plots, maps and tables" sets out the rest: it builds the shell around this package, and each visualization issue writes the chart code of its screen into that shell once a plan can be shown. The reader of `logic/` learns how a quarter's rows become a planner's input, with comments on each record a planner takes.

A plot of each constructor over empty data is a screen no app shows. Those go to the fixture `tests/apps/viz`.

## Open questions

- Should the planners be exposed one module each or only through `Plots`? Recommendation: expose `Plots`, `ComparisonPlots` and `Scorecards`, and keep the `Plot*` modules internal, as Windows' package list does for apps.
- 3,366 lines join every app's type check. Recommendation: land this with "Check that unused visualization modules add nothing to an app", so the cost is measured in the same change.

## References

- Windows: `platform/Plots.roc`, `platform/Plot*.roc`, `platform/Comparisons.roc`, `platform/ComparisonPlots.roc`, `platform/Scorecards.roc`, `tests/star/plots/`, `tests/star/charts/correctness.roc`, `docs/visual-reviews.adoc` ("Compare two numbers", "Choose an analytical plot"), `examples/business-dashboard`.
