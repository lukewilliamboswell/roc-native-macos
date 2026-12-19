---
title: Port Radix, FixedPoint, Evidence, Reports, MarkIds and Geometry
area: pure-roc
kind: feature
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Radix.roc, platform/FixedPoint.roc, platform/Evidence.roc, platform/Reports.roc, platform/MarkIds.roc, platform/Geometry.roc, platform/main.roc, platform/test.roc, tests/star/data, docs/data.adoc (new), docs/index.adoc, docs/controls.adoc, examples/business-dashboard]
---

An app can do exact decimal arithmetic, sort a million rows by a key, give every mark of a drawing a stable id, and freeze a table with its sources into a report snapshot. Today the platform exposes seven modules and none of them is a data module (`platform/main.roc:25`). The six named in the title are copies of the Windows platform's modules, 2,872 lines there, and sharing them between the two platforms is later work. They import nothing from a host and compile against either engine, so they land before any other port in this area.

Windows has a seventh, `Csv`, 26 lines that quote one field. It is not copied: an app writes CSV with roc-parser's `CSV.encode` ("Name packages in the platform and document how an app uses one").

## Proposed API

The modules keep their Windows names and signatures. This is the public surface that matters to an author:

```roc
Radix.order : List(a), (a -> U64) -> List(a)        # stable, by an unsigned key
Radix.float : F64 -> U64                             # a key that orders floats

FixedPoint.Decimal                                   # I128 unscaled value and a scale
FixedPoint.Decimal.add : Decimal, Decimal -> Try(Decimal, [Overflow])
FixedPoint.Decimal.div : Decimal, Decimal, U8, RoundingMode -> Try(Decimal, [DivisionByZero, Overflow, ScaleOutOfRange])

Evidence.evaluate : List(Measure) -> Try(List(Observation), Error)
Reports.freeze : FreezeProps -> Try(Snapshot, Error)
Reports.table : Snapshot -> { header : List(Str), rows : List(List(Str)) }

MarkIds.assign : List(a), { bucket : a -> U32, same : (a, a -> Bool), identity : a -> Str } -> List(U32)

Geometry.build : List(Feature) -> Try(Geometry, GeometryError)
Geometry.from_svg : List(SvgFeature) -> Try(Geometry, GeometryError)
Geometry.viewport_for_bounds : ViewportBoundsProps -> Viewport
```

```roc
total = FixedPoint.Decimal.add(net, tax)?

sheet = Reports.table(snapshot)
records = [sheet.header].concat(sheet.rows).map(|row| row.map(Str.to_utf8))
bytes = CSV.encode(CSV.{ records }, {})?
```

Three things differ from Windows.

- `Reports.table` takes the place of `Reports.csv` (`platform/Reports.roc:347-361` there). It answers the cells the Windows function joined: the key and label columns, each heading with its unit, amounts as canonical decimals. `Reports` still decides what a cell says, including the apostrophe it puts before text a spreadsheet would run as a formula (`platform/Reports.roc:446-452` there). Quoting, delimiters and line endings are roc-parser's. `Reports` imports no package.
- `Geometry`'s doc comments name DIPs and the `canvas-*` attributes of the Windows scene; here they say points and name `Canvas`.
- `Geometry.to_bytes` stays, because `from_bytes` reads files an app ships, but nothing in this platform sends those bytes to the host.

## Host work

None. The modules are added to `exposes` in `platform/main.roc`, and `scripts/bundle.roc:82-85` already stages every tracked `platform/*.roc`, so the platform bundle carries them without a change to the bundler.

## Modelling

Quint: this issue adds no host state, so it adds no model.

roc-star: a new family `tests/star/data/`, following the Windows layout.

`correctness.roc` holds these properties over generated inputs:

- `Radix.order` returns a permutation of its input, sorted by key, with equal keys in their input order. Windows checks the same in `tests/star/plots/correctness.roc:515-516` ("Check order, identity and stability independently of the byte passes"); that check moves here.
- `Radix.float` is monotonic: `a < b` implies `float(a) < float(b)` for finite values, with -0 and 0 equal.
- `Decimal.add` then `Decimal.sub` of the same value is the identity whenever neither overflows, and `compare` agrees with comparing the rescaled integers.
- `Decimal.to_canonical_str` round-trips through `from_parts` for every scale from 0 to the maximum.
- `Reports.freeze` is deterministic. `Reports.table` of a snapshot has one row per frozen row, every row as long as the header, and no text cell that starts with `=`, `+`, `-` or `@` after leading space is trimmed.
- `MarkIds.assign` gives two marks the same id only when `same` says so, and the ids do not change when unrelated marks are added.
- `Geometry.from_bytes(Geometry.to_bytes(g))` equals `g`, every vertex lies inside `g.bounds`, and `viewport_for_bounds` returns a zoom inside `[min_zoom, max_zoom]`.

`perf.roc` declares `Bench.workload`s with these limits: `Radix.order` `Linear` in rows (64 to 65,536), `Reports.table` `Linear` in rows, `Geometry.build` `Linear` in vertices, `Geometry.from_svg` `Linear` in path bytes, and `MarkIds.assign` `Linear` in marks.

## Tests

The modules' own `expect`s come with them (2 in Radix, 2 in FixedPoint, 1 in MarkIds, 3 in Evidence, 16 in Reports, 25 in Geometry), and `roc test platform/main.roc` in the gate's `test` stage runs them (`scripts/check_all.roc:241`). The `Reports` `expect`s that compare CSV text (`platform/Reports.roc:490`, `:603` there) compare the table's cells. No spec is needed: nothing here reaches the host.

## Documentation

- `docs/data.adoc`, a new chapter (reference), "The data, chart and form modules", listed in `docs/index.adoc` at its row in the chapter map. This issue writes its first sections, one a module: what it is for, its limits (`Decimal`'s scale range, `Geometry`'s vertex bounds, what `Reports` guards a text cell against) and each error tag.
- The how-to "Export a table as CSV" in `docs/controls.adoc` belongs to "Name packages in the platform and document how an app uses one". This issue adds the frozen report to it: `Reports.table`, then `CSV.encode`.
- Release note: "New pure modules: `Radix`, `FixedPoint`, `Evidence`, `Reports`, `MarkIds`, `Geometry`."

## Examples

Harbourline (`examples/business-dashboard`) freezes the quarter under review into a report with its sources through `Evidence` and `Reports`, and its Export menu writes that report as CSV through `Reports.table` and roc-parser. Its `logic/` package keeps money as `FixedPoint.Decimal` from the fixture file to the screen. Harbourline arrives with "Add Harbourline, the one example that reads data from plots, maps and tables"; until then the modules are covered by their `expect`s and the suite.

`Radix`, `MarkIds` and `Geometry` are used by the chart modules and need no example of their own.

## Open questions

- Should `Geometry` wait for `Canvas`, its main user? Recommendation: no. It imports nothing, `Viz` and the planners use its `WorldRect` and `Viewport`, and its 25 `expect`s are worth having in the gate early.
- Should `Reports` expose its formula guard for other tables an app writes? Recommendation: no. A guard for any CSV belongs in roc-parser's writer, which has none today (`roc-parser/package/CSV.roc:380-392`).

## References

- Windows: `platform/Radix.roc`, `platform/FixedPoint.roc`, `platform/Csv.roc`, `platform/Evidence.roc`, `platform/Reports.roc`, `platform/MarkIds.roc`, `platform/Geometry.roc`; `docs/visual-reviews.adoc` ("Freeze a report"); `tests/star/plots/correctness.roc`.
- roc-parser 8.0.0: `package/CSV.roc:380-456`.
- roc-star: `platform/Bench.roc` (`max_growth`), `platform/Fuzz.roc`.
