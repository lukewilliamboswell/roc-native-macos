---
title: Add Harbourline, the one example that reads data from plots, maps and tables
area: examples
kind: feature
size: L
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Check pure Roc with roc-star correctness and performance suites", "Port the plot, comparison and scorecard planners"]
needs_roc_signals_release: no
touches: [examples/business-dashboard (new), docs/images/business-dashboard.gif, docs/visualize.adoc, docs/examples.adoc, docs/ui.adoc, README.md, scripts/star.roc, sbom/examples.json]
---

Harbourline is the only new example this roadmap adds, and the maintainer has agreed to it. The user runs three refrigerated depots for thirteen weeks: they read orders, capacity, service and money from plots and tables, choose a response to each week's incident, and are judged on three targets at the quarter's end. It is a port of the Windows example of that name (`examples/business-dashboard` in roc-native-windows: 3,701 lines in `src/`, 725 in `logic/`, eight specs, a README and a roc-star suite). No example here draws a chart today; `Ui.surface` is used for the starter's visuals alone.

## Why a new example

A new example has to show that no existing one can carry its features without a contrived screen. The visualization work is some twenty issues: plans, 27 plot constructors, diagrams, charts on a canvas, a map, a plot paired with its table, exports and forms. Each needs quantities to compare, and none of the other eight apps has any: a to-do list, an address book, a clock, a file verifier, a release list, a fractal and a music player hold no numbers a person analyses. One chart bolted onto each would be eight fixtures.

One data app carries all of it, so the three apps that area proposed become one:

- `examples/ledger`, a personal finance tracker, was for charts on a canvas, a currency field and a form. Harbourline has a ledger already (`logic/Ledger.roc` and the `finance` spec on Windows). Its Finance screen takes the balance line the user brushes to zoom, spending by category as bars, the histogram of order values and a sparkline for each depot. Its "Propose an investment" form takes the currency amount, the date and the category.
- `examples/atlas`, a sales territory map, was for `GeoMap`. Harbourline's depots serve regions, so a Territories screen shades each region by service level, marks the depots, totals a lassoed group of regions, and switches classification. The table of regions beside it zooms the map to a row.
- The accessibility area's chart with named regions is any of its plots.

## What it carries

| Feature | From |
|---|---|
| The quarter's rules, under test before any screen exists | "Port the plot, comparison and scorecard planners" (ports `logic/` and `tests/star/correctness.roc`) |
| The weekly screens: each plot beside its table | "Show a Viz.Plan on a surface with Viz.view", "Pair a canvas with a data table, and copy or export it" |
| Flow and handoff diagrams | "Port Diagrams and add the roc-graph-layout package" |
| Finance: line, bars, histogram, sparklines; the investment form | "Port Charts on Canvas", "Add Canvas for layered, zoomable, pickable drawings in world coordinates", "Build Forms fields, masked input and wizards on AppKit controls" |
| Territories | "Port GeoMap on Canvas" |
| The response to a week's incident chosen from a radio group | "Add Ui.toggle_switch, Ui.radio_group and a mixed state for checkboxes" |
| Print… and Export as PDF… for the screen in view | "Print a mounted view and export it as PDF" |
| Export as PDF, PNG, SVG and CSV; a frozen report with its sources; Print Review… | "Export a drawing surface as a PNG or PDF file", "Port the Viz plan model, ChartCore and SVG export", "Port Radix, FixedPoint, Evidence, Reports, MarkIds and Geometry", "Print a document of several pages" |
| Long customer names shortened to fit; money and counts in the user's format | "Measure label widths in a worker job", "Port Format with its locale presets", "Report the user's number and currency conventions to Format" |
| Marks reached by the keyboard and read by VoiceOver | "Reach a surface's pickable marks from the keyboard and VoiceOver", "Describe a drawing surface and its regions to VoiceOver" |

Its job is layout: a week's plans are laid out in a job that asks the host for label widths, so the page never measures text. Printing is this app's, for every example.

It does not take live system readings, a database file the user opens, or a second window.

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does. The earlier of the two covers itself in its fixture, and both say so.

## Host work

None of its own.

## Modelling

Quint: none. The app adds no host state machine.

roc-star, over `logic/`, which holds `Harbourline` (the quarter: demand, capacity, incidents, the three targets) and `Ledger` (money):

- `examples/business-dashboard/tests/star/correctness.roc` is the Windows suite, ported. Its one target, `harbourline`, checks from arbitrary bytes that a comparison's reconciliation holds for any signs and row order, with missing and withheld values kept out of sight; that signed ratios round half-even at every scale; that a mark keeps its identity when its rows are shuffled, hash collisions included; that a projection agrees with integer arithmetic on narrow and overflowing domains; that a hierarchy and a flow diagram keep their shape and reject a cycle or contradictory pins; and that posted route totals and commitments agree with an independent ledger (`examples/business-dashboard/tests/star/correctness.roc:17-535` there, with eleven saved examples at `:521-531`). Added here: a region's class is the same under any order of the regions; a lasso's total is the sum of its regions.
- `examples/business-dashboard/tests/star/perf.roc`: advancing a quarter of 13 to 208 weeks, `max_growth: Linear`; classifying 250 to 8,000 regions, `NLogN`.

## Tests

The eight Windows specs, re-recorded: `weekly`, `drivers`, `service`, `finance`, `investment`, `handoffs`, `evidence`, `validation`. New: `territories`, `keyboard`, `demo.scm`. Screens the app never shows, such as a plot of each constructor with empty data, go to `tests/apps/viz`.

## Documentation

- `examples/business-dashboard/README.md`, short: what the quarter asks of the user, its picture, the two commands that run it, a link to the how-to. Windows' README is a long walkthrough; here that text is the manual's. Map geometry from Natural Earth is credited in `assets/CREDITS.md` and listed in `sbom/examples.json`.
- `docs/visualize.adoc`, the visualization chapter the pure-roc issues add, owns the how-tos, each written against this app: "Show a plot beside its table", "Export a report", "Shade a map". If that chapter does not exist yet, the first how-to creates it at its row in the chapter map.
- `docs/ui.adoc` (reference): the visualization sections link to those how-tos.
- `docs/examples.adoc` (reference): the app's row, with what it is for, its keys and a link to the how-to.
- `README.md`: the tile.
- Release notes: "A new example, Harbourline, shows plots, diagrams, charts, a map and exports in one app."

## Examples

This is the example, Harbourline (`examples/business-dashboard`). Its code teaches turning data into a plan and showing it beside its table, with comments on each screen that say which question the plot answers and why that plot was chosen. The work is split. This issue owns the shell and the data: the window and the move between screens, the week's advance and the incident's response, `logic/` and its suite, the tables, the icon and README, and the specs of those. Each visualization issue owns the chart code of its screen and writes it into the shell: "Show a Viz.Plan on a surface with Viz.view" the weekly plots, and the diagrams, charts, map, paired tables, exports, measured labels and form issues one screen or one command each. Until the first plot lands the app shows its tables alone.

## Open questions

- The map's size. The geometry's size as Roc source was not measured. If the Territories screen pushes the app's build time or size past what `tests/cost/` allows, the map stays in `bench/atlas` and this app goes without it.

## References

- roc-native-windows: `examples/business-dashboard/README.md`, `logic/Harbourline.roc`, `logic/Ledger.roc`, `tests/specs/`, `tests/star/correctness.roc`.
- Natural Earth, terms of use: https://www.naturalearthdata.com/about/terms-of-use/
