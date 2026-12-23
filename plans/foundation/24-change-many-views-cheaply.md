---
title: Change many views in one turn cheaply
area: foundation
kind: fix
size: M
depends_on: []
needs_roc_signals_release: yes
touches: [platform/Ui.roc, platform/main.roc, bench/app/, bench/app/tests/specs/grid.scm, tests/star/ui/, docs/ui.adoc, docs/architecture-views.adoc]
---

When one turn changes every view of a large page, each view costs what its change needs. A person who recolors a grid of 1,600 cells sees it within one turn's target.

## What it costs today

"Change all" in the scenario `grid` of `bench/app` writes every row of a table, and each cell then sends one attribute. Built as an app ships, that turn misses its target at 1,600 cells, and most of it is in the engine and Roc.

The allocations and the bytes grow in proportion to the cells that really change. Each cell is dear for what it does. To send one attribute of about 27 bytes, a cell

- makes 4 allocations, which ask for about 1,150 bytes. The largest one for each cell has 304 bytes;
- works out all 7 attributes of its box as texts and compares them, though only the fill can follow the row;
- goes over 10 readers.

A profile of a similar page, in a dev build with an earlier engine, showed two of the 4 allocations in `put_str` of `engine/Core.roc`. It writes a text byte by byte through an iterator, once for the attribute's name and once for its value.

A cell used to make 8 allocations, and a text that shows the selected row of a list worked out its answer at each write of the table. The engine no longer does either.

## The change

- **A text goes into the commands as a whole.** `put_str` appends its bytes without an iterator, so a name and a value allocate nothing of their own.
- **A cell works out only what can differ.** Attributes that no change can reach are neither built again nor compared.
- **What is left is found by function.** After those two, profile this turn in a build as an app ships it, and take away the largest part that the change of a cell doesn't need.

## Tests

- `grid` in `bench/app` runs at 100, 400 and 1,600 cells, without a limit on time.
- A row that is selected, written and removed in one turn still shows in the text that reads the selection. The model test of the selection in roc-signals covers it.

## Performance

- **What can grow:** views that one turn changes, attributes that each has, and states between a row and its view. The cost of a changed view must not depend on how many others change, nor on the attributes that stay as they are.
- **Record:** `grid` in `bench/app` at 100, 400 and 1,600 cells, and `interval`. For ordinary use, the example that changes most views in a turn.
- **Expected cost:** at most 2 allocations for a changed cell of the grid. The commands stay as they are, one attribute for each cell.
- **Look for:** a list of attributes that is built again for a change of one, and a store or a row copied to read one value of it.
- **Queries:** `turns`, `allocations`, `syncs` (`attr-apply`, `readers-tested`), `growth` and `compare` with a capture from before.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] The tests above pass.
- [ ] Changing all 1,600 cells is within the target of a turn, or the pull request names what is left and why it can't go.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
