---
title: Bench a paged list at a million records, a canvas and coalesced effects
area: collections
kind: test
size: S
depends_on: []
needs_roc_signals_release: no
touches: [bench/app, examples/contacts, docs/ui.adoc]
---

A table of a million records opens as quickly as one of a thousand. An app gets this from a paged list, which keeps the records in a worker and asks for the rows in sight. `Ui.paged_list` does this, and the `paged` scenario of `bench/app` checks that mounting, scrolling and choosing a range cost the page the same at a million rows. Its rows are made from their positions and not read from records.

Today `accessibility.scm` in `bench/app/tests/specs` mounts a million rows with `Ui.list`, and `far.scm` 200,000. Both mounts are a freeze, which a `mount` limit accepts. In a sample of the main thread at 200,000 rows, about four fifths of the Roc time is the app building its rows: a list, then `Table.from_list`, which hashes every key into a dictionary, with one allocation a row. The rest is the engine listing every key of the table and applying the query. The host's part does not grow with the rows.

Preparing the rows in a worker is not enough, because the page would still read them all and build the same table. The records have to stay in the worker.

## The change

* The `paged` scenario reads its rows from records in a worker, and gains a filter, which is `constant` on the page.
* The accessibility tree of a million records is checked there.
* The `paged` scenario also sorts by each column at its three sizes. The worker sorts its records and answers with the rows in sight. The page sends one job and applies one answer, whatever the number of records.
* `accessibility.scm` goes, and so does `far.scm`, whose place `far-paged.scm` takes. Their limits go.
* Contacts keeps its records in a worker and shows them with `Ui.paged_list`, so that authors have an example to follow.
* `docs/ui.adoc` says at `Ui.list` and `Ui.table_list` which to choose: a plain list for what a page can hold, up to some tens of thousands of rows, and a paged list for more, because a plain list needs a table of every row on the main thread.
* Three parts have no scenario yet. A `pan` scenario moves a canvas of 250, 1,000 and 4,000 marks by one step, which should be `constant`. A `canvas-hover` scenario moves the pointer over the same canvas, which should be `constant` too. A `coalesce` scenario posts 16, 64 and 256 effects of which only the last counts, and shows that the host runs only those it must.

## Performance

- **What can grow:** the records, the marks on a canvas and the effects waiting under one key. On the page, nothing may depend on the number of records, and a pan or a hover must not depend on the marks.
- **Record:** the scenarios this plan adds to `bench/app`: `paged` at 10,000, 100,000 and 1,000,000 records, `pan` and `canvas-hover` at 250, 1,000 and 4,000 marks, `coalesce` at 16, 64 and 256 effects. For ordinary use, Contacts' specs with its records in a worker.
- **Expected cost:** the page's `allocations`, `allocated-bytes`, `command-bytes` and `payload-bytes` are `constant` in `paged`, `pan` and `canvas-hover`, and `rows_created` stays within what is in sight. `coalesce` may be `linear` in the posts and `constant` in the jobs that run. The worker's own work on a query may grow with the records.
- **Look for:** answers with more rows than are in sight, a query for each scroll event instead of the last, the total counted again for each page of rows, and a second copy of the records on the page.
- **Queries:** `growth`, `workers`, `effects` and `turns`. The bench adds to a smoke run, so the million records are made once, in the worker, and kept for the steps that follow.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] The tests above pass, and the limits that name this plan are gone.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
