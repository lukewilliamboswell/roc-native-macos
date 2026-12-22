---
title: Select a range of rows in one turn
area: collections
kind: fix
size: M
depends_on: []
needs_roc_signals_release: yes
touches: [platform/Ui.roc, host, bench/app, tests/apps/builders, docs/lists.adoc, docs/ui.adoc]
---

A Shift-click in a table is one turn, however many rows it selects, and it selects all of them. Today each selected row is a turn of its own, and a range keeps only the ten thousand rows nearest the click.

`bench/app` Shift-selects in a table of 200,000 rows, in a `dev` build. The counts are from one recording of each:

| Range | Selected | Turns after the click | Allocations | Command bytes |
|---|---|---|---|---|
| 3,000 rows | 3,000 | 2,999 | 887,704 | 112,858 |
| 50,000 rows | 10,000 | 10,000 | 2,960,000 | 378,894 |

All those turns run in one pass of the main thread, so the window is frozen until the last one. The click itself is a freeze as well, and a turn of the longer range takes longer than one of the shorter.

## The change

* The host reports a Shift-click as one event with the two ends of the range.
* The engine gives the keys at a range of positions in a view, so the rows need not be mounted.
* The app's handler gets the range in one call and writes its selection once.
* The cap of ten thousand rows goes.

The engine half is made in roc-signals and taken with a release.

## Tests

`range-3000.scm` and `range-50000.scm` in `bench/app/tests/specs` lose their limits. The second expects `50000 selected`. Replace the bounds on `rows_created` with a spec at three sizes of range that expects one turn.

## Performance

- **What can grow:** the rows in the table and the rows in the range. The cost of the host's event must depend on neither, and native work only on the rows in sight.
- **Record:** a Shift-click in the `tests/apps/builders` table for ordinary use, and the range scenario in `bench/app` with ranges of 3,000, 50,000 and 200,000 rows.
- **Expected cost:** one turn and one event for any range, and one update of the window. Views refreshed and command bytes stay constant, because only rows in sight change. Reading the keys of the range and writing the selection may grow in proportion to the range, with no allocation for each key where the key needs none. A spec bounds the turns at one and declares the growth of allocations.
- **Look for:** the selection copied once for each row, a search of the whole selection for each row in sight, and keys made for rows outside the range.
- **Queries:** `turns` for the number of turns, `findings` for their time, `allocations` for what the handler and the engine ask for, and `compare` between two sizes.

If the app's own work on the keys is over the time target at the largest range, it belongs in a worker.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] A Shift-click is one turn at every size of range and selects every row of it.
- [ ] `range-3000.scm` and `range-50000.scm` have no limits.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
