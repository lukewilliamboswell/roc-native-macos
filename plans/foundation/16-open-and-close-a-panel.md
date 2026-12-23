---
title: Open and close a panel of 200 views within its target
area: foundation
kind: fix
size: L
depends_on: ["Give each new view a fixed, small cost"]
needs_roc_signals_release: no
touches: [host/app/, host/elements/, host/window/, host/tests/, bench/app/, examples/starter/tests/specs/, docs/architecture-views.adoc]
---

Opening Music's preset editor freezes the window, and closing it misses its time target. Once this lands, a panel of 200 views opens and closes within the [time target](../../docs/captures.adoc#time-targets) of a turn, and a bench keeps it there.

## Measure first

Before any design, record the starter spec `problem` and `churn` once in a build with `--opt=speed`. The numbers below come from before the host laid out its views without constraints, which took away much of the cost of layout and of closing. If both turns are within their target, take the limits that name this plan out of the specs and drop it. If one is a little over, the plan is small: fix the largest cost and stop.

## What it costs today

Choosing "Editor" in the starter creates 210 views in one turn. The captures of the specs `broken`, `problem`, `small-screen` and `delete-preset` all show the same shape:

| Part of the turn | Share | Work counted |
|---|---|---|
| Layout | 42% | 1 layout pass, 1 fitting size |
| Applying commands | 31% | 210 views created, 1,245 attributes applied |
| Engine and Roc | 17% | 18,420 allocations, 51,477 command bytes |
| Arranging views | 10% | 87 containers arranged |

Nothing is done twice as far as the counts show. The cost is in what each new view needs.

`problem` also closes that editor. The turn removes 190 views and takes less than twice the time target. Applying its commands is about two thirds of it, layout a quarter and the engine a tenth. A profile of repeated closing shows that applying is all removal of views:

| Part of removing the views | Share |
|---|---|
| Auto Layout takes the panel's constraints out of the window's solver | 60% |
| Text fields choose their style again, because they leave the window | 13% |
| Views mark themselves for drawing | 9% |
| Properties that depend on the window report a change | 8% |
| Everything else | 10% |

The cost of a view is the same in panels of 82, 144, 268 and 516 views. The host takes the panel's root out of the window first, which is about two thirds of the removal. It then takes each view out of its parent, outside the window, which is the other third.

The host has since begun to work out the layout of each page itself, without constraints. That took most of the layout share and the largest part of closing. In a profile of `churn`, whose rows each hold a checkbox, what is left of opening is AppKit's work for each new control: a checkbox measures its own image and title several times, for its size, its baselines and its layout.

## What other plans change

- "Give each new view a fixed, small cost" lowers the engine's share. It also stops sending defaults, so fewer attributes are applied.

Record the same specs again after it, and plan the rest from what is left.

## What to find out

The causes of a slow opening are not known yet. Answer these from captures and a profile, then write the design here.

Opening:

1. Which kinds of view and which attributes cost the most to create and apply?
2. How many of the 1,245 attributes set the value that the view already has?
3. Is a view given to its parent before its attributes are set, so that each attribute reaches the window?

Closing:

1. Must a view below the root leave its parent at all, once the root is out of the window and its nodes are dropped?

If the capture cannot answer one of them, add the count to the capture, where an app author can use it too.

## Tests

- A bench scenario in `bench/app` opens and closes a panel at 64, 256 and 1,024 views of mixed kinds, and declares linear growth for both steps. Extend `churn` or `sheet` if one of them already shows both.
- The four starter specs and `churn` lose their limits that name this plan, and `churn` runs at 48, 192 and 768 rows.
- Host tests show that closing a panel still releases its views, handlers, tracking areas and focus.

## Performance

- **What can grow:** the views in the panel, their attributes and the depth of its containers. The cost must not depend on the views mounted outside the panel, or on how often it was opened before.
- **Record:** the starter spec `problem`, which opens and closes the editor, and the bench scenario above at its three sizes.
- **Expected cost:** opening and closing are one turn and one layout pass each. Views created and removed equal the views of the panel. Attributes applied equal those that differ from the default. Allocations, command bytes and sizes asked grow no faster than the panel. The scenario declares each of these counts linear. Closing sends one command for the panel's root. No timer or tracking area of a closed panel is left.
- **Look for:** an attribute applied with the value the view already has, a removal that does work for each view where the root would do, and a container measured again for each child it gains.
- **Queries:** `findings` for the time of each turn, `syncs` for native work, `allocations` for the engine's share, and `compare` between two sizes.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] Opening and closing the starter's editor are both within the time target, and its four specs have no limit.
- [ ] The bench scenario opens and closes a panel at three sizes with linear growth.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
