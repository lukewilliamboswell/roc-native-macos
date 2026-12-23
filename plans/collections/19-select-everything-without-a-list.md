---
title: Select everything without a list of its rows
area: collections
kind: performance
size: L
depends_on: ["Count every click in a paged list, and start a range at a selected row"]
needs_roc_signals_release: yes
touches: [platform/Engine.roc, bench/app, docs/lists.adoc]
---

Command-A answers at once in a list of 200,000 rows, and so does a long range. Today Select All holds the main thread there for far longer than the target of a turn.

The engine makes one list of the keys the list shows, looks each one up in the table, asks `selectable` about its row, makes a second list of their serials, and then sets a bit for each. The bytes are in proportion, 16 for each row, and nothing in the turn is done twice. So what is left is to not visit the rows at all.

A selection of everything can be kept as what the user said: from the first to the last row, in this version of the order. A Command-click after it adds one exception. The same form serves a long range.

## Measure first

Before any design, record `select-all` with 200,000 rows once in a build with `--opt=speed`. The work already grows in proportion to the rows. If the turn is no freeze there, drop this plan and take its limit out of the spec.

## Questions to settle first

1. What a sort, a search or an edited row does to it. A selection is a set of rows, so it must not follow the positions into a new order. One way is to turn it into serials in the turn that changes the order, which passes over the rows anyway. Another, for a list without a search, is "every serial below the next one, without these", which a sort doesn't touch and which leaves out rows that arrive later.
2. How it leaves out the rows that `selectable` refuses. That function is asked for each row today, and a heading must never be selected. The table could keep the serials it refuses, up to date with each write.
3. How it counts. "200,000 selected" must be right in the same turn, with headings and rows hidden by a search left out.
4. What the readers get. An app that asks for the selected keys still needs one pass, which belongs to the command that uses them and not to the gesture. `Picks.changed_since` already answers `Many` to a reader of a few rows.
5. Whether the selection that a worker gets for a `paged_list` can have the same form. That would keep one set of rules.

## Tests

`selection-gestures` and `selectable-table` keep their model, a plain list of keys, and pass unchanged. Their random walks mix Select All, ranges and Command-clicks with sorts, searches, inserts, deletes and rows that become headings, so a form that follows positions by mistake fails there.

`settle-scaling` bounds `SelectAll` in proportion to the rows now. Its bound becomes that of a click.

## Performance

- **What can grow:** Rows covered by the gesture, exceptions, and rows that can't be selected.
- **Record:** `select-all` in `bench/app`, at 2,000, 20,000 and 200,000 rows, and the `range` specs.
- **Expected cost:** Select All costs the same at each size in time, allocations and bytes. The turn that then changes the order costs at most what it does today with every row selected.
- **Look for:** A list of keys or serials made in the gesture's turn, and the cost moved to the next click or to scrolling.
- **Queries:** `turns`, `allocations` and `growth`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `select-all` declares `constant` for Select All, with no limit on its time and no limit that names this plan.
- [ ] No turn of a gesture in `select-all` or the `range` specs exceeds 10 ms in the build we ship.
- [ ] `selection-gestures` and `selectable-table` pass with their models unchanged.
- [ ] A click, a scroll and a sort after Select All cost no more than before this change.
- [ ] Its captures show that it is efficient, as "Performance" asks.
