---
title: Polish contacts into an address book
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [examples/contacts, docs/images/contacts.gif, docs/lists.adoc, docs/examples.adoc, README.md, scripts/star.roc, sbom/examples.json]
---

Contacts becomes an address book a person could keep: about 200 believable people, a card to read, and a way to add, edit, remove, import and export them. Today it is 10,000 rows generated from three lists of names, so the list opens on "Ada A. Lovelace", "Alan A. Lovelace" and "Barbara A. Lovelace" with addresses at `example.com` (`examples/contacts/src/main.roc:145-176`). The user can search and select and nothing else. A search with no match shows an empty list with no words. The 10,000 rows are there for the list's sake, and `bench/rows` already measures a windowed list at 2,000 and 200,000 rows (`bench/rows/tests/specs/`).

## What changes

Work that needs no new platform feature:

- A sample address book of about 200 fictional people with a name, company, email, phone, city and a note, written for this repository and compiled in from a vCard file (`import "…" as … : Str`, `docs/files.adoc`, "Ship assets and an icon with an app"). It is the content of a first launch. After that the book is the user's, saved to local storage.
- New Contact, Edit and Delete, with the form in the card pane, Cancel and Save buttons, and Save on Return (`Ui.form`, as `examples/todos/src/main.roc:98-99` submits). A name is required and the form says so beside the field.
- Import of a vCard file through a file button or a drop on the window, and Export through a worker's file builder and the save panel, as the starter exports a preset (`examples/starter/src/Export.roc`).
- Search over name, company and city, with "No contacts match “x”" when it finds nothing. The count line reads "12 of 204".
- `logic/` holds `Contact`, `VCard` (reading and writing the subset of vCard 3.0 the app uses), `Search` (the folded text a query is matched against) and `Book` (add, replace, remove, sort key by family name).
- `assets/icon.png`, `macos.json`, a short `README.md`.
- Comments that explain, in reading order: why the list draws only the rows in sight and what that asks of a row, how the query narrows the table without rebuilding it, how the form holds a draft apart from the book, and why export runs in a job.
- `tests/fixtures/directory.vcf`, 10,000 generated cards. Importing it is how a spec, and the manual's pages on measuring an app, get a long list.

Contacts is the app for a long list beside a detail, and it carries these features when they land:

| Feature | From |
|---|---|
| Name, Company, City and Email columns, sorted from their headers, with letter headers | "Add columns and a header to lists", "Sort a list from its column headers", "Group a list's rows under section headers" |
| A selection the app owns, and several contacts deleted together | "Let the app own which list row is selected", "Select several rows of a list" |
| A sidebar of groups, and a divider between list and card | "Add a sidebar and an inspector to the window", "Add Ui.split for two panes with a divider the user drags" |
| New Contact in a sheet, laid out as a form grid | "Present a sheet on a window with Ui.sheet", "Align a form's labels and controls in columns with Ui.form_grid" |
| A toolbar with New Contact and the search field; a context menu on a row | "Add a window toolbar with Ui.toolbar", "Add a search field to the toolbar", "Add context menus and pull-down menu buttons" |
| The count in a status bar | "Add a status bar to a window's bottom edge" |
| A search field and a City combo box; Command-F to the search field | "Add Ui.secure_field, Ui.search_field and Ui.combo_box", "Let an app move keyboard focus to a control" |
| Export as CSV | "Name packages in the platform and document how an app uses one" |
| A search that ranks "jsm" to "Jane Smith"; the editor's checks, a masked phone number and Undo | "Port the pure half of Forms: checks, masks, numbers, date ranges and undo", "Build Forms fields, masked input and wizards on AppKit controls" |

| A card opened in a window of its own, and card windows merged into tabs | "Open several windows over one store with Ui.windows", "Let an app's windows merge into tabs" |
| The book kept in a SQLite database of the app's own, searched by a query in a job over a connection kept open | "Query SQLite databases from a worker job with `Sqlite`", "Keep a SQLite database open between jobs" |
| A card dragged to the Finder or Mail as a vCard | "Drag a file out of the app" |
| Tags edited in a token field | "Add Ui.token_field to edit a list of tokens in an NSTokenField" |
| Tags on a card, wrapping onto new lines | "Add Ui.wrap and Ui.grid for content that flows onto new lines" |

Its jobs are its own work. Import parses a vCard file in a job, with the `File` as the job's input, and export builds the file in a job (`Files.build!`). With SQLite every query is a job, and the open database is the handle that goes to a job and comes back ("Give a job's handles kinds, caps and a close when the job ends", "Send a process or connection between the page and a job").

It does not take in-place renaming or a hand-set order (To-Do has those), printing (Harbourline has it), or a grid of cards. The windows area's `examples/notes` and the network area's `examples/database-browser` are folded into this app: an address book opens a card in its own window, as Contacts on macOS does, and a book of thousands of people is what a database is for. The collections area's "Favourites grid of cards" is dropped.

The store changes once. Local storage holds the book until SQLite lands; `logic/Book.roc` is the only module that knows where the book is kept, so that change replaces one module's inside and the import path.

The window's shape changes once, in "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar". That issue waits on the six builders that set the shape and writes their use here in one change; each of the six covers itself in its fixture and adds nothing to this app. Leaf changes, such as a row's context menu or the City combo box, land with their own issue.

A use in the table above is written by whichever of its two issues lands second: this one where the feature exists by then, the feature's issue where this app does. The earlier of the two covers itself in its fixture, and both say so.

## Host work

None.

## Modelling

Quint: none. No host state machine changes.

roc-star, over `logic/`:

- `examples/contacts/tests/star/correctness.roc`: `VCard.parse` answers cards or an error for any bytes and never crashes; a book written with `VCard.render` parses back to the same contacts, for names holding commas, semicolons and line breaks; every contact matches a search for its own name in any letter case; adding a letter to a query never adds a match; `Book.sorted` is a permutation of the book ordered by its key; removing a contact that was added gives the book back.
- `examples/contacts/tests/star/perf.roc`: `VCard.parse` over 1 KiB to 1 MiB of cards, `max_growth: Linear`; a search over 250 to 16,000 contacts, `Linear`; `Book.sorted` over the same sizes, `NLogN`.

## Tests

`search-select` is re-recorded against the sample book. New specs: `add-edit-delete`, `required-name` (the form refuses a blank name and says why), `no-match`, `import` (the 10,000-card fixture, with the bounds on turns and created elements that prove the list still draws only the rows in sight), `export` (the worker's file and the save panel, simulated), `saved` and `keyboard`. `demo.scm` follows the manual's how-to.

## Documentation

- `examples/contacts/README.md`, new and short: what the app is for, its picture, the two commands that run it, a link to the how-to.
- `docs/lists.adoc`: a new section, "Show a long list beside a detail" (how-to), written against Contacts: the table and its query, the selection, the card, the form's checks, import and export. `docs/ui.adoc`, "Lists" stays the reference and links to it.
- The observatory's how-tos ("Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE" and those that follow it) go in that area's own chapter and use Contacts with `tests/fixtures/directory.vcf` as their subject. They add nothing to this README.
- `docs/examples.adoc` (reference): the app's row, with what it is for, its keys and a link to the how-to.
- `README.md`: the tile is re-recorded and its caption is "an address book".
- Release notes: "Contacts is an address book with a sample book, editing, and vCard import and export. Its 10,000 generated rows are now an import fixture."

## Examples

This is the example, Contacts (`examples/contacts`). Its code teaches a list of thousands of rows with a query, a selection and a detail, a form that checks what it is given, and a job that builds a file. The observatory drafts name `examples/contacts/README.adoc`; their walkthroughs belong in the manual, and the README is `README.md`.

## Open questions

- The sample people. I recommend names written for the repository, with addresses at `example.com` and numbers in a range reserved for fiction, so nothing in the book is a real person's. They are original content under the repository's licence, so `sbom/examples.json` needs no new entry; say so there.

## References

- `examples/contacts/src/main.roc`, `bench/rows/src/main.roc` (the list at scale), `examples/starter/src/Export.roc` (a worker building a file for the save panel).
- RFC 2426 (vCard 3.0): https://www.rfc-editor.org/rfc/rfc2426
