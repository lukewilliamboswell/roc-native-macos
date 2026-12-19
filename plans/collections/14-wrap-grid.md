---
title: Add Ui.wrap and Ui.grid for content that flows onto new lines
area: collections
kind: feature
size: M
depends_on: ["Unit-test the Swift host in the check gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/Flow.swift, host/window/Views.swift, host/window/Frames.swift, host/driver/Dump.swift, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, docs/search-config.tsv, tests/star/collections, bench/grid, examples/contacts, tests/apps/builders, host/tests/FlowTests.swift]
---

An app author can lay out a run of tags that wraps onto new lines when a window narrows, and a grid of cards whose column count adapts to the available width. Today `Ui.hstack` never wraps: narrow windows squeeze or clip children (`Squeeze` in `platform/Ui.roc:66-68`), and grids require hardcoding nested stacks with fixed column counts (`bench/grid`).

## Proposed API

```roc
## Alignment of items along each wrapped line inside `Ui.wrap`.
WrapAlign : [Leading, Center, Trailing]

## Children in lines, leading to trailing, starting a new line when the
## next child does not fit. Each child keeps its own size.
WrapProps := {
	spacing_x : U32 ?? 8,
	spacing_y : U32 ?? 8,
	padding : Insets ?? Zero,
	align : WrapAlign ?? Leading,
	width : Length ?? Fill,
}

wrap : WrapProps, List(Elem(ctx)) -> Elem(ctx)

## How many columns a grid has: a fixed count (>= 1), or as many equal
## columns as fit with each at least `min_width` points wide (>= 1).
GridColumns : [FixedColumns(U32), AutoFill({ min_width : U32 })]

## Children in equal-width columns, filling the width, each line as tall
## as its tallest child.
GridProps := {
	columns : GridColumns ?? AutoFill({ min_width: 220 }),
	spacing_x : U32 ?? 8,
	spacing_y : U32 ?? 8,
	padding : Insets ?? Zero,
	width : Length ?? Fill,
}

grid : GridProps, List(Elem(ctx)) -> Elem(ctx)
```

```roc
Ui.wrap({ spacing_x: 6, spacing_y: 6 }, contact.tags.map(tag_chip))
```

Both keep the names, props, and defaults from `roc-native-windows/platform/Ui.roc:594-632` (`roc-native-windows/platform/FluentLayout.roc:422-444`), adding `align` on `Ui.wrap` for centered trailing lines.

## Wire encoding (`platform/ListWords.roc`)

- `wrap_align_word : WrapAlign -> Str`: `"leading"`, `"center"`, `"trailing"`.
- `grid_columns_word : GridColumns -> Try(Str, [ZeroColumnCount, ZeroMinWidth])`:
  - `FixedColumns(0)` -> `Err(ZeroColumnCount)`; `FixedColumns(n)` -> `Ok("fixed:" ++ n.to_str())`.
  - `AutoFill({ min_width: 0 })` -> `Err(ZeroMinWidth)`; `AutoFill({ min_width: w })` -> `Ok("auto-fill:" ++ w.to_str())`.
- `Ui.grid` crashes with `"Ui.grid: ..."` if `grid_columns_word` returns `Err(...)`.
- Decoders `parse_wrap_align` and `parse_grid_columns` for `tests/star/collections`.

## Host work

Add `ui-wrap` and `ui-grid` backed by one `NSView` subclass `Flow` (`host/elements/Flow.swift`, `isFlipped = true`), placing children directly by `frame` like framed stacks (`host/window/Frames.swift`).

- Pure layout algorithm (shared with `FlowTests.swift`):
  - Inputs: container `width`, `padding`, `spacingX`, `spacingY`, child sizes `(w, h)`, plus `align` (`wrap`) or `columns` (`grid`).
  - Clamp inner available width: `innerWidth = max(0.0, width - padding.leading - padding.trailing)`.
  - Empty child list: `0` frames, intrinsic height `padding.top + padding.bottom`.
  - `wrap`: Measure each child's fitting size (`w`, `h`). Start a new line when `lineWidth > 0` and `lineWidth + spacingX + w > innerWidth`. A child wider than `innerWidth` occupies its own line clamped to `innerWidth` (never looping or producing negative coordinates). Apply `align` (`leading`, `center`, `trailing`) per line.
  - `grid`: Reject `fixed:0` or `auto-fill:0` with `fatal`. For `AutoFill(minW)`, compute `cols = max(1, Int(floor((innerWidth + spacingX) / (minW + spacingX))))`; for `FixedColumns(k)`, `cols = max(1, k)`. Column width is `max(0.0, (innerWidth - Double(cols - 1) * spacingX) / Double(cols))`. Measure each child at that width; each row's height is the maximum child height in that row.
- Two-pass sizing & fixed-size optimization:
  - `Flow.intrinsicContentSize` returns `(NSView.noIntrinsicMetric, totalHeight)` and calls `invalidateIntrinsicContentSize()` when `bounds.width` changes inside `sync`'s two layout passes (`host/window/Views.swift`).
  - Children with `fixed:W` and `fixed:H` attributes skip `fittingSize` and Auto Layout autoresizing constraints (`bench/grid` scale: `10,000` boxes in `0.09 s`, `bench/grid/README.adoc`); all other children measure via `fittingSize`.
- Hit testing & hover: `Flow.hitTest(_:)` binary-searches row y-offsets then child x-offsets (`O(log N)`), matching framed stacks (`host/window/Frames.swift`).
- Scale & threading: Both hold all child nodes and views (non-windowed); the manual directs large uniform grids to `Ui.tiles` (`15-tiles.md`). Everything runs on `@MainActor`. No `host/interfaces.json` changes (`Flow` is a plain `NSView`).

## Modelling

Quint. None: `Flow` layout is a pure deterministic function of container width and child sizes on each layout pass, with zero persistent state across passes. Instead, `host/tests/FlowTests.swift` property-tests the pure layout function across random widths (`0`, narrow, wide), `0..200` child sizes, and modes, asserting: zero overlapping frames, all frames bounded within non-negative coordinates and `padding`, reading order preserved, line breaks occur iff the next child exceeds `innerWidth`, and `grid` columns have equal width `>= min_width` whenever `innerWidth >= min_width`.

roc-star. `tests/star/collections/correctness.roc` adds `flow-words` testing `WrapAlign` and `GridColumns` round-trip encoding/decoding and explicit rejection of `FixedColumns(0)` and `AutoFill({ min_width: 0 })`. Placement scaling is linear in child count and verified by `bench/grid`.

## Tests

Dumps format `(wrap :lines 2 ...)` and `(grid :columns 3 ...)` with child frames. `tests/apps/builders` resizes the window via `(window-size W H)` across three widths and asserts `1`, `2`, and `3` wrapped lines and `3`, `2`, and `1` grid columns, plus empty children and oversized child wrapping. Contacts' spec narrows the window and asserts a card's tags wrap onto two lines. `bench/grid` adds a `Ui.grid` mode passing both scaling specs (`grid-20.scm`, `grid-60.scm`).

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): `WrapAlign`, `WrapProps`, `wrap`, `GridColumns`, `GridProps`, `grid`, default `width: Fill`, height-follows-width behavior, wide-child wrapping, `> 0` column bounds, and non-windowed cost note. Add new symbols to `docs/search-config.tsv`.
- `docs/windows.adoc` (how-to): add "Flow content onto new lines" with tag chips, card grids, and a cross-reference to "Show a grid of tiles" in `docs/lists.adoc`.
- `docs/architecture-views.adoc`, "Layout" and "The vocabulary on the wire" (explanation & reference): `Flow` beside `Frames.swift`, two-pass width->height sizing, `O(log N)` hit test, and `ui-wrap` / `ui-grid` wire attributes.
- Release note: "`Ui.wrap` and `Ui.grid` flow their children onto new lines."

## Examples

Home: Contacts (`examples/contacts`) uses `Ui.wrap` to display contact tag chips (`"Family"`, `"Climbing"`, `"Work"`) wrapping beneath the contact name as the card narrows. `Ui.grid` ships in `tests/apps/builders` and `bench/grid`.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `WrapAlign`, `WrapProps`, `wrap`, `GridColumns`, `GridProps`, and `grid`; `platform/ListWords.roc` encodes/decodes them and refuses `FixedColumns(0)` and `AutoFill({ min_width: 0 })`.
- [ ] `host/elements/Flow.swift` implements `ui-wrap` and `ui-grid` with `0`-child and narrow-width clamping, fixed-size Auto Layout bypass, `O(log N)` hit testing, and two-pass height updates without `host/interfaces.json` changes.
- [ ] `host/tests/FlowTests.swift` passes randomized layout invariant tests in plain, ASan, and TSan runs.
- [ ] `tests/star/collections/correctness.roc` (`flow-words`), `tests/apps/builders` specs, Contacts tag-wrap spec, and `bench/grid` `Ui.grid` mode pass.
- [ ] `docs/ui.adoc`, `docs/windows.adoc`, `docs/architecture-views.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc:589-632`, `roc-native-windows/platform/FluentLayout.roc:422-444`, `roc-native-windows/docs/guide-shells-and-grids.adoc` (Windows precedent).
- `host/window/Frames.swift`, `bench/grid/README.adoc`.
- `https://developer.apple.com/documentation/appkit/nsview/intrinsiccontentsize`.
