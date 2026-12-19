---
title: Add Ui.outline for trees and tree tables
area: collections
kind: feature
size: L
depends_on: ["Separate a list's row model from its table view", "Let the app own which list row is selected", "Add columns and a header to lists", "Take roc-signals engine 0.10.0 and own the platform's services", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/Rows.swift, host/elements/Outline.swift, host/elements/Lists.swift, host/window/Views.swift, host/app/Host.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, models/outline_rows.qnt, tests/star/collections, bench/rows, tests/apps/builders, examples/checksum/logic, examples/checksum/tests/star, host/tests/OutlineRowsModelTests.swift]
---

An app author can display a tree (folders, document headings, a call tree) with AppKit disclosure triangles and optional multi-column tree-table headers. The app owns the set of expanded nodes; Left/Right arrow keys and VoiceOver tree navigation work natively through `NSOutlineView`. Today an app can only fake indentation inside `Ui.list`, with no disclosure triangles or VoiceOver tree roles.

## Proposed API

```roc
## What an outline row can do: it has no children (`Leaf`), its children
## are hidden (`Collapsed`), or they are shown (`Expanded`).
Disclosure : [Leaf, Collapsed, Expanded]

## A user request to expand or collapse an outline row.
DiscloseRequest : [Expand, Collapse]

## One row of an outline. `depth` is 0 at top level and at most one more
## than the preceding row's depth.
OutlineRowProps(ctx) := {
	depth : Signal(ctx, U32),
	disclosure : Signal(ctx, Disclosure),
	on_disclose : HandlerOf(ctx, DiscloseRequest),
	selected : Signal(ctx, RowSelection),
	on_select : Handler(ctx),
	on_activate : [Ignored, Handled(Handler(ctx))] ?? Ignored,
}

outline_row : OutlineRowProps(ctx), List(Elem(ctx)) -> Elem(ctx)

## An outline of the visible tree rows supplied in `rows`, ordered top to
## bottom (parents before their children; collapsed subtrees omitted).
OutlineProps(ctx) := {
	label : Signal(ctx, Str),
	columns : Columns ?? OneColumn,
	style : ListStyle ?? Automatic,
	on_deselect : [Ignored, Handled(Handler(ctx))] ?? Ignored,
	opening_height : U32 ?? 320,
	height : Length ?? AtLeast(120),
	width : Length ?? FillAtLeast(240),
}

outline : OutlineProps(ctx), Elem(ctx) -> Elem(ctx)
```

```roc
Ui.outline(
	{ label: "Files" },
	Engine.ordered_view_where(
		cells.entries,
		{
			query: cells.expanded.signal(),
			keep: |open| |_id, entry| entry.ancestors.all(|a| open.contains(a)),
			window: Engine.const(Engine.every_row),
		},
		|key, entry|
			Ui.outline_row(
				{
					depth: entry.signal().map(|e| e.ancestors.len().to_u32()),
					disclosure: disclosure_of(key, entry),
					on_disclose: Engine.handle_by(key, |id, asked| [cells.expanded.update(|open| toggle(open, id, asked))]),
					selected: picked.select(),
					on_select: Engine.handle_by(key, |id, _| [cells.picked.set(Selected(id))]),
				},
				[Ui.text(entry.signal().map(|e| e.name), {})],
			),
	),
)
```

The app supplies the currently visible flattened tree in pre-order (`Engine.ordered_view_where`, `Engine.table_view`, or `Engine.each`), matching `roc-signals` `engine/Engine.roc` at `0.10.0`.

For Windows precedent, `roc-native-windows/platform/Ui.roc:2111-2144` and `:2183-2202` take a `List(TreeNode)` signal (`tree_view`, `tree_grid`) with `TreeExpansion` and `on_expand`. Here the app keeps ownership of expansion and receives requests, while rows remain `Elem`s so cells hold arbitrary typed controls and one builder handles single-column trees and multi-column tree tables alike.

## Wire encoding (`platform/ListWords.roc`)

- `disclosure_word : Disclosure -> Str`: `Leaf` -> `"leaf"`, `Collapsed` -> `"collapsed"`, `Expanded` -> `"expanded"`.
- `parse_disclose : Str -> Try(DiscloseRequest, [BadDiscloseEvent(Str)])`: `"expand"` -> `Ok(Expand)`, `"collapse"` -> `Ok(Collapse)`, else `Err(BadDiscloseEvent(s))`.

## Host work

Add `ui-outline` (`OutlineBox` in `host/elements/Outline.swift`, conforming to `RowPresenter` and `RowContainer` from `host/elements/Rows.swift`) wrapping an `NSScrollView` over a view-based `NSOutlineView`, and `ui-outline-row` carrying `depth` and `disclosure`. Since `NSOutlineView` inherits from `NSTableView`, columns, cell caching, lazy `Host.realize` rows, and selection sync share `RowModel` and column helpers with `ListBox`.

- Pre-order tree index (`O(N)` single-pass build):
  - Each `RowModel.finish` validates depths across `rows`: if `rows` is non-empty, `rows[0].depth` must be `0`, and for every `i > 0`, `0 <= rows[i].depth <= rows[i-1].depth + 1` (and non-numeric/negative `depth` is rejected). Any violation calls `fatal` naming the outline and row index.
  - Using an ancestor stack (`O(N)` time, never `O(N^2)`), map each parent `Node?` (`nil` for depth-0 roots) to its direct child `[Node]` slice. Passing the `Node` reference itself as the `NSOutlineView` item satisfies AppKit's pointer-identity requirement across incremental updates (`reloadItem(_:reloadChildren:)` / `insertItems(at:inParent:)` / `removeItems(at:inParent:)`).
  - `outlineView(_:numberOfChildrenOfItem:)`, `outlineView(_:child:ofItem:)`, and `outlineView(_:isItemExpandable:)` answer directly from the built index (`Leaf` returns `isItemExpandable == false`; `Collapsed` and `Expanded` return `true`). `Expanded` with `0` children is valid (an empty folder showing an open triangle).
- Disclosure:
  - `outlineView(_:shouldExpandItem:)` and `outlineView(_:shouldCollapseItem:)` (reached by triangle click or Left/Right arrow keys) always return `false` to prevent AppKit from mutating expansion independently, and dispatch `disclose` (`"expand"` or `"collapse"`) at that row's `Node` if its `disclosure` is not `"leaf"`.
  - When `RowModel.finish` observes an item's `disclosure` attribute change or its child slice change, it updates items via `insertItems` / `removeItems` / `reloadData` under `quiet = true` and calls `expandItem` / `collapseItem` so AppKit matches `disclosure == "expanded"`.
- Columns, selection, accessibility, and empty state:
  - First declared column becomes `outlineView.outlineTableColumn`. Multi-column child-count mismatches call `fatal` as in `ListBox`.
  - Required `label` crosses as the `label` attribute on `ui-outline`, applied via `outlineView.setAccessibilityLabel(_:)` (clearing to `nil` on empty or whitespace-only text, matching `accessibility/05-required-labels.md`).
  - Empty outline (`0` rows): valid empty `NSOutlineView` (`0` roots).
  - Collapsing a parent removes descendant rows from `rows`, clearing any descendant highlight without emitting `select` or `deselect` echoes.
- Cost & threading: Unlike `Ui.table_list`, `NSOutlineView` queries root/child counts upfront, so the app supplies all *visible* (non-collapsed) rows (`Engine.every_row` or `each`), while collapsed subtrees cost zero nodes and visible rows still defer view creation (`LazyRow`) until scrolled on screen. `bench/rows` measures 1,000,000 held `LazyRow`s at 2.5 s / 1.6 GB (`bench/rows/README.adoc`), so tens of thousands of expanded rows stay fast and the manual states this scaling bound clearly. Everything runs on `@MainActor`. `NSOutlineView` (plus any symbols from the build audit) joins AppKit in `host/interfaces.json`.

## Modelling

Quint. Add `models/outline_rows.qnt` (`module outline_rows_rules`). Precedent: tree section of `roc-native-windows/models/scene_collections.qnt`.

- State: `rows` (ordered `{ key, depth, disclosure }`), `open` (AppKit-expanded keys), `asked` (pending disclose events), `highlight` (selected keys).
- Actions: `userExpand`, `userCollapse`, `arrowRight`, `arrowLeft`, `engineSetDisclosure`, `engineInsertRow`, `engineRemoveRow`, `engineMoveRow`, `finish`.
- Invariants:
  - `invDepthsWellFormed`: empty or `rows[0].depth == 0` and `0 <= rows[i].depth <= rows[i-1].depth + 1`.
  - `invIndexIsRows`: pre-order DFS of the built parent->children index reproduces `rows` identically.
  - `invOpenIsEngine`: after `finish`, `open` equals the keys whose `disclosure == Expanded`.
  - `invUserNeverOpens`: user expand/collapse actions alone never alter `open` or `rows`.
  - `invCollapsedHasNoChildren`: no `Collapsed` or `Leaf` row owns children in the index.
  - `invNoDanglingHighlight`: `highlight` contains only keys present in `rows`.
- Witness runs: `expandThenCollapseParentTest`, `removeExpandedSubtreeTest`, `appRefusesExpandTest`, `leftRightKeysTest`, `rowsArriveBeforeDisclosureTest` (child rows and `Expanded` attribute arrive in the same batch in either order).

Host replay test: `host/tests/OutlineRowsModelTests.swift` replays generated traces and all five witnesses against `OutlineBox` (`@MainActor`).

roc-star.

- `tests/star/collections/correctness.roc`: `disclosure-words` round-trips `Disclosure` and `DiscloseRequest` and rejects malformed words.
- `examples/checksum/tests/star/correctness.roc`: `Tree.rows_in_sight` (with an explicit visited-ancestor cycle guard so cyclic folder links cannot loop) guarantees: output is a subsequence of the pre-order listing, a row appears iff all ancestors are expanded, depths satisfy `0 <= d[i] <= d[i-1] + 1`, and `Tree.disclosure_of` yields `Leaf` iff the entry is a file or empty folder.
- `examples/checksum/tests/star/perf.roc`: `rows in sight` over `1,000` to `64,000` entries (`max_growth: Linear`) and `toggle one folder` (`max_growth: Constant` / `Logarithmic`).

## Tests

Add `(expand LOC)`, `(collapse LOC)`, `(expect-expanded LOC true|false)`, and locators `(outline "Label")` (matching by `accessibilityLabel`) and `(outline-row TEXT)` (precedent: `roc-native-windows/docs/spec-runner.adoc:61-96`) across `cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, and `host/driver/Spec.swift`. Dumps show `outline` with its first rows' `:depth` and `:disclosure`. `tests/apps/builders` covers single-column and multi-column compiled-in trees (expand, collapse parent, empty expanded folder, `(outline "...")` lookup, `expect-accessible` label checks, and depth-jump `fatal` error). A `bench/rows` outline mode at 20,000 visible rows bounds views realized at mount to one screenful. Checksum's `folder` spec wires in once `files/05-folder-handles.md` lands.

## Documentation

- `docs/ui.adoc`, new "Outlines" section after "Lists" (reference): `Disclosure`, `DiscloseRequest`, `OutlineRowProps`, `OutlineProps` (including required `label`), `outline_row`, `outline`, depth invariant, non-windowed visible-row cost vs `table_list`, and depth-jump fatal rule. Add new symbols to `docs/search-config.tsv`.
- `docs/lists.adoc` (how-to): add "Show a tree" flattening a hierarchy with `Tree.rows_in_sight`.
- `docs/architecture-views.adoc`, "Lists" and "The vocabulary on the wire" (explanation & reference): `O(N)` stack index construction, why `NSOutlineView` holds all visible rows lazily, Mermaid sequence diagram of click -> `disclose` -> `Expanded` + child inserts, and `ui-outline` / `ui-outline-row` attributes.
- `docs/specs.adoc` (reference): `(outline "Label")`, `(outline-row ...)`, `(expand ...)`, `(collapse ...)`, `(expect-expanded ...)`, and dump fields.
- Release note: "`Ui.outline` and `Ui.outline_row` show a tree, or a tree table with `columns`."

## Examples

Home: Checksum (`examples/checksum`), which displays verified folders as a tree table once `files/05-folder-handles.md` provides folder listings. Until then, `Tree` logic/suites live in `examples/checksum/logic` + `tests/star/`, and full UI specs ship in `tests/apps/builders`.

## Decisions

- Keep expansion state in the app rather than AppKit `autosaveExpandedItems`: The app decides which rows exist in `rows`, so having the app own expansion preserves a single source of truth.
- Report Option-click expand as plain `Expand`: Defer recursive expand-all gestures until an app requires a distinct `ExpandDescendants` request.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `Disclosure`, `DiscloseRequest`, `OutlineRowProps`, `OutlineProps` (with required `label : Signal(ctx, Str)`), `outline_row`, and `outline`; `platform/ListWords.roc` encodes/decodes disclosure attributes and events.
- [ ] `host/elements/Outline.swift` implements `OutlineBox` over `RowModel`, applies `label` via `setAccessibilityLabel(_:)`, builds its parent-child index in `O(N)`, rejects invalid depth jumps with `fatal`, prevents independent AppKit expand/collapse, passes `host/interfaces.json` audit (`NSOutlineView`), and leaves collapsed subtrees uncreated.
- [ ] `models/outline_rows.qnt` passes `quint test` and `quint run --mbt` (all 6 invariants and 5 witnesses), and `host/tests/OutlineRowsModelTests.swift` passes plain, ASan, and TSan runs.
- [ ] `tests/star/collections/correctness.roc`, `examples/checksum/tests/star/{correctness,perf}.roc` (`max_growth: Linear`, with cycle guard), `cli/Spec*.roc` + `scripts/src/Spec*.roc`, `tests/apps/builders` specs, and `bench/rows` 20,000-row outline mode pass.
- [ ] `docs/ui.adoc`, `docs/lists.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/Ui.roc:2111-2228`, `roc-native-windows/platform/FluentCollections.roc:128-139`, `roc-native-windows/docs/ui.adoc` "Tree views", `roc-native-windows/models/scene_collections.qnt` (Windows precedent).
- `roc-signals` `engine/Engine.roc` at `0.10.0`: `OrderedTable`, `ordered_view_where`.
- `https://developer.apple.com/documentation/appkit/nsoutlineview`, `https://developer.apple.com/documentation/appkit/nsoutlineviewdatasource`, `https://developer.apple.com/documentation/appkit/nsoutlineviewdelegate`.
