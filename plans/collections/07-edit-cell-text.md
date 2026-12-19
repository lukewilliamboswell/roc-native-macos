---
title: Edit a list cell's text in place
area: collections
kind: feature
size: M
depends_on: ["Add columns and a header to lists", "Let the app own which list row is selected", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Views.swift, host/Lists.swift, host/Spec.swift, host/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, models/list_columns.qnt, examples/todos, examples/todos/logic, examples/todos/tests/star, tests/apps/builders, host/tests/ListColumnsModelTests.swift]
---

A user can rename a row where it stands, as in Finder: click the text of a selected row, or press Return, type, and press Return again to keep the new text or Escape to drop it. A list's cells are ordinary elements, so a checkbox, a dropdown or a text field already works in a row. What is missing is the cell that reads as a label until the user edits it. `Ui.text` is a label that cannot be edited (`host/Views.swift:50-66`), and `Ui.text_field` always draws as a field and sends every keystroke (`host/Views.swift:1081-1084`), so an app cannot tell a finished edit from an abandoned one.

## Proposed API

```roc
## A cell of text the user can edit in place. It reads as a label; a click
## on it in a selected row, or Return, turns it into a field. `on_commit`
## receives the text when the user presses Return or Tab or clicks away,
## if it changed. Escape ends the edit and sends nothing.
EditableTextProps(ctx) := {
	on_commit : HandlerOf(ctx, Str),
	editing : [Editable, Locked] ?? Editable,
	color : Color ?? Label,
	design : Design ?? Proportional,
	width : Length ?? Fill,
}

editable_text : Signal(ctx, Str), EditableTextProps(ctx) -> Elem(ctx)
```

```roc
Ui.editable_text(
	contact.signal().map(|c| c.name),
	{ on_commit: Engine.handle_by(key, |id, typed| [cells.contacts.update(|table| table.update(id, |c| { ..c, name: typed }))]) },
)
```

The field holds the draft while the user types, and the app hears one event with the finished text. The app is still the owner of the value: after a commit the field shows whatever the signal says, so an app that rejects the text simply does not write it.

Windows declares an editor per column (`TextEditor`, `NumberEditor`, `ChoiceEditor`, `DateEditor`, `ToggleEditor`, `CustomEditor`; roc-native-windows `platform/FluentDataGrid.roc:671-679`) with one `on_cell_commit` for the grid that carries the row, the column and the value as text. Here a cell is an element with its own typed handler, so the choice, date and toggle editors are the controls an app already places in a row, and only the text editor needs a new builder.

## Host work

A new element, `ui-editable-text`: an `NSTextField` drawn as a label (no bezel, no background) that is editable.

- Inside a list AppKit begins the edit itself: a click on the text of an already selected row, after the double-click interval, makes the field first responder. The host also begins it on Return in a selected row whose first editable cell exists, with `editColumn(_:row:with:select:)`; Return then stops meaning `activate` for that row.
- `control(_:textShouldEndEditing:)` and the end-editing notification send `commit` with the field's text when it differs from the `value` attribute, then set the field back to the attribute, as a checkbox goes back to the engine's state (`host/Views.swift:1054-1060`). The engine's answer arrives in the same turn.
- Escape (`cancelOperation:`) restores the attribute's text and sends nothing.
- Tab commits and moves to the next editable cell of the row, then to the first of the next row.
- An attribute write to `value` while its field is being edited is held until the edit ends, so a turn caused by something else does not replace what the user is typing.
- Outside a list the same element edits on a click and commits the same way.

Two limits follow from the row model. A row that scrolls far enough to leave the window while it is being edited is removed by the engine, and its field with it; the host commits the text before it forgets the row. A cell's draft lives in its view, so a reload of the rows (more than 64 changes in a batch, `host/Lists.swift:26`) ends an edit with a commit as well.

The cost is one turn per committed edit. Everything runs on the main thread. No catalog change.

## Modelling

Quint. This issue extends `models/list_columns.qnt` with the open editor. The editor and the column order belong to one table and one delegate, so they are one machine and one model. The precedents are `roc-native-windows/models/data_grid.qnt` and the `editWhileReorderingTest` run of `roc-native-windows/models/grid_columns.qnt`.

- State added: `editor`, none or a row key, a column key and a draft; `value`, the engine's text per cell; `held`, an attribute write waiting for the edit to end.
- Actions added: `beginEdit`, `typeDraft`, `commit`, `cancel`, `engineWritesValue` during an edit, `reorder` of a column during an edit, `engineMovesRow`, `engineRemovesRow`, `rowLeavesWindow` and `reload`.
- Invariants added: `invEditorOnLiveCell`, the editor names a held row and a declared column; `invEditorFollowsKeys`, a column reorder or a row move leaves the editor on the same row key and column key; `invOneEnding`, every edit ends in exactly one `commit` or one cancel, and nothing is sent after a cancel; `invCommitOnlyIfChanged`; `invHeldWriteShown`, a write held during an edit is what the cell shows after a cancel.
- Witness runs: `reorderColumnWhileEditingTest`, `rowScrollsOutWhileEditingTest` (the host commits before it forgets the row), `engineWritesDuringEditTest` and `escapeSendsNothingTest`.

`host/tests/ListColumnsModelTests.swift` gains these actions and runs: it opens a field editor on a `ListBox` cell, moves its column, ends the edit both ways and compares the events. Replay only: every transition is on the main thread.

roc-star. The Roc here is the app's handling of the committed text. `examples/todos/tests/star/correctness.roc` gains a target over `Todos.retitle`: the result is never empty or only spaces, it is unchanged by a second `retitle`, and a rejected title leaves the to-do as it was. `examples/todos/tests/star/perf.roc` gains `retitle`, linear in the length of the title and flat in the number of to-dos.

## Tests

`(edit LOC "text")` begins an edit, types and commits; `(edit LOC "text" :cancel)` types and presses Escape. `LOC` uses a new locator `(editable-text "Buy milk")`, which composes with `within`. The dump shows the element as `(editable-text "Buy milk")`, with `:editing true` while its editor is open. A spec in `tests/apps/builders` renames a row, expects the new text, then cancels a second edit and expects no change and no turn; a second spec edits a cell while its column is moved. To-Do's `rename` spec does the same on a task.

## Documentation

- `docs/ui.adoc`, "Builders" and "Props" (reference): `editable_text`, with the contract that the field holds the draft and the app hears only the finished text, that Escape sends nothing, that an app refuses a text by not writing it, and that an edit is committed when its row leaves the window. "Events" gains `commit`.
- `docs/lists.adoc` (how-to): a new section, "Let the user order and edit a list", which starts here with "Rename a row in place": the builder, `on_commit`, and refusing a title.
- `docs/architecture-views.adoc`, "Lists" (explanation): how an edit begins in a row and why a write is held while the editor is open. "The vocabulary on the wire" (reference) gains the element.
- `docs/specs.adoc` (reference): the step and the locator.
- Release note: "`Ui.editable_text` is a label the user edits in place."

## Examples

Home: To-Do (`examples/todos`). The user renames a task where it stands, with a click on a selected row or Return, as in Reminders. The rework of To-Do's rows belongs to "Draw a hand-ordered table in a windowed list", as "Polish todos into a to-do list a person would keep" plans. This issue adds one handler to the reworked row, the title's `on_commit`. If this issue lands first, it covers itself in `tests/apps/builders`, and the rework carries the handler into To-Do. A reader of the reworked row learns from its comments what `on_commit` receives and how `Todos.retitle` refuses an empty title. `README.md` gains nothing.

`tests/apps/builders` gets an editable cell in a list with columns and one outside a list.

## Open questions

Should Return begin an edit or activate the row when a row has both? Finder renames on Return and opens on Command-O or a double-click. I recommend the same: Return edits when the row has an editable cell, and a double-click still sends `activate`.

## References

- roc-native-windows `platform/FluentDataGrid.roc:632-700`, `docs/ui.adoc` "Editable data grids".
- https://developer.apple.com/documentation/appkit/nstableview/editcolumn(_:row:with:select:)
- https://developer.apple.com/documentation/appkit/nstextfield
- https://developer.apple.com/documentation/appkit/nscontroltexteditingdelegate
