---
title: Check that unused visualization modules add nothing to an app
area: pure-roc
kind: tooling
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites", "Show a Viz.Plan on a surface with Viz.view"]
needs_roc_signals_release: no
touches: [scripts/viz_cost.roc, scripts/check_all.roc, Blueprint.roc, tests/cost, docs/checking.adoc, docs/data.adoc, docs/conventions.adoc, .github/workflows, tests/star/cost]
---

A contributor can show that the starter app's executable is byte-for-byte the same size whether or not the platform ships charts, and an author can read what one chart or one diagram adds. The ports in this area copy about 32,400 lines of Roc from `roc-native-windows` and add two packages, `roc-time` and `roc-graph-layout`, to a platform that today exposes seven modules and one package (`platform/main.roc`, `exposes` and `packages`). Every app type-checks the platform it builds against, and every app pays for whatever the compiler cannot prove unused. `roc-native-windows` guards this with an audit in CI (`roc-native-windows/scripts/check-viz-dce.py`, `roc-native-windows/docs/visualization-cost.adoc`). That manual gives the method without macOS numbers, so the exact cost on macOS is measured here.

## Host work

None in Swift. A new script, `scripts/viz_cost.roc` (with pure Mach-O parser/auditor helpers), and a `cost` gate stage:

### Build variants and symbol stripping

- Under `tests/cost/`, variants build through `macos.roc build` as an author ships (`--opt=speed --specialize=no`), relying on the compiler's dead-code elimination and symbol stripping rather than post-hoc binary patching:
  - `base`: imports only `Ui` (`Engine.program_store` minimal app).
  - `unused`: imports `Ui`, `Viz`, `ChartCore`, `Plots`, `ComparisonPlots`, `Scorecards`, `Diagrams`, `Canvas`, `Charts`, `GeoMap`, and `Forms` without calling any symbol or referencing any top-level eager value from them.
  - `leaky` (skipped negative check, invoked explicitly to test regression detection): references one `Plots` planner from a top-level value.
  - Feature variants `plan`, `diagram`, `chart`, `map`, and `form`: each renders one element from its module. `scripts/viz_cost.roc` lands with `Viz.view` and `plan`; each later port adds its import to `unused` and its own variant in the same change.

### Mach-O parser and zero-dependency assertion

`scripts/viz_cost.roc` defines pure functions to parse `mach_header_64` and `LC_SEGMENT_64` load commands in Roc, reading total executable bytes plus the offset, size, and SHA-256 hash of `__TEXT,__text` (supporting both `arm64` and `x86_64` 64-bit little-endian Mach-O headers without calling Xcode or SDK binaries).

To guarantee zero dead-code cost, the `cost` gate stage **fails** if `unused` differs from `base` by `> 0` bytes in either total executable size or `__TEXT,__text` size. If byte sizes match and only the SHA-256 hash differs (for example, from address alignment shifts), the stage prints a diagnostic and keeps both binaries under `build/cost/` for inspection.

### Compile-time measurement (`blueprint run cost`)

- Run as `blueprint run cost`, the script also measures `roc check`, `--opt=speed --specialize=no`, and `--opt=dev` builds for `base` and `unused`, both cold (`--no-cache`) and warm, taking the median of 3 runs for each cell.
- It writes `build/viz-cost.json`: for every variant, total bytes, `__TEXT,__text` bytes, deltas from `base`, SHA-256 digests, and the median cold/warm compile times.
- The `cost` stage builds `base` and `unused` alone, both keyed on their inputs, so a run that changed neither the platform nor the two apps builds nothing. A smoke run does not build them and lists the stage as not run. The feature variants, `leaky` and the timings belong to `blueprint run cost`.
- The `cost` stage runs after `build` in `scripts/check_all.roc` (`docs/conventions.adoc`, "The check gate") on macOS only; the Deep workflow runs it. `macos.roc build` on Linux and Windows is unaffected.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: the script's own logic is the Mach-O header/load-command parser. It gets `expect`s under `scripts/` and `tests/star/cost/correctness.roc`: for any generated list of `LC_SEGMENT_64` load commands, the reader locates `__TEXT,__text` offset and size, and truncated, non-64-bit, invalid-magic, or missing-`__text` inputs return typed errors (`[TruncatedHeader, InvalidMagic(U32), TruncatedLoadCommand, MissingTextSection]`) without crashing. `tests/star/cost/perf.roc` checks `Bench.workload` with `max_growth: Linear` over 8 to 512 load commands so scanning never degrades on large binaries.

## Tests

- `scripts` stage runs the Mach-O parser's `expect`s (with `##` doc comments) against two small committed Mach-O fixtures (`arm64` and `x86_64` header bytes) plus negative tests for truncated/corrupt headers.
- The `cost` gate stage asserts `unused` vs `base` has `0`-byte executable delta and `0`-byte `__TEXT,__text` delta.
- `blueprint run cost -- leaky` verifies the `cost` stage fails with a clear one-sentence diagnostic naming the byte delta.

## Documentation

- `docs/conventions.adoc`, "The check gate" (reference): add the `cost` stage row in the gate table.
- `docs/checking.adoc`, "Find what a visualization module costs" (how-to): run `blueprint run cost`, read `build/viz-cost.json`, diagnose a non-zero `unused` delta (top-level eager value or kept string literal), and add a variant for a new module.
- `docs/data.adoc`, a new section "What a chart adds to an app" (reference): exact executable and `__TEXT,__text` deltas for `plan`, `diagram`, `chart`, `map`, and `form`, plus median cold and warm build times from `build/viz-cost.json`.
- Release note: "The gate checks that visualization modules an app does not use add nothing to it."

## Examples

None. The variants under `tests/cost/` are fixtures isolating single modules' binary and compile costs. Their numbers guide Harbourline (`examples/business-dashboard`) on whether its Territories map stays within build-time limits.

## Decisions

- **Enforce a strict `0`-byte `unused` vs `base` gate check; keep compile-time budgets advisory in `build/viz-cost.json`**: Fail CI immediately if any unused import adds a single byte of executable or `__TEXT,__text` code, while recording median cold/warm `roc check` and build times without flaking CI on runner CPU variance.
- **Keep visualization and form modules inside `platform/` unless warm `roc check` regresses past 500 ms**: Port into `platform/` first and extract a separate package only if three consecutive releases show warm `roc check` on `unused` exceeding `base` by more than 500 ms.

## Performance

- **What can grow:** This change runs no code in an app, so there is nothing to record. What grows is the gate's time, with the number of variants built.
- **Record:** No spec, bench or capture. The pull request states what the `cost` stage adds to a full run and to a smoke run, and that a smoke run lists it as not run.
- **Expected cost:** Two builds at `--opt=speed` in a full run and none in a smoke run. The feature variants and the three-run timings are a report, and stay in `blueprint run cost`. A rerun with unchanged inputs should build nothing. `tests/star/cost/perf.roc` checks the parser `Linear`.
- **Look for:** Every variant built at `--opt=speed` in a smoke run. A build that bypasses reuse of unchanged results. Timings compared or kept in the repository.
- **Queries:** None. The times each run prints answer it.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `scripts/viz_cost.roc` parses 64-bit `arm64` and `x86_64` Mach-O load commands in pure Roc (zero Xcode/SDK binaries), measures total bytes and `__TEXT,__text` bytes/SHA-256 across `--opt=speed --specialize=no` builds (`base`, `unused`, `plan`, `diagram`, `chart`, `map`, `form`), and writes `build/viz-cost.json`.
- [ ] `scripts/check_all.roc` runs the `cost` gate stage after `build`, failing if `unused` adds `> 0` bytes to either total executable size or `__TEXT,__text` size, and `leaky` demonstrates failure cleanly when invoked.
- [ ] `blueprint run cost` records 3-run median cold (`--no-cache`) and warm timings for `roc check`, `--opt=speed --specialize=no`, and `--opt=dev` on `base` and `unused`.
- [ ] `tests/star/cost/{correctness,perf}.roc` and `scripts` `expect`s (with `##` doc comments) pass for valid `arm64`/`x86_64` headers, malformed/truncated headers, and `max_growth: Linear` load-command scanning.
- [ ] `docs/conventions.adoc`, `docs/checking.adoc`, and `docs/data.adoc` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows`: `docs/visualization-cost.adoc`, `scripts/check-viz-dce.py` (variants `base`, `pinned`, `unused`, `bar`, `tree`, `sheet`, `chart`, `diagram`, `preview`, `report`; `--timings`), `docs/contributing.adoc` ("Check visualization correctness and growth").
- https://developer.apple.com/documentation/kernel/mach_header_64
