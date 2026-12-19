---
title: Port the Viz plan model, ChartCore and SVG export
area: pure-roc
kind: feature
size: L
depends_on: ["Port Radix, FixedPoint, Evidence, Reports, MarkIds and Geometry", "Port Format with its locale presets", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Viz.roc, platform/ChartCore.roc, platform/main.roc, platform/test.roc, tests/star/viz, docs/data.adoc, docs/contributing.adoc, docs/visualize.adoc (new), docs/index.adoc, docs/architecture.adoc]
---

An app can describe a chart or diagram as a `Viz.Plan`: its marks, the table of rows behind them and any layout problems, all as plain data. It can check that plan in a test, lay its labels out, and write it as an SVG file. Nothing here draws on screen; "Show a Viz.Plan on a surface with Viz.view" does that. The model lands first, so every planner is ported and tested before any host work exists. Today the platform has no chart model and no vector export (`platform/main.roc:25`). `Viz` and `ChartCore` are copies of the Windows platform's modules, 999 and 2,989 lines there, and sharing them between the two platforms is later work.

## Proposed API

```roc
Viz := [].{
	## What a mark is painted with. The palette gives each ink a colour
	## for light and dark windows and for print.
	Ink : [Series(U8), Sequential(U8), Diverging(U8), Label, Title, Axis, Gridline, Paper, Positive, Negative, Crosshair]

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

	Palette := { … }
	default_palette : Palette

	requests : Plan -> List({ text : Str, size : F64 })
	layout : Plan -> Plan
	layout_with : Plan, List(F64) -> Plan
	reflow : Plan, ReflowProps -> Plan
	fit_label : Str, F32, F32 -> Str
	svg : Plan -> Str
}
```

```roc
plan = Viz.layout(Viz.Plan.{ title: "Sites", width: 640, height: 360, marks, rows })
file_text = Viz.svg(plan)
```

`Plan`, `Row`, `Issue`, `Shape` and the layout functions are Windows' (`platform/Viz.roc:28-90`, `:176-272` there). `Mark` changes in three fields:

- `token : Str ?? "@viz.1"` becomes `ink : Ink`. Windows names a colour by a token string and resolves it against Fluent's palette, with an opacity suffix such as `"@viz.1*0.4"` parsed on every use (`platform/Viz.roc:401-445` there). Tokens do not apply here, and a closed set of colour roles is a tag union. The planners use eleven roles, counted across their sources; the nine `@map.*` roles belong to `GeoMap` and come with it.
- The opacity suffix becomes `opacity`.
- `foreground : Bool` becomes `order : [Behind, InFront]`.

`Palette` holds, for each ink, a colour for light windows, one for dark windows and one for print. The default takes its series, sequential and diverging colours from the Okabe-Ito and ColorBrewer values Windows ships as data (`platform/FluentTokens.roc:1026-1102` there) and maps the chrome inks to AppKit's semantic colours on screen: `Label`, `SecondaryLabel` for axes, `Separator` for gridlines, `TextBackground` for paper. `Viz.svg` writes the print colours.

`ChartCore` is copied whole except the functions typed by Windows' canvas: `crosshair_layers`, `crosshair_anchor`, `step_brush`, `viewport_for_brush`, `clamp_viewport_zoom` and `series_channel` (`platform/ChartCore.roc:1264-1502` there) arrive with "Port Charts on Canvas". What lands here is scales and ticks, `histogram_bins`, `decimate_lttb`, `decimate_min_max`, `decimate_visible`, the curve, wedge and arrow builders, `snap_nearest_x`, `VectorScene` and `emit_svg`. Its 14 `Bool` props become tags as they are ported. The one `expect` that builds an instant with `Format.unix_ms_from_utc` (`platform/ChartCore.roc:2736` there) builds it with roc-time, since `Format` here has no date type.

`Viz.view`, `Viz.Pick` and `ChartPicks` are left for the view issue.

## Host work

None.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: a new family `tests/star/viz/`, taking the model's share of Windows' `tests/star/charts/`. `platform/test.roc`, the package the suites import, lists the two modules.

`correctness.roc` holds these properties, the first six ported from Windows' `check_distribution`, `check_labels` and the decimation checks:

- `histogram_bins` gives the bin count its rule asks for, and the bins' counts sum to the number of finite inputs.
- `decimate_lttb(points, n)` returns at most `n` points, keeps the first and the last, and returns a subsequence of its input in order. `decimate_min_max` keeps each bucket's extremes.
- `Viz.layout` reports an overlap exactly when two label boxes intersect, checked against a direct rectangle intersection written in the suite.
- `Viz.requests` holds each distinct text and size once.
- `Viz.reflow` to the plan's own width returns the same marks and no issues.
- `snap_nearest_x` returns an observation no farther from the pointer than any other.
- A scale maps the ends of its domain to the ends of its range and is monotonic between them; `ticks(n)` are ascending and inside the niced domain.
- `Viz.svg` output is well-formed XML for any title and label, including `&`, `<`, `"` and control characters, and has one element per mark and one `<title>`.
- Every mark's `key`, when not empty, is the key of a row.

`perf.roc` ports the Windows workloads with their limits: `histogram_bins` `Linear` for 64 to 65,536 values, `decimate_lttb` `Linear` for 1,024 to 32,768 points, `Viz.layout` `Linear` in labels along one band (the case that catches a pairwise collision scan), `Viz.reflow` `Linear`, and `Viz.svg` `Linear` in rows. The Windows bound on output size comes too: an SVG of n rows is at most `4096 + 1024 n` bytes.

## Tests

`Viz`'s 9 and `ChartCore`'s 12 `expect`s come with them, less those for the deferred functions, and run in the gate's `test` stage. No spec is needed.

## Documentation

This issue adds the area's second chapter, `docs/visualize.adoc`, titled "Show data in plots, charts, maps and tables" and included in `docs/index.adoc` at its row in the chapter map. It is a how-to chapter: each section is one task, and the facts it needs are links into `docs/data.adoc`.

- `docs/data.adoc`, new sections "Viz" and "ChartCore" (reference): the plan's types, the inks and the palette, the layout functions with estimated and measured widths, the issue codes, and what an SVG file contains.
- `docs/visualize.adoc` (how-to): its first task, "Make a plan and write it as SVG".
- `docs/architecture.adoc`, "How it fits together" (explanation): why a chart is planned as data before anything is drawn and why the table rides with the marks, with a Mermaid flowchart from rows through a planner to a `Viz.Plan` and on to SVG, a view and a table.
- `docs/contributing.adoc`: a how-to, "Add a visualization property or workload", after Windows' "Check visualization correctness and growth": where the suites live, how to add a case with an independent calculation, and that a new planner needs a workload with `max_growth: Linear`.
- Release note: "New modules `Viz` and `ChartCore`: chart plans as data, label layout, scales, binning, decimation and SVG export."

## Examples

No example changes with this issue: a plan can't be seen in a window until "Show a Viz.Plan on a surface with Viz.view" lands, so this ships with its suites alone. Harbourline (`examples/business-dashboard`) is the first app to build plans. "Add Harbourline, the one example that reads data from plots, maps and tables" builds its shell, and each visualization issue writes the chart code of its screen into that shell. The app's Export as SVG command is this issue's part, written once a screen shows a plan.

## Open questions

- Should `ink` keep Windows' string so the planners port without edits? Recommendation: no. About 130 lines change mechanically, and the string form puts a parser and an unknown-token fallback in every draw.
- Should `Palette` be public? Recommendation: yes, with `default_palette`. A company's colours are the first thing an author changes.

## References

- Windows: `platform/Viz.roc`, `platform/ChartCore.roc`, `platform/FluentTokens.roc` (categorical and ramp values), `tests/star/charts/correctness.roc`, `tests/star/charts/perf.roc`, `platform/test.roc`, `docs/visual-reviews.adoc` ("Keep the view, table and export together"), `docs/contributing.adoc` ("Check visualization correctness and growth").
- roc-star: `platform/Bench.roc`, `platform/Fuzz.roc`, `platform/Star.roc`.
