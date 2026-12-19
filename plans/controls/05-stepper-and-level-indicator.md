---
title: Add Ui.stepper and Ui.level_indicator
area: controls
kind: feature
size: M
depends_on: ["Identify a choice by key, and hand slider and choice handlers typed values", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/Views.swift, host/Dump.swift, host/Spec.swift, host/interfaces.json, cli/Spec.roc, scripts/src/Spec.roc, tests/star/controls, docs/ui.adoc, docs/controls.adoc, docs/architecture-views.adoc, docs/specs.adoc, examples/starter, tests/apps/audio, tests/apps/builders, cli/Bundle.roc]
---

An author can put the two-arrow stepper beside a number, and show a quantity as a capacity bar or a row of stars that the user can also set. Today the only numeric controls are `Ui.slider` and the progress bar (`platform/Ui.roc:552-577`, `686-723`), and `makeView` has no case for either new control (`host/Views.swift:195-293`). Both are AppKit controls with no Windows counterpart in `roc-native-windows/platform/Ui.roc`.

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
## `Ui.text` or a `Ui.text_field` beside it.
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

level_indicator : Signal(ctx, I64), LevelIndicatorProps(ctx) -> Elem(ctx)
```

```roc
Ui.hstack({}, [
	Ui.text_s(cells.timeout.signal().map(|n| "Time out after ${n.to_str()} s"), {}),
	Ui.stepper(cells.timeout.signal(), { label: "Timeout in seconds", range: { min: 1, max: 60 }, on_change: Engine.handle(|n| [cells.timeout.set(n)]) }),
])
```

The optional handler has the form `Ui.surface`'s `on_shader` has (`platform/Ui.roc:984-989`). `label` names each control to VoiceOver and to specs and draws nothing.

## Host work

`ui-stepper` is an `NSStepper`. Its attributes are `min`, `max`, `step`, `ends` (`stops` or `wraps`), `value`, `label`, and the shared `size` and `enabled` (`host/Views.swift:471-480`). Its action, a new `stepped(_:)`, reads the whole value, puts the engine's value back, and dispatches `change` with the number as text. The turn runs inside the dispatch, so with autorepeat held down each repeat steps from the value the engine just answered with.

`ui-level` is an `NSLevelIndicator`. Its attributes are `min`, `max`, `value`, `style`, `warning`, `critical` (a number or `none`), `editable` and `label`. It sends `change` from its action only when `editable` is present, which `Ui.roc` sends for `Handled`.

Both clamp their value to their range, and attributes arrive in any order, so `min` and `max` apply `value` again, as the slider's do (`host/Views.swift:481-492`). A word outside the grammar is a fatal error that names it. All of it runs on the main thread.

The catalog gains `_OBJC_CLASS_$_NSStepper` and `_OBJC_CLASS_$_NSLevelIndicator`, both in AppKit.

`host/Dump.swift` prints `(stepper "Timeout in seconds" :value 2 :min 1 :max 60)` and `(level "Rating" :value 3 :max 5 :style rating)`. AppKit reports both to VoiceOver with their value, and the stepper with increment and decrement actions; the pull request records what VoiceOver says for each.

The line references here are to today's layout. Once "Give each element kind one file for its view, attributes and events" and "Move each element kind's dump and spec steps beside its view" have landed, each element in this issue is one file under `host/elements/`.

## Modelling

Quint: none. Neither control keeps host state beyond its attributes. A step is put back and dispatched in one action method, and the engine's answer is applied before the next repeat arrives, all on the main thread.

roc-star: no new target and no workload. The Roc this issue adds is closed tag-to-word matches, each with `expect`s, and number words that `whole-number-words` in `tests/star/controls/correctness.roc` already covers. That target gains two generated cases to keep: a stepper range whose `min` is `I64`'s lowest value, and a threshold equal to `max`.

## Tests

Spec grammar, in `cli/Spec.roc` and its copy: `(stepper "Timeout in seconds")` and `(level "Rating")` locate by label. `(increment LOC)` and `(decrement LOC)` press a stepper's arrow once, and step a slider or an editable level by one. `(slide LOC VALUE)` sets an editable level, as it sets a slider (`host/AudioScript.swift:20-27`). `expect-text` reads the value through `Host.shown` (`host/Spec.swift:483-493`). Both join `Host.controls` (`host/Spec.swift:351`).

A Music spec plays its fixture tone and expects the meter's value. The fixture `tests/apps/audio` is `player`'s screen, which draws the same reading with a progress bar; its meter becomes a level indicator too, and the four specs that record it are recorded again. The fixture `tests/apps/builders` has a stepper that stops, one that wraps, an editable rating and the other level styles. Its spec increments a stepper past its maximum and expects it to stop there.

## Documentation

- `docs/ui.adoc`, "Builders", "Props" and "Events" (reference): rows for the two. It says a stepper shows no number, that a level indicator is read-only unless it has a handler, that AppKit draws the warning and critical colours from the two thresholds, and what VoiceOver is given.
- `docs/controls.adoc` gains "Show a measured level" (how-to): give the indicator a range, set `warning` and `critical`, and keep progress bars for work that ends. Its code is Music's meter, and it links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): two rows and the `style` and `ends` words.
- `docs/specs.adoc`, "Locators" and "Steps" (reference): the two locators, `increment` and `decrement`.
- Release notes: "New: `Ui.stepper`, `Ui.level_indicator`."

## Examples

Home for the level indicator: Music (`examples/starter`). It gains a level meter beside its volume slider (`examples/starter/src/Player.roc:223`): a `level_indicator` with `style: ContinuousCapacity` that turns to its warning colour near clipping and its critical colour at it. Music absorbs `player`, which drew this reading with a progress bar. Music is what `init` writes, so `cli/Bundle.roc` is regenerated.

What a reader learns from the new code: that a measured level and progress through work are two controls. The comment beside the meter gives the decibel values behind `warning` and `critical`.

The stepper's home is Stopwatch (`examples/stopwatch`): the minutes of its countdown, with the stepper beside the number. The Timer tab is built by "Polish stopwatch into a stopwatch and a timer", so the second of the two to land writes the use. The editable `Rating` style has no example and ships in the fixture `tests/apps/builders` alone. No README changes.

## Open questions

- Should the stepper come with a number field, as one builder? I recommend the bare stepper. AppKit's is bare, a text beside it is one more element, and a number field with validation belongs to the forms work in the `pure-roc` area.

## References

- https://developer.apple.com/documentation/appkit/nsstepper
- https://developer.apple.com/documentation/appkit/nslevelindicator
- https://developer.apple.com/documentation/appkit/nslevelindicator/style
- `roc-native-windows/platform/Ui.roc:1308-1322` (the typed slider handler this follows)
