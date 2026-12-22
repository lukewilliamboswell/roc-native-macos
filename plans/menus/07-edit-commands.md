---
title: Let an app answer Undo, Copy and other Edit commands outside text
area: menus
kind: feature
size: M
depends_on: ["Give every app the standard App, File, Edit, View, Window and Help menus", "Declare an app's commands and menus with Ui.menu_bar", "Give each element kind one file for its view, attributes and events", "Open several windows over one store with Ui.windows", "Polish todos into a to-do list a person would keep", "Draw a hand-ordered table in a windowed list", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, platform/UiWords.roc, host/app/Menus.swift, host/elements/EditCommandKind.swift (new), host/window/Hover.swift, host/window/WindowHost.swift, host/driver/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, models/edit_commands.qnt (new), models/key_dispatch.qnt, host/tests/EditCommandsModelTests.swift (new), tests/star/menus/, tests/apps/menus/, examples/todos/, docs/ui.adoc, docs/commands.adoc, docs/architecture-views.adoc, docs/specs.adoc, docs/conventions.adoc, docs/search-config.tsv, models/README.md]
---

An app defines what Undo, Redo, Cut, Copy, Paste, Delete, and Select All do when no text field or text area is being edited: Delete removes the selected row, Undo reverts the last edit, Copy places the selection on the pasteboard. The standard Edit menu items and their shortcuts call the app's handler, while active text controls keep AppKit's built-in text editing.

## Proposed API

```roc
## A standard command of the Edit menu.
EditCommand : [Undo, Redo, Cut, Copy, Paste, Delete, SelectAll]

## The Edit menu item's title: AppKit's default (`"Undo"`, `"Redo"`, ...),
## or custom text such as `"Undo Move"`.
EditTitle(ctx) : [StandardTitle, Titled(Signal(ctx, Str))]

## What the app does for an Edit command while no text is being edited.
EditCommandProps(ctx) := {
	on_run : Handler(ctx),
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	title : EditTitle(ctx) ?? StandardTitle,
}

## Pure word codecs shared with `Ui.edit_command` and `tests/star/menus/`.
encode_edit_command : EditCommand -> Str
decode_edit_command : Str -> Try(EditCommand, [UnknownEditCommand(Str)])

## Answer `command` for the enclosing window: its menu item and key run `on_run`
## whenever the focused view does not handle the command itself. An active
## text field or text area always handles Edit commands first. It has no view;
## the most recently mounted answer for a command in that window wins.
edit_command : EditCommand, EditCommandProps(ctx) -> Elem(ctx)
```

```roc
Ui.vstack({}, [
	Ui.edit_command(Delete, { on_run: remove_selected, enabled: has_selection }),
	Ui.edit_command(Undo, { on_run: undo_last, enabled: can_undo, title: Titled(undo_title) }),
	todo_list,
])
```

On macOS, Edit items dispatch down the responder chain rather than through an in-window button (`Ui.copy_button` in `roc-native-windows`).

## Host work

`ui-edit-command` registers as a viewless `ElementKind` (`host/elements/EditCommandKind.swift`, `make` returns `nil`) with attributes `command`, `enabled`, and optional `title`, plus a `select` listener. `Host` tracks mounted `ui-edit-command` nodes per enclosing `WindowHost` in mount order (matching `documentKeys` in `host/window/Keys.swift`; mounting outside a window or with an unknown `command` stops with `fatal`).

`HostWindow` (`host/window/WindowHost.swift`) implements the seven `@MainActor` selectors (`undo:`, `redo:`, `cut:`, `copy:`, `paste:`, `delete:`, `selectAll:`) and `NSMenuItemValidation` (`validateMenuItem(_:)`), rather than `ContentView`:

- Responder chain order and `firstResponder === window`: standard Edit menu items have `target = nil`, so AppKit starts at `firstResponder` and walks up toward `HostWindow`. When no control is focused (`firstResponder === window`, e.g., at launch, after clicking empty space, or after removing a focused control), AppKit walks from `window` directly to `window.delegate` and `NSApp`, skipping `contentView` completely (which would leave Edit items greyed out if the actions lived on `ContentView`). Placing the seven selectors and `validateMenuItem(_:)` on `HostWindow` keeps Edit items enabled both when a non-text control has focus and when `firstResponder === window`, while a focused field editor or `NSTextView` still sits ahead of `HostWindow` and answers first (`invTextAnswersFirst`).
- Unified `paste:` and `validateMenuItem(_:)` with `files/10-paste-files.md`: `HostWindow` owns a single `paste(_:)` action and single `validateMenuItem(_:)` covering both `Ui.edit_command(Paste, ...)` and `Ui.paste_files(...)` (replacing any separate `ContentView` / `validateUserInterfaceItem(_:)` override in `files/10-paste-files.md`) with deterministic precedence once no text editor is focused:
  1. If the `WindowHost` has an attached sheet or alert, return `false` and restore the item's title to `"Paste"`.
  2. If the `WindowHost` has a mounted `ui-paste-files` node (permitted by `Grants.files` once `security/02` lands) and `NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])` is true, enable Edit > Paste (resetting any custom title to `"Paste"`) and deliver regular files via `PasteFilesKind` / `Host.deliverFiles(_:type: "paste", at:)` on `paste(_:)`.
  3. Otherwise, consult the newest mounted `ui-edit-command(Paste)` node on that `WindowHost`, applying its `enabled` flag and `StandardTitle`/`Titled` text and dispatching `select` on `paste(_:)`.
  4. Otherwise, return `false` and restore `"Paste"`.
- Per-window resolution and title reset: for `undo:`, `redo:`, `cut:`, `copy:`, `delete:`, `selectAll:` (and `paste:` in step 3 above), `HostWindow` asks its `WindowHost` for the newest mounted `ui-edit-command` matching that selector's `EditCommand`. `validateMenuItem(_:)` returns `false` if no answer is mounted, if `enabled == "false"`, or if the `WindowHost` has an attached sheet/alert (`invNoAnswerMeansGreyed`). When `StandardTitle` is active (no `title` attribute) or no answer is mounted, `validateMenuItem(_:)` restores the item's standard English title (`"Undo"`, `"Redo"`, `"Cut"`, `"Copy"`, `"Paste"`, `"Delete"`, `"Select All"`) so a custom title like `"Undo Remove To-Do"` never sticks across windows or state changes.
- Action-time re-check: because a main-actor `TurnQueue` turn can fire between validation and action execution, each selector re-checks that the winning `ui-edit-command` (or `ui-paste-files`) node is still mounted, enabled, and not blocked by a sheet before calling `Host.send` / `Host.deliverFiles` (`invNoEventWhileDisabled`).

No new symbols join `host/interfaces.json`.

## Modelling

Quint: `models/edit_commands.qnt` (`module edit_commands_rules` with `const` bounds and `module edit_commands`, replay only on `@MainActor`) models responder-chain dispatch against turns running between validation and action.

- State: mounted `ui-edit-command` nodes per window in mount order (`command`, `enabled`), `inText` flag, `hasSheet` flag, last validated state per command, and sent events.
- Actions (`step = any { nondet ... }` for `--mbt`, no `lastAction` var): `mountAnswer`, `forget`, `setAnswerAttr`, `beginEditing`, `endEditing`, `validateMenuItem`, `perform`, `press`, `retire`.
- Invariants (`allInvariants`): `invTextAnswersFirst`, `invNewestAnswers`, `invNoEventWhileDisabled`, `invNoAnswerMeansGreyed`, `invNothingAfterRetire`.
- Witnesses: `undoInATextFieldStaysInTheTextTest`, `newerAnswerShadowsThenRestoresTest`, `answerRemovedBetweenValidateAndPerformTest`, `pressReachesTheAnswerTest`.
- Host test: `host/tests/EditCommandsModelTests.swift` replays generated traces and all four witnesses by sending selectors up the responder chain of an unshown `HostWindow` across all three first-responder states (`firstResponder === window`, a non-text control, and a focused `NSTextView`), and verifies unified `paste:` / `validateMenuItem(_:)` precedence between a focused text editor, `ui-paste-files` (with and without file URLs on the pasteboard), and `ui-edit-command(Paste)`.

Also extends `models/key_dispatch.qnt`: an Edit item with a mounted answer runs the answer, for a person and for `press`. `invFirstEnabledItemRuns` keeps holding for every item, answered or not.

roc-star: extends `tests/star/menus/` and `examples/todos/tests/star/`:

- `tests/star/menus/correctness.roc` (`edit commands` target): verifies `decode_edit_command(encode_edit_command(c)) == Ok(c)` for all 7 commands, rejects unknown command strings with `Err`, and verifies `StandardTitle` emits no `title` while `Titled(sig)` emits the signal text.
- `examples/todos/tests/star/correctness.roc` (`history` target over `examples/todos/logic/Todos.roc`): for generated sequences of add, toggle, remove, undo, and redo, verifies undo/redo list restoration, unique IDs, Undo title naming the last mutation, and enabled parity with non-empty undo history.
- `examples/todos/tests/star/perf.roc`: removing one to-do and undoing it is `Logarithmic` over 1,000 to 64,000 to-dos, and with 1 to 1,000 edits in the history.

## Tests

- `(menu "Edit" "Delete")` and `(press "cmd+z")` (`host/driver/Spec.swift`) reach the key window's newest mounted `ui-edit-command` (failing cleanly if unanswered or disabled); `expect-menu-bar` reflects updated titles and `:enabled`.
- To-Do (`examples/todos`) specs remove a task, expect Edit > Undo titled `"Undo Remove To-Do"`, choose it, verify restoration, and redo via `(press "cmd+shift+z")`.
- `tests/apps/menus` exercises `Cut`, `Copy`, `Paste`, `Delete`, `SelectAll`, stacked shadowing answers, and `StandardTitle` restoration after a custom title.
- Manual PR check: verify Command-C, Command-Z, and Delete still act inside a focused text field while the window handles those `Ui.edit_command`s.
- `platform/UiWords.roc` and `platform/Ui.roc`: `##`-documented `expect`s for `encode_edit_command` / `decode_edit_command` (happy and negative) and `edit_command`.

## Documentation

- `docs/commands.adoc`: new section "Answer Undo and the other Edit commands" (how-to) quoting To-Do's `logic/Todos.roc`, `src/main.roc`, and specs.
- `docs/ui.adoc` (reference): "Menus" documents `edit_command`, responder chain order (`text` -> `HostWindow` newest app answer, including when `firstResponder === window`), unified `Paste` precedence with `Ui.paste_files`, greyed unanswered state, title reset, and pasteboard dependencies; "Builders"/"Props" add rows; `docs/search-config.tsv` adds `edit_command`, `EditCommand`, `EditCommandProps`, `EditTitle`.
- `docs/architecture-views.adoc`: "The vocabulary on the wire" and "Menus" (Mermaid flowchart of `HostWindow` responder-chain dispatch and unified `paste:` / `validateMenuItem(_:)` precedence with `Ui.paste_files`).
- `docs/specs.adoc`, "Steps": `menu` and `press` targeting answered Edit items.
- `docs/conventions.adoc` and `models/README.md`: add `edit_commands`.
- Release notes: "Add `Ui.edit_command`, so an app can answer Undo, Redo, Cut, Copy, Paste, Delete and Select All outside text."

## Examples

To-Do (`examples/todos`) keeps its undo and redo history in `logic/Todos.roc` as the edits that take each change back: put this task before that one, set its done mark, move it. An entry holds one task at most and never a copy of the list. Undo applies its entry to the `Engine.OrderedTable` and pushes the opposite one on the redo side, so it costs what the change cost and the list moves one row. The history keeps the last 1,000 edits. It and wires `Ui.edit_command(Undo, ...)` and `Ui.edit_command(Redo, ...)` with comments explaining why an entry is an edit and not the old list, and how the Undo title comes from it. `docs/examples.adoc` adds Command-Z and Shift-Command-Z to To-Do's row.

## Decisions

AppKit's responder order stays unchanged rather than overriding focused text fields. Standard Edit shortcuts inside focused text fields or text areas act on the text being typed; apps wanting list-wide actions while searching use explicit focus movement or distinct menu shortcuts. The seven Edit selectors (`undo:`, `redo:`, `cut:`, `copy:`, `paste:`, `delete:`, `selectAll:`) and `validateMenuItem(_:)` live on `HostWindow` instead of `ContentView` because AppKit skips `contentView` when `firstResponder === window`, which would otherwise grey out Edit items whenever no control has focus. `HostWindow` also unifies `paste(_:)` and `validateMenuItem(_:)` with `files/10-paste-files.md` under clear precedence (focused text editor > mounted `ui-paste-files` when the pasteboard holds file URLs > newest mounted `ui-edit-command(Paste)` > disabled) so both features share one responder-chain entry point without conflicting validation overrides.

## Performance

- **What can grow:** Mounted `ui-edit-command` nodes, windows, and the length of To-Do's list and of its undo history. Validating an Edit item must not depend on the app's data.
- **Record:** To-Do's undo specs, and a scenario in `bench/app` that removes and undoes one row in lists of 128, 1,024 and 16,000, after 1, 64 and 1,024 earlier edits.
- **Expected cost:** Opening a menu makes no turn. A choice is 1 turn. A change of `enabled` or `title` is one attribute command, and none when unchanged. Undo sends commands for the row restored. Views created, command bytes and allocations stay the same across the list sizes and the lengths of the history.
- **Look for:** A table copied because the history still holds it, the title built on every turn though it did not change, and the pasteboard read during validation beyond a type check.
- **Queries:** `turns`, `syncs` (`attr-apply`, `view-create`, `list-reload`), `allocations` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Ui.roc` and `platform/UiWords.roc` expose `EditCommand`, `EditTitle`, `EditCommandProps`, `edit_command`, and pure `encode_edit_command` / `decode_edit_command` with `##`-documented happy and negative `expect`s.
- [ ] `host/elements/EditCommandKind.swift` and `HostWindow` (`host/window/WindowHost.swift`) implement the seven Edit selectors and unified `validateMenuItem(_:)` (working when `firstResponder === window` as well as from non-text controls), unify `paste:` and `validateMenuItem(_:)` cleanly with `files/10-paste-files.md` under explicit precedence, resolve mounted per-window answers via `WindowHost`, reset standard item titles when `StandardTitle`/unanswered, re-check mounted/enabled/no-sheet state at action time, and preserve text-view priority.
- [ ] `models/edit_commands.qnt` and `models/key_dispatch.qnt` pass `quint test` and `quint run --mbt`; `host/tests/EditCommandsModelTests.swift` passes (including `firstResponder === window` and `ui-paste-files` vs `ui-edit-command(Paste)` precedence tests) under plain, ASan, and TSan builds.
- [ ] `tests/star/menus/correctness.roc`, `examples/todos/tests/star/{correctness,perf}.roc` (`Logarithmic` to 64,000 to-dos), the undo scenario of `bench/app` (`constant` in the list and in the history), To-Do specs, `tests/apps/menus` specs, and manual text-field verification pass.
- [ ] `docs/ui.adoc`, `docs/commands.adoc`, `docs/architecture-views.adoc`, `docs/specs.adoc`, `docs/conventions.adoc`, `docs/search-config.tsv`, and `models/README.md` are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Enabling menu items & `validateMenuItem:`: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/MenuList/Articles/EnablingMenuItems.html
- `NSMenuItemValidation`: https://developer.apple.com/documentation/appkit/nsmenuitemvalidation
- Undo in AppKit: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/UndoArchitecture/Articles/AppKitUndo.html
- Human Interface Guidelines, The menu bar: https://developer.apple.com/design/human-interface-guidelines/the-menu-bar
- `roc-native-windows`: `platform/Ui.roc` (`copy_button`), `docs/releases/0.5.0.adoc`.
