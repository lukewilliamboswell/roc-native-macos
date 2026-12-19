---
title: Check that unused visualization modules add nothing to an app
area: pure-roc
kind: tooling
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites", "Show a Viz.Plan on a surface with Viz.view"]
needs_roc_signals_release: no
touches: [scripts/viz_cost.roc, scripts/check_all.roc, Blueprint.roc, tests/cost, docs/contributing.adoc, docs/data.adoc, docs/conventions.adoc, .github/workflows, tests/star/cost]
---

A contributor can show that the starter app's executable is byte for byte the same size whether or not the platform ships charts, and an author can read what one chart or one diagram adds. The ports in this area copy about 32,400 lines of Roc from the Windows platform and add two packages, roc-time and roc-graph-layout, to a platform that today has seven modules and one package (`platform/main.roc:25-26`). Every app type-checks the platform it builds against, and every app pays for whatever the compiler can't prove unused. Windows guards this with an audit in CI (`scripts/check-viz-dce.py`, `docs/visualization-cost.adoc` there). Its manual gives the method and no numbers: there is no recorded size or time to carry over, so the cost on macOS is unknown until this issue measures it.

## Host work

None in Swift. A new script, `scripts/viz_cost.roc`, and a gate stage:

- It builds variants of one small app under `tests/cost/`, each through `macos.roc build` as an author would, which is `--opt=speed --specialize=no`: `base`, which imports only `Ui`; `unused`, which also imports `Viz`, `Plots`, `Diagrams`, `Canvas`, `Charts`, `GeoMap` and `Forms` and calls nothing from any of them; then `plan`, `diagram`, `chart`, `map` and `form`, which each show one thing. The script lands with `Viz.view` and the `plan` variant; each later port adds its import to `unused` and its own variant in the same change.
- It reads each executable's size and the size and hash of its `__TEXT,__text` section from the Mach-O load commands, in Roc, as the Windows audit reads the PE `.text` section. It calls no Xcode tool, so it gives the same answer on any Mac.
- It fails when `unused` differs from `base` in executable size or in text size. A hash difference alone is reported with the two builds kept under `build/cost/` for inspection, since an address shift can change bytes without adding any.
- Run as its own task, `blueprint run cost`, it also times `roc check` and two builds of `base` and `unused`: the `--opt=speed` build an author ships and the `--opt=dev` build `run` and `dev` make. Each is timed cold (`--no-cache`) and warm, three runs, and the medians are reported. The script takes no flag for this: the gate's stage compares sizes and the task does both. Timings never fail anything; machines differ too much.
- It writes `build/viz-cost.json`: for each variant its sizes, its delta from `base`, and the timings.

The gate gains a `cost` stage after `build` that runs the size comparison. CI uploads the JSON. The script runs on macOS only, like the rest of the gate (`docs/contributing.adoc:395-415`); it has no effect on what `macos.roc build` does on Linux or Windows.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: the script's own logic is the Mach-O reader. It gets a correctness target under `scripts/`' existing `expect` tests and one roc-star target, `tests/star/cost/correctness.roc`: for a generated list of load commands the reader finds the `__text` section's offset and size, and a truncated or malformed header gives an error that names the field, never a crash. Its performance needs no suite; a header is a few kilobytes.

The growth this issue watches is build cost against platform size, which roc-star does not measure. The script's JSON is the record: one row per release.

## Tests

- The `scripts` stage runs the reader's `expect`s against two small Mach-O fixtures, one arm64 and one x86_64, committed as bytes.
- The `cost` stage is its own test: it fails the gate when an unused import adds a byte.
- A deliberate regression, kept as a skipped variant `leaky`, references one planner from a top-level value; a contributor can run it to see the stage fail and read the report.

## Documentation

- `docs/conventions.adoc`, "The check gate" (reference): the `cost` stage in the gate's table.
- `docs/contributing.adoc`: a how-to, "Find what a visualization module costs": run the audit, read `build/viz-cost.json`, what to do when `unused` differs from `base` (look for a top-level value that calls into a module, or a string the compiler kept), and how to add a variant for a new module.
- `docs/data.adoc`, a new section "What a chart adds to an app" (reference): the size each of `plan`, `diagram`, `chart`, `map` and `form` adds and the cold and warm build times, copied from the audit's output. The section is revised when the audit's numbers change and carries no history.
- Release note: "The gate checks that visualization modules an app does not use add nothing to it."

## Examples

None. The variants under `tests/cost/` are fixtures by design: each exists to isolate one module's cost, and a screen like that belongs outside `examples/`. Their numbers tell an author of Harbourline (`examples/business-dashboard`) what its plots cost.

## Open questions

- Should build time have a budget that fails the gate? Recommendation: no budget yet. Record three releases of timings first; if the warm `roc check` of the starter grows by more than a few hundred milliseconds, split the modules into a second package apps opt into.
- Should the visualization modules be a separate package from the start, so an app that doesn't draw charts never type-checks them? Recommendation: decide from the first run's numbers. The decision already made is to port into the platform now; this issue is what says whether that stays affordable.

## References

- Windows: `docs/visualization-cost.adoc`, `scripts/check-viz-dce.py` (variants `base`, `pinned`, `unused`, `bar`, `tree`, `sheet`, `chart`, `diagram`, `preview`, `report`; the `--timings` flag), `docs/contributing.adoc` ("Check visualization correctness and growth").
- https://developer.apple.com/documentation/kernel/mach_header_64
