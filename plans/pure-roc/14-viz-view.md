---
title: Show a Viz.Plan on a surface with Viz.view
area: pure-roc
kind: feature
size: M
depends_on: ["Draw text on a drawing surface", "Add dashes, joins, caps, even-odd fills and clips to surface marks", "Report which mark of a surface the pointer is over", "Reach a surface's pickable marks from the keyboard and VoiceOver", "Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites", "Port the Viz plan model, ChartCore and SVG export", "Describe a drawing surface and its regions to VoiceOver"]
needs_roc_signals_release: no
touches: [platform/Viz.roc, platform/ChartPicks.roc, platform/main.roc, platform/test.roc, tests/star/viz, docs/data.adoc, docs/ui.adoc, docs/visualize.adoc, docs/search-config.tsv, examples/business-dashboard, tests/apps/viz]
---

An app can put any `Viz.Plan` on screen with one call, and the user can click a bar, or reach it by keyboard or VoiceOver, to select the row behind it. Today a plan can be tested and written as SVG and nothing shows it. A plan is a flat list of boxes, dots, lines, polygons, and texts, so it needs a surface with text, dashes, and picking and none of a canvas's layers or zoom. `Viz.view` therefore lowers a plan straight to `Ui.surface` and does not wait for `Canvas`.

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

`Pick` and `selection` follow `roc-native-windows` (`roc-native-windows/platform/Viz.roc:78-87`), and `ChartPicks`, the 90-line index from a mark's id to its key, is copied with them. Three props differ:

- The picture's name is the plan's `title` and its details the plan's `description`, as in `roc-native-windows`. They fill the surface's `Described` description, whose label and details are signals under "Describe a drawing surface and its regions to VoiceOver".
- `test_id` is dropped. A spec finds a surface by its label (`docs/specs.adoc`, "Locators"), which is the plan's `title`.
- `palette` is new. A mark carries an ink role, and the palette says which `Ui.Color` draws it; in `roc-native-windows` a mark carries a Fluent token the theme resolves. `Palette` and `default_palette` are defined in "Port the Viz plan model, ChartCore and SVG export".

## Host work

None beyond the surface issues this depends on. The lowering is pure Roc:

- The surface's space is `Fit({ width, height })` of the plan, clamping non-positive or non-finite `plan.width` and `plan.height` to `1` so a plan scales to its view without distortion and never crashes on degenerate bounds. An author who wants text at a fixed size reflows the plan to the view's width with `Viz.reflow`.
- Marks are emitted in paint order (`roc-native-windows/platform/Viz.roc:752-782`): guide boxes and lines, then data boxes, polygons, lines, and dots, then text, with `InFront` marks last.
- A mark with a non-empty `key` is wrapped in a `Ui.Pick` group (`Ui.PickHit` `Painted`) whose accessible name is its `label` (falling back to `key` if `label` is empty). Guides have no key and no group. Ids come from `ChartPicks.build`, which keeps a mark's id stable when marks are reordered and across revisions (`roc-native-windows/platform/ChartPicks.roc:13-30`).
- The selected key's marks are drawn with selection emphasis: `2` more points of stroke width on a line and a `2.5`-point outline in the `Title` ink on a box or dot (`roc-native-windows/platform/Viz.roc:845-901`).
- Hover and focus readout: `Entered`/`Left` (pointer) and `Focused`/`Unfocused` (keyboard) track the active mark id in local state and render an in-scene readout bar (`InFront` box and text) for the active mark's `label` when non-empty, requiring no popover control.
- `Clicked` on a group, from the pointer, the keyboard, or VoiceOver, resolves through the pick index to a `Pick` and calls `on_change` (or updates local `Engine.state`). Clicking the frame's margin or empty space leaves the selection unchanged; an event whose id is absent from the current `ChartPicks` index is dropped. A `Group` pick whose `revision` differs from the current `plan.revision` is invalidated when the plan updates.
- With `Local`, the selection is held with `Engine.state`, targeting `roc-signals` engine `0.10.0`.

A plan with more than 1,024 keyed marks exposes no per-mark children to VoiceOver and remains one image (`08-surface-marks-keyboard-voiceover.md`). The plan's `rows` are the accessible alternative, shown via `Viz.table` in "Pair a canvas with a data table, and copy or export it".

## Modelling

Quint: this issue adds no host state. The host's part is covered by `models/surface_pick.qnt`.

roc-star: `tests/star/viz/`, the family the plan model starts, gains the lowering and the pick index.

`correctness.roc` gains, from `roc-native-windows/tests/star/charts/correctness.roc` (`check_picks`):

- Every keyed mark yields one pick group, every group's id resolves to that mark's key, and every unkeyed mark yields none.
- `InFront` marks follow every `Behind` mark in the scene.
- Hovering or focusing a mark id emits a finite readout inside the plan frame and drops gracefully when the id leaves the plan.
- The scene of a plan with `n` marks has at most `4n + 8` scene marks, so a plan under 16,000 marks fits a frame's 65,536-point bound (`Text` marks cost 4 points).

It also gains a `Model` machine for selection: events `clicked(id)`, `hovered(id)`, `planReplaced(revision)`, and `cleared`; rules that the selection is `Cleared` or names a key of the current plan, and that a `Group` pick from an older revision never survives `planReplaced`. `Model.walk_target` runs it under `macos.roc star`.

`perf.roc` gains one workload: plan-to-scene lowering, `Linear` in marks for 64 to 8,192.

## Tests

`tests/apps/viz` shows a bar plan and a line of text naming the selection.

- `(expect-dump …)` shows the plan's title and axis labels as scene texts.
- A pointer press and release on the second bar changes the text to that row's key; a click on the frame's margin leaves it unchanged.
- Moving the pointer onto a bar shows its hover readout in the dump; moving off clears it.
- Three right-arrow keys and Return select the third bar.
- `(expect-accessible (surface "Revenue bridge") :role group :children 6)`.
- With `Controlled`, a button that sets the selection moves the emphasis: a probe on the selected bar's outline finds the `Title` ink.
- A dark-appearance run probes a label and finds a light colour.
- Empty `marks` or `width <= 0` renders cleanly without crashing.

## Documentation

- `docs/data.adoc`, "Viz" (reference): `Viz.view` and its props, selection, hover readout, non-positive dimension clamping, and the 1,024-mark VoiceOver rule.
- `docs/visualize.adoc` (how-to): `[#show-plan-in-window]` "Show a plan in a window", `[#share-selection-table]` "Share a selection between a plot and a table", and `[#fit-long-labels]` "Fit long labels", each with `// spec:` and `include::` from Harbourline (`examples/business-dashboard`). The chapter opens with the walkthrough of Harbourline, a quarter played week by week.
- `examples/business-dashboard/README.md` stays a front door (under 40 lines): what the app is for, a picture, how to run it, and a link to `docs/visualize.adoc`.
- `docs/ui.adoc`, "Drawing" (reference): a link to `Viz.view` for an author who wants a chart rather than raw marks.
- `docs/search-config.tsv`: `term` rows for `Viz.view` and `Viz.Pick`.
- Release note: "`Viz.view` shows a `Viz.Plan` with selection, hover readout, keyboard and VoiceOver support."

## Examples

Harbourline (`examples/business-dashboard`) gets its weekly plots with this issue. It writes them into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds: that issue owns the window, the move between screens, the week's advance, and the tables, and the app shows its tables alone until these plots land. If the shell has not landed when this issue does, this issue is covered by `tests/apps/viz` and that issue writes the code. The user runs three refrigerated depots for thirteen weeks: they read orders, capacity, and service on plots, choose a response to each week's incident, and advance the week. Selecting a bar selects its depot in the table beside it.

The `roc-native-windows` app is 3,701 lines over `Viz`, `Plots`, `Diagrams`, `Reports`, and `Format`, with eight specs. The reader learns the shape every screen has: rows in the store, a planner in a signal, `Viz.view` for the plan, and a table for the same rows. Each screen's comments say what to change to show a different measure.

Two parts are outside this issue. The depot bar chart waits for "Port Charts on Canvas", and the shell around the pages, which is Fluent on Windows, belongs to the Harbourline issue. The Excel, Word, and PDF exports use `roc-xlsx`, `roc-docx`, and `roc-pdf`, which the app names as the Windows app does.

The specs' own screen, a bar plan beside a line of text naming the selection, goes to `tests/apps/viz`.

## Decisions

- **Lower `Viz.view` straight to `Ui.surface` instead of waiting for `Canvas`**: A `Viz.Plan` uses nothing `Canvas` adds, so lowering directly to `Ui.surface` puts all 33 plots and the diagrams on screen before layers, viewports, or gestures land.

## Performance

- **What can grow:** Marks in a plan (to about 16,000 in one surface), keyed marks and pointer moves. A hover or a selection must not depend on the number of marks, and must not run the planner or `ChartPicks.build` again.
- **Record:** The specs of `tests/apps/viz` for hover and selection, and a scenario in `bench/app` with 100, 1,000 and 8,000 marks that hovers, selects and changes one row. `tests/star/viz/perf.roc` keeps lowering `Linear`.
- **Expected cost:** A hover should be one turn with command bytes for the readout alone and one `attr-apply`, with no `layout-pass`. As written it cannot be: the readout and the selection outline are marks in the one `scene` of one `Ui.surface`, so each move to another bar lowers, encodes, sends and parses the whole plot. Put the readout and the emphasis on their own layers (`Ui.layered_surface`) so the data layer is untouched, and bound command bytes on the hover at three sizes.
- **Look for:** The plot lowered again for `Focused` and `Entered`. The pick index rebuilt per event. A hidden or unselected view still lowering its plan.
- **Queries:** `turns` for command bytes and allocations of the hover turn, `syncs` for its attributes, `input_latency` for the pointer. No count of surface draws or marks parsed exists yet (see "Draw text on a drawing surface").

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Viz.view`, `Viz.Pick`, `Viz.Props`, and `ChartPicks` are exposed and implemented over `Ui.surface`, clamping non-positive/non-finite plan dimensions and dropping stale pick ids or outdated `Group` revisions.
- [ ] Selection (`Local` and `Controlled`), keyboard/VoiceOver navigation (`Clicked`, `Focused`, `Unfocused`), in-scene hover/focus readout (`Entered`/`Left`), and selection outline emphasis (`+2` pt stroke, `2.5` pt `Title` outline) behave per spec, with the `1,024` named-mark VoiceOver cutoff enforced.
- [ ] `tests/star/viz/{correctness,perf}.roc` pass under `macos.roc star`, including the `Model` selection machine (`model` invariants + `planReplaced`), `4n + 8` mark-count bound, and `Linear` lowering workload (64 to 8,192 marks).
- [ ] `tests/apps/viz` specs (pointer selection, margin click, hover readout, keyboard arrow+Return, `expect-accessible`, `Controlled` probe, dark appearance, empty plan) pass under `blueprint run check -- specs`.
- [ ] `docs/data.adoc`, `docs/visualize.adoc`, `docs/ui.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Viz.roc` (`view`, `mount`, `layer`), `platform/ChartPicks.roc`, `docs/chart-activation.adoc`, `tests/star/charts/correctness.roc` (`check_picks`).
- roc-star: `platform/Model.roc` (`walk_target`).
