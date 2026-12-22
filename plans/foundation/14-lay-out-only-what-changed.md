---
title: Lay out only what one change moves
area: foundation
kind: fix
size: M
depends_on: []
needs_roc_signals_release: no
touches: [host, bench/app, docs/architecture-views.adoc]
---

Changing the text of one view costs the same however many views are mounted beside it. Today AppKit's layout of the window takes longer for every mounted view, and faster than their number, until one changed text freezes the window.

`bench/app` changes one text at three sizes. In each of these scenarios layout is nearly all of the turn at the largest size:

| Scenario | Sizes | Layout grows |
|---|---|---|
| `breadth`, change one | 64, 256, 1,024 texts | faster than the square, and freezes |
| `form`, fill one field or change one | 16, 64, 256 fields | faster than the square, and freezes |
| `churn`, change one | 32, 128, 512 rows | faster than the square, and freezes |
| `popover`, change one | 16, 64, 256 rows | faster than the number of rows, and freezes |
| `sheet`, change first | 16, 64, 256 rows | faster than the number of rows |
| `timers`, one tick | 16, 64, 256 timers | faster than the number of timers |

Every count stays the same. Each size of `breadth` reports one `layout-pass`, one `fitting-size` and one `refresh`. A `grid` places its cells by frame and spends nothing on layout.

## The change

The cause is not known yet, so find it first, and write the design here. Look at what a changed text invalidates, and whether a stack whose children have no fixed size is solved again as a whole.

Record what AppKit does in the capture as counts, such as constraint passes and size requests, so that the growth of this step is judged and not only its time.

## Tests

`breadth`, `churn`, `form` and `popover` in `bench/app/tests/specs` lose their `limit event` comments, and all six scenarios judge the new counts as `constant`.
