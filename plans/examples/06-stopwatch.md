---
title: Polish stopwatch into a stopwatch and a timer
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Check pure Roc with roc-star correctness and performance suites", "Add Grants and refuse services an app did not declare", "Take roc-signals engine 0.10.0 and own the platform's services"]
needs_roc_signals_release: no
touches: [examples/stopwatch, docs/images/stopwatch.gif, docs/images/stopwatch.png, docs/background.adoc, docs/specs.adoc, docs/test.adoc, docs/examples.adoc, README.md, scripts/star.roc]
---

Stopwatch becomes the two things a person opens a clock app for: timing something with laps, and counting down to something. Today `examples/stopwatch/src/main.roc` is 172 lines with only the stopwatch, no keys beyond Return on Start, fastest and slowest laps marked by colour alone, `running : Bool` state, lap arithmetic inside the view module, no `grants`, no `macos.json`, no icon, and no README.

## What changes

Work that needs no new UI builder beyond engine 0.10.0:

- Header and grants: `app [main, grants]` with `grants = Grants.none` (checked with `expect Grants.check(grants) == Ok({})`).
- Replace `running : Bool` with `WatchState : [Stopped, Running]` and add `ActiveTab : [Stopwatch, Timer]`.
- Timer tab beside Stopwatch (`Ui.tabs`): preset buttons (`1`, `5`, `10`, `25` minutes) plus editable minutes and seconds inputs, Start, Pause, Resume, Reset, and a progress bar (`Ui.progress`). At zero, the tab shows `"Time's up"` with Repeat. Invalid duration input (such as `"90 seconds"`, negative numbers, empty fields, or `seconds >= 60`) is refused with a sentence under the field (`"Enter minutes (0–999) and seconds (0–59)."`).
- Keyboard shortcuts via `Ui.shortcut` (`platform/Ui.roc`): Space starts and stops the active clock (when no duration text field is focused), `L` records a lap in Stopwatch, and `Escape` resets while stopped.
- `"Fastest"` and `"Slowest"` labels shown beside the lap time so extremes never depend on colour alone.
- `Engine.Rows`: lap list rendering uses `Engine.Rows.from_list(laps, |lap| lap.number.to_str())` (via `Engine.each`) with unique monotonic lap numbers (`1..`).
- `logic/main.roc` (`package [Laps, Countdown, Clock] {}`, zero `pf.` imports):
  - `logic/Laps.roc`: `Mark : [Fastest, Slowest, Ordinary]`, `Lap := { number : U64, at_ms : U64, split_ms : U64, mark : Mark }`, `splits : List(U64) -> List(Lap)` (handles unsorted or duplicate lap timestamps safely by clamping deltas at `0`).
  - `logic/Countdown.roc`: `Countdown :: [Idle(U64), Running({ remaining_ms : U64, target_ms : U64 }), Paused({ remaining_ms : U64, target_ms : U64 }), Finished(U64)]` with pure transitions `idle`, `set_target`, `start`, `tick : Countdown, { delta_ms : U64 } -> Countdown` (saturates at `0` and transitions to `Finished` at `0`), `pause`, `resume`, `repeat`, `reset`, and `remaining_ms`. Non-positive or non-monotonic clock deltas (`at_ms <= last_ms`) produce `delta_ms = 0` so `remaining_ms` never increases during `tick`.
  - `logic/Clock.roc`: `format : U64 -> Str` (`m:ss.cc`), `parse_duration : { minutes : Str, seconds : Str } -> Try(U64, [Empty, NonNumeric(Str), Negative, SecondsOutOfRange, ZeroDuration, Overflow])` (caps at `999` minutes `59` seconds, rejects leading/trailing garbage and `0:00`).
- `assets/icon.png` (1024x1024 PNG), `macos.json` (naming the app `"Stopwatch"`), and `README.md` (at most 40 lines).
- Top-level `##` doc comments explaining why the 47 ms interval runs only while a clock is `Running` (using `Engine.Milliseconds.from_u32` or literal `47`), why `Countdown` is a closed tag union with module-owned transitions, and where to add a third clock mode.

Stopwatch is the app for time and for telling the user something while they are elsewhere. It carries these features when they land:

| Feature | From |
|---|---|
| `"Timer done"` in Notification Center, with Repeat and `+1 Minute` | "Post notifications with the user's permission", "Deliver notification clicks and action buttons to the app" |
| A chime at zero (`Grants.audio`) and a switch that turns it off | "Play short sounds over the playback session", "Add Ui.toggle_switch, Ui.radio_group and a mixed state for checkboxes" |
| A stepper for the minutes | "Add Ui.stepper and Ui.level_indicator" |
| The running time in the menu bar with Start, Lap, and Reset, popover controls, and window hidden on close while running | "Show a status item with a menu in the menu bar", "Show a popover from a status item", "Hide a window without closing it, and show it again" |
| The readout in a packaged monospaced face | "Use packaged fonts in text" |
| Specs that advance the clock past a countdown's end | "Fire due timers when a spec's clock advances, and run chosen effects live" |

It keeps its Dock icon and its window. An app with no Dock icon that opens at login lives in `tests/apps/menubar`.

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does.

## Host work

None.

## Modelling

Quint: none here. The notification issues own the model of a notification's life.

roc-star, over `logic/` (registered in `scripts/star.roc`):

- `examples/stopwatch/tests/star/correctness.roc`:
  - `Model` state machine over `Countdown` (`start`, `tick`, `pause`, `resume`, `repeat`, `reset`, `set_target`), searched to a depth reaching `Finished`: `remaining_ms` never rises while `Running`, never changes while `Paused`, is never negative (bounded by `target_ms`), and `Finished` holds exactly when `remaining_ms == 0`.
  - Fuzz targets: splits of any non-decreasing list of lap times sum to the last timestamp; with two or more distinct splits at least one `Fastest` and one `Slowest` exist and no `Fastest` exceeds any `Slowest`; `Clock.parse_duration` never crashes on arbitrary strings and rejects `seconds >= 60`, negatives, `0:00`, and overflow; `Clock.format` produces valid `m:ss.cc` for any `0..=60_000_000` ms.
- `examples/stopwatch/tests/star/perf.roc`: `Laps.splits` over 250 to 8,000 laps, `max_growth: NLogN` (since it sorts laps newest-first), with `expect` output count bounds.

## Tests

- `initial`, `start-stop-reset`, and `reload` stay and are re-recorded (`Fastest`/`Slowest` text labels, Timer tab).
- New specs: `timer` (one-minute countdown run to zero via the spec runner's deterministic timer ticks), `timer-pause` (pause and resume), `timer-refused` (invalid minutes/seconds input shows refusal sentence and disables Start), and `keyboard` (`Space`, `L`, `Escape`). Specs use the spec runner's clock and never wait in real time; at least one spec stays portable (`Spec.portable`).
- `demo.scm` follows the manual's how-to and records `docs/images/stopwatch.gif` (root `README.md` only) and `docs/images/stopwatch.png` via `(screenshot ...)` (`examples/stopwatch/README.md` and `docs/background.adoc`).

## Documentation

- `examples/stopwatch/README.md`, new and at most 40 lines: what the app is for, `docs/images/stopwatch.png`, run/test commands, and link to `docs/background.adoc`.
- `docs/background.adoc`: new section `[#run-on-a-timer]`, `"Run something on a timer"` (how-to, `// spec: examples/stopwatch/tests/specs/timer.scm`), including code from `examples/stopwatch/src/main.roc` and `logic/Countdown.roc`, explaining the conditional interval (`Engine.watch_latest`) and state transitions, alongside a Mermaid state diagram of `Idle`, `Running`, `Paused`, and `Finished`.
- `docs/specs.adoc`, `"Effects"` (reference) and `docs/test.adoc`, `"Test something that waits"`: link to `examples/stopwatch/tests/specs/timer.scm` as the worked timer example.
- `docs/examples.adoc` (reference): Stopwatch row with purpose, keys (`Space`, `L`, `Esc`, `Return`), what its code teaches, and link to `docs/background.adoc`.
- `README.md`: Stopwatch tile re-recorded (`docs/images/stopwatch.gif`).
- Release notes: "Stopwatch has a countdown timer, accessible lap labels, keyboard shortcuts, a `logic/` package, and a README."

## Examples

This is the example, Stopwatch (`examples/stopwatch`). Its code teaches time: an interval that runs only while needed, and a countdown state machine as an opaque closed tag union.

## Decisions

- **Replace `running : Bool` with `WatchState : [Stopped, Running]` and opaque `Countdown`**: Follow the Roc Style Guide so illegal countdown states (such as `Finished` with non-zero time left, or negative remaining time) cannot be constructed outside `logic/Countdown.roc`.
- **Use `NLogN` ceiling for `Laps.splits` in `tests/star/perf.roc`**: `Laps.splits` sorts laps newest-first after computing splits, so `NLogN` matches the algorithm cleanly without requiring unnecessary rewrites.

## Acceptance Criteria

- [ ] `examples/stopwatch/logic/{Laps,Countdown,Clock}.roc` (zero `pf.` imports) implement `Countdown` state machine transitions, duration parsing with refusal errors, and lap split calculation with `##`-documented `expect`s.
- [ ] `examples/stopwatch/src/main.roc` exports `grants = Grants.none`, uses `WatchState : [Stopped, Running]` and `ActiveTab : [Stopwatch, Timer]`, renders Timer tab and `"Fastest"`/`"Slowest"` text labels, wires `Space`/`L`/`Escape`, and keys rows via `Engine.Rows.from_list`.
- [ ] `examples/stopwatch/{macos.json,README.md,assets/icon.png}` pass `Repo.example_problems` (README <= 40 lines, icon 1024x1024 PNG), and `stopwatch` is removed from `Repo.examples_below_bar` if ready.
- [ ] `examples/stopwatch/tests/star/correctness.roc` (including the `Countdown` `Model` machine) and `perf.roc` (`max_growth: NLogN` for `Laps.splits` over 250..8,000 laps) pass under `scripts/star.roc` and `macos.roc star`.
- [ ] Specs `initial`, `start-stop-reset`, `reload`, `timer`, `timer-pause`, `timer-refused`, `keyboard`, and `demo` pass under `blueprint run check -- examples` (at least one portable spec), refreshing `docs/images/stopwatch.{gif,png}`.
- [ ] `docs/background.adoc`, `docs/specs.adoc`, `docs/test.adoc`, `docs/examples.adoc`, and `README.md` are updated and pass `blueprint run check -- manual`, `blueprint run docs`, and `blueprint run check`.

## References

- This repository: `examples/stopwatch/src/main.roc`, `platform/Ui.roc`.
- roc-star: `docs/modelling.adoc` ("Model a state machine").
