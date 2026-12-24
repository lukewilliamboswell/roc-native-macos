---
title: Show the value under the pointer in a chart
area: pure-roc
kind: feature
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/Charts.roc, platform/main.roc, platform/test.roc, host/drawing, tests/apps/surface, tests/star, bench/app, docs/ui.adoc, docs/architecture-media.adoc, docs/search-config.tsv]
---

The bar or sample under the pointer says its name and value. `Charts` draws bars and lines today.

A screen shows at most about two points for each point of width. So a chart needs no canvas and no worker of its own: a job reduces large data, and the page draws the result.

## The readout

A surface hears `on_hover`, and the bar or sample under the pointer says its name and value on a second surface in `Ui.overlay`.

`on_hover : [Ignored, Handled(HandlerOf(ctx, SurfaceHover))]` with `SurfaceHover : [Outside, Over(Point)]` sends the newest place, at most once at a refresh and before any other input. `Outside` comes once: when the pointer leaves, something covers the surface, the surface is hidden, or a drag ends outside it. Nothing is sent when nobody listens, while a button is down, or when the view changes under a still pointer. The step `hover` of a spec takes a place.

## Tests

A host test for the order of a hover. Expects for the nearest bar and sample, with none, one and equal places. A spec of `tests/apps/charts` moves the pointer, reads the readout and counts turns.

## Performance

- **What can grow:** movements of the pointer, and bars and samples under it.
- **Record:** a hover in the scenario `chart` of `bench/app`.
- **Expected cost:** a hover is `constant` in what the page draws, and doesn't lay out the chart again.

## Not in this plan

Each of these is in a plan that waits for a decision on special charts: text that is turned or keeps its size in a zoom, and the plan model with SVG ("Show a Viz.Plan on a surface with Viz.view"), brush, zoom and the keys at a press ("Add Canvas for layered, zoomable, pickable drawings in world coordinates"), marks that answer the pointer ("Reach a surface's pickable marks from the keyboard and VoiceOver"), and time and log scales, stacked bars and a legend that hides series ("Add the other charts and the micro charts to Charts").
