---
title: Keep AppKit's selection when a list changes length
area: collections
kind: fix
size: M
depends_on: []
needs_roc_signals_release: no
touches: [host/elements/Rows.swift, host/elements/Lists.swift, host/tests, models/row_window.qnt, docs/architecture-views.adoc]
---

A list can gain or lose rows, or go to the top for a new search, without telling anyone that its selection changed. Today every change of a windowed list's length reloads the whole table. AppKit then drops its selection, and the list sets the same one again. AppKit posts a selection change for that, and VoiceOver may read the selected row again although nothing about it changed.

The reload has a second cost. AppKit forgets every row height it measured, so the list has to find the row at the top again and scroll back to it.

It also lays out every row in sight again, although one row arrived. In the `sums-file` spec of `examples/checksum`, dropping a fifth file takes 70 constraint passes and 248 size requests. In a stack, which built only the new row, the same drop took 20 and 109.

## The change

When only the length and the rows of the window changed, `applyRowChange` tells AppKit the new number of rows with `noteNumberOfRowsChanged` and asks again only for the prepared rows that show something else now, which `isDisplayedRowStale` finds, with `reloadData(forRowIndexes:columnIndexes:)`. A row that stays as it was is not asked for or laid out again. In a small AppKit program both calls kept the selection and posted no change.

A whole reload stays for the cases that need one:

- a section header arrives, leaves or moves, because a row's group style is read only when AppKit inserts the row;
- the selected row itself moved or left, where the selection did change;
- a list that isn't windowed and has more than `RowModel.bulkLimit` changes.

The code that keeps the row at the top stays for these.

## Questions to settle first

1. Whether AppKit measures a row again when other content takes its index far from the visible rows. If it doesn't, a wrong height is visible only until the row is drawn.
2. Whether sections can use the same path, by inserting only the headers again, as `refreshRows` does now.

## Modelling

`models/row_window.qnt` has a reload for every change of the total. Split it into a change of length and a reload, with the rule above, and replay both.

## Tests

- `newFilterStartsAtTheTop` in `host/tests/ListSelectionModelTests.swift` also requires that `NSTableView.selectionDidChangeNotification` is not posted when a new filter changes the number of rows and the list goes to the top.
- The same assertion for a row added and a row removed outside the window, and with the user typing in a search field.
- A drag over the rows during which the length changes keeps the rows it has highlighted.
- A list with sections still shows its headers after each of these.

## Performance

- **What can grow:** Rows in the list, and rows in sight.
- **Record:** `list` in `bench/app` with a filter typed a letter at a time over 2,000, 20,000 and 200,000 rows, the `paged-questions` spec of `tests/apps/paged`, and the second drop of the `sums-file` spec of `examples/checksum`.
- **Expected cost:** No `list-reload` for a change of length. Rows refreshed and views created stay at the prepared rows, equal at the three sizes, and no more than today.
- **Look for:** A height asked for every row, and a refresh of rows that did not change.
- **Queries:** `syncs` (`list-reload`, `list-row-reload`, `row-materialize`, `view-create`) and `idle_work`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] A change of length posts no selection change when the selected row stays, in the host tests above.
- [ ] A person listens with VoiceOver while they type a search with a row selected, and hears no announcement of the selection.
- [ ] `list-reload` is 0 for a change of length in the recordings above.
- [ ] Adding one row to a list lays out only that row. The second drop of `sums-file` shows it: its constraint passes and size requests come down to about what one row takes, and a bound in the spec holds them there.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
