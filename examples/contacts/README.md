# Contacts

Keep an address book, starting with 200 fictional contacts. Search by name,
company or city. Click Name, Company or City to sort the results, then
click again to reverse the order. Clicking Name groups the results by
family initial. The letter stays pinned while its row is in the table's
window. Search hides letters with no matches, and Shift-click skips
the headings.

Add and edit cards, drop a vCard to import it, or export the whole book
as vCard or CSV. A card's categories appear as tags. Editing a contact
keeps its categories in the book and in vCard exports. Double-click a row
or press Return to edit its card in a separate window. Opening the same
card again brings its draft forward.
Press Command-N for a new contact and Return to save the form. Command-F
selects the current search text. The table remembers the column widths
and order you set by dragging its headers. Shift-click selects a range,
Command-click adds or removes a contact, and Command-A in the table
selects every search result. The detail pane counts matching selected
contacts and lets you delete them together.

![Contacts showing Alma Ruiz in the preview](https://raw.githubusercontent.com/lukewilliamboswell/roc-native-macos/main/docs/images/contacts.png)

After installing the tool, run these commands in the project directory
containing `src/main.roc`. In the examples archive, that is
`examples/contacts`.

~~~sh
roc run macos run
roc run macos test
roc run macos star --check
~~~

[Show a long list beside a detail](https://lukewilliamboswell.github.io/roc-native-macos/lists.html#long-list-beside-detail)
walks through the list, editor and import worker.

[Open a window for each item](https://lukewilliamboswell.github.io/roc-native-macos/windows.html#open-a-window-for-each-item)
shows how the cards share one store.
