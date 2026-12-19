---
title: Edit a list cell's text in place
area: collections
kind: feature
size: M
depends_on: ["Add columns and a header to lists", "Let the app own which list row is selected", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/ListWords.roc, host/window/Views.swift, host/elements/Lists.swift, host/driver/Spec.swift, host/driver/Dump.swift, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, docs/ui.adoc, docs/lists.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/search-config.tsv, models/list_columns.qnt, tests/star/collections, examples/todos, examples/todos/logic, examples/todos/tests/star, tests/apps/builders, host/tests/ListColumnsModelTests.swift]
---

A user can rename a row in place as in Finder: click the label in an already selected row (or press Return), edit the text, and press Return or Tab or click away to commit, or press Escape to discard changes. Today `Ui.text` (`Label` in `host/window/Views.swift`) is read-only and `Ui.text_field` always draws a bezel and emits `input` on every keystroke, giving apps no distinction between an in-progress draft and a committed or cancelled rename.

## Proposed API

```roc
## Whether an `editable_text` cell can currently be edited by the user.
EditingMode : [Editable, Locked]

## A cell of text the user can edit in place. It draws as a label; a click
## on it in a selected row, or Return, turns it into a field. `on_commit`
## receives the text when the user presses Return or Tab or clicks away, if
## it changed. Escape discards the draft and sends nothing.
EditableTextProps(ctx) := {
	on_commit : HandlerOf(ctx, Str),
	editing : Signal(ctx, EditingMode) ?? Engine.const(Editable),
	style : TextStyle ?? Body,
	color : Color ?? Label,
	design : Design ?? Proportional,
	overflow : TextOverflow ?? TruncateTail,
	align : TextAlign ?? Natural,
	width : Length ?? Fill,
	squeeze : Squeeze ?? Standard,
}

editable_text : Signal(ctx, Str), EditableTextProps(ctx) -> Elem(ctx)
```

```roc
Ui.editable_text(
	contact.signal().map(|c| c.name),
	{
		on_commit: Engine.handle_by(
			key,
			|id, typed| [cells.contacts.update(|table| table.update(id, |c| { ..c, name: typed }))],
		),
	},
)
```

The field holds the draft locally while typing, and the app receives one `commit` event only when the user finishes an edit with changed text. After `commit`, the field renders whatever `Signal(ctx, Str)` supplies, so an app rejecting an invalid title simply leaves its state unchanged and the label reverts to the old text.

Whereas `roc-native-windows/platform/FluentDataGrid.roc:632-700` (`roc-native-windows/docs/ui.adoc` "Editable data grids") declares typed column editors with one grid-wide `on_cell_commit`, macOS list cells are already arbitrary elements with typed handlers, so only the label-until-edited text cell needs a dedicated builder.

## Wire encoding (`platform/ListWords.roc`)

- `editing_mode_word : EditingMode -> Str`: `Editable` -> `"editable"`, `Locked` -> `"locked"`.
- `parse_editing_mode : Str -> Try(EditingMode, [BadEditingMode(Str)])`.

## Host work

Add element `ui-editable-text` using a borderless, backgroundless `NSTextField` subclass (`EditableLabel`) that draws like `Label` when idle and switches to `isEditable = true`, `isSelectable = true`, with `delegate` hooks while editing.

- Starting an edit:
  - Inside `ListBox`, clicking an `EditableLabel` inside an already selected row (after AppKit's double-click interval) begins editing, provided `editing == "editable"` and the row is not a section header. Pressing Return in a selected row that contains at least one `Editable` `ui-editable-text` calls `table.editColumn(_:row:with:select:)` on the first editable cell, and Return stops firing `activate` on that row (double-click continues to fire `activate`).
  - Outside a list, clicking an `Editable` `ui-editable-text` focuses and opens its field editor directly.
- IME, Escape, Tab, and Commit rules:
  - IME marked text: In `control(_:textView:doCommandBy:)`, if `textView.hasMarkedText()` is `true`, return `false` so CJK/dead-key composition handles Return, Escape, and Tab normally without committing or cancelling the cell.
  - Escape (`cancelOperation:`): Marks the active session as cancelled, restores the `value` attribute (including any attribute write held during editing), ends editing, and dispatches **no** `commit` event.
  - Return / Tab / focus loss (`control(_:textShouldEndEditing:)` / `controlTextDidEndEditing:`): If not cancelled and `field.stringValue != baselineValue`, dispatches `commit` on `ui-editable-text` with `field.stringValue` and restores `field.stringValue` to `value` (or held `value`) until the engine's turn updates it in the same `TurnQueue` pass. If `field.stringValue == baselineValue`, dispatches nothing. On Tab (`insertTab:` / `insertBacktab:`), commits first and advances focus to the next/previous `Editable` `ui-editable-text` in the row, or the first/last editable cell of the adjacent item row (skipping `Locked` cells and section headers).
- Concurrent updates & row lifecycle races:
  - Attribute write mid-edit: If `value` changes in an engine turn while that `EditableLabel` is actively editing, store it in `heldValue` instead of overwriting the user's draft; apply `heldValue` immediately when editing ends (or when Escape cancels).
  - `editing` switches to `Locked` mid-edit: End the active session immediately (committing if `stringValue != baselineValue` and not cancelled) and set `isEditable = false`.
  - Row scrolled out of window (`rowLeavesWindow`) or bulk reload (`> 64` changes): Commit any changed, uncancelled draft before dropping the view so typed text is not silently lost.
  - Engine deletes the row (`engineRemovesRow`): The row no longer exists in the table; close/discard the field editor cleanly **without** dispatching `commit` (preventing ghost edits against a deleted key).

One committed edit costs one turn. Everything runs on `@MainActor`. No `host/interfaces.json` changes.

## Modelling

Quint. Extend `models/list_columns.qnt` with the active cell editor (sharing the table and delegate state machine). Precedent: `roc-native-windows/models/data_grid.qnt` and `editWhileReorderingTest` in `roc-native-windows/models/grid_columns.qnt`.

- State added: `editor` (`None` | `{ rowKey, colKey, draft, baseline }`), `cellValue` per `(rowKey, colKey)`, `heldWrite` (`None` | `Str`), `editingMode` (`Editable` | `Locked`).
- Actions added: `beginEdit`, `typeDraft`, `commit`, `cancel`, `engineWritesValue`, `engineLocksCell`, `reorder`, `engineMovesRow`, `engineRemovesRow`, `rowLeavesWindow`, `reload`.
- Invariants added:
  - `invEditorOnLiveCell`: any active `editor` references a currently held row, a declared column, and an `Editable` cell.
  - `invEditorFollowsKeys`: column reorder or row move preserves `editor.{rowKey, colKey}`.
  - `invOneEnding`: every edit terminates in at most one `commit` (if changed and row still exists) or `cancel`, never both, and never `commit` after `cancel` or after `engineRemovesRow`.
  - `invCommitOnlyIfChanged`: `commit` is emitted only when `draft != baseline`.
  - `invHeldWriteShown`: a write held during an edit becomes the visible cell value upon cancel or commit completion.
- Witness runs: `reorderColumnWhileEditingTest`, `rowScrollsOutWhileEditingTest` (commits before dropping), `rowDeletedWhileEditingTest` (discards with zero `commit`), `engineWritesDuringEditTest`, `escapeSendsNothingTest`.

Host replay test: `host/tests/ListColumnsModelTests.swift` adds field-editor replay actions, column reorder during edit, and all five witnesses on `ListBox` (`@MainActor`).

roc-star.

- `tests/star/collections/correctness.roc`: `editing-words` tests `EditingMode` round-trip and malformed input rejection.
- `examples/todos/tests/star/correctness.roc`: `Todos.retitle` never produces empty or whitespace-only titles, is idempotent on valid titles, and leaves the todo unchanged when rejected.
- `examples/todos/tests/star/perf.roc`: `retitle` over 16 to 4,096-byte titles (`max_growth: Linear` in title length, `Constant` in todo count).

## Tests

Add locator `(editable-text TEXT)` (composing with `within`) and steps `(edit LOC TEXT)` (begins edit, types `TEXT`, presses Return) and `(edit LOC TEXT :cancel)` (types `TEXT`, presses Escape) in `cli/{Spec,SpecRun}.roc`, `scripts/src/{Spec,SpecRun}.roc`, and `host/driver/Spec.swift`. Dumps format `(editable-text "Buy milk")` with `:editing #t` only while the editor is open and `:locked #t` when `Locked`. `tests/apps/builders` covers renaming a row, cancelling with Escape (verifying zero turns), editing while moving a column, editing when a row is deleted, and an `editable_text` outside a list. To-Do's `rename` spec exercises renaming a task.

## Documentation

- `docs/ui.adoc`, "Builders", "Props", and "Events" (reference): `EditingMode`, `EditableTextProps`, `editable_text`, `commit` event, Escape/IME/Tab semantics, held writes, scroll-out commit vs deletion discard. Add `EditingMode`, `EditableTextProps`, `editable_text` to `docs/search-config.tsv`.
- `docs/lists.adoc` (how-to): start "Let the user order and edit a list" with "Rename a row in place".
- `docs/architecture-views.adoc`, "Lists" and "The vocabulary on the wire" (explanation & reference): editor lifecycle, held-write buffering, `ui-editable-text`, `value`, `editing`, `commit`.
- `docs/specs.adoc` (reference): `(editable-text ...)`, `(edit ...)`, `:editing #t`.
- Release note: "`Ui.editable_text` is a label the user edits in place."

## Examples

Home: To-Do (`examples/todos`). The row rework lives in `08-ordered-list.md`; whichever of `07` and `08` lands second adds `on_commit` on the reworked row using `Todos.retitle` (with `tests/apps/builders` holding the standalone tests if `07` lands first). Comments explain `on_commit` and empty-title rejection.

## Decisions

- Return opens an inline edit on a row with an `editable_text` cell while double-click sends `activate`: Matching Finder, Return initiates rename when the selected row holds an `Editable` `ui-editable-text` cell, while double-clicking still dispatches `on_activate`.

## Acceptance Criteria

- [ ] `platform/Ui.roc` defines `EditingMode`, `EditableTextProps(ctx)`, and `editable_text`; `platform/ListWords.roc` encodes/decodes `EditingMode`.
- [ ] `host/window/Views.swift` and `host/elements/Lists.swift` implement `ui-editable-text` (`EditableLabel`), respect IME `hasMarkedText()`, cancel on Escape without `commit`, commit changed drafts on Return/Tab/focus-loss/scroll-out/reload, discard without `commit` on `engineRemovesRow`, and buffer mid-edit `value` writes.
- [ ] `models/list_columns.qnt` passes `quint test` and `quint run --mbt` (all editor invariants and 5 witnesses), and `host/tests/ListColumnsModelTests.swift` passes plain, ASan, and TSan runs.
- [ ] `tests/star/collections/correctness.roc`, `examples/todos/tests/star/{correctness,perf}.roc`, `cli/Spec*.roc` + `scripts/src/Spec*.roc`, `tests/apps/builders` specs, and To-Do's `rename` spec pass.
- [ ] `docs/ui.adoc`, `docs/lists.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/search-config.tsv`, release notes, `blueprint run docs`, and `blueprint run check` pass.

## References

- `roc-native-windows/platform/FluentDataGrid.roc:632-700`, `roc-native-windows/docs/ui.adoc` "Editable data grids", `roc-native-windows/models/data_grid.qnt` (Windows precedent).
- `host/window/Views.swift`, `host/elements/Lists.swift`.
- `https://developer.apple.com/documentation/appkit/nstableview/editcolumn(_:row:with:select:)`, `https://developer.apple.com/documentation/appkit/nstextfield`, `https://developer.apple.com/documentation/appkit/nscontroltexteditingdelegate`.
