---
title: "Undo, redo and delete in To-Do from the Edit menu"
area: menus
kind: feature
size: S
depends_on: ["Draw a hand-ordered table in a windowed list"]
needs_roc_signals_release: no
touches: [examples/todos, docs/commands.adoc, docs/examples.adoc]
---

In To-Do, Command-Z takes back the last change and Shift-Command-Z makes it again. Edit > Delete and the Delete key remove the selected task. The menu says what Undo does, such as "Undo Remove Task". `Ui.edit_command` is there, and the menus fixture shows it.

## What changes

The page keeps the changes that it can take back, in `logic/Todos.roc`:

```roc
Change : [Put(U64, Task, [Before(U64), After(U64), Last]), Move(U64, Place), Remove(U64)]
```

One function gives the change of the table and one the SQL statements, made of those that To-Do has. The handlers of the page go through it, so a change and its reverse are the same kind of value. The page holds every task, so it knows the old task and its place in the turn of the change.

- A removed task comes back to its place, by a put and a move in one transaction.
- "Mark all" and Clear Completed are one statement each and don't name their tasks. Their reverse comes from the page's table and is one step.
- An Undo is saved like any other change, and the row that came back is selected. While a change that could not be saved waits for "Try Again", an Undo changes the page at once and its statements wait behind that change, so they are saved in order.
- A new change empties the list for Redo. The history isn't saved.
- The oldest steps leave above 1,000 steps, or above 10,000 changed tasks in all. The last step always stays, so that the last action can be undone at any size.

## Tests

- `expect`s in `logic/Todos.roc` for the reverse of each change, and for both bounds.
- `tests/star/correctness.roc`: after any changes, undoing all of them gives the first list again, and redoing them the last one.
- One spec removes, moves and clears tasks, takes each back and starts again to see that it was saved.

## Documentation

`docs/commands.adoc`, "Answer Undo and Delete", shows the history of To-Do in place of the fixture's.

## Performance

- **What can grow:** the history, and the tasks in one step.
- **Record:** a case in `examples/todos/tests/star/perf.roc`.
- **Expected cost:** an Undo costs what its change cost, whatever the length of the list and of the history. Nothing runs on a key press.

## Acceptance Criteria

- [ ] Each kind of change can be undone and redone in To-Do, in order, and is saved.
- [ ] The star case is constant in the list and in the history.
