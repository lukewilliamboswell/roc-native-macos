---
title: Replace Ui.progress and Ui.busy with one Progress state, and add a spinner
area: controls
kind: feature
size: M
depends_on: ["Locate every kind of control in a spec, and aim `choose` and `files` at one", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/window/Views.swift, host/driver/Dump.swift, host/driver/Spec.swift, tests/star/controls/, docs/ui.adoc, docs/background.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, examples/*/src, tests/apps/workers, tests/apps/http, tests/apps/audio, tests/apps/builders]
---

An author describes a task's progress with one value (`Idle`, `Indeterminate`, or `Determinate({ completed, total })`) and renders it as a bar or a spinning indicator. One indicator can transition directly from working to `3 of 8` to idle without swapping elements. Today `Ui.progress` and `Ui.busy` are separate builders (`platform/Ui.roc:686-723`), `indeterminate` is a static attribute, `host/window/Views.swift:256-261` only constructs the bar style, and neither builder has a `label` for VoiceOver.

## Proposed API

```roc
## How far a task has got. `Idle` draws an empty bar, or hides the spinner
## while keeping its layout space.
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

## A spinning progress indicator. `Determinate` renders as a filling ring.
progress_spinner : Signal(ctx, Progress), ProgressSpinnerProps(ctx) -> Elem(ctx)
```

Pure wire helpers live in `platform/UiWords.roc`:

```roc
## Encode `Progress` as `"idle"`, `"indeterminate"`, or `"C/T"` (`T >= 1`, `C <= T`).
progress_word : Progress -> Str

## Parse a normalized `progress` wire word back to `Progress`.
parse_progress_word : Str -> Try(Progress, [InvalidProgressWord(Str)])
```

```roc
Ui.progress_bar(
	cells.done.signal().map(|n| Determinate({ completed: n, total: band_count })),
	{ label: "Bands analysed", width: Fixed(160) },
)
```

`Ui.progress` and `Ui.busy` are removed. `Progress`, `progress_bar`, and the required `label` match Windows (`roc-native-windows/platform/Ui.roc:815-852`), while `progress_spinner` follows AppKit's `.spinning` style.

**Boundary clamping in `UiWords.progress_word`**:
- `total == 0` encodes as `"0/1"` (empty bar, avoiding division by zero).
- `completed > total` clamps `completed` to `total` (`"${total}/${total}"`, full bar).

## Host work

All host work runs `@MainActor` on the main thread (`host/window/Views.swift`, `host/driver/`, or per-kind files under `host/elements/` once the `ElementKind` split lands).

`ui-progress` stays an `NSProgressIndicator` with `style = .bar` (`isDisplayedWhenStopped = true`); `ui-spinner` is an `NSProgressIndicator` with `style = .spinning` and `isDisplayedWhenStopped = false` (hiding the spinner on `Idle` while retaining its layout bounds).

One `paintOnly` attribute, `progress`, carries `"idle"`, `"indeterminate"`, or `"C/T"` (`UInt64` integers, `T >= 1`, `C <= T`), replacing the three order-sensitive attributes `max`, `indeterminate`, and `value` (`host/window/Views.swift:417-426`). Marking `progress` `paintOnly` skips window layout passes on every progress tick during downloads or audio meters.

**State transitions (`Idle` <-> `Indeterminate` <-> `Determinate`)**:
- `"idle"`: call `stopAnimation(nil)`, set `isIndeterminate = false`, `minValue = 0`, `maxValue = 1`, `doubleValue = 0`.
- `"indeterminate"`: set `isIndeterminate = true`, call `startAnimation(nil)`.
- `"C/T"`: parse `C` and `T` strictly with `UInt64` (rejecting floats, `"nan"`, `"inf"`, `T == 0`, or `C > T` with `fatal`), call `stopAnimation(nil)` (stopping any prior indeterminate animation timer), set `isIndeterminate = false`, `minValue = 0`, `maxValue = Double(T)`, and `doubleValue = Double(C)` (`C <= T` guarantees finite `Double(C) <= Double(T)` across all `UInt64` values).
- `label` (`paintOnly`) calls `setAccessibilityLabel`.

**Exact integer dump & `shown` formatting**: Store or read the validated `UInt64` `"C/T"` string (`n.attrs["progress"]`) for `host/driver/Dump.swift` and `Host.shown` (`host/driver/Spec.swift`) rather than casting `Int(bar.doubleValue)/Int(bar.maxValue)` (which overflows `Int` above `Int.max` or loses low bits above `2^53`). Dumps print `(progress "Bands analysed" 3/8)`, `(spinner "Fetching" busy)`, or `(spinner "Fetching" idle)`.

No new catalog symbol joins `host/interfaces.json` (`NSProgressIndicator` is already present).

## Modelling

Quint: none. An indicator reflects the single `progress` attribute it last received with zero host-side state or multi-attribute ordering.

roc-star: `tests/star/controls/correctness.roc` adds target `progress-words`: generates `completed` and `total` across `U64` (keeping `0`, `1`, and `U64.max`), asserting that `parse_progress_word(progress_word(Determinate({ completed, total })))` always yields `Determinate({ completed: c, total: t })` with `t >= 1` and `c <= t`; valid pairs (`total >= 1 && completed <= total`) round-trip unchanged; `progress_word(Idle)` / `progress_word(Indeterminate)` are distinct from all `Determinate` words; and malformed strings return `Err(InvalidProgressWord(...))`. No performance workload: encoding is constant time.

## Tests

Spec grammar, in `cli/Spec.roc` (copied byte-identically to `scripts/src/Spec.roc`):

- `(progress "Bands analysed")` and `(spinner "Fetching")` locate by `label` (plus `(progress)` / `(progress K)` and `(spinner)` / `(spinner K)`).
- `expect-text` reads `"busy"`, `"idle"`, or `"C/T"` via `Host.shown`.
- Host unit tests (`host/tests/`): verify `Idle` <-> `Indeterminate` <-> `Determinate` transitions, `U64.max` `C/T` dump/`shown` formatting without `Int(Double)` overflow, and `fatal` rejection of invalid `"progress"` strings (`"0/0"`, `"5/3"`, `"nan/10"`).
- `platform/UiWords.roc` adds `##`-documented positive and negative `expect`s for `progress_word` and `parse_progress_word`.
- Specs: `tests/apps/workers` asserts `0/8`, awaits work, and asserts `8/8`; `tests/apps/http` adds a spinner, expecting `busy` while held and `idle` after reply; `tests/apps/builders` and `tests/apps/audio` re-record updated progress dumps (`--update`) and test `Determinate` spinners and `Idle` state.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): replace `progress` and `busy` with `Progress`, `progress_bar`, `ProgressBarProps`, `progress_spinner`, and `ProgressSpinnerProps`. Document `Idle` space reservation, out-of-range clamping (`total == 0` -> `0/1`, `completed > total` -> `total/total`), determinate spinner rings, and VoiceOver output.
- `docs/background.adoc`: add "Show that work is under way" (how-to, against `tests/apps/workers` or Mandelbrot with `// spec:` and `include::`): hold one `Progress` value from `Indeterminate` through `Determinate` to `Idle`.
- `docs/architecture-views.adoc`, "The vocabulary on the wire" (reference): `ui-progress`, `ui-spinner`, and the `progress` word.
- `docs/specs.adoc`, "Locators" and "Expectations" (reference): `(progress ...)` and `(spinner ...)`.
- `docs/search-config.tsv`: add `term` rows for `Ui.Progress`, `Ui.progress_bar`, and `Ui.progress_spinner`.
- Release notes: "Breaking: `Ui.progress` and `Ui.busy` are replaced by `Ui.progress_bar` and `Ui.progress_spinner`, which take a `Ui.Progress` and a `label`."

## Examples

Homes: Mandelbrot (`examples/mandelbrot`), Checksum (`examples/checksum`), and Releases (`examples/releases`); each app's issue uses `progress_bar` / `progress_spinner` directly, or this plan updates any already-landed calls. Also update `tests/apps/workers`, `tests/apps/http`, `tests/apps/audio`, and `tests/apps/builders`. No README changes.

## Decisions

- **Remove `Ui.busy` shorthand**: Require callers to map booleans (`active.map(|on| if (on) Indeterminate else Idle)`) into `progress_spinner` or `progress_bar`, keeping one `Progress` vocabulary across both indicators.

## Acceptance Criteria

- [ ] `platform/Ui.roc` removes `progress`/`busy` and exports `Progress`, `ProgressBarProps`, `progress_bar`, `ProgressSpinnerProps`, and `progress_spinner`; `platform/UiWords.roc` implements `progress_word` and `parse_progress_word` (`total == 0` -> `"0/1"`, `completed > total` -> `"T/T"`) with `##`-documented `expect`s.
- [ ] Host implements `ui-progress` and `ui-spinner` under `@MainActor` with single `paintOnly` `progress` attribute, clean `Idle` <-> `Indeterminate` <-> `Determinate` transitions, exact `UInt64` dump/`shown` output without `Int(Double)` overflow, and `fatal` rejection of invalid strings.
- [ ] `tests/star/controls/correctness.roc` (`progress-words`) and host unit tests pass; `cli/Spec.roc` (`scripts/src/Spec.roc`), `host/driver/Dump.swift`, and `host/driver/Spec.swift` support `(progress ...)` and `(spinner ...)`.
- [ ] All examples and `tests/apps/{workers,http,audio,builders}` specs pass; `docs/{ui,background,architecture-views,specs}.adoc` and `docs/search-config.tsv` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/platform/Ui.roc:815-852`; `roc-native-windows/docs/ui.adoc`, "Progress indicators"; `roc-native-windows/docs/spec-runner.adoc` (`expect-progress`)
- https://developer.apple.com/documentation/appkit/nsprogressindicator
- https://developer.apple.com/documentation/appkit/nsprogressindicator/style-swift.enum
