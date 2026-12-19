---
title: Add Ui.empty for a branch that shows nothing
area: controls
kind: feature
size: S
depends_on: []
needs_roc_signals_release: no
touches: [platform/Ui.roc, docs/ui.adoc, docs/develop.adoc, docs/search-config.tsv, examples/starter, tests/apps/surface, tests/apps/workers, tests/apps/files, cli/Bundle.roc]
---

An author writes `Ui.empty()` for the branch of an `Engine.when` or a `match` that shows no element. Today there is no such builder in `platform/Ui.roc` (the builder table at `platform/Ui.roc:29-53` has none), so every app writes `Engine.text("")` and has to know that the host leaves an empty text out. The examples and test screens do this in 18 places across `examples/starter`, `tests/apps/surface` (formerly `examples/visualizer`), `examples/workers` (`tests/apps/workers`), and `examples/file-inspector` (`tests/apps/files`), plus `docs/ui.adoc:423` (for example `examples/starter/src/Player.roc:118`).

## Proposed API

```roc
## Nothing: an empty element for a branch of `Engine.when` or `match` that
## shows no view. Takes no layout space in a stack, and `box`, `overlay`,
## `hover`, and `tooltip` skip it.
empty : () -> Elem(ctx)
empty = || Engine.text("")
```

```roc
Engine.when(cells.busy.signal(), || Ui.text("Working", {}), || Ui.empty())
```

The builder takes `()` (zero arguments, never `{}`) and matches the Windows builder (`roc-native-windows/platform/Ui.roc:572-575`, `roc-native-windows/platform/FluentLayout.roc:414-415`).

## Host work

None. The host already treats an empty text node (`node.kind == .text && node.text.isEmpty`, `name == nil`) as absent across every container:

- Stacks (`ui-vstack`, `ui-hstack`, `ui-form`, `ui-row`, `ui-scroll`): `arrange` (`host/window/Views.swift`, `host/elements/StackKind.swift` after the `ElementKind` split) skips `.text` children with `child.text.isEmpty`, so `Ui.empty()` adds no arranged subview and contributes no spacing gap.
- Boxes (`ui-box`): `refresh` (`Surface.hold`) selects the first child with `name != nil`, so `Ui.box({}, Ui.empty())` holds `nil` and draws an empty padded box without crashing.
- Overlays (`ui-overlay`): `refresh` (`Overlay.hold`) filters `children.filter { $0.name != nil }`, so an `Ui.empty()` foreground leaves the background alone without drawing an overlay view.
- Viewless wrappers (`ui-hover`, `ui-tooltip`): `shownNode` (`host/window/Hover.swift`) skips children with `name == nil`, returning `nil` when wrapping `Ui.empty()`.
- Dumps (`host/driver/Dump.swift`): `form` filters `children.filter { $0.name != nil }`, omitting `Ui.empty()` from window dumps.

No element name, attribute, event, or `host/interfaces.json` catalog symbol is added.

## Modelling

Quint: none. The change adds no host code, so there is no host state machine to model.

roc-star: none. The builder returns one constant element with no input, so there is nothing to generate and no input-dependent cost.

## Tests

The node the engine sends (`Engine.text("")`) is unchanged, so no recorded dump changes and every existing spec passes without `--update`.

- Add a top-level `expect` (with a `##` doc comment) in `platform/Ui.roc` verifying `Ui.empty()` constructs an element without failing.
- Update all 18 `Engine.text("")` call sites across `examples/starter` (11 sites in `Player.roc`, `Words.roc`, `Editor.roc`, and `Widgets.roc`), `tests/apps/surface` (3 sites), `examples/workers` / `tests/apps/workers` (2 sites), and `examples/file-inspector` / `tests/apps/files` (2 sites).
- Run `blueprint run check` (`test`, `examples`, `fixtures`, `tool`, `bundle`, `manual`) with zero dump updates.

## Documentation

- `docs/ui.adoc`, "Builders" (reference): add a row for `empty : () -> Elem(ctx)` stating that it takes no room in a stack and is skipped by `box`, `overlay`, `hover`, and `tooltip`. Replace `Engine.text("")` in the "Overlays" example (`docs/ui.adoc:423`) with `Ui.empty()`.
- `docs/develop.adoc`, "Recover from common mistakes" (how-to): add an item explaining that a conditional branch showing nothing returns `Ui.empty()` (linking to `docs/ui.adoc#Ui.empty`).
- `docs/search-config.tsv`: add a `term` row indexing `Ui.empty` (`Ui/#Ui.empty`).
- Release notes: "`Ui.empty()` is the element for a branch that shows nothing."

## Examples

Home: Music (`examples/starter`). Eleven of the 18 empty-branch sites are in four of its files (`Player.roc:79, 118, 129, 164`, `Words.roc:43, 113`, `Editor.roc:46, 250, 254, 415`, `Widgets.roc:48`), and each becomes `Ui.empty()`. Because `macos.roc init` scaffolds Music, regenerate `cli/Bundle.roc` with `blueprint run check -- tool --update`.

A reader sees at a glance that an omitted branch is intentional (`Ui.empty()`), whereas `Engine.text("")` looks like a placeholder string left blank.

The remaining seven sites are in `tests/apps/surface/src/main.roc` (`:67, :80, :210`) and in `workers` (`:193, :262`) and `file-inspector` / `files` (`:77, :140`) at whichever path (`examples/` or `tests/apps/`) those screens occupy when this lands. No README changes.

## Decisions

- **Implement `Ui.empty()` as `Engine.text("")`**: Keep the existing engine text-empty representation rather than introducing a new `ui-empty` wire element, avoiding unnecessary host view/kind dispatch while preserving identical dumps and layout behavior.

## Acceptance Criteria

- [ ] `platform/Ui.roc` exports `empty : () -> Elem(ctx)` implemented as `Engine.text("")` with a contract `##` doc comment and a `##`-documented top-level `expect`.
- [ ] All 18 `Engine.text("")` empty-branch call sites in `examples/starter` (11), `tests/apps/surface` (3), `workers` (2), and `file-inspector`/`files` (2) are replaced with `Ui.empty()`.
- [ ] `cli/Bundle.roc` is regenerated with `blueprint run check -- tool --update` after updating `examples/starter`.
- [ ] `docs/ui.adoc`, `docs/develop.adoc`, and `docs/search-config.tsv` are updated cleanly (`blueprint run check -- manual` and `blueprint run docs` pass).
- [ ] `blueprint run check` passes with zero recorded spec dump changes.

## References

- `roc-native-windows/platform/Ui.roc:572-575`
- `roc-native-windows/platform/FluentLayout.roc:414-415`
