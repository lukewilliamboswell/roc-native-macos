---
title: Find why a row's cells leave the table, and stop reloading the list to edit
area: collections
kind: fix
size: S
depends_on: []
needs_roc_signals_release: no
touches: [host/elements/Lists.swift, host/tests/ListColumnsModelTests.swift, models/list_columns.qnt, docs/architecture-views.adoc]
---

Once this lands, starting to edit a cell touches that cell's row and no other. Today `ListBox.attachEditorCell` reloads the whole table when the cell it wants to edit is in no window. It happens after rows and columns have moved.

## What is known

The comment blames AppKit for keeping a row that has left the table. Reading the code neither proves nor rules that out, and two things the list does itself could cause it:

- **The list hands AppKit the same cell again.** `tableView(_:viewFor:row:)` returns the view it keeps for the row's node (`cells`), and does not ask the table to make one. When a row is removed and inserted at the same index, or moves, the old row view and the new one both claim that cell for a time. If AppKit clears the old row view last, the cell ends up in neither.
- **The list calls the delegate method itself.** `cellForEditing` falls back to it when the table has no view for the cell. That makes a cell which is in no row view.

## The work

1. Record the steps that lead there: run `ListColumnsModelTests` with a trap in `attachEditorCell`, and keep the shortest trace.
2. Repeat those steps in a small AppKit program that makes a new cell each time. If no cell is lost, the cause is the list's reuse. If one is, repeat it with the cells kept, to have both results.
3. If the cause is ours, attach the cell when its row view arrives (`didAdd`), which runs after the old row view has gone. Remove `attachEditorCell` and the direct call to the delegate.
4. If the cause is AppKit's, report it with the small program, and leave a `TODO` that links the report. Reload only the row being edited.

## Tests

- The recorded trace joins the model's traces.
- Bench: start an edit after moving a row in lists of 100, 1,000 and 10,000 rows. `list-reload` is 0 at each size.

## Performance

- **What can grow:** The rows of the list. Starting an edit must not depend on them.
- **Record:** The spec that edits a cell in the builders app for ordinary use, and the scenario under "Tests" at 100, 1,000 and 10,000 rows.
- **Expected cost:** An edit lays out its own row and installs one editor. `list-reload` is 0, and `row-materialize` is at most 1.
- **Look for:** A second layout pass only to find the cell, and rows made again that were already shown.
- **Queries:** `turns`, `syncs` with its work counts, and `compare` for the sizes.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] No edit reloads the table.
- [ ] The comment names a cause that was shown.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
