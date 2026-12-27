---
title: Port Radix, Evidence, Reports, MarkIds and Geometry
area: pure-roc
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Radix.roc, platform/Evidence.roc, platform/Reports.roc, platform/MarkIds.roc, platform/Geometry.roc, platform/main.roc, platform/test.roc, tests/star/data, docs/data.adoc, docs/index.adoc, docs/controls.adoc, docs/search-config.tsv, examples/business-dashboard]
---

An app can sort a million rows by a key, give every mark of a drawing a stable id, round exact `Dec` amounts, and freeze a table with its sources into a report snapshot. Today the platform exposes seven modules and none of them is a data module (`platform/main.roc:25`). The five named in the title are ported from `roc-native-windows`'s modules; sharing them across both platforms is deferred work. They import nothing from a host and compile against either engine, so they land before any other port in this area.

Windows has another data module, `Csv` (26 lines that quote one field). It is not copied: an app writes CSV with roc-parser's `CSV.encode` ("Name packages in the platform and document how an app uses one"). Exact decimals use Roc's builtin `Dec` directly (see Decisions).

## Proposed API

The modules keep their Windows names and core signatures, tightened to match the style guide (opaque `::` validated types, `is_same` predicate naming, derived `is_eq : _`, named record arguments, and explicit error tag unions):

```roc
Radix.order : List(a), (a -> U64) -> List(a)        # stable, by an unsigned key
Radix.float : F64 -> U64                             # order-preserving key (-0 == 0, -Inf < finite < +Inf < NaN)

Evidence.Error : [EmptyEvidence, DuplicateKey(Str), InvalidMeasurement(Str)]
Evidence.evaluate : List(Measure) -> Try(List(Observation), Evidence.Error)

Reports.RoundingMode : [HalfEven, HalfUp, Down, Up, Truncate]
Reports.round_dec : { value : Dec, scale : U8, mode : Reports.RoundingMode } -> Try(Dec, [ScaleOutOfRange, Overflow])
Reports.Error : [EmptySnapshot, DuplicateKey(Str), MismatchedColumns]
Reports.Snapshot :: { ... }.{
	iter : Snapshot -> Iter(List(Str))
	to_inspect : Snapshot -> Str
	is_eq : _
}
Reports.freeze : FreezeProps -> Try(Reports.Snapshot, Reports.Error)
Reports.table : Reports.Snapshot -> { header : List(Str), rows : List(List(Str)) }

MarkIds.assign : List(a), { bucket : a -> U32, is_same : (a, a -> Bool), identity : a -> Str } -> List(U32)

Geometry.Error : [EmptyFeatures, NonFiniteCoordinate, InvalidSvgPath(Str), CorruptBytes, TooManyVertices({ limit : U64 })]
Geometry :: { ... }.{
	build : List(Feature) -> Try(Geometry, Geometry.Error)
	from_svg : List(SvgFeature) -> Try(Geometry, Geometry.Error)
	from_bytes : List(U8) -> Try(Geometry, Geometry.Error)
	to_bytes : Geometry -> List(U8)
	viewport_for_bounds : ViewportBoundsProps -> Viewport
	iter : Geometry -> Iter(Feature)
	to_inspect : Geometry -> Str
	is_eq : _
}
```

```roc
total = Reports.round_dec({ value: net + tax, scale: 2, mode: HalfEven })?

sheet = Reports.table(snapshot)
records = [sheet.header].concat(sheet.rows).map(|row| row.map(Str.to_utf8))
bytes = CSV.encode(CSV.{ records }, {})?
```

Four things differ from Windows:

- `Reports` uses Roc's builtin `Dec` (128-bit fixed-point decimal, 18 fractional places) for exact amounts and exposes `Reports.RoundingMode` and `Reports.round_dec` for explicit scale rounding (`0..=18`). `Reports.table` takes the place of `Reports.csv` (`roc-native-windows/platform/Reports.roc:347-361`). It answers the cells the Windows function joined: the key and label columns, each heading with its unit, amounts formatted from `Dec`. `Reports` still decides what a cell says, including the leading `'` it places before text starting with `=`, `+`, `-`, `@`, `\t`, or `\r` after trimming leading whitespace so a spreadsheet does not run it as a formula (`roc-native-windows/platform/Reports.roc:446-452`). Quoting, delimiters and line endings belong to roc-parser. `Reports` imports no package.
- `Reports.Snapshot` and `Geometry` are opaque `::` types with constructors at the door so callers cannot build inconsistent snapshots or non-finite geometry; `Reports.round_dec` takes a named record `{ value, scale, mode }` instead of three positional arguments.
- `MarkIds.assign` renames `same` to `is_same` (`is_*` predicate naming) and uses bucketed hash lookup (`O(N)` expected, avoiding quadratic pairwise scans).
- `Geometry`'s doc comments name points and `Canvas` in place of DIPs and Windows' `canvas-*` attributes. `Geometry.to_bytes` / `from_bytes` stay because `from_bytes` reads files an app ships; nothing sends those bytes to the host.

## Boundary and overflow rules

- `Radix.float`: maps `-0.0` and `+0.0` to the same key (`0x8000_0000_0000_0000`), finite values strictly monotonically (`-Inf < finite < +Inf`), and all `NaN` bit patterns deterministically to keys above `+Inf` so `Radix.order` stays a total order on `F64` without crashing on `NaN` or `Inf`.
- `Reports.round_dec`: `scale` must be `<= 18` (`Err(ScaleOutOfRange)` otherwise, matching `Dec`'s 18 fractional places); rounding checks `I128` bounds before applying a carry so values near `Dec` extremes return `Err(Overflow)` cleanly instead of trapping. All five `RoundingMode`s (`HalfEven`, `HalfUp`, `Down`, `Up`, `Truncate`) handle negative values according to their mathematical definitions (`Down` toward `-Inf`, `Up` toward `+Inf`, `Truncate` toward `0`, `HalfEven` ties to an even last digit, `HalfUp` ties away from `0`).
- `Reports.Snapshot.iter` and `Geometry.iter` build lazy iterators via `Iter.custom` with `Ok(exact_count)` so `.collect()` pre-allocates once and chained `.iter()` transforms fuse without intermediate lists. `to_inspect` on `Reports.Snapshot` and `Geometry` returns concise human-readable summaries for `inspect`/`dbg`.
- `Geometry`: rejects empty feature lists (`EmptyFeatures`), `NaN`/`Inf` coordinates (`NonFiniteCoordinate`), malformed SVG path commands (`InvalidSvgPath`), vertex counts above `1_000_000` (`TooManyVertices`), and truncated/wrong-magic `from_bytes` inputs (`CorruptBytes`). `viewport_for_bounds` handles degenerate zero-width/zero-height bounds cleanly and clamps zoom to `[min_zoom, max_zoom]`.

## Host work

None. The modules are added to `exposes` in `platform/main.roc` (and `platform/test.roc`), and `scripts/bundle.roc` already stages every tracked `platform/*.roc`, so the platform bundle carries them without a change to the bundler.

A call here costs what it is given, so `docs/data.adoc` says for each one whether it belongs in a job, and its example is a `Worker.task`. `MarkIds` and the view arithmetic of `Geometry` are for the page. `Radix`, `Geometry.build` and `from_bytes`, `Reports` and `Evidence` are for jobs.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: a new family `tests/star/data/`, following the Windows layout.

`correctness.roc` holds these properties over generated inputs:

- `Radix.order` returns a permutation of its input, sorted by key, with equal keys in their input order. Windows checks the same in `roc-native-windows/tests/star/plots/correctness.roc:515-516` ("Check order, identity and stability independently of the byte passes"); that check moves here.
- `Radix.float` is monotonic: `a < b` implies `float(a) < float(b)` for finite values, `-0.0` and `+0.0` map identically, `-Inf < finite < +Inf`, and `NaN` maps above `+Inf` without crashing.
- `Reports.round_dec` returns `Err(ScaleOutOfRange)` for `scale > 18`, returns `Err(Overflow)` without crashing on extreme `Dec` values whose carry exceeds `Dec` range, is idempotent at the same scale, obeys `Down <= x <= Up` for every `x`, and matches an exact rational oracle in the suite across all five `RoundingMode`s (`HalfEven`, `HalfUp`, `Down`, `Up`, `Truncate`) including midpoint ties and negative inputs.
- `Reports.freeze` is deterministic. `Reports.table` of a snapshot has one row per frozen row, `snapshot.iter().collect() == Reports.table(snapshot).rows` (with exact size hint `Ok(row_count)`), every row is as long as the header, and no text cell starts with `=`, `+`, `-`, `@`, `\t`, or `\r` after leading space is trimmed.
- `MarkIds.assign` gives two marks the same id iff `is_same` holds inside their bucket, and unrelated marks do not change ids.
- `Geometry.from_bytes(Geometry.to_bytes(g))` equals `g` (`is_eq`), `g.iter().collect()` matches the features passed to `Geometry.build` (with exact size hint `Ok(feature_count)`), arbitrary/corrupt byte lists to `from_bytes` return `Ok` or `Err(CorruptBytes)` without crashing, `NaN`/`Inf` coordinates return `Err(NonFiniteCoordinate)`, every vertex lies inside `g.bounds`, `viewport_for_bounds` returns a finite zoom inside `[min_zoom, max_zoom]`, and `to_inspect` on `Reports.Snapshot` and `Geometry` formats non-empty summaries without crashing.

`perf.roc` declares `Bench.workload`s with these limits over 64 to 65,536 items: `Radix.order` `Linear` in rows, `Reports.table` `Linear` in rows, `Geometry.build` `Linear` in vertices, `Geometry.from_svg` `Linear` in path bytes, and `MarkIds.assign` `Linear` in marks.

## Tests

The modules' own `expect`s with `##` doc comments come with them (Radix, MarkIds, Evidence, Reports including `round_dec` midpoint ties, overflow, and out-of-range scales, and Geometry including negative tests for `NaN`, invalid SVG, and corrupt bytes), and `roc test platform/main.roc` in the gate's `test` stage runs them (`scripts/check_all.roc`). The `Reports` `expect`s that compare CSV text (`roc-native-windows/platform/Reports.roc:490`, `:603`) compare the table's cells. No spec is needed: nothing here reaches the host.

## Documentation

- `docs/data.adoc`, a new chapter (reference), "The data, chart and form modules", created and added to `docs/index.adoc` via `blueprint run check -- manual --update` per `docs/conventions.adoc`. This issue writes its first sections, one a module: purpose, limits (`Reports.round_dec`'s scale range `0..=18` and overflow, `Radix.float` total order, `Geometry`'s vertex bounds, `Reports`'s formula-injection guard) and each error tag.
- The how-to "Export a table as CSV" in `docs/controls.adoc` belongs to "Name packages in the platform and document how an app uses one". This issue adds the frozen report to it: `Reports.table`, then `CSV.encode`.
- `docs/search-config.tsv`: add `term` rows for `Radix`, `Evidence`, `Reports`, `MarkIds`, and `Geometry`.
- Release note: "New pure modules: `Radix`, `Evidence`, `Reports`, `MarkIds`, `Geometry`."

## Examples

Harbourline (`examples/business-dashboard`) freezes the quarter under review into a report with its sources through `Evidence` and `Reports`, and its Export menu writes that report as CSV through `Reports.table` and roc-parser. Its `src/` adapts exact integer cents from `logic/` into builtin `Dec` amounts for `Reports` and `Forms`. Harbourline arrives with "Add Harbourline, the one example that reads data from plots, maps and tables"; until then the modules are covered by their `expect`s and the suite.

`Radix`, `MarkIds` and `Geometry` are used by the chart modules and need no example of their own.

## Decisions

- Do not port `roc-native-windows/platform/FixedPoint.roc`; use Roc's builtin `Dec` with `Reports.RoundingMode` and `Reports.round_dec` instead. Roc's builtin `Dec` is already a 128-bit fixed-point decimal (18 fractional places) with native literals, arithmetic and comparison operators, `is_eq`, `to_hash`, `to_inspect`, and `encoder_for`/`parser_for`. Avoiding a second `{ unscaled, scale }` decimal type removes duplication and eliminates the scale-mismatch equality and hashing footgun (`1.00 != 1.0`).
- Expose `Geometry` immediately alongside the other data modules rather than holding it for `Canvas`, because it has zero host dependencies, `Viz` and plot planners use `WorldRect` and `Viewport`, and its 25 `expect`s run in the gate early.
- Keep formula-injection escaping (`=`, `+`, `-`, `@`, `\t`, `\r` prefixed with `'`) inside `Reports.table` for frozen reports while leaving general CSV escaping in `roc-parser` (`roc-parser/package/CSV.roc:380-392`).

## Performance

- **What can grow:** Rows sorted, rows frozen into a report, vertices, SVG path bytes, `Geometry` bytes and marks given ids. No cost may depend on the pairs of marks or rows, and reading one feature must not rebuild the whole `Geometry`.
- **Record:** The suite `tests/star/data/perf.roc`, `Linear` from 64 to 65,536 items, with a workload for `to_bytes` and `from_bytes` and one for `Reports.freeze`. The capture is of the first app that calls these modules (Harbourline); until then there is no app to record.
- **Expected cost:** `Radix.order` allocates a fixed number of buffers per pass, not one per element. A `.collect()` of `Snapshot.iter` or `Geometry.iter` allocates its list once. In an app these run once when their input changes and never on a hover or a selection. Sorts, `Geometry.build`, `from_bytes` and `Reports.freeze` run in a worker job in every example and how-to, because their input is the user's data. The page receives the ids of the rows in sight, a drawing or a file.
- **Look for:** A key function or an `identity` string built again on every radix pass. `List` copies in `Reports.freeze` and `Geometry.build` because a list is still shared when it is appended to. A top-level `Geometry` with an open type, which is built again at every reference (`UPSTREAM_COMPILER_BUGS.md`).
- **Queries:** The suite judges growth. In the app capture, `allocations` and `turns` for the handler that freezes or exports, and `workers` if it runs in a job.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/{Radix,Evidence,Reports,MarkIds,Geometry}.roc` are exposed by `platform/main.roc` and `platform/test.roc`, using builtin `Dec` with `Reports.RoundingMode` and `Reports.round_dec`, opaque `::` validated types (`Reports.Snapshot` and `Geometry` with `iter` using `Iter.custom` + `Ok(exact_count)` and `to_inspect`), derived `is_eq : _`, `is_same` predicate naming, and explicit error tag unions.
- [ ] All modules handle boundary inputs cleanly without crashing: `Radix.float` total-orders `-0.0/+0.0`, `±Inf`, and `NaN`; `Reports.round_dec` enforces `scale <= 18` and `Overflow` across all five `RoundingMode`s; `Reports.table` neutralizes formula prefixes; `Geometry` rejects non-finite coordinates, corrupt bytes, and >1,000,000 vertices; `MarkIds.assign` runs in O(N) expected time.
- [ ] Module `expect`s (with `##` doc comments) and `tests/star/data/{correctness,perf}.roc` (`max_growth: Linear` over 64..65,536 for `Radix.order`, `Reports.table`, `Geometry.build`, `Geometry.from_svg`, and `MarkIds.assign`) pass.
- [ ] `docs/data.adoc` (created and included via `manual --update`), `docs/controls.adoc`, `docs/search-config.tsv`, and release notes are updated, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows: `platform/Radix.roc`, `platform/Evidence.roc`, `platform/Reports.roc`, `platform/MarkIds.roc`, `platform/Geometry.roc` (`platform/FixedPoint.roc` and `platform/Csv.roc` intentionally not ported); `docs/visual-reviews.adoc` ("Freeze a report"); `tests/star/plots/correctness.roc`.
- roc-parser 8.0.0: `package/CSV.roc:380-456`.
- roc-star: `platform/Bench.roc` (`max_growth`), `platform/Fuzz.roc`.
