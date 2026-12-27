# Contacts

Keep an address book, starting with 200 fictional contacts. Choose a company in the
sidebar, and search by name, company or city. Click a heading to sort, and again
to reverse the order. Name groups the people by family initial. Double-click a row
or press Return to edit its card in a window of its own, and choose, drop or paste a photo there. Drop a vCard on the list or
choose *Import…* in the File menu, which also exports the whole book as vCard or CSV, without photos.
Drag people from the list to the Finder or a message, and they arrive as one vCard.
*Export Selected…* makes the same file. Command-P prints the people in the list or the card in front.

Command-N makes a contact and Command-F goes to the search field. Shift-click
selects a range, Command-click adds or removes a person, and Command-A selects
everybody in the list. Delete asks before anybody goes. Merge All Windows in the Window menu makes the open cards
tabs of one window.

![Contacts showing Alma Ruiz in the preview](https://raw.githubusercontent.com/lukewilliamboswell/roc-native-macos/main/docs/images/contacts.png)

The app reads only the vCards that you give it and writes where you say
(`Grants.files`), and prints through macOS (`Grants.print`). The book is a SQLite database (`Grants.sqlite`), and worker jobs do all of its
reading and writing. The page holds only the rows near those in sight. When the
disk is full the window says so and keeps your edits until you try again. A quit
waits for edits that are being saved, and asks about those that failed and about
what is typed in an open card. A damaged book stays where it is, and the window offers a new one.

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
[Keep a database open between jobs](https://lukewilliamboswell.github.io/roc-native-macos/connections.html#keep-a-database-open)
shows how one open database answers every search.
[Open a window for each item](https://lukewilliamboswell.github.io/roc-native-macos/windows.html#open-a-window-for-each-item)
shows how the cards share one store.
