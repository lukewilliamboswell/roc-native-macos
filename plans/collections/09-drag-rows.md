---
title: Drag rows to reorder a list and to move them between lists
area: collections
kind: feature
size: L
depends_on: ["Let the app own which list row is selected", "Draw a hand-ordered table in a windowed list", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate", "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/Rows.swift, host/elements/Lists.swift, host/window/Views.swift, host/effects/Files.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/interfaces.json, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, examples/todos, examples/todos/logic, examples/todos/tests/star, tests/apps/builders, bench/app, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, models/row_drag.qnt, tests/star/collections, host/tests/RowDragModelTests.swift]
---

A user can drag a row to another place in its list, or onto another list in the same app, and the app hears which rows went where. Today the only drag the host handles is a file drop from Finder onto `Ui.drop_zone` (`host/effects/Files.swift`), and no element registers a pasteboard writer or internal drag type.

## Proposed API

```roc
## A row's key as text: what a drag carries and what a drop names the row
## by. Any item row that can be dragged, or that sits in a list accepting
## drops, must be `Keyed`.
RowKey(ctx) : [Unkeyed, Keyed(Signal(ctx, Str))]

## Whether a user can drag a row. The channel names the kind of item
## ("todo", "card"); a list accepts drops only from channels it lists.
RowDrag : [Fixed, Draggable(Str)]

RowProps(ctx) := {
	key : RowKey(ctx) ?? Unkeyed,
	drag : RowDrag ?? Fixed,
	# and existing RowProps(ctx) fields
}

## Where dragged rows landed relative to the target list.
DropPlace : [First, Last, Before(Str), After(Str)]

## One drop on a list: the dragged channel, the dragged row keys in source
## order, and where they landed.
RowDrop : { channel : Str, keys : List(Str), place : DropPlace }

## Channel filter and handler for a list accepting row drops.
AcceptDropsProps(ctx) := {
	channels : List(Str),
	on_drop : HandlerOf(ctx, RowDrop),
}

ListDrops(ctx) : [RefuseDrops, AcceptDrops(AcceptDropsProps(ctx))]

ListProps(ctx) := {
	drops : ListDrops(ctx) ?? RefuseDrops,
	# and existing ListProps(ctx) fields
}
```

```roc
Ui.ordered_list(
	{
		label: "To-dos",
		drops: AcceptDrops({
			channels: ["todo"],
			on_drop: Engine.handle(|drop| [cells.todos.rows.update(|table| apply_drop(table, drop))]),
		}),
	},
	SelectMany({ table: cells.todos }),
	{ query: cells.filter.signal(), keep },
	|key, todo| Ui.table_row({ key: Keyed(key.map(|id| id.to_str())), drag: Draggable("todo") }, [title(todo)]),
)
```

What is there to build on:

- `Ui.ordered_list` (`platform/Ui.roc`) with `SelectOne` or `SelectMany`. The engine keeps the selection by key, and a moved row keeps its views and stays selected. `RowKey` and `RowDrag` belong on `TableRowProps` too.
- `RowSelection.show(key)` in a handler scrolls the list to a row after the drop.
- To-Do's `moved` in `examples/todos/src/main.roc` moves a task on the page and saves it. A drop is one call for each task dragged. `moved_down` in `tests/apps/builders` moves several selected rows and keeps their order.
- `next_place` in To-Do passes the tasks that the filter hides. A drop names the shown row beside it, so hidden rows need nothing.

`DropPlace` mirrors `Engine.Place(k)` with text keys so `apply_drop` maps keys back into `OrderedTable.move` calls in order. A sorted `table_list` can also accept drops from another list and ignore `place`.

For Windows precedent, `roc-native-windows/platform/AdvancedPrimitives.roc:1186-1299` allows drag/drop on arbitrary elements (`Before`, `After`, `Inside`) and `roc-native-windows/platform/FluentDataGrid.roc:718-727` reports `{ source, target, placement }`. Limiting drags here to list rows lets AppKit draw the insertion line, auto-scroll during drag, and animate gaps (`Inside` arrives with `10-outline.md`).

## Wire encoding (`platform/ListWords.roc`)

- `drag` attribute on `ui-row`: `"fixed"` or `"draggable:" ++ channel` (rejecting empty channel or channels containing `\n` or `\t`).
- `key` attribute on `ui-row`: non-empty string without `\n` (`""` or `\n` calls `fatal` when dragging or when adjacent to a drop gap).
- `drop-channels` attribute on `ui-list`: `""` (`RefuseDrops`) or `\n`-joined channel names (`AcceptDrops`, refusing empty list or empty/newline channel names before reaching the wire).
- `drop` event payload on `ui-list`: line 1 = channel, line 2 = place (`"first"`, `"last"`, `"before:" ++ key`, `"after:" ++ key`), lines 3+ = dragged row keys in source order (`ListWords.parse_row_drop : Str -> Try(RowDrop, [BadRowDrop(Str)])`).

## Host work

- Pasteboard type: Register one private UTI derived from `Bundle.main.bundleIdentifier` (or process name when unbundled), e.g. `com.roc-native-macos.row-drag.<id>`, carrying `"<channel>\n<key>"` per dragged `NSPasteboardItem`.
- Drag source (`tableView(_:pasteboardWriterForRow:)`):
  - Return `nil` if the row is a placeholder, a `SectionHeader`, or `drag` is not `"draggable:..."`.
  - If `key` is missing, empty, or contains `\n`, call `fatal` naming the list.
  - When the dragged row is selected, AppKit invokes `pasteboardWriterForRow:` for each held selected row; skip any selected row that is `Fixed` or a `SectionHeader`. Set `setDraggingSourceOperationMask(.move, forLocal: true)` and `[]` for `forLocal: false` so drags never leave the app (out-of-app file drags belong to `files/11-drag-files-out.md`).
- Validation (`tableView(_:validateDrop:proposedRow:proposedDropOperation:)`):
  - Require `info.draggingSource` to belong to a `ListBox` in the live `Host` and read the private pasteboard items once for a drag, when `info.draggingSequenceNumber` is new. The channel and the set of dragged keys are kept until the drag ends, so a pointer move reads nothing. Reject foreign pasteboards or channels not in `drop-channels` (returning `[]`).
  - Clamp `proposedRow` into `0...table.numberOfRows`. If `proposedDropOperation == .on`, retarget to `.above` via `tableView.setDropRow(clampedRow, dropOperation: .above)`. Return `.move`.
  - Runs strictly in memory against cached attributes with zero turns. Each call is a `drop-validate` in the capture and each read a `pasteboard-read`.
- Acceptance (`tableView(_:acceptDrop:row:dropOperation:)`):
  - Re-verify accepted channel and extract dragged keys (`keys`) in source order; if empty, return `false`.
  - Resolve `DropPlace` against the target list's currently held rows without ever naming any key in `draggedKeySet` (for same-list reorders):
    - If `table.numberOfRows == 0` (empty target list): `first`.
    - Otherwise scan downward from `clampedRow` for the first held `Item` row whose key is not in `draggedKeySet`; if found, `before:<key>` (or `first` if `clampedRow == 0` and target is unwindowed/at `start == 0`? Always `before:<key>` when a non-dragged row follows, or `first` when all rows below are dragged or at index 0 of an empty list).
    - If no non-dragged held `Item` row exists at or below `clampedRow`, scan upward from `clampedRow - 1` for the last held `Item` row not in `draggedKeySet`; if found, `after:<key>`.
    - If every held row in the target belongs to `draggedKeySet` (moving all held rows to a single-window target), emit `first` if `clampedRow == 0` else `last`.
  - Any held `Item` row inspected for `before:`/`after:` whose `key` is missing or contains `\n` calls `fatal` naming the list.
  - Dispatch `drop` on the target `ui-list` and return `true`.
- Windowing limit: Only rows currently held by `RowModel` can be dragged.

One drop costs one turn plus the app's `OrderedTable.move` updates. Everything runs on `@MainActor`. `NSPasteboardItem` joins AppKit in `host/interfaces.json` with Apple documentation provenance.

## Modelling

Quint. Add `models/row_drag.qnt` (`module row_drag_rules`). Precedent: `roc-native-windows/models/scene_dnd.qnt`.

- State: `phase` (`Idle` | `Dragging`), `carried` (`channel`, `keys`), `source` and `target` lists' held keys, `accepts` (target channels), `gap` (`None` | index).
- Actions: `beginDrag`, `validateDrop`, `acceptDrop`, `cancelDrag` (Escape or drop outside valid target), `engineRemovesRow`, `engineInsertsRow`, `engineMovesRow`, `windowMoves`.
- Invariants:
  - `invDropAfterDragBegan`: `acceptDrop` succeeds only while `phase == Dragging`.
  - `invOneDropPerDrag`: each drag emits at most one `drop` event and returns `phase` to `Idle`.
  - `invDropOnAcceptedChannel`: accepted drops match `accepts`.
  - `invPlaceNamesHeldRow`: any key in `Before(k)` / `After(k)` is currently held by `target` at accept time and is never in `carried.keys`.
  - `invNoDropAfterCancel`: `cancelDrag` returns to `Idle` with zero `drop` events.
  - `invPermutation`: applying `apply_drop` on a target holding `target` preserves the key set for intra-list reorders.
- Witness runs: `reorderWithinListTest`, `moveBetweenListsTest`, `refusedChannelTest`, `sourceRemovedDuringDragTest`, `listChangesUnderGapTest`.

Host replay test: `host/tests/RowDragModelTests.swift` shares the host's pure validation/place-resolution helpers with the `drag-row` spec step, replays generated traces against two `ListBox`es, restates all five witnesses, and runs a seeded walk on `@MainActor`.

roc-star.

- `tests/star/collections/correctness.roc`: `drop-words` round-trips `RowDrop` (including keys with spaces and punctuation) through `parse_row_drop` and refuses empty channels, empty keys, missing place, unknown place, and missing dragged keys.
- `tests/star/collections/perf.roc`: `drop words` decoding 1 to 4,096 keys with `max_growth: Linear`.
- `examples/todos/tests/star/correctness.roc`: `Todos.apply_drop` preserves the exact key set, places dragged items contiguously at `place` in their original relative order, leaves non-dragged items in order, and safely ignores keys missing from the table.
- `examples/todos/tests/star/perf.roc`: `apply drop` over 1 to 4,096 dragged keys at fixed list size (`Linear` in dragged keys) and over 250 to 16,000 todos for 1 dragged key (`Logarithmic` / sub-linear in list size).

## Tests

Add `(drag-row FROM (before TO))`, `(drag-row FROM (after TO))`, `(drag-row FROM first)`, and `(drag-row FROM last)` to `cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, and `host/driver/Spec.swift` (invoking the exact validation + acceptance paths without pointer simulation; refused channels fail the step with the reason). `tests/apps/builders` has two lists with distinct channels covering intra-list reorder, move to end, empty-target cross-list drop, multi-row drag, and refused channel. To-Do's `reorder` spec drags a task.

## Documentation

- `docs/ui.adoc`, "Lists" and "Events" (reference): `RowKey`, `RowDrag`, `DropPlace`, `RowDrop`, `AcceptDropsProps`, `ListDrops`, `drop` event, single-app scope, held-window drag scope, and missing-key fatal rule. Add types to `docs/search-config.tsv`.
- `docs/lists.adoc`, "Let the user order and edit a list" (how-to): add "Reorder by dragging".
- `docs/architecture-views.adoc`, "Lists" and "The vocabulary on the wire" (explanation & reference): private pasteboard UTI, gap place resolution without dragged keys, Mermaid state diagram of a drag, and wire grammar.
- `docs/specs.adoc` (reference): `(drag-row ...)`.
- Release note: "List rows can be dragged within and between lists: `RowProps.key` and `drag`, `ListProps.drops`."

## Examples

Home: To-Do (`examples/todos`). Users drag one or more selected tasks to reorder them (in the `Ui.ordered_list` that it has, with `tests/apps/builders` covering multi-list and refused-channel drops).

## Decisions

- Report `DropPlace` by row key rather than row index: In filtered or windowed lists, host indices do not match `OrderedTable` positions; keys map directly to `OrderedTable.move` without index translation.
- Report moves only (defer Option-drag copy): Restrict `setDraggingSourceOperationMask` to `.move` for local drags; if a future app needs drag-to-copy, add an explicit operation tag to `RowDrop` then.

## Performance

- **What can grow:** Rows held by a list, rows dragged at once, the length of their keys, lists on a page and pointer moves during a drag. A drag over a list must not depend on the size of its table, and costs no turn until the drop.
- **Record:** To-Do's `reorder` spec, and a `drag-row` scenario in `bench/app` with a table of 1,000, 16,000 and 128,000 rows, dragging one row and then 1, 64 and 1,024 selected rows.
- **Expected cost:** A drag and its validation make no turns and no commands. A drop is 1 turn, with payload bytes and allocations in proportion to the keys dragged, and commands for the rows that moved in sight only. A refused or cancelled drag costs no turn.
- **Look for:** A pasteboard read on a pointer move, `apply_drop` scanning the table once for each key, and a list reload after a drop.
- **Queries:** `turns`, `syncs` (`list-reload`, `row-materialize`, `command-bytes`), `allocations` and `input_latency`. `idle_work` has `drop-validate` and `pasteboard-read`, which is 1 for a drag of any length.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `RowKey`, `RowDrag`, `DropPlace`, `RowDrop`, `AcceptDropsProps`, `ListDrops`, `RowProps.key/drag`, and `ListProps.drops`; `platform/ListWords.roc` encodes/decodes them and rejects invalid keys/channels.
- [ ] `host/elements/Lists.swift` implements private local-only pasteboard drag/drop, validates channels, clamps drop rows, skips dragged keys when computing `Before`/`After`, rejects unkeyed/newline rows with `fatal`, and passes `host/interfaces.json` audit (`NSPasteboardItem`).
- [ ] `models/row_drag.qnt` passes `quint test` and `quint run --mbt` (all 6 invariants and 5 witnesses), and `host/tests/RowDragModelTests.swift` passes plain, ASan, and TSan runs.
- [ ] `tests/star/collections/{correctness,perf}.roc`, `examples/todos/tests/star/{correctness,perf}.roc`, `cli/Spec*.roc` + `scripts/src/Spec*.roc`, `tests/apps/builders` specs, and To-Do's `reorder` spec pass.
- [ ] The scenario `drag-row` of `bench/app` passes at its three sizes: a drag over the list and a drop of one row are `constant` in the table, and a drop is `linear` in the rows dragged.
- [ ] `docs/ui.adoc`, `docs/lists.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows/platform/AdvancedPrimitives.roc:1186-1299`, `roc-native-windows/platform/FluentDataGrid.roc:718-727`, `roc-native-windows/docs/guide-shells-and-grids.adoc`, `roc-native-windows/models/scene_dnd.qnt` (Windows precedent).
- `roc-signals` `engine/Engine.roc` at `0.10.0`: `Place`, `OrderedTable.move`.
- `https://developer.apple.com/documentation/appkit/nstableviewdatasource`, `https://developer.apple.com/documentation/appkit/nstableview/setdroprow(_:dropoperation:)`, `https://developer.apple.com/documentation/appkit/nspasteboarditem`.
