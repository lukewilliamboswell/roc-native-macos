---
title: Keep the book of Contacts in SQLite
area: network
kind: feature
size: M
depends_on: []
needs_roc_signals_release: no
touches: [examples/contacts, bench/app, docs/connections.adoc, docs/examples.adoc]
---

Contacts keeps its whole book on the page. Its import answers with the whole book, so the page takes all 10,000 contacts in one turn, which is a freeze. The spec `import` accepts it with a limit that names this plan.

The platform part is done: a `Sqlite.Db` can go in a job's answer and in the next request ([Keep a database between jobs](../../docs/services.adoc#sqlite-between-jobs)). What is left is the example that uses it.

## Examples

Contacts (`examples/contacts`) is the home, and this change moves its book into the app's own SQLite database. `logic/Book.roc` stays the one module that knows where the book is kept.

- The first job opens the database with `Sqlite.open_app_db!({ name: "book" })`, creates its table and its indexes when `PRAGMA user_version` says so, and answers with the `Db` and the first page. The page keeps the `Db` in a cell.
- A new search or sort fills the temporary table `shown` with the order of its rows, and answers with their number and the page in sight. Scrolling asks for another page of `shown` by place. The list is a paged list, so the page holds only the rows near those in sight.
- An edit is one upsert, `INSERT INTO people (id, …) VALUES (…) ON CONFLICT (id) DO UPDATE …`, and the page makes the id of a new person before it asks. So an edit that is written twice leaves what one write leaves. That matters because a job can be lost after its commit and before its answer. The page keeps an edit until its answer comes, and sends it again on the next connection. Delete is by id, and is harmless twice as well.
- An edit renews `shown` with one pass over the matches of the current question.
- An import runs in its own job on its own connection, in one transaction with `execute_each!`. The kept `Db` stays with the page, so searching and scrolling go on over the book as it was. Edits wait until the import ends, in order, because SQLite has one writer, and the window says so. Then `shown` is renewed once.

One job has the `Db` at a time. A key typed while a job runs changes only the wanted question, and that job's answer asks the newest one. So nothing is cancelled as a person types, and the connection and `shown` last for the session. Cancelling an import stops its job, which rolls back and closes only the import's connection.

What a reader learns from the new code: the shape of a task that takes a `Db` and answers with it, where the page keeps it, how the newest question follows the running one, why an edit can be sent twice, and what to do when a job comes back `Closed`. The comments say what to change for another table, and the one beside the search says that full-text search is the next step for a larger body of text and must be tried on the oldest macOS the app supports. The how-to includes this code in place of the fixture's.

`examples/contacts/tests/star/correctness.roc` gains three properties: a contact written as a row of cells and read back is the same contact, for names with quotes, NULs and line breaks; any edits, with some written twice and in the order made, leave the book that a plain fold of them gives; and in a search term's `LIKE` pattern `%`, `_` and the escape character match only themselves. `perf.roc` gains rows to contacts over 250 to 16,000 rows, `max_growth: Linear`. Its specs keep what they assert and run over a fresh database. New ones search during an import, edit during one and see the edit after it, open a damaged book (the window says so and offers a new one, and the damaged file is kept beside it), and edit with a full disk (the window says so, keeps the edit, and writes it when there is room).

The README's "What the app may do" names the database. A stopped slow query and a use after a send are specs of the fixture `tests/apps/sqlite`.

## Decisions

- The app keeps its connections itself, and the platform has no pool. A temporary table is only on the connection that made it, so a pool that gave a job any free connection would lose `shown`. And SQLite has one writer, so more connections do not write faster. A possible next step, and no part of this plan, is a small pool of read-only connections on the same handles. Its condition is a capture of Contacts or of a bench that shows reads which wait for each other on one connection.
- The host cannot know that wait. A `Db` that another job holds is not on the page, so the app does not ask the next job until the answer brings the `Db` back. The app's own state is the only place that says so. Contacts shows a waiting question in its state, and its spec asserts how many questions one answer releases. What the host can record is the wait for a busy file, which "Query SQLite databases from a worker job with `Sqlite`" does.

## Performance

- **What can grow:** people in the book, questions typed one after another, open databases (to 16) and rows answered with the `Db`. Moving a `Db` must cost the same whatever the database's size, and must open nothing.
- **Record:** Contacts' `search-select`, `import`, `add-edit-delete` and `saved` specs. `database-kept` in `bench/app` already shows that a question on a kept `Db` costs the same each time. Add a scenario that scrolls to the middle of 1,000, 10,000 and 100,000 rows.
- **Expected cost:** one open for the session, checked with `(expect-handles :database 1)`. Each question is one job and one answer turn, with one handle moved and allocations the same for the tenth as for the first. A scroll is one page of `database-step` at every size. No close or checkpoint on the main thread.
- **The cost that stays:** each edit renews `shown`, which is one pass over the matches of the current question, in the worker. It is linear in the matches, up to the whole book with no search. The page's part is the edit and the rows in sight at every size. The scenario records it as `database-step` for one edit at 1,000, 10,000 and 100,000 people.
- **Look for:** a job for each key while one is still running, `shown` filled again for a scroll, the answered `Db` kept beside the old cell value, and rows copied again to travel with the handle.
- **Queries:** `workers` and `effects` with their counts, `turns`, `syncs` and `allocations`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] Contacts keeps its book in SQLite, with one connection for the session and a paged list over `shown`. Its `import` spec has no limit.
- [ ] `search-select` types three searches and expects one open database throughout, with `(expect-handles :database 1)`.
- [ ] The how-to in `docs/connections.adoc` includes the code of Contacts in place of the fixture's.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
