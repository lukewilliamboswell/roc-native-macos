---
title: Gather answers in proportion to their number
area: workers
kind: fix
size: S
depends_on: []
needs_roc_signals_release: yes
touches: [bench/app, platform/main.roc]
---

Asking a question of many jobs with `Engine.gather` costs the same for each job, however many there are. Today each answer does work for every job of the question, so the whole question grows with the square of their number.

`Core.gather` in roc-signals keeps a list of job states. For each answer, `resolve` writes the list and then `gathered_all` reads it from the start to see whether a job still works, collecting the outputs again as it goes. In `bench/app`, where 8, 32 and 128 jobs answer, the turns allocate 110,394, 519,026 and 4,400,706 bytes. A build with `--specialize=yes` grows in the same way, so this is not the compiler's copy of a written list.

## The change

* `Gathered` counts the jobs that still work. An answer lowers the count, and only the last one collects the outputs or the first failure.
* The state holds its list once, so a write updates it in place.
* `gather_by`, which shares `gathered_all_by`, changes in the same way.

The change is made in roc-signals, with a cost gate there, and taken with a release.

## Tests

`bench/app/tests/specs/jobs.scm` declares the step `(expect-growth linear)`. Remove its `growth` limit.

## Performance

- **What can grow:** the jobs of one question and the bytes of each answer. The cost of one answer must not depend on the number of jobs.
- **Record:** `bench/app`'s `jobs` scenario at 8, 32 and 128 jobs. The gate in roc-signals counts the engine's work for the same sizes.
- **Expected cost:** `allocations` and `allocated-bytes` of the whole question are `linear` in the jobs, which `expect-growth linear` judges. Each answer but the last writes one state and changes nothing on the page. The outputs are collected once.
- **Look for:** a copy of the list of states at each write because something still holds the old one, outputs copied for each answer, and a turn that runs every reader for an answer that changes nothing they show.
- **Queries:** `growth`, `workers`, `turns` and `allocations`. Once answers arrive in batches, check again that a turn with several answers does the work of the list once.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] The tests above pass, and the limits that name this plan are gone.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
