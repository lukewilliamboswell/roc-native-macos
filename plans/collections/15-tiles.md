---
title: Add Ui.tiles for a windowed grid of items
area: collections
kind: feature
size: L
depends_on: ["Separate a list's row model from its table view", "Let the app own which list row is selected", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/Tiles.swift, host/Lists.swift, host/Views.swift, host/Host.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, host/interfaces.json, models/row_window.qnt, tests/star/collections, bench/rows, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, tests/apps/builders, examples/mandelbrot, host/tests/RowWindowModelTests.swift]
---

An app author can show thousands of same-sized items in a grid that scrolls, a wall of thumbnails or a picker of symbols, at the cost of the tiles in sight. Today the windowed row model serves one view, a single-column table (`host/Lists.swift:75-79`), so a grid of 4,000 items is 4,000 nodes and 4,000 views in stacks: `bench/grid` measures 10,000 cells of that kind taking seconds to open (`bench/grid/README.adoc`).

## Proposed API

```roc
## One tile: an item of a `tiles` grid the user can select.
TileProps(ctx) := {
	selected : Signal(ctx, [Selected, Unselected]),
	on_select : Handler(ctx),
	on_activate : [Ignored, Handled(Handler(ctx))] ?? Ignored,
}

tile : TileProps(ctx), List(Elem(ctx)) -> Elem(ctx)

## A scrolling grid of tiles, all `tile_size` points, as many to a line as
## fit. `tile_size` has no default: the grid needs it to know where a tile
## is without building it.
TilesProps(ctx) := {
	tile_size : { width : U32, height : U32 },
	spacing : U32 ?? 8,
	line_spacing : U32 ?? 8,
	padding : Insets ?? Zero,
	on_deselect : [Ignored, Handled(Handler(ctx))] ?? Ignored,
	opening_height : U32 ?? 320,
	height : Length ?? AtLeast(120),
	width : Length ?? FillAtLeast(240),
}

## A grid of the tiles in `tiles`, held as `Ui.list` holds its rows.
tiles : TilesProps(ctx), Elem(ctx) -> Elem(ctx)

## A grid of the rows of a table, drawing only the tiles around those in
## sight, as `table_list` does for rows.
table_tiles : TilesProps(ctx), Engine.Cell(st, Engine.Table(k, v)), ListView(Engine.In(ctx, Engine.Window), q, k, v, s), (Signal(row, k), Engine.State(row, v) -> Elem(row)) -> Elem(ctx)
```

```roc
Ui.table_tiles(
	{ tile_size: { width: 96, height: 72 } },
	cells.places,
	{ query: Engine.const(Newest), plan },
	|key, place| Ui.tile({ selected: picked.select(), on_select: pick(key) }, [thumbnail(place)]),
)
```

Windows has no windowed grid of items: its `Ui.grid` lays out every child, and its windowed collections are rows. The builders are named after `list` and `table_list`, and a tile takes a row's selection props, so what an author knows about lists carries over.

## Host work

A new element, `ui-tiles`, drawn by `TilesBox`: a scroll view holding an `NSCollectionView` with an `NSCollectionViewFlowLayout` whose `itemSize` is `tile_size`. `ui-tile` children are its items. It uses `RowModel` from "Separate a list's row model from its table view" unchanged, and is its second `RowPresenter`.

- An item. `collectionView(_:itemForRepresentedObjectAt:)` takes a recycled `NSCollectionViewItem` from `makeItem(withIdentifier:for:)` and puts the tile node's view in it, building the tile with `Host.realize` the first time it is asked for. AppKit recycles items, so the host never keeps one: the node keeps its view, and an item that is reused has the earlier tile's view taken out of it first. A position outside the window gets an empty item.
- The window. The positions in sight come from the layout's visible index paths. Because every tile is one size, the grid knows its height and each tile's place from the count in `view-rows` alone, so the scroller is right for 100,000 tiles while the host holds a few hundred.
- A change of width changes the number of tiles to a line and with it the positions in sight, and the host reports a new window as it does after a scroll.
- Selection, activation and deselection work as a list's do, through `selectionIndexPaths` and the delegate's `collectionView(_:didSelectItemsAt:)` and `collectionView(_:didDeselectItemsAt:)`, with the highlight put back to what the tiles' `selected` attributes say. The arrow keys move in two dimensions, which is AppKit's.

The cost model is the list's: the engine draws the window's tiles, each is one small node until shown, and the host makes views for the tiles in sight. It holds only because the tiles are one size. Tiles of varying size would need every tile measured to place any of them, which is the cost this builder exists to avoid, so there is no variable-size mode.

Everything runs on the main thread. `NSCollectionView`, `NSCollectionViewFlowLayout`, `NSCollectionViewItem` and `NSViewController` join AppKit's entries in `host/interfaces.json`, with whatever else the build's audit names.

## Modelling

Quint. This issue extends `models/row_window.qnt` with a second presenter, whose positions in sight depend on the width as well as the scroll offset.

- State added: `perLine`, the tiles to a line; `presenter`, table or tiles.
- Actions added: `resizeWidth`, which changes `perLine`, and `recycle`, where AppKit hands back an item that held another tile.
- Invariants added: `invVisibleFromGeometry`, the positions in sight are whole lines computed from `perLine` and lie below `total`; `invOneViewOneItem`, a tile's view is in at most one item; the model's existing invariants hold for both presenters.
- Witness runs: `widenChangesWindowTest` and `recycleWhileWindowMovesTest`.

`host/tests/RowWindowModelTests.swift` gains a second presenter, a `TilesBox` in an offscreen window, replays the model's traces against both, and restates the two new witness runs. Replay only: every transition is on the main thread.

roc-star. `tests/star/collections/correctness.roc` gains `tile-words`: a tile size and the spacings cross as words that decode to the same numbers, and a zero width or height is refused before it reaches the wire. This Roc has nothing that grows with the number of tiles, so it adds no performance workload; that growth is the host's, and the `bench/rows` tiles mode holds it. The suites for Mandelbrot's saved places belong to "Replace workers with Mandelbrot, a fractal explorer".

## Tests

`(select (tile "Seahorse Valley"))` and `(tile K)` locate a tile by its text or accessibility label, or its position. The dump of a tiles grid shows `:tiles`, `:with-views`, `:per-line`, `:visible-from` and `:visible-to`, as a list's does. Specs in `tests/apps/builders`, over tiles of text, select a tile, move with the arrow keys and change the window's width. A `bench/rows` tiles mode at 200,000 rows bounds the tiles created at mount at one window and bounds a change of window width at one turn.

## Documentation

- `docs/ui.adoc`, a new section "Grids of tiles" after "Lists" (reference): the three builders and why `tile_size` is required, with the rules that tiles are one size, that state inside a tile is dropped when it leaves the window, as a row's is, and that selection is the app's.
- `docs/lists.adoc` (how-to): a new section, "Show a grid of tiles", which says how to choose between `Ui.grid` (every child laid out, any sizes) and `Ui.tiles` (one size, drawn in sight) and builds a grid over a table.
- `docs/architecture-views.adoc`, "Lists" (explanation): the second presenter and why one tile size keeps the cost model. "The vocabulary on the wire" (reference) gains the elements and their attributes.
- `docs/specs.adoc` (reference): the locator and the dump fields.
- Release note: "`Ui.tiles` and `Ui.table_tiles` draw a windowed grid of same-sized tiles."

## Examples

Home: Mandelbrot (`examples/mandelbrot`). The places a user saves are shown as a grid of small pictures; choosing one flies the view there. A tile's picture needs "Show an image from a file handle or from the app's own pixels", so until that lands the feature ships with its fixture alone. A reader learns from the new code why every tile is one size and how a tile's selection is read. `README.md` gains nothing.

`tests/apps/builders` gets a `tiles` grid and a `table_tiles` grid of text tiles.

## Open questions

- Are section headers part of this issue? I recommend not. `NSCollectionView` has supplementary header views and the flow layout can pin them, but a header among windowed tiles has the problem a list's floating header has.
- Should `Ui.tiles`, the held form, exist at all? I recommend yes, for symmetry with `list` and for grids of tens of items that want selection and arrow keys.

## References

- `host/Lists.swift`, `bench/grid/README.adoc`, `bench/rows/README.adoc`.
- https://developer.apple.com/documentation/appkit/nscollectionview
- https://developer.apple.com/documentation/appkit/nscollectionviewflowlayout
- https://developer.apple.com/documentation/appkit/nscollectionviewitem
- https://developer.apple.com/documentation/appkit/nscollectionviewdelegate
