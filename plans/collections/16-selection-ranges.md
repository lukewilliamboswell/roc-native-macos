---
title: Keep a selection as ranges, so its size costs nothing
area: collections
kind: feature
size: L
depends_on: []
needs_roc_signals_release: yes
touches: [platform/Ui.roc, platform/ListWords.roc, bench/rows, examples/contacts, tests/apps/paged, tests/star/collections, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc]
---

A person can select every row of a million-row list, sort it, search it and delete the selection, and no step takes longer because the selection is large. Today a gesture is one turn at any size, but its handler receives a key for every row and the app adds each to a table. In `bench/rows` a range of 50,000 rows needed 139 ms of Roc in that turn while each key was a separate write, and Select All needed 55 ms when the table was built in one pass.

## What a selection means

A selection is a set of rows, not of positions. This decides the design, because a range is only a short way to write that set at the moment of the gesture.

| Change after the gesture | The person sees |
|---|---|
| Sort | The same rows selected, now apart from each other |
| Filter | Matching rows still selected. Hidden rows stay in the selection and return with it |
| Insert between the ends | The new row is not selected |
| Delete between the ends | The row leaves the selection. The rest stay |
| Edit that moves a row | The row keeps the state it had |

An app that wants a filter to clear the selection does so in the handler that changes the filter.

## Two designs to compare

Build the layers only if they win clearly at 1,000,000 rows.

**One set of serials.** Each row has a serial that never changes and is never used again. The selection is one set of serials, held as runs. The view keeps the order and answers which serials lie between two rows, by whole chunks where a chunk's serials are one run. A sort, a filter, an insert, a delete or an edit then changes nothing in the selection, and the count is the length of the runs. It needs no layers, no pins and no compaction. The open question is a list sorted by something unrelated to its serials: a range there covers serials with gaps between them, and the runs can become as many as the rows. Chunks of bits instead of runs bound the size, but not the time to set them.

**Layers.** The rest of this section describes them.

A selection is a list of layers, newest first. A layer is one gesture: the order it was made in, runs of positions in that order, and whether they join or leave. A row is selected when the newest layer that covers it says so.

**Rows the page holds.** The engine keeps a view's order as a sequence of chunks, each entry a key and its sort key. A layer holds that sequence as a value, so nothing is copied when it is made. To ask about a row, the engine finds its place in the layer's sequence by its sort key and tests the runs. Three rules keep the meaning above:

- An inserted row isn't in the sequence, so it isn't selected.
- When a row is written, the engine reads the state it had from the turn's change record and pins that answer to its key. The sort key in the layer is then never looked up with a newer one.
- A deleted key is pinned as not selected, so a later row with the same key doesn't inherit it.

The view keeps changing its own sequence after a layer shares it. The first write after a gesture then copies one chunk and the list of chunks, not the rows.

**Rows the page doesn't hold.** In a `paged_list` nobody on the page knows the keys between the ends. A layer's order is the page's question and version, and its runs are the positions the gesture already sends. The worker applies the gesture to the selection it keeps beside its data and marks the selected rows in each page it answers. Until it answers, the page shows its own layer over the rows in sight. A worker whose data has another version refuses, as it does now.

**Layers don't pile up.** A plain click or Select All replaces every layer. A gesture in the same order as the newest layer merges its runs. Beyond a small fixed number of layers and pins, the selection is rebuilt as one set. That work grows with the selection, so it runs in slices between turns and the old layers answer until it is done.

## A swap out of sight

An app can swap selected rows outside the window for as many others, such as with a "Select Next" command that doesn't scroll to its row. The list then still believes the old rows are selected, because it compares only the number of selected rows with what its gestures lead to. A Shift-click after that can start at a row that is no longer selected, and select everything between. This is a defect in the list today.

A refused gesture has the same cause in one case. The list looks at the rows it holds when the turn of a gesture ends, so it notices a refusal of any row in the window. If a gesture changes only rows outside the window, no row can say that the app refused it. An example is Shift-Option-Down when the range starts and ends out of sight. The number of selected rows then stays as it was, which can also mean that the app answers later, so the list goes on believing that the rows are selected. The same is true if the app refuses a row and moves the window in one handler.

With the selection in the engine, the list has nothing to believe: it asks the engine what is selected, and `count` in `Many` goes away.

## Proposed API

```roc
## The selected rows of a list. Select All, a range and a question about one
## row cost the same at any size.
RowSet(k)

RowSet.none : RowSet(k)
RowSet.one : k -> RowSet(k)
RowSet.apply : RowSet(k), RowGesture(k) -> RowSet(k)
```

- `Many({ on_select : HandlerOf(ctx, RowGesture(k)) })` replaces `on_select_range` and `on_select_all`. The gesture is opaque, so an app can't turn it into a list by habit.
- `Ui.selected(cell)` is the `selected` signal for a row, as `Engine.keyed_table` is for a table of keys.
- An app acts on a selection by sending it to a worker. See the next section.

## Acting on a selection

Deleting 50,000 rows is work for a worker. `RowSet` encodes as its layers: the query and version of each order, its runs and the pinned keys. The worker holds the same data, so it finds the rows and changes them, and the page receives the next version. No turn builds a list of keys.

A table that lives only on the page has no such worker. `RowSet.keys` gives its keys in slices as a `Stream`, and the manual says to move data that large to a worker.

## Accessibility

- VoiceOver reads a row in sight as selected or not, from the same answer that draws its highlight. A row that arrives while the person scrolls says so at once.
- A range or Select All announces one sentence with the count, such as "50,000 selected", and not one for each row. An app whose list already shows the count in a live text doesn't hear it twice.
- `NSAccessibilitySelectedRows` lists the selected rows in the window, never one element for each selected row.

A sort or a filter announces no change of selection, because the same rows stay selected.

## Precedent

roc-native-windows has no answer to take over. Its collections keep `selected : List(Str)` (`platform/FluentCollections.roc`), and Select all in its workers fixture folds every key into a table in one turn (`tests/workers-fixture/src/main.roc`).

## Questions to settle first

1. **Which design.** Time a range, Select All, a question about one row and a sort at 3,000, 50,000 and 1,000,000 rows, for a list in serial order and for one in random order.
2. **The exact count.** "50,000 selected" is a sum for one layer. For layers in different orders the overlap needs a pass over the smaller one. Either count in slices and show the last known number until then, or keep the count with the selection's set. A prototype decides.
3. **Whether pins are cheap enough** in a turn that rewrites the whole table (`update_all`). Every row is then written at once, so the layer has to be kept some other way. Keeping the entry's serial in the sequence is the first thing to try, because a write preserves it.
4. **Section headers** in a range. They have keys, so a count includes them unless the view knows which rows are headers.

Answer these with small Roc programs over the engine's sequence before any platform work, and agree the engine's part in roc-signals first. Questions 2 to 4 matter only if the layers win the first.

## Modelling

A new Quint model `row_set`: rows with keys, two orders, a filter, and the actions select, extend, toggle, sort, filter, insert, delete, edit and compact. Its invariant is that the layers answer exactly as a plain set of keys updated by the same actions. roc-star runs the same comparison on `RowSet` itself with random gestures.

## Tests

- `bench/rows`: the range specs and Select All at 3,000, 50,000 and 1,000,000 rows, each followed by a sort, a filter, an insert between the ends and a delete of the selection.
- `tests/apps/paged`: Select All over 1,000,000 rows the page never holds, then a sort, then a delete in the worker.
- Host tests: one announcement for a range of 50,000, the selected state of a row that scrolls into sight, and the length of `NSAccessibilitySelectedRows`. A person listens with VoiceOver before the plan is accepted.
- `examples/contacts`: select a range, sort by city, and see the same people selected.

## Performance

- **What can grow:** Rows in the list, rows selected, runs, layers and pinned keys.
- **Record:** The `bench/rows` and `tests/apps/paged` specs above, in dev and speed builds.
- **Expected cost:** A range, Select All and a question about one row make the same number of turns, commands and allocations at 3,000 and at 1,000,000 rows, and each turn stays within 16 ms. A sort or a filter costs what it costs with nothing selected, plus the rows in sight. The first write after a gesture may copy one chunk.
- **Look for:** A key list built in a turn, a sequence copied whole because a layer shares it, every row in sight asked again when one row changed, and layers that are never compacted.
- **Queries:** `turns`, `allocations`, `syncs` and `jobs`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The four questions are answered with measurements, and this plan says which design was built.
- [ ] `rows-many-50000` and `rows-many-all-200000` in `bench/rows` lose their limits.
- [ ] A range and Select All have equal turns, commands and allocations at 3,000, 50,000 and 1,000,000 rows, as spec bounds.
- [ ] Click row 5, scroll 1,000 rows away, and press the app's "Select Next", which selects row 6 instead and doesn't scroll. A Shift-click on row 1,010 then selects rows 6 to 1,010. A spec in `tests/apps/paged` and one for `table_list` show it, and `models/list_selection.qnt` has an action that swaps rows out of sight.
- [ ] An app that refuses a range keeps its selection, and the next range starts from what the app has selected, also after a scroll. It also holds for a gesture that changes only rows outside the window. A spec shows it.
- [ ] `count` is gone from `Many`, with a line in the release notes.
- [ ] The table in "What a selection means" holds in specs for `table_list` and `paged_list`.
- [ ] VoiceOver announces the count once for a range and for Select All, and reads each row in sight as selected or not.
- [ ] Deleting 50,000 selected rows runs on a worker, and no turn exceeds 16 ms.
- [ ] `on_select_range` and `on_select_all` are gone, with a line in the release notes.
- [ ] Its captures show that it is efficient, as "Performance" asks.
