---
title: Add Ui.wrap and Ui.grid for content that flows onto new lines
area: collections
kind: feature
size: M
depends_on: ["Unit-test the Swift host in the check gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/Flow.swift, host/Views.swift, host/Frames.swift, host/Dump.swift, tests/star/collections, bench/grid, examples/contacts, docs/ui.adoc, docs/windows.adoc, docs/architecture-views.adoc, tests/apps/builders, host/tests/FlowTests.swift]
---

An app author can lay out a run of tags that wraps onto the next line when the window narrows, and a grid of cards whose number of columns follows the width. Today a row of elements is an `hstack`, which never wraps: when the window is too narrow its children are squeezed or clipped by their `squeeze` (`platform/Ui.roc:66-68`), and a grid is nested stacks with a column count fixed in the code, as `bench/grid` builds its 10,000 boxes.

## Proposed API

```roc
## Children in lines, leading to trailing, starting a new line when the
## next child does not fit. Each child keeps its own size.
WrapProps := {
	spacing_x : U32 ?? 8,
	spacing_y : U32 ?? 8,
	padding : Insets ?? Zero,
	align : [Leading, Center, Trailing] ?? Leading,
	width : Length ?? Fill,
}

wrap : WrapProps, List(Elem(ctx)) -> Elem(ctx)

## How many columns a grid has: a fixed number, or as many as fit with
## each at least `min_width` points wide.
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

Both keep Windows' names, props and defaults (roc-native-windows `platform/Ui.roc:594-632`), so a screen written for one platform reads the same on the other. `align` on `wrap` is added because AppKit apps centre a short last line more often than Windows apps do.

## Host work

Two new elements, `ui-wrap` and `ui-grid`, drawn by one view class, `Flow`, which places its children by frame as a framed stack does (`host/Frames.swift:130-157`). AppKit has no wrapping stack; `NSCollectionViewFlowLayout` wraps but needs a collection view and its items, which is far more than a run of tags needs.

- Placement is a pure function from the width, the children's sizes, the spacings and the padding to a frame per child and a total height. `wrap` measures each child's fitting size and breaks a line when the next child would pass the trailing edge; a child wider than the line gets a line of its own at the line's width. `grid` computes the column count from the width, gives every child the column's width, and makes each line as tall as its tallest child at that width.
- The height depends on the width. `Flow` reports it through its intrinsic content size, and recomputes when its width changes, inside the two layout passes `sync` already runs for wrapping labels (`host/Views.swift:911-914`).
- Children that are fixed boxes are placed without Auto Layout, which is what lets `bench/grid` lay out 10,000 boxes in 0.09 s (`bench/grid/README.adoc`); other children are measured with `fittingSize`.
- Hit testing and hover use the lines: a binary search for the line, then for the child, as a framed stack does (`host/Frames.swift:161-177`).

Neither is a collection. Every child has a node and a view, so the cost is the number of children, and a wrap or a grid of thousands of real controls is slow to mount. For many items of one size the manual points to "Add Ui.tiles for a windowed grid of items".

Everything runs on the main thread. No catalog change: `Flow` is a plain `NSView`.

## Modelling

Quint. This issue adds no host state machine. Placement is a pure function recomputed on each layout pass, with no state between passes and nothing to interleave. The function is checked where it lives: `host/tests/FlowTests.swift` generates widths and child sizes and asserts that no two frames overlap, that every frame is inside the padding, that the order of children is the reading order, that a line breaks only when the next child would not fit, and that a grid's columns are equal and at least `min_width` wide whenever the width allows one column.

roc-star. `tests/star/collections/correctness.roc` gains `flow-words`: each `GridColumns` value has its own word, `AutoFill` with a zero `min_width` and `FixedColumns(0)` are refused before they reach the wire, and `align` has three distinct words. Nothing here grows with input, so it adds no performance workload; the growth of placement with the number of children is linear and is held by `bench/grid`.

## Tests

The dump shows `(wrap :lines 2 …)` and `(grid :columns 3 …)` with each child's frame. A spec in `tests/apps/builders` sets the window's width with `(window-size W H)` at three widths and expects a run of chips on one, two and three lines, and a grid of cards in three, two and one columns. Contacts' spec narrows the window and expects a card's tags on two lines. `bench/grid` gains a `Ui.grid` mode, and its two specs hold that mode to the bounds they hold the stacks to.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): `wrap`, `grid` and `GridColumns`, with the rules that both fill their width by default, that their height follows their width, that a child wider than the line gets its own line, and that neither draws only what is in sight.
- `docs/windows.adoc` (how-to): a new section, "Flow content onto new lines", with a run of tags and a grid of cards, and a link to "Show a grid of tiles" in `docs/lists.adoc` for many items of one size.
- `docs/architecture-views.adoc`, "Layout" (explanation): `Flow` beside the framed stack and how height follows width inside the two layout passes. "The vocabulary on the wire" (reference) gains the two elements.
- Release note: "`Ui.wrap` and `Ui.grid` flow their children onto new lines."

## Examples

Home: Contacts (`examples/contacts`), for `Ui.wrap`. A card shows its tags ("Family", "Climbing", "Work") as chips that wrap under the name as the card narrows. A reader learns from the new code that a wrap takes a list of elements as a stack does and what its two spacings are. `README.md` gains nothing.

`Ui.grid` has no example. It ships in `tests/apps/builders`, with the chips, and in `bench/grid`.

## References

- roc-native-windows `platform/Ui.roc:589-632`, `platform/FluentLayout.roc:422-444`, `docs/guide-shells-and-grids.adoc`.
- `host/Frames.swift`, `bench/grid`.
- https://developer.apple.com/documentation/appkit/nsview/intrinsiccontentsize
- https://developer.apple.com/documentation/appkit/nscollectionviewflowlayout
