---
title: "Give Contacts its window: a sidebar, a toolbar, a sheet and a status bar"
area: examples
kind: feature
size: M
depends_on: ["Polish contacts into an address book", "Add a sidebar and an inspector to the window", "Add Ui.split for two panes with a divider the user drags", "Add a window toolbar with Ui.toolbar", "Add a search field to the toolbar", "Present a sheet on a window with Ui.sheet", "Add a status bar to a window's bottom edge"]
needs_roc_signals_release: no
touches: [examples/contacts, docs/images/contacts.gif, README.md]
---

Contacts takes the shape of a Mac address book in one change: groups in a sidebar, the list and the card in panes with a divider, New Contact and the search field in the toolbar, the editor in a sheet, and the count in a status bar. Six issues in three areas each add one of those builders, and each named Contacts as its example. Done one at a time, the app's root view would be rewritten six times, and five of those versions would be a window no address book has. After "Polish contacts into an address book" the window is a search field over a list beside a card pane, in stacks (`examples/contacts/src/main.roc` today builds it at `:29-112`).

## What changes

This issue waits for the six builders and writes their use in Contacts. Each of the six issues covers its builder in its fixture (`tests/apps/builders`, `tests/apps/windows` or `tests/apps/menus`), writes its how-to in the manual, and adds nothing to this app.

- The root becomes a window with a sidebar of groups (All Contacts, and one group for each company with three or more people), a split of list and card, and a status bar reading "12 of 204".
- The toolbar holds New Contact, Delete and the search field. The search box above the list goes. Command-F focuses the toolbar's field once "Let an app move keyboard focus to a control" has landed.
- New Contact and Edit open the form in a sheet. Cancel is Escape and Save is the default button. The card pane shows a card only.
- `src/` is split by region so a reader meets one at a time: `Sidebar.roc`, `List.roc`, `Card.roc`, `Editor.roc`, `Toolbar.roc`, with `main.roc` composing them. Each module opens by saying which builder it shows and where its how-to is.
- Nothing in `logic/` changes but one function, the groups a book has.

What lands with its own issue, before or after this one, because it changes a leaf and not the shape: columns and sorting, sections, selection, the context menu, the City combo box, tags, a card in its own window, SQLite, Forms, drag out.

## Host work

None.

## Modelling

Quint: none. The six builders' issues own their models; this issue adds no host state.

roc-star: `examples/contacts/tests/star/correctness.roc` gains the properties of groups: every contact is in All Contacts, a contact is in at most one company group, and a group has three or more members. `perf.roc` gains grouping over 250 to 16,000 contacts, `max_growth: NLogN`.

## Tests

Every spec of Contacts is re-recorded, since every dump changes. New specs: `groups` (choosing a group narrows the list and the status bar's count), `sheet` (New Contact opens the sheet, Escape closes it, a blank name is refused in it), `divider` (the list keeps its width when the window grows), and `toolbar-search`. `keyboard` now reaches the sidebar, the list and the sheet. The demo is re-recorded.

## Documentation

- The how-to written against Contacts, "Show a long list beside a detail", is revised for the new window. No README changes.
- `README.md` at the root: the Contacts tile is re-recorded.
- Release notes: "Contacts has a sidebar of groups, a toolbar with search, an editor sheet and a status bar."

## Examples

This is Contacts (`examples/contacts`). The change teaches how a window's regions are composed, one module a region. It is the only issue that rewrites the app's root view after the polish issue.

## References

- `examples/contacts/src/main.roc`.
- Apple, Human Interface Guidelines, "Sidebars" and "Toolbars": https://developer.apple.com/design/human-interface-guidelines/sidebars, https://developer.apple.com/design/human-interface-guidelines/toolbars
