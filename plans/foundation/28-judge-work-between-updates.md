---
title: Judge the work a window does between updates
area: foundation
kind: fix
size: M
depends_on: []
needs_roc_signals_release: no
touches: [host/core/Work.swift, host/core/IdleStretch.swift, host/app/Host.swift, host/window, host/observe, host/tests, observatory/queries, cli/Spec.roc, tests/tool/observe_queries.py, scripts/src/CaptureFixtures.roc, bench/app, docs/captures.adoc, docs/checking.adoc, docs/extending.adoc]
---

A control that never settles is reported even when nobody touches the window, and a long scroll is never charged to the click that follows it.

Today the sentry judges only updates. `idle_work` records AppKit's constraint passes and size requests between updates and a few counts of the host, and nothing judges them. `findings` reports a loop only by its time, when its passes take more than 16 ms each. All other work between updates, such as the rows that a scroll builds, is charged to the next update. Those rows also count as nodes that the next update changed. So the click after a scroll is judged with work that isn't its own, and with an allowance that isn't either.

## The change

1. A stretch is what one window does from the end of a turn or update to the start of the next. `idle_work` records every counter for it. The rows that were built in it stay with it, and the next update starts with none of them. A turn that defers its layout still leaves its own writes and work to the next update.
2. A pass is one turn of the run loop in which AppKit laid out views of the window. The stretch records the number of passes and the most of each judged counter in one pass.
3. A pass moves nothing if every view has the frame it had after the last pass, or after the one before it.
4. `row-node` counts the nodes of list rows and tiles whose views are built or released. The nodes themselves are made once in the life of a row, but a tile that scrolls out and back gets new views, so the count is taken at the views. In a pass, each counts as a changed node. In an update nothing changes: a row's nodes count as changed once.
5. A pass shows the same rows if AppKit asks a list, an outline or a grid for a row that it asked for in one of the two passes before. This is not taken from `row-node`. A list keeps the views of a row for as long as it has the row, and a grid keeps those of a tile that comes back at once, so one that reloads in every pass builds nothing. A row is its node. An update that replaces the node makes another row. An update that changes the window can reload its rows, and is judged for that by its own counts. So the rows that were asked for are forgotten then, and what is asked for inside an update counts for no pass.

The sentry reports a stretch when:

- **Settling** (`no-progress`): more than 64 passes in a row moved nothing.
- **The same rows** (`same-rows`): more than 64 passes showed the same rows, with at most one other pass and less than 0.25 seconds between one and the next.
- **Too fast** (`ahead-of-display`): its passes ran more than one second's worth ahead of four times the display's refresh rate.
- **One pass** (`one-pass`): a counter is over what an update gets with the same views and with the pass's row nodes as its changed nodes. That is every counter an update is judged on, so the views and attributes that a scroll makes stay judged.
- **Rows** (`one-pass`): the row nodes of one pass are over the allowance for the views the window holds.

The number of passes never raises an allowance, because a loop makes the passes itself. A finding names the row of `idle_work`.

The first three count over the passes of the window, not of the stretch. A turn ends the stretch of every window, also of those it doesn't touch, and a page that ticks would otherwise hide a loop. An update that changed the window starts `no-progress` again, because the passes after it can be its result. It does not start `same-rows` again. A loop only loses the pass after the update, and the rule allows that, so an update every second can't hide a list that reloads. How far a loop ran ahead is cut to the limit when a stretch begins, so that a loop that is over isn't charged to a later scroll.

The first report of a stretch ends it and writes its rows. A person kills an app that loops, and the recording must have what the sentry said. The rest of the loop is one stretch more, and the sentry prints nothing for it.

### Rows that are shown again

A list that reloads in each layout can't be caught by an allowance. It asks for less than a fast scroll makes, and a short list stays under every fixed minimum. What sets it apart is that it does so in each pass. AppKit asks for a row once as it comes into view, and a scroll that turns back asks for the rows that just left in a pass or two.

The rule was tried on passes written by hand, 600 or 1,200 for each case and 60 a second unless the case says otherwise:

| Case | Longest run | Reported |
|---|---|---|
| 40 rows, 3 or 1, that reload in each pass | 599 | yes |
| 3 rows that reload in each pass, with a turn after every six | 599 | yes |
| 3 rows that reload in each pass, at 120 Hz | 599 | yes |
| 3 rows that reload in every second pass | 299 | yes |
| 20 rows that scroll and reload | 599 | yes |
| 3 rows that reload in every third pass | 0 | no, it escapes |
| A fast scroll to one side | 0 | no |
| A fast scroll back and forth, once in 40, 12, 8, 6, 5, 4 or 3 passes | 1 or less | no |
| The same, turned in each pass | 1,198 | yes, but that is 60 turns a second |
| Pages turned back and forth, one in 0.26 seconds or more | 1 | no |
| The same, one in 0.2 seconds | 598 | yes, after more than 64 of them without a break |

These passes show what the rule does with what AppKit asks for. Which rows AppKit asks for again near an edge only a real list can show, so the tests drive one.

### How far ahead of the display

Each pass adds one to a level. The level falls with time, by four times the refresh rate each second, and never below zero. So a quiet minute gives a later loop no credit. The rate is that of the fastest display attached, because a window can move between displays.

The factor of four is needed because not all healthy work follows the display. AppKit lays out a window each time its size is set, and a resize can set more sizes than the display shows. The manual gives this reason with the limit.

### Where the limits come from

The limits come from the largest healthy cases in the captures, and `docs/checking.adoc` says how each was chosen.

### What a recording holds

The schema number goes to 15, and the tool reads no other.

| Table | Change |
|---|---|
| `idle_work` | One row for each counter of a stretch. New: `start_ns`, `views` (the most that the window held) and `most_in_pass`, which is empty for a counter that no limit judges. New names in `op`: `idle-pass` and `row-node`. |
| `findings` | `sync_id` can be empty, and `idle_id` names the row of `idle_work`. Each finding has exactly one of them. New kinds: `one-pass`, `no-progress`, `same-rows` and `ahead-of-display`. `per_node` becomes `allowance`, because the new limits aren't for each node. |

`window-close` has a stretch of no length, at the moment of the close.

A lost row of `idle_work` takes its findings with it, so the status of `findings` counts those losses too.

`findings.sql` lists such a finding as `fails` and `work`, at "run loop after event 3", with the row of `idle_work` and the window in `detail`. `idle_work.sql` ranks within each counter, because one long scroll would otherwise fill the report, and shows every row that has a finding. The overview of a recording names the stretch when it has the worst finding.

## What escapes

A control that cycles through three or more sizes moves something in every pass, so only the rate shows it. It escapes when it makes fewer than four passes a frame. That happens when something else sets its pace, or when the window is so large that each pass is slow. The rule for one pass still applies to it.

A loop whose passes are slow keeps the main thread busy while nobody does anything. That is a matter of time, not of counts, and `findings` reports it already: passes of more than 16 ms that no input, turn or answer asked for are added up (`unasked passes`). This plan adds no rule for it. A loop of three sizes with short passes at the display's own pace is seen by neither rule.

Comparing with every earlier frame would catch it, but would also report a view that pulses for ever.

A loop of one or two sizes at the display's own pace escapes in a window that an update changes every second or so, because `no-progress` starts again. A list that reloads in every third pass or less often escapes `same-rows`, and so does one that takes 0.25 seconds or more from one reload to the next. The counts of both stay visible in `idle_work`.

## Not proven yet

These rules were tried with a small AppKit program at 60 Hz, in windows that macOS treats as not shown. The level for a 120 Hz display was calculated from the same passes.

| Case | Longest run that moved nothing | Furthest ahead of four times 60 Hz |
|---|---|---|
| Animated constraint, pulse, two pulses | 0 | 1 |
| Resize set 60, 120 or 240 times a second | 0 | 2 |
| Resizes held up for 0.4 s, then all at once | 0 | 24 |
| Loop that keeps its size, 0.3 s | 2,353 | 2,281 |
| Loop of two sizes, 0.3 s | about 900 | 829 |
| Loop of three or five sizes, 0.3 s | 0 | 793 or more |
| Loop of three sizes, 90 passes a second | 0 | 1, so it escapes |

A spinner, both kinds of progress bar, a caret, a flashing scroller, a sheet and a popover made at most one pass each.

Still to be tried: a list and a grid in a visible window that a person scrolls back and forth, by hand, with momentum and with the bounce at the end, and the cases above in a visible window, a window that a person resizes, and a real 120 Hz display. A person has to run these, because no check may open a window over their work.

The limits for constraint passes were set before the host placed its views without constraints. Read them again from new recordings.

## Tests

- Healthy, and not reported: a long scroll, a live resize over many frames, window setup, an animated constraint, a repeating pulse, a caret in a focused field, a burst of resizes after a stall, and a click after a long scroll, whose `changed` is that of the click alone.
- Wasteful, and reported: the token field that never settled with nobody touching the window, a view that asks for layout in each layout, loops of two, three and five sizes, a list and a grid of AppKit that reload in each layout, with one, three and forty rows, and rows that write each attribute again and again as they scroll into view.
- A loop of two sizes and one of three in a page with a timer, both reported.
- An app that ends in the middle of a loop, whose recording has the finding.
- The time is passed to the rule, so its tests run at 60 and 120 Hz without waiting and cannot depend on how busy the Mac is.
- A jump to a far part of a long list with rich rows, first as a case that today's rule reports wrongly.
- The same list and grid, scrolled back and forth, and pages turned back and forth for minutes, one in 0.3 seconds. Neither is reported.
- A real list that an update reloads ten times a second, which is not reported, and a list that reloads in each layout with an update of the same list every second, which is.
- The live check and the stored findings agree for each of these.

## Performance

- **What can grow:** passes in a stretch, views in the window, rows that a scroll builds. The cost of a recorded pass must not depend on how long the stretch is.
- **Record:** the specs of Contacts for ordinary use, and in `bench/app` the scenarios `list`, `tiles` and `resize`, each at its three sizes.
- **Expected cost, in counts:** at most one row for each counter and stretch, never one for each pass. Views that were not laid out in a pass are not compared. A window at rest does nothing. A plain launch installs nothing.
- **Look for:** walking the whole window after each pass, keeping frames of views that are gone, and an allocation for each pass.
- **Queries:** `idle_work` for the stretches, `findings` for what is reported, and `resources` for memory during a long stretch.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] Every healthy case passes and every wasteful case is reported, live and in the stored findings.
- [ ] No work is judged by nobody: each counter that an update is judged on is judged in a pass too.
- [ ] A click after a long scroll is judged for the click alone, in its work and in its changed nodes.
- [ ] The runs under "Not proven yet" are done, and the rules hold in them.
- [ ] Each limit has its measured healthy case in the manual.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
