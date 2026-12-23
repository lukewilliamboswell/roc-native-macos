---
title: Keep a selection by row, so it survives a search and stays cheap
area: collections
kind: feature
size: L
depends_on: []
needs_roc_signals_release: yes
touches: [platform/Engine.roc, platform/Ui.roc, platform/ListWords.roc, bench/app, examples/contacts, tests/apps/paged, tests/star/collections, tests/apps/builders, host/elements/Lists.swift, host/elements/Tiles.swift, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc]
---

A person can select every row of a million-row list, sort it, search it and delete the selection, and the selection adds little to any of these steps. Today a gesture is one turn at any size, but its handler receives a key for every row and the app adds each to a table. That work grows with the selection, in the handler and in the table.

## What a selection means

A selection is a set of rows, not of positions. This decides the design, because a range is only a short way to write that set at the moment of the gesture.

| Change after the gesture | The person sees |
|---|---|
| Sort | The same rows selected, now apart from each other |
| Search | Matching rows still selected. Hidden rows stay in the selection and return with it |
| Insert between the ends | The new row is not selected |
| Edit, also one that moves the row | The row keeps the state it had |
| Delete | The row leaves the selection, for good. If its key is added again in a later turn, the row is not selected |
| Edit that makes a row a heading | The row leaves the selection, as if it were deleted |
| Replace the whole table | Rows whose keys are still there keep their state. The others leave |

One rule covers them: **a row that leaves the table is no longer selected, and a row that a query hides stays selected.** What counts is the end of a turn, so a turn that takes a row out and puts it back has only edited it. Replacing the table ends the turn so far in this sense.

An app therefore hides rows with the view's query, and not by building a smaller table. The manual says both beside the search example: hide with a query, and only the end of a turn counts.

An app that wants a filter to clear the selection does so in the handler that changes the filter.

## The settled form

**A selection belongs to one table cell and is a set of its rows' serials.** `TableCore` gives each row a serial when its key enters the table, keeps it through edits and never uses it again in that table. The set needs no order and no keys. A sort or a search changes nothing in it, a hidden row is an ordinary member, and a row on screen is one test by the serial that its entry in the view already has.

The set is bits, in chunks of 4,096 serials. A chunk without a member holds nothing, so memory follows the members. What the serials that have come and gone cost is one empty entry for each 4,096 of them. Runs were considered: after a sort a range covers scattered serials, and the runs become as many as the rows.

| Step | Work |
|---|---|
| Click, Command-click | One bit |
| A range | The rows between the two ends in the order on screen |
| Select All | The rows shown, in whatever order their serials are |
| Sort, search | None for the set. The number of selected rows shown is counted for each view that the app asks about, in one pass when its query or the table's rows change |
| A turn that writes some rows | The rows it wrote |
| A turn that replaces the table | One lookup by key for each row of the new table, and none if nothing is selected |

A gesture names positions and the order's version, as today. The engine turns them into serials through the view's sequence. No gesture can name another version, and the engine stops if one does. An `OrderedTable`'s sequence holds keys without serials, so there a range costs a lookup for each row.

**A gesture costs the rows it names.** The rules module takes every row of the view today, which would make a click cost the whole list. In the engine it takes the serials of the named rows instead, and the sequence is asked for those alone. For a command, the bit is tested before the query.

**A Shift-click is one gesture in this order:**

1. Find the blocks to replace. A block is a run of selected rows in the order on screen, up to the first row on each side that could be selected and isn't. A heading doesn't end it. The blocks that hold the anchor or the clicked row are replaced, as AppKit does. One that only ends beside such a row stays.
2. Take their rows out.
3. Add the rows from the anchor to the clicked row that can be selected. A heading in a range that an edit later makes an ordinary row isn't selected, also when a step makes that range longer: an edit never selects a row.

The app, the rows and the count see only the result. The work is the rows of the old blocks and of the new range. Selected rows that a search hides belong to no block and stay.

**When the anchor's row is gone, so is the anchor.** The anchor belongs to the order it was set in, as today: a row that left or that a search hides has changed the order, and a new order ends it. It also ends when its row can't be selected any more or is no longer selected. The engine knows that for a row outside the window too, so the list doesn't have to guess. Without an anchor, a range starts at the last block on screen, or at the first row if none is selected, as the manual says today. The engine always knows that block, so the cases where the list can't tell go away.

**Shift-Command-click toggles the row,** like Command-click, and moves the anchor in the same way.

**A list selects what AppKit's own table selects.** A plain `NSTableView` gets the same clicks and keys, and what it answers after each is a data file beside the engine's test. The engine differs in two places, on purpose:

- **A key press that changes nothing.** When a click joins two blocks, AppKit lets the next Shift-arrow change nothing. In our list every press moves the edge.
- **Shift-Space.** AppKit has no such key. A row that it takes out stays out, also at the end of the list, and the next step that extends starts a range beside it. If that row is in a block, the block grows at its other end, as in AppKit after a Command-click.

A step that extends moves one edge of a block of selected rows and drops no other row. A Shift-click makes a range in place of the blocks at its two ends.

**A range has two ends, and the engine keeps both.** The *anchor* stays and the *focus* moves. roc-native-windows uses the same two words. Both are stored beside the selection, with the list they belong to, so a list that shows the same table elsewhere starts without them. There are seven gestures: `Only`, `Toggle` and `Extend` name a row by position and order, `Everything` and `Nothing` name none, `Step({ by, extend })` moves the focus, and `Activate` opens a row. `by` counts the rows that can be selected, up or down, and a step stops at the first or last row that can be selected. A step past the end is therefore how a list goes to its first or last row, and `by` can also be a page.

| Key | Gesture |
|---|---|
| Up, Down | `Step` by one row |
| Option with Up or Down | `Step` to the first or last row |
| Shift with any of these | The same with `extend`. Other selected rows stay, as after a Shift-click |
| Shift-Space | `Toggle` of the row at the focus. If that takes it out, a step that extends leaves it out and starts another range at the next row |
| Page Up, Page Down, Home, End | No gesture. They scroll, as in other Mac apps |
| Command with Up or Down | No gesture. The app can use it as a shortcut |

**A step starts at the focus.** These cases need a rule:

- **The row is still shown, at another place,** such as after a sort. The step starts there, and a step that extends goes on with the same range: anchor and focus go with their rows. Rows that arrive, leave or become headings never move the range to another block.
- **The row is gone,** because it was deleted, is hidden by a search or can't be selected any more. The step starts at the place the row last had. Down selects the row that is there now, and Up the one before it. A step that extends goes on from the edge of the block that the row was in, and from another block only when no row of that one is left.
- **The app took the row out of the selection.** The step goes on from the last block. If nothing is selected, Down selects the first row and Up the last. A user who takes the row at the focus out with Shift-Space keeps the focus.
- **The row it reaches is a heading.** The step goes on in the same direction to the next row that can be selected. If there is none, it takes the nearest one behind.

**Return and a double-click are gestures too.** `Activate` names a place for a double-click and none for Return. Return opens the row at the focus wherever it is, also when the list hasn't loaded it. If that row isn't selected any more, it opens the last selected row shown, such as one the app selected. If no selected row is shown, there is nothing to open. A double-click opens the row at its place in the same turn, after it selects it. The list's handler gets the row's key.

**A drag becomes one gesture, which isn't built yet.** The host sends a drag over several rows as `Only` and then `Extend`, so `on_change` runs twice. If the app refuses the row where the drag began, `Only` does nothing and `Extend` starts at the anchor of an earlier range. `Drag({ from, to })` selects the rows between the two that can be selected. The anchor is the first of them seen from `from`, and the focus is the last towards `to`. If there is none, the selection stays. It lands before `paged_list` and `table_tiles`, which use the same gestures.

**A drag selects the rows that are highlighted when the person lets go.** The list doesn't do that yet when rows come or go during the drag, in two cases:

- **The drag ends on one row, at the index where it began.** In a list that selects one row, press row 1. A turn puts a row in front of it, so it is row 2 now. Drag down and back to index 1 and let go. The new row is highlighted, but the list takes the drag for a click and sends the pressed row.
- **The pressed row is deleted during a drag over two rows,** and the next one takes its place.

A click without a drag still means the row that was pressed, wherever it is by then, and does nothing if that row is gone. The list therefore has to know whether the pointer reached another row, which the highlighted index doesn't say. `WaitingInputTests` gets both sequences as steps, and what the app selects must be the rows that were highlighted at the release.

**A step that extends costs the rows between the old focus and the new one.** Doing the Shift-click over again would cost the whole range each time a held key repeats. The engine does the range over again only if something else changed the selection since.

**Every key press and click counts, in order, with its own turn.** None is merged with another, replaced or given up. A turn is synchronous on the main thread, and macOS keeps the next event until it has ended, so a gesture has nothing to wait for. A held key is answered by fast steps, not by fewer. The engine has every row's key, so a gesture works on a row that the list hasn't loaded. What `paged_list` and the grid do today goes away with the change: a waiting click is refused if the rows change first, all input of the window stands behind it, and Shift reads its way to the ends of a block that the list doesn't know, one request after another. The number of requests grows with the block until this plan lands. The gesture gives up, with an `input-ignored`, when the app changes the rows or the selection three times before it is done.

**A gesture never names an old order.** `Step`, `Everything` and `Nothing` name none. A click names a place in the order that the list has, and no turn can come between the click and its event. A gesture that names another order is therefore a fault of the host, and the engine stops with a message instead of dropping what the person did.

**A list scrolls only in answer to its own gesture.** Each gesture has a number. The view answers it in an attribute, with that number and the place of the focus, or with none if the app refused that row. A sort, a search and a selection by the app write nothing there, so what the person is looking at stays where it is.

**The selection says which rows can be selected,** with `selectable : k, v -> Bool`. A heading is known today only by its template's `kind`, which the engine can't read for a row that was never built. Every way into the selection uses the function: gestures, Select All and keys that the app sets. A written row that can't be selected any more leaves at the end of the turn. After `update_all` or a replacement that takes one pass over the rows, and only while something is selected.

**At the end of a turn the engine settles the selection**, whether a list shows the table or not. The table's change record can't serve for it: `update_all` empties it and records nothing after, and an ordered table drops it after many moves. A table with a selection therefore keeps a record of its own, and no other table pays for one: the key and serial of each row that was there when the turn began and has been taken out since. Nothing clears it before the turn is settled. If the key is not there at the end, the bit is cleared. If it is there under a new serial, the bit moves to it.

**A replaced table** starts its serials at 0 again. Inside a write the table can't see the selection, so each old table waits for the end of the turn with its own record of rows that left. There the engine takes them in order: it settles the first, makes the set again from the keys that the next one has too, settles that, and so on. One turn can thus replace a table several times. That needs the old rows, so there are three ways to replace a table that has a selection:

- `set` on the cell, and a reset of the store, keep the old rows until the turn is settled. They have a way of their own, because an `update` has lost the old rows when the engine learns of the replacement.
- `replace_all(table)`, an operation of the table, for use inside `update`. It owns the old rows and moves them into the new table's record. `set` uses the same record.
- An `update` whose function returns an unrelated table stops with a message that names both. It does so also when nothing is selected, so that an author meets it in the first test and not after a release.

**A selection knows its cell and epoch,** and the engine stops with a message if either differs, such as for a list that was given another table's selection. The epoch rises with every replacement, also while the set is empty.

**No work is spread over several turns.** Each step above is at most one pass over the rows, in a turn that already sorts, filters or hashes them or was asked for all of them. `bench/app` compares each with the same turn without a selection. Where a turn is too long, the list belongs in a `paged_list`. At 200,000 rows Select All and a replaced table are both past the 10 ms of a turn in the build we ship, although each is linear. That build is unspecialized because of `specialized-crashes` and `specialized-wrong-write` in `UPSTREAM_COMPILER_BUGS.md`. Specialized, each took a small part of that time.

### What was tried

A small module of these rules agrees with a model of plain lists of keys over random walks of up to 60 turns: inserts, deletes, keys taken out and put back, `update_all`, replaced tables and resets, rows that become headings, all also mixed in one turn, and between them sorts, searches, ranges, Select All and keys set by the app. Eleven faults put in on purpose were all found, among them a second replacement that overwrites the first. The table is the engine's own, but there is no view, store or host, and an ordered table's bounded record is not in it.

Counted in the build we ship, Select All, a range and a replaced table allocate about one list of what they cover and never once for each row, also when the serials are scattered. A click copies one chunk and the list of chunks, about 2 kB for 200,000 rows. The record of rows that left and `replace_all` were counted in a copy of the engine's table at 2,000, 20,000 and 200,000 rows, in four kinds of build. The record costs the rows that left and nothing for the size of the table, also when 1,000 rows leave in one turn. Moving the old rows copies nothing: `replace_all` allocates the new table and a few small things, also when a turn does it three times. A table without a selection costs what it does today.

Settling a turn costs the rows that it wrote and nothing for the table's size, in every kind of build. That took care: without specialization, a closure that captures a table and looks up a key in it copied every row of the table, 21 MB for one deleted row of 200,000, and every result was right. The rules therefore look keys up in loops that fill a list. `fuzz/settle-scaling` in roc-signals holds it, and the engine's own steps need the same care.

After 300,000 rows had come and gone in a table of 2,000, all selected, the set was still about a thousand bytes.

An earlier form kept runs of positions together with the order they were made in. It can't hold a selection made in two searches, because neither order has all the rows, and it kept a second sequence alive.

### Orders that did not change

Today a rewritten table always gets a new order version, even if each row stays in place. A save in Contacts that moves nothing therefore ends the anchor. After a rebuild (Behind, Rewritten and Many), `View.follow` and `OrderedView.follow` compare the old keys with the new ones by position, lengths first, and stop at the first difference. They report a new order only if there is one. A changed query always counts as a new order.

## A swap out of sight

An app can swap selected rows outside the window for as many others, such as with a "Select Next" command that doesn't scroll to its row. The list then still believes the old rows are selected, because it compares only the number of selected rows with what its gestures lead to. A Shift-click after that can start at a row that is no longer selected, and select everything between. This is a defect in the list today.

A refused gesture has the same cause in one case. The list looks at the rows it holds when the turn of a gesture ends, so it notices a refusal of any row in the window. If a gesture changes only rows outside the window, no row can say that the app refused it. An example is Shift-Option-Down when the range starts and ends out of sight. The number of selected rows then stays as it was, which can also mean that the app answers later, so the list goes on believing that the rows are selected. The same is true if the app refuses a row and moves the window in one handler.

With the selection in the engine, the list has nothing to believe: it asks the engine what is selected, and `count` in `Many` goes away.

## A gesture that waits for its row

A `table_list` sends each gesture at once with its place, and waits for nothing. In `paged_list` and the grid of a table, `table_tiles`, a gesture whose row is outside the loaded window still waits in the host until the row arrives. No input is lost: the wait keeps its place in the window's queue, and what the person does in that window after it stays behind it. The specs `paged-quick`, `paged-held` and `paged-unread` hold this for `paged_list`.

The cost is that the window takes no more input until the row arrives, or its request ends. With the selection in the engine or the worker, no gesture waits: the list sends each one at once with its position, or with the row if it has it, and the engine or the worker finds the row. The grid sends its gestures in the same way, a double-click included. The change that moves the last of the two removes `host/app/WaitingGestures.swift` and the waiting steps of `TurnQueue`.

## Proposed API

```roc
## Two cells of a store, described together: the table's and its selection's.
Engine.selectable_table : { rows : Table(k, a), selectable : (k, a -> Bool) } -> Cells(st, _, SelectableTable(st, k, a))
SelectableTable(st, k, a) : { rows : Cell(st, Table(k, a)), selection : RowSelection(st, k), rules : RowRules(Table(k, a), k, a) }

## Every selected row, those that a search hides included.
selection.len_with_hidden : () -> Signal(ctx, U64)

## Whether each drawn row is selected.
selection.rows : () -> Selection(ctx, k, Bool)

## How many of the selected rows a view of the table keeps. The app names the
## view by the query and plan that it also gives to a list. It is a site, as
## `derive` is, because it keeps its count: a click corrects the count from the
## keys that changed and never passes over the table.
Engine.selected_in : SelectableTable(st, k, a), { query : Signal(ctx, q), plan : (q -> QueryPlan(k, a, s)) }, (Signal(_, U64) -> Elem(_)) -> Elem(ctx)

## For a handler only: the keys of the selected rows that a view shows, in
## its order, worked out when the handler runs.
Engine.handle_shown : SelectableTable(st, k, a), { query : Signal(ctx, q), plan : (q -> QueryPlan(k, a, s)) }, (Iter(k), payload -> List(Write(st))) -> HandlerOf(ctx, payload)

## What an app sets itself. A key that isn't in the table is left out.
selection.select : List(k) -> Write(st)
selection.add : List(k) -> Write(st)
selection.remove : List(k) -> Write(st)

## The gestures of a list, for the `ranges` of its view. The host sends one
## event for each click and key press, and the view answers in `answer`.
Engine.row_gestures : SelectableTable(st, k, a), {
	event, order, answer,
	read : Str -> { number : U64, order : U64, gesture : Gesture },
	on_change ?? NoHandler,   # after a gesture that changed the selection; gets Chosen(k)
	on_activate ?? NoHandler, # gets the key of the row to open
} -> RowGestures(ctx, k, a)
Gesture : [Only(U64), Toggle(U64), Extend(U64), Everything, Nothing, Step({ by : I64, extend : Bool }), Activate([Focus, At(U64)])]
Chosen(k) : how many rows are selected, and their keys if the app asks
```

`selectable_ordered_table` is the same for an ordered table. The selection has a cell of its own, so a click wakes none of the table's readers. What the API must allow is this:

- **A list needs no state for its gestures.** Neither the app nor the host keeps an anchor, a focus or a count.
- **A list takes the selection** in place of `on_select_range`, `on_select_all` and `count`, and the engine applies each gesture to it. The rows' `selected` signal reads it too.
- **A command acts on the rows shown.** It names the same query and plan as the list, so a button outside the list works, also when the list isn't mounted. The view's sequence is out of its reach, so the engine makes one pass over the table, tests the bit first and the query second, and sorts only what is left. The keys exist only for a handler, because a label that read them would repeat that at each change.
- **A number belongs to a view, not to a list.** Two lists with different queries have two numbers, and with no list on screen the number is still right, so a button may depend on it. It is a signal like any other, so a label placed before the list has it in the same turn. A name says so where hidden rows are included. This is a rule of the API and not of an app.
- **An app can select rows itself,** such as for "Select Next". The keys are looked up at the end of the turn, so a handler can insert a row and select it in either order.
- **An app can refuse.** An optional handler on the list runs in the same turn, after the gesture is applied and before any command goes to the host. It gets the number of selected rows first and the keys only if it asks for them, and calls `select` with the rows it allows. A refused row is then never drawn as selected.
- **An app that deletes does nothing more.** The rows leave the selection with the table.

A single selection is the same value with at most one row. Accessibility and typing to select send the same gestures.

### Paged lists

The page doesn't have the table, so its worker keeps the selection. `paged_list` keeps one handler, `on_gesture`, which receives one row, a place or a step, with the page's question and version, and the app sends it to the worker. The worker applies it with the same rules module, which the platform exposes for this, and each page it answers says which of its rows are selected and how many are in all. No gesture is refused when the worker's data has another version by then. A click on a drawn row names its key, and is applied to that row wherever it is now. A click on a row that isn't loaded names only a place, because the person saw no row there, and is applied to the row at that place. Steps name neither. Until it answers, the page shows a waiting gesture on rows of the same question and version only.

### Grids

`Ui.table_tiles` takes a selectable table as `table_list` does and sends the same `gesture`. Left and Right go one tile on, Up and Down as many as a line holds. Where no tile is below, Down does what AppKit's own grid does, and a fixed case holds that.

`Ui.list` and `Ui.tiles` are not part of this plan, because they hold every row they show, so no click or key press can meet a row that has not loaded.

## Later

Typing to select searches only the rows that the list has loaded. A name further down isn't found, although every key press arrives. The engine could search all rows by the text that the app names for a row. That is a change of its own.

## Acting on a selection

Deleting 50,000 rows is work for a worker. In a `paged_list` the worker has the rows and the selection. A command names no rows: the worker finds them, changes them, and the page receives the next version. No turn builds a list of keys.

A table that lives only on the page has no such worker. It gets the selected rows shown as an `Iter`, and the manual says to move data that large to a worker.

## Accessibility

- VoiceOver reads a row in sight as selected or not, from the same answer that draws its highlight. A row that arrives while the person scrolls says so at once.
- A range or Select All announces one sentence with the count, such as "50,000 selected", and not one for each row. An app whose list already shows the count in a live text doesn't hear it twice.
- `NSAccessibilitySelectedRows` lists the selected rows in the window, never one element for each selected row.

A sort or a filter announces no change of selection, because the same rows stay selected.

## Precedent

roc-native-windows has no answer to take over. Its collections keep `selected : List(Str)` (`platform/FluentCollections.roc`), and Select all in its workers fixture folds every key into a table in one turn (`tests/workers-fixture/src/main.roc`).

## Order of work

The bytes of the table's part are counted, as above. The steps in the engine:

1. The set and the rules as pure modules with their roc-star properties, in roc-signals on a branch after roc-signals#341.
2. The comparison of orders, as a commit of its own.
3. The record of rows that left, `replace_all`, and `set` and a reset with a way of their own, with their bytes counted again in the engine.
4. A small page in the engine's tests that proves the number of selected rows reaches a label before the list in the same turn. `selected_in` is built only once it passes.
5. The selection of a table cell, gestures and the handler in the engine.
6. The platform, Contacts, the paged fixture and the manual here. `models/list_selection.qnt` goes when the host keeps no belief about the selection. The same commit does three more things:
   - It removes the cutoff that Contacts and the bench's `table` scenario use when they mark a range (`Book.apply_range` in `examples/contacts/logic/Book.roc` and `Bench.with_range` in `bench/app/src/Bench.roc`).
   - It changes the manual, and adds a line to the release notes: with Shift-Option-Up or Shift-Option-Down, other selected rows now stay.
   - It moves `page_row` in the bench's `paged` scenario (`bench/app/src/main.roc`) to the way that paged lists select. Today each of its rows looks through every chosen range.

   It lands in three parts, each with the specs that fail without it: `table_list`, then `paged_list`, then `table_tiles`.

## Tests

- `bench/app`: the range specs and Select All of the `table` scenario at 3,000, 50,000 and 1,000,000 rows, each followed by a sort, a filter, an insert between the ends and a delete of the selection.
- `tests/apps/paged`: Select All over 1,000,000 rows the page never holds, then a sort, then a delete in the worker.
- Host tests: one announcement for a range of 50,000, the selected state of a row that scrolls into sight, and the length of `NSAccessibilitySelectedRows`. A person listens with VoiceOver before the plan is accepted.
- `examples/contacts`: select a range, sort by city, and see the same people selected.
- **Two searches**, in Contacts: select a range, search, Command-click a match from outside the range, search for something else and add another. Clear the search and find exactly those rows. A row that moved into the position of a selected one is never selected.
- **Select All in a search**, in Contacts: only the matches are selected after the search is cleared.
- **A list that is taken away, its table changed, and shown again**, in the builders fixture: insert a row above the selected ones and delete one of them meanwhile. The others are selected, the new row isn't, and a Shift-click has no anchor. It runs once with writes to the same table and once with a replaced one.
- **A key that comes back**, in Contacts: delete a selected contact and add it again with the same key in a later turn, with no call by the app. It isn't selected. The builders fixture does the same with replaced tables.
- **Replaced tables**, in the builders fixture: `set`, `replace_all` and a reset each keep the selected keys that survive, rows hidden by a search included. An `update` that returns another table stops, with and without a selection. So does a list that is given another table's selection.
- **Several replacements in one turn**, in the builders fixture: `replace_all` twice, and a reset followed by `set`, with writes between them.
- **Headings:** an app can't select one, and a selected row that an edit makes a heading leaves the selection and every number.
- **The number before its list:** a page with a label, then a list, then a second list with another query. The label has the new number in the turn of the click, and still has the right one when the lists are gone.
- **An ordered table with a long turn:** delete 50,000 selected rows of 200,000 in one turn. Nothing stays selected and the count is 0.
- **What a selection costs a table:** a keyed write copies no more bytes than in a table without a selection, and neither does `replace_all` beyond the new table.
- **A row that left the new table unnoted**, in the engine's tests: select key 3, replace the table by one that has it, then take the key out and put it back in the same turn. It stays selected. The rules module can't notice if the record misses such a row, so this holds the engine's record.
- **The end of an anchor**, in the builders fixture: click a row, delete it, and Shift-click another. The range starts at the last block that is left. It is the same after a search that hides the row.
- **Shift-click takes out before it adds**, in Contacts: with rows 2 to 9 selected from row 2, Shift-click row 5, and rows 2 to 5 are selected. A selected block that touches neither end stays.
- **Shift-Command-click** adds a row and takes it out again, and leaves the others.
- **Steps from a row that is gone**, in the engine's tests and in the builders fixture: select row 5 and delete it. Down selects the row now at its place, and in another run Up selects the one before. It is the same after a search that hides the row, and after an edit that makes it a heading. After a sort, Down starts at the row's new place.
- **Steps over headings**: one, several in a row, and at both ends of the list.
- **Steps to the ends and by a page**: `by` past the first and the last row, with and without `extend`, and Shift-Option-Down followed by Shift-Up.
- **A step after the app chose**: the app takes out the row at the focus, and Down goes on from the last block.
- **No scroll without a gesture**: after a click, scroll away, then sort, search and let the app select a row. The answer's attribute isn't written and the window stays. A refused gesture is answered without a place.
- **A held arrow key**, in `bench/app`: 200 key presses with Shift over a list of 50,000 rows make 200 turns, each within the target for a turn, and end 200 rows on. In `fuzz/settle-scaling`, one step that extends a range of 50,000 rows allocates what it does for a range of 10. Both are repeated with headings between the rows.
- **No key press or click is lost**, in the builders fixture: press Down many times in one go across the edge of the loaded rows, and Command-click two rows that aren't loaded. Every one counts. It fails on the list of today. At the last row, Down, Down, Up ends one row up, and at the first row Up, Up, Down one row down.
- **Return after scrolling**, in the builders fixture: select a row, scroll far away and press Return. The row opens. The same after a sort, and after the app selected another row.
- **A double-click on a row that isn't loaded**, in the builders fixture: the row is selected and opened, once.
- **A click while the order changes**, in the builders fixture: a worker's answer sorts the rows in the turn before a click. The click selects the row that is at that place now, and nothing stops.
- **Lists that don't use this**: a list with no selection, and one whose app keeps its own, allocate the same as before in a turn that writes, sorts or scrolls.
- **What a click costs a view:** a click and a Command-click allocate the same at 3,000 and at 1,000,000 rows shown.
- **Select Next:** a command selects a row outside the window, and a Shift-click starts from it.
- **Memory**, in `bench/app`: select every row, then insert and delete as many rows as the table has, several times over. The bytes held stay within one empty entry for each 4,096 serials used.
- **An app that allows at most three rows:** a range of five leaves three selected, no command shows a fourth, and the next range starts at a selected row.
- **An order that did not change:** rewrite the table with new values in the same places, and the anchor stays. Swap two rows with equal sort keys, and the anchor is gone.

- **Quick input on rows that have not loaded:** two Command-clicks, 40 Downs, Delete after a Command-click and a double-click on a tile, each sent without waiting for the app. The app hears all of it, in order, and `input-ignored` stays 0. The specs cover `table_list`, `paged_list` and `table_tiles`, and `Ui.list` as the case that already holds. They land with the commit that makes them pass.

## Performance

- **What can grow:** Rows in the list, rows selected, and serials used since the table was made.
- **Record:** The `bench/app` and `tests/apps/paged` specs above, in dev and speed builds.
- **Expected cost:** A range and Select All make the same number of turns, commands and allocations at 3,000 and at 1,000,000 rows, and a click costs the same. Their time grows with the rows they cover and stays small beside a sort of the same rows. A sort or a search costs what it costs with nothing selected. Specs bound the allocated bytes once their grammar can say how bytes may grow.
- **Known cost:** If only headings follow the focus up to the end of the list, each press of Down reads them all twice. This grows with those headings and with nothing else.
- **Look for:** A list of keys built in a turn, a chunk or the list of chunks copied once for each row or old rows copied when they move into the new table (`generic-record-write` and `generic-closure-write` in `UPSTREAM_COMPILER_BUGS.md`), every row in sight asked again when one row changed, and an order that is new although no row moved.
- **Queries:** `turns`, `allocations`, `syncs` and `jobs`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The rules module agrees with its model in roc-star, and its allocations are equal at three sizes, also in the build we ship.
- [ ] The specs under "Tests" pass, and each new one failed first on the code it corrects.
- [ ] A command's handler gets the selected rows that are shown. Where hidden rows are included, the name says so.
- [ ] No limit in `bench/app/tests/specs/` names this plan.
- [ ] A range and Select All have equal turns, commands and allocations at 3,000, 50,000 and 1,000,000 rows, as spec bounds.
- [ ] Click row 5, scroll 1,000 rows away, and press the app's "Select Next", which selects row 6 instead and doesn't scroll. A Shift-click on row 1,010 then selects rows 6 to 1,010. A spec in `tests/apps/paged` and one for `table_list` show it.
- [ ] An app that refuses a range keeps its selection, and the next range starts from what the app has selected, also after a scroll. It also holds for a gesture that changes only rows outside the window. A spec shows it.
- [ ] A drag is one `Drag` gesture and runs `on_change` once. Fixed cases cover a refused row at each end of the drag and a drag over refused rows only.
- [ ] No gesture is lost or overtaken because its row has not loaded, in `table_list`, `paged_list`, `Ui.list` and `table_tiles`. The specs for quick input on such rows pass.
- [ ] `count` is gone from `Many`, with a line in the release notes.
- [ ] The table in "What a selection means" holds in specs for `table_list` and `paged_list`.
- [ ] VoiceOver announces the count once for a range and for Select All, and reads each row in sight as selected or not.
- [ ] Deleting 50,000 selected rows runs on a worker, and no turn exceeds 10 ms.
- [ ] `on_select_range` and `on_select_all` are gone, with a line in the release notes.
- [ ] Its captures show that it is efficient, as "Performance" asks.
