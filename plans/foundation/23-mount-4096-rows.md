---
title: Mount 4,096 rows in proportion to their number
area: foundation
kind: test
size: S
depends_on: ["Give each new view a fixed, small cost"]
needs_roc_signals_release: no
touches: [bench/app/tests/specs/, host/elements/, host/window/LayoutBridge.swift]
---

A page that mounts 4,096 rows at once takes 16 times as long as one that mounts 256, and no longer. Today `breadth` in `bench/app` stops at 1,024 rows, because the engine's cost of a new view makes a larger mount a freeze before the layout can show what it costs.

## The change

- Run `breadth` at 256, 1,024 and 4,096 rows, with no limit for the mount.
- Record where the host's part of the mount goes. AppKit goes through everything inside a view that gets a parent, and up through the parents of each. The host fills the containers from the outermost in, so this should follow the number of rows. If the larger size shows otherwise, fix it at its source in this plan.

The rules for layout are not part of this. `LayoutRulesTests` already holds them at 256, 1,024 and 4,096 rows.

## Tests

- `breadth` mounts, changes one row and changes every row at the three sizes. Mounting and changing every row are `(expect-growth linear)`, and changing one row is `(expect-growth constant)`.
- The bench stays within the time a check may take. If the largest size does not, the cost of a view is still too high: fix that first.

## Performance

- **What can grow:** Rows mounted in one turn.
- **Record:** `breadth` at 256, 1,024 and 4,096 rows.
- **Expected cost:** One `view-create` and one `view-measure` for each control,
  one `arrange` for each container, and a `size-request` count for each row that
  is the same at every size. No `constraint-pass` for the page's own views.
- **Look for:** AppKit going through the views above or beside a new one, a
  container that is filled more than once, and a mount whose main thread time
  grows faster than its counts.
- **Queries:** `mounts`, `syncs`, `allocations`, and `compare` between two
  sizes.

The method is in [Show that it is
efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] `breadth` runs at 256, 1,024 and 4,096 rows without a limit.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull
  request names the largest costs that remain with their reasons, and the best
  improvement left out.
