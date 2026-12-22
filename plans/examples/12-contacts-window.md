---
title: "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar"
area: examples
kind: feature
size: M
depends_on: ["Polish contacts into an address book", "Add a sidebar and an inspector to the window", "Add Ui.split for two panes with a divider the user drags", "Add a window toolbar with Ui.toolbar", "Add a search field to the toolbar", "Present a sheet on a window with Ui.sheet", "Add a status bar to a window's bottom edge"]
needs_roc_signals_release: no
touches: [examples/contacts, docs/lists.adoc, docs/images/contacts.gif, docs/images/contacts.png, README.md]
---

Contacts takes the shape of a Mac address book in one change: groups in a `Ui.panes` sidebar, the list and card in a `Ui.split` view, New Contact / Delete / `Ui.toolbar_search` in a `Ui.toolbar`, the New/Edit form in a `Ui.sheet`, and the `"12 of 204"` count in a `Ui.status_bar`. Six issues in three areas each add one of those builders; doing the root rewrite here once avoids six successive churns of `examples/contacts/src/main.roc`.

## What changes

This issue waits for all six builders and wires them together in `examples/contacts`:

- `src/main.roc` keeps `app [main, grants]` (`grants = Grants.use([Grants.workers])`) and composes `Ui.window({ status_bar: StatusBar(...), ... }, Ui.panes(...))` from five region modules so a reader meets one region at a time:
  - `src/Sidebar.roc`: `Ui.panes({ sidebar: Pane({ opening: Shown, min_width: 180, max_width: 320, on_change: ... }, ...), remember: Remember("contacts-panes") }, ...)` showing `All Contacts` plus one group per company with 3 or more contacts (`Ui.list` / `Ui.table_list` with `style: Automatic` source-list look).
  - `src/List.roc`: left pane of `Ui.split({ axis: SideBySide, opening_primary: 300, remember: Remember("contacts-split") }, { primary: list_pane, secondary: card_pane })` holding the `Ui.table_list` filtered by active group and toolbar search query.
  - `src/Card.roc`: right pane of `Ui.split` showing the selected contact card only (plus empty/no-match states).
  - `src/Editor.roc`: New Contact and Edit form presented inside `Ui.sheet({ presentation, on_cancel, label }, ...)` with Escape/Cancel (`role: Cancel`) and Save (`Ui.submit_button`).
  - `src/Toolbar.roc`: `Ui.toolbar({ style: Unified }, [Ui.toolbar_button(new_cmd, { key: "new" }), Ui.toolbar_button(delete_cmd, { key: "delete" }), Ui.toolbar_flexible_space(), Ui.toolbar_search(cells.search.signal(), { on_input: ... })])`. The inline search field above the list is removed; `Edit > Find…` (`Command-F`) focuses `toolbar_search` automatically (per "Add a search field to the toolbar").
- `logic/Book.roc` gains pure grouping (`Group := { id : GroupId, name : Str, count : U64 }`, `GroupId : [AllContacts, Company(Str)]`, `groups : List(Contact) -> List(Group)`, `is_in_group : Contact, GroupId -> Bool`): counts companies via `Dict` in O(N), keeps companies with `count >= 3` sorted alphabetically after `AllContacts`, and handles empty/whitespace company strings by leaving them in `AllContacts` only.
- Each module in `src/` opens with `##` doc comments naming the builder it demonstrates and linking to its manual how-to.
- Leaf features (columns/sorting, section headers, multiple selection, context menus, City combo box, tags, separate card windows, SQLite, Forms fields, drag-out) remain in their own issues.

## Host work

None.

## Modelling

Quint: none. The six builder issues own their models (`window_panes.qnt`, `split_panes.qnt`, `toolbar_items.qnt`, `window_ownership.qnt`, `window_frame.qnt`); this issue adds no host state.

roc-star, extending `examples/contacts/tests/star/`:

- `examples/contacts/tests/star/correctness.roc`: properties of `Book.groups` and `Book.is_in_group` checking that every contact belongs to `AllContacts`, each contact belongs to at most one `Company` group, every emitted `Company` group has `count >= 3`, and contacts with empty/whitespace `company` appear in no `Company` group.
- `examples/contacts/tests/star/perf.roc`: `Book.groups` over 250 to 16,000 contacts, `max_growth: NLogN` (using `Dict` counting + sorting), with `expect` bounds.

## Tests

- All existing Contacts specs (`search-select`, `add-edit-delete`, `required-name`, `no-match`, `import`, `import-bad`, `export`, `saved`) are re-recorded for the new toolbar/panes/sheet/status-bar dump layout.
- New specs:
  - `groups.scm`: selecting a company group in the sidebar narrows the list and updates the `(status-bar)` count;
  - `sheet.scm`: New Contact opens `Ui.sheet`, Escape cancels without saving, blank name is refused inside the sheet;
  - `divider.scm`: resizing the window widens the card pane while keeping the list pane's width;
  - `toolbar-search.scm`: typing into `toolbar_search` and pressing `Command-F` filters the list;
  - `keyboard.scm`: updated to traverse sidebar, list, toolbar search, and sheet. At least one spec stays portable (`Spec.portable`).
- `demo.scm` is re-recorded for `docs/images/contacts.gif` (root `README.md` only) and `docs/images/contacts.png` (`examples/contacts/README.md` and `docs/lists.adoc`).

## Documentation

- `docs/lists.adoc` (`"Show a long list beside a detail"`): revised for the sidebar, split, toolbar search, editor sheet, and status bar (`// spec:` and `include::` updated).
- `examples/contacts/README.md` stays <= 40 lines with no feature bloat.
- `README.md`: Contacts tile (`docs/images/contacts.gif`) re-recorded.
- Release notes: "Contacts now uses a sidebar of groups, a split list and card, a toolbar with search, an editor sheet, and a status bar."

## Examples

This is Contacts (`examples/contacts`). Splitting `src/` into `Sidebar.roc`, `List.roc`, `Card.roc`, `Editor.roc`, and `Toolbar.roc` teaches how an author composes a multi-region AppKit window cleanly in one pass.

## Decisions

- **Group only companies with 3 or more contacts**: Prevents sidebar clutter from dozens of single-contact companies while guaranteeing deterministic non-trivial groups in the 200-person sample book; contacts with empty/whitespace company names stay in `AllContacts`.
- **Keep all six root-layout builders in one coordinated Contacts refactor**: Rewriting `examples/contacts/src/` once after all six builders exist avoids five intermediate throwaway layouts and re-recording every Contacts spec six times.

## Performance

- **What can grow:** Contacts, companies in the sidebar and keys typed into the search. Selecting a contact or typing must not build views or copy data for the whole book.
- **Record:** `search-select`, `groups` and `toolbar-search` for ordinary use, and the Contacts list scenario in `bench/app` at 1,000, 10,000 and 100,000 contacts. The roc-star `Book.groups` workload keeps NLogN growth.
- **Expected cost:** A selection is 1 turn that updates the card and at most two rows. A search key or a group change sends commands for the rows in sight only. `groups` runs when contacts change and not on selection, search or resize. Sidebar, split and pane changes create no list views.
- **Look for:** `groups` or the filter recomputed on each selection, one pass over the book for each sidebar group, the status count made by building the filtered list again, and grouping or filtering left on the page.
- **Queries:** `turns`, `syncs` (`view-create`, `row-materialize`, `list-reload`), `allocations` and `workers`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `examples/contacts/src/` is split into `main.roc`, `Sidebar.roc`, `List.roc`, `Card.roc`, `Editor.roc`, and `Toolbar.roc` composing `Ui.window` (`status_bar`), `Ui.panes`, `Ui.split`, `Ui.toolbar`, `Ui.toolbar_search`, and `Ui.sheet`, each with `##` doc comments.
- [ ] `examples/contacts/logic/Book.roc` implements `GroupId`, `groups` (O(N) `Dict` count, `>= 3` threshold, sorted), and `is_in_group` with `##`-documented `expect`s.
- [ ] `examples/contacts/tests/star/correctness.roc` and `perf.roc` (`Book.groups` `max_growth: NLogN` over 250..16,000 contacts) pass under `scripts/star.roc` and `macos.roc star`.
- [ ] All existing and new specs (`groups`, `sheet`, `divider`, `toolbar-search`, `keyboard`, `demo`) pass under `blueprint run check -- examples` (at least one portable spec), refreshing `docs/images/contacts.{gif,png}`.
- [ ] `docs/lists.adoc` and `README.md` are updated and pass `blueprint run check -- manual`, `blueprint run docs`, and `blueprint run check`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `examples/contacts/src/main.roc`.
- Apple Human Interface Guidelines, "Sidebars" and "Toolbars": https://developer.apple.com/design/human-interface-guidelines/sidebars, https://developer.apple.com/design/human-interface-guidelines/toolbars
