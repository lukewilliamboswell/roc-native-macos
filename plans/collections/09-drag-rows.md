---
title: Drag rows to reorder a list and to move them between lists
area: collections
kind: feature
size: L
depends_on: ["Let the app own which list row is selected", "Draw a hand-ordered table in a windowed list", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Lists.swift, host/Views.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, host/interfaces.json, examples/todos, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, platform/ListWords.roc, models/row_drag.qnt, tests/star/collections, examples/todos/logic, examples/todos/tests/star, tests/apps/builders, host/tests/RowDragModelTests.swift]
---

A user can drag a row to another place in its list, or onto another list of the same app, and the app hears which row went where. Today the only drag the host takes part in is a file dropped from Finder onto a `Ui.drop_zone`: `DropZoneView` registers the file URL type (`host/Files.swift:449`) and nothing else in the host registers a dragged type or starts a drag.

## Proposed API

```roc
## A row's key as text: what a drag carries and what a drop names the row
## by. A row that is dragged, or that sits in a list accepting drops,
## must be `Keyed`.
RowKey(ctx) : [Unkeyed, Keyed(Signal(ctx, Str))]

## Whether a user can drag a row. The text is its channel, which names
## what kind of thing the row is ("todo", "card"); a list accepts drops
## only of the channels it names.
RowDrag : [Fixed, Draggable(Str)]

RowProps(ctx) := {
	key : RowKey(ctx) ?? Unkeyed,
	drag : RowDrag ?? Fixed,
	# and the fields it has
}

## Where dragged rows were dropped: the engine's `Place`, with the key of
## the row they landed beside as text.
DropPlace : [First, Last, Before(Str), After(Str)]

## One drop on a list: the channel of the dragged rows, their keys in the
## order they had in their list, and where they landed.
RowDrop : { channel : Str, keys : List(Str), place : DropPlace }

ListDrops(ctx) : [
	RefuseDrops,
	AcceptDrops({ channels : List(Str), on_drop : HandlerOf(ctx, RowDrop) }),
]

ListProps(ctx) := {
	drops : ListDrops(ctx) ?? RefuseDrops,
	# and the fields it has
}
```

```roc
Ui.ordered_list(
	{
		drops: AcceptDrops({
			channels: ["todo"],
			on_drop: Engine.handle(|drop| [cells.todos.update(|table| apply_drop(table, drop))]),
		}),
	},
	cells.todos,
	|key, todo| Ui.row({ key: Keyed(key.map(|id| id.to_str())), drag: Draggable("todo"), selected, on_select }, [title(todo)]),
)
```

`apply_drop` is the app's: it turns the text keys back into its key type and moves each dragged row with `OrderedTable.move`, keeping their order.

`DropPlace` is the engine's `Place(k)` with text keys, so a drop on an ordered table is one `move` per dragged row. An app with a sorted `table_list` can still accept drops from another list and ignore the place.

Windows makes any element a drag source and any element a drop zone, with a channel and a text payload, and reports `Before`, `After` or `Inside` for the zone under the pointer (roc-native-windows `platform/AdvancedPrimitives.roc:1186-1299`); its grid reports a reorder as `{ source, target, placement }` (roc-native-windows `platform/FluentDataGrid.roc:718-727`). This keeps the channel and the text key and limits both ends to list rows, where AppKit draws the insertion line, scrolls the list during the drag and animates the gap. Dropping on a row, Windows' `Inside`, comes with outlines.

## Host work

The drag source. `tableView(_:pasteboardWriterForRow:)` returns, for a row whose `drag` attribute names a channel, an `NSPasteboardItem` holding one private type, named from the app's bundle identifier (or the program's name when it is not in a bundle), whose string is the channel and the key. A row with no channel returns nil and cannot be dragged. When the dragged row is part of the selection AppKit drags every selected row the table holds.

The destination. A list with `drop-channels` registers the private type. `tableView(_:validateDrop:proposedRow:proposedDropOperation:)` reads the channel from the pasteboard and refuses any channel the list does not name, retargets a drop proposed on a row to the gap above it with `setDropRow(_:dropOperation:)`, and answers `.move`. `tableView(_:acceptDrop:row:dropOperation:)` sends one `drop` event on the list. Its text is the channel, the place and the keys, one a line. The place comes from the rows beside the gap: `before KEY` of the row below it, `after KEY` of the last row when the gap is at the end, `first` or `last` when the list is empty or the gap is at an end of the whole table.

`key` crosses as the attribute `key` on `ui-row`. Rows beside a gap the user can see are held by the list, so their keys are always known, in a windowed list too. A draggable row, or a row beside the gap, with no `key` is a fatal error naming the list, and so is a key that holds a newline.

Drags stay inside the app: `setDraggingSourceOperationMask(_:forLocal:)` allows a move for local drags and nothing for other apps, and the private type means nothing to them. Dragging files out of the app is the files area's.

A windowed list drags only rows it holds, which is what the user can see or has just scrolled past. A selection that reaches outside the window drags its held rows; the manual says so.

The cost is one turn per drop, and the engine's cost of the moves. During the drag AppKit asks `validateDrop` many times a second; it reads attributes and makes no turn.

All of the delegate calls and the event run on the main thread. `NSPasteboardItem` joins AppKit's entries in `host/interfaces.json`, with whatever the build's audit names.

## Modelling

Quint. This issue adds `models/row_drag.qnt`. The precedent is `roc-native-windows/models/scene_dnd.qnt`. A drag lasts many passes of the run loop, and the engine can change either list while it is in the air.

- State: `phase`, idle or dragging; `carried`, the channel and keys on the pasteboard; `source` and `target`, each list's held keys in order; `accepts`, the target's channels; `gap`, the proposed place, or none; counts of drags begun and drops sent.
- Actions: `beginDrag`, `validateDrop`, `acceptDrop`, `cancelDrag` (Escape, or a release where nothing accepts), `engineRemovesRow` and `engineInsertsRow` and `engineMovesRow` in either list during the drag, and `windowMoves`.
- Invariants: `invDropAfterDragBegan`; `invOneDropPerDrag`; `invDropOnAcceptedChannel`; `invPlaceNamesHeldRow`, the key in a place is a row the target holds when the drop is sent, and is none of the dragged keys; `invNoDropAfterCancel`; `invPermutation`, applying the drop's moves to the target's order keeps its key set.
- Witness runs: `reorderWithinListTest`, `moveBetweenListsTest`, `refusedChannelTest`, `sourceRemovedDuringDragTest` (the drop still names the key, and the app's `move` of a key it no longer holds changes nothing), and `listChangesUnderGapTest`.

Its host test is `host/tests/RowDragModelTests.swift`. The delegate's validation and acceptance are two functions that the `drag-row` spec step and the test both call; the test replays the model's traces against two real `ListBox`es, restates the five witness runs, and runs a seeded walk. Replay only: every transition is on the main thread.

roc-star. `tests/star/collections/correctness.roc` gains `drop-words`: the decoder in `platform/ListWords.roc` accepts every payload the host's grammar can produce, with keys that hold spaces, and refuses a payload with no channel, an unknown place or no keys. `tests/star/collections/perf.roc` gains `drop words`, decoding 1 to 4,096 keys, linear. `examples/todos/tests/star/correctness.roc` gains a target over `Todos.apply_drop`: the key set is kept, the dragged to-dos end together at the place in the order they had, and every other to-do keeps its order. `examples/todos/tests/star/perf.roc` gains `apply drop`, linear in the dragged keys and flat in the size of the list.

## Tests

`(drag-row FROM (before TO))`, `(drag-row FROM (after TO))` and `(drag-row FROM last)` run the same validation and acceptance the delegate runs, without a pointer or a pasteboard server: a refused channel fails the step with the reason. Specs in `tests/apps/builders`, which has two lists with different channels, cover a move up, a move to the end, a move between the lists and a refused drop. To-Do's `reorder` spec drags a task.

## Documentation

- `docs/ui.adoc`, "Lists" (reference): `RowKey`, `RowDrag`, `ListDrops`, `RowDrop` and `DropPlace`, with the rules that keys cross as text, that a drag carries only rows the list holds, that drags never leave the app, and that a draggable row without a key stops the app with a message. "Events" gains `drop`.
- `docs/lists.adoc`, "Let the user order and edit a list" (how-to) gains the step "Reorder by dragging": the channel, the keys and applying a drop.
- `docs/architecture-views.adoc`, "Lists" (explanation): the private pasteboard type and why a place names a held row, with a Mermaid state diagram of a drag from its start to a drop or a cancel. "The vocabulary on the wire" (reference) gains the attributes and the event's grammar.
- `docs/specs.adoc` (reference): the step.
- Release note: "List rows can be dragged within and between lists: `RowProps.key` and `drag`, `ListProps.drops`."

## Examples

Home: To-Do (`examples/todos`). The user drags a task to reorder it, as in Reminders, and several selected tasks move together. The rework of To-Do's rows belongs to "Draw a hand-ordered table in a windowed list", which this issue waits on. This issue adds one handler to the reworked row, the drop's `on_drop`. A reader learns from the new code what a channel is for and how `Todos.apply_drop` keeps dragged tasks in their order. `README.md` gains nothing.

To-Do has one list, so the drag between lists and the refused channel ship in `tests/apps/builders` and have no example.

## Open questions

- Should a drop report positions instead of keys, for lists whose rows have no natural text key? I recommend keys. A position in a filtered or windowed list is not a position in the table, and the app would have to map it back.
- Should the copy operation (Option-drag) be reported? I recommend not yet: report moves only, and add an `operation` field when an app needs to copy.

## References

- roc-native-windows `platform/AdvancedPrimitives.roc:1186-1299`, `platform/FluentDataGrid.roc:718-727`, `docs/guide-shells-and-grids.adoc` (grid, sticky chrome and drag).
- roc-signals `engine/Engine.roc` at 0.10.0: `Place`, `OrderedTable.move`.
- https://developer.apple.com/documentation/appkit/nstableviewdatasource
- https://developer.apple.com/documentation/appkit/nstableview/setdroprow(_:dropoperation:)
- https://developer.apple.com/documentation/appkit/nspasteboarditem
