---
title: Check a whole folder in Checksum
area: files
kind: feature
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/Sqlite.roc, host/workers/SqliteDatabase.swift, host/workers/HostedSqlite.swift, host/tests/, tests/apps/sqlite, examples/checksum, docs/services.adoc, docs/connections.adoc, docs/files.adoc, docs/examples.adoc]
---

A person who downloaded a release wants to check all of it against the publisher's list, and to know which files are missing. Checksum takes only files that are chosen one by one. The host can already list a folder and digest a file in a job (`Files.pick_folder`, `File.sha256!`).

The page must not own the rows. A table on the page is copied whole for each batch of results (`generic-record-write` in `UPSTREAM_COMPILER_BUGS.md`), and comparing 100,000 names on the main thread is a freeze. So a worker keeps them in a database, and the page has the totals and the rows in sight.

## First: a temporary database

`Sqlite.open_temporary_db!({ name })` opens a database that the jobs of one run of the app share by its name.

- Several jobs have it open at once, as with `open_app_db!`. Its names are apart from those.
- Another running copy of the app never sees it.
- It stays while no job has it open, and goes when the app ends. What a crash leaves behind is removed at a later start, or by macOS.
- It is in `runs/<random name>` in the app's folder in Application Support. Each run holds a lock on its own folder, and a start removes those whose lock is free, off the main thread. macOS can empty the temporary folder of an app that is open for days.
- The disk can be full, and a commit need not wait for it.
- `Grants.sqlite` covers it.

## Then: Checksum

- A streaming job walks the folder, writes rows and digests the files. The page hears only new totals.
- A list or a pasted digest is written by a job. A pasted digest is a list of one. A verdict is a join.
- Files that the list names and the folder lacks are shown as missing and counted in the summary line, once the walk has ended. They are worked out for each answer and never stored.
- A round number goes up with Clear. Each job checks it in the transaction that writes, so that nothing lands after Clear.
- A result, its verdict and the totals change in one transaction.
- The list asks for the rows in sight with `Ui.paged_list`. The report is written from the database in pieces.
- A folder can have several checksum lists at its top. Say how many, and ask for one.
- Rows can't be selected, if the list still scrolls with the keyboard.
- A file in the list can be shown in Finder (`Workspace.show_in_finder`).
- The page, the jobs and the statements are files of their own, as in Contacts. The example gets no longer than it is.

## Performance

- **What can grow:** The files of a folder and the lines of a list.
- **Record:** A folder at three sizes in a Checksum spec.
- **Expected cost:** Each turn costs the same at every size, in allocated bytes and in time.
- **Look for:** Totals that are counted again over all rows, and pages of rows that are asked for again when none in sight changed.

## Tests

- Specs for a folder with missing files, links, unreadable entries and several lists. The repository can't hold links, so the step that fills a scratch folder has to make them.
- A job whose write is held while the person presses Clear.
- Two running copies of the app, and a start after a crash, for the temporary database.
