---
title: Measure label widths in a worker job
area: pure-roc
kind: feature
size: S
depends_on: ["Draw text on a drawing surface", "Port the Viz plan model, ChartCore and SVG export"]
needs_roc_signals_release: no
touches: [platform/Hosted.roc, platform/Text.roc, platform/main.roc, glue/SwiftGlue.roc, host/roc_swift_abi.h, host/RocGlue.swift, host/Workers.swift, host/TextMeasure.swift, host/interfaces.json, docs/ui.adoc, docs/architecture-services.adoc, docs/architecture-build.adoc, tests/star/ui, tests/apps/workers, examples/business-dashboard]
---

A job that lays out a chart can ask how wide each label will be drawn and fit, shorten or drop labels with the real numbers. Without this a planner estimates: Windows' `Viz.measure` sums a fixed advance per byte (`platform/Viz.roc:180-181` there), which is wrong for any text that isn't Latin and any font that isn't the one the table was made for. The macOS host measures no text anywhere, and its hosted functions are the seven file and builder calls (`platform/Hosted.roc`, `platform/main.roc`). Windows has `System.measure_labels!` for a worker (`platform/System.roc:19` there).

## Packages

roc-font measures text in pure Roc from a font's bytes and ships three families of its own. It does not replace this call. A label on screen is drawn in the system font, whose bytes are the system's and not the app's, so only the host can say how wide it will be.

## Proposed API

```roc
Text := [].{
	## One label to measure: its text and its size in points, in the
	## system font at regular weight, as a scene's `Text` mark draws it.
	Label : { text : Str, size : F64 }

	## `WrongContext`: called outside a job. `TooMany`: more than 4,096
	## labels, or more than 1 MiB of text, in one call.
	MeasureError : [WrongContext, TooMany]

	## In a job: the width in points of each label, in the order given.
	measure_labels! : List(Label) => Try(List(F64), MeasureError)
}
```

```roc
widths = Text.measure_labels!(Viz.requests(plan))?
fitted = Viz.layout_with(plan, widths)
```

The shape is Windows' `System.measure_labels!`, with its limits. It lives in a `Text` module because this platform has no `System` yet and the function is about text. Windows' `InvalidBatch` is `TooMany` here: the tag says what was wrong.

## Host work

One hosted function, `roc_task_measure_labels`, is bound in `platform/main.roc` beside the seven that exist and declared in `platform/Hosted.roc`. `Text.roc` calls it; it is the second module allowed to reach `Hosted`, after `Effects.roc`. The glue is regenerated with `blueprint run build -- glue`, never edited.

The function runs synchronously on the worker's own thread, inside the job's call, as the other hosted functions do (`docs/architecture.adoc:1224-1236`). Called on the page's instance it answers `WrongContext`.

`host/TextMeasure.swift` measures with Core Text. Apple documents Core Text as safe to call from several threads when they share no mutable object, and this research found no such statement for AppKit's string sizing. For each label it makes the system UI font at that size with `CTFontCreateUIFontForLanguage`, a line with `CTLineCreateWithAttributedString`, and reads `CTLineGetTypographicBounds`. Fonts are cached per size for the length of the call. It allocates the result list through the job's Roc allocator, so the worker's containment applies (`docs/architecture.adoc:1174`).

Core Text is a new library in `host/interfaces.json`, with those three functions and the font attribute key. The edit names Apple's documentation page for each as its evidence, as `host/PROVENANCE.md` requires.

In a spec the function answers `0.6 * size` points for each character, so a layout is the same on every machine and every font set.

## Modelling

Quint: this issue adds no state machine. The call is synchronous on the calling worker's thread and shares nothing with the page or another worker.

roc-star: `Text.roc` holds no logic beyond the limits check, which gets a correctness target in `tests/star/ui/correctness.roc`: a batch at the limits is accepted and one label or one byte more is `TooMany`, without calling the host. The layout that uses the widths, `Viz.layout_with`, is checked in `tests/star/viz`.

## Tests

- `tests/apps/workers` measures three labels and the page shows the widths; the spec expects the simulated values.
- A batch of 4,097 labels expects `TooMany`.
- A page that calls it outside a job expects `WrongContext`.
- One check outside specs, run by `blueprint run check` on a Mac: the measured width of "Hamburgefonstiv" at 11 points is within 1 point of the width the Core Graphics renderer draws it at, found by probing the drawn text's last column. It keeps the worker's measure and the main thread's drawing in agreement.

## Documentation

- `docs/ui.adoc`, "Workers" (reference): `Text.measure_labels!`, where it may be called, its limits, the font it assumes and the fixed widths a spec gets.
- `docs/architecture-services.adoc`, "Workers" (reference): the hosted function and its thread. `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files" (reference): Core Text among the libraries.
- `docs/visualize.adoc`: the how-to "Fit long labels" is written with the Harbourline screen that does it, in "Show a Viz.Plan on a surface with Viz.view". This issue adds reference text alone.
- Release note: "`Text.measure_labels!` measures labels in a worker job."

## Examples

Harbourline (`examples/business-dashboard`) lays its Service plans out in a job with measured widths, so a long customer name is shortened to fit its bar. The Windows app does the same with `System.measure_labels!`. The reader learns where the call may run and how the widths come back to the page with the plan.

`tests/apps/workers` measures three labels for the spec.

## Open questions

- Should a label carry a weight and a design? Recommendation: not yet. Windows measures size alone, and the planners draw every label at regular weight.
- Is a hosted function better than a service request answered on the main thread? Recommendation: yes. Planning already runs in a job on Windows, a job can't await a page request, and this keeps `Viz.layout_with` the same call on both platforms.

## References

- Windows: `platform/System.roc` (`measure_labels!`), `platform/Viz.roc` (`requests`, `layout_with`), `docs/visual-reviews.adoc` ("Fit labels and choose an output size").
- https://developer.apple.com/library/archive/documentation/StringsTextFonts/Conceptual/CoreText_Programming/Overview/Overview.html
- https://developer.apple.com/documentation/coretext/ctfontcreateuifontforlanguage(_:_:_:)
- https://developer.apple.com/documentation/coretext/ctlinecreatewithattributedstring(_:)
- https://developer.apple.com/documentation/coretext/ctlinegettypographicbounds(_:_:_:_:)
