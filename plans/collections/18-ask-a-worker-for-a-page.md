---
title: Keep the page and the selection of a paged list in one platform helper
area: collections
kind: feature
size: M
depends_on: ["Count every click in a paged list, and start a range at a selected row"]
needs_roc_signals_release: no
touches: [platform, tests/apps/paged, bench/app, docs/lists.adoc, docs/services.adoc]
---

An author shows a million rows from a worker by naming two tasks: one that answers a question with a page, and one that applies a gesture to the selection. Everything between them and `Ui.paged_list` is the platform's.

Today `tests/apps/paged` does that by hand, and an author would have to copy it:

- A queue of gestures in the order the user made them, because a click on one row can follow a range that waits for its answer (`waiting`).
- A fold that shows each row as the waiting gestures leave it (`shown_on`).
- `Runs`, which joins neighbouring ids so that a long range is a short answer.
- The refusal of a range when the data has changed, and the page to keep when a job fails.

## Questions to settle first

1. What is left of the queue and `Runs` once the worker applies the gestures. This plan follows that one for this reason.
2. Whether the helper is a platform module, or a package shared with roc-native-windows. Read how Windows pages its collections first.

## Tests

`tests/apps/paged` moves to the helper and keeps its specs unchanged, `paged-order` first: it answers a range late and clicks in between. The helper's queue has roc-star tests with random gestures and late, failed and refused answers.

## Performance

- **What can grow:** Rows in the data, rows selected and gestures that wait.
- **Record:** The specs of `tests/apps/paged` and `paged` in `bench/app`.
- **Expected cost:** No more turns, jobs or allocations than the code it replaces, at each size.
- **Look for:** A job for a gesture that needs none, and a selection sent whole with each question.
- **Queries:** `turns`, `allocations` and `jobs`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `tests/apps/paged` has no queue, fold or runs of its own, and its specs pass unchanged.
- [ ] "Keep the rows in a worker" in the manual needs only the two tasks and the list.
- [ ] `paged` in `bench/app` also filters and sorts its records in a worker, at its three sizes, and both steps are `constant` on the page.
- [ ] `docs/ui.adoc` says at `Ui.list` and `Ui.table_list` when to choose a paged list instead.
- [ ] Its captures show that it is efficient, as "Performance" asks.
