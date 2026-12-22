---
title: Draw a hand-ordered table in a windowed list
area: collections
kind: feature
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, tests/star/collections, examples/todos, examples/todos/logic, examples/todos/tests/star, bench/app, tests/apps/builders, docs/ui.adoc, docs/lists.adoc, docs/search-config.tsv]
---

An app author can show a table whose order the user sets by hand (a to-do list, the steps of a plan) in a windowed list, where moving one row writes one row. Today `Ui.table_list` (`platform/Ui.roc:346-361`) draws an `Engine.Table` sorted by a `QueryPlan`, so a user-defined order requires rewriting rank numbers on every displaced row. `Engine.OrderedTable`, `Engine.ordered_view_counted`, and `Engine.ordered_view_where_counted` are already in the platform from `foundation/05-engine-0-10-0.md`.

## Proposed API

```roc
## Whether a row in an `ordered_list_where` is shown or hidden by the active query.
RowKeep : [Keep, Drop]

## A hand-ordered table and row template for `Ui.ordered_list`.
OrderedSource(ctx, st, k, v) : {
	table : Engine.Cell(st, Engine.OrderedTable(k, v)),
	row : (Signal(Engine.Row(Engine.In(ctx, Engine.Window), k), k), Engine.State(Engine.Row(Engine.In(ctx, Engine.Window), k), v) -> Elem(Engine.Row(Engine.In(ctx, Engine.Window), k))),
}

## A `list` of the rows of an ordered table, in the table's order, drawing
## only the rows around those in sight, as `table_list` does.
ordered_list : ListProps(ctx), OrderedSource(ctx, st, k, v) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]

## A filtered view of an ordered table and row template for `Ui.ordered_list_where`.
## `keep` returns `Keep` to include a row or `Drop` to omit it (such as active
## items of a hand-ordered list, or outline rows whose parents are expanded).
OrderedView(ctx, st, q, k, v) : {
	table : Engine.Cell(st, Engine.OrderedTable(k, v)),
	query : Signal(Engine.In(ctx, Engine.Window), q),
	keep : (q -> (k, v -> RowKeep)),
	row : (Signal(Engine.Row(Engine.In(ctx, Engine.Window), k), k), Engine.State(Engine.Row(Engine.In(ctx, Engine.Window), k), v) -> Elem(Engine.Row(Engine.In(ctx, Engine.Window), k))),
}

ordered_list_where : ListProps(ctx), OrderedView(ctx, st, q, k, v) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]
```

```roc
Ui.ordered_list({ label: "Tasks" }, { table: cells.todos, row: |key, todo| todo_row(key, todo) })
```

A reorder is one write to the cell: `cells.todos.update(|table| table.move(id, Before(other)))`.

Passing `{ table, row }` and `{ table, query, keep, row }` keeps both builders at two arguments (props + source record), avoids swapping adjacent arguments, and replaces `Bool` with `RowKeep` (`[Keep, Drop]`) in the public signature; `ordered_list_where` translates `Keep` / `Drop` to `Bool` for `Engine.ordered_view_where_counted`.

For Windows precedent, `roc-native-windows/platform/FluentDataGrid.roc:718-727` exposes ordered tables via `OrderedSourceProps` on its data grid. Here the list builders are the row sources, so `ordered_list` and `ordered_list_where` mirror `table_list`.

## Host work

None. Both builders wrap `Engine.ordered_view_counted` and `Engine.ordered_view_where_counted` just as `table_list` wraps `Engine.table_view_counted`, using `ListWords.first_window`, `window_word`, and `window_of` (`window-start`, `window`, `view-rows`). The host already handles `MOVE` inside `RowModel`.

Edge cases:

- Empty `OrderedTable` or query filtering out all rows: `view-rows` is `0`, `RowModel` holds `0` rows, and `move` on an empty table or missing key is a no-op in `Engine.OrderedTable`.
- Window moves vs in-window moves: A `move` entirely outside the held window emits zero host commands (`1` turn, `0` commands); a `move` inside the window emits `MOVE` on the row node (`1` turn, `1` command).
- Cost: Mount builds the window; a move updates one row in `O(1)` host work (`O(log N)` / amortized constant in `Engine.OrderedTable`).

## Modelling

Quint. No new host state machine. The host sees the same `ui-list`, `window` event, `MOVE` command, and `view-rows` attribute already covered by `models/row_window.qnt` (specifically its `moved` action).

roc-star.

- `tests/star/collections/correctness.roc`: add `row-keep` checking `ListWords.row_keep_bool` (`Keep` -> `Bool.True`, `Drop` -> `Bool.False`) and round-trip predicates.
- `examples/todos/tests/star/correctness.roc`: state-machine property over `Todos.move_up`, `Todos.move_down`, and `Todos.move_to`: any sequence of moves preserves the exact key set, `move_up` then `move_down` on an interior item restores order, moving the first item up or the last item down is a no-op, and moving a missing key is a no-op.
- `examples/todos/tests/star/perf.roc`: `move one item` across `1,000` to `64,000` to-dos with `max_growth: Logarithmic` (sub-linear; never linear in `N`).

## Tests

`tests/apps/builders` adds specs for `ordered_list` (moving a row up and checking the new order) and `ordered_list_where` (filtering with `RowKeep` and moving a kept item). To-Do's `reorder` spec moves a task with the Move Up / Move Down buttons and shortcuts. A scenario `ordered` in `bench/app` runs at 2,000, 20,000 and 200,000 rows, with and without a filter. At each size an in-window move is `1` turn and `1` move command, and an out-of-window move is `1` turn and `0` commands. `growth` judges both as `constant`, allocations included.

## Documentation

- `docs/ui.adoc`, "Lists" (reference): `RowKeep`, `OrderedSource`, `OrderedView`, `ordered_list`, `ordered_list_where`, and a comparison table (`list`, `table_list`, `ordered_list`, `ordered_list_where`) noting that ordered lists have no `sort` and cost one row per move. Add `RowKeep`, `OrderedSource`, `OrderedView`, `ordered_list`, `ordered_list_where` to `docs/search-config.tsv`.
- `docs/lists.adoc`, "Let the user order and edit a list" (how-to): add "Keep the user's order".
- Release note: "`Ui.ordered_list` and `Ui.ordered_list_where` draw an `Engine.OrderedTable` in a windowed list."

## Examples

Home: To-Do (`examples/todos`). Tasks live in an `Engine.OrderedTable` rendered with `Ui.ordered_list`, with Move Up and Move Down buttons and keyboard shortcuts. This plan owns the one rework of To-Do's rows (and integrates `07-edit-cell-text.md` or `09-drag-rows.md` if already landed; before 1.0, any older saved table format is dropped). Comments explain `OrderedTable` declaration and `Place` moves (`Before` / `After` / `First` / `Last`).

## Performance

- **What can grow:** Rows in the table, rows a filter drops and moves made in one handler. The cost of a move and the views held must not depend on the number of rows.
- **Record:** To-Do's `reorder` spec, and the scenario `ordered` in `bench/app`. The roc-star `move one item` workload keeps its logarithmic growth.
- **Expected cost:** A move in sight is 1 turn and 1 move command, and a move out of sight is 1 turn and no commands, as spec bounds. Rows materialized and views created stay at the window's size, and command bytes and allocations for one move stay the same at all three sizes. Mount builds the window only.
- **Look for:** A whole-table copy or a second ordered view rebuilt for one move, `keep` run again over every row when one row moved, and a list reload where a move command would do.
- **Queries:** `turns`, `syncs` (`row-materialize`, `view-create`, `list-reload`, `command-bytes`) and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `RowKeep`, `OrderedSource`, `OrderedView`, `ordered_list`, and `ordered_list_where` as 2-argument functions taking record descriptors with zero `Bool` flags in public APIs.
- [ ] `examples/todos` migrates to `Engine.OrderedTable` and `Ui.ordered_list` with Move Up/Down actions; `tests/apps/builders` covers both `ordered_list` and `ordered_list_where`.
- [ ] `tests/star/collections/correctness.roc` (`row-keep`) and `examples/todos/tests/star/{correctness,perf}.roc` (`move one item` with `max_growth: Logarithmic` up to 64,000 items) pass.
- [ ] The scenario `ordered` of `bench/app` passes at its three sizes, with and without the filter (`1` turn / `1` command in-window; `1` turn / `0` commands out-of-window; both `constant`), and To-Do's `reorder` spec passes.
- [ ] `docs/ui.adoc`, `docs/lists.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-signals` `engine/Engine.roc` at `0.10.0`: `OrderedTable`, `Place`, `ordered_view_counted`, `ordered_view_where_counted`.
- `roc-native-windows/platform/FluentDataGrid.roc:718-727` (`OrderedSourceProps`, Windows precedent).
- `platform/Ui.roc:346-361` (`table_list`), `platform/ListWords.roc`.
