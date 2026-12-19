---
title: Add Ui.outline for trees and tree tables
area: collections
kind: feature
size: L
depends_on: ["Separate a list's row model from its table view", "Let the app own which list row is selected", "Add columns and a header to lists", "Take roc-signals engine 0.10.0 and own the platform's services", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Outline.swift, host/Lists.swift, host/Views.swift, host/Host.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, host/interfaces.json, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, platform/ListWords.roc, models/outline_rows.qnt, tests/star/collections, bench/rows, tests/apps/builders, examples/checksum, host/tests/OutlineRowsModelTests.swift]
---

An app author can show a tree (folders, an outline of headings, a call tree) with AppKit's disclosure triangles, and with columns it is a tree table. The app holds which rows are expanded. Today an app can only indent the rows of a `Ui.list` by hand: the host has no `NSOutlineView`, so there are no triangles, the Left and Right arrow keys do not collapse and expand, and VoiceOver hears a flat list.

## Proposed API

```roc
## What an outline row can do: it has no children, or its children are
## hidden, or they are shown.
Disclosure : [Leaf, Collapsed, Expanded]

## One row of an outline. `depth` is 0 for a top row and one more than its
## parent's otherwise. `on_disclose` receives what the user asked for; the
## app changes its own state and the rows it gives the outline.
OutlineRowProps(ctx) := {
	depth : Signal(ctx, U32),
	disclosure : Signal(ctx, Disclosure),
	on_disclose : HandlerOf(ctx, [Expand, Collapse]),
	selected : Signal(ctx, [Selected, Unselected]),
	on_select : Handler(ctx),
	on_activate : [Ignored, Handled(Handler(ctx))] ?? Ignored,
}

outline_row : OutlineRowProps(ctx), List(Elem(ctx)) -> Elem(ctx)

## An outline of the rows in `rows`: every row that is in sight in the
## tree, in order from top to bottom, parents before their children. The
## rows of a collapsed parent are not in `rows`.
OutlineProps(ctx) := {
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
	{},
	Engine.ordered_view_where(
		cells.entries,
		{ query: cells.expanded.signal(), keep: |open| |_id, entry| entry.ancestors.all(|a| open.contains(a)), window: Engine.const(Engine.every_row) },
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

Here `picked` is `Engine.keyed_maybe(cells.picked.signal(), Selected, Unselected)`, and `disclosure_of` and `toggle` are the app's.

The app gives the outline the rows that are in sight, flat and in order. This is the shape roc-signals documents for an outline: an ordered table drawn through `ordered_view_where`, whose `keep` lets through the rows whose parents are expanded (roc-signals `engine/Engine.roc` at 0.10.0). Any other source of rows works too, an `each` or a `table_view`, which is what a folder's listing uses.

Windows takes the whole tree as data, `Signal(ctx, List(TreeNode))`, with the expanded keys in a `TreeExpansion` signal and an `on_expand` event (roc-native-windows `platform/Ui.roc:2111-2144`), and has a second builder, `tree_grid`, for columns (roc-native-windows `platform/Ui.roc:2183-2202`). This keeps the rule that the app owns the expansion and hears a request. It differs in taking rows as elements, as this platform's lists do, so a row's cells are arbitrary elements with typed handlers, and one builder covers both because `NSOutlineView` is a table with columns.

## Host work

A new element, `ui-outline`, drawn by `OutlineBox`: a scroll view holding a view-based `NSOutlineView`. `ui-outline-row` children carry `depth` and `disclosure` attributes. `NSOutlineView` is a subclass of `NSTableView`, so cells, columns, selection and the row model's lazy rows are shared with the list.

- The tree. The data source answers `outlineView(_:numberOfChildrenOfItem:)`, `outlineView(_:child:ofItem:)` and `outlineView(_:isItemExpandable:)` from an index the host builds from the flat rows: a row's children are the rows after it, one deeper, up to the next row at its own depth or less. An item is the row's `Node`, a class instance that lives as long as the row, which meets AppKit's rule that an item keep its identity between reloads. A row more than one deeper than the row before it is a fatal error naming the outline and the row.
- Disclosure. A click on a triangle, or the Right or Left arrow key, asks the delegate `outlineView(_:shouldExpandItem:)` or `outlineView(_:shouldCollapseItem:)`. The host answers no and sends `disclose` at the row, with the text `expand` or `collapse`. When the engine's answer changes the row's `disclosure` attribute and inserts or removes its child rows, the host applies them with `insertItems(at:inParent:withAnimation:)` and `removeItems(at:inParent:withAnimation:)` and expands or collapses the item itself. `expanded` with no child rows shows an open triangle over nothing, which is a legal state for an empty folder.
- The outline column is the first declared column (`outlineTableColumn`).
- Selection, activation and deselection are the list's.

The cost model changes in one respect, and the docs must say so. An outline cannot hold a window of its rows: AppKit asks for the number of children of every expanded item, so the host needs every row in sight in the tree. Those rows are lazy, hole values until scrolled into sight, so the cost is the cost of a `Ui.list` over a `table_view`: one small node per row in sight, and views only for the screenful. Collapsed subtrees cost nothing, since the app does not supply their rows. `bench/rows` measured 1,000,000 held rows at 2.5 s and 1.6 GB (`bench/rows/README.adoc`), so an outline of tens of thousands of expanded rows is cheap and one of millions is not.

Everything runs on the main thread. `NSOutlineView` joins AppKit's entries in `host/interfaces.json`, with whatever the build's audit names.

## Modelling

Quint. This issue adds `models/outline_rows.qnt`. The precedent is the tree part of `roc-native-windows/models/scene_collections.qnt`. AppKit holds an expansion per item, the engine holds a `disclosure` per row and decides which rows exist, and the host stands between them.

- State: `rows`, the flat rows in order, each with a key, a depth and a disclosure; `open`, the items AppKit shows expanded; `asked`, disclose requests the engine has not answered; `highlight`, as in `list_selection`.
- Actions: `userExpand`, `userCollapse`, `arrowRight`, `arrowLeft`, `engineSetDisclosure`, `engineInsertRow`, `engineRemoveRow`, `engineMoveRow`, and `finish`, where the host rebuilds its index and applies the difference.
- Invariants: `invDepthsWellFormed`, the first row is at depth 0 and no row is more than one deeper than the row before it; `invIndexIsRows`, a walk of the host's index gives the flat rows in order; `invOpenIsEngine`, after `finish` the open items are exactly the rows that say `Expanded`; `invUserNeverOpens`, a user action alone changes neither `open` nor the rows; `invCollapsedHasNoChildren`; `invNoDanglingHighlight`.
- Witness runs: `expandThenCollapseParentTest`, `removeExpandedSubtreeTest`, `appRefusesExpandTest`, `leftRightKeysTest`, and `rowsArriveBeforeDisclosureTest`, where the child rows and the attribute come in one batch in either order.

Its host test is `host/tests/OutlineRowsModelTests.swift`. It replays the model's traces against an `OutlineBox`, with command batches for the engine's side and the delegate's methods called as a click calls them, restates the five witness runs, and runs a seeded walk. Replay only: every transition is on the main thread.

roc-star. Checksum's logic gains `Tree`, which turns a folder's listing and the set of expanded folders into the rows in sight. `examples/checksum/tests/star/correctness.roc` checks `Tree.rows_in_sight`: the rows are a subsequence of the listing in its order, a row is present exactly when every ancestor is expanded, depths obey the rule the host enforces, and `Tree.disclosure_of` says `Leaf` exactly for files and empty folders. `examples/checksum/tests/star/perf.roc` measures `rows in sight` from 1,000 to 64,000 files, `max_growth: Linear`, and `toggle one folder`, which must not grow with the listing. `tests/star/collections/correctness.roc` gains `disclosure-words`.

## Tests

Steps named as Windows names them (roc-native-windows `docs/spec-runner.adoc:61-96`): `(expand LOC)`, `(collapse LOC)` and `(expect-expanded LOC true)`, with `(outline-row "Documents")` as the locator. The dump of an outline lists its first rows with their depth and disclosure. Specs in `tests/apps/builders`, over a tree compiled into the fixture, expand a row, collapse its parent, expect the rows in sight, and expect the failure for a depth that jumps. Checksum's `folder` spec does the same over a fixture folder. A `bench/rows` mode builds an outline of 20,000 rows in sight and bounds the views created at mount by the screenful.

## Documentation

- `docs/ui.adoc`, a new section "Outlines" after "Lists" (reference): the two builders, the flat rows with depths, and who owns the expansion. The limits go here: the outline holds every row in sight, so its cost is that of `Ui.list` and not of `Ui.table_list`, collapsed subtrees cost nothing, and a depth that jumps stops the app with a message.
- `docs/lists.adoc` (how-to): a new section, "Show a tree", which derives the rows in sight from a tree and a set of expanded keys and answers a disclose request.
- `docs/architecture-views.adoc`, "Lists" (explanation): the host's index, why an outline cannot be windowed, and a Mermaid sequence diagram of one disclose request, from the click the host refuses to the rows the engine inserts. "The vocabulary on the wire" (reference) gains the two elements and their attributes.
- `docs/specs.adoc` (reference): the steps.
- Release note: "`Ui.outline` and `Ui.outline_row` show a tree, or a tree table with `columns`."

## Examples

Home: Checksum (`examples/checksum`). A folder the user verifies is shown as a tree table, with Name, Size and Result columns, folders that expand and collapse, and a failed file's row marked. It needs "Add folder handles: choose a folder, list it and open its children" for the listing, so until that lands the feature ships with its fixture alone. A reader learns from the new code how `Tree.rows_in_sight` flattens a listing and why the app, and not the outline, remembers what is expanded. `README.md` gains nothing.

`tests/apps/builders` gets an outline over a compiled-in tree, with and without columns.

## Open questions

- Should the outline keep the expansion itself, with `autosaveExpandedItems`? I recommend no. The app decides which rows exist, so it has to know what is expanded, and one owner is simpler than two.
- Should expanding with Option held (expand all descendants) be reported as its own request? I recommend reporting it as plain `Expand` for now.

## References

- roc-native-windows `platform/Ui.roc:2111-2228`, `platform/FluentCollections.roc:128-139`, `docs/ui.adoc` "Tree views".
- roc-signals `engine/Engine.roc` at 0.10.0: `OrderedTable`, `ordered_view_where`.
- https://developer.apple.com/documentation/appkit/nsoutlineview
- https://developer.apple.com/documentation/appkit/nsoutlineviewdatasource
- https://developer.apple.com/documentation/appkit/nsoutlineviewdelegate
