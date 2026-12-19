---
title: Polish counter into the smallest complete app
area: examples
kind: docs
size: S
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Add Grants and refuse services an app did not declare"]
needs_roc_signals_release: no
touches: [examples/counter, cli/Bundle.roc (regenerated), docs/images/counter.gif, docs/images/counter.png, docs/first-app.adoc, docs/examples.adoc, README.md]
---

Counter stays what it is, a tally counter in one module, and gains what a finished app has: an icon, a README, keyboard shortcuts, a zero floor, and `grants`. It is the first listing in `README.md` and the app `init --simple` writes, so it is the first code many authors read. Today `examples/counter/src/main.roc` is 31 lines with three buttons, no icon, no README, no `grants`, and no way to count from the keyboard. Its window is titled "counter", the process name (`host/app/App.swift`).

## What changes

Counter is for counting things by hand: people through a door, laps, stitches. That purpose sets its limits. It stays one `src/main.roc` under 60 lines, with no store, no effect, and no `logic/` package, because the listing in the repository's `README.md` has to fit on a screen.

Work that needs no new platform feature:

- Header and grants: `app [main, grants] { pf: platform "../../../platform/main.roc" }` with `grants : Grants.Config` and `grants = Grants.none` (checked with `expect Grants.check(grants) == Ok({})`).
- `assets/icon.png`, a 1024 by 1024 PNG tally mark.
- Floor at zero: state becomes `U64` (`Engine.state(0.U64, view)`), the minus button sets `enabled: count.signal().map(|n| n > 0)`, and decrement uses `decrement : U64 -> U64` (`|n| if (n == 0) 0 else n - 1`) so neither a click nor a key can underflow or produce a negative tally.
- Keys with `Ui.shortcut` and `Ui.plain_key` (`platform/Ui.roc`, `shortcut`, `command`, `plain_key`): `ArrowUp` or `=` adds one, `ArrowDown` or `-` calls `decrement`, and `Ui.command("0")` resets to `0`. The window has no text field, so plain keys take nothing from a focused control.
- `README.md` (at most 40 lines): what a tally counter is for in its first sentence without naming platform APIs, the PNG still `docs/images/counter.png`, the run and test commands, and a link to `docs/first-app.adoc` ("Write an app").
- Comments for a first reader: top-level `##` doc comments on `main`, `grants`, `view`, and `decrement`, explaining the state, the view built once, why the count stops at zero, and which line to change to add a key or step size.

It takes later features only where every app needs them: the window's title and size limits from `Ui.window`, the standard menu bar (`App`, `File`, `Edit`, `View`, `Window`, `Help`), and tooltips on its icon buttons from `Ui.tooltip`. Nothing else lands here. A feature that needs a store or an effect belongs in another app.

Each of those uses is written by whichever lands second, this issue or the feature's. The spec of the standard menu bar runs in `tests/apps/menus`; Counter records no menu spec.

## Host work

None.

## Modelling

Quint: none. No host state machine changes.

roc-star: none, and no `logic/` package. Counter is the single entry in `Repo.single_module_examples`, and its `expect`s (`decrement(0) == 0`, `decrement(3) == 2`, `Grants.check(grants) == Ok({})`) run under `roc test` in the `test` stage.

## Tests

- `increment`, `reset`, and `work` stay, with their dumps re-recorded for the disabled minus button at `0`; at least one spec stays portable (no `(renderer metal)`), accepted by `Spec.portable`.
- `work` keeps its bounds on a click's turns and allocations (`examples/counter/tests/specs/work.scm`): what a click costs is this app's promise to an author, so the spec belongs here.
- `keyboard.scm` is new: counts up with `ArrowUp` and `=`, decrements with `ArrowDown` and `-`, verifies pressing `-` at `0` keeps `"0"` and the minus button disabled, and resets from `3` with `Command-0`.
- `demo.scm` follows the tutorial's steps, records `docs/images/counter.gif` (for root `README.md` only) and `docs/images/counter.png` via `(screenshot ...)` (for `examples/counter/README.md` and `docs/first-app.adoc`, since `roc-docs` rejects GIFs).
- If `examples/counter` changes how `init --simple` embeds its scaffold in `cli/Bundle.roc` (or `cli/Init.roc`), regenerate with `blueprint run check -- tool --update`.

## Documentation

- `examples/counter/README.md`, new and at most 40 lines: what a tally counter is for, `docs/images/counter.png`, the commands that run and test it (`roc run` / `roc test`), and a link to `docs/first-app.adoc`.
- `docs/first-app.adoc` (tutorial): revised against the new module (using `# tag::...[]` includes) and gains the step that adds a keyboard shortcut, with `// spec: examples/counter/tests/specs/keyboard.scm`.
- `docs/examples.adoc` (reference): Counter's row with purpose, keys (`Up`, `=`, `Down`, `-`, `Cmd-0`), what its code teaches, and a link to `docs/first-app.adoc`.
- `README.md`: the listing is the new module; the tile shows `docs/images/counter.gif` and links to `examples/counter/README.md`.
- Release notes: "Counter has an icon, a README, keyboard shortcuts, and `grants`."

## Examples

This is the example, Counter (`examples/counter`). Its code teaches the whole of a first app in one module: a piece of state, `grants`, a view built once, actions that change the state, and keys. A reader who has finished it can read any other example's `src/main.roc`.

## Decisions

- **Keep Counter as a single-module example without `macos.json` or `tests/star/`**: Counter stays listed in `Repo.single_module_examples` so its source remains under 60 lines and fits in the root `README.md`. Like `examples/starter`, `examples/counter` tracks no `macos.json` because `init --simple` writes one for a new project and `release -- archive` generates one for the archived copy.
- **Clamp count at `0` with `U64` instead of signed `I64`**: A tally cannot be negative; clamping at `0` in `decrement` and disabling the minus button when `count == 0` eliminates negative states and makes the boundary clear to new authors.
- **Separate PNG still from README GIF**: Use `docs/images/counter.png` in `examples/counter/README.md` and `docs/first-app.adoc` (`roc-docs` only supports PNG), keeping `docs/images/counter.gif` exclusively for the root `README.md` grid.

## Acceptance Criteria

- [ ] `examples/counter/src/main.roc` stays under 60 lines, exports `main` and `grants = Grants.none`, clamps state at `0` (`U64`, minus disabled at `0`), wires `ArrowUp`/`=`/`ArrowDown`/`-`/`Command-0` shortcuts, and includes `##` doc comments and `expect`s verifying `decrement` at `0` and `Grants.check(grants)`.
- [ ] `examples/counter/assets/icon.png` is a valid 1024x1024 PNG, and `examples/counter/README.md` is at most 40 lines linking to `docs/first-app.adoc` and displaying `docs/images/counter.png`.
- [ ] `examples/counter` passes `Repo.example_problems` (as a `Repo.single_module_examples` scaffold) and is removed from `Repo.examples_below_bar` if ready.
- [ ] `increment`, `reset`, `work`, `keyboard`, and `demo` specs pass under `blueprint run check -- examples` (at least one portable spec), with `docs/images/counter.gif` and `docs/images/counter.png` refreshed.
- [ ] `docs/first-app.adoc`, `docs/examples.adoc`, and `README.md` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.
- [ ] `blueprint run check` passes.

## References

- Windows precedent (`roc-native-windows`): `examples/counter/README.md`, `examples/counter/scaffold.txt`, `docs/get-started.adoc` (`init --simple`).
- This repository: `examples/counter/src/main.roc`, `platform/Ui.roc` (`shortcut`, `command`, `plain_key`), `cli/Init.roc`, `scripts/src/Repo.roc`.
