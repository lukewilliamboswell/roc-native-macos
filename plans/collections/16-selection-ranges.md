---
title: Count every click in a paged list, and start a range at a selected row
area: collections
kind: fix
size: L
depends_on: []
needs_roc_signals_release: no
touches: [platform/RowSet.roc, platform/Ui.roc, platform/ListWords.roc, host/elements/Lists.swift, host/elements/ListSelection.swift, host/elements/Rows.swift, host/app/Host.swift, models/list_selection.qnt, tests/apps/paged, tests/star/collections, examples/contacts, bench/app, docs/lists.adoc, docs/ui.adoc, docs/architecture-views.adoc]
---

A person can click, Shift-click and use the arrow keys in a paged list as in any other list, also on rows that haven't loaded. An author keeps the selection of a million rows with one value from the platform, `RowSet`, and one task.

`table_list` sends each click and key press to the engine, which knows every row and what is selected. `paged_list` doesn't. There the host decides what a gesture means, from the rows it holds, and that goes wrong in two ways.

## What goes wrong

**A range takes the wrong rows.** The host remembers which rows are selected and compares only their number with what the app says. If the app selects other rows out of sight, and as many as before, the host doesn't notice. In a paged list of 2,000 records, click row 5, scroll 1,000 rows away and press the app's "Select Next", which selects row 6 instead. A Shift-click on row 1,010 then selects 1,006 rows, with row 5 among them, and not rows 6 to 1,010. The person may delete a row that they had not selected.

**A click is given up.** A click on a row that hasn't loaded waits for it. If the rows change places first, the click has no effect. In a paged list, press "Reverse" and click a blank row before the worker answers: nothing is selected.

The same cause has a cost. After the app changes its rows, the list reads its way to both ends of a block of selected rows before it can extend it. The number of requests grows with the block, and the input of the window waits.

An author has to write the rest: a queue of gestures in their order, a fold that shows each row as the waiting gestures leave it, and runs of ids that keep a long range short. `tests/apps/paged` and Contacts each have their own.

## The cure

The host sends what the person did, at once, with the place, as it does for `table_list`. It keeps no memory of the selection, and no gesture waits for a row. `RowSet` decides what the gesture means:

- On the page, if the rows that the list holds are enough. A click and an arrow key over loaded rows show in the same turn, also while the worker is busy.
- In the worker otherwise, which has the numbers of all rows.

The rules are those of the engine for `table_list`. They are written a second time in plain Roc, because the engine's work on a table and its view, and a worker has neither. One file of fixed cases tests both.

## The API

`RowSet` is a module of the platform. A value of it can be held in a cell and sent to a worker.

```roc
## Selected rows, by number.
RowSet.Rows :: …
of : List(U64) -> Rows
runs : Rows -> List({ first : U64, count : U64 })   # ascending; for SQL in parts, in a worker

## A list's selection: its rows, the ends of the range being made, and the
## gestures that only the worker can decide.
RowSet(q) :: …
Line : [Row(U64), Heading]

none : () -> RowSet(q)                      # for the start
count : RowSet(q) -> U64
contains : RowSet(q), U64 -> Bool           # what the list shows

## The rows, for a command. While a gesture waits, nobody knows them.
rows : RowSet(q) -> Try(Rows, [Waiting, RowsChanged])

## The app's own changes. A later answer can't undo them.
only : RowSet(q), Rows -> RowSet(q)
without : RowSet(q), Rows -> RowSet(q)

asked : RowSet(q), Gesture(q) -> RowSet(q)  # in the list's handler
is_waiting : RowSet(q) -> Bool
applied! : RowSet(q), ({ question : q, version : U64, start : U64, count : U64 } => Try({ version : U64, total : U64, lines : List(Line) }, e)) => Try([Applied(RowSet(q)), RowsChanged(RowSet(q))], e)
answered : RowSet(q), RowSet(q) -> RowSet(q)
opened : RowSet(q) -> List({ number : U64, row : U64 })  # by the last double-click or Return
```

`paged_list` takes the set, and a function that says what each item is. It sets `selected` on the rows itself, so the template returns a `table_row` as in `table_list`. In the paged app:

```roc
# The list
selection: SelectMany({
	chosen: cells.chosen.signal(),
	line: |{ id, .. }| Row(id),
	on_gesture: Engine.handle(|gesture| [cells.chosen.update(|set| set.asked(gesture))]),
})

# The task
run!: |data, set| set.applied!(|{ question, start, count, .. }| {
	all = matches(data.all, question)
	Ok({ version: data.version, total: all.len(), lines: all.sublist({ start, len: count }).map(|{ id, .. }| Row(id)) })
})

# Ask it while gestures wait
Engine.watch_latest(
	cells.chosen.signal(),
	|set| if (set.is_waiting()) [choose.ask({ init, input: set })] else [],
	Engine.react(|_, answer| match answer {
		Ok(Applied(set)) => [cells.chosen.update(|now| now.answered(set))]
		Ok(RowsChanged(set)) => [cells.chosen.update(|now| now.answered(set)), cells.problem.set(Changed)]
		Err(_) => [cells.problem.set(Unread)]
	}),
)
```

`SelectOne` takes the same fields as `SelectMany`, so a click on a row that hasn't loaded counts in either kind of list. A list without `selection` only shows its rows.

**What `lines!` reads.** A click asks for a few lines around its place, and a range for those between its last end and the new one. All lines of a question are read, once in a batch, only when nothing less can tell: for the last selected row after a sort, and for the new place of a row in another order. The version asked for is the one that the person saw. If it is gone, the task answers with the one that it has, and names it.

**A command never gets an old selection.** The host holds the later keys, clicks and commands of the window until the list has the answer to its gesture, as it does today while a click waits for its row. So a press of Delete right after a click on a row that hasn't loaded reaches the app when the click is decided. `rows` is the only way for a command to get the rows, and says `Waiting` where that can't hold: the task failed, or the command came from another window or a timer. The app then says so and deletes nothing.

**The hold always ends.** Any of these ends it, and the held input goes on in its order:

- The list gets the answer to its gesture, also if that is `RowsChanged`.
- No request that could still decide it is open any more. That covers a task that failed, one that was stopped, an app that never asked, and an answer after which gestures still wait. If the gesture's own turn began no request, any request that ends by itself counts, because an app can do one job at a time. A stream, a subscription and a timer don't count.
- Five seconds have passed. A job that never ends must not leave the window deaf, so the list doesn't wait again until an answer has come. `gesture-overdue` counts it, and `findings` names it.
- The list leaves its window, or the window closes.

**When a job fails or is stopped,** its gestures are still in the set, and go with the next ask. A new gesture changes the set, so the watch asks again. An answer settles every gesture that it was asked about, so the set can't ask for ever by itself.

**When the data has changed,** a place names another row than the one the person saw. A gesture on a loaded row carries its number and still counts. One on a row that hasn't loaded can't be decided, and nothing is guessed. `applied!` then answers `RowsChanged`, which an author has to match, and the app says so. Then no row is selected, and `rows` says `RowsChanged`, so a Delete behind the click has nothing to delete. The same comes of a Shift-click or an arrow key after it, until the next plain click, because they would start at a row that nobody meant. A new order or search is no such change, because the gesture carries its question.

**The app's own changes stand.** `only` and `without` keep their place behind the gestures that wait, and show at once. The answer to those gestures doesn't undo them. Neither changes `opened`, and a double-click that waits still opens its row.

**When the row where a range starts is no longer selected,** the range starts at the last block of selected rows, or at the first row if none is selected. That is the engine's rule.

**A row that a search hides stays selected,** as in `table_list`, and `count` counts it. An app that acts only on the rows shown asks the worker, which knows them.

**The list scrolls** to the row that a gesture went to, also when the worker decided it. The set holds the number of the last gesture and its place for that.

**What a set costs.** Numbers are cut into blocks of 4,096. A block is full, up to 16 numbers of eight bytes each, or 512 bytes of bits, and blocks without a row aren't kept. So a set costs at most a bit for each number in the blocks that it uses or eight bytes for each row, whatever the order of the rows. A click writes one block, and many rows are merged with the set in one pass. The bits cross to the worker as bytes.

## Contacts

Contacts moves to `RowSet`, because authors copy it, and because `paged_list` would otherwise keep two ways to select.

- **The `RowSet` is the selection,** and the temporary table `chosen` goes. The other choice needs more code: the page would still need a `RowSet` to show a click at once, and each gesture would have to reach both. Delete and export give the database the runs in parts. The count of selected people that the search shows is a question to the same parts.
- **Delete** takes its rows from the set:

```roc
on_press: Engine.handle_by(cells.chosen.signal(), |set, _| match set.rows() {
	Ok(rows) => at_desk(|desk| desk.delete(rows))
	Err(Waiting) => [cells.problem.set(Unread)]
})
```

  The job writes `rows.runs()` into `leaving` in parts and keeps those that the search shows, as today. It answers the rows that it deleted, and the page calls `without`.
- **A gesture that the loaded rows can't decide** reads one column of numbers, `person` in `shown`, by version and place. That table is stored in this order, so SQLite finds a window at once and reads no contact. A heading has no person there. A click on a loaded row and an arrow key over loaded rows read nothing.
- **`shown` keeps the version that the page has** until the page has the next one, so a gesture on a row that hasn't loaded still finds its row after an edit. `RowsChanged` is only for a version that is gone.
- **What the person sees stays:** headings can't be selected, Return and a double-click open the card, Select All and Delete reach all pages, and the counts are the same.

## The steps

`RowSet` with its fixed cases, `paged_list`, `tests/apps/paged` and the bench are done. What is left:

1. Contacts. A turn with a range over a million rows in a shuffled order meets its target, so the temporary table can go.
2. Remove what nothing uses then: `Ui.paged_ranges`, `on_select_range`, `on_select_all`, `count`, and the reading of blocks. `ListSelection.swift` and its model stay as far as `Ui.list` needs them.

`table_tiles` is not part of this. It selects one tile at a time, and two clicks on unloaded tiles within one turn are nothing that a person does.

## Tests

One file has the fixed cases: the lines, the selection, a gesture and what it leaves. A star suite runs each through a `table_list` and through `RowSet`, the latter also with several windows of the lines on the page. Where a case differs on purpose, the file says so. A campaign compares the two on random sessions. The suite also covers a job that fails, gestures made while it runs, and `only` and `without` before a late answer.

A host test for each way in which the hold ends shows that the held input goes on in its order, and that Delete then finds `Waiting`.

Specs of `tests/apps/paged`. The first two fail on the code of today.

- **A range starts where the app has moved the selection:** the steps above, with 1,005 rows selected, row 5 not selected and row 6 selected.
- **A click counts when the order changes before its row arrives:** "Reverse", then a click on row 701 while the answer is held. Record 700 is selected and `input-ignored` is 0.
- **Arrows over loaded rows do not wait for the worker:** plain arrows and repeated Shift-arrows while the answer is held.
- **A list that selects one row counts a click on a row that has not loaded.**
- **The app says that the data changed under a click.**
- **Delete waits for the click before it:** a click on a row that hasn't loaded and Delete at once, while the answer is held. Only that row is deleted.

Contacts gets a spec for each of the first two faults, which fail before its step. The other specs of both apps keep passing.

## Performance

- **What can grow:** Rows in the data, rows selected, separate blocks of selected rows, and gestures that wait.
- **Record:** The specs of `tests/apps/paged` and Contacts, and `paged` in `bench/app` with a long range.
- **Expected cost:** On the page a gesture costs the same at each size of the data and of a range. In the worker a click costs the same at each size of the data, a range costs its rows, and a batch passes at most once over all lines of a question. A set costs at most a bit for each number in the blocks it uses, also after a sort.
- **Look for:** A selection sent row by row, a job for a gesture that the loaded rows decide, and a request that reads a block.
- **Queries:** `turns`, `allocations` and `jobs`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The specs under "Tests" pass, and those for the two faults failed before.
- [ ] The file of cases runs against the engine and against `RowSet`.
- [ ] No gesture in `paged_list` waits in the host for a row to load, and the input behind one always goes on.
- [ ] `tests/apps/paged` and Contacts have no queue, fold or runs of their own for the selection, and Contacts has no table of selected people.
- [ ] "Keep the rows in a worker" in the manual needs only two tasks, a `RowSet` and the list.
- [ ] `count`, `on_select_range` and `on_select_all` are gone, with a line in the release notes.
- [ ] `paged` in `bench/app` is `constant` on the page at its three sizes, up to a million rows, also for a long range. In a shuffled order only the bits of the set grow, and with random ids eight bytes for each selected row.
- [ ] `docs/ui.adoc` says at `Ui.list` and `Ui.table_list` when to choose a paged list instead.
- [ ] Its captures show that it is efficient, as "Performance" asks.
