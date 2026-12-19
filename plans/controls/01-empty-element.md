---
title: Add Ui.empty for a branch that shows nothing
area: controls
kind: feature
size: S
depends_on: []
needs_roc_signals_release: no
touches: [platform/Ui.roc, docs/ui.adoc, docs/develop.adoc, examples/starter, tests/apps/*/src, cli/Bundle.roc]
---

An author writes `Ui.empty()` for the branch of an `Engine.when` or a `match` that shows no element. Today there is no such builder in `platform/Ui.roc` (the builder table at `platform/Ui.roc:29-53` has none), so every app writes `Engine.text("")` and has to know that the host leaves an empty text out. The examples and the manual do this in 19 places, for example `examples/starter/src/Player.roc:118` and `docs/ui.adoc:423`.

## Proposed API

```roc
## Nothing: the branch of an `Engine.when` that shows no element. It takes
## no room in a stack, and a box or an overlay skips it.
empty : () -> Elem(ctx)
empty = || Engine.text("")
```

```roc
Engine.when(cells.busy.signal(), || Ui.text("Working", {}), || Ui.empty())
```

This is the Windows builder with the same name and the same body (`roc-native-windows/platform/Ui.roc:572-575`, `roc-native-windows/platform/FluentLayout.roc:414-415`).

## Host work

None. The host already treats an empty text node as nothing: a stack skips it when it arranges its children (`host/Views.swift:1007-1008`), a box holds its first named child (`host/Views.swift:970`), and an overlay takes only named children (`host/Views.swift:975-976`). No element name, attribute, event or catalog symbol is added.

## Modelling

Quint: none. The issue adds no host code, so there is no state machine to model.

roc-star: none. The builder is one constant element with no input, so there is nothing to generate and nothing whose cost grows.

## Tests

The node the engine sends is the same as before, so no recorded dump changes and every example's specs pass as they are. That is the test: the 18 call sites under `examples/` change and the gate stays green without `--update`.

## Documentation

- `docs/ui.adoc`, "Builders" (reference): a row for `empty`, saying it takes no room and that a box or an overlay skips it. The example under "Overlays" (`docs/ui.adoc:423`) uses it.
- `docs/develop.adoc`, "Recover from common mistakes" (how-to): one item, that a branch which shows nothing returns `Ui.empty()`.
- Release notes: "`Ui.empty()` is the element for a branch that shows nothing."

## Examples

Home: Music (`examples/starter`). 11 of the 18 uses of `Engine.text("")` as an empty branch under `examples/` are in four of its files, and each becomes `Ui.empty()`. Music is what `macos.roc init` writes, so a new author meets the builder in the first app they read. `cli/Bundle.roc` is regenerated with `blueprint run check -- tool --update`.

What a reader learns from the new code: that a branch which shows nothing says so. `Engine.text("")` reads as a text someone forgot to fill in.

The other seven uses are in the screens that become the fixtures `tests/apps/workers`, `tests/apps/files` and `tests/apps/surface`, and they change wherever those screens are when this lands. No README changes.

## References

- `roc-native-windows/platform/Ui.roc:572-575`
- `roc-native-windows/platform/FluentLayout.roc:414-415`
