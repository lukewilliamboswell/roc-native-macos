---
title: Polish counter into the smallest complete app
area: examples
kind: docs
size: S
depends_on: ["Set the bar for examples and check its layout rules in the gate"]
needs_roc_signals_release: no
touches: [examples/counter, cli/Bundle.roc (regenerated), docs/images/counter.gif, docs/first-app.adoc, docs/examples.adoc, README.md]
---

Counter stays what it is, a tally counter in one module, and gains what a finished app has: an icon, a README, keys and names for its buttons. It is the first listing in `README.md` and the app `init --simple` writes, so it is the first code many authors read. Today it is 31 lines with three buttons (`examples/counter/src/main.roc:25-27`), no icon, no README and no way to count from the keyboard. Its window is titled "counter", the process name (`host/App.swift:29`).

## What changes

Counter is for counting things by hand: people through a door, laps, stitches. That purpose sets its limits. It stays one `src/main.roc` under 60 lines, with no store, no effect and no `logic/` package, because the listing in the repository's `README.md` has to fit on a screen.

Work that needs no new platform feature:

- `assets/icon.png`, a 1024 by 1024 tally mark.
- Keys with `Ui.shortcut` and `Ui.plain_key` (`platform/Ui.roc:733-744`): Up Arrow or `=` adds one, Down Arrow or `-` takes one away, Command-0 resets. The window has no text field, so plain keys take nothing from a focused control.
- The count stops at zero. A tally is never negative, and the minus button is disabled at zero.
- `README.md`, the short front door the bar describes, linking to the manual's "Write an app".
- Comments for a first reader. The module on the `init-simple` branch already explains the state, the view and an action; the keys and the floor at zero each get a comment that says why and what to change.
- A `keyboard` spec that counts to three and resets with keys alone.

It takes later features only where every app needs them: the window's title from "Add Ui.window to set a window's title, size limits and starting placement", the standard menu bar from "Give every app the standard App, File, Edit, View, Window and Help menus", and tooltips on its icon buttons from "Add Ui.tooltip, Ui.link and a help button". Nothing else lands here. A feature that needs a store or an effect belongs in another app.

Each of those uses is written by whichever lands second, this issue or the feature's. The spec of the standard menu bar itself runs in the fixture `tests/apps/menus`; Counter records no menu spec.

## Host work

None.

## Modelling

Quint: none. No host state machine changes.

roc-star: none, and no `logic/` package. The app's one decision is `n + 1`. Counter is the single entry in `Repo.single_module_examples`, and its `expect`s (the count never goes below zero) run under `roc test`.

## Tests

`increment`, `reset` and `work` stay, with their dumps re-recorded for the disabled minus button. `work` keeps its bounds on a click's turns and allocations (`examples/counter/tests/specs/work.scm`): what a click costs is this app's promise to an author, so the spec belongs here. `keyboard` is new. `demo.scm` follows the tutorial's steps.

## Documentation

- `examples/counter/README.md`, new and short: what a tally counter is for, its picture, the two commands that run it, a link to "Write an app".
- `docs/first-app.adoc` (tutorial): it already walks through the counter; it is revised against the new module and gains the step that adds a key.
- `docs/examples.adoc` (reference): the app's row, with what it is for, its keys and a link to the how-to.
- `README.md`: the listing is the new module; the tile links to the example's README.
- Release notes: "Counter has an icon, a README and keys. `init --simple` writes them."

## Examples

This is the example, `examples/counter`. Its code teaches the whole of a first app in one module: a piece of state, a view built once, actions that change the state, and keys. A reader who has finished it can read any other example's `src/main.roc`.

## References

- roc-native-windows: `examples/counter/README.md`, `examples/counter/scaffold.txt`, `docs/apps.adoc:57-59` (`init --simple`).
- This repository: commit `150b707` on the `init-simple` branch ("Add `init --simple`, which writes the counter example").
