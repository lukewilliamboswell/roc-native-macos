# To-Do

Keep a short checklist beside your work. Add a task with Return or Command-N, check it off, and clear
completed tasks when you're ready. Drag a task to move it, or select it and choose Task > Move Up or Move
Down. The Delete key removes the selected task. Command-C copies its title and Command-X cuts it. Command-V
adds a task for each line of the copied text, so it brings back only the title of a task that you cut.
Command-Z takes back what you did and brings back the whole task, and Shift-Command-Z does it again, until you
quit. Click a task's title to rename it: Return saves and Escape cancels. A blank title changes nothing. Your
list is saved between launches, in a SQLite database. The Dock icon shows how many tasks are open.

The window looks like an index card. `src/Look.roc` says how, and how to give your own app a look.

Open a task's details to give it a date and a reminder. macOS asks once whether To-Do may
notify you, and then shows the reminder at its time, also when To-Do isn't running.
*Done* and *In an Hour* on the reminder change the task and leave you in the app that you are using.

![To-Do showing five tasks, two completed](https://raw.githubusercontent.com/lukewilliamboswell/roc-native-macos/main/docs/images/todos.png)

Follow [Get started](https://lukewilliamboswell.github.io/roc-native-macos/get-started.html#get-started)
to install Roc and the tool. Run these commands from `examples/todos`
in the extracted examples archive.

```sh
roc run macos run
roc run macos test
```

[Keep a list and save it between launches](https://lukewilliamboswell.github.io/roc-native-macos/lists.html#keep-a-list)
walks through the ordered table, the filter, the moves and the database.

[Show a count or progress on the Dock icon](https://lukewilliamboswell.github.io/roc-native-macos/desktop.html#show-a-count-or-progress-on-the-dock-icon)
uses the same count for the app's badge.

[Remind the person of something](https://lukewilliamboswell.github.io/roc-native-macos/desktop.html#remind-the-person)
shows how the reminders follow the tasks. A link such as `roc-todos://task/1` shows that task.
[Open files and links from Finder](https://lukewilliamboswell.github.io/roc-native-macos/desktop.html#open-files-and-links-from-finder)
explains how.

[Title and size the window](https://lukewilliamboswell.github.io/roc-native-macos/windows.html#title-and-size-the-window)
explains its title, task-count subtitle and minimum size.
