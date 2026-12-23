---
title: Make outline items only for what is in sight
area: collections
kind: fix
size: M
depends_on: ["Send only what changed when a person types"]
needs_roc_signals_release: yes
touches: [platform/Ui.roc, platform/Engine.roc, platform/main.roc, host/elements, bench/app, docs/lists.adoc, docs/ui.adoc]
---

An outline with 50,000 open items opens as quickly as one with a thousand, apart from building its table. The engine makes items only for what is in sight, as it does for the rows of a list.

Today only the native views are limited to what is in sight. A list gives the engine a window of rows. An outline gives it none, so `view_enter` in roc-signals' `Core.roc` places a row for every open item. In `bench/app`, each open item costs 8 allocations, about 3,300 allocated bytes and 55 command bytes at the mount:

| Open items | Allocations | Allocated bytes | Command bytes |
|---|---|---|---|
| 250 | 4,062 | 1,194,252 | 17,884 |
| 1,000 | 10,064 | 3,894,309 | 58,384 |
| 4,000 | 34,072 | 13,673,037 | 223,384 |

The cost is in proportion, so the bench passes, but it is a freeze at 50,000 items. Showing and hiding the items, and changing all of them, freeze at 4,000. A sample of the main thread at 200,000 items has about 86% of the Roc time in the engine's view.

## The change

* The engine takes a window for an outline's rows, with the depth and the parent of each. It places only those in the window.
* The host reports the window as it scrolls, and gets the number of open items for its scroll bar.
* Opening an item, selecting one that is not in sight, and the keyboard work without the items between being made. Accessibility reports the number of rows and each row's level.

## Tests

* In `bench/app/tests/specs/outline.scm`, the mount, `Toggle` and `Change all` keep `linear` for the table's own work, and bound `rows_created` by what is in sight. Remove its `event` limits.
* Add a mount of 50,000 items to `outline`, as a fourth size or a spec of its own, if building the table alone is not a freeze. It was left out because it is slow until then.
* A model of an outline's window: an open, close, move or removal outside the window changes no made item.

## Performance

- **What can grow:** the items, the open items, the depth and the children of one item. Scrolling, selecting and changing one item must depend only on what is in sight. The mount and a change of every item may grow with the items, for the table alone.
- **Record:** `bench/app`'s `outline` scenario at 250, 1,000, 4,000 and 50,000 open items, and the outline specs of `tests/apps/builders`, because no example has an outline.
- **Expected cost:** `rows_created` and the views made are bounded by the rows in sight at each size. `command-bytes` is `constant` for the mount and for each step. `allocations` of the mount are `linear` with much less than today's 8 for each open item, all from building the table.
- **Look for:** a walk over every open item to find the position of one, the depth and the parent of each worked out again for each scroll, the whole window sent when it moves by one row, and closed items that are still kept up to date.
- **Queries:** `growth`, `turns`, `syncs` and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] The tests above pass, and the limits that name this plan are gone.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
