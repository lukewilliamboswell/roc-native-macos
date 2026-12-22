---
title: Measure label widths in a worker job
area: pure-roc
kind: feature
size: S
depends_on: ["Draw text on a drawing surface", "Port the Viz plan model, ChartCore and SVG export"]
needs_roc_signals_release: no
touches: [platform/Hosted.roc, platform/Text.roc, platform/main.roc, platform/test.roc, glue/SwiftGlue.roc, host/roc_swift_abi.h, host/RocGlue.swift, host/workers/Workers.swift, host/workers/TextMeasure.swift, host/interfaces.json, docs/services.adoc, docs/architecture-services.adoc, docs/architecture-build.adoc, docs/visualize.adoc, docs/search-config.tsv, tests/star/ui, tests/apps/workers, examples/business-dashboard]
---

A job that lays out a chart can ask how wide each label will be drawn and fit, shorten or drop labels with the real numbers. Without this a planner estimates: `roc-native-windows` `Viz.measure` sums a fixed advance per byte (`roc-native-windows/platform/Viz.roc:180-181`), which is wrong for non-Latin scripts and proportional fonts. Today the macOS host measures no text anywhere, and its hosted functions are the seven file and builder calls (`platform/Hosted.roc`, `platform/main.roc`). `roc-native-windows` has `System.measure_labels!` for a worker (`roc-native-windows/platform/System.roc:19`).

## Packages

roc-font measures text in pure Roc from a font's bytes and ships three families of its own. It does not replace this call. A label on screen is drawn in the system font, whose bytes are the system's and not the app's, so only the host can say how wide it will be.

## Proposed API

```roc
Text := [].{
	## One label to measure: its text and its size in points, in the
	## system font at regular weight, as a scene's `Text` mark draws it.
	Label : { text : Str, size : F64 }

	## `WrongContext`: called outside a job (page or `prepare!`).
	## `TooMany`: more than 4,096 labels, or more than 1 MiB of text, in one call.
	## `InvalidSize`: `size` is not finite, `<= 0`, or `> 10_000`.
	MeasureError : [WrongContext, TooMany, InvalidSize]

	## In a job: the width in points of each label, in the order given.
	measure_labels! : List(Label) => Try(List(F64), MeasureError)
}
```

```roc
widths = Text.measure_labels!(Viz.requests(plan))?
fitted = Viz.layout_with(plan, widths)
```

The shape matches `roc-native-windows` `System.measure_labels!`, with its limits (`4,096` labels and `1 MiB` total UTF-8 bytes). It lives in `Text` (`platform/Text.roc`) so pure visualization modules do not depend on `System`, and `InvalidBatch` is split into `TooMany` and `InvalidSize` so callers see which bound failed.

## Host work

One hosted function, `roc_task_measure_labels`, is bound in `platform/main.roc` and declared in `platform/Hosted.roc`. `Text.roc` calls it after checking `labels.len() <= 4_096`, `total_bytes <= 1_048_576`, and `size` bounds (`Num.is_finite(size) && size > 0 && size <= 10_000`), and normalizing `\r`/`\n`/`\t`/C0 control bytes to `' '` (matching `Text` marks' single-line rule) in one O(N) pass before crossing into Swift. Calling `Text.measure_labels!([])` inside a job returns `Ok([])` cleanly; calling on the page or inside `prepare!` returns `Err(WrongContext)` (`254`). The glue is regenerated with `blueprint run build -- glue`, never edited.

The function runs synchronously on the worker's executor inside the job's guarded call (`host/workers/Workers.swift`, `docs/architecture-services.adoc`, "Workers"). Called on the page's instance or inside `prepare!` it answers `WrongContext`.

`host/workers/TextMeasure.swift` measures with Core Text. Apple documents Core Text as safe to call concurrently from several threads when they share no mutable object, whereas AppKit string sizing has no thread-safety guarantee off the main thread. For each label, `TextMeasure` creates the system UI font at that size with `CTFontCreateUIFontForLanguage`, builds a line with `CTLineCreateWithAttributedString` (`NSAttributedString` / `CFAttributedString`), and reads `CTLineGetTypographicBounds` (returning `0.0` for empty `text == ""`). `CTFont` objects are cached per size strictly inside the single call (no cross-thread shared mutable cache). The result list is allocated through the job's Roc allocator, so worker `memory_limit` accounting applies (`docs/architecture-services.adoc`, "Workers").

Core Text (`/System/Library/Frameworks/CoreText.framework/CoreText`) is a new library in `host/interfaces.json`, with `CTFontCreateUIFontForLanguage`, `CTLineCreateWithAttributedString`, `CTLineGetTypographicBounds`, and `kCTFontAttributeName` each citing Apple's developer.apple.com documentation page as evidence per `host/PROVENANCE.md` (zero Apple SDK `.tbd` or headers).

In a spec (`Settings.current.driven`), the function answers `0.6 * size * Double(text.unicodeScalars.count)` points for each label (counting Unicode scalars rather than UTF-8 bytes so multi-byte UTF-8 stays deterministic across platforms and font sets).

## Modelling

Quint: this issue adds no state machine. The call is synchronous on the calling worker's thread and shares nothing with the page or another worker.

roc-star: `tests/star/ui/correctness.roc` adds a correctness target for `Text.roc`'s pure pre-flight check: batches at `4,096` labels / `1 MiB` pass, one label or one byte over returns `TooMany`, non-finite/`<= 0`/`> 10_000` `size` returns `InvalidSize`, and empty `[]` passes without calling the host. `tests/star/ui/perf.roc` adds a `Bench.workload` checking `Text.roc`'s validation and normalization over `64` to `4,096` labels with `max_growth: Linear`. `Viz.layout_with` is checked in `tests/star/viz`.

## Tests

- `expect`s with `##` doc comments beside `Text.roc` cover empty `[]`, `TooMany` (4,097 labels and 1,048,577 bytes), `InvalidSize` (`0`, `-1`, `NaN`, `Inf`, `10_001`), and newline normalization.
- `tests/apps/workers` measures three labels (including non-ASCII UTF-8 and empty `""`) and the page shows the widths; the spec expects the simulated scalar-count values.
- A batch of 4,097 labels expects `TooMany`.
- A page that calls `measure_labels!` outside a job expects `WrongContext`.
- `host/tests/TextMeasureTests.swift` runs on a Mac in `blueprint run check -- host-tests` across Latin, CJK, and emoji strings, concurrent calls from 8 threads (TSan clean), and checks that the Core Text measured width of `"Hamburgefonstiv"` at 11 points is within 1 point of the Core Graphics renderer's drawn width (probing the drawn text's last column).

## Documentation

- `docs/services.adoc`, "Workers" (reference): `Text.measure_labels!`, `Text.Label`, `MeasureError`, where it may be called, its limits (`4,096` labels, `1 MiB` UTF-8, `0 < size <= 10,000`), the font it assumes and the deterministic scalar widths a spec gets.
- `docs/architecture-services.adoc`, "Workers" (reference): the hosted function, per-call font cache, and its thread. `docs/architecture-build.adoc`, "Linker inputs" (reference): Core Text among the libraries.
- `docs/visualize.adoc`: the how-to "Fit long labels" is written with the Harbourline screen in "Show a Viz.Plan on a surface with Viz.view".
- `docs/search-config.tsv`: add `term` rows for `Text` and `Text.measure_labels!`.
- Release note: "`Text.measure_labels!` measures labels in a worker job."

## Examples

Harbourline (`examples/business-dashboard`) lays its Service plans out in a job with measured widths, so a long customer name is shortened to fit its bar, and updates its `grants` export (`examples/business-dashboard/src/main.roc`) to include `Grants.workers` so worker label measurement is permitted. The Windows app does the same with `System.measure_labels!`. The reader learns where the call may run and how the widths come back to the page with the plan.

`tests/apps/workers` measures three labels for the spec.

## Decisions

- Measure at regular weight and proportional design without adding weight/design fields to `Text.Label`, matching `roc-native-windows` and the chart planners' label rendering.
- Keep `measure_labels!` as a synchronous hosted call rather than a service request. Planning runs inside worker jobs that cannot await page turns, and Core Text runs thread-safely inside the job's own call while preserving `Viz.layout_with` parity with Windows.

## Performance

- **What can grow:** Labels per call (to 4,096), bytes of text and calls per job. The page thread must do no measuring, and a call's font count must depend on the distinct sizes, not on the labels.
- **Record:** The `tests/apps/workers` spec, a capture of Harbourline's Service screen, and a scenario in `bench/app` with a job that measures 64, 512 and 4,096 labels. `tests/star/ui/perf.roc` checks the pre-flight `Linear`.
- **Expected cost:** One hosted call per batch, not one per label. One `CTFont` per distinct size in a call and one line per label. A change to one row lays out the plan again in one job and sends one result to the page. A plan or a row list that crosses the worker boundary through the derived codec may copy quadratically without specialization (`UPSTREAM_COMPILER_BUGS.md`, the boxed record lists): measure the job's bytes allocated at all three sizes in the shipped profile.
- **Look for:** One `measure_labels!` call per label. The same text and size measured twice because `Viz.requests` was not used. Text normalized into a new list when no byte needed changing. A job started again on a hover or a selection.
- **Queries:** `workers` for jobs and run time, `allocations` for the job's heap. The capture does not count labels measured; add it beside the job if the calls must be bounded.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Text.roc`, `platform/Hosted.roc`, and `platform/main.roc` expose `Text.Label`, `MeasureError` (`WrongContext`, `TooMany`, `InvalidSize`), and `measure_labels!`, validating batch counts (`<= 4,096`), UTF-8 bytes (`<= 1 MiB`), and `size` (`0 < size <= 10,000` finite) and normalizing line breaks before calling `roc_task_measure_labels` (glue regenerated via `blueprint run build -- glue`).
- [ ] `host/interfaces.json` adds `CoreText` (`CTFontCreateUIFontForLanguage`, `CTLineCreateWithAttributedString`, `CTLineGetTypographicBounds`, `kCTFontAttributeName`) with developer.apple.com evidence and zero Apple SDK material; `blueprint run build -- host --reproduce` passes for `arm64mac` and `x64mac`.
- [ ] `host/workers/TextMeasure.swift` measures labels thread-safely with a per-call font cache, handles `""` (`0.0`), rejects page/`prepare!` calls with `WrongContext` (`254`), charges allocations to the job's heap, and returns deterministic `0.6 * size * unicodeScalars.count` in spec mode.
- [ ] `host/tests/TextMeasureTests.swift` (plain/ASan/TSan, including CG-vs-CoreText width agreement and concurrent threads), `tests/star/ui/{correctness,perf}.roc` (`max_growth: Linear`), `Text.roc` `expect`s, `examples/business-dashboard` (updating `grants` to include `Grants.workers`), and `tests/apps/workers` specs pass.
- [ ] `docs/services.adoc`, `docs/architecture-services.adoc`, `docs/architecture-build.adoc`, `docs/visualize.adoc`, `docs/search-config.tsv`, and release notes are updated, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows: `platform/System.roc` (`measure_labels!`), `platform/Viz.roc` (`requests`, `layout_with`), `docs/visual-reviews.adoc` ("Fit labels and choose an output size").
- https://developer.apple.com/library/archive/documentation/StringsTextFonts/Conceptual/CoreText_Programming/Overview/Overview.html
- https://developer.apple.com/documentation/coretext/ctfontcreateuifontforlanguage(_:_:_:)
- https://developer.apple.com/documentation/coretext/ctlinecreatewithattributedstring(_:)
- https://developer.apple.com/documentation/coretext/ctlinegettypographicbounds(_:_:_:_:)
