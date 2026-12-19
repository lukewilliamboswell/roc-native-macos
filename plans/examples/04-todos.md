---
title: Polish todos into a to-do list a person would keep
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [examples/todos, docs/images/todos.gif, docs/images/todos.png, docs/lists.adoc, docs/examples.adoc, README.md, scripts/star.roc]
---

Todos becomes the app a person would leave open beside their work: add a task, tick it, clear what is done, and find the list as they left it. It is the nearest to finished of today's examples: it has an empty state, a filter, Return to add and a saved list (`examples/todos/src/main.roc:97-156`). What it lacks is a way to clear done tasks, a state for a filter that shows nothing, a `logic/` package, an icon and a README. Its to-do is `{ title : Str, done : Bool }` (`:14`), its save format and decisions sit in the view's module (`:43-62`, `:205-233`), and the window is titled "todos".

## What changes

Work that needs no new platform feature:

- `logic/Todos.roc` holds the list and its decisions: `Todo : { title : Str, state : [Open, Done] }`, `add`, `toggle`, `remove`, `clear_done`, `visible` for a filter, `remaining`, and the saved form with `encode` and `decode`. The saved form escapes a line break in a title, which today's one-line-per-task format cannot hold (`:43-47`). `src/main.roc` keeps the view, the store and the two sites.
- "Clear Completed", enabled while a task is done. An empty state for each filter: "Nothing left to do" under Open and "Nothing done yet" under Done, where today the box is blank unless the whole table is empty (`:119-121`).
- The count reads "3 of 5 left". Each row's Remove button keeps its name for VoiceOver.
- `assets/icon.png`, `macos.json` naming it "To-Do", and a short `README.md`.
- Comments that carry a reader through `src/main.roc` top to bottom: what a store table is and why the list is one, how a row is built once for each key, why the filter is derived and never stored, and what to change to add a field to a task.
- A `keyboard` spec: add two tasks, tick one and clear it, with keys alone as far as today's steps allow.

Todos is the app for a short list the user orders and edits, and it carries these features when they land. Each adds one thing a task app has:

| Feature | From |
|---|---|
| Tasks kept in the order the user sets, renamed where they stand, dragged to reorder | "Draw a hand-ordered table in a windowed list", "Edit a list cell's text in place", "Drag rows to reorder a list and to move them between lists" |
| A due date on a task, overdue in red | "Add Ui.date_picker and Ui.time_picker with roc-time's dates and times" |
| A details popover on a task; tooltips on the icon buttons | "Add Ui.popover to show content in an NSPopover beside an element", "Add Ui.tooltip, Ui.link and a help button" |
| "Mark all as done" with a mixed state; the filter matched as a tag | "Add Ui.toggle_switch, Ui.radio_group and a mixed state for checkboxes", "Identify a choice by key, and hand slider and choice handlers typed values" |
| File > New To-Do, and Undo and Redo of adding and removing | "Declare an app's commands and menus with Ui.menu_bar", "Let an app answer Undo, Copy and other Edit commands outside text" |
| The count as the window's subtitle, the frame remembered, the count on the Dock icon | "Add Ui.window to set a window's title, size limits and starting placement", "Remember a window's frame between launches", "Show a badge and progress on the Dock tile" |
| A link to a task that opens the app on it | "Declare URL schemes and document types in `macos.json`", "Deliver the URLs and files macOS asks an app to open" |
| The first recorded accessible tree; focus kept after a removal; the caret back in the field after adding | "Read the accessibility tree in a spec with expect-accessible", "Keep Tab order in step with the tree and keep focus when a control goes", "Let an app move keyboard focus to a control" |

It does not take a toolbar, a sidebar, several windows, notifications or dates grouped by day. Contacts and Stopwatch carry those. The workers area's proposal to show each task's "added" time in the user's format goes to Releases, which has dates to show.

The rows are reworked once, and "Draw a hand-ordered table in a windowed list" owns that change: it moves the list to the ordered table the engine upgrade brings ("Take roc-signals engine 0.10.0 and own the platform's services") and rewrites the row. "Edit a list cell's text in place" and "Drag rows to reorder a list and to move them between lists" then each add one handler to that row. If either lands first it covers itself in `tests/apps/builders`, and the rework carries its use into To-Do. A due date names roc-time in the app's header, at the release the platform names. The saved form gains a field each time a task gains one; before 1.0 an older saved list is dropped.

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does. The earlier of the two covers itself in its fixture, and both say so.

## Host work

None.

## Modelling

Quint: none. No host state machine changes.

roc-star, over `logic/Todos.roc`:

- `examples/todos/tests/star/correctness.roc`: `decode` answers a list for any text and never crashes; `decode(encode(list))` is the list, for titles that hold line breaks, signs and empty text; `clear_done` keeps the open tasks in their order and nothing else; `remaining` is the number of open tasks; the Open and Done filters split the list with no task in both; `add` then `remove` of the new key gives the list back; a blank title adds nothing.
- `examples/todos/tests/star/perf.roc`: `encode`, `decode` and `visible` over 250 to 8,000 tasks, each `max_growth: Linear`.

When Undo lands, the history joins the package and the suite gains a model: any run of add, toggle, remove, undo and redo leaves undo followed by redo as the identity.

## Tests

`add-toggle-filter` stays and is re-recorded. New specs: `clear-completed`, `empty-filters`, `saved` (a list written, the app relaunched, the list read back; storage is simulated), and `keyboard`. `demo.scm` follows the manual's how-to.

## Documentation

- `examples/todos/README.md`, new and short: what the app is for, its picture, the two commands that run it, a link to the how-to.
- `docs/lists.adoc`: a new section, "Keep a list and save it between launches" (how-to), written against To-Do: the store and its rows, the form, the derived filter, local storage under the key `todos`, and where a decision moves into `logic/`. Each step names the spec that exercises it.
- `docs/examples.adoc` (reference): the app's row, with what it is for, its keys and a link to the how-to.
- `README.md`: the hero picture and the tile are re-recorded.
- Release notes: "Todos has Clear Completed, a logic package and a README."

## Examples

This is the example, To-Do (`examples/todos`). Its code teaches a list an app owns: a store table, a form, a derived filter, saving and loading, and the split between `src/` and `logic/`. Each feature in the table adds commented code where the app uses it and a step to the how-to; none adds to the README.

## References

- roc-native-windows: `tests/todos-fixture` (the Windows todos, now a fixture, with due dates, drag reorder and undo specs).
- This repository: `examples/todos/src/main.roc`, `examples/todos/tests/specs/add-toggle-filter.scm`.
