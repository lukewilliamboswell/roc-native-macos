---
title: Port the Viz plan model, ChartCore and SVG export
area: pure-roc
kind: feature
size: L
depends_on: ["Port Radix, Evidence, Reports, MarkIds and Geometry", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Viz.roc, platform/ChartCore.roc, platform/main.roc, platform/test.roc, tests/star/viz, docs/data.adoc, docs/extending.adoc, docs/checking.adoc, docs/visualize.adoc (new), docs/index.adoc, docs/architecture.adoc, docs/search-config.tsv]
---

An app can describe a chart or diagram as a `Viz.Plan`: its marks, the table of rows behind them and any layout problems, all as plain data. It can check that plan in a test, lay its labels out, and write it as an SVG file. Nothing here draws on screen; "Show a Viz.Plan on a surface with Viz.view" does that. The model lands first, so every planner is ported and tested before any host work exists. Today the platform exposes seven modules (`platform/main.roc`, `exposes`) and has no chart model or vector export. `Viz` and `ChartCore` are copied from `roc-native-windows` (`roc-native-windows/platform/Viz.roc`, 999 lines, and `roc-native-windows/platform/ChartCore.roc`, 2,989 lines); sharing them between the two platforms is later work.

`Format` has dates, times, whole numbers, decimals and sizes of files in the user's `Format.Region`. This change adds what the ticks and labels need besides: compact numbers (`1.2M`), percent, durations and times relative to now. A chart has its values as `F64` and `Format.decimal` takes a `Dec`, so it also adds a function for an `F64`, which shows `NaN`, `∞` and `-∞` for the values that are no number. Where the code of Windows takes a `Format.LocaleInfo`, it takes a `Format.Region`.

## Proposed API

```roc
Viz := [].{
	## What a mark is painted with. The palette gives each ink a colour
	## for light and dark windows and for print.
	Ink : [Series(U8), Sequential(U8), Diverging(U8), Label, Title, Axis, Gridline, Paper, Positive, Negative, Crosshair]

	Point := { x : F32, y : F32 }
	Rect := { x : F32, y : F32, width : F32, height : F32 }
	Rgb := { r : U8, g : U8, b : U8 }

	TextAnchor : [Start, Middle, End]
	TextProps := {
		text : Str,
		x : F32,
		y : F32,
		size : F32 ?? 11,
		anchor : TextAnchor ?? Start,
		rotation_deg : F32 ?? 0,
		ink : Ink ?? Label,
	}

	Shape : [Box(Rect), Dot({ x : F32, y : F32, r : F32 }), Line(List(Point)), Polygon(List(Point)), Text(TextProps)]

	## Give a selectable shape the key of its data row.
	Mark := {
		shape : Shape,
		key : Str ?? "",
		label : Str ?? "",
		series : Str ?? "",
		part : Str ?? "",
		query : Str ?? "",
		ink : Ink ?? Series(1),
		opacity : F32 ?? 1,
		stroke : F32 ?? 1.5,
		order : [Behind, InFront] ?? Behind,
		dash : List(F32) ?? [],
	}

	Row := { key : Str, label : Str, cells : List(Str) }
	Issue := { key : Str ?? "", code : Str, message : Str, severity : [Warning, Error] ?? Warning }

	## One revision of the geometry, labels and ordered data, shared by
	## the view, the table and the export.
	Plan := {
		width : F32,
		height : F32,
		title : Str,
		description : Str ?? "",
		revision : U64 ?? 0,
		marks : List(Mark),
		columns : List(Str) ?? [],
		rows : List(Row) ?? [],
		issues : List(Issue) ?? [],
	}

	PaletteSwatch := { light : Ui.Color, dark : Ui.Color, print : Rgb }
	Palette := {
		series : List(PaletteSwatch),
		sequential : List(PaletteSwatch),
		diverging : List(PaletteSwatch),
		label : PaletteSwatch,
		title : PaletteSwatch,
		axis : PaletteSwatch,
		gridline : PaletteSwatch,
		paper : PaletteSwatch,
		positive : PaletteSwatch,
		negative : PaletteSwatch,
		crosshair : PaletteSwatch,
	}
	default_palette : Palette

	ReflowProps := { width : F32, height : F32 ?? 0, min_font_size : F32 ?? 9 }

	requests : Plan -> List({ text : Str, size : F64 })
	layout : Plan -> Plan
	layout_with : Plan, List(F64) -> Plan
	reflow : Plan, ReflowProps -> Plan
	fit_label : Str, { max_width : F32, font_size : F32 } -> Str
	svg : Plan -> Str
	svg_pieces : Plan -> Iter(Str)
}
```

```roc
plan = Viz.layout(Viz.Plan.{ title: "Sites", width: 640, height: 360, marks, rows })
file_text = Viz.svg(plan)
```

`Plan`, `Row`, `Issue`, `Shape`, and the layout functions follow `roc-native-windows` (`roc-native-windows/platform/Viz.roc:28-90`, `:176-272`). `fit_label` takes a record `{ max_width, font_size }` for its two `F32` bounds so callers cannot swap them. `Mark` changes in three fields:

- `token : Str ?? "@viz.1"` becomes `ink : Ink`. Windows names a colour by a token string and resolves it against Fluent's palette, with an opacity suffix such as `"@viz.1*0.4"` parsed on every use (`roc-native-windows/platform/Viz.roc:401-445`). Tokens do not apply here, and a closed set of colour roles is a tag union. The planners use eleven roles, counted across their sources; the nine `@map.*` roles belong to `GeoMap` and join `Ink` with it.
- The opacity suffix becomes `opacity`.
- `foreground : Bool` becomes `order : [Behind, InFront]`.

`Palette` holds, for each ink, a `Ui.Color` for light windows, one for dark windows, and an `Rgb` for print. `default_palette` takes its series, sequential, and diverging colours from the Okabe-Ito and ColorBrewer values in `roc-native-windows/platform/FluentTokens.roc:1026-1102` and maps the chrome inks to AppKit's semantic colours on screen (`Label`, `SecondaryLabel` for axes, `Separator` for gridlines, `TextBackground` for paper). `Viz.svg` writes the print `Rgb` colours.

`ChartCore` is copied from `roc-native-windows/platform/ChartCore.roc` except the functions typed by its canvas: `crosshair_layers`, `step_brush`, `viewport_for_brush`, `viewport_for_brush_clamped`, `clamp_viewport_zoom`, and `series_channel` (`roc-native-windows/platform/ChartCore.roc:1264-1502`) arrive with "Declare bar and line charts with Charts.chart". What lands here is scales (`LinearScale`, `TimeScale`, `linear_scale`, `time_scale`, `ticks`, `Tick`), `histogram_bins` (`BinRule`, `HistogramBin`), `decimate_lttb`, `decimate_min_max`, `decimate_visible`, the curve, wedge, and arrow builders, `snap_nearest_x`, `VectorScene`, and `emit_svg`. Its 14 `Bool` props become closed tag unions as they are ported. The one `expect` that builds an instant with `Format.unix_ms_from_utc` (`roc-native-windows/platform/ChartCore.roc:2736`) builds it with `roc-time`, since `Format` here has no date type.

### SVG escaping, bounds, and degenerate inputs

`Viz.svg` and `ChartCore.emit_svg` build output through an internal opaque `SvgBuilder :: Str` module whose constructors escape `&`, `<`, `>`, `"`, `'`, and replace ASCII control characters (`0x00..0x1F` and `0x7F`) with spaces. Callers cannot splice raw XML strings.

`histogram_bins`, `decimate_lttb`, `decimate_min_max`, `decimate_visible`, `linear_scale`, and `snap_nearest_x` filter out `NaN`, `+Inf`, and `-Inf` inputs first. Empty finite inputs yield `[]` (or `[0, 1]` for a scale domain, and an empty scene without dividing by zero). Single-point or zero-variance (`min == max`) domains expand symmetrically (`[v - 1, v + 1]`, or `[0, 1]` when `v == 0`) so scale projection never divides by zero or produces `NaN`. `decimate_lttb(points, n)` with `n < 2` returns at most `n` finite points without crashing.

`Viz.Plan` clamps non-positive or non-finite `width`/`height` to `1`, `opacity` to `[0, 1]`, and `stroke` to `>= 0`. If `Viz.layout_with(plan, widths)` receives fewer widths than `Viz.requests(plan)`, missing entries fall back to estimated glyph widths; trailing widths beyond the request count are ignored.

`Viz.view`, `Viz.Pick`, and `ChartPicks` are left for "Show a Viz.Plan on a surface with Viz.view".

## Host work

None.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: a new family `tests/star/viz/`, taking the model's share of `roc-native-windows/tests/star/charts/`. `platform/test.roc`, the package the suites import, exposes `Viz` and `ChartCore`.

`correctness.roc` holds these properties, the first six ported from `roc-native-windows/tests/star/charts/correctness.roc` (`check_distribution`, `check_labels`, and decimation checks):

- `histogram_bins` gives the bin count its rule asks for, and the bins' counts sum to the number of finite inputs; non-finite values are excluded cleanly.
- `decimate_lttb(points, n)` returns at most `n` points, keeps the first and the last finite points (for `n >= 2`), and returns a subsequence of its input in order. `decimate_min_max` keeps each bucket's extremes.
- `Viz.layout` reports an overlap exactly when two label boxes intersect, checked against a direct rectangle intersection written in the suite, and handles mismatched `widths` in `layout_with` without crashing.
- `Viz.requests` holds each distinct text and size once.
- `Viz.reflow` to the plan's own width returns the same marks and no issues.
- `snap_nearest_x` returns an observation no farther from the pointer than any other finite observation.
- A scale maps the ends of its domain (including zero-variance and single-point domains) to the ends of its range and is monotonic between them; `ticks(n)` are ascending and inside the niced domain.
- `Viz.svg` output is well-formed XML for any title, key, and label, including `&`, `<`, `>`, `"`, `'`, and control characters, and has one element per mark and one `<title>`.
- Every mark's `key`, when not empty, is the key of a row.

`perf.roc` ports the Windows workloads (`roc-native-windows/tests/star/charts/perf.roc`) with their limits: `histogram_bins` `Linear` for 64 to 65,536 values, `decimate_lttb` `Linear` for 1,024 to 32,768 points, `Viz.layout` `Linear` in labels along one band (the case that catches a pairwise collision scan), `Viz.reflow` `Linear`, and `Viz.svg` `Linear` in rows. The output-size bound comes too: an SVG of `n` rows is at most `4096 + 1024 * n` bytes.

## Tests

`Viz`'s 9 and `ChartCore`'s 12 `expect`s come with them (with `##` doc comments), less those for the deferred functions, plus negative `expect`s for `NaN`/`Inf`/empty series and XML control-character escaping, and run in the gate's `test` stage. No spec is needed.

## Documentation

This issue adds `docs/visualize.adoc`, titled "Show data in plots, charts, maps and tables" (`:form: how-to`, `:audience: author`), included in `docs/index.adoc` via `blueprint run check -- manual --update`. Each section is one task, and the facts it needs link into `docs/data.adoc`.

- `docs/data.adoc`, new sections "Viz" and "ChartCore" (reference): the plan's types, `Ink` and `Palette`, the layout functions with estimated and measured widths, the issue codes, degenerate/non-finite series rules, and what an SVG file contains.
- `docs/visualize.adoc` (how-to): its first task, `[#make-plan-svg]` "Make a plan and write it as SVG" (with `[stage=star]` until Harbourline's spec lands, then `[specs=…]` and `include::` from `examples/business-dashboard`).
- `docs/architecture.adoc`, "How it fits together" (explanation): why a chart is planned as data before anything is drawn and why the table rides with the marks, with a Mermaid flowchart from rows through a planner to a `Viz.Plan` and on to SVG, a view, and a table.
- `docs/extending.adoc`, "Add a visualization property or workload" (how-to) and `docs/checking.adoc`, "Check visualization correctness and growth" (how-to), ported from `roc-native-windows/docs/contributing.adoc`: where the suites live, how to add a case with an independent calculation, and the rule that a new planner needs a workload with `max_growth: Linear`.
- `docs/search-config.tsv`: `term` rows for `Viz` and `ChartCore` entries.
- Release note: "New modules `Viz` and `ChartCore`: chart plans as data, label layout, scales, binning, decimation and SVG export."

## Examples

No example changes with this issue: a plan cannot be seen in a window until "Show a Viz.Plan on a surface with Viz.view" lands, so this ships with its suites alone. Harbourline (`examples/business-dashboard`) is the first app to build plans. "Add Harbourline, the one example that reads data from plots, maps and tables" builds its shell, and each visualization issue writes the chart code of its screen into that shell. The app's Export as SVG command is this issue's part, written once a screen shows a plan.

## Decisions

- **Use the `Ink` tag union instead of string colour tokens**: Convert the ~130 call sites mechanically rather than carrying a token-string parser and unknown-token fallback into every draw.
- **Expose `Palette` and `default_palette` publicly**: Authors customize chart colours for brand and contrast; keep `Palette` public with light, dark, and print swatches.

## Performance

- **What can grow:** Rows, marks, labels, samples before decimation, palette inks and bytes of SVG. `decimate_*` output must not depend on the input's size beyond its target, and nothing may compare every label with every other.
- **Record:** `tests/star/viz/perf.roc` with the plan's `Linear` workloads, plus `requests` and `layout_with` over 64, 1,024 and 16,384 labels. There is no app to capture until `Viz.view` or an export command shows a plan.
- **Expected cost:** `requests`, `layout` and `reflow` grow linearly and allocate by output, not per pair. `svg` allocates output bytes in proportion to its rows, within `4096 + 1024 * n`. These are pure calls that a job makes. `docs/visualize.adoc` shows them only in a `Worker.task`: a job plans, lays out and draws, and another writes the SVG into a file when the person asks to export. `svg_pieces` gives the text as an `Iter(Str)`, so the job writes a large one without joining it.
- **Look for:** `Viz.layout` collecting all pairs, or `requests` deduplicating by a linear search. SVG built by repeated string concatenation or escaped twice. The suite is built with `--debug` alone (`scripts/star.roc`), which hides a list copied for each element. The scenario in `bench/app` that plans in a job runs in the shipped profile and bounds its allocated bytes.
- **Queries:** The suite judges growth. In the first app capture, `turns` and `allocations` for the handler that plans or exports.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Viz.roc` and `platform/ChartCore.roc` are exposed from `platform/main.roc` and `platform/test.roc` with all types (`Palette`, `PaletteSwatch`, `TextProps`, `ReflowProps`, `Rect`, `Point`, `Ink`, `Shape`, `Mark`, `Plan`) defined without `Bool` flags, `[Some, None]`, or unlabelled adjacent `F32` arguments.
- [ ] `Viz.svg` and `ChartCore.emit_svg` route all XML output through an internal opaque `SvgBuilder` escaping `&`, `<`, `>`, `"`, `'`, and control characters, verified on arbitrary UTF-8 strings.
- [ ] Scales, `histogram_bins`, `decimate_*`, `snap_nearest_x`, `Viz.layout_with`, and `Viz.Plan` handle empty, single-point, zero-variance, `NaN`/`Inf`, and mismatched-width inputs without dividing by zero or crashing.
- [ ] `tests/star/viz/{correctness,perf}.roc` pass under `macos.roc star` / `blueprint run check -- star`, including `max_growth: Linear` across all workloads and the `4096 + 1024 * n` byte SVG bound.
- [ ] `Viz` and `ChartCore` `expect`s (with `##` doc comments), `docs/data.adoc`, `docs/visualize.adoc`, `docs/architecture.adoc`, `docs/extending.adoc`, `docs/checking.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Viz.roc`, `platform/ChartCore.roc`, `platform/FluentTokens.roc` (`:1026-1102`), `tests/star/charts/correctness.roc`, `tests/star/charts/perf.roc`, `platform/test.roc`, `docs/visual-reviews.adoc` ("Keep the view, table and export together"), `docs/contributing.adoc` ("Check visualization correctness and growth").
- roc-star: `platform/Bench.roc`, `platform/Fuzz.roc`, `platform/Star.roc`.
