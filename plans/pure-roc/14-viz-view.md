---
title: Show a Viz.Plan on a surface with Viz.view
area: pure-roc
kind: feature
size: L
depends_on: ["Draw bar and line charts with Charts", "Add dashes, joins, caps, even-odd fills and clips to surface marks", "Reach a surface's pickable marks from the keyboard and VoiceOver", "Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites", "Describe a drawing surface and its regions to VoiceOver", "Find, highlight and hide the marks of a large drawing", "Compose a surface from layers that each have a view transform"]
needs_roc_signals_release: no
touches: [platform/Declared.roc, platform/Viz.roc, platform/Column.roc (new), platform/Worker.roc, docs/background.adoc, bench/app, platform/main.roc, platform/test.roc, tests/star/viz, docs/data.adoc, docs/ui.adoc, docs/visualize.adoc, docs/search-config.tsv, examples/business-dashboard, tests/apps/viz]
---

An app can put any `Viz.Plan` on screen with one call, and the user can click a bar, or reach it by keyboard or VoiceOver, to select the row behind it. Today a plan can be tested and written as SVG and nothing shows it. A plan is a flat list of boxes, dots, lines, polygons, and texts, so it needs a surface with text, dashes, and picking and none of a canvas's layers or zoom. `Viz.view` therefore shows a plan on `Ui.layered_surface` and does not wait for `Canvas`. A job always makes the plan and draws it, because both cost what the data does. The author of a small plot writes no job: one declaration names the plot and the pure function that plans it, and the platform does the rest.

## The plan model comes with this plan

`Viz.Plan` is planned as data before anything is drawn: marks (`Box`, `Dot`, `Line`, `Polygon`, `Text`) with an ink, a key and a label, the table of rows behind them, and the problems of its layout. `requests`, `layout`, `layout_with`, `reflow` and `fit_label` place its labels, `svg` and `svg_pieces` write it as a file with every text escaped, and `Palette` gives each of eleven inks a colour for light and dark windows and for print. Port them from `roc-native-windows/platform/Viz.roc` with their suite in `tests/star/viz`, and from `ChartCore.roc` what the planners use: histogram bins, `decimate_lttb`, curves, wedges, arrows and `VectorScene`. Layout is linear in the labels and never compares all pairs. `Format` gains compact numbers, percent and durations. The history of `plans/pure-roc/11-viz-plan-chartcore.md` has the whole plan.

A text of a plan can be turned, and can keep its size on screen while the scene is zoomed. The mark `Text` of a surface has neither yet, so this plan adds `turn` and `scaling : [WithScene, Constant]` to it. The history of `plans/pure-roc/04-surface-text.md` says how.

## Proposed API

**Show data that the page has.** This is a complete app:

```roc
app [grants, main] { pf: platform "https://…" }

import pf.Engine
import pf.Grants
import pf.Plots
import pf.Viz

grants = Grants.use([Grants.workers])

steps = Viz.plot({
	name: "example.org/steps",
	plan: |stages| Plots.funnel({ frame: { title: "From visit to order" }, eligible: 900, period: "This week", stages }),
})

stages = [
	{ key: "visit", label: "Visited", count: 900 },
	{ key: "cart", label: "Filled a basket", count: 310 },
	{ key: "order", label: "Ordered", count: 120 },
]

main : Engine.Program
main =
	Engine.program(|| steps.view(Engine.const(stages), {}))
		.with_workers([steps.registration()])
```

On Windows the same plot is planned on the page, and the author handles its error:

```roc
match Plots.funnel({ frame: { title: "From visit to order" }, eligible: 900, period: "This week", stages }) {
	Ok(plan) => Viz.view({ plan: Engine.const(plan) })
	Err(_) => Ui.text("The plot could not be drawn.")
}
```

The macOS app has the name and the registration more, as each task has. It has no `match`, no waiting state and no request, and it stays off the main thread. In a real app the signal comes from the store, and nothing else changes.

```roc
## A plot declared once: how to plan it from the app's own data.
Plot(data, error) :: { .. }.{
	registration : Plot(data, error) -> Worker.Registration
	view : Plot(data, error), Signal(ctx, data), Props(ctx, error) -> Elem(ctx)
}

## `plan` is pure and runs in a job, so it may take its time. `error`
## explains itself in a sentence, as the errors of `Plots` do.
plot : { name : Str, plan : data -> Try(Plan, error), palette : Palette ?? Viz.default_palette } -> Plot(data, error)
	where [data.Wire.Sendable, data.is_eq : data, data -> Bool, error.Wire.Sendable, error.explain : error -> Str]

Props(ctx, error) := {
	## Keep the selection inside the view, or share it with a table.
	selection : [Local, Controlled({ value : Signal(ctx, Pick), on_change : HandlerOf(ctx, Pick) })] ?? Local,
	## Show a failure as a sentence in the plot's place, or hear of it and
	## keep the last picture.
	failure : [InPlace, Handled(HandlerOf(ctx, Failure(error)))] ?? InPlace,
	reference : [Unreferenced, Reference(Str)] ?? Unreferenced,
	width : Ui.Length ?? Fill,
	height : Ui.Length ?? Fixed(360),
}

Failure(error) : [Plan(error), Draw(Drawing.DrawingError), DataTooLarge({ limit : U64 }), Job(Worker.Error(Worker.Never))]
```

What the platform does for a declared plot:

- It asks for a picture when the view appears and when the data changes to an unequal value. A view that is hidden asks for nothing.
- One job runs at a time for each view. When the data changes meanwhile, only the newest waits, and its job starts when the running one has answered. A picture of older data is shown only if nothing newer is on screen, so a plot of live data keeps moving.
- The last picture stays until the next is ready. Until the first, the frame is empty and VoiceOver reads "Loading".
- A failure is one sentence in the plot's place, in the secondary label colour, and VoiceOver reads it. The next picture replaces it.

**Send numbers as one block.** The data crosses to the job each time it changes. A `Column` crosses as one byte string:

```roc
## A list of numbers that crosses between the page and a job in one piece.
Column :: List(U8).{
	from_list : List(F64) -> Column
	to_list : Column -> List(F64)
	iter : Column -> Iter(F64)
	len : Column -> U64
	is_eq : _
}
```

It holds eight bytes for each number, and its codec is `WireCodec`'s bulk byte string. A `List(F64)` is written number by number. A list of records with text is worse: with Roc 0.1.0 each text copies what was written before it ([roc-lang/roc#13667](https://github.com/roc-lang/roc/issues/13667)), so the cost is quadratic. Any task may use a `Column` in its input or answer.

This form is for data that the page has anyway, up to 64 KiB once encoded. That is about 8,000 numbers in columns, or a few hundred rows of records with text. More answers `DataTooLarge`, and the sentence in the plot's place says to load the data in a job. It is the limit that a kept input has, for the same reason.

**Show data that a job loads.** For a file, a database or an answer of any size, the app's own task plans and draws, and the page never has the data:

```roc
## A plan that a job has drawn, with what the page needs to show it: the
## plan's title, description, size and revision, and a drawing. The marks,
## their labels and their keys are in the drawing, in the host.
Picture :: { .. }

## In a job: draw a plan. The palette says which `Ui.Color` each of the
## plan's ink roles is drawn in.
draw! : Plan, { palette : Palette ?? Viz.default_palette } => Try(Picture, Drawing.DrawingError)

## `Waiting` until the first answer. Afterwards keep the last picture
## while a job makes the next.
view : Signal(ctx, [Waiting, Shown(Picture)]), Props(ctx, error) -> Elem(ctx)

## A whole entity, a part of it or a group defined by a query at a revision.
Pick : [Cleared, Entity(Str), Part({ key : Str, series : Str, part : Str }), Group({ key : Str, query : Str, revision : U64 })]
```

```roc
bridge : Worker.Task(Quarter, Viz.Picture, Problem)
bridge = Worker.task({
	name: "example.org/bridge",
	run!: |quarter| Viz.draw!(bridge_plan(load!(quarter)?)?, {}),
})

Viz.view(cells.bridge.signal(), { selection: Controlled({ value: picked, on_change: pick }) })
```

`plot` is written with `draw!` and `view`, so the two forms draw alike.

`Pick` and `selection` follow `roc-native-windows` (`roc-native-windows/platform/Viz.roc:78-87`). Its `ChartPicks`, an index from a mark's number to its key, is not ported. A pick group carries its key here, and the event reports it, so the page holds no table of marks. The other props differ so:

- No form takes a plan on the page. It would be the one that everybody picks, and its first large table would plan, encode and parse there. A declared plot is as short and runs in a job.
- A `plan` error is typed and has `explain`, so the platform can show it and the author can still match on it.
- The picture's name is the plan's `title` and its details the plan's `description`, as in `roc-native-windows`. They fill the surface's `Described` description, whose label and details are signals under "Describe a drawing surface and its regions to VoiceOver".
- `test_id` is dropped. A spec finds a surface by its label (`docs/specs.adoc`, "Locators"), which is the plan's `title`.
- `palette` is new and belongs to `plot` and `draw!`. A mark carries an ink role, and the palette says which `Ui.Color` draws it; in `roc-native-windows` a mark carries a Fluent token the theme resolves. `Palette` and `default_palette` come with the plan model.

## First step: compile the forms

Before anything else, the two complete apps, one with `Viz.plot` and one with a task of its own and `Viz.draw!`, compile and run against stubs with the pinned Roc. The stubs have the types above and draw one box. They answer what no plan can: whether `Plot(data, error)` keeps a function and a worker's registration in one value, whether the `where` clause finds `error.explain` and `data.is_eq` for an error and a record that the app defines, and whether an app's own type for `data` crosses with no codec of the author's.

If a type does not work with Roc 0.1.0, the form changes here, before a plan is drawn with it, and "Show a thematic map with GeoMap" and "Offer matches as a person types with Forms.suggestions" take the changed form. A likely change is `explain` as a field of `plot`'s record and not a method that the compiler looks up. A compiler defect gets an issue with a reproducer and a `TODO`, as every workaround does.

## Host work

None beyond the surface issues this depends on. `Viz.plot` is a `Worker.task` with `on_cancel: Finish`, so a change of data never stops a worker, over a site that follows its answers. That site is one internal module, `platform/Declared.roc`, which `Charts`, `GeoMap` and `Forms.suggestions` use too. The plan that lands first writes it. The view has two layers. `data` is the drawing from the job. `readout` is the page's own marks, a box and a text, or nothing. The lowering is pure Roc, gives an `Iter` of marks, and runs inside `draw!`:

- The surface's space is `Fit({ x: 0, y: 0, width, height })` of the plan, clamping non-positive or non-finite `plan.width` and `plan.height` to `1` so a plan scales to its view without distortion and never crashes on degenerate bounds. An author who wants text at a fixed size reflows the plan to the view's width with `Viz.reflow`.
- Marks are emitted in paint order (`roc-native-windows/platform/Viz.roc:752-782`): guide boxes and lines, then data boxes, polygons, lines, and dots, then text, with `InFront` marks last.
- A mark with a non-empty `key` is wrapped in a `Ui.Pick` group (`Ui.PickHit` `Painted`) with its `key`, whose accessible name is its `label` (falling back to `key` if `label` is empty). Guides have no key and no group. The group's number is its place. The host keeps focus and hover by key, so they survive a new picture that orders its marks differently.
- The selected key is the data layer's `highlight`: a `2.5`-point outline in the `Title` ink around that group, drawn by the host over the picture. A selection sends one key.
- Hover and focus readout: `Entered`/`Left` (pointer) and `Focused`/`Unfocused` (keyboard) report the group's name and box. The view keeps them in local state and draws the readout on its own layer (box and text) when the name is not empty, requiring no popover control.
- `Clicked` on a group, from the pointer, the keyboard, or VoiceOver, gives the key in its event, which becomes a `Pick` and goes to `on_change` (or updates local `Engine.state`). Clicking the frame's margin or empty space leaves the selection unchanged. A `Group` pick whose `revision` differs from the current picture's is invalidated when the picture changes. A selected key that the new picture lacks highlights nothing.
- With `Local`, the selection is held with `Engine.state`, targeting `roc-signals` engine `0.10.0`.

Every keyed mark is reached by keyboard and VoiceOver, however many there are ("Reach a surface's pickable marks from the keyboard and VoiceOver"). A dense plan is quicker to read as its `rows`, shown via `Viz.table` in "Pair a canvas with a data table, and copy or export it".

## Modelling

Quint: this issue adds no host state. The host's part is covered by `models/surface_pick.qnt`.

roc-star: `tests/star/viz/`, the family the plan model starts, gains the lowering.

`correctness.roc` gains, from `roc-native-windows/tests/star/charts/correctness.roc` (`check_picks`):

- Every keyed mark yields one pick group, every group carries that mark's key, and every unkeyed mark yields none.
- `InFront` marks follow every `Behind` mark in the scene.
- A readout for any box lies inside the frame, and has at most two marks.
- The scene of a plan with `n` marks has at most `4n + 8` scene marks.

It also gains a `Model` machine for selection: events `clicked(id)`, `hovered(id)`, `planReplaced(revision)`, and `cleared`; the rule that a `Group` pick from an older revision never survives `planReplaced`. `Model.walk_target` runs it under `macos.roc star`.

A second `Model` machine is the declared plot's: events `dataChanged(v)`, `answered(v)`, `failed(v)`, `hidden` and `shown`. Rules: at most one job runs; when none runs and the view is shown, the newest data was asked for; a picture never replaces one of newer data; a failure keeps the picture under `Handled`.

`Column` round-trips any list of `F64`, with `NaN`, both zeros and infinities kept bit for bit, through its own functions and through the codec.

`perf.roc` gains one workload: plan-to-scene lowering, `Linear` in marks for 64 to 8,192, and one for a `Column` of 64 to 8,192 numbers, encoded and decoded.

## Tests

`tests/apps/viz` shows a bar plan and a line of text naming the selection.

- `(expect-dump …)` shows the plan's title and axis labels as scene texts.
- A pointer press and release on the second bar changes the text to that row's key; a click on the frame's margin leaves it unchanged.
- Moving the pointer onto a bar shows its hover readout in the dump; moving off clears it.
- Three right-arrow keys and Return select the third bar.
- `(expect-accessible (surface "Revenue bridge") :role group :children 6)`. In Harbourline, each bar's name and value agree with the table beside it after a week change.
- With `Controlled`, a button that sets the selection moves the emphasis: a probe on the selected bar's outline finds the `Title` ink, and `mark-decode` and `layer-draw` are 0.
- A changed row asks the job again, and the last picture stays until the next is drawn.
- The complete app above is a fixture, so it compiles and its spec finds three bars.
- With `(hold-answers)`, three changes of the data ask two jobs, and the last one's picture is shown at the end.
- A plan that is refused shows its sentence, and with `Handled` the last picture stays and the app hears the error.
- Data over 64 KiB shows the sentence for `DataTooLarge`, and no job runs.
- A dark-appearance run probes a label and finds a light colour.
- `Waiting` shows an empty frame with no title. Empty `marks` or `width <= 0` renders cleanly without crashing.

## Documentation

- `docs/data.adoc`, "Viz" (reference): `Viz.plot`, `Viz.view` and their props, `Column`, the 64 KiB of a declared plot, selection, hover readout, and non-positive dimension clamping.
- `docs/visualize.adoc` (how-to): `[#show-plan-in-window]` "Show a plot in a window", which starts from the complete app, `[#plot-loaded-data]` "Plot data that a job loads", `[#share-selection-table]` "Share a selection between a plot and a table", and `[#fit-long-labels]` "Fit long labels", each with `[specs=…]` and `include::` from Harbourline (`examples/business-dashboard`). The chapter opens with the walkthrough of Harbourline, a quarter played week by week.
- `examples/business-dashboard/README.md` stays a front door (under 40 lines): what the app is for, a picture, how to run it, and a link to `docs/visualize.adoc`.
- `docs/ui.adoc`, "Drawing" (reference): a link to `Viz.view` for an author who wants a chart rather than raw marks.
- `docs/background.adoc`: send numbers as a `Column`.
- `docs/search-config.tsv`: `term` rows for `Viz.plot`, `Viz.view`, `Viz.Pick` and `Column`.
- Release note: "`Viz.plot` declares a plot of the app's own data, and `Viz.view` shows one that a job drew, with selection, hover readout, keyboard and VoiceOver support."

## Examples

Harbourline (`examples/business-dashboard`) gets its weekly plots with this issue. It writes them into the shell that "Add Harbourline, the one example that reads data from plots, maps and tables" builds: that issue owns the window, the move between screens, the week's advance, and the tables, and the app shows its tables alone until these plots land. If the shell has not landed when this issue does, this issue is covered by `tests/apps/viz` and that issue writes the code. The user runs three refrigerated depots for thirteen weeks: they read orders, capacity, and service on plots, choose a response to each week's incident, and advance the week. Selecting a bar selects its depot in the table beside it.

The `roc-native-windows` app is 3,701 lines over `Viz`, `Plots`, `Diagrams`, `Reports`, and `Format`, with eight specs. The quarter's data is in the store and small, so each screen declares its plots with `Viz.plot` and passes them a signal. The reader learns that shape, and the comments say when a plot needs a task of its own. This issue adds `Grants.workers` to its `grants`. Each screen's comments say what to change to show a different measure.

Two parts are outside this issue. The depot bar chart is one of "Draw bar and line charts with Charts", and the shell around the pages, which is Fluent on Windows, belongs to the Harbourline issue. The Excel, Word, and PDF exports use `roc-xlsx`, `roc-docx`, and `roc-pdf`, which the app names as the Windows app does.

The specs' own screen, a bar plan beside a line of text naming the selection, goes to `tests/apps/viz`.

## Decisions

- **Show `Viz.view` on `Ui.layered_surface` instead of waiting for `Canvas`**: A `Viz.Plan` uses nothing `Canvas` adds, so all 33 plots and the diagrams are on screen before viewports or gestures land.
- **Two forms, both in a job**: `Viz.plot` for data the page has, and `draw!` in a task for data that a job loads. A form that planned small data on the page would be faster for six values by one hop between threads, and would need a third rule for where it ends.

## Performance

- **What can grow:** Marks in a plan, keyed marks, pointer moves, and for a declared plot the bytes of its data and how often it changes. A hover or a selection must not depend on the number of marks, and must not run the planner again.
- **Record:** The specs of `tests/apps/viz` for hover and selection, and a scenario in `bench/app` with 100, 1,000 and 8,000 marks that hovers, selects and changes one row. A second one changes the data of a declared plot with columns of 100, 1,000 and 8,000 numbers, and with 30, 100 and 300 records with text. Both are built as an app ships, where the compiler's cost shows. `tests/star/viz/perf.roc` keeps lowering `Linear`.
- **Expected cost:** A hover is one turn with command bytes for the readout alone, and a selection is one with one key. Both are `constant` in marks for command bytes, page allocations and `pick-test`, with no `mark-decode` and no `layer-draw` of the data. A changed row is one job, linear in marks, and one answer turn that sets a handle, `constant` on the page.
- **The cost that stays:** a declared plot's data crosses each time it changes, whole, and is compared with the last on the page. With `Column`s that is linear, and 64 KiB at most. Records with text are quadratic with Roc 0.1.0 (roc-lang/roc#13667), which the limit bounds: the scenario records the allocated bytes at 300 records, and the manual names the number of rows up to which this form fits. Above it, or for data that changes many times a second, the author puts the numbers in columns or lets a job load them. A `TODO` with the issue marks the advice, which goes when the compiler is upgraded.
- **Look for:** A declared plot asked again when its data did not change. The app's whole model passed as the data, where a `map` to what the plot needs would do. The plan answered to the page beside its picture. The plot drawn again for `Focused` and `Entered`. A view that is not shown and still asks for its picture.
- **Queries:** `growth`, `turns`, `syncs`, `idle_work` for draws and hit tests, `workers` for the job and `input_latency` for the pointer.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] Both complete apps compiled against stubs before the rest was written, and this plan's API is the form that compiled.
- [ ] `Viz.plot` declares a plot, and the complete app at the top of this plan runs as written: it waits, keeps the last picture, drops stale answers and shows a failure with no code of the author's.
- [ ] `Column` crosses as one byte string, and its cost in the shipped profile is linear.
- [ ] `Viz.draw!`, `Viz.Picture`, `Viz.view`, `Viz.Pick` and `Viz.Props` are exposed and implemented over `Ui.layered_surface`, clamping non-positive/non-finite plan dimensions and dropping outdated `Group` revisions. No plan or list of marks reaches the page.
- [ ] Selection (`Local` and `Controlled`), keyboard/VoiceOver navigation (`Clicked`, `Focused`, `Unfocused`), in-scene hover/focus readout (`Entered`/`Left`), and selection outline emphasis (`2.5` pt `Title` outline) behave per spec, for any number of keyed marks.
- [ ] `tests/star/viz/{correctness,perf}.roc` pass under `macos.roc star`, including the `Model` selection machine (`model` invariants + `planReplaced`), `4n + 8` mark-count bound, and `Linear` lowering workload (64 to 8,192 marks).
- [ ] `tests/apps/viz` specs (pointer selection, margin click, hover readout, keyboard arrow+Return, `expect-accessible`, `Controlled` probe, dark appearance, empty plan) pass under `blueprint run check -- specs`.
- [ ] `docs/data.adoc`, `docs/visualize.adoc`, `docs/ui.adoc`, and `docs/search-config.tsv` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `platform/Viz.roc` (`view`, `mount`, `layer`), `platform/ChartPicks.roc` (not ported), `docs/chart-activation.adoc`, `tests/star/charts/correctness.roc` (`check_picks`).
- roc-star: `platform/Model.roc` (`walk_target`).
