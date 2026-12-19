---
title: Let an app answer Undo, Copy and other Edit commands outside text
area: menus
kind: feature
size: M
depends_on: ["Give every app the standard App, File, Edit, View, Window and Help menus", "Declare an app's commands and menus with Ui.menu_bar", "Polish todos into a to-do list a person would keep", "Check host state machines with Quint models in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Ui.roc, host/Menus.swift, host/Hover.swift, host/Views.swift, host/Spec.swift, cli/Spec.roc, scripts/src/Spec.roc, models/edit_commands.qnt (new), models/key_dispatch.qnt, host/tests/EditCommandsModelTests.swift (new), tests/star/menus/, tests/apps/menus, examples/todos, docs/ui.adoc, docs/commands.adoc, docs/architecture-views.adoc, docs/specs.adoc, models/README.md]
---

An app says what Undo, Redo, Cut, Copy, Paste, Delete and Select All do when no text is being edited: Delete removes the selected row, Undo takes back the last move, Copy puts the selection on the pasteboard. The standard menu items and their keys run the app's handler, and text fields keep their own behaviour. Today the host has no Edit menu (`host/App.swift:130-139`). After "Give every app the standard App, File, Edit, View, Window and Help menus" its items reach only AppKit's text views, so with a list row selected Command-C and Edit > Delete are greyed out, and an app's one alternative is a second item with a different key.

## Proposed API

```roc
## A standard command of the Edit menu.
EditCommand : [Undo, Redo, Cut, Copy, Paste, Delete, SelectAll]

## The Edit item's title: the system's, or the app's own, such as
## "Undo Move".
EditTitle(ctx) : [StandardTitle, Titled(Signal(ctx, Str))]

## What the app does for an Edit command while no text is being edited.
EditCommandProps(ctx) := {
	on_run : Handler(ctx),
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	title : EditTitle(ctx) ?? StandardTitle,
}

## Answer `command` for the window: its menu item and key run `on_run`
## whenever the focused view does not answer the command itself. A text
## field or text area being edited always answers first. It has no view;
## the most recently mounted answer for a command wins.
edit_command : EditCommand, EditCommandProps(ctx) -> Elem(ctx)
```

```roc
Ui.vstack({}, [
	Ui.edit_command(Delete, { on_run: remove_selected, enabled: has_selection }),
	Ui.edit_command(Undo, { on_run: undo_last, enabled: can_undo, title: Titled(undo_title) }),
	todo_list,
])
```

roc-native-windows has nothing like this, because Windows has no shared Edit menu. Its nearest feature is `Ui.copy_button`, which claims Ctrl+Shift+C for one button a window (`platform/Ui.roc:1110-1121`, `docs/releases/0.5.0.adoc:262-266`). On macOS the Edit menu's items are sent down the responder chain, and this lets the app be the last responder in it.

## Host work

`ui-edit-command` has no view, like `ui-shortcut` (`host/Views.swift:262-265`), with the attributes `command`, `enabled` and `title` and a `select` listener. The host keeps the mounted ones in mount order, as it keeps document key handlers (`host/Host.swift:55-56`, `host/Host.swift:353`).

The window's content view (`ContentView`, `host/Hover.swift:19`) implements the seven actions: `undo:`, `redo:`, `cut:`, `copy:`, `paste:`, `delete:` and `selectAll:`. The standard items have no target, so AppKit starts at the first responder and walks up its superviews. A field editor or text view that is being edited answers first and the content view is never asked. Otherwise the walk reaches the content view, which is an ancestor of every view in the content and comes before the window, so the app's Undo is asked before the window's own undo manager.

Each action sends the `select` event of the newest `ui-edit-command` for that command, through `dispatch` (`host/Host.swift:187-203`), as one engine turn on the main thread. The content view adopts `NSMenuItemValidation`: `validateMenuItem(_:)` answers that element's `enabled` attribute, sets the item's title when the app gave one, and answers false for a command no element answers, so the item is greyed out as it is today. The key equivalents need no extra work, since AppKit validates and sends the same action for Command-C as for the menu item. An engine turn can run between a validation and the action, so each action checks again that its answer is mounted and enabled, and sends nothing when it is not.

A handler that copies or pastes needs the pasteboard, which is "Copy text, HTML, images and files to the pasteboard" and "Read the pasteboard and watch it for changes". Delete, Select All, Undo and Redo need nothing else.

No catalog change is expected: the actions are selectors and the classes are linked already.

## Modelling

Quint: `models/edit_commands.qnt` models who answers an Edit command, replay only: every transition is on the main thread. It depends on "Check host state machines with Quint models in the gate". AppKit validates an item at one moment and performs it at another, and an engine turn can run between the two.

- State: the mounted `ui-edit-command` nodes in mount order, each with its command and `enabled`; whether text is being edited; whether a sheet is attached; what the last validation answered for each command; and the events sent.
- Actions, named as the host's: `mountAnswer`, `forget`, `setAnswerAttr`, `beginEditing`, `endEditing`, `validateMenuItem`, `perform` (AppKit sends one of the seven actions), `press` (the spec step), and `retire`.
- Invariants. `invTextAnswersFirst`: while text is being edited the app's answer is never sent for any of the seven. `invNewestAnswers`: an event goes to the newest mounted answer for its command and to no other. `invNoEventWhileDisabled`: `perform` sends nothing when that answer is disabled or gone at the time it runs, whatever the last validation said. `invNoAnswerMeansGreyed`: a command with no mounted answer validates false outside text. `invNothingAfterRetire`.
- Witnesses: `undoInATextFieldStaysInTheTextTest`; `newerAnswerShadowsThenRestoresTest`; `answerRemovedBetweenValidateAndPerformTest`; `pressReachesTheAnswerTest`.
- Host test: `host/tests/EditCommandsModelTests.swift` replays the model's traces, restates each witness as a case of the same name, and runs a seeded walk, with a content view and a text view in a window that is never shown, sending each action up the responder chain from the first responder.

This issue also extends `models/key_dispatch.qnt`: a standard Edit item with a mounted answer counts as an app item for `press`, and `invPressSkipsSystemItems` holds for the rest.

roc-star: this issue extends the `menus` family and To-Do's suites, which "Polish todos into a to-do list a person would keep" starts over `logic/Todos.roc`.

- `tests/star/menus/correctness.roc` gains an `edit commands` target. Each of the seven `EditCommand` tags renders a distinct `command` word. `StandardTitle` renders no `title`, and `Titled(signal)` renders the signal's text for any text.
- Performance in the family: no workload. At most seven answers matter at a time, so there is no size to grow.
- `examples/todos/tests/star/correctness.roc` gains a `history` target once the undo history joins `logic/Todos.roc`. For any sequence of add, toggle, remove, undo and redo: undo after a change gives back exactly the list before it; redo after undo gives the list after it; ids stay unique; the Undo title names the last change; and Undo is enabled exactly when there is something to undo.
- `examples/todos/tests/star/perf.roc` gains a workload: a removal and its undo are `Linear` in the to-dos, over 64, 128, 256, 512, 1,024 and 2,048.

## Tests

`(menu "Edit" "Delete")` in a spec chooses the app's answer, since a driven run has no first responder (`host/App.swift:44-46`). It fails with a sentence when the app answers no such command, and when the answer is disabled. `(press "cmd+z")` reaches the answer the same way. `expect-menu-bar` shows an answered item's title and `:enabled`. A spec needs no pasteboard: Copy and Paste answers are the app's handlers, and what they do with the pasteboard is covered where the pasteboard is added.

`examples/todos` has specs that remove a to-do, expect Edit > Undo to read "Undo Remove To-Do", choose it, and expect the row back, then redo with `(press "cmd+shift+z")`.

The pull request lists a check by hand that Command-C, Command-Z and Delete in a text field still act on the text while the app answers those commands.

## Documentation

- `docs/commands.adoc`: a new section, "Answer Undo and the other Edit commands" (how-to), after "Give an app commands and menus". Its steps are to keep history as a value, answer Undo and Redo from it, title the item after the last change, and check it in a spec. Each quotes To-Do's `logic/Todos.roc`, its `src/main.roc` or its spec.
- `docs/ui.adoc` (reference): "Menus" gains the builder and its props, the order of answers (text being edited, then the app's newest answer, then the window), that an unanswered command is greyed out, that the app cannot take a command from text being typed, and that Copy and Paste handlers need the pasteboard effects. "Builders" and "Props" gain the rows.
- `docs/architecture-views.adoc` (explanation): "The vocabulary on the wire" gains the element, and "Menus" the responder order and the content view's part in it, with a Mermaid flowchart of who is asked: the text being edited, the content view's newest answer, the window.
- `docs/specs.adoc`, "Steps" (reference): `menu` and `press` reach an answered Edit command.
- `models/README.md`: the inventory gains `edit_commands`.
- Release notes: "Add `Ui.edit_command`, so an app can answer Undo, Redo, Cut, Copy, Paste, Delete and Select All outside text."

## Examples

To-Do (`examples/todos`) is the home: its Remove button throws a to-do away with no way back (`examples/todos/src/main.roc:171-172`), and a person expects Command-Z to return it. Edit > Undo reads "Undo Remove To-Do" or "Undo Add To-Do", and Redo follows. The history joins `logic/Todos.roc`, and its comments say why history is a value in the store, how the title is derived from it, and what to change to undo another kind of edit. Command-Z and Shift-Command-Z join its row of the manual's examples table (`docs/examples.adoc`), and the walkthrough is the manual's "Answer Undo and the other Edit commands"; its `README.md` gains nothing.

Cut, Copy, Paste, Delete and Select All have no honest use in To-Do, so `tests/apps/menus` covers them.

## Open questions

Should the app also be able to answer while a text field is focused, for example to make Command-A select every row from a search field? I recommend no. A Mac user expects the standard commands to act on the text they are typing, and AppKit's order gives that for free.

## References

- Enabling menu items, including the responder-chain search for an item with no target and setting titles in `validateMenuItem:`: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/MenuList/Articles/EnablingMenuItems.html
- `NSMenuItemValidation`: https://developer.apple.com/documentation/appkit/nsmenuitemvalidation
- Undo in AppKit, and the window's undo manager: https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/UndoArchitecture/Articles/AppKitUndo.html
- The menu bar, on Undo titles such as "Undo Typing": https://developer.apple.com/design/human-interface-guidelines/the-menu-bar
- roc-native-windows: `platform/Ui.roc:1110-1121`, `docs/releases/0.5.0.adoc:262-266`.
