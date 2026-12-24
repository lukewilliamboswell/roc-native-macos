---
title: Draw bar and line charts with Charts
area: pure-roc
kind: feature
size: L
depends_on: []
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/Charts.roc, platform/main.roc, platform/test.roc, host/drawing, host/interfaces.json, examples/stopwatch, tests/apps/surface, tests/star, bench/app, docs/ui.adoc, docs/architecture-media.adoc, docs/search-config.tsv]
---

An app can show its own numbers as bars or lines, with axes, a legend and a readout under the pointer. Today an author draws every chart by hand from `Ui.surface` marks, and a surface has no text.

A screen shows at most about two points for each point of width. So a chart needs no drawing in the host, no canvas and no worker of its own: a job reduces large data, and the page draws the result.

```roc
Charts.view : Signal(ctx, Chart), Charts.Props(ctx) -> Elem(ctx)
Charts.bars : { label, categories, series } -> Try(Chart, ChartError)
Charts.lines : { label, series, x_title, y_title } -> Try(Chart, ChartError)
## Pure, for a job: keep the lowest and the highest samples at this width.
Charts.reduce : Chart, U32 -> Chart
```

## The steps

Each step lands by itself.

1. **Text as a mark** (M). `Text({ text, at, size, weight, color, anchor })` is one line at a place. It can have a greatest width, and the host cuts what is longer with an ellipsis. The host lays it out with Core Text, whose symbols join `host/interfaces.json` with Apple's public pages as evidence. The test app shows it.
2. **Bars** (M to L). Linear scale, ticks, bands, axes and labels, and a region with a name and a value for each bar, which VoiceOver reads. Copy nice ticks, scales and margins from `roc-native-windows/platform/ChartCore.roc`. A commit of its own gives Stopwatch a chart of its laps beside or below their list, with the fastest and the slowest in a colour of their own.
3. **Lines** (M). Several series, a legend and `reduce`. A line of more than 1,024 samples has a summary in place of regions: first, last, lowest and highest. Look again at Music and Checksum for data that suits it, and otherwise show it in the test app.
4. **The readout** (S to M). A surface hears `on_hover`, and the bar or sample under the pointer says its name and value on a second surface in `Ui.overlay`.

`on_hover : [Ignored, Handled(HandlerOf(ctx, SurfaceHover))]` with `SurfaceHover : [Outside, Over(Point)]` sends the newest place, at most once at a refresh and before any other input. `Outside` comes once: when the pointer leaves, something covers the surface, the surface is hidden, or a drag ends outside it. Nothing is sent when nobody listens, while a button is down, or when the view changes under a still pointer. The step `hover` of a spec takes a place.

## Tests

A host test for the layout and the greatest width of a text, and for the order of a hover. Expects for ticks, bands, `reduce` and the nearest sample, with empty, equal, negative and non-finite numbers. `tests/apps/surface` and Stopwatch have specs that read the dump and the accessibility tree.

## Performance

- **What can grow:** samples, bars, series, text marks and movements of the pointer.
- **Record:** a scenario `chart` in `bench/app` with 250, 1,000 and 4,000 samples on the page, and one with 1,000, 10,000 and 100,000 that a job reduces. Text marks have a step in the scenario `surface`.
- **Expected cost:** a new sample on the page is `linear`, and a hover is `constant`. The job is `linear`, and what it sends to the page and what the page draws stay the same.
- **Look for:** a hover that lays the chart out again, and an axis that measures all samples for each tick.

## Not in this plan

Each of these is in a plan that waits for a decision on special charts: text that is turned or keeps its size in a zoom, and the plan model with SVG ("Show a Viz.Plan on a surface with Viz.view"), brush, zoom and the keys at a press ("Add Canvas for layered, zoomable, pickable drawings in world coordinates"), marks that answer the pointer ("Reach a surface's pickable marks from the keyboard and VoiceOver"), and time and log scales, stacked bars and a legend that hides series ("Add the other charts and the micro charts to Charts").
