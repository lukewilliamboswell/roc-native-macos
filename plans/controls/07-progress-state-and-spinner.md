---
title: Replace Ui.progress and Ui.busy with one Progress state, and add a spinner
area: controls
kind: feature
size: M
depends_on: ["Locate every kind of control in a spec, and aim `choose` and `files` at one", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/Views.swift, host/Dump.swift, host/Spec.swift, tests/star/controls, docs/ui.adoc, docs/background.adoc, docs/architecture-views.adoc, docs/specs.adoc, examples/*/src, tests/apps/workers, tests/apps/http, tests/apps/audio, tests/apps/builders]
---

An author describes a task's progress with one value, `Idle`, `Indeterminate` or `Determinate({ completed, total })`, and shows it as a bar or as the small spinning indicator. One indicator can then go from "working" to "3 of 8" to done without being swapped for another. Today these are two builders that cannot change into each other: `Ui.progress` takes a number and a constant `max`, and `Ui.busy` takes a `Bool` (`platform/Ui.roc:686-723`). Whether the bar is indeterminate is a constant attribute (`platform/Ui.roc:718`), and the host only ever makes the bar style (`host/Views.swift:256-261`). Neither builder has a name for VoiceOver.

## Proposed API

```roc
## How far a task has got. `Idle` draws an empty bar, or no spinner, and
## keeps the indicator's room.
Progress : [Idle, Indeterminate, Determinate({ completed : U64, total : U64 })]

ProgressBarProps(ctx) := {
	label : Signal(ctx, Str),
	size : ControlSize ?? Regular,
	width : Length ?? FillAtLeast(160),
}

## A progress bar named `label` to VoiceOver and to specs.
progress_bar : Signal(ctx, Progress), ProgressBarProps(ctx) -> Elem(ctx)

ProgressSpinnerProps(ctx) := {
	label : Signal(ctx, Str),
	size : ControlSize ?? Regular,
}

## The spinning indicator. `Determinate` draws it as a circle that fills.
progress_spinner : Signal(ctx, Progress), ProgressSpinnerProps(ctx) -> Elem(ctx)
```

```roc
Ui.progress_bar(
	cells.done.signal().map(|n| Determinate({ completed: n, total: band_count })),
	{ label: "Bands analysed", width: Fixed(160) },
)
```

`Ui.progress` and `Ui.busy` are removed. `Progress`, `progress_bar` and the required `label` are the Windows shapes (`roc-native-windows/platform/Ui.roc:815-852`). Windows' second builder is `progress_ring`; here it is `progress_spinner`, after AppKit's `spinning` style. Windows' `height`, `tone` and ring diameter have no prop: AppKit sizes and colours its indicator, and `size` chooses among its control sizes.

`completed` above `total` shows a full bar, and a `total` of 0 shows an empty one. `Ui.roc` decides both before it sends the word.

## Host work

`ui-progress` stays an `NSProgressIndicator` in the bar style; `ui-spinner` is one in the `spinning` style with `isDisplayedWhenStopped` off. Apple documents that both styles can be determinate or indeterminate.

One attribute, `progress`, carries the whole state as `idle`, `indeterminate` or `C/T`, and one `applyAttr` case replaces the three for `max`, `indeterminate` and `value` (`host/Views.swift:417-426`). The case sets `isIndeterminate`, the range and the value, and starts or stops the animation. Today the meaning of `value` depends on whether `indeterminate` arrived first; a single attribute has no order to get wrong. A word outside the three forms is a fatal error. `label` sets `setAccessibilityLabel`. It runs on the main thread, and the animation is AppKit's own.

The host holds the two numbers as `Double`s, so a `total` above 2^53 loses its low bits; the bar's fraction is unaffected in any way a person can see.

The catalog doesn't change: `NSProgressIndicator` is already in `host/interfaces.json`.

`host/Dump.swift` prints `(progress "Bands analysed" 3/8)` and `(spinner "Fetching" busy)` in place of today's `(progress :value 3 :max 8)` and `(progress busy)` (`host/Dump.swift:96-98`). `Host.shown` keeps answering `busy`, `idle` or `3/8` (`host/Spec.swift:490`).

## Modelling

Quint: none. An indicator shows the last `progress` word it was sent and keeps no other host state, and collapsing three attributes into one removes the only ordering there was.

roc-star: `tests/star/controls/correctness.roc` gains the target `progress-words`. It generates a `completed` and a `total` across the whole `U64` range, with 0 and the maximum kept as examples. It holds that the word for `Determinate` always reads back as a pair with `completed` at most `total` and `total` at least 1; that a pair already in that form reads back unchanged; and that no determinate word equals `idle` or `indeterminate`. No performance workload: the encoding is constant work.

## Tests

`(progress "Bands analysed")` and `(spinner "Fetching")` locate by label; `(progress)` and `(progress 2)` are the forms the locator issue adds. `expect-text` reads `busy`, `idle` or `3/8` as it does now, so a spec needs no new expectation.

The fixture `tests/apps/workers` has a bar over eight jobs: its spec expects `0/8`, awaits the work and expects `8/8`. The fixture `tests/apps/http` gains a spinner: its spec stubs a request, expects `busy` while it is held and `idle` after the answer. No spec depends on an animation frame. The recorded dumps that include a bar, in `tests/apps/builders` and `tests/apps/audio`, change form and are recorded again with `--update`.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): `Progress` and the two builders replace the `progress` and `busy` rows. It says `Idle` keeps the indicator's room, how an out-of-range pair is shown, that a determinate spinner fills, and what VoiceOver is given for each state.
- `docs/background.adoc` gains "Show that work is under way" (how-to): hold one `Progress` value, start it at `Indeterminate`, move it to `Determinate` once the total is known, and label the indicator. It links to the reference.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): the `progress` word and the `ui-spinner` row.
- `docs/specs.adoc`, "Locators" and "Expectations" (reference): the two locators.
- Release notes: "Breaking: `Ui.progress` and `Ui.busy` are replaced by `Ui.progress_bar` and `Ui.progress_spinner`, which take a `Ui.Progress` and a `label`."

## Examples

Homes: Mandelbrot (`examples/mandelbrot`), Checksum (`examples/checksum`) and Releases (`examples/releases`).

- Mandelbrot shows a labelled bar while its bands arrive.
- Checksum shows a bar while a large file is hashed. It is `Indeterminate` until the file's size is known.
- Releases shows a small spinner while a project's releases load and a bar while a file downloads.

What a reader learns from each: that the app holds one `Progress` value and the indicator follows it from "working" to a count to done. The comment in Mandelbrot says why the bar is never swapped for another element.

All three apps are built by their own issues, "Replace workers with Mandelbrot, a fractal explorer", "Replace file-inspector with Checksum, an app that verifies downloads" and "Replace http-fetch with Releases, a browser of a project's releases". An app's issue writes the use when these builders exist by then. For an app that has landed before this issue, this issue writes it, moving the app's `Ui.progress` and `Ui.busy` calls to `Ui.progress_bar` and `Ui.progress_spinner`. This issue also changes today's calls: the bar and the heartbeat spinner of the screen that becomes `tests/apps/workers`, and the bars in the screens that become `tests/apps/audio` and `tests/apps/builders`. None of the five examples that stay calls `Ui.progress` or `Ui.busy` today. No README changes.

## Open questions

- Keep `Ui.busy(active, props)` as a shorthand for a spinner that is `Indeterminate` or `Idle`? I recommend removing it. `active.map(|on| if (on) Indeterminate else Idle)` is one line, and one way to say it keeps the reference short.

## References

- `roc-native-windows/platform/Ui.roc:815-852`; `roc-native-windows/docs/ui.adoc`, "Progress indicators"; `roc-native-windows/docs/spec-runner.adoc` (`expect-progress`)
- https://developer.apple.com/documentation/appkit/nsprogressindicator
- https://developer.apple.com/documentation/appkit/nsprogressindicator/style-swift.enum
