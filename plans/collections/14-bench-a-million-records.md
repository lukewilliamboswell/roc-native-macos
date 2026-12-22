---
title: Bench a paged list at a million records
area: collections
kind: test
size: S
depends_on: []
needs_roc_signals_release: no
touches: [bench/app]
---

A table of a million records opens as quickly as one of a thousand. An app gets this from a paged list, which keeps the records in a worker and asks for the rows in sight. `Ui.paged_list` is being built, and this change follows it.

Today `accessibility.scm` in `bench/app/tests/specs` mounts a million rows with `Ui.list`. The engine makes a key for every row on the main thread, one allocation a row, so the mount is a freeze. The spec accepts it with a limit, because it is the only check of a million rows.

`rows-sort.scm` sorts 200,000 rows on the main thread, three times. Each sort is a freeze, and each has a limit that names this plan. Sorting grows with the data, so it belongs in the worker that keeps the records.

## The change

* `bench/app` gains a `paged` scenario of 1,000, 31,000 and 1,000,000 records. Mounting, scrolling, filtering and Shift-selecting are `constant` on the page.
* The accessibility tree of a million records is checked there.
* The `paged` scenario sorts by each column at its three sizes. The worker sorts its records and answers with the rows in sight. The page sends one job and applies one answer, whatever the number of records.
* `accessibility.scm` and `rows-sort.scm` go, with their limits.

## Acceptance criteria

- [ ] Sorting a million records runs in the worker, and its turns on the page are `constant` and within their time target.
- [ ] No spec of the bench has a limit that names this plan.
