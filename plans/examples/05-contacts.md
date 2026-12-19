---
title: Polish contacts into an address book
area: examples
kind: docs
size: M
depends_on: ["Set the bar for examples and check its layout rules in the gate", "Check pure Roc with roc-star correctness and performance suites", "Add Grants and refuse services an app did not declare", "Take roc-signals engine 0.10.0 and own the platform's services"]
needs_roc_signals_release: no
touches: [examples/contacts, docs/images/contacts.gif, docs/images/contacts.png, docs/lists.adoc, docs/examples.adoc, README.md, scripts/star.roc]
---

Contacts becomes an address book a person could keep: about 200 believable people, a card to read, and a way to add, edit, remove, import, and export them. Today `examples/contacts/src/main.roc` generates 10,000 rows from three word lists ("Ada A. Lovelace", `@example.com`), supports only search and select, and shows a blank list on zero matches. Large-scale list benchmarks already live in `bench/rows`.

## What changes

Work that needs no new UI builder beyond engine 0.10.0:

- Header and grants: `app [main, grants]` with `grants = Grants.use([Grants.workers])` (checked with `expect Grants.check(grants) == Ok({})`), because vCard import and export run as worker tasks (`Worker.task`). File pickers, drop zones, and save panels do not require `Grants.files` until "Put the file picker, drop zone and Save behind Grants.files" adds that grant.
- Sample directory (`assets/contacts.vcf`, ~200 fictional people with name, company, email, phone, city, and note): embedded at compile time via `import "../assets/contacts.vcf" as seed_vcard : List(U8)` for first launch (`Engine.boot_storage` empty); subsequent launches persist the user's book in local storage under key `"contacts"`.
- New Contact, Edit, and Delete in the card pane, with Cancel and Save buttons and Save on Return (`Ui.form`). Editing holds a draft apart from the committed book. Missing name is refused inline beside the field (`"Enter a name."`) without saving.
- vCard import and export in worker jobs:
  - Import via `Ui.file_button` or `Ui.drop_zone` passes the `File` to an `import_book` `Worker.Task(File, List(Contact), ImportError)` (`ImportError : [InvalidUtf8, EmptyFile, NoValidCards, FileTooLarge, Unreadable]`). Invalid UTF-8 (`Str.from_utf8`), empty/corrupt files, or oversized files (`> 256 MiB`) keep the existing book intact and show a one-sentence actionable banner (`"Could not import ..."`).
  - Export via `export_book` `Worker.Task(List(Contact), File, [TooLarge])` builds `contacts.vcf` with `Files.build!` and passes the `File` to `Files.save_file` (or `Engine.command(File.save(...))` before "Report a save's outcome with `Files.save_file`" lands).
- Search over `name`, `company`, and `city` with `"No contacts match “x”"` on empty matches and count line `"12 of 204"`.
- `logic/main.roc` (`package [Contact, VCard, Search, Book] {}`, zero `pf.` imports):
  - `logic/Contact.roc`: `Contact := { name : Str, company : Str, email : Str, phone : Str, city : Str, note : Str }`, `Draft`, `validate : Draft -> Try(Contact, [MissingName])`.
  - `logic/VCard.roc`: vCard 3.0 subset (`BEGIN:VCARD`..`END:VCARD`, `VERSION:3.0`, unfolded CRLF/LF continuation lines, `FN`, `ORG`, `EMAIL`, `TEL`, `ADR` city, `NOTE`, escaping `\\`, `\,`, `\;`, `\n`). `parse : List(U8) -> Try(List(Contact), [InvalidUtf8, EmptyInput, MalformedVCard({ line : U64, reason : Str })])` and `render : List(Contact) -> List(U8)`. Refuses invalid UTF-8 at the door with `InvalidUtf8`.
  - `logic/Search.roc`: `fold_ascii : Str -> Str`, `is_match : Contact, Str -> Bool`.
  - `logic/Book.roc`: `Book`, `add`, `replace`, `remove`, `sort_key` (family name then given name), `sorted : Book -> List({ id : U64, contact : Contact })`. Uses `Table(U64, Contact)` with monotonic `U64` IDs (`Engine.Rows.from_list` / `distinct` where row lists are rendered, never `by_position` on editable contacts).
- `assets/icon.png` (1024x1024 PNG), `macos.json` (naming the app `"Contacts"`), `README.md` (at most 40 lines), and `tests/fixtures/directory.vcf` (10,000 generated cards for scale tests and observatory walkthroughs).
- Top-level `##` doc comments in reading order explaining why `Ui.table_list` draws only visible rows, how the query narrows the table without rebuilding it, how the editor holds a draft apart from the book, and why import/export run in worker tasks.

Contacts is the app for a long list beside a detail, and it carries these features when they land:

| Feature | From |
|---|---|
| Name, Company, City, and Email columns, sorted from their headers, with letter headers | "Add columns and a header to lists", "Sort a list from its column headers", "Group a list's rows under section headers" |
| A selection the app owns, and several contacts deleted together | "Let the app own which list row is selected", "Select several rows of a list" |
| A sidebar of groups, a divider between list and card, New Contact in a sheet (`Ui.form_grid`), toolbar search, status bar | "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar" |
| A search field and a City combo box; Command-F to the search field | "Add Ui.secure_field, Ui.search_field and Ui.combo_box", "Let an app move keyboard focus to a control" |
| Export as CSV | "Name packages in the platform and document how an app uses one" |
| Ranked fuzzy search (`"jsm"` -> `"Jane Smith"`), Forms validation, masked phone, Undo | "Port the pure half of Forms: checks, masks, numbers, date ranges and undo", "Build Forms fields, masked input and wizards on AppKit controls" |
| A card opened in a window of its own, merged into tabs | "Open several windows over one store with Ui.windows", "Let an app's windows merge into tabs" |
| SQLite storage and worker queries over a persistent connection | "Query SQLite databases from a worker job with `Sqlite`", "Keep a SQLite database open between jobs" |
| Drag a card out as a vCard; edit tags in `Ui.token_field`; wrap tags on card | "Drag a file out of the app", "Add Ui.token_field to edit a list of tokens in an NSTokenField", "Add Ui.wrap and Ui.grid for content that flows onto new lines" |

Contacts does not take in-place renaming, hand-set row ordering (To-Do), printing (Harbourline), or a grid of cards. Local storage holds the book until SQLite lands; `logic/Book.roc` isolates persistence encoding so that transition stays contained.

## Host work

None.

## Modelling

Quint: none. No host state machine changes.

roc-star, over `logic/` (registered in `scripts/star.roc`):

- `examples/contacts/tests/star/correctness.roc`:
  - `VCard.parse` returns cards or an error for any byte slice and never crashes (including truncated cards, invalid UTF-8, unescaped control chars);
  - `VCard.parse(VCard.render(book))` round-trips contacts with commas, semicolons, backslashes, and newlines in `name` and `note`;
  - every contact matches `Search.is_match` for its own name in any ASCII case; extending a query with another character never adds a match;
  - `Book.sorted` is a permutation ordered by `sort_key`; adding then removing a contact restores the book.
- `examples/contacts/tests/star/perf.roc`: `VCard.parse` over 1 KiB to 1 MiB of cards (`max_growth: Linear`), `Search` filtering over 250 to 16,000 contacts (`Linear`), `Book.sorted` over 250 to 16,000 contacts (`NLogN`), with `expect` bounds.

## Tests

- `search-select` is re-recorded against the sample book.
- New specs: `add-edit-delete`, `required-name` (blank name refused with `"Enter a name."`), `no-match` (`"No contacts match “…”"`), `import` (imports 10,000-card `tests/fixtures/directory.vcf` with `(await-work)` and bounds on turns and created elements proving windowed virtualization), `import-bad` (corrupt/non-UTF-8 file shows failure sentence without altering the book), `export` (worker builds file and triggers save panel under `ROC_SAVE_DIR`), `saved`, and `keyboard`. At least one spec stays portable (`Spec.portable`).
- `demo.scm` follows the manual's how-to and records `docs/images/contacts.gif` (root `README.md` only) and `docs/images/contacts.png` via `(screenshot ...)` (`examples/contacts/README.md` and `docs/lists.adoc`).

## Documentation

- `examples/contacts/README.md`, new and at most 40 lines: what the app is for, `docs/images/contacts.png`, run/test commands, and link to `docs/lists.adoc`.
- `docs/lists.adoc`: new section `[#long-list-beside-detail]`, `"Show a long list beside a detail"` (how-to, `// spec: examples/contacts/tests/specs/search-select.scm`), walking through the table, query, selection, detail card, form validation, and vCard worker import/export. `docs/ui.adoc` ("Lists") links to it.
- Observatory how-tos in `docs/observatory.adoc` use `examples/contacts` with `tests/fixtures/directory.vcf` without modifying `examples/contacts/README.md`.
- `docs/examples.adoc` (reference): Contacts row with purpose, keys (`Return`, `Cmd-F`, `Cmd-N`), what its code teaches, and link to `docs/lists.adoc`.
- `README.md`: Contacts tile re-recorded (`docs/images/contacts.gif`) with caption `"an address book"`.
- Release notes: "Contacts is an address book with a 200-person sample book, editing, and worker-backed vCard import and export. Its 10,000 generated rows move to an import fixture."

## Examples

This is the example, Contacts (`examples/contacts`). Its code teaches a list of thousands of rows with a query, a selection and detail card, validation, and worker import/export.

## Decisions

- **Author original fictional sample people in `assets/contacts.vcf`**: Write ~200 fictional contacts with `@example.com` email addresses and fiction-reserved `555-01xx` phone numbers directly for this repository. Because all sample data is original repo content, `sbom/examples.json` needs no third-party entry.
- **Declare `Grants.workers` from the start**: Because vCard import and export run as `Worker.task` jobs, `grants` declares `Grants.use([Grants.workers])` so boot validation succeeds when `with_workers` is registered.

## Acceptance Criteria

- [ ] `examples/contacts/logic/{Contact,VCard,Search,Book}.roc` (zero `pf.` imports) implement vCard 3.0 UTF-8 parsing/rendering, field validation, ASCII case-folding search, and sorting, covered by `##`-documented `expect`s.
- [ ] `examples/contacts/src/main.roc` exports `grants = Grants.use([Grants.workers])`, seeds from `assets/contacts.vcf` when storage is empty, persists edits in local storage, isolates drafts, handles corrupt/empty/oversized imports without losing existing data, and includes `##` doc comments.
- [ ] `examples/contacts/{macos.json,README.md,assets/icon.png,assets/contacts.vcf,tests/fixtures/directory.vcf}` pass `Repo.example_problems` (README <= 40 lines, icon 1024x1024 PNG), and `contacts` is removed from `Repo.examples_below_bar` if ready.
- [ ] `examples/contacts/tests/star/correctness.roc` and `perf.roc` (`VCard.parse` `Linear`, `Search` `Linear`, `Book.sorted` `NLogN`) pass under `scripts/star.roc` and `macos.roc star`.
- [ ] Specs `search-select`, `add-edit-delete`, `required-name`, `no-match`, `import` (with virtualization work bounds), `import-bad`, `export`, `saved`, `keyboard`, and `demo` pass under `blueprint run check -- examples`, refreshing `docs/images/contacts.{gif,png}`.
- [ ] `docs/lists.adoc`, `docs/examples.adoc`, and `README.md` are updated and pass `blueprint run check -- manual`, `blueprint run docs`, and `blueprint run check`.

## References

- This repository: `examples/contacts/src/main.roc`, `bench/rows/src/main.roc`, `examples/starter/src/Export.roc`.
- RFC 2426 (vCard 3.0): https://www.rfc-editor.org/rfc/rfc2426
