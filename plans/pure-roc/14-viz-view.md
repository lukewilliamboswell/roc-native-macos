---
title: Show a Viz.Plan on a surface with Viz.view
area: pure-roc
kind: feature
size: M
depends_on: ["Draw text on a drawing surface", "Add dashes, joins, caps, even-odd fills and clips to surface marks", "Report which mark of a surface the pointer is over", "Reach a surface's pickable marks from the keyboard and VoiceOver", "Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites", "Port the Viz plan model, ChartCore and SVG export", "Describe a drawing surface and its regions to VoiceOver", "Build a large drawing in a worker job", "Compose a surface from layers that each have a view transform"]
needs_roc_signals_release: no
touches: [platform/Viz.roc, platform/main.roc, platform/test.roc, tests/star/viz, docs/data.adoc, docs/ui.adoc, docs/visualize.adoc, docs/search-config.tsv, examples/business-dashboard, tests/apps/viz]
---

An app can put any `Viz.Plan` on screen with one call, and the user can click a bar, or reach it by keyboard or VoiceOver, to select the row behind it. Today a plan can be tested and written as SVG and nothing shows it. A plan is a flat list of boxes, dots, lines, polygons, and texts, so it needs a surface with text, dashes, and picking and none of a canvas's layers or zoom. `Viz.view` therefore shows a plan on `Ui.layered_surface` and does not wait for `Canvas`. A job makes the plan and draws it, because both cost what the data does. The page shows the picture.

## Proposed API

```roc
## A whole entity, a part of it or a group defined by a query at a revision.
Pick : [Cleared, Entity(Str), Part({ key : Str, series : Str, part : Str }), Group({ key : Str, query : Str, revision : U64 })]

## A plan that a job has drawn, with what the page needs to show it: the
## plan's title, description, size and revision, and a drawing. The marks,
## their labels and their keys are in the drawing, in the host.
Picture :: { .. }

## In a job: draw a plan. The palette says which `Ui.Color` each of the
## plan's ink roles is drawn in.
draw! : Plan, { palette : Palette ?? Viz.default_palette } => Try(Picture, Drawing.DrawingError)

Props(ctx) := {
	## `Waiting` until the first answer. Afterwards keep the last picture
	## while a job makes the next.
	picture : Signal(ctx, [Waiting, Shown(Picture)]),
	## Keep the selection inside the view, or share it with a table.
	selection : [Local, Controlled({ value : Signal(ctx, Pick), on_change : HandlerOf(ctx, Pick) })] ?? Local,
	reference : [Unreferenced, Reference(Str)] ?? Unreferenced,
	width : Ui.Length ?? Fill,
	height : Ui.Length ?? Fixed(360),
}

view : Props(ctx) -> Elem(ctx)
```

```roc
bridge : Worker.Task(Quarter, Viz.Picture, Problem)
bridge = Worker.task({
	name: "example.org/bridge",
	run!: |quarter| Viz.draw!(bridge_plan(load!(quarter)?)?, {}),
})

Viz.view({ picture: cells.bridge.signal(), selection: Controlled({ value: picked, on_change: pick }) })
```

`Pick` and `selection` follow `roc-native-windows` (`roc-native-windows/platform/Viz.roc:78-87`). Its `ChartPicks`, an index from a mark's number to its key, is not ported. A pick group carries its key here, and the event reports it, so the page holds no table of marks. The other props differ so:

- The view takes a picture and not a plan. A form that takes a plan on the page was the other choice. It would be the one that everybody picks, and its first large table would plan, encode and parse on the page.
- The picture's name is the plan's `title` and its details the plan's `description`, as in `roc-native-windows`. They fill the surface's `Described` description, whose label and details are signals under "Describe a drawing surface and its regions to VoiceOver".
- `test_id` is dropped. A spec finds a surface by its label (`docs/specs.adoc`, "Locators"), which is the plan's `title`.
- `palette` is new and belongs to `draw!`. A mark carries an ink role, and the palette says which `Ui.Color` draws it; in `roc-native-windows` a mark carries a Fluent token the theme resolves. `Palette` and `default_palette` are defined in "Port the Viz plan model, ChartCore and SVG export".

## Host work

None beyond the surface issues this depends on. The view has two layers. `data` is the drawing from the job. `readout` is the page's own marks, a box and a text, or nothing. The lowering is pure Roc, gives an `Iter` of marks, and runs inside `draw!`:

- The surface's space is `Fit({ width, height })` of the plan, clamping non-positive or non-finite `plan.width` and `plan.height` to `1` so a plan scales to its view without distortion and never crashes on degenerate bounds. An author who wants text at a fixed size reflows the plan to the view's width with `Viz.reflow`.
- Marks are emitted in paint order (`roc-native-windows/platform/Viz.roc:752-782`): guide boxes and lines, then data boxes, polygons, lines, and dots, then text, with `InFront` marks last.
- A mark with a non-empty `key` is wrapped in a `Ui.Pick` group (`Ui.PickHit` `Painted`) with its `key`, whose accessible name is its `label` (falling back to `key` if `label` is empty). Guides have no key and no group. The group's number is its place. The host keeps focus and hover by key, so they survive a new picture that orders its marks differently.
- The selected key is the data layer's `highlight`: a `2.5`-point outline in the `Title` ink around that group, drawn by the host over the picture. A selection sends one key.
- Hover and focus readout: `Entered`/`Left` (pointer) and `Focused`/`Unfocused` (keyboard) report the group's name and box. The view keeps them in local state and draws the readout on its own layer (box and text) when the name is not empty, requiring no popover control.
- `Clicked` on a group, from the pointer, the keyboard, or VoiceOver, gives the key in its event, which becomes a `Pick` and goes to `on_change` (or updates local `Engine.state`). Clicking the frame's margin or empty space leaves the selection unchanged. A `Group` pick whose `revision` differs from the current picture's is invalidated when the picture changes. A selected key that the new picture lacks highlights nothing.
- With `Local`, the selection is held with `Engine.state`, targeting `roc-signals` engine `0.10.0`.

A plan with more than 1,024 keyed marks exposes no per-mark children to VoiceOver and remains one image (`08-surface-marks-keyboard-voiceover.md`). The plan's `rows` are the accessible alternative, shown via `Viz.table` in "Pair a canvas with a data table, and copy or export it".

## Modelling

Quint: this issue adds no host state. The host's part is covered by `models/surface_pick.qnt`.

roc-star: `tests/star/viz/`, the family the plan model starts, gains the lowering.

`correctness.roc` gains, from `roc-native-windows/tests/star/charts/correctness.roc` (`check_picks`):

- Every keyed mark yields one pick group, every group carries that mark's key, and every unkeyed mark yields none.
- `InFront` marks follow every `Behind` mark in the scene.
- A readout for any box lies inside the frame, and has at most two marks.
- The scene of a plan with `n` marks has at most `4n + 8` scene marks.

It also gains a `Model` machine for selection: events `clicked(id)`, `hovered(id)`, `planReplaced(revision)`, and `cleared`; the rule that a `Group` pick from an older revision never survives `planReplaced`. `Model.walk_target` runs it under `macos.roc star`.

`perf.roc` gains one workload: plan-to-scene lowering, `Linear` in marks for 64 to 8,192.

## Tests

`tests/apps/viz` shows a bar plan and a line of text naming the selection.

- `(expect-dump …)` shows the plan's title and axis labels as scene texts.
- A pointer press and release on the second bar changes the text to that row's key; a click on the frame's margin leaves it unchanged.
- Moving the pointer onto a bar shows its hover readout in the dump; moving off clears it.
- Three right-arrow keys and Return select the third bar.
- `(expect-accessible (surface "Revenue bridge") :role group :children 6)`.
- With `Controlled`, a button that sets the selection moves the emphasis: a probe on the selected bar's outline finds the `Title` ink, and `mark-decode` and `layer-draw` are 0.
- A changed row asks the job again, and the last picture stays until the next is drawn.
- A dark-appearance run probes a label and finds a light colour.
- `Waiting` shows an empty frame with no title. Empty `marks` or `width <= 0` renders cleanly without crashing.

## Documentation

- `docs/data.adoc`, "Viz" (reference): `Viz.view` and its props, selection, hover readout, non-positive dimension clamping, and the 1,024-mark VoiceOver rule.
- `docs/visualize.adoc` (how-to): `[#show-plan-in-window]` "Show a plan in a window", `[#share-selection-table]` "Share a selection between a plot and a table", and `[#fit-long-labels]` "Fit long labels", each with `// spec:` and `include::` from Harbourline (`examples/business-dashboard`). The chapter opens with the walkthrough of Harbourline, a quarter played week by week.
- `examples/business-dashboard/README.md` stays a front door (under 40 lines): what the app is for, a picture, how to run it, and a link to `docs/visualize.adoc`.
- `docs/ui.adoc`, "Drawing" (reference): a link to `Viz.view` for an author who wants a chart rather than raw marks.
- `docs/search-config.tsv`: `term` rows for `Viz.view` and `Viz.Pick`.
- Release note: "`Viz.view` shows a `Viz.Plan` with selection, hover readout, keyboard and VoiceOver support."

## Examples

Harbourline (`examples/business-dashboard`) gets its weekly plots with this issue. It writes them into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds: that issue owns the window, the move between screens, the week's advance, and the tables, and the app shows its tables alone until these plots land. If the shell has not landed when this issue does, this issue is covered by `tests/apps/viz` and that issue writes the code. The user runs three refrigerated depots for thirteen weeks: they read orders, capacity, and service on plots, choose a response to each week's incident, and advance the week. Selecting a bar selects its depot in the table beside it.

The `roc-native-windows` app is 3,701 lines over `Viz`, `Plots`, `Diagrams`, `Reports`, and `Format`, with eight specs. The reader learns the shape every screen has: a question in the store, a job that loads the rows, plans them and draws, `Viz.view` for the picture, and a table for the same rows. This issue adds `Grants.workers` to its `grants`. Each screen's comments say what to change to show a different measure.

Two parts are outside this issue. The depot bar chart waits for "Port Charts on Canvas", and the shell around the pages, which is Fluent on Windows, belongs to the Harbourline issue. The Excel, Word, and PDF exports use `roc-xlsx`, `roc-docx`, and `roc-pdf`, which the app names as the Windows app does.

The specs' own screen, a bar plan beside a line of text naming the selection, goes to `tests/apps/viz`.

## Decisions

- **Show `Viz.view` on `Ui.layered_surface` instead of waiting for `Canvas`**: A `Viz.Plan` uses nothing `Canvas` adds, so all 33 plots and the diagrams are on screen before viewports or gestures land.
- **One way to show a plan**: A small chart takes a job too. It costs a task of five lines, and the same code still works when the table grows.

## Performance

- **What can grow:** Marks in a plan (to about 16,000 in one surface), keyed marks and pointer moves. A hover or a selection must not depend on the number of marks, and must not run the planner again.
- **Record:** The specs of `tests/apps/viz` for hover and selection, and a scenario in `bench/app` with 100, 1,000 and 8,000 marks that hovers, selects and changes one row. `tests/star/viz/perf.roc` keeps lowering `Linear`.
- **Expected cost:** A hover is one turn with command bytes for the readout alone, and a selection is one with one key. Both are `constant` in marks for command bytes, page allocations and `pick-test`, with no `mark-decode` and no `layer-draw` of the data. A changed row is one job, linear in marks, and one answer turn that sets a handle, `constant` on the page.
- **Look for:** The plan answered to the page beside its picture. The plot drawn again for `Focused` and `Entered`. A view that is not shown and still asks for its picture.
- **Queries:** `growth`, `turns`, `syncs`, `idle_work` for draws and hit tests, `workers` for the job and `input_latency` for the pointer.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Viz.draw!`, `Viz.Picture`, `Viz.view`, `Viz.Pick` and `Viz.Props` are exposed and implemented over `Ui.layered_surface`, clamping non-positive/non-finite plan dimensions and dropping outdated `Group` revisions. No plan or list of marks reaches the page.
- [ ] Selection (`Local` and `Controlled`), keyboard/VoiceOver navigation (`Clicked`, `Focused`, `Unfocused`), in-scene hover/focus readout (`Entered`/`Left`), and selection outline emphasis (`2.5` pt `Title` outline) behave per spec, with the `1,024` named-mark VoiceOver cutoff enforced.
- [ ] `tests/star/viz/{correctness,perf}.roc` pass under `macos.roc star`, including the `Model` selection machine (`model` invariants + `planReplaced`), `4n + 8` mark-count bound, and `Linear` lowering workload (64 to 8,192 marks).
- [ ] `tests/apps/viz` specs (pointer selection, margin click, hover readout, keyboard arrow+Return, `expect-accessible`, `Controlled` probe, dark appearance, empty plan) pass under `blueprint run check -- specs`.
- [ ] `docs/data.adoc`, `docs/visualize.adoc`, `docs/ui.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Viz.roc` (`view`, `mount`, `layer`), `platform/ChartPicks.roc` (not ported), `docs/chart-activation.adoc`, `tests/star/charts/correctness.roc` (`check_picks`).
- roc-star: `platform/Model.roc` (`walk_target`).
