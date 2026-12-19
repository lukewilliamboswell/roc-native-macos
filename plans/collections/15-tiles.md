---
title: Add Ui.tiles for a windowed grid of items
area: collections
kind: feature
size: L
depends_on: ["Separate a list's row model from its table view", "Let the app own which list row is selected", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/Rows.swift, host/elements/Tiles.swift, host/elements/Lists.swift, host/window/Views.swift, host/app/Host.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, models/row_window.qnt, tests/star/collections, bench/rows, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, tests/apps/builders, host/tests/RowWindowModelTests.swift]
---

An app author can display thousands of uniform items in a scrolling grid (a wall of thumbnails or a symbol picker) at the cost of only the visible tiles. Today `RowModel` serves only single-column `ListBox` tables (`host/elements/Lists.swift`), while `bench/grid` shows that creating one `NSView` per cell up front takes seconds and hundreds of megabytes at 10,000+ items (`bench/grid/README.adoc`).

## Proposed API

```roc
## Dimensions of every tile in a `Ui.tiles` or `Ui.table_tiles` grid, in points.
TileSize : { width : U32, height : U32 }

## One tile: an item of a `tiles` grid the user can select.
TileProps(ctx) := {
	selected : Signal(ctx, RowSelection),
	on_select : Handler(ctx),
	on_activate : [Ignored, Handled(Handler(ctx))] ?? Ignored,
}

tile : TileProps(ctx), List(Elem(ctx)) -> Elem(ctx)

## A scrolling grid of same-sized tiles, `tile_size` points each, flowing
## across the available width. `tile_size` is required so the grid computes
## positions and scrollbar extent without realizing off-screen tiles.
TilesProps(ctx) := {
	label : Signal(ctx, Str),
	tile_size : TileSize,
	spacing : U32 ?? 8,
	line_spacing : U32 ?? 8,
	padding : Insets ?? Zero,
	on_deselect : [Ignored, Handled(Handler(ctx))] ?? Ignored,
	opening_height : U32 ?? 320,
	height : Length ?? AtLeast(120),
	width : Length ?? FillAtLeast(240),
}

## A grid of the tiles in `items`, held as `Ui.list` holds its rows.
tiles : TilesProps(ctx), Elem(ctx) -> Elem(ctx)

## Data source and tile template for `Ui.table_tiles`.
TileSource(ctx, st, q, k, v, s) : {
	table : Engine.Cell(st, Engine.Table(k, v)),
	view : ListView(Engine.In(ctx, Engine.Window), q, k, v, s),
	tile : (Signal(Engine.Row(Engine.In(ctx, Engine.Window), k), k), Engine.State(Engine.Row(Engine.In(ctx, Engine.Window), k), v) -> Elem(Engine.Row(Engine.In(ctx, Engine.Window), k))),
}

## A grid of a table's rows, drawing only the tiles around those in sight,
## as `table_list` does for rows.
table_tiles : TilesProps(ctx), TileSource(ctx, st, q, k, v, s) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]
```

```roc
Ui.table_tiles(
	{ label: "Saved places", tile_size: { width: 96, height: 72 } },
	{
		table: cells.places,
		view: { query: Engine.const(Newest), plan },
		tile: |key, place|
			Ui.tile(
				{ selected: picked.select(), on_select: pick(key) },
				[thumbnail(place)],
			),
	},
)
```

Passing `{ table, view, tile }` keeps `Ui.table_tiles` at two arguments (`R-A3`), matching `Ui.ordered_list` (`08-ordered-list.md`). Windows has no windowed `NSCollectionView` counterpart (`roc-native-windows` `Ui.grid` lays out every child eagerly).

## Wire encoding (`platform/ListWords.roc`)

- `tile_size_word : TileSize -> Try(Str, [ZeroTileDimension])`: returns `Err(ZeroTileDimension)` if `width == 0 || height == 0`; otherwise `Ok("${width.to_str()} ${height.to_str()}")`. `Ui.tiles` / `Ui.table_tiles` crash with `"Ui.tiles: tile_size width and height must be at least 1"` on `Err`.
- Decoder `parse_tile_size : Str -> Try(TileSize, [BadTileSize(Str)])`.

## Host work

Add `ui-tiles` (`TilesBox` in `host/elements/Tiles.swift`, conforming to `RowPresenter` and `RowContainer` from `host/elements/Rows.swift`) wrapping an `NSScrollView` over an `NSCollectionView` with `NSCollectionViewFlowLayout` (`itemSize = tile_size`), and `ui-tile` items.

- Item recycling & lazy realization:
  - `collectionView(_:numberOfItemsInSection:)` returns `rowModel.windowed ? shownTotal : rowModel.rows.count`. Empty `total == 0` returns `0` items and suppresses `window` requests.
  - `collectionView(_:itemForRepresentedObjectAt:)`: dequeue a recycled `NSCollectionViewItem` via `makeItem(withIdentifier:for:)`. First detach any prior subview from `item.view` so no recycled item ever holds two views or leaves a tile view attached to two items (`invOneViewOneItem`).
  - If `rowModel.node(at: indexPath.item)` is `nil` (outside the held window), return the empty placeholder item. Otherwise, call `Host.realize(n)` if `n.view == nil` and pin `n.view` to `item.view`'s edges. (A `ui-tile` stacks its child elements vertically or uses a `Stack` view.)
  - Validate `tile_size` width `>= 1` and height `>= 1`; any zero or malformed dimension calls `fatal`.
- 2D viewport windowing & narrow-width clamping:
  - Compute `perLine = max(1, Int(floor((innerWidth + spacing) / (tileWidth + spacing))))` so narrow viewports never divide by zero and always fit at least `1` tile per row.
  - Visible range comes from visible index paths (or geometric row band from `visibleRect` + `perLine`, `O(1)`).
  - Resizing the scroll view's width updates `perLine` and calls `rowModel.queueReport()` so the window tracks new row spans immediately.
- Selection, activation, deselection, and accessibility:
  - Required `label` crosses as the `label` attribute on `ui-tiles`, applied via `collectionView.setAccessibilityLabel(_:)` (clearing to `nil` on empty or whitespace-only text, matching `accessibility/05-required-labels.md`).
  - Map `selected` attributes on held `ui-tile` nodes to `collectionView.selectionIndexPaths` under `quiet = true` at the end of `RowModel.finish`.
  - `collectionView(_:didSelectItemsAt:)` and `collectionView(_:didDeselectItemsAt:)` dispatch `select` / `deselect` and restore `selectionIndexPaths` until the engine answers; double-click and Return dispatch `activate`. AppKit handles 2D arrow-key navigation natively.

Cost matches `Ui.table_list`: the engine holds only the window's `LazyRow` nodes, and the host builds views only for visible tiles (`O(screenful)`). Fixed `tile_size` is required for `O(1)` scroll geometry (variable-size tiles are excluded by design). Everything runs on `@MainActor`. `NSCollectionView`, `NSCollectionViewFlowLayout`, `NSCollectionViewItem`, and `NSViewController` (plus any audit symbols) join AppKit in `host/interfaces.json` with Apple documentation provenance.

## Modelling

Quint. Extend `models/row_window.qnt` with a `Tiles` presenter mode alongside `Table`.

- State added: `perLine` (`>= 1`), `presenter` (`Table` | `Tiles`), `itemOwner` (mapping each live recycled item to at most one tile node).
- Actions added: `resizeWidth` (updating `perLine` and visible range), `recycle` (AppKit reuses an `NSCollectionViewItem` for a different index).
- Invariants added:
  - `invVisibleFromGeometry`: visible positions are aligned whole lines from `perLine` and remain `< total` (or empty when `total == 0`).
  - `invOneViewOneItem`: each tile view is attached to at most one `NSCollectionViewItem` at any step.
  - All existing `row_window` invariants hold under both `Table` and `Tiles`.
- Witness runs: `widenChangesWindowTest`, `recycleWhileWindowMovesTest`.

Host replay test: `host/tests/RowWindowModelTests.swift` adds `TilesBox` in an offscreen window, replays generated traces against both `ListBox` and `TilesBox`, and runs both new witnesses on `@MainActor`.

roc-star. `tests/star/collections/correctness.roc` adds `tile-words` testing `tile_size_word` / `parse_tile_size` round-trips and explicit rejection of zero width, zero height, negative values, and malformed text. Scaling is host-side and checked in `bench/rows`.

## Tests

Add locators `(tiles "Label")` (matching by `accessibilityLabel`), `(tile TEXT)`, and `(tile K)` (by 1-based position), and extend `(select ...)` in `cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, and `host/driver/Spec.swift`. Dumps format `tiles` with `:tiles`, `:with-views`, `:per-line`, `:visible-from`, `:visible-to`. `tests/apps/builders` covers `Ui.tiles`, `Ui.table_tiles`, `(tiles "...")` lookup, `expect-accessible` label checks, selection, 2D arrow-key movement, window-width resizing changing `:per-line`, and empty tables. `bench/rows` adds a tiles mode at 200,000 rows bounding created tiles at mount to one window (`<= 150` rows) and a width change to one turn.

## Documentation

- `docs/ui.adoc`, new "Grids of tiles" section after "Lists" (reference): `TileSize`, `TileProps`, `TilesProps` (including required `label`), `TileSource`, `tile`, `tiles`, `table_tiles`, required non-zero `tile_size`, single-size constraint, off-window state drop, and app-owned selection. Add new symbols to `docs/search-config.tsv`.
- `docs/lists.adoc` (how-to): add "Show a grid of tiles" contrasting `Ui.grid` (eager, variable size) vs `Ui.tiles` / `Ui.table_tiles` (windowed, uniform size).
- `docs/architecture-views.adoc`, "Lists" and "The vocabulary on the wire" (explanation & reference): `TilesBox` as second `RowPresenter`, geometric scroll sizing, and `ui-tiles` / `ui-tile` attributes.
- `docs/specs.adoc` (reference): `(tiles "Label")`, `(tile ...)` locators and `:per-line` / `:tiles` dump fields.
- Release note: "`Ui.tiles` and `Ui.table_tiles` draw a windowed grid of same-sized tiles."

## Examples

Home: Mandelbrot (`examples/mandelbrot`) saves places in a tile grid once `media/05-images-from-files-and-pixels.md` provides image-from-pixels support; until then, `tests/apps/builders` holds the text-tile `tiles` and `table_tiles` fixtures.

## Decisions

- Exclude section headers from `Ui.tiles` and `Ui.table_tiles`: Windowed sticky headers over `NSCollectionViewFlowLayout` share the off-window header constraint of `table_list` (`06-list-group-rows.md`); defer until an app needs grouped tile sections.
- Keep `Ui.tiles` alongside `Ui.table_tiles`: Mirrors `Ui.list` beside `Ui.table_list` for small in-memory tile collections that still need uniform-grid layout, selection, and 2D arrow-key navigation.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `TileSize`, `TileProps`, `TilesProps` (with required `label : Signal(ctx, Str)`), `TileSource`, `tile`, `tiles`, and 2-arg `table_tiles`; `platform/ListWords.roc` encodes/decodes `TileSize` and refuses `0` width or height.
- [ ] `host/elements/Tiles.swift` implements `TilesBox` over `RowModel` and `NSCollectionView`, applies `label` via `setAccessibilityLabel(_:)`, detaches prior subviews before item reuse, clamps `perLine >= 1`, handles empty tables, syncs selection without echo, and passes `host/interfaces.json` audit (`NSCollectionView`, `NSCollectionViewFlowLayout`, `NSCollectionViewItem`, `NSViewController`).
- [ ] `models/row_window.qnt` passes `quint test` and `quint run --mbt` across both `Table` and `Tiles` presenters (including `invVisibleFromGeometry`, `invOneViewOneItem`, and both new witnesses), and `host/tests/RowWindowModelTests.swift` passes plain, ASan, and TSan runs.
- [ ] `tests/star/collections/correctness.roc` (`tile-words`), `cli/Spec*.roc` + `scripts/src/Spec*.roc`, `tests/apps/builders` tiles specs, and `bench/rows` 200,000-row tiles mode pass.
- [ ] `docs/ui.adoc`, `docs/lists.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.

## References

- `host/elements/Rows.swift`, `host/elements/Lists.swift`, `bench/grid/README.adoc`, `bench/rows/README.adoc`.
- `https://developer.apple.com/documentation/appkit/nscollectionview`, `https://developer.apple.com/documentation/appkit/nscollectionviewflowlayout`, `https://developer.apple.com/documentation/appkit/nscollectionviewitem`, `https://developer.apple.com/documentation/appkit/nscollectionviewdelegate`.
