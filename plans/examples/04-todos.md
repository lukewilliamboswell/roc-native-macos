---
title: Polish todos into a to-do list a person would keep
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Check pure Roc with roc-star correctness and performance suites", "Add Grants and refuse services an app did not declare", "Take roc-signals engine 0.10.0 and own the platform's services"]
needs_roc_signals_release: no
touches: [examples/todos, docs/images/todos.gif, docs/images/todos.png, docs/lists.adoc, docs/examples.adoc, README.md, scripts/star.roc]
---

Todos becomes the app a person would leave open beside their work: add a task, tick it, clear what is done, and find the list as they left it. Today `examples/todos/src/main.roc` has an empty state, a filter, Return to add, and local storage persistence (`todos` key). It lacks a way to clear done tasks, empty states per filter, a `logic/` package, `grants`, `macos.json`, an icon, and a README. Its `Todo` record uses `done : Bool`, its save codec cannot escape newlines inside a title, its decisions sit in the view module, and its window is titled "todos".

## What changes

Work that needs no new UI builder beyond engine 0.10.0:

- `examples/todos/src/main.roc`: export `app [main, grants]` with `grants = Grants.none` (checked with `expect Grants.check(grants) == Ok({})`), import `logic.Todos`, and use `Engine.storage_set(Local, { key: "todos", value: text })` (engine 0.10.0 service command).
- `logic/main.roc` (`package [Todos] {}`, zero `pf.` imports) and `logic/Todos.roc`:
  - `TodoState : [Open, Done]` and `Todo := { id : U64, title : Str, state : TodoState }` (no `Bool` in data).
  - `Filter : [All, Open, Done]` and `filter_name : Filter -> Str`, `filter_from_name : Str -> Try(Filter, [NotAFilter])`.
  - Pure operations: `add : List(Todo), { id : U64, title : Str } -> Try(List(Todo), [BlankTitle])` (rejects empty/whitespace-only titles), `toggle : List(Todo), U64 -> List(Todo)`, `remove : List(Todo), U64 -> List(Todo)`, `clear_done : List(Todo) -> List(Todo)` (keeps open tasks in order), `visible : List(Todo), Filter -> List(Todo)`, and `remaining : List(Todo) -> { open : U64, total : U64 }` (rendered as `"3 of 5 left"`).
  - Lossless line codec `encode : List(Todo) -> Str` and `decode : Str -> List(Todo)`: `+` or `-` prefix followed by backslash-escaped title (`\` -> `\\`, `\n` -> `\n`, `\r` -> `\r`) so titles with line breaks or backslashes round-trip cleanly. Unknown or corrupt lines in storage are skipped rather than crashing; trailing dangling backslash is preserved as literal `\`.
- `Engine.Rows` and duplicate-key handling: `start` assigns sequential `U64` keys via `Table.from_list` (crashing only on impossible duplicate sequential index); row rendering via `Engine.table_view` (or `Engine.Rows.from_list` if rendered from a list) guarantees unique keys.
- "Clear Completed" button, enabled only while at least one task is `Done`. Filter-specific empty states: `"Nothing left to do"` under `Open` and `"Nothing done yet"` under `Done` (replacing the blank panel when the table has rows but the active filter matches none).
- Each row's Remove button keeps its accessible name (`"Remove <title>"` or `"Remove"` with row context) for VoiceOver.
- `assets/icon.png` (1024x1024 PNG), `macos.json` (naming the app `"To-Do"`), and `README.md` (at most 40 lines, linking to `docs/lists.adoc` and showing `docs/images/todos.png`).
- Top-level `##` doc comments explaining what a store table is and why the list is one, how a row is built once per key, why the filter is derived and never stored, and where to add a field to a task.
- `keyboard.scm` spec: add two tasks, tick one, and clear completed tasks with keyboard navigation alone.

Todos is the app for a short list the user orders and edits, and it carries these features when they land:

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

It does not take a toolbar, a sidebar, several windows, notifications, or dates grouped by day (Contacts and Stopwatch carry those). Showing each task's creation timestamp in locale format goes to Releases.

The rows are reworked once by "Draw a hand-ordered table in a windowed list", which moves the list to `Engine.OrderedTable` and `Ui.ordered_list`. "Edit a list cell's text in place" and "Drag rows to reorder a list and to move them between lists" each add one handler to that row. Before 1.0, an older saved format is discarded cleanly on incompatible schema changes.

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does.

## Host work

None.

## Modelling

Quint: none. No host state machine changes.

roc-star, over `logic/Todos.roc` (registered in `scripts/star.roc`):

- `examples/todos/tests/star/correctness.roc`:
  - `decode` returns a list for any UTF-8 text and never crashes;
  - `decode(encode(list)) == list` for arbitrary titles including `\n`, `\r`, `\`, `+`, `-`, and empty titles in encoded form;
  - `clear_done` preserves exact order of `Open` tasks and drops all `Done` tasks;
  - `remaining` equals the count of `Open` tasks and total length;
  - `Open` and `Done` filters partition the list disjointly and sum to `All`;
  - `add` with a blank/whitespace title returns `Err(BlankTitle)` and leaves the list unchanged; `add` then `remove` of the new id restores the list.
  - When Undo lands later, the history joins `logic/` and adds a `Model` property verifying that any sequence of add, toggle, remove, undo, and redo leaves `undo` then `redo` as identity.
- `examples/todos/tests/star/perf.roc`: `encode`, `decode`, and `visible` over 250 to 8,000 tasks, each `max_growth: Linear` (with `expect` size bounds).

## Tests

- `add-toggle-filter` stays and is re-recorded for `"3 of 5 left"` and `"Clear Completed"`.
- New specs: `clear-completed`, `empty-filters` (checking both `"Nothing left to do"` and `"Nothing done yet"`), `saved` (write list, relaunch under simulated storage, read back including newline titles), and `keyboard`. At least one spec stays portable (`Spec.portable`).
- `demo.scm` follows the manual's how-to and captures `docs/images/todos.gif` (root `README.md` only) and `docs/images/todos.png` via `(screenshot ...)` (`examples/todos/README.md` and `docs/lists.adoc`).
- Unit `expect`s with `##` doc comments in `logic/Todos.roc` and `src/main.roc` (`roc test`).

## Documentation

- `examples/todos/README.md`, new and at most 40 lines: what the app is for, `docs/images/todos.png`, the commands to run and test it, and a link to `docs/lists.adoc`.
- `docs/lists.adoc`: new section `[#keep-a-list]`, `"Keep a list and save it between launches"` (how-to, `// spec: examples/todos/tests/specs/add-toggle-filter.scm`), including code from `examples/todos/src/main.roc` and `logic/Todos.roc` explaining the store table, form submission, derived filter, local storage under `"todos"`, and pure `logic/` boundary.
- `docs/examples.adoc` (reference): To-Do row with purpose, keys (`Return`, `Cmd-N`), what its code teaches, and link to `docs/lists.adoc`.
- `README.md`: hero image and To-Do tile re-recorded (`docs/images/todos.gif` / `docs/images/todos.png`).
- Release notes: "Todos has Clear Completed, filter empty states, a `logic/` package with lossless persistence, and a README."

## Examples

This is the example, To-Do (`examples/todos`). Its code teaches a list an app owns: a store table, a form, a derived filter, saving and loading, and the split between `src/` and `logic/`.

## Decisions

- **Escape newlines and backslashes in the local-storage line codec**: Escape `\`, `\n`, and `\r` rather than keeping raw single-line strings so multi-line or edited titles never split into phantom rows or corrupt storage on relaunch.
- **Store `state : [Open, Done]` instead of `done : Bool`**: Follow the Roc Style Guide so task state and filter matching use explicit closed tags everywhere.

## Acceptance Criteria

- [ ] `examples/todos/logic/Todos.roc` (zero `pf.` imports) implements `Todo`, `TodoState : [Open, Done]`, `Filter`, `add`, `toggle`, `remove`, `clear_done`, `visible`, `remaining`, and lossless escaping `encode`/`decode`, all covered by `##`-documented `expect`s.
- [ ] `examples/todos/src/main.roc` exports `grants = Grants.none`, uses `Engine.storage_set(Local, ...)`, renders `"Clear Completed"`, filter empty states, and `"N of M left"`, and has `##` doc comments on top-level definitions.
- [ ] `examples/todos/macos.json`, `assets/icon.png` (1024x1024 PNG), and `README.md` (<= 40 lines) pass `Repo.example_problems`, and `todos` is removed from `Repo.examples_below_bar` if ready.
- [ ] `examples/todos/tests/star/correctness.roc` and `perf.roc` (`max_growth: Linear` for `encode`, `decode`, `visible` over 250..8,000 tasks) pass under `scripts/star.roc` and `macos.roc star`.
- [ ] Specs `add-toggle-filter`, `clear-completed`, `empty-filters`, `saved`, `keyboard`, and `demo` pass under `blueprint run check -- examples` (at least one portable spec), with `docs/images/todos.gif` and `docs/images/todos.png` refreshed.
- [ ] `docs/lists.adoc`, `docs/examples.adoc`, and `README.md` are updated and pass `blueprint run check -- manual`, `blueprint run docs`, and `blueprint run check`.

## References

- Windows precedent (`roc-native-windows`): `tests/todos-fixture` (due dates, drag reorder, and undo specs).
- This repository: `examples/todos/src/main.roc`, `examples/todos/tests/specs/add-toggle-filter.scm`.
