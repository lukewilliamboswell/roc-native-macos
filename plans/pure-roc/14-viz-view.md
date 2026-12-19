---
title: Show a Viz.Plan on a surface with Viz.view
area: pure-roc
kind: feature
size: M
depends_on: ["Draw text on a drawing surface", "Add dashes, joins, caps, even-odd fills and clips to surface marks", "Report which mark of a surface the pointer is over", "Reach a surface's pickable marks from the keyboard and VoiceOver", "Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites", "Port the Viz plan model, ChartCore and SVG export", "Describe a drawing surface and its regions to VoiceOver"]
needs_roc_signals_release: no
touches: [platform/Viz.roc, platform/ChartPicks.roc, platform/main.roc, platform/test.roc, tests/star/viz, docs/data.adoc, docs/ui.adoc, docs/visualize.adoc, examples/business-dashboard, tests/apps/viz]
---

An app can put any `Viz.Plan` on screen with one call, and the user can click a bar, or reach it by keyboard or VoiceOver, to select the row behind it. Today a plan can be tested and written as SVG and nothing shows it. A plan is a flat list of boxes, dots, lines, polygons and texts, so it needs a surface with text, dashes and picking and none of a canvas's layers or zoom. `Viz.view` therefore lowers a plan straight to `Ui.surface` and does not wait for `Canvas`.

## Proposed API

```roc
## A whole entity, a part of it or a group defined by a query at a revision.
Pick : [Cleared, Entity(Str), Part({ key : Str, series : Str, part : Str }), Group({ key : Str, query : Str, revision : U64 })]

Props(ctx) := {
	plan : Signal(ctx, Plan),
	## Keep the selection inside the view, or share it with a table.
	selection : [Local, Controlled({ value : Signal(ctx, Pick), on_change : HandlerOf(ctx, Pick) })] ?? Local,
	## Which `Ui.Color` each of the plan's ink roles is drawn in.
	palette : Palette ?? Viz.default_palette,
	reference : [Unreferenced, Reference(Str)] ?? Unreferenced,
	width : Ui.Length ?? Fill,
	height : Ui.Length ?? Fixed(360),
}

view : Props(ctx) -> Elem(ctx)
```

```roc
Viz.view({ plan: model.map(bridge_plan), selection: Controlled({ value: picked, on_change: pick }) })
```

`Pick` and `selection` are Windows' (`platform/Viz.roc:78-87` there), and `ChartPicks`, the 90-line index from a mark's id to its key, is copied with them. Three props differ:

- The picture's name is the plan's `title` and its details the plan's `description`, as on Windows. They fill the surface's `Described` description, whose label and details are signals under "Describe a drawing surface and its regions to VoiceOver".
- `test_id` is dropped. A spec finds a surface by its label (`docs/apps.adoc:672`), which is the plan's title.
- `palette` is new. A mark carries an ink role, and the palette says which `Ui.Color` draws it; on Windows a mark carries a Fluent token the theme resolves. `Palette` and `default_palette` are defined with the plan model.

## Host work

None beyond the surface issues this depends on. The lowering is Roc:

- The surface's space is `Fit({ width, height })` of the plan, so a plan scales to its view without distortion and its text scales with it. An author who wants text at a fixed size reflows the plan to the view's width with `Viz.reflow`.
- Marks are emitted in Windows' paint order (`platform/Viz.roc:752-782` there): guide boxes and lines, then data boxes, polygons, lines and dots, then text, with `InFront` marks last.
- A mark with a key is wrapped in a pick group whose name is its accessible label. Guides have no key and no group. Ids come from `ChartPicks.build`, which keeps a mark's id stable when marks are reordered and across revisions (`platform/ChartPicks.roc:13-30` there).
- The selected key's marks are drawn with Windows' emphasis: 2 more points of stroke on a line and a 2.5-point outline in the title ink on a box or dot (`platform/Viz.roc:845-901` there).
- `Clicked` on a group, from the pointer, the keyboard or VoiceOver, resolves through the pick index to a `Pick` and calls `on_change`. An event whose id isn't in the current index is dropped.
- With `Local`, the selection is held with `Engine.state`, as on Windows. This is the first port that builds a view, and it waits for the engine upgrade so its handler and local-state code is written once, against the engine Windows' code already targets.

A plan of more than 1,024 keyed marks is one image to VoiceOver, by the surface's rule. The plan's `rows` are the accessible alternative and "Pair a canvas with a data table, and copy or export it" shows them.

## Modelling

Quint: this issue adds no host state. The host's part is covered by `models/surface_pick.qnt`.

roc-star: `tests/star/viz/`, the family the plan model starts, gains the lowering and the pick index.

`correctness.roc` gains, from Windows' `check_picks`:

- Every keyed mark yields exactly one pick group, every group's id resolves to that mark's key, and every unkeyed mark yields none.
- `InFront` marks follow every `Behind` mark in the scene.
- The scene of a plan with n marks has at most `4n + 8` scene marks, so a plan under 16,000 marks fits a frame's bound.

It also gains a `Model` machine for selection: events `clicked(id)`, `planReplaced(revision)` and `cleared`; rules that the selection is `Cleared` or names a key of the current plan, and that a `Group` pick from an older revision never survives `planReplaced`. `Model.walk_target` runs it under the fuzzer.

`perf.roc` gains one workload: plan-to-scene lowering, `Linear` in marks for 64 to 8,192.

## Tests

`tests/apps/viz` shows a bar plan and a line of text naming the selection.

- `(expect-dump …)` shows the plan's title and axis labels as scene texts.
- A pointer press and release on the second bar changes the text to that row's key; a click on the frame's margin leaves it.
- Three right-arrow keys and Return select the third bar.
- `(expect-accessible (surface "Revenue bridge") :role group :children 6)`.
- With `Controlled`, a button that sets the selection moves the emphasis: a probe on the selected bar's outline finds the title ink.
- A dark-appearance run probes a label and finds a light colour.

## Documentation

- `docs/data.adoc`, "Viz" (reference): `Viz.view` and its props, how a plan scales, and the 1,024-mark rule.
- `docs/visualize.adoc` (how-to): "Show a plan in a window", "Share a selection between a plot and a table" and "Fit long labels". Each is written against a Harbourline screen and names the file to read. The chapter opens with the walkthrough of the app, a quarter played week by week, which on Windows is the example's README.
- `examples/business-dashboard/README.md` stays a front door: what the app is for, a picture, how to run it, and a link to the chapter. "Add Harbourline, the one example that reads data from plots, maps and tables" writes it.
- `docs/ui.adoc`, "Drawing" (reference): a link to `Viz.view` for an author who wants a chart and not marks.
- Release note: "`Viz.view` shows a `Viz.Plan` with selection, keyboard and VoiceOver support."

## Examples

Harbourline (`examples/business-dashboard`) gets its weekly plots with this issue. It writes them into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds: that issue owns the window, the move between screens, the week's advance and the tables, and the app shows its tables alone until these plots land. If the shell has not landed when this issue does, this issue is covered by `tests/apps/viz` and that issue writes the code. The user runs three refrigerated depots for thirteen weeks: they read orders, capacity and service on plots, choose a response to each week's incident, and advance the week. Selecting a bar selects its depot in the table beside it.

The Windows app is 3,701 lines over `Viz`, `Plots`, `Diagrams`, `Reports` and `Format`, with eight specs. The reader learns the shape every screen has: rows in the store, a planner in a signal, `Viz.view` for the plan and a table for the same rows. Each screen's comments say what to change to show a different measure.

Two parts are outside this issue. The depot bar chart waits for "Port Charts on Canvas", and the shell around the pages, which is Fluent on Windows, belongs to the Harbourline issue. The Excel, Word and PDF exports use roc-xlsx, roc-docx and roc-pdf, which the app names as the Windows app does.

The specs' own screen, a bar plan beside a line of text naming the selection, goes to `tests/apps/viz`.

## Open questions

- Should `Viz.view` wait for `Canvas` and mount through it, as Windows does? Recommendation: no. A plan uses nothing a canvas adds, and going straight to the surface puts 33 plots and the diagrams on screen without layers, viewports or gestures.

## References

- Windows: `platform/Viz.roc` (`view`, `mount`, `layer`), `platform/ChartPicks.roc`, `docs/chart-activation.adoc`, `tests/star/charts/correctness.roc` (`check_picks`).
- roc-star: `platform/Model.roc` (`walk_target`).
