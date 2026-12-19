---
title: Polish stopwatch into a stopwatch and a timer
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [examples/stopwatch, docs/images/stopwatch.gif, docs/background.adoc, docs/specs.adoc, docs/examples.adoc, README.md, scripts/star.roc]
---

Stopwatch becomes the two things a person opens a clock app for: timing something with laps, and counting down to something. Today it is the stopwatch alone, 172 lines, and it reads well. It has no keys beyond Return on Start, it marks the fastest and slowest lap by colour alone (`examples/stopwatch/src/main.roc:97-101`), its state is `running : Bool` (`:14`), and its lap arithmetic sits in the view's module (`:116-137`). It has no icon and no README.

## What changes

Work that needs no new platform feature:

- A Timer tab beside Stopwatch (`Ui.tabs`). The user picks 1, 5, 10 or 25 minutes or types minutes and seconds, presses Start, and watches the time left over a progress bar. Pause holds it and Resume carries on. At zero the tab shows "Time's up" with Repeat. A time it cannot use, such as "90 seconds" typed into the minutes field, is refused with a sentence under the field.
- Keys through `Ui.shortcut` (`platform/Ui.roc:733-744`): Space starts and stops, L takes a lap, and Escape resets while stopped.
- "Fastest" and "Slowest" written beside the lap's time, so the marks do not depend on colour.
- `logic/` holds `Laps` (splits and marks from lap times), `Countdown` (a countdown as a state: `Idle`, `Running`, `Paused`, `Finished`, with the transitions as its functions) and `Clock` (formatting a time, and reading the minutes and seconds a user types).
- `assets/icon.png`, `macos.json`, a short `README.md`.
- Comments that explain why the interval exists only while a clock runs, why the countdown is a tag union with its transitions as functions, and what to change to add a third clock.

Stopwatch is the app for time and for telling the user something while they are elsewhere. It carries these features when they land:

| Feature | From |
|---|---|
| "Timer done" in Notification Center, with Repeat and +1 Minute | "Post notifications with the user's permission", "Deliver notification clicks and action buttons to the app" |
| A chime at zero | "Play short sounds over the playback session" |
| A stepper for the minutes | "Add Ui.stepper and Ui.level_indicator" |
| A switch that turns the chime off | "Play short sounds over the playback session" adds the chime and its setting; "Add Ui.toggle_switch, Ui.radio_group and a mixed state for checkboxes" makes the setting a switch. The second of those two to land writes the switch. This issue builds the Timer tab with no chime and no setting |
| The running time in the menu bar with Start, Lap and Reset, and the controls in a popover under it; the window hidden on close while a clock runs | "Show a status item with a menu in the menu bar", "Show a popover from a status item", "Hide a window without closing it, and show it again" |
| The readout in a packaged monospaced face | "Use packaged fonts in text" |
| Specs that move the clock past a countdown's end | "Fire due timers when a spec's clock advances, and run chosen effects live" |

It keeps its Dock icon and its window. The desktop area's `examples/clipboard-history` is not added: the status item and its popover have their use here, and an app with no Dock icon that opens at login has no honest home among the examples, so those two issues ship with the fixture `tests/apps/menubar`.

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does. The earlier of the two covers itself in its fixture, and both say so.

## Host work

None.

## Modelling

Quint: none here. The notification issues own the model of a notification's life.

roc-star, over `logic/`:

- `examples/stopwatch/tests/star/correctness.roc`: a model of `Countdown` over the events start, tick, pause, resume, repeat and reset, searched to a depth that reaches `Finished`, with these rules: the time left never rises while running, never changes while paused, is never negative, and `Finished` is reached exactly when it is zero. As fuzz targets: the splits of any rising list of lap times sum to the last time; with two or more distinct splits exactly one lap is `Fastest` and one is `Slowest`; `Clock.parse(Clock.format(ms))` is `ms` rounded to the hundredth; `Clock.parse` answers a time or an error for any text.
- `examples/stopwatch/tests/star/perf.roc`: `Laps.splits` over 250 to 8,000 laps, `max_growth: NLogN`, since it sorts.

## Tests

`initial`, `start-stop-reset` and `reload` stay and are re-recorded. New specs: `timer` (a one-minute countdown run to zero on the spec's clock), `timer-pause`, `timer-refused` (a time it cannot use), and `keyboard`. Timers are the spec runner's, so no spec waits in real time. `demo.scm` follows the manual's how-to.

## Documentation

- `examples/stopwatch/README.md`, new and short: what the app is for, its picture, the two commands that run it, a link to the how-to.
- `docs/background.adoc`: a new section, "Run something on a timer" (how-to), written against Stopwatch: the interval that runs only while a clock does (`examples/stopwatch/src/main.roc:76-80`), and the countdown as a state in `logic/Countdown.roc`. A Mermaid state diagram of `Idle`, `Running`, `Paused` and `Finished` sits beside it.
- `docs/specs.adoc`, "Effects" (reference): its sentence on timers links to the `timer` spec as the worked case.
- `docs/examples.adoc` (reference): the app's row, with what it is for, its keys and a link to the how-to.
- `README.md`: the tile is re-recorded.
- Release notes: "Stopwatch has a countdown timer, keys and a README."

## Examples

This is the example, Stopwatch (`examples/stopwatch`). Its code teaches time: an interval that runs only while it is needed, and a machine's states written as a tag union. The desktop and media drafts that add the notification and the chime describe a countdown "on a second tab"; this issue builds that tab, so they add only their own effect and its comments.

## References

- `examples/stopwatch/src/main.roc`; `docs/apps.adoc` today, "Effects" (how a spec drives timers).
- roc-star: "Model a state machine" (`docs/modelling.adoc`), for the `Countdown` model.
