---
title: Port the plot, comparison and scorecard planners
area: pure-roc
kind: feature
size: L
depends_on: ["Port the Viz plan model, ChartCore and SVG export", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Plots.roc, platform/PlotFrame.roc, platform/PlotProjection.roc, platform/PlotRisk.roc, platform/PlotLifecycle.roc, platform/PlotMap.roc, platform/PlotMarket.roc, platform/PlotFlow.roc, platform/PlotDistribution.roc, platform/PlotTrend.roc, platform/Comparisons.roc, platform/ComparisonPlots.roc, platform/Scorecards.roc, platform/main.roc, platform/test.roc, tests/star/plots, tests/star/comparisons, docs/data.adoc, examples/business-dashboard/logic, docs/visualize.adoc, docs/search-config.tsv, tests/apps/viz]
---

An app can turn keyed observations into any of 33 analytical plots, each a `Viz.Plan` with its table: a tornado, a waterfall bridge, a funnel, a Pareto, a treemap, a Sankey, a forecast fan, a scorecard. A planner validates its input and answers a typed error that names the offending key. Today the platform exposes seven modules (`platform/main.roc`, `exposes`) and has no plot planners. The thirteen modules are copied from `roc-native-windows` (3,366 lines across `Plots`, `Plot*`, `Comparisons`, `ComparisonPlots`, and `Scorecards`); sharing them between the two platforms is later work. They import `Viz`, `Format`, `Radix`, `roc-time`, and each other, and none calls a host function, so they need only the plan model. A label in a currency waits for "Declare bar and line charts with Charts.chart", which adds that to `Format`.

## Proposed API

```roc
PlotFrame := [].{
	Frame := {
		title : Str,
		description : Str ?? "",
		width : F32 ?? 640,
		height : F32 ?? 360,
		locale : Format.Region ?? Format.en_us,
		revision : U64 ?? 0,
	}

	Error := [
		EmptyData,
		InvalidFrameSize({ width : F32, height : F32 }),
		NonFiniteValue({ key : Str, field : Str }),
		DuplicateKey(Str),
		MissingKey(Str),
		Unbalanced(Str),
		NoIntersection,
		InvalidDenominator(Str),
		NegativeValue({ key : Str, field : Str }),
		UnsortedDomain(Str),
		InvalidRange({ key : Str, min : F64, max : F64 }),
	].{
		is_eq : _
		encoder_for : _
		parser_for : _

		## One sentence that a person can read, such as "March has no value."
		explain : Error -> Str
	}
}

Plots := [].{
	Error : PlotFrame.Error
	## Title, size in points, locale and revision for every plot family.
	Frame : PlotFrame.Frame

	CalendarValue : [Value(F64), Missing(Str), Suppressed]
	CalendarDay := { key : Str, date : GregorianDate, value : CalendarValue }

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

Names, props, and error tags follow `roc-native-windows` (`roc-native-windows/platform/Plots.roc:33-263`, `roc-native-windows/platform/ComparisonPlots.roc:26-46`, `roc-native-windows/platform/PlotFrame.roc:7-25`). Any `Bool` fields in the Windows prop records become closed tag unions (`[Shown, Hidden]`, `[Horizontal, Vertical]`, `[Ascending, Descending]`, `[Normalized, Raw]`). Four things change in the port:

- A calendar heatmap's day is a `GregorianDate`. `roc-native-windows`'s `CalendarDay` carries `unix_day : I64`, days since 1970 (`roc-native-windows/platform/PlotDistribution.roc:38`). Here `CalendarDay` carries `date : GregorianDate`, and the planner takes the row from `roc-time`'s `GregorianDate.weekday`. `PlotDistribution` imports `roc-time`, which `platform/main.roc` already names.
- Every `token: "@viz.…"` becomes a `Viz.Ink` tag.
- Doc comments that say DIPs say points.
- In `roc-native-windows`, `Charts` re-exports the six comparison planners (`roc-native-windows/platform/Charts.roc:47-67`), so each has two names. Here each has one: an author calls `ComparisonPlots.bridge`, and `Charts` re-exports nothing.

### Validation, edge cases, and bounds

Frame width must lie in `[240, 100_000]` points and height in `[160, 100_000]` points, both finite; otherwise the planner returns `Err(InvalidFrameSize({ width, height }))`.

Empty data returns `Err(EmptyData)`. Single-point or zero-variance (`min == max`) numeric distributions expand to a valid non-zero axis span (`[v - 1, v + 1]` or `[0, 1]`) and never divide by zero. Any `NaN`, `+Inf`, or `-Inf` in a numeric observation returns `Err(NonFiniteValue({ key, field }))`. Negative values in area, stage, or rate families (`treemap`, `marimekko`, `nested_shares`, `funnel`, `pareto`, `choropleth`) return `Err(NegativeValue({ key, field }))`.

Every keyed planner checks uniqueness in `O(N)` with a `Dict` (never pairwise `O(N^2)` scans) and returns `Err(DuplicateKey(key))`. On output size, a `dumbbell` of `n` rows emits at most `3n + 8` marks and a `bridge` at most `2n + 6` marks.

## Host work

None.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: two families. `tests/star/plots/` is a port of `roc-native-windows/tests/star/plots/correctness.roc` (621 lines) and `perf.roc` (426 lines). `tests/star/comparisons/` takes the comparison and bridge checks from `roc-native-windows/tests/star/charts/correctness.roc`. `platform/test.roc` exposes `Plots`, `ComparisonPlots`, and `Scorecards`.

`plots/correctness.roc` holds, for every family, that no table row is dropped, invalid/non-finite/empty/out-of-bounds-frame inputs return typed `Err` variants without crashing, and every mark's geometry is finite and inside the frame. Then, per family:

- Treemap, marimekko, and nested shares: a random split keeps the gross area under all three partition strategies, and partition areas add up to the segment volumes.
- Tornado and cost curve: signed blocks share one zero line, and driver ranks use total swing.
- Break-even: an integer contribution margin gives an exact crossing, and one unit less capacity puts the crossing outside the drawing.
- Forest and candles: marker areas track sample size, and swapping open and close does not change a candle's body.
- Funnel and retention: denominators exclude unavailable periods; a zero-sized stage makes conversion from it `InvalidDenominator`.
- Survey and Pareto: neutral responses straddle the midpoint whatever the nonresponse count, and cumulative shares end at 100%.
- Cumulative and quantile: ties consume their whole probability mass and both tied members keep their identities.
- Calendar: the date seven days later, by `GregorianDate.add_days`, is one column over in the same row; `Missing` and `Suppressed` dates are distinct entries.
- Choropleth: doubling population and halving the count quarters the rate, and a symbol's area falls by four.
- Sankey, alluvial, and flow map: each transfer balances before drawing (`Unbalanced(Str)` otherwise), and route and ribbon widths conserve shipments.
- Trend: a missing measurement breaks the line and the forecast starts at the next observed point.
- Scorecard: ties keep arrival order and consume two ranks.

`comparisons/correctness.roc`: a comparison keeps every key and reports the right difference; a dumbbell's endpoints share one baseline and a connector joins both; a slope's sides share one axis; a ranking descends by the second value; a bridge's ledger reconciles to the cent and a one-cent error is refused with `Unbalanced`.

`plots/perf.roc` ports all 28 `roc-native-windows` workloads, every one with `max_growth: Linear` in observations, over 64 to 1,024 rows and up to 4,096 for the forecast and ranking cases. `comparisons/perf.roc` ports the five paired-endpoint workloads and the ledger bridge, also `Linear`, plus the `expect` bounds on display-list size (`3n + 8` for dumbbell, `2n + 6` for bridge).

## Tests

The planners' own `expect`s come with them (38 across the thirteen modules, with `##` doc comments) and run in the gate's `test` stage, covering both happy paths and negative error cases (`EmptyData`, `InvalidFrameSize`, `NonFiniteValue`, `DuplicateKey`, `Unbalanced`). No spec is needed here; rendered empty-data/error fixtures live in `tests/apps/viz` once `Viz.view` lands.

## Documentation

- `docs/data.adoc`, new sections "Plots", "ComparisonPlots", and "Scorecards" (reference): each planner's input, frame bounds (`240 x 160` to `100,000 x 100,000` points), degenerate-input behavior, and error tags.
- `docs/visualize.adoc` (how-to): `[#choose-a-plot]` "Choose a plot", ported from `roc-native-windows/docs/visual-reviews.adoc`, with a table from the question a person is asking to the planner that answers it, `[specs=…]` / `[stage=…]` annotation, and `include::` from Harbourline once Harbourline lands.
- `docs/search-config.tsv`: `term` rows for `Plots`, `ComparisonPlots`, and `Scorecards`.
- Release note: "New planners: `Plots`, `ComparisonPlots` and `Scorecards` build 33 plots as `Viz.Plan`s."

## Examples

These planners are what Harbourline (`examples/business-dashboard`) is made of. The `roc-native-windows` app calls all 27 `Plots` constructors, `Charts.bridge` (`ComparisonPlots.bridge` here), and `Charts.dumbbell` (`ComparisonPlots.dumbbell` here), and shows each beside its table.

The app's `logic/` package and its `tests/star/correctness.roc` are pure Roc and port with this issue, so the quarter's rules are under test before a screen exists. "Add Harbourline, the one example that reads data from plots, maps and tables" sets out the rest: it builds the shell around this package, and each visualization issue writes the chart code of its screen into that shell once a plan can be shown. The reader of `logic/` learns how a quarter's rows become a planner's input, with comments on each record a planner takes.

A plot of each constructor over empty or invalid data is a screen no app shows; those go to `tests/apps/viz`.

## Decisions

- **Expose `Plots`, `ComparisonPlots`, and `Scorecards`; keep `Plot*` internal**: Match `roc-native-windows`'s `platform/main.roc` package exports so app authors have three entry-point modules instead of thirteen.
- **Port into `platform/` now **: Land the 3,366 lines in `platform/` rather than in a separate package, and compare the size of the starter's executable before and after in the pull request.

## Performance

- **What can grow:** Observations, series and categories in one plot, and plots on one screen. One plan's cost must not depend on other plots, and a change of selection or hover must not run a planner again.
- **Record:** `tests/star/plots/perf.roc` and `tests/star/comparisons/perf.roc`, all `Linear`. Harbourline's specs are the app capture, once its screens show plans.
- **Expected cost:** A planner runs once per change of its rows or frame, and only for the plots on the screen shown. Its marks are bounded where the plan says so (`3n + 8`, `2n + 6`). It runs in a worker job, and never in a signal: the job loads the observations, plans, and answers with a picture ("Show a Viz.Plan on a surface with Viz.view"). One new observation plans that plot again, linear in its observations, in the job. The page's part is one question and one answer at any size.
- **Look for:** A planner called on the page. Every screen's plots planned on each week's advance. Rows sorted once per mark or once per series. A `Format` call per tick repeated for a plot whose data did not change.
- **Queries:** `workers` for the planning jobs, `turns` and `allocations` to show that the page's part is flat.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Plots`, `ComparisonPlots`, and `Scorecards` are exposed from `platform/main.roc` and `platform/test.roc` (with `Plot*` and `Comparisons` kept internal), using `GregorianDate` for `CalendarDay`, `Viz.Ink` tags, and closed tag unions in place of `Bool` props.
- [ ] Every planner validates frame bounds (`[240, 100_000]` x `[160, 100_000]`), finite values, duplicate keys (`O(N)` via `Dict`), negative area/stage inputs, and empty/zero-variance data with typed `PlotFrame.Error` values and zero `NaN` geometry.
- [ ] `tests/star/plots/{correctness,perf}.roc` and `tests/star/comparisons/{correctness,perf}.roc` pass all correctness invariants and all 34 `max_growth: Linear` workloads, plus `3n + 8` / `2n + 6` mark-count `expect`s.
- [ ] All 38+ module `expect`s (with `##` doc comments), `examples/business-dashboard/logic/` + its `tests/star/correctness.roc`, `docs/data.adoc`, `docs/visualize.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Plots.roc`, `platform/Plot*.roc`, `platform/Comparisons.roc`, `platform/ComparisonPlots.roc`, `platform/Scorecards.roc`, `tests/star/plots/`, `tests/star/charts/correctness.roc`, `docs/visual-reviews.adoc` ("Compare two numbers", "Choose an analytical plot"), `examples/business-dashboard`.
