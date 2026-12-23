---
title: Count every click in a paged list, and start a range at a selected row
area: collections
kind: fix
size: M
depends_on: []
needs_roc_signals_release: yes
touches: [platform/Ui.roc, platform/ListWords.roc, platform/Engine.roc, host/elements/Lists.swift, host/elements/ListSelection.swift, host/elements/Tiles.swift, models/list_selection.qnt, tests/apps/paged, tests/apps/builders, bench/app, docs/lists.adoc, docs/ui.adoc]
---

`table_list` sends each click and key press to the engine, which knows every row and what is selected. `paged_list` and `table_tiles` don't. There the host decides what a gesture means, from the rows it holds, and that goes wrong in two ways.

## What goes wrong

**A range takes the wrong rows.** The host remembers which rows are selected and compares only their number with what the app says. If the app selects other rows out of sight, and as many as before, the host doesn't notice. In a paged list of 2,000 records, click row 5, scroll 1,000 rows away and press the app's "Select Next", which selects row 6 instead. A Shift-click on row 1,010 then selects 1,006 rows, with row 5 among them, and not rows 6 to 1,010. The person may delete a row that they had not selected. The same can happen after the app refuses a gesture that changes only rows out of sight.

**A click is given up.** A click on a row that hasn't loaded waits for it. If the rows change places first, the click has no effect and leaves only an `input-ignored`. In a paged list, press "Reverse" and click a blank row before the worker answers: nothing is selected. In `table_tiles` the wait is one turn, so it takes two clicks on unloaded tiles at once, of which the first takes a tile away.

The grid selects one tile at a time, so it can't have the first fault.

The same cause has a cost. After the app changes its rows, the list reads its way to both ends of a block of selected rows before it can extend it. The number of requests grows with the block, and the input of the window waits. It gives up when the app changes the rows three times meanwhile.

## The cure

The host sends what the person did, at once, with the place and the order they saw, and the side that has the rows decides what it means. The host then keeps no memory of the selection, and no gesture waits for a row.

1. **A click in a paged list with many selected rows.** The list sends the place of a row that hasn't loaded with `on_select_range`, which already carries the question and the version. The app hears it at once. This needs no engine release and lands first.
2. **`paged_list`.** One handler, `on_gesture`, takes the place of `on_select_range`, `on_select_all` and `count`. It gets the gesture with its question and version, and the app sends it to the worker with the selection. The worker applies it with the engine's own rules, those of `table_list`, and answers the new selection and its two ends. The engine has to open these rules to a worker, which needs a release of roc-signals. A list that selects one row sends its clicks in the same way.
3. **`table_tiles`.** It takes a selectable table, as `table_list` does, and sends the same gestures. The engine has all that this needs.

With the last of them, the reading of blocks, `ListSelection.swift` with its model, and the waiting gestures of these views go away.

## Questions to settle first

1. What the worker gets as the selection. The rules work on a table and its view, and a worker can hold its rows in another form.
2. Where the two ends of a range are kept between gestures: with the app's selection, or in the worker.

## Tests

Each spec fails on the code of today.

- `tests/apps/paged`, **a range starts where the app has moved the selection**: the steps above, with 1,005 rows selected, row 5 not selected and row 6 selected. A second case has an app that refuses a range out of sight.
- `tests/apps/paged`, **a click counts when the order changes before its row arrives**: "Reverse", then a click on row 701 while the answer is held. Record 700 is selected and `input-ignored` is 0.
- `tests/apps/builders`, **clicks on tiles that have not loaded**: two at once, the first of which takes a tile away. The second selects the tile at its place.

`paged-long`, `paged-quick`, `paged-held` and `paged-order` keep passing.

## Performance

- **What can grow:** Rows in the data, rows selected and separate blocks of selected rows.
- **Record:** The specs of `tests/apps/paged` and `paged` in `bench/app`.
- **Expected cost:** A gesture is one turn and one job at each size of the data and of the block. Today a range over a block that the list doesn't know makes requests in proportion to the block.
- **Look for:** A selection sent row by row, and a job for a click on a row that is in sight.
- **Queries:** `turns`, `allocations` and `jobs`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The three specs under "Tests" pass, and each failed before.
- [ ] No gesture in `paged_list` or `table_tiles` waits for a row to load.
- [ ] `count`, `on_select_range` and `on_select_all` are gone, with a line in the release notes.
- [ ] A range over 998 selected rows makes no more requests than one over 10.
- [ ] Its captures show that it is efficient, as "Performance" asks.
