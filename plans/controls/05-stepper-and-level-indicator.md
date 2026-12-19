---
title: Add Ui.stepper and Ui.level_indicator
area: controls
kind: feature
size: M
depends_on: ["Identify a choice by key, and hand slider and choice handlers typed values", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/window/Views.swift, host/driver/Dump.swift, host/driver/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, tests/star/controls/, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, examples/starter, tests/apps/audio, tests/apps/builders, cli/Bundle.roc]
---

An author can put a two-arrow stepper beside a number and show a quantity as a capacity bar or a row of stars that the user can also set. Today the only numeric controls are `Ui.slider` and the progress bar (`platform/Ui.roc:552-577`, `686-723`), and `makeView` has no case for either control (`host/window/Views.swift:195-293`).

## Proposed API

```roc
## What a stepper does at an end of its range.
StepperEnds : [Stops, Wraps]

## A stepper over `range`; `on_change` receives the new value.
StepperProps(ctx) := {
	label : Signal(ctx, Str),
	range : { min : I64, max : I64 },
	on_change : HandlerOf(ctx, I64),
	step : I64 ?? 1,
	ends : StepperEnds ?? Stops,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
}

## The two arrows that step `value`. A stepper shows no number: put a
## `Ui.text` or `Ui.text_field` beside it.
stepper : Signal(ctx, I64), StepperProps(ctx) -> Elem(ctx)

## How a level is drawn (NSLevelIndicator.Style).
LevelStyle : [ContinuousCapacity, DiscreteCapacity, Rating, Relevancy]

## The value from which a level is drawn in its warning or critical colour.
LevelThreshold : [NoThreshold, From(I64)]

## A level over `range`. With `on_change: Handled(h)` the user can set it,
## by clicking or with the arrow keys, and `h` receives the new value.
LevelIndicatorProps(ctx) := {
	label : Signal(ctx, Str),
	range : { min : I64, max : I64 },
	style : LevelStyle ?? ContinuousCapacity,
	warning : LevelThreshold ?? NoThreshold,
	critical : LevelThreshold ?? NoThreshold,
	on_change : [Ignored, Handled(HandlerOf(ctx, I64))] ?? Ignored,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	size : ControlSize ?? Regular,
	width : Length ?? Auto,
}

## A capacity, rating, or relevancy level indicator following `value`.
level_indicator : Signal(ctx, I64), LevelIndicatorProps(ctx) -> Elem(ctx)
```

```roc
Ui.hstack({}, [
	Ui.text_s(cells.timeout.signal().map(|n| "Time out after ${n.to_str()} s"), {}),
	Ui.stepper(cells.timeout.signal(), { label: "Timeout in seconds", range: { min: 1, max: 60 }, on_change: Engine.handle(|n| [cells.timeout.set(n)]) }),
])
```

`Ui.roc` normalizes invalid numeric props before emitting attributes:
- When `range.min > range.max`, `Ui.roc` clamps `effective_max = range.min` so AppKit never receives `minValue > maxValue`.
- On `stepper`, `step <= 0` clamps to `1` so stepping always makes progress.
- `UiWords.parse_whole_number` decodes `change` payloads; unparseable host text crashes naming the builder (`Ui.stepper` or `Ui.level_indicator`).

## Host work

All host work runs `@MainActor` on the main thread (`host/window/Views.swift`, `host/driver/`, or per-kind files under `host/elements/` once the `ElementKind` split lands).

- `ui-stepper` (`NSStepper`): attributes `min`, `max`, `step`, `ends` (`"stops"` / `"wraps"`), `value`, `label` (`paintOnly` -> `setAccessibilityLabel`), `size`, and `enabled`. Its action `stepped(_:)` reads `sender.doubleValue`, restores the engine's `value`, and dispatches `change`.
- `ui-level` (`NSLevelIndicator`): attributes `min`, `max`, `value`, `style` (`"continuous"` / `"discrete"` / `"rating"` / `"relevancy"`), `warning`, `critical` (`"none"` or integer), `editable` (present for `Handled`), `label` (`paintOnly`), `size`, `enabled`, and `width`. Because AppKit triggers warning/critical colors at `doubleValue >= threshold`, `"none"` sets `warningValue = maxValue + 1` and `criticalValue = maxValue + 1` (never `== maxValue`, which would tint `value == max`!). Re-apply `value`, `warning`, and `critical` whenever `min` or `max` changes because attributes can arrive in any order. Set `indicator.isEditable = (n.attrs["editable"] != nil)` and dispatch `change` from its action only when `editable` is set.
- Boundary validation & clamping (`NaN`/`Inf`/`min > max`/`I64` precision):
  - Reject non-integer strings (including `"nan"`, `"inf"`, floats) for `min`, `max`, `step`, `value`, `warning`, and `critical` with `fatal` naming the bad attribute (parse via `Int64(text)`, never `Double(text)`).
  - Enforce `maxValue >= minValue` and `increment >= 1` in the host before setting `doubleValue`.
  - When converting `sender.doubleValue` back to `Int64` in `stepped(_:)` / `levelChanged(_:)`, verify `isFinite` (falling back to the stored `Int64` engine value if not), clamp to `[minInt, maxInt]`, round, and guard against `>= Double(Int64.max)` (`9223372036854775808.0` overflows `Int64(Double)` in Swift!).

Catalog (`host/interfaces.json`): add `_OBJC_CLASS_$_NSStepper` and `_OBJC_CLASS_$_NSLevelIndicator` in AppKit (`/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit`) with Apple developer documentation as evidence.

`host/driver/Dump.swift` prints `(stepper "Timeout in seconds" :value 2 :min 1 :max 60)` and `(level "Rating" :value 3 :max 5 :style rating)` (with `:enabled #f` when disabled).

## Modelling

Quint: none. Neither control holds state beyond its attributes; `stepped` / `levelChanged` restore the engine's value and dispatch inside one `@MainActor` action, and autorepeat finishes each turn before the next event runs.

roc-star: `tests/star/controls/correctness.roc` (`whole-number-words`) keeps edge cases for `I64.min` and `threshold == max`, alongside `platform/UiWords.roc` `##`-documented `expect`s for `stepper_ends_word`, `level_style_word`, `level_threshold_word`, and `range.min > range.max` / `step <= 0` clamping. No new `perf.roc` workload is needed.

## Tests

Spec grammar, in `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`):

- `(stepper "Timeout in seconds")` and `(level "Rating")` locate by `label` (plus `(kind)` and `(kind K)` forms).
- `(increment LOC)` and `(decrement LOC)` step `ui-stepper` (respecting `Stops` clamping vs `Wraps` wrap-around) and also step `ui-slider` or editable `ui-level` by 1 (failing cleanly when disabled or read-only `Ignored`).
- `(slide LOC VALUE)` sets an editable `ui-level` as it sets a slider.
- `Host.shown` reads the formatted integer value (`expect-text`), and `Host.controls` (`host/driver/Spec.swift`) includes `"ui-stepper"` and `"ui-level"` for `expect-disabled`.
- Host unit tests (`host/tests/`): verify `min > max` clamping, `step <= 0` clamping, `NoThreshold` (`maxValue + 1` does not tint at `value == max`), and safe `Int64` rounding at `I64.max`/`I64.min` without Swift `Double -> Int64` overflow.
- Specs: Music plays its fixture tone and expects the meter's value; `tests/apps/audio` switches its meter to `Ui.level_indicator` (with its 4 specs re-recorded via `--update`); `tests/apps/builders` covers a stopping stepper, a wrapping stepper, an editable rating, and all four `LevelStyle` variants, stepping past `max` to verify `Stops` vs `Wraps`.

## Documentation

- `docs/ui.adoc`, "Builders", "Props", and "Events" (reference): `stepper`, `level_indicator`, `StepperProps`, `StepperEnds`, `LevelIndicatorProps`, `LevelStyle`, `LevelThreshold`. Document `min > max` and `step <= 0` clamping, read-only default (`Ignored`), threshold colors, and VoiceOver announcements.
- `docs/controls.adoc`: add "Show a measured level" (how-to, against Music with `// spec:` and `include::`): set `range`, `warning`, and `critical`, reserving `progress_bar` for finite work.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): add `ui-stepper` and `ui-level` with `ends`, `style`, and threshold attributes.
- `docs/specs.adoc`, "Locators" and "Steps" (reference): add `(stepper ...)`, `(level ...)`, `increment`, `decrement`, and `slide` on `level`.
- `docs/search-config.tsv`: add `term` rows for `Ui.stepper`, `Ui.StepperEnds`, `Ui.level_indicator`, `Ui.LevelStyle`, and `Ui.LevelThreshold`.
- Release notes: "New: `Ui.stepper`, `Ui.level_indicator`."

## Examples

Home for `level_indicator`: Music (`examples/starter`), placing a `ContinuousCapacity` level meter beside its volume slider (`examples/starter/src/Player.roc:223`) with decibel comments explaining `warning` and `critical`. Regenerate `cli/Bundle.roc` with `blueprint run check -- tool --update`.

Home for `stepper`: Stopwatch (`examples/stopwatch`) for countdown minutes on the Timer tab (written by whichever of this plan or the Stopwatch polish plan lands second). Editable `Rating` ships in `tests/apps/builders`. No README changes.

## Decisions

- **Keep `Ui.stepper` separate from a numeric text field**: Match AppKit's bare `NSStepper` so authors place any `Ui.text` or `Ui.text_field` beside it; combined numeric input belongs in `Forms.number_field`.

## Acceptance Criteria

- [ ] `platform/Ui.roc` exports `StepperEnds`, `StepperProps`, `stepper`, `LevelStyle`, `LevelThreshold`, `LevelIndicatorProps`, and `level_indicator`, normalizing `range.min > range.max` and `step <= 0` with `##`-documented `expect`s.
- [ ] Host implements `ui-stepper` and `ui-level` under `@MainActor`, rejecting non-integer/`NaN`/`Inf` attributes via `fatal`, setting `NoThreshold` to `maxValue + 1`, re-applying thresholds on range updates, and safely converting `Double` values near `I64` bounds.
- [ ] `host/interfaces.json` adds `_OBJC_CLASS_$_NSStepper` and `_OBJC_CLASS_$_NSLevelIndicator` with AppKit Apple documentation evidence.
- [ ] `cli/Spec.roc` (byte-identical copy in `scripts/src/Spec.roc`), `host/driver/Dump.swift`, and `host/driver/Spec.swift` support `(stepper ...)`, `(level ...)`, `increment`, `decrement`, `slide`, and `Host.controls`.
- [ ] Host unit tests, Music (`cli/Bundle.roc` regenerated), `tests/apps/audio` (re-recorded), and `tests/apps/builders` specs pass; `docs/{ui,controls,architecture-views,specs}.adoc` and `docs/search-config.tsv` are updated; `blueprint run check` passes.

## References

- https://developer.apple.com/documentation/appkit/nsstepper
- https://developer.apple.com/documentation/appkit/nslevelindicator
- https://developer.apple.com/documentation/appkit/nslevelindicator/style
- `roc-native-windows/platform/Ui.roc:1308-1322` (the typed slider handler this follows)
