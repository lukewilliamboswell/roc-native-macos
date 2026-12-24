---
title: Show the first rows of a list in time
area: files
kind: fix
size: S
depends_on: []
needs_roc_signals_release: no
touches: [examples/checksum/, host/elements/, host/window/, bench/app/]
---

The turn that first shows Checksum's list is a freeze: in a dev build it is well over the 10 ms a turn may take. It takes about as long with 4 files as with thousands, because only the rows in sight get views.

## Measure first

Record the first drop of 32 files in Checksum once in a build with `--opt=speed`. If the turn is within its target there, drop this plan.

## What is known

- The page puts the list in place of the empty page in this turn. Nobody has traced where the time goes.
- The number of files plays no part. The jobs hold the rows in a database, and the page gets those near the ones in sight.

## Work

1. Trace the turn with 32 files. Find what is laid out or measured more than once.
2. Fix it at its source, in the host or in roc-signals. If the cause is in roc-signals, the change is taken with a release.

## Performance

- **What can grow:** The rows in sight, and the views in each.
- **Record:** `files-32` and `files-sizes` of Checksum.
- **Expected cost:** One layout and one measurement of each view that comes into sight.
- **Look for:** A view measured again whose size did not change.
- **Queries:** `turns`, `syncs`, `allocations` and `growth`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The turn that first shows the list takes at most 10 ms in a build with `--opt=speed`.
- [ ] A capture shows no view measured again whose size did not change.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement it leaves out with why.
