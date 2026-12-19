---
title: Add Ui.split for two panes with a divider the user drags
area: collections
kind: feature
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/Split.swift, host/window/Views.swift, host/window/Frames.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, models/split_panes.qnt, tests/star/collections, tests/apps/builders, host/tests/SplitPanesModelTests.swift]
---

An app author can place two panes side by side or stacked vertically with a draggable divider, and optionally collapse either pane. Today `examples/contacts` hardcodes `width: Fixed(300)` on its list (`examples/contacts/src/main.roc`), so users cannot resize panes.

## Proposed API

```roc
## Orientation of a split's divider.
SplitAxis : [SideBySide, Stacked]

## Thickness and style of a split's divider (NSSplitView.DividerStyle).
SplitDivider : [Thin, Thick, PaneSplitter]

## Which pane of a split is hidden, if either.
SplitCollapse : [Expanded, FirstCollapsed, SecondCollapsed]

## The two panes of a `Ui.split`.
SplitPanes(ctx) : {
	primary : Elem(ctx),
	secondary : Elem(ctx),
}

## Two panes and a divider. Sizes are points along the split's axis and
## bound `primary` and `secondary`.
SplitProps(ctx) := {
	axis : SplitAxis ?? SideBySide,
	opening_primary : U32 ?? 260,
	min_primary : U32 ?? 140,
	min_secondary : U32 ?? 180,
	divider : SplitDivider ?? Thin,
	remember : [Forget, Remember(Str)] ?? Forget,
	collapsed : Signal(ctx, SplitCollapse) ?? Engine.const(Expanded),
	on_collapse : [Ignored, Handled(HandlerOf(ctx, SplitCollapse))] ?? Ignored,
	width : Length ?? Fill,
	height : Length ?? Fill,
}

split : SplitProps(ctx), SplitPanes(ctx) -> Elem(ctx)
```

```roc
Ui.split(
	{ opening_primary: 300, remember: Remember("contacts-split") },
	{
		primary: Ui.table_list({ width: Fill }, cells.contacts, { query, plan }, row),
		secondary: detail,
	},
)
```

Passing `{ primary, secondary }` keeps `Ui.split` at two arguments and prevents accidentally swapping two `Elem(ctx)` parameters (`R-A3`).

For Windows precedent, `roc-native-windows/platform/Ui.roc:635-658` and `:674-706` offer `split_pane` (`initial_primary`) and `controlled_split_pane` (`SplitValue` signal/handler). Here `opening_primary` follows `opening_height`, AppKit owns divider coordinates via `remember`, and the app controls only `SplitCollapse`.

## Wire encoding (`platform/ListWords.roc`)

- `split_axis_word : SplitAxis -> Str`: `SideBySide` -> `"side-by-side"`, `Stacked` -> `"stacked"`.
- `split_divider_word : SplitDivider -> Str`: `Thin` -> `"thin"`, `Thick` -> `"thick"`, `PaneSplitter` -> `"pane-splitter"`.
- `split_collapse_word : SplitCollapse -> Str`: `Expanded` -> `"expanded"`, `FirstCollapsed` -> `"first"`, `SecondCollapsed` -> `"second"`.
- `parse_split_collapse : Str -> Try(SplitCollapse, [BadSplitCollapse(Str)])`.
- `Ui.split` rejects `Remember("")` at construction (`crash "Ui.split: remember name must not be empty"`).

## Host work

Add `ui-split` (`SplitBox` in `host/elements/Split.swift`, subclass/wrapper over `NSSplitView`). A `ui-split` must have exactly `2` element children (`primary` at index 0, `secondary` at index 1); `0`, `1`, or `>= 3` children is a `fatal` error naming the split and child count.

- Layout & constraints:
  - `axis` sets `splitView.isVertical = (axis == "side-by-side")`. `divider` sets `dividerStyle`.
  - Each arranged subview wraps its child view pinned to all four edges. Minimum size constraints (`>= min_primary` / `>= min_secondary`) use priority `490` (below `NSLayoutConstraint.Priority.windowSizeStayPut` / `500`), so narrowing a window below `min_primary + min_secondary + dividerThickness` clamps cleanly without unsatisfiable Auto Layout conflicts or negative frame widths.
  - Primary pane gets higher holding priority (`251` vs `250`) so window resizes expand/shrink `secondary` first.
  - `opening_primary` is applied at most once via `setPosition(_:ofDividerAt:)` after the first layout gives the split a positive extent (`>= dividerThickness`), clamped to `[min_primary, max(min_primary, extent - dividerThickness - min_secondary)]`.
  - `remember: Remember(name)` sets `autosaveName` only when `Settings.current.specPath == nil`; an autosaved position wins over `opening_primary`.
  - `SplitBox` is flexible (not a fixed-size leaf), so `host/window/Frames.swift` skips frame-only placement and lets Auto Layout size it (same rule as `Box` / lists).
- Collapse state machine:
  - `collapsed` attribute (`"expanded"`, `"first"`, `"second"`; `fatal` on anything else): hides the named pane's arranged subview under `quiet = true`, restoring the other pane to fill, and restores the pane to its last position on `"expanded"`.
  - `splitView(_:canCollapseSubview:)` returns `true` only when `on_collapse` is `Handled`.
  - `splitViewDidResizeSubviews(_:)` (guarded by `!quiet && !host.applying`): if AppKit's collapse state differs from `collapsed`, dispatch `collapse` with `"expanded"`, `"first"`, or `"second"`, then re-apply `collapsed` after the turn (restoring immediately if `on_collapse` is `Ignored` or declined by the handler).

Dragging the divider emits zero engine turns (`AppKit` lays out panes directly). Everything runs on `@MainActor`. `NSSplitView` joins AppKit in `host/interfaces.json` with Apple documentation provenance.

## Modelling

Quint. Add `models/split_panes.qnt` (`module split_panes_rules`).

- State: `wants` (`Expanded` | `First` | `Second`), `actual` (`Expanded` | `First` | `Second`), `position`, `extent`, `minPrimary`, `minSecondary`, `dragging`, `saved`, `handled`.
- Actions: `beginDrag`, `dragTo`, `endDrag`, `engineSetCollapsed`, `resize`, `restoreSaved`, `finish`.
- Invariants:
  - `invActualIsEngine`: outside an active drag and after `finish`, `actual == wants`.
  - `invNoEcho`: programmatic collapse/restore never emits a `collapse` event.
  - `invUserCollapseNeedsHandler`: a drag cannot collapse a pane when `handled == false`.
  - `invPositionInBounds`: when both panes are expanded and `extent >= minPrimary + minSecondary`, `minPrimary <= position <= extent - minSecondary`; when `extent < minPrimary + minSecondary`, `0 <= position <= extent`.
  - `invOpeningOnce`: `opening_primary` applies at most once and never overwrites `saved`.
- Witness runs: `dragPastMinimumCollapsesTest`, `appKeepsPaneOpenTest`, `collapseDuringDragTest`, `resizeBelowMinimumsTest`.

Host replay test: `host/tests/SplitPanesModelTests.swift` replays traces and all four witnesses against `SplitBox` (`@MainActor`).

roc-star. `tests/star/collections/correctness.roc` adds `split-words` testing round-trip of `SplitAxis`, `SplitDivider`, and `SplitCollapse` and error handling on invalid words. Nothing scales with `N`, so no performance workload is added.

## Tests

Add `(drag-divider LOC POINTS)` (clamped as a user drag), `(expect-split LOC :primary N)`, and `(expect-split LOC :collapsed expanded|first|second)` with locator `(split K)` across `cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, and `host/driver/Spec.swift`. Dumps format `(split :axis side-by-side :primary 300 :collapsed expanded ...)`. `tests/apps/builders` covers side-by-side and stacked splits, dragging past minimum (clamped when `Ignored`, collapsed when `Handled`), button-driven collapse, narrowing below sum of minimums, and child count `!= 2` failure. Spec runs ignore `UserDefaults`.

## Documentation

- `docs/ui.adoc`, "Builders", "Props", and "Events" (reference): `SplitAxis`, `SplitDivider`, `SplitCollapse`, `SplitPanes`, `SplitProps`, `split`, `collapse` event, resize priority, and exact-2-children rule. Add new symbols to `docs/search-config.tsv`.
- `docs/windows.adoc` (how-to): start "Lay out a window in panes" with "Put a divider between two panes".
- `docs/architecture-views.adoc`, "Layout" and "The vocabulary on the wire" (explanation & reference): `Frames.swift` placement, constraint priorities, divider ownership, and `ui-split` wire attributes.
- `docs/specs.adoc` (reference): `(split K)`, `(drag-divider ...)`, `(expect-split ...)`, and dump fields.
- Release note: "`Ui.split` puts two panes either side of a divider the user drags."

## Examples

Home: Contacts (`examples/contacts`), integrated in `examples/12-contacts-window.md` once all six window builders land; here `tests/apps/builders` carries the standalone fixtures.

## Decisions

- Keep divider coordinates inside AppKit (`remember`) rather than in a Roc signal: Sending a turn per mouse-move during a drag adds needless work when AppKit already manages and persists divider positions natively.
- Keep `Ui.split` strictly two panes: Two panes keep `SplitCollapse` and `SplitProps` simple; three-pane layouts compose via nested `Ui.split` or `Ui.panes` (`12-sidebar-inspector.md`).

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `SplitAxis`, `SplitDivider`, `SplitCollapse`, `SplitPanes`, `SplitProps`, and 2-arg `split`; `platform/ListWords.roc` encodes/decodes them and rejects empty `Remember("")`.
- [ ] `host/elements/Split.swift` implements `ui-split` over `NSSplitView`, rejects child counts `!= 2` with `fatal`, clamps `opening_primary` and narrow-window constraints without Auto Layout conflicts, applies `remember` outside specs, syncs `collapsed` without echo, and passes `host/interfaces.json` audit (`NSSplitView`).
- [ ] `models/split_panes.qnt` passes `quint test` and `quint run --mbt` (all 5 invariants and 4 witnesses), and `host/tests/SplitPanesModelTests.swift` passes plain, ASan, and TSan runs.
- [ ] `tests/star/collections/correctness.roc` (`split-words`), `cli/Spec*.roc` + `scripts/src/Spec*.roc`, and `tests/apps/builders` split specs pass.
- [ ] `docs/ui.adoc`, `docs/windows.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc:635-706`, `roc-native-windows/platform/FluentLayout.roc:125-138`, `roc-native-windows/docs/ui.adoc` "Flyouts, tooltips, menus, and controlled split panes" (Windows precedent).
- `host/window/Frames.swift`, `https://developer.apple.com/documentation/appkit/nssplitview`, `https://developer.apple.com/documentation/appkit/nssplitviewdelegate`, `https://developer.apple.com/documentation/appkit/nssplitview/autosavename-swift.property`.
