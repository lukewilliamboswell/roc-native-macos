---
title: Draw the rows in sight first, and the rest in a later turn
area: collections
kind: fix
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/elements/Rows.swift, host/elements/Lists.swift, host/elements/Tiles.swift, host/observe, host/tests, models/row_window.qnt, bench/app, examples/contacts, tests/apps/builders, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/observatory.adoc]
---

A table shows its first rows as soon as they are ready, and prepares the rows below them afterwards. Today every `Ui.table_list` and `Ui.table_tiles` draws `initial_rows` rows in one turn, 100 unless the app says otherwise, whatever fits in the window.

Contacts asks for 64 rows. VISIBLE of them are in sight in the window it opens. Clearing a search that found nothing brings back all 64 in one turn. A program that runs the app's view without a window counts these allocations for that turn, in a `--opt=dev` build:

| Rows drawn | Allocations | Command bytes |
|---|---|---|
| 64 | 12,553 | 53,369 |
| 1 | 3,984 | 6,646 |

About two thirds of the allocations and seven eighths of the commands are for rows. That is with the engine of "Give each new view a fixed, small cost". Before it the turn makes 19,247 allocations.

## Who decides today

- The app passes `initial_rows`, a guess made before anything is measured.
- `Ui.table_list` keeps the window, its start and count, in a state of its own, which opens with that number.
- The host knows what is in sight. `RowModel.request` asks for those rows and at least 20 on each side, but only when the view comes near an end of the rows it holds. Until then the app's guess stays, also after a search.
- The engine draws the window that it is given. When the window grows, the rows already drawn stay as they are.

## The change

**The host decides.** `initial_rows` goes from `Ui.ListView`. The window that `Ui.table_list` keeps has two parts: the rows in sight, and a margin on each side.

**The first window.** The host can't know how many rows fit before it has measured one. So the turn that mounts the list draws one row. The host lays it out, reads its height and the height of the list, and asks for the rows in sight. It does this before the window is first shown, so nobody sees a list with one row. If the rows are lower than the first one and don't fill the list, it asks once more. A list in a closed window asks when it is first shown.

**A new question.** A search or a filter puts the list back at the top, and the rows it held are no longer wanted. The host's request for a margin carries the text of `filter` that it was made for. While that differs from the present one, `Ui.table_list` draws only the rows in sight, from the top. This follows from the two values, so it takes no turn of its own. The host then asks for the new margin.

**The margin.** After the rows in sight are on the screen, the host asks for the margin in a turn of its own. It is as many rows as are in sight, and at least 20, but only on a side that has rows. At the top of a table that is below only, where today's request counts both sides. Input that is waiting goes first, and a newer request replaces one that has not been sent.

**Scrolling doesn't change.** Near an end of the held rows, the host asks for the rows in sight and their margin in one turn, as it does now. Splitting that turn would show empty rows for longer. If the user scrolls before the first margin has come, this request replaces it.

A `Ui.paged_list` keeps its own way, because a worker answers its requests and the app owns its window.

## First, what already works without a held row

Row 40 of a table is then in the same position as row 140 is today: the table has it, but the engine doesn't hold it. Each of these has to deal with that already, so each uses the path that exists. The first step of the work, before anything else changes, is a test of each path for row 140:

| What | Path | Test for row 140 |
|---|---|---|
| Arrow keys, Shift-Down, Page Down and End | `RowModel.requestRange` and the empty row that it replaces | A spec presses each key past the held rows and expects the row's text and the selection |
| Shift-click and Select All | Positions, which need no held rows | A spec that selects across the end of the held rows and expects the app's count |
| VoiceOver | The table reports all its rows. Moving to a row that isn't held must scroll it into sight and read it when it has come | A host test that asks the table's accessibility children for the row and expects its text once it is drawn, and one check by hand with VoiceOver on |
| A spec that scrolls to a row, clicks it or expects it | The step waits until the row is drawn | A spec for each of the three |
| A find in the app | A search in its data, which needs no held rows | A spec that finds the row by its text |

A path that fails is a defect of its own, whatever becomes of this plan, and is fixed before the margin moves, because this change makes the case common. When the margin has a turn of its own, the same tests run for row 40 before that turn.

## Tests

- **Model:** `models/row_window.qnt` gets the first row, the measurement, the rows in sight and the margin. A margin never takes away a row in sight, an answer to an old question never moves the list, and every table comes to rest with its margin or its end.
- **Host tests:** the first window with a tall, a low and a mixed first row, an empty table, a table shorter than the list, a closed window, and a resize between the two turns.
- **Specs:** in `tests/apps/builders`, the table above for rows 1, 40 and 140 straight after the list opens, before the margin has come. In Contacts, `no-match`, `search-top` and the specs that select.
- Specs whose dumps or counts name 64 or 100 rows change, and their diff is reviewed.

## Performance

- **What can grow:** the rows of the table, the rows in sight, and what one row holds. The first turn must depend on the last two only, and no turn on the first.
- **Record:** in `bench/app`, open a table, clear a search, and scroll fast from the top straight after both, at 2,000, 20,000 and 200,000 rows. `no-match` in Contacts is the case from an app.
- **Expected cost:** for the first turn and for the margin, turns, allocations, command bytes and views are the same at all three sizes. The allocations of the margin are in proportion to its rows. Both turns together create no more rows than one does now, and each row is created once. A resize or a scroll makes as many turns as today.
- **Empty rows:** the capture counts the empty rows in sight in each frame, as `empty-row` in `sync_work`. The fast scroll shows no more of them, and in no more frames, than a capture from before the change.
- **Look for:** a row drawn, dropped and drawn again between the two turns, a layout of the whole list for each of them, and a margin that arrives in the middle of a gesture.
- **Queries:** `turns`, `syncs` (`view-create`, `attr-apply`, `empty-row`), `allocations`, `growth`, and `compare` with a capture from before.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Documentation

`docs/ui.adoc` and `docs/lists.adoc` lose `initial_rows` and say that the list measures its own window. `docs/architecture-views.adoc` describes the two turns. `docs/observatory.adoc` gets `empty-row`. The release notes say that `initial_rows` is gone.

## Done when

- [ ] A table draws the rows in sight in its first turn, by the host's measure, and `initial_rows` is gone.
- [ ] Every path of "First, what already works without a held row" has its test, for row 140 as things are and for row 40 before the margin has come.
- [ ] A fast scroll shows no more empty rows than before.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
