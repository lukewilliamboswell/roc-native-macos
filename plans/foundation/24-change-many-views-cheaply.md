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

"Change all" in the scenario `grid` of `bench/app` writes every row of a table, and each cell then sends one attribute. At 1,600 cells that takes about ten times the target of a turn, which is the edge of a freeze. Nearly all of it is in the engine and Roc. The cost is linear, so nothing is wrong with how it grows. Each cell is dear.

A changed cell makes 8 allocations in the bench. The same page without the host, with parts taken away, showed where they come from. This was before a builder read its props once:

| What the cell is | Allocations | Bytes |
|---|---|---|
| A row whose view doesn't read it | 0 | 513 |
| An element with one attribute that reads the row | 2 | 884 |
| One attribute that reads the row and a state in the cell | 6 | 1,365 |
| `Ui.box_s` that reads the row and a state in the cell | 14 | 3,012 |

Four allocations pass the state between the row and the view, and that is what is left to take away. The builder made the other 8 of the last line, because it mapped its props once for each of its 7 attributes. It now works them out once, with `EngineHost.attrs_s`.

A smaller case of the same kind is a text that shows the selected row of a list (`Engine.selected_in`). It works out its answer again at each write of the table, which is 6 allocations, also when nothing is selected. `interval` in `bench/app` has them in its bound.

## The change

- **A state in a row costs less to pass.** Find what the 4 allocations hold, and take away what the write doesn't need.
- **A reader of the selection skips a write that can't matter.** When no row is selected now and none was, a write of the table leaves the answer as it is.

## Tests

- `grid` in `bench/app` runs at 100, 400 and 1,600 cells, without a limit on time.
- A row that is selected, written and removed in one turn still shows in the text that reads the selection. The model test of the selection in roc-signals covers it.

## Performance

- **What can grow:** views that one turn changes, attributes that each has, and states between a row and its view. The cost of a changed view must not depend on how many others change, nor on the attributes that stay as they are.
- **Record:** `grid` in `bench/app` at 100, 400 and 1,600 cells, and `interval`. For ordinary use, the example that changes most views in a turn.
- **Expected cost:** fewer allocations for a changed cell of the grid, without the 4 that pass the state. `interval` goes down by 30 for its five ticks. The commands stay as they are, one attribute for each cell.
- **Look for:** a list of attributes that is built again for a change of one, and a store or a row copied to read one value of it.
- **Queries:** `turns`, `allocations`, `syncs` (`attr-apply`, `readers-tested`), `growth` and `compare` with a capture from before.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] The tests above pass.
- [ ] Changing all 1,600 cells is within the target of a turn, or the pull request names what is left and why it can't go.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
