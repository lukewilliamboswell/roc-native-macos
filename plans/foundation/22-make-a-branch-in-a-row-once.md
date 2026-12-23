---
title: Make the template of a branch in a row once
area: foundation
kind: fix
size: L
depends_on: [Give each new view a fixed, small cost]
needs_roc_signals_release: yes
touches: [platform/Engine.roc, platform/main.roc, host/observe, bench/app, examples/contacts, docs/architecture-views.adoc]
---

A row that shows something only when it applies, such as a badge or a second line, costs little more than a row that always shows it. The change is made in roc-signals, and no app changes its code.

The engine makes the template of a row once for each list, and each row then fills it in. A branch in a row, `Engine.when` or `Engine.switch`, doesn't take part in that. The template holds an empty place for it, and every row builds the branch's description, checks it and mounts it again. The description is the same each time, because the function that builds it was fixed when the row's template was made.

Contacts has three such branches in each row. Clearing a search there draws 64 rows. A program that runs the app's view without a window counts these allocations for that turn, in a `--opt=dev` build:

| Rows | Allocations |
|---|---|
| As the app has them | 12,553 |
| With the three texts directly in the row | 5,449 |

So a branch costs about 42 allocations in each row, and the same text in the row's own template about 5. The second is a lower bound for this plan, not its target: a branch still has a scope of its own, which can go while its row stays.

## The change

**A branch in a row has a template.** It is made as a row's template is, by the same code. A row then sends one `INST` for the branch, with the values of its holes, where it now sends a command for each element, attribute and text.

**Each is made when it is first needed.** A `when` has two templates and a `switch` one for each case. The first row that shows a branch makes its template. A branch that no row shows is never made.

**The list keeps them.** They belong to the list, beside the row's template, and are found by the place of the branch in that template. They go when the list goes. A row that is removed takes none with it.

**A change of the condition swaps the branch.** The old one is disposed with everything it owns, and the new one is filled in from its template. The order of the two, and what is kept of requests in flight, are as today.

## What a template holds

| In the branch | How |
|---|---|
| A read of the row, of the page or of a state around the list | A hole, as in a row. Its mask names what it reads, so a write reaches the same readers as today |
| A handler | A hole. It gets the row's key and item when it fires, and the path that leads to it is the branch's |
| A reference or a control property | A hole, as in a row |
| Another `when` or `switch` | An empty place, filled by that branch's own template |
| A list, a `state` or an effect | An empty place, mounted as today. A list in a branch still makes its own row template each time it is mounted |

The top of a branch is one element or one text. A text matters as much as an element: `Ui.empty` is a text with nothing in it, and it is the other side of most branches. Of the 166 branches in the examples, the fixture apps, the benches and `Ui.roc`, 63 are `Ui.empty` and 62 are one element written in place. None that could be read from its call is several elements.

**Outside at first**, and mounted as today:

- a branch that is several elements side by side, which only a platform can write;
- a branch that is nothing but another branch or a list, 6 of the 166;
- `placeholder` and `remount_on`;
- a branch on the page, outside a list. It is mounted once or seldom, so a template would cost more than it saves.

## Tests

- **The property:** a new fuzz target in roc-signals builds one page twice, with templates and without. After any sequence of writes, events, row changes and swaps, both show the same tree with the same handlers, and have evaluated the same signals. The commands can't be compared one by one, because a template is sent once and then used. The trees are what the commands produce in the reference model.
- The switch that turns templates off belongs to that target and isn't in the public API.
- **Contract errors:** a wrong element or text in a branch gives the same message, at the same place, on the first row that shows it.
- **Counters:** `rows_created` counts `INST` commands today. A branch must not count as a row, so it gets a counter of its own, or the count moves to where a row is placed.
- **Specs:** those of Contacts pass unchanged, except for counts of commands.

## Performance

- **What can grow:** the rows drawn, the branches in a row, and what a branch holds.
- **Gate:** `row-mount-scaling` in roc-signals gets rows with one, two and four branches, at three numbers of rows. The allocations for each further row and for each further branch are constant. The limit is set from the measurement, in both the general and the specialized build, with the reason for each allocation that remains.
- **Swap:** a row whose condition changes costs the same at each number of rows, and no template is made twice.
- **Record:** Contacts `no-match`, event 2, before and after, for the allocations and for the time in the engine. In `bench/app`, a list whose rows have branches at three sizes.
- **Expected cost:** fewer command bytes and fewer allocations in each row, and the same number of signals evaluated. The first row that shows a branch pays for its template.
- **Look for:** a description built again in each row, a path copied for each hole, a template made for a branch that no row shows, and a list of templates copied when one is added.
- **Queries:** `allocations`, `turns`, `growth`, and `compare` with a capture from before.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Done when

- [ ] A branch in a row is made once for each list, when it is first shown, and what stays outside is stated in the engine's design.
- [ ] The property holds for pages with nested branches, handlers, and lists in a branch.
- [ ] The gate holds the allocations for each row and each branch constant at three sizes.
- [ ] Contacts `no-match`, event 2, is recorded before and after, and the pull request says what remains of its 12,553 allocations.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
