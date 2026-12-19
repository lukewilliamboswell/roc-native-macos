---
title: Draw a hand-ordered table in a windowed list
area: collections
kind: feature
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, examples/todos, bench/rows, docs/ui.adoc, docs/lists.adoc, examples/todos/logic, examples/todos/tests/star, tests/apps/builders]
---

An app author can show a table whose order the user sets by hand (a to-do list, the steps of a plan) in a windowed list, where moving one row writes one row. Today `Ui.table_list` draws an `Engine.Table` through a query and a plan (`platform/Ui.roc:346-361`), so its order is a sort the app computes, and a hand order needs a rank column the app rewrites for every row a move displaces. roc-signals 0.10 has `OrderedTable` and the views that draw it; the engine this platform pins does not (`platform/main.roc:26`).

## Proposed API

```roc
## A `list` of the rows of an ordered table, in the table's order, drawing
## only the rows around those in sight, as `table_list` does.
ordered_list : ListProps(ctx), Engine.Cell(st, Engine.OrderedTable(k, v)), (Signal(row, k), Engine.State(row, v) -> Elem(row)) -> Elem(ctx)

## As `ordered_list`, of the rows `keep(query)` lets through: the active
## items of a hand-ordered list, or the rows of an outline whose parents
## are expanded.
OrderedView(ctx, q, k, v) : { query : Signal(ctx, q), keep : (q -> (k, v -> Bool)) }

ordered_list_where : ListProps(ctx), Engine.Cell(st, Engine.OrderedTable(k, v)), OrderedView(Engine.In(ctx, Engine.Window), q, k, v), (Signal(row, k), Engine.State(row, v) -> Elem(row)) -> Elem(ctx)
```

Here `row` stands for `Engine.ViewRow(Engine.In(ctx, Engine.Window), k)`, the row context of the engine's ordered views.

```roc
Ui.ordered_list({}, cells.todos, |key, todo| todo_row(key, todo))
```

A move is the engine's write: `cells.todos.update(|table| table.move(id, Before(other)))`.

Windows reaches the same engine views through its data grid's `OrderedSourceProps` (roc-native-windows `platform/FluentDataGrid.roc:718-727`). Here the list builders are the row sources, so there is one builder for each engine view, named as `table_list` is.

## Host work

None. The builders wrap `Engine.ordered_view_counted` and `Engine.ordered_view_where_counted` exactly as `table_list` wraps `Engine.table_view_counted`: the list keeps the window in a state, the host asks for a new window with the `window` event, and the engine sets `view-rows`. The host cannot tell the three apart.

The cost model is the engine's and matches `table_list`: a mount draws the window, a move inside the window is one move of the row's nodes, and a move outside it draws nothing (roc-signals `engine/Engine.roc` at 0.10.0, `ordered_view`).

## Modelling

Quint. This issue adds no host state machine. The host sees the same `ui-list`, the same `window` event and the same `view-rows` attribute whichever engine view draws the rows, and `models/row_window.qnt` already covers them; its `moved` action is the one an ordered table exercises most.

roc-star. `examples/todos/tests/star/correctness.roc` gains a state-machine target over `Todos.move_up`, `Todos.move_down` and `Todos.move_to`: any sequence of moves keeps the same keys, moving up and then down restores the order, and a move of the first item up or the last down changes nothing. `examples/todos/tests/star/perf.roc` gains `move one item` at 1,000 to 64,000 to-dos. The engine documents a move as writing one row, so the cost must not grow linearly with the list, and the workload states the bound it measures.

## Tests

A spec in `tests/apps/builders` moves a row of an ordered list up and expects the new order; To-Do's `reorder` spec does the same on a task. `bench/rows` gains an ordered mode at 200,000 rows whose spec bounds a move inside the window at one turn and one move command, and a move outside it at one turn and no commands.

## Documentation

- `docs/ui.adoc`, "Lists" (reference): the two builders, and a table for choosing among the three: `list` for rows the app holds as elements, `table_list` for a table shown through a query, `ordered_list` for an order the user sets. It says that an ordered list has no sort and that a move writes one row.
- `docs/lists.adoc`, "Let the user order and edit a list" (how-to) gains the step "Keep the user's order": the ordered table and one move.
- Release note: "`Ui.ordered_list` and `Ui.ordered_list_where` draw an `Engine.OrderedTable` in a windowed list."

## Examples

Home: To-Do (`examples/todos`). Tasks stay in the order the user puts them: the table becomes an ordered table, the rows a `Ui.ordered_list`, and Move Up and Move Down get buttons and key shortcuts. This issue owns the one rework of To-Do's rows: it moves the list to the ordered table and rewrites the row. "Edit a list cell's text in place" and "Drag rows to reorder a list and to move them between lists" each add one handler to that row, and the rework carries in the use of either that has landed before it. Before 1.0 a list saved by the older table is dropped. A reader learns from the new code how an ordered table is declared and that a move names a row and a place. `README.md` gains nothing.

`tests/apps/builders` gets an `ordered_list` and an `ordered_list_where` with a filter.

## References

- roc-signals `engine/Engine.roc` at 0.10.0: `OrderedTable`, `Place`, `ordered_view_counted`, `ordered_view_where_counted`.
- roc-native-windows `platform/FluentDataGrid.roc:718-727`.
